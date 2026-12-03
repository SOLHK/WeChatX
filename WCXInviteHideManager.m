#import "WCXInviteHideManager.h"
#import "WCXConfig.h"
#import "WCXDiagnostics.h"
#import <objc/message.h>
#import <objc/runtime.h>

static char kWCXInviteHideStateKey;
static char kWCXTableOwnerMainFrameKey;

static NSString *const kWCXInviteAnchorText = @"邀请朋友开通账号";
static NSString *const kWCXInviteActionSelectorName = @"showInviteFriendList";

static NSHashTable<UIViewController *> *kWCXTrackedMainFrames = nil;

@interface WCXWeakVCBox : NSObject
@property (nonatomic, weak) UIViewController *vc;
@end

@implementation WCXWeakVCBox
@end

#pragma mark - Per-Controller State

@interface WCXInviteHideState : NSObject
@property (nonatomic, weak) UIViewController *ownerVC;
@property (nonatomic, weak) UITableView *trackedTableView;
@property (nonatomic, weak) UIView *hiddenTargetView;
@property (nonatomic) BOOL hiddenAsWholeTableFooter;
@property (nonatomic) BOOL isCurrentlyHidden;
@property (nonatomic) BOOL isUpdatingFooter;

@property (nonatomic) BOOL origHidden;
@property (nonatomic) BOOL origUserInteractionEnabled;
@property (nonatomic) BOOL origIsAccessibilityElement;
@property (nonatomic) BOOL origAccessibilityElementsHidden;
@property (nonatomic) BOOL origClipsToBounds;
@property (nonatomic) CGRect origFrame;
@property (nonatomic) BOOL origFrameHeightValid;
@property (nonatomic) BOOL adjustedSharedFooterHeight;
@property (nonatomic) CGFloat origSharedFooterHeight;

@property (nonatomic, strong) NSLayoutConstraint *collapseHeightConstraint;
@property (nonatomic, strong) NSHashTable<NSLayoutConstraint *> *deactivatedHeightConstraints;

@property (nonatomic, copy) NSString *lastMatchStatus;
@property (nonatomic, copy) NSString *lastMatchDetail;
@end

@implementation WCXInviteHideState
@end

static WCXInviteHideState *WCXInviteStateForVC(UIViewController *vc, BOOL createIfMissing) {
    if (!vc) return nil;
    WCXInviteHideState *state = objc_getAssociatedObject(vc, &kWCXInviteHideStateKey);
    if (!state && createIfMissing) {
        state = [WCXInviteHideState new];
        state.ownerVC = vc;
        state.lastMatchStatus = @"not-evaluated";
        objc_setAssociatedObject(vc, &kWCXInviteHideStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static void WCXTrackMainFrame(UIViewController *vc) {
    if (!vc) return;
    if (!kWCXTrackedMainFrames) kWCXTrackedMainFrames = [NSHashTable weakObjectsHashTable];
    [kWCXTrackedMainFrames addObject:vc];
}

#pragma mark - Safe Runtime Introspection (Strictly Scoped, Zero PII)

static id WCXIvarObject(id obj, const char *ivarName) {
    if (!obj || !ivarName) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(obj), ivarName);
    if (!ivar) return nil;
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (!encoding || encoding[0] != '@') return nil;
    return object_getIvar(obj, ivar);
}

static UITableView *WCXMainFrameTableView(UIViewController *vc) {
    if (!vc) return nil;
    id candidate = WCXIvarObject(vc, "m_tableView");
    if ([candidate isKindOfClass:UITableView.class]) {
        return (UITableView *)candidate;
    }
    SEL propSel = NSSelectorFromString(@"m_tableView");
    if ([vc respondsToSelector:propSel]) {
        id propObj = ((id (*)(id, SEL))objc_msgSend)(vc, propSel);
        if ([propObj isKindOfClass:UITableView.class]) {
            return (UITableView *)propObj;
        }
    }
    if (vc.isViewLoaded) {
        for (UIView *sub in vc.view.subviews) {
            if ([sub isKindOfClass:UITableView.class]) {
                return (UITableView *)sub;
            }
        }
    }
    return nil;
}

static UIView *WCXHostInviteFooterIvarView(UIViewController *vc, BOOL *ivarExistsOut) {
    if (!vc) {
        if (ivarExistsOut) *ivarExistsOut = NO;
        return nil;
    }
    Ivar ivar = class_getInstanceVariable(object_getClass(vc), "m_inviteFriendFooterView");
    if (ivarExistsOut) *ivarExistsOut = (ivar != NULL);
    if (!ivar) return nil;
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (!encoding || encoding[0] != '@') return nil;
    id obj = object_getIvar(vc, ivar);
    return [obj isKindOfClass:UIView.class] ? (UIView *)obj : nil;
}

static BOOL WCXViewHasExactInviteAnchor(UIView *view, NSUInteger depth, NSUInteger *visitedBudget) {
    if (!view || depth > 5 || (*visitedBudget) == 0) return NO;
    (*visitedBudget)--;
    if ([view isKindOfClass:UITableViewCell.class]) return NO;

    if ([view isKindOfClass:UILabel.class]) {
        NSString *text = ((UILabel *)view).text;
        if (text.length && [text rangeOfString:kWCXInviteAnchorText].location != NSNotFound) {
            return YES;
        }
    } else if ([view isKindOfClass:UIButton.class]) {
        UIButton *btn = (UIButton *)view;
        NSString *title = btn.currentTitle ?: [btn titleForState:UIControlStateNormal];
        if (title.length && [title rangeOfString:kWCXInviteAnchorText].location != NSNotFound) {
            return YES;
        }
    }

    for (UIView *sub in view.subviews) {
        if (WCXViewHasExactInviteAnchor(sub, depth + 1, visitedBudget)) return YES;
    }
    return NO;
}

static BOOL WCXViewHasInviteControlAction(UIView *view, NSUInteger depth, NSUInteger *visitedBudget, NSString **matchedActionOut) {
    if (!view || depth > 5 || (*visitedBudget) == 0) return NO;
    (*visitedBudget)--;
    if ([view isKindOfClass:UITableViewCell.class]) return NO;

    if ([view isKindOfClass:UIControl.class]) {
        UIControl *control = (UIControl *)view;
        NSSet *targets = [control allTargets];
        for (id target in targets) {
            NSArray<NSString *> *actions = [control actionsForTarget:target forControlEvent:UIControlEventTouchUpInside];
            if (!actions.count) {
                actions = [control actionsForTarget:target forControlEvent:UIControlEventAllTouchEvents];
            }
            for (NSString *actionName in actions) {
                if ([actionName isEqualToString:kWCXInviteActionSelectorName] ||
                    [actionName rangeOfString:@"InviteFriend" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                    if (matchedActionOut) *matchedActionOut = actionName;
                    return YES;
                }
            }
        }
    }

    for (UIView *sub in view.subviews) {
        if (WCXViewHasInviteControlAction(sub, depth + 1, visitedBudget, matchedActionOut)) return YES;
    }
    return NO;
}

// Finds a verified invite entry view ONLY inside NewMainFrameViewController's tableFooterView / m_inviteFriendFooterView.
// Never scans UITableViewCells, never matches by color/coordinates, never guesses unverified classes.
static UIView *WCXLocateVerifiedInviteView(UIViewController *vc,
                                           UITableView *tableView,
                                           BOOL *isWholeTableFooterOut,
                                           NSString **matchSourceOut) {
    if (!vc || !tableView) return nil;
    UIView *tableFooter = tableView.tableFooterView;

    BOOL ivarExists = NO;
    UIView *ivarView = WCXHostInviteFooterIvarView(vc, &ivarExists);
    if (ivarView && ![ivarView isKindOfClass:UITableViewCell.class]) {
        BOOL inTableFooter = (tableFooter != nil) && (ivarView == tableFooter || [ivarView isDescendantOfView:tableFooter]);
        if (inTableFooter) {
            NSUInteger actionBudget = 40;
            NSString *matchedAction = nil;
            BOOL hasAction = WCXViewHasInviteControlAction(ivarView, 0, &actionBudget, &matchedAction);
            NSUInteger anchorBudget = 40;
            BOOL hasAnchor = WCXViewHasExactInviteAnchor(ivarView, 0, &anchorBudget);
            if (hasAction || hasAnchor) {
                if (isWholeTableFooterOut) *isWholeTableFooterOut = (ivarView == tableFooter);
                if (matchSourceOut) {
                    *matchSourceOut = [NSString stringWithFormat:@"ivar:m_inviteFriendFooterView(%@,%@action=%@,anchor=%@)",
                                       (ivarView == tableFooter) ? @"wholeFooter" : @"sharedFooterSubview",
                                       hasAction ? @"" : @"no-",
                                       matchedAction ?: @"none",
                                       hasAnchor ? @"YES" : @"NO"];
                }
                return ivarView;
            }
        }
    }

    // Fallback Path 2: ivar absent/nil on newer WeChat, still require BOTH tableFooterView container +
    // verified showInviteFriendList control action + exact scoped anchor text.
    if (tableFooter && ![tableFooter isKindOfClass:UITableViewCell.class]) {
        // First check if a specific direct subview inside a shared footer owns the invite action + anchor.
        if (tableFooter.subviews.count > 1) {
            for (UIView *child in tableFooter.subviews) {
                NSUInteger actionBudget = 24;
                NSString *matchedAction = nil;
                BOOL hasAction = WCXViewHasInviteControlAction(child, 0, &actionBudget, &matchedAction);
                NSUInteger anchorBudget = 24;
                BOOL hasAnchor = WCXViewHasExactInviteAnchor(child, 0, &anchorBudget);
                if (hasAction && hasAnchor) {
                    if (isWholeTableFooterOut) *isWholeTableFooterOut = NO;
                    if (matchSourceOut) {
                        *matchSourceOut = [NSString stringWithFormat:@"tableFooterView-subview(action=%@,anchor=YES)", matchedAction ?: @"none"];
                    }
                    return child;
                }
            }
        }
        NSUInteger actionBudget = 40;
        NSString *matchedAction = nil;
        BOOL hasAction = WCXViewHasInviteControlAction(tableFooter, 0, &actionBudget, &matchedAction);
        NSUInteger anchorBudget = 40;
        BOOL hasAnchor = WCXViewHasExactInviteAnchor(tableFooter, 0, &anchorBudget);
        if (hasAction && hasAnchor) {
            if (isWholeTableFooterOut) *isWholeTableFooterOut = YES;
            if (matchSourceOut) {
                *matchSourceOut = [NSString stringWithFormat:@"tableFooterView-whole(action=%@,anchor=YES)", matchedAction ?: @"none"];
            }
            return tableFooter;
        }
    }

    return nil;
}

#pragma mark - Hide / Restore Layout Operations

static void WCXReassignTableFooterSafely(UITableView *tableView, UIView *footer, WCXInviteHideState *state) {
    if (!tableView) return;
    CGPoint prevOffset = tableView.contentOffset;
    BOOL prevUpdating = state.isUpdatingFooter;
    state.isUpdatingFooter = YES;
    [UIView performWithoutAnimation:^{
        tableView.tableFooterView = footer;
        [tableView layoutIfNeeded];
    }];
    UIEdgeInsets insets = tableView.adjustedContentInset;
    CGFloat minY = -insets.top;
    CGFloat maxY = MAX(minY, tableView.contentSize.height - CGRectGetHeight(tableView.bounds) + insets.bottom);
    CGFloat clampedY = MIN(maxY, MAX(minY, prevOffset.y));
    if (fabs(tableView.contentOffset.y - clampedY) > 0.5) {
        [tableView setContentOffset:CGPointMake(prevOffset.x, clampedY) animated:NO];
    }
    state.isUpdatingFooter = prevUpdating;
}

static void WCXClearConstraintsOnState(WCXInviteHideState *state, UIView *target) {
    if (state.collapseHeightConstraint) {
        state.collapseHeightConstraint.active = NO;
        state.collapseHeightConstraint = nil;
    }
    if (state.deactivatedHeightConstraints && target) {
        for (NSLayoutConstraint *c in state.deactivatedHeightConstraints.allObjects) {
            if (c.firstItem == target && c.firstAttribute == NSLayoutAttributeHeight && c.secondItem == nil) {
                c.active = YES;
            }
        }
    }
    state.deactivatedHeightConstraints = nil;
}

static void WCXApplyHideToTarget(WCXInviteHideState *state,
                                 UITableView *tableView,
                                 UIView *target,
                                 BOOL asWholeFooter,
                                 NSString *matchSource) {
    if (!state || !tableView || !target || state.isUpdatingFooter) return;

    // If a different view was previously hidden on this controller, clear stale tracking without touching old view.
    if (state.isCurrentlyHidden && state.hiddenTargetView != target) {
        WCXClearConstraintsOnState(state, state.hiddenTargetView);
        state.isCurrentlyHidden = NO;
        state.hiddenTargetView = nil;
        state.adjustedSharedFooterHeight = NO;
    }

    state.isUpdatingFooter = YES;

    if (!state.isCurrentlyHidden) {
        state.hiddenTargetView = target;
        state.hiddenAsWholeTableFooter = asWholeFooter;
        state.origHidden = target.hidden;
        state.origUserInteractionEnabled = target.userInteractionEnabled;
        state.origIsAccessibilityElement = target.isAccessibilityElement;
        state.origAccessibilityElementsHidden = target.accessibilityElementsHidden;
        state.origClipsToBounds = target.clipsToBounds;
        state.origFrame = target.frame;
        state.origFrameHeightValid = (CGRectGetHeight(target.frame) > 0.5);
        state.adjustedSharedFooterHeight = NO;
        state.origSharedFooterHeight = tableView.tableFooterView ? CGRectGetHeight(tableView.tableFooterView.frame) : 0.0;
    } else if (!state.origFrameHeightValid && CGRectGetHeight(target.frame) > 0.5) {
        state.origFrame = target.frame;
        state.origFrameHeightValid = YES;
    }

    target.hidden = YES;
    target.userInteractionEnabled = NO;
    target.isAccessibilityElement = NO;
    target.accessibilityElementsHidden = YES;
    target.clipsToBounds = YES;

    if (!target.translatesAutoresizingMaskIntoConstraints) {
        if (!state.deactivatedHeightConstraints) {
            state.deactivatedHeightConstraints = [NSHashTable weakObjectsHashTable];
        }
        for (NSLayoutConstraint *c in [target.constraints copy]) {
            if (c.active && c != state.collapseHeightConstraint &&
                c.firstItem == target && c.firstAttribute == NSLayoutAttributeHeight && c.secondItem == nil) {
                c.active = NO;
                [state.deactivatedHeightConstraints addObject:c];
            }
        }
        if (!state.collapseHeightConstraint) {
            NSLayoutConstraint *zeroH = [target.heightAnchor constraintEqualToConstant:0.0];
            zeroH.priority = UILayoutPriorityRequired - 1;
            zeroH.active = YES;
            state.collapseHeightConstraint = zeroH;
        }
        UIView *footer = tableView.tableFooterView;
        if (footer) {
            [footer setNeedsLayout];
            [footer layoutIfNeeded];
            if (asWholeFooter && CGRectGetHeight(footer.frame) > 0.5) {
                CGRect f = footer.frame;
                f.size.height = 0.0;
                footer.frame = f;
            }
            WCXReassignTableFooterSafely(tableView, footer, state);
        }
    } else {
        if (CGRectGetHeight(target.frame) > 0.5) {
            CGRect collapsed = target.frame;
            collapsed.size.height = 0.0;
            target.frame = collapsed;
        }
        UIView *footer = tableView.tableFooterView;
        if (asWholeFooter && footer == target) {
            WCXReassignTableFooterSafely(tableView, footer, state);
        } else if (footer && target != footer && !state.adjustedSharedFooterHeight) {
            // Only shrink shared frame-based footer if the invite view was positioned below all visible siblings.
            CGFloat maxSiblingY = 0.0;
            for (UIView *sib in footer.subviews) {
                if (sib == target || sib.hidden || sib.alpha < 0.01) continue;
                maxSiblingY = MAX(maxSiblingY, CGRectGetMaxY(sib.frame));
            }
            if (CGRectGetMinY(state.origFrame) >= maxSiblingY - 0.5 && state.origFrame.size.height > 0.5) {
                CGFloat newFooterH = MAX(maxSiblingY, state.origSharedFooterHeight - state.origFrame.size.height);
                CGRect ff = footer.frame;
                ff.size.height = newFooterH;
                footer.frame = ff;
                state.adjustedSharedFooterHeight = YES;
                WCXReassignTableFooterSafely(tableView, footer, state);
            }
        }
    }

    state.isCurrentlyHidden = YES;
    state.lastMatchStatus = asWholeFooter ? @"hidden-whole-footer" : @"hidden-shared-subview";
    state.lastMatchDetail = [NSString stringWithFormat:@"%@ | view=%@ origH=%.1f",
                             matchSource ?: @"verified",
                             NSStringFromClass(target.class),
                             state.origFrame.size.height];
    state.isUpdatingFooter = NO;

    WCXDiagLog(@"inviteHide",
               [NSString stringWithFormat:@"hidden:%@", NSStringFromClass(target.class)],
               5.0,
               @"hid verified invite entry: %@", state.lastMatchDetail);
}

static void WCXRestoreIfNeeded(WCXInviteHideState *state, UITableView *tableView) {
    if (!state || !state.isCurrentlyHidden || state.isUpdatingFooter) return;
    state.isUpdatingFooter = YES;

    UIView *target = state.hiddenTargetView;
    UIView *currentFooter = tableView.tableFooterView;
    BOOL stillOwnedByHost = (target != nil && currentFooter != nil &&
                             (currentFooter == target || [target isDescendantOfView:currentFooter]));

    WCXClearConstraintsOnState(state, target);

    if (stillOwnedByHost) {
        target.hidden = state.origHidden;
        target.userInteractionEnabled = state.origUserInteractionEnabled;
        target.isAccessibilityElement = state.origIsAccessibilityElement;
        target.accessibilityElementsHidden = state.origAccessibilityElementsHidden;
        target.clipsToBounds = state.origClipsToBounds;

        if (target.translatesAutoresizingMaskIntoConstraints) {
            if (state.origFrameHeightValid) {
                CGRect restored = target.frame;
                restored.size.height = state.origFrame.size.height;
                target.frame = restored;
            } else {
                [target sizeToFit];
            }
            if (state.adjustedSharedFooterHeight && currentFooter && currentFooter != target) {
                CGRect ff = currentFooter.frame;
                ff.size.height = state.origSharedFooterHeight;
                currentFooter.frame = ff;
            }
        } else if (state.hiddenAsWholeTableFooter && currentFooter == target && state.origFrameHeightValid) {
            CGRect restored = currentFooter.frame;
            restored.size.height = state.origFrame.size.height;
            currentFooter.frame = restored;
        }
        WCXReassignTableFooterSafely(tableView, currentFooter, state);
        state.lastMatchStatus = @"disabled-restored";
        WCXDiagLog(@"inviteHide", @"restored", 2.0, @"restored host invite entry (%@)", NSStringFromClass(target.class));
    } else {
        // Host already removed/replaced the entry: never fabricate or re-insert stale views.
        state.lastMatchStatus = @"host-no-longer-has-entry";
        WCXDiagLog(@"inviteHide", @"restore-skipped-gone", 2.0, @"restore skipped: host no longer displays tracked invite entry");
    }

    state.isCurrentlyHidden = NO;
    state.hiddenTargetView = nil;
    state.adjustedSharedFooterHeight = NO;
    state.isUpdatingFooter = NO;
}

#pragma mark - Sync Entry Points

static NSString *WCXInviteHideDiagnosticSection(void);

static void WCXSyncMainFrameOnMain(UIViewController *vc, NSString *reason) {
    if (!vc) return;
    WCXTrackMainFrame(vc);

    UITableView *tableView = WCXMainFrameTableView(vc);
    BOOL enabled = WCXConfigHideInviteFriendEnabled();
    WCXInviteHideState *state = WCXInviteStateForVC(vc, enabled || tableView != nil);
    if (!state) return;

    WCXDiagLog(@"inviteHide",
               [NSString stringWithFormat:@"sync:%@:%@", reason ?: @"-", enabled ? @"ON" : @"OFF"],
               1.0,
               @"sync(%@) vc=%@ enabled=%@ tableView=%@ footer=%@",
               reason ?: @"-",
               NSStringFromClass(vc.class),
               enabled ? @"ON" : @"OFF",
               tableView ? NSStringFromClass(tableView.class) : @"nil",
               tableView.tableFooterView ? NSStringFromClass(tableView.tableFooterView.class) : @"nil");

    if (tableView) {
        if (state.trackedTableView && state.trackedTableView != tableView) {
            // TableView was recreated (e.g., rebuild or account switch): discard stale hidden view tracking.
            WCXClearConstraintsOnState(state, state.hiddenTargetView);
            state.isCurrentlyHidden = NO;
            state.hiddenTargetView = nil;
            state.adjustedSharedFooterHeight = NO;
            WCXDiagLog(@"inviteHide", nil, 0, @"tableView instance changed -> cleared previous hidden target state");
        }
        state.trackedTableView = tableView;
        WCXWeakVCBox *ownerBox = objc_getAssociatedObject(tableView, &kWCXTableOwnerMainFrameKey);
        if (!ownerBox) {
            ownerBox = [WCXWeakVCBox new];
            objc_setAssociatedObject(tableView, &kWCXTableOwnerMainFrameKey, ownerBox, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        ownerBox.vc = vc;
    }

    if (!enabled) {
        WCXRestoreIfNeeded(state, tableView);
        if ([reason isEqualToString:@"mainFrame-viewDidAppear"] ||
            [reason isEqualToString:@"mainFrame-initFooterView"] ||
            [reason isEqualToString:@"tableView-setTableFooterView"]) {
            WCXDiagLogMultiline(@"inviteStruct",
                                [NSString stringWithFormat:@"struct:%@:%p", reason, (__bridge void *)tableView.tableFooterView],
                                8.0,
                                [NSString stringWithFormat:@"MainFrame sanitized structure snapshot (trigger=%@, switch=OFF):", reason],
                                WCXInviteHideDiagnosticSection());
        }
        return;
    }

    if (!tableView) {
        state.lastMatchStatus = @"tableview-not-found";
        state.lastMatchDetail = @"NewMainFrameViewController tableView nil";
        WCXDiagLog(@"inviteHide", @"no-tableview", 10.0, @"sync(%@): tableView not found", reason ?: @"-");
        return;
    }

    BOOL isWholeFooter = NO;
    NSString *matchSource = nil;
    UIView *target = WCXLocateVerifiedInviteView(vc, tableView, &isWholeFooter, &matchSource);
    if (target) {
        WCXApplyHideToTarget(state, tableView, target, isWholeFooter, matchSource);
    } else {
        if (state.isCurrentlyHidden) {
            // The previously hidden view is no longer present under current host footer.
            WCXClearConstraintsOnState(state, state.hiddenTargetView);
            state.isCurrentlyHidden = NO;
            state.hiddenTargetView = nil;
            state.adjustedSharedFooterHeight = NO;
        }
        BOOL ivarExists = NO;
        UIView *ivarView = WCXHostInviteFooterIvarView(vc, &ivarExists);
        state.lastMatchStatus = @"unmatched-awaiting-runtime-evidence";
        state.lastMatchDetail = [NSString stringWithFormat:@"ivarExists=%@ ivarView=%@ tableFooter=%@ (trigger=%@)",
                                 ivarExists ? @"YES" : @"NO",
                                 ivarView ? NSStringFromClass(ivarView.class) : @"nil",
                                 tableView.tableFooterView ? NSStringFromClass(tableView.tableFooterView.class) : @"nil",
                                 reason ?: @"-"];
        WCXDiagLog(@"inviteHide", @"unmatched", 5.0,
                   @"invite entry not verified on current host: %@", state.lastMatchDetail);
    }

    if ([reason isEqualToString:@"mainFrame-viewDidAppear"] ||
        [reason isEqualToString:@"mainFrame-initFooterView"] ||
        [reason isEqualToString:@"tableView-setTableFooterView"] ||
        [reason isEqualToString:@"config-changed"]) {
        WCXDiagLogMultiline(@"inviteStruct",
                            [NSString stringWithFormat:@"struct-on:%@:%p", reason, (__bridge void *)tableView.tableFooterView],
                            8.0,
                            [NSString stringWithFormat:@"MainFrame sanitized structure snapshot (trigger=%@, switch=ON):", reason],
                            WCXInviteHideDiagnosticSection());
    }
}

void WCXInviteHideSyncMainFrameController(UIViewController *controller, NSString *reason) {
    if (!controller) return;
    if (NSThread.isMainThread) {
        WCXSyncMainFrameOnMain(controller, reason);
    } else {
        __weak UIViewController *weakVC = controller;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *strongVC = weakVC;
            if (strongVC) WCXSyncMainFrameOnMain(strongVC, reason);
        });
    }
}

void WCXInviteHideDidRebuildMainTableView(UIViewController *controller) {
    if (!controller) return;
    void (^work)(void) = ^{
        WCXInviteHideState *state = WCXInviteStateForVC(controller, NO);
        if (state) {
            WCXClearConstraintsOnState(state, state.hiddenTargetView);
            state.isCurrentlyHidden = NO;
            state.hiddenTargetView = nil;
            state.adjustedSharedFooterHeight = NO;
            state.trackedTableView = nil;
        }
        WCXSyncMainFrameOnMain(controller, @"forceReInitTableView");
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

void WCXInviteHideTableViewDidSetFooter(UITableView *tableView) {
    if (!tableView) return;
    WCXWeakVCBox *ownerBox = objc_getAssociatedObject(tableView, &kWCXTableOwnerMainFrameKey);
    UIViewController *owner = ownerBox.vc;
    if (!owner) return;
    WCXInviteHideState *state = WCXInviteStateForVC(owner, NO);
    if (state.isUpdatingFooter) return;
    WCXInviteHideSyncMainFrameController(owner, @"tableView-setTableFooterView");
}

void WCXInviteHideSyncAll(NSString *reason) {
    void (^work)(void) = ^{
        for (UIViewController *vc in kWCXTrackedMainFrames.allObjects) {
            WCXSyncMainFrameOnMain(vc, reason);
        }
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

#pragma mark - Bounded On-Demand Sanitized Diagnostics (Zero PII)

static NSString *WCXSuperviewChainSummary(UIView *view) {
    if (!view) return @"nil";
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    UIView *cursor = view.superview;
    NSUInteger hops = 0;
    while (cursor && hops < 6) {
        [chain addObject:NSStringFromClass(cursor.class)];
        cursor = cursor.superview;
        hops++;
    }
    return chain.count ? [chain componentsJoinedByString:@" -> "] : @"(no superview)";
}

static NSString *WCXConstraintSummary(UIView *view) {
    if (!view) return @"none";
    NSUInteger total = view.constraints.count;
    if (total == 0) return @"0";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSUInteger shown = 0;
    for (NSLayoutConstraint *c in view.constraints) {
        if (!c.active) continue;
        if (shown >= 4) break;
        [parts addObject:[NSString stringWithFormat:@"attr%ld=%.1f(p%.0f)",
                          (long)c.firstAttribute, c.constant, c.priority]];
        shown++;
    }
    return [NSString stringWithFormat:@"total=%lu [%@]", (unsigned long)total, [parts componentsJoinedByString:@", "]];
}

static NSString *WCXControlActionsSummary(UIView *view) {
    if (![view isKindOfClass:UIControl.class]) return @"";
    UIControl *control = (UIControl *)view;
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (id target in [control allTargets]) {
        NSArray<NSString *> *actions = [control actionsForTarget:target forControlEvent:UIControlEventAllTouchEvents];
        for (NSString *selName in actions) {
            [items addObject:[NSString stringWithFormat:@"%@.%@", NSStringFromClass([target class]) ?: @"nil", selName]];
        }
    }
    if (!items.count) return @"";
    return [NSString stringWithFormat:@" actions=[%@]", [items componentsJoinedByString:@", "]];
}

static NSString *WCXGesturesSummary(UIView *view) {
    if (!view.gestureRecognizers.count) return @"";
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (UIGestureRecognizer *gr in view.gestureRecognizers) {
        [names addObject:NSStringFromClass(gr.class)];
    }
    return [NSString stringWithFormat:@" gestures=[%@]", [names componentsJoinedByString:@","]];
}

static void WCXAppendSanitizedSubtree(NSMutableString *out, UIView *view, NSUInteger depth, NSUInteger *budget) {
    if (!view || depth > 4 || (*budget) == 0) return;
    if ([view isKindOfClass:UITableViewCell.class]) return;
    (*budget)--;

    NSString *indent = [@"" stringByPaddingToLength:depth * 2 + 2 withString:@" " startingAtIndex:0];
    BOOL anchorHere = NO;
    if ([view isKindOfClass:UILabel.class]) {
        NSString *t = ((UILabel *)view).text;
        anchorHere = (t.length > 0 && [t rangeOfString:kWCXInviteAnchorText].location != NSNotFound);
    } else if ([view isKindOfClass:UIButton.class]) {
        NSString *t = ((UIButton *)view).currentTitle ?: [((UIButton *)view) titleForState:UIControlStateNormal];
        anchorHere = (t.length > 0 && [t rangeOfString:kWCXInviteAnchorText].location != NSNotFound);
    }

    [out appendFormat:@"%@%@ frame=(%.1f,%.1f,%.1f,%.1f) hidden=%@ alpha=%.2f uie=%@ autoLayout=%@ constraints=%@%@%@%@\n",
     indent,
     NSStringFromClass(view.class),
     view.frame.origin.x, view.frame.origin.y, view.frame.size.width, view.frame.size.height,
     view.hidden ? @"Y" : @"N",
     view.alpha,
     view.userInteractionEnabled ? @"Y" : @"N",
     view.translatesAutoresizingMaskIntoConstraints ? @"N" : @"Y",
     WCXConstraintSummary(view),
     WCXControlActionsSummary(view),
     WCXGesturesSummary(view),
     anchorHere ? @" [ANCHOR_MATCH]" : @""];

    for (UIView *sub in view.subviews) {
        if ((*budget) == 0) {
            [out appendFormat:@"%@  ...(truncated)\n", indent];
            break;
        }
        WCXAppendSanitizedSubtree(out, sub, depth + 1, budget);
    }
}

static UIViewController *WCXOnDemandDiscoverRootTabController(void) {
    UIWindow *activeWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow && !w.hidden) {
                activeWindow = w;
                break;
            }
            if (!activeWindow && !w.hidden && w.rootViewController) {
                activeWindow = w;
            }
        }
        if (activeWindow.isKeyWindow) break;
    }
    UIViewController *root = activeWindow.rootViewController;
    if ([root isKindOfClass:UITabBarController.class]) {
        UIViewController *firstTab = ((UITabBarController *)root).viewControllers.firstObject;
        if ([firstTab isKindOfClass:UINavigationController.class]) {
            return ((UINavigationController *)firstTab).viewControllers.firstObject;
        }
        return firstTab;
    }
    if ([root isKindOfClass:UINavigationController.class]) {
        return ((UINavigationController *)root).viewControllers.firstObject;
    }
    return root;
}

static NSString *WCXInviteHideDiagnosticSection(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"Feature Switch: %@\n", WCXConfigHideInviteFriendEnabled() ? @"ON" : @"OFF"];
    [out appendString:@"Status: 邀请入口适配待运行时定位（当前仅对已验证的 NewMainFrameViewController m_inviteFriendFooterView / tableFooterView+showInviteFriendList 做保守匹配，未匹配时不猜删视图）\n"];

    NSArray<UIViewController *> *vcs = kWCXTrackedMainFrames.allObjects;
    [out appendFormat:@"Tracked NewMainFrameViewControllers: %lu\n", (unsigned long)vcs.count];
    if (vcs.count == 0) {
        UIViewController *discovered = WCXOnDemandDiscoverRootTabController();
        if (discovered) {
            [out appendFormat:@"  (NewMainFrameViewController not yet hooked; on-demand first-tab root discovered: %@)\n",
             NSStringFromClass(discovered.class)];
            vcs = @[ discovered ];
        } else {
            [out appendString:@"  (Visit WeChat main Chats tab first, then open this report.)\n"];
            return out;
        }
    }

    for (UIViewController *vc in vcs) {
        WCXInviteHideState *state = WCXInviteStateForVC(vc, NO);
        UITableView *tv = WCXMainFrameTableView(vc);
        BOOL ivarExists = NO;
        UIView *ivarView = WCXHostInviteFooterIvarView(vc, &ivarExists);

        [out appendFormat:@"  Controller: %@ | inWindow=%@ | status=%@\n",
         NSStringFromClass(vc.class),
         (vc.isViewLoaded && vc.view.window) ? @"YES" : @"NO",
         state.lastMatchStatus ?: @"untracked"];
        if (state.lastMatchDetail.length) {
            [out appendFormat:@"  MatchDetail: %@\n", state.lastMatchDetail];
        }
        [out appendFormat:@"  Ivar m_inviteFriendFooterView: exists=%@ view=%@ superChain=[%@]\n",
         ivarExists ? @"YES" : @"NO",
         ivarView ? NSStringFromClass(ivarView.class) : @"nil",
         WCXSuperviewChainSummary(ivarView)];

        if (tv) {
            NSInteger sections = [tv numberOfSections];
            [out appendFormat:@"  TableView: %@ frame=(%.1f,%.1f,%.1f,%.1f) sections=%ld\n",
             NSStringFromClass(tv.class),
             tv.frame.origin.x, tv.frame.origin.y, tv.frame.size.width, tv.frame.size.height,
             (long)sections];

            if (tv.tableFooterView) {
                [out appendFormat:@"  tableFooterView (superChain=[%@]):\n", WCXSuperviewChainSummary(tv.tableFooterView)];
                NSUInteger budget = 25;
                WCXAppendSanitizedSubtree(out, tv.tableFooterView, 1, &budget);
            } else {
                [out appendString:@"  tableFooterView: nil\n"];
            }

            if (sections > 0) {
                NSInteger lastSec = sections - 1;
                UIView *secFooter = [tv footerViewForSection:lastSec];
                if (secFooter) {
                    [out appendFormat:@"  lastSectionFooter (sec=%ld):\n", (long)lastSec];
                    NSUInteger budget = 15;
                    WCXAppendSanitizedSubtree(out, secFooter, 1, &budget);
                } else {
                    [out appendFormat:@"  lastSectionFooter (sec=%ld): nil\n", (long)lastSec];
                }
            }
        } else {
            [out appendString:@"  TableView: nil\n"];
        }

        if (vc.isViewLoaded) {
            NSUInteger extraShown = 0;
            for (UIView *sub in vc.view.subviews) {
                if (sub == tv || [sub isKindOfClass:UITableView.class] || [sub isKindOfClass:UITabBar.class]) continue;
                NSString *subCls = NSStringFromClass(sub.class);
                if ([subCls rangeOfString:@"TabBar"].location != NSNotFound) continue;
                if (CGRectGetMaxY(sub.frame) >= CGRectGetHeight(vc.view.bounds) * 0.5 && !sub.hidden && extraShown < 4) {
                    if (extraShown == 0) [out appendString:@"  Bottom sibling candidates in controller.view:\n"];
                    NSUInteger budget = 10;
                    WCXAppendSanitizedSubtree(out, sub, 1, &budget);
                    extraShown++;
                }
            }
        }
    }
    return out;
}

void WCXInviteHideInitialize(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kWCXTrackedMainFrames = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:WCXConfigDidChangeNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            NSString *scope = note.userInfo[WCXConfigChangedScopeKey];
            if (!scope || [scope isEqualToString:WCXConfigScopeInviteHide] || [scope isEqualToString:WCXConfigScopeAll]) {
                WCXInviteHideSyncAll(@"config-changed");
            }
        }];
        WCXDiagRegisterSectionProvider(@"Invite Entry Hiding & Structure (Feature B)", ^NSString *{
            return WCXInviteHideDiagnosticSection();
        });
    });
}
