#import "WCXContentPopManager.h"
#import "WCXConfig.h"
#import "WCXDiagnostics.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/message.h>
#import <objc/runtime.h>

static char kWCXNavContentPopStateKey;
static char kWCXManagedContentPopMarkerKey;

static NSHashTable<UINavigationController *> *kWCXTrackedNavs = nil;
static WCXContentPopPostTransitionBlock kWCXPostTransitionBlock = nil;

#pragma mark - Helpers

static BOOL WCXIsIOS26OrLater(void) {
    if (@available(iOS 26.0, *)) return YES;
    return NO;
}

static UIGestureRecognizer *WCXSystemContentPopRecognizer(UINavigationController *nav) {
    if (!nav) return nil;
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_0
    if (@available(iOS 26.0, *)) {
        if ([nav respondsToSelector:@selector(interactiveContentPopGestureRecognizer)]) {
            return nav.interactiveContentPopGestureRecognizer;
        }
    }
#else
    if (@available(iOS 26.0, *)) {
        SEL sel = NSSelectorFromString(@"interactiveContentPopGestureRecognizer");
        if ([nav respondsToSelector:sel]) {
            id result = ((id (*)(id, SEL))objc_msgSend)(nav, sel);
            if ([result isKindOfClass:UIGestureRecognizer.class]) {
                return (UIGestureRecognizer *)result;
            }
        }
    }
#endif
    return nil;
}

static BOOL WCXClassNameContainsAnyToken(NSString *className, NSArray<NSString *> *tokens) {
    if (!className.length) return NO;
    for (NSString *token in tokens) {
        if ([className rangeOfString:token options:0].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static BOOL WCXViewHasWebViewThatCanGoBack(UIView *view, NSUInteger depth) {
    if (!view || view.hidden || view.alpha < 0.01 || depth > 5) return NO;
    Class wkClass = NSClassFromString(@"WKWebView");
    if (wkClass && [view isKindOfClass:wkClass]) {
        SEL canGoBackSel = NSSelectorFromString(@"canGoBack");
        if ([view respondsToSelector:canGoBackSel]) {
            BOOL canGoBack = ((BOOL (*)(id, SEL))objc_msgSend)(view, canGoBackSel);
            if (canGoBack) return YES;
        }
        return NO;
    }
    for (UIView *subview in view.subviews) {
        if (WCXViewHasWebViewThatCanGoBack(subview, depth + 1)) return YES;
    }
    return NO;
}

static BOOL WCXIsViewControllerExcluded(UIViewController *vc, NSString **reasonOut) {
    if (!vc) {
        if (reasonOut) *reasonOut = @"topvc-nil";
        return YES;
    }
    if ([vc isKindOfClass:UIPageViewController.class]) {
        if (reasonOut) *reasonOut = @"page-view-controller";
        return YES;
    }
    for (UIViewController *child in vc.childViewControllers) {
        if ([child isKindOfClass:UIPageViewController.class] && child.isViewLoaded && child.view.window && !child.view.hidden) {
            CGRect hostBounds = vc.isViewLoaded ? vc.view.bounds : CGRectZero;
            if (!CGRectIsEmpty(hostBounds) && CGRectGetWidth(child.view.frame) >= CGRectGetWidth(hostBounds) * 0.7) {
                if (reasonOut) *reasonOut = @"child-page-view-controller";
                return YES;
            }
        }
    }

    SEL shouldPopSel = NSSelectorFromString(@"shouldInteractivePop");
    if ([vc respondsToSelector:shouldPopSel]) {
        BOOL allowed = ((BOOL (*)(id, SEL))objc_msgSend)(vc, shouldPopSel);
        if (!allowed) {
            if (reasonOut) *reasonOut = @"host-shouldInteractivePop-NO";
            return YES;
        }
    }

    SEL popEnabledSel = NSSelectorFromString(@"m_bInteractivePopEnabled");
    if ([vc respondsToSelector:popEnabledSel]) {
        BOOL enabled = ((BOOL (*)(id, SEL))objc_msgSend)(vc, popEnabledSel);
        if (!enabled) {
            if (reasonOut) *reasonOut = @"host-m_bInteractivePopEnabled-NO";
            return YES;
        }
    }

    SEL customPopSel = NSSelectorFromString(@"m_willPopFromCustomTransitioninig");
    if ([vc respondsToSelector:customPopSel]) {
        BOOL customPop = ((BOOL (*)(id, SEL))objc_msgSend)(vc, customPopSel);
        if (customPop) {
            if (reasonOut) *reasonOut = @"host-custom-pop-transition";
            return YES;
        }
    }

    NSString *clsName = NSStringFromClass(vc.class);
    static NSArray<NSString *> *miniProgramTokens = nil;
    static NSArray<NSString *> *specialMediaTokens = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        miniProgramTokens = @[
            @"WAWebViewController",
            @"WAGameViewController",
            @"WAPageSheet",
            @"WAMiniProgram",
            @"WAAppBrand"
        ];
        specialMediaTokens = @[
            @"ImageBrowse",
            @"MsgImgFullScreen",
            @"WCImageFullScreen",
            @"PhotoView",
            @"VideoPlayer",
            @"SightView",
            @"SightCamera",
            @"CameraView",
            @"ScanQR",
            @"MMScanner",
            @"VoIP",
            @"MultiTalk",
            @"FinderFeed",
            @"WCFinderFeed",
            @"MMFinderLive",
            @"LiveRoom",
            @"MMLive",
            @"LocationView",
            @"MapView",
            @"EditImage",
            @"EditVideo",
            @"ImagePicker",
            @"ChatBotTransition",
            @"ChatBotBrandBaseVoIP",
            @"AVPlayerViewController",
            @"SFSafariViewController",
            @"QLPreviewController"
        ];
    });

    if (WCXClassNameContainsAnyToken(clsName, miniProgramTokens)) {
        if (reasonOut) *reasonOut = @"miniprogram-container";
        return YES;
    }
    if (WCXClassNameContainsAnyToken(clsName, specialMediaTokens)) {
        if (reasonOut) *reasonOut = @"special-media-or-custom-container";
        return YES;
    }
    if (vc.isViewLoaded && WCXViewHasWebViewThatCanGoBack(vc.view, 0)) {
        if (reasonOut) *reasonOut = @"webview-canGoBack";
        return YES;
    }
    return NO;
}

static BOOL WCXIsNavigationControllerExcluded(UINavigationController *nav, NSString **reasonOut) {
    if (!nav) {
        if (reasonOut) *reasonOut = @"nav-nil";
        return YES;
    }
    if ([nav isKindOfClass:UIImagePickerController.class]) {
        if (reasonOut) *reasonOut = @"image-picker-nav";
        return YES;
    }
    NSString *navCls = NSStringFromClass(nav.class);
    static NSArray<NSString *> *excludedNavTokens = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        excludedNavTokens = @[
            @"WAAppBrand",
            @"WAMiniProgram",
            @"WAGame",
            @"SightCamera",
            @"VoIP",
            @"CNContactPicker",
            @"MFMailCompose",
            @"MFMessageCompose"
        ];
    });
    if (WCXClassNameContainsAnyToken(navCls, excludedNavTokens)) {
        if (reasonOut) *reasonOut = @"excluded-nav-subclass";
        return YES;
    }
    return NO;
}

static BOOL WCXEvaluateNavigationEligibility(UINavigationController *nav, UIGestureRecognizer *contentPop, NSString **reasonOut) {
    if (!WCXIsIOS26OrLater()) {
        if (reasonOut) *reasonOut = @"ios-below-26";
        return NO;
    }
    if (!contentPop) {
        if (reasonOut) *reasonOut = @"contentPop-nil";
        return NO;
    }
    if (!contentPop.view) {
        if (reasonOut) *reasonOut = @"contentPop-no-view";
        return NO;
    }
    if (!nav.isViewLoaded || !nav.view.window) {
        if (reasonOut) *reasonOut = @"nav-not-in-window";
        return NO;
    }
    if (WCXIsNavigationControllerExcluded(nav, reasonOut)) {
        return NO;
    }
    if (nav.viewControllers.count <= 1) {
        if (reasonOut) *reasonOut = @"root-view-controller";
        return NO;
    }
    if (nav.presentedViewController != nil) {
        if (reasonOut) *reasonOut = @"modal-presented";
        return NO;
    }
    UIGestureRecognizer *edgePop = nav.interactivePopGestureRecognizer;
    if (edgePop && !edgePop.enabled) {
        if (reasonOut) *reasonOut = @"host-edgePop-disabled";
        return NO;
    }
    if (WCXIsViewControllerExcluded(nav.topViewController, reasonOut)) {
        return NO;
    }
    if (reasonOut) *reasonOut = @"eligible";
    return YES;
}

#pragma mark - Gate Gesture Recognizer (No replacement of system recognizer delegate)

@interface WCXContentPopGateGestureRecognizer : UIGestureRecognizer
@property (nonatomic, weak) UINavigationController *ownerNav;
@property (nonatomic, weak) UIGestureRecognizer *managedContentPop;
@end

@implementation WCXContentPopGateGestureRecognizer

- (instancetype)initWithOwnerNav:(UINavigationController *)nav contentPop:(UIGestureRecognizer *)contentPop {
    self = [super initWithTarget:nil action:NULL];
    if (self) {
        _ownerNav = nav;
        _managedContentPop = contentPop;
        self.cancelsTouchesInView = NO;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
    }
    return self;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)preventedGestureRecognizer {
    return preventedGestureRecognizer != nil && preventedGestureRecognizer == self.managedContentPop;
}

- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    (void)preventingGestureRecognizer;
    return NO;
}

- (BOOL)shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return otherGestureRecognizer != nil && otherGestureRecognizer == self.managedContentPop;
}

- (BOOL)wcx_shouldVetoTouch:(UITouch *)touch event:(UIEvent *)event reason:(NSString **)reasonOut {
    UINavigationController *nav = self.ownerNav;
    UIGestureRecognizer *contentPop = self.managedContentPop;
    if (!nav || !contentPop) {
        if (reasonOut) *reasonOut = @"detached";
        return YES;
    }
    if (event.allTouches.count > 1) {
        if (reasonOut) *reasonOut = @"multi-touch";
        return YES;
    }
    UIGestureRecognizer *edgePop = nav.interactivePopGestureRecognizer;
    if (edgePop && (edgePop.state == UIGestureRecognizerStateBegan || edgePop.state == UIGestureRecognizerStateChanged)) {
        if (reasonOut) *reasonOut = @"edge-pop-active";
        return YES;
    }

    UIViewController *topVC = nav.topViewController;
    if (topVC) {
        SEL duringPopSel = NSSelectorFromString(@"isDuringInteractivePop");
        if ([topVC respondsToSelector:duringPopSel] && ((BOOL (*)(id, SEL))objc_msgSend)(topVC, duringPopSel)) {
            if (reasonOut) *reasonOut = @"host-already-interactive-popping";
            return YES;
        }
        SEL beingPopSel = NSSelectorFromString(@"m_bIsBeingInteractivePop");
        if ([topVC respondsToSelector:beingPopSel] && ((BOOL (*)(id, SEL))objc_msgSend)(topVC, beingPopSel)) {
            if (reasonOut) *reasonOut = @"host-being-interactive-pop";
            return YES;
        }
        SEL dismissPanSel = NSSelectorFromString(@"interactiveDismissPanGesture");
        if ([topVC respondsToSelector:dismissPanSel]) {
            id dismissPan = ((id (*)(id, SEL))objc_msgSend)(topVC, dismissPanSel);
            if ([dismissPan isKindOfClass:UIGestureRecognizer.class]) {
                UIGestureRecognizerState dst = ((UIGestureRecognizer *)dismissPan).state;
                if (dst == UIGestureRecognizerStateBegan || dst == UIGestureRecognizerStateChanged) {
                    if (reasonOut) *reasonOut = @"host-interactive-dismiss-active";
                    return YES;
                }
            }
        }
    }

    NSString *eligReason = nil;
    if (!WCXEvaluateNavigationEligibility(nav, contentPop, &eligReason)) {
        if (reasonOut) *reasonOut = eligReason ?: @"ineligible";
        return YES;
    }

    UIWindow *touchWindow = touch.window;
    if (touchWindow) {
        NSString *winCls = NSStringFromClass(touchWindow.class);
        if ([winCls rangeOfString:@"Keyboard" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [winCls rangeOfString:@"TextEffects" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            if (reasonOut) *reasonOut = @"keyboard-window";
            return YES;
        }
    }

    UIView *navView = nav.view;
    UIView *topView = nav.topViewController.isViewLoaded ? nav.topViewController.view : nil;
    BOOL isRTL = (navView.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft);

    static NSArray<NSString *> *tabBarTokens = nil;
    static NSArray<NSString *> *inputBarTokens = nil;
    static NSArray<NSString *> *mapPagerTokens = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tabBarTokens = @[ @"WCTabBarView", @"MMTabBar", @"WCGNativeTabBar" ];
        inputBarTokens = @[ @"InputToolView", @"MMGrowTextView", @"EmoticonBoard", @"ChatToolView", @"VoiceRecord", @"HoldToTalk", @"RecordBtn" ];
        mapPagerTokens = @[ @"MKMapView", @"QMapView", @"GMSMapView", @"_UIQueuingScrollView" ];
    });

    Class wkClass = NSClassFromString(@"WKWebView");
    UIView *cursor = touch.view;
    NSUInteger hops = 0;
    while (cursor && cursor != navView && hops < 64) {
        hops++;
        NSString *cls = NSStringFromClass(cursor.class);

        if ([cursor isKindOfClass:UITabBar.class] || WCXClassNameContainsAnyToken(cls, tabBarTokens)) {
            if (reasonOut) *reasonOut = @"tabbar-area";
            return YES;
        }
        if ([cursor isKindOfClass:UINavigationBar.class] ||
            [cursor isKindOfClass:UIToolbar.class] ||
            [cursor isKindOfClass:UISearchBar.class] ||
            WCXClassNameContainsAnyToken(cls, inputBarTokens)) {
            if (reasonOut) *reasonOut = @"bar-or-input-area";
            return YES;
        }
        if ([cursor isKindOfClass:UISlider.class] ||
            [cursor isKindOfClass:UISwitch.class] ||
            [cursor isKindOfClass:UISegmentedControl.class] ||
            [cursor isKindOfClass:UIPageControl.class] ||
            [cursor isKindOfClass:UIDatePicker.class] ||
            [cursor isKindOfClass:UIPickerView.class]) {
            if (reasonOut) *reasonOut = @"interactive-control";
            return YES;
        }
        if (@available(iOS 14.0, *)) {
            if ([cursor isKindOfClass:UIColorWell.class]) {
                if (reasonOut) *reasonOut = @"color-well";
                return YES;
            }
        }
        if ([cursor isKindOfClass:UITextField.class] && cursor.isFirstResponder) {
            if (reasonOut) *reasonOut = @"textfield-editing";
            return YES;
        }
        if ([cursor isKindOfClass:UITextView.class]) {
            UITextView *tv = (UITextView *)cursor;
            if (tv.isFirstResponder || tv.selectedRange.length > 0) {
                if (reasonOut) *reasonOut = @"textview-editing-or-selection";
                return YES;
            }
        }
        if (WCXClassNameContainsAnyToken(cls, mapPagerTokens)) {
            if (reasonOut) *reasonOut = @"map-or-pager";
            return YES;
        }
        if (wkClass && [cursor isKindOfClass:wkClass]) {
            SEL canGoBackSel = NSSelectorFromString(@"canGoBack");
            if ([cursor respondsToSelector:canGoBackSel]) {
                BOOL canGoBack = ((BOOL (*)(id, SEL))objc_msgSend)(cursor, canGoBackSel);
                if (canGoBack) {
                    if (reasonOut) *reasonOut = @"webview-canGoBack";
                    return YES;
                }
            }
        }
        if ([cursor isKindOfClass:UITableView.class] && ((UITableView *)cursor).isEditing) {
            if (reasonOut) *reasonOut = @"tableview-editing";
            return YES;
        }
        if ([cursor isKindOfClass:UIScrollView.class]) {
            UIScrollView *sv = (UIScrollView *)cursor;
            if (sv.scrollEnabled && sv.userInteractionEnabled) {
                UIEdgeInsets insets = sv.adjustedContentInset;
                CGFloat visibleW = CGRectGetWidth(sv.bounds) - insets.left - insets.right;
                BOOL canScrollH = (visibleW > 0 && sv.contentSize.width > visibleW + 1.0);
                if (canScrollH) {
                    if (sv.isDecelerating) {
                        if (reasonOut) *reasonOut = @"horizontal-scroll-decelerating";
                        return YES;
                    }
                    if (!isRTL) {
                        CGFloat minX = -insets.left;
                        if (sv.contentOffset.x > minX + 1.0) {
                            if (reasonOut) *reasonOut = @"horizontal-scroll-ltr-offset";
                            return YES;
                        }
                    } else {
                        CGFloat maxX = MAX(-insets.left, sv.contentSize.width - CGRectGetWidth(sv.bounds) + insets.right);
                        if (sv.contentOffset.x < maxX - 1.0) {
                            if (reasonOut) *reasonOut = @"horizontal-scroll-rtl-offset";
                            return YES;
                        }
                    }
                }
            }
        }

        // Preserve explicit subview-level pan controls (e.g., audio/video scrubbers, custom sliders).
        if (cursor != topView && ![cursor isKindOfClass:UIScrollView.class]) {
            for (UIGestureRecognizer *gr in cursor.gestureRecognizers) {
                if (!gr.enabled) continue;
                if (gr == self || gr == contentPop || gr == edgePop) continue;
                if ([gr isKindOfClass:UIPanGestureRecognizer.class] && ![gr isKindOfClass:UIScreenEdgePanGestureRecognizer.class]) {
                    if (reasonOut) *reasonOut = @"custom-subview-pan";
                    return YES;
                }
            }
        }

        cursor = cursor.superview;
    }

    return NO;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (!WCXConfigContentPopEnabled()) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    UITouch *touch = touches.anyObject;
    NSString *vetoReason = nil;
    if (!touch || [self wcx_shouldVetoTouch:touch event:event reason:&vetoReason]) {
        if (vetoReason.length) {
            WCXDiagLog(@"contentPop", [@"veto:" stringByAppendingString:vetoReason], 0.5,
                       @"gate veto (%@) on nav=%@ top=%@ hit=%@",
                       vetoReason,
                       NSStringFromClass(self.ownerNav.class),
                       NSStringFromClass(self.ownerNav.topViewController.class),
                       NSStringFromClass(touch.view.class));
        }
        self.state = UIGestureRecognizerStateRecognized;
        return;
    }
    WCXDiagLog(@"contentPop", @"gate-allow", 1.0,
               @"gate allow native contentPop on nav=%@ top=%@ hit=%@",
               NSStringFromClass(self.ownerNav.class),
               NSStringFromClass(self.ownerNav.topViewController.class),
               NSStringFromClass(touch.view.class));
    // Not a conflict zone: fail immediately so native interactiveContentPopGestureRecognizer starts with zero latency.
    self.state = UIGestureRecognizerStateFailed;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    if (self.state == UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateFailed;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (self.state == UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateFailed;
    }
}

@end

#pragma mark - Per-Navigation State

@interface WCXNavContentPopState : NSObject
@property (nonatomic, weak) UINavigationController *nav;
@property (nonatomic, weak) UIGestureRecognizer *trackedRecognizer;
@property (nonatomic) BOOL hasRecordedHostBaseline;
@property (nonatomic) BOOL hostOriginalEnabled;
@property (nonatomic) BOOL pluginModifiedEnabled;
@property (nonatomic) BOOL targetAttached;
@property (nonatomic, strong) WCXContentPopGateGestureRecognizer *gateRecognizer;
@property (nonatomic, copy) NSString *lastDecisionReason;
@property (nonatomic) BOOL lastEligible;
@end

@implementation WCXNavContentPopState

- (void)detachGate {
    if (self.gateRecognizer) {
        [self.gateRecognizer.view removeGestureRecognizer:self.gateRecognizer];
        self.gateRecognizer = nil;
    }
}

- (void)detachObserverFromRecognizer:(UIGestureRecognizer *)recognizer {
    if (self.targetAttached && recognizer) {
        [recognizer removeTarget:self action:@selector(wcx_handleContentPopState:)];
    }
    self.targetAttached = NO;
}

- (void)restoreHostBehavior {
    UIGestureRecognizer *rec = self.trackedRecognizer ?: WCXSystemContentPopRecognizer(self.nav);
    BOOL hadMod = self.pluginModifiedEnabled;
    BOOL origEnabled = self.hostOriginalEnabled;
    [self detachGate];
    [self detachObserverFromRecognizer:rec];
    if (rec) {
        objc_setAssociatedObject(rec, &kWCXManagedContentPopMarkerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (self.pluginModifiedEnabled && self.hasRecordedHostBaseline) {
            if (rec.enabled != self.hostOriginalEnabled) {
                rec.enabled = self.hostOriginalEnabled;
            }
        }
    }
    if (hadMod || rec) {
        WCXDiagLog(@"contentPop",
                   [NSString stringWithFormat:@"restore:%p", (__bridge void *)self.nav],
                   1.0,
                   @"restored nav=%@ rec=%@ pluginModified=%@ restoredEnabled=%@",
                   NSStringFromClass(self.nav.class),
                   rec ? NSStringFromClass(rec.class) : @"nil",
                   hadMod ? @"YES" : @"NO",
                   origEnabled ? @"YES" : @"NO");
    }
    self.pluginModifiedEnabled = NO;
    self.hasRecordedHostBaseline = NO;
    self.trackedRecognizer = nil;
    self.lastEligible = NO;
    self.lastDecisionReason = @"disabled-restored";
}

static NSString *WCXGestureStateName(UIGestureRecognizerState st) {
    switch (st) {
        case UIGestureRecognizerStatePossible: return @"Possible";
        case UIGestureRecognizerStateBegan: return @"Began";
        case UIGestureRecognizerStateChanged: return @"Changed";
        case UIGestureRecognizerStateEnded: return @"Ended";
        case UIGestureRecognizerStateCancelled: return @"Cancelled";
        case UIGestureRecognizerStateFailed: return @"Failed";
        default: return @"Unknown";
    }
}

- (void)wcx_handleContentPopState:(UIGestureRecognizer *)recognizer {
    UIGestureRecognizerState st = recognizer.state;
    UINavigationController *nav = self.nav;
    if (st == UIGestureRecognizerStateBegan || st == UIGestureRecognizerStateEnded ||
        st == UIGestureRecognizerStateCancelled || st == UIGestureRecognizerStateFailed) {
        WCXDiagLog(@"contentPop", nil, 0,
                   @"gesture %@ state=%@ nav=%@ depth=%lu top=%@",
                   NSStringFromClass(recognizer.class),
                   WCXGestureStateName(st),
                   NSStringFromClass(nav.class),
                   (unsigned long)nav.viewControllers.count,
                   NSStringFromClass(nav.topViewController.class));
    }
    if (st != UIGestureRecognizerStateEnded && st != UIGestureRecognizerStateCancelled) {
        return;
    }
    if (!nav) return;
    __weak UINavigationController *weakNav = nav;
    id<UIViewControllerTransitionCoordinator> tc = nav.transitionCoordinator;
    if (tc) {
        [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            UINavigationController *strongNav = weakNav;
            WCXDiagLog(@"contentPop", nil, 0,
                       @"transitionCoordinator finished cancelled=%@ nav=%@ depth=%lu top=%@",
                       ctx.isCancelled ? @"YES" : @"NO",
                       NSStringFromClass(strongNav.class),
                       (unsigned long)strongNav.viewControllers.count,
                       NSStringFromClass(strongNav.topViewController.class));
            if (strongNav) {
                WCXContentPopSyncNavigationController(strongNav, ctx.isCancelled ? @"contentPop-cancelled" : @"contentPop-completed");
            }
            if (kWCXPostTransitionBlock) kWCXPostTransitionBlock();
        }];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            UINavigationController *strongNav = weakNav;
            if (strongNav) {
                WCXContentPopSyncNavigationController(strongNav, @"contentPop-settled");
            }
            if (kWCXPostTransitionBlock) kWCXPostTransitionBlock();
        });
    }
}

- (void)dealloc {
    UIGestureRecognizer *rec = _trackedRecognizer;
    if (_targetAttached && rec) {
        [rec removeTarget:self action:@selector(wcx_handleContentPopState:)];
    }
}

@end

static WCXNavContentPopState *WCXStateForNav(UINavigationController *nav, BOOL createIfMissing) {
    if (!nav) return nil;
    WCXNavContentPopState *state = objc_getAssociatedObject(nav, &kWCXNavContentPopStateKey);
    if (!state && createIfMissing) {
        state = [WCXNavContentPopState new];
        state.nav = nav;
        objc_setAssociatedObject(nav, &kWCXNavContentPopStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static void WCXTrackNav(UINavigationController *nav) {
    if (!nav) return;
    if (!kWCXTrackedNavs) kWCXTrackedNavs = [NSHashTable weakObjectsHashTable];
    [kWCXTrackedNavs addObject:nav];
}

#pragma mark - Public API

BOOL WCXIsContentPopGestureRecognizer(UIGestureRecognizer *gesture) {
    if (!gesture) return NO;
    return objc_getAssociatedObject(gesture, &kWCXManagedContentPopMarkerKey) != nil;
}

static void WCXSyncNavOnMain(UINavigationController *nav, NSString *reason) {
    if (!nav) return;
    WCXTrackNav(nav);

    BOOL featureEnabled = WCXConfigContentPopEnabled();
    WCXNavContentPopState *state = WCXStateForNav(nav, featureEnabled);
    if (!featureEnabled) {
        if (state) {
            [state restoreHostBehavior];
        }
        return;
    }

    UIGestureRecognizer *contentPop = WCXSystemContentPopRecognizer(nav);
    if (state.trackedRecognizer && state.trackedRecognizer != contentPop) {
        [state restoreHostBehavior];
    }

    NSString *decisionReason = nil;
    BOOL eligible = WCXEvaluateNavigationEligibility(nav, contentPop, &decisionReason);
    state.lastEligible = eligible;
    state.lastDecisionReason = decisionReason ?: @"unknown";

    if (!contentPop) {
        [state detachGate];
        WCXDiagLog(@"contentPop",
                   [NSString stringWithFormat:@"unavailable:%@:%@", NSStringFromClass(nav.class), decisionReason],
                   10.0,
                   @"nav=%@ skipped: %@ (iOS26=%@)",
                   NSStringFromClass(nav.class), decisionReason, WCXIsIOS26OrLater() ? @"YES" : @"NO");
        return;
    }

    if (!state.hasRecordedHostBaseline) {
        state.trackedRecognizer = contentPop;
        state.hostOriginalEnabled = contentPop.enabled;
        state.hasRecordedHostBaseline = YES;
        state.pluginModifiedEnabled = NO;
    }

    objc_setAssociatedObject(contentPop, &kWCXManagedContentPopMarkerKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (!state.targetAttached) {
        [contentPop addTarget:state action:@selector(wcx_handleContentPopState:)];
        state.targetAttached = YES;
    }

    if (eligible) {
        if (!contentPop.enabled) {
            contentPop.enabled = YES;
            state.pluginModifiedEnabled = YES;
        }
        if (!state.gateRecognizer || state.gateRecognizer.managedContentPop != contentPop || state.gateRecognizer.view != nav.view) {
            [state detachGate];
            WCXContentPopGateGestureRecognizer *gate = [[WCXContentPopGateGestureRecognizer alloc] initWithOwnerNav:nav contentPop:contentPop];
            [nav.view addGestureRecognizer:gate];
            state.gateRecognizer = gate;
        }
        WCXDiagLog(@"contentPop",
                   [NSString stringWithFormat:@"enabled:%@:%@", NSStringFromClass(nav.class), NSStringFromClass(nav.topViewController.class)],
                   5.0,
                   @"nav=%@ top=%@ depth=%lu enabled (reason=%@, hostOrig=%@, rec=%@, del=%@)",
                   NSStringFromClass(nav.class),
                   NSStringFromClass(nav.topViewController.class),
                   (unsigned long)nav.viewControllers.count,
                   reason ?: @"-",
                   state.hostOriginalEnabled ? @"YES" : @"NO",
                   NSStringFromClass(contentPop.class),
                   NSStringFromClass(contentPop.delegate.class) ?: @"nil");
    } else {
        // Only revert enabled if WE enabled it from a hostOriginalEnabled==NO baseline.
        // Never turn off a host that originally enabled contentPop itself.
        if (state.pluginModifiedEnabled && !state.hostOriginalEnabled && contentPop.enabled) {
            contentPop.enabled = NO;
            state.pluginModifiedEnabled = NO;
        }
        [state detachGate];
        WCXDiagLog(@"contentPop",
                   [NSString stringWithFormat:@"skip:%@:%@:%@", NSStringFromClass(nav.class), NSStringFromClass(nav.topViewController.class), decisionReason],
                   5.0,
                   @"nav=%@ top=%@ depth=%lu skipped (%@, trigger=%@)",
                   NSStringFromClass(nav.class),
                   NSStringFromClass(nav.topViewController.class) ?: @"nil",
                   (unsigned long)nav.viewControllers.count,
                   decisionReason,
                   reason ?: @"-");
    }
}

void WCXContentPopSyncNavigationController(UINavigationController *nav, NSString *reason) {
    if (!nav) return;
    if (NSThread.isMainThread) {
        WCXSyncNavOnMain(nav, reason);
    } else {
        __weak UINavigationController *weakNav = nav;
        dispatch_async(dispatch_get_main_queue(), ^{
            UINavigationController *strongNav = weakNav;
            if (strongNav) WCXSyncNavOnMain(strongNav, reason);
        });
    }
}

void WCXContentPopSyncAfterTransition(UINavigationController *nav, NSString *reason) {
    if (!nav) return;
    WCXContentPopSyncNavigationController(nav, reason);
    id<UIViewControllerTransitionCoordinator> tc = nav.transitionCoordinator;
    if (tc) {
        __weak UINavigationController *weakNav = nav;
        [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            UINavigationController *strongNav = weakNav;
            if (strongNav) {
                NSString *tag = [NSString stringWithFormat:@"%@-%@", reason ?: @"transition", ctx.isCancelled ? @"cancelled" : @"done"];
                WCXContentPopSyncNavigationController(strongNav, tag);
            }
            if (WCXConfigContentPopEnabled() && kWCXPostTransitionBlock) {
                kWCXPostTransitionBlock();
            }
        }];
    }
}

void WCXContentPopSyncAll(NSString *reason) {
    void (^work)(void) = ^{
        for (UINavigationController *nav in kWCXTrackedNavs.allObjects) {
            WCXSyncNavOnMain(nav, reason);
        }
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

static NSString *WCXContentPopDiagnosticSection(void) {
    NSMutableString *out = [NSMutableString string];
    BOOL ios26 = WCXIsIOS26OrLater();
    [out appendFormat:@"iOS 26+ API Available: %@\n", ios26 ? @"YES" : @"NO"];
    [out appendFormat:@"Feature Switch: %@\n", WCXConfigContentPopEnabled() ? @"ON" : @"OFF"];
    NSArray<UINavigationController *> *navs = kWCXTrackedNavs.allObjects;
    [out appendFormat:@"Tracked UINavigationControllers: %lu\n", (unsigned long)navs.count];
    for (UINavigationController *nav in navs) {
        UIGestureRecognizer *contentPop = WCXSystemContentPopRecognizer(nav);
        WCXNavContentPopState *state = WCXStateForNav(nav, NO);
        [out appendFormat:@"  - %@ | depth=%lu | top=%@ | contentPop=%@ (enabled=%@, del=%@) | edgeEnabled=%@ | decision=%@ | hostOrig=%@ | mod=%@ | gate=%@\n",
         NSStringFromClass(nav.class),
         (unsigned long)nav.viewControllers.count,
         NSStringFromClass(nav.topViewController.class) ?: @"nil",
         contentPop ? NSStringFromClass(contentPop.class) : @"nil",
         contentPop ? (contentPop.enabled ? @"YES" : @"NO") : @"n/a",
         contentPop.delegate ? NSStringFromClass(contentPop.delegate.class) : @"nil",
         nav.interactivePopGestureRecognizer ? (nav.interactivePopGestureRecognizer.enabled ? @"YES" : @"NO") : @"nil",
         state.lastDecisionReason ?: @"untracked",
         state.hasRecordedHostBaseline ? (state.hostOriginalEnabled ? @"YES" : @"NO") : @"n/a",
         state.pluginModifiedEnabled ? @"YES" : @"NO",
         state.gateRecognizer ? @"YES" : @"NO"];
    }
    return out;
}

void WCXContentPopInitialize(WCXContentPopPostTransitionBlock postTransitionBlock) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kWCXPostTransitionBlock = [postTransitionBlock copy];
        kWCXTrackedNavs = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:WCXConfigDidChangeNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            NSString *scope = note.userInfo[WCXConfigChangedScopeKey];
            if (!scope || [scope isEqualToString:WCXConfigScopeContentPop] || [scope isEqualToString:WCXConfigScopeAll]) {
                WCXContentPopSyncAll(@"config-changed");
            }
        }];
        WCXDiagRegisterSectionProvider(@"Navigation Content Pop (Feature A)", ^NSString *{
            return WCXContentPopDiagnosticSection();
        });
    });
}
