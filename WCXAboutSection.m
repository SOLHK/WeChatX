#import "WCXAboutSection.h"
#import "WCXConfig.h"
#import "WCGSupportPanel.h"

static NSString *const kWCXForkRepoURL = @"https://github.com/SOLHK/WeChatX";
static NSString *const kWCXUpstreamRepoURL = @"https://github.com/5hux1n/WCTabBarGlass";

// Preserved verbatim from upstream WCTabBarGlass (author: Junhong / 5hux1n).
static NSString *const kUpstreamRepositoryURL = @"https://apt.mjh.im";
static NSString *const kUpstreamAuthorURL = @"https://mjh.im/";
static NSString *const kUpstreamTelegramURL = @"https://t.me/junhongdev";
static NSString *const kUpstreamCoffeeURL = @"alipays://platformapi/startapp?saId=10000007&qrcode=https%3A%2F%2Fqr.alipay.com%2Ffkx180736inoxop5mkbqh83%3F_s%3Dweb-other&launchKey=c7f8d186-3e05-4668-a7eb-8cf336c2108f-1780370320745";

#pragma mark - 工具

static void WCXAboutOpenURL(NSString *url, void (^failure)(void)) {
    NSURL *target = url.length ? [NSURL URLWithString:url] : nil;
    if (!target) {
        if (failure) failure();
        return;
    }
    [UIApplication.sharedApplication openURL:target options:@{} completionHandler:^(BOOL success) {
        if (!success && failure) dispatch_async(dispatch_get_main_queue(), failure);
    }];
}

static BOOL WCXAboutCanPresent(UIViewController *page) {
    return page && page.isViewLoaded && page.view.window && !page.presentedViewController;
}

static void WCXAboutAlert(UIViewController *page, NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!WCXAboutCanPresent(page)) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [page presentViewController:alert animated:YES completion:nil];
    });
}

static void WCXAboutToast(UIView *host, NSString *text) {
    if (!host || !text.length) return;
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
    label.layer.cornerRadius = 16;
    label.clipsToBounds = YES;
    CGSize size = [label sizeThatFits:CGSizeMake(host.bounds.size.width - 64, CGFLOAT_MAX)];
    label.frame = CGRectMake(0, 0, size.width + 32, size.height + 14);
    label.center = CGPointMake(CGRectGetMidX(host.bounds),
                               CGRectGetMaxY(host.bounds) - host.safeAreaInsets.bottom - 64);
    label.alpha = 0;
    [host addSubview:label];
    [UIView animateWithDuration:0.2 animations:^{ label.alpha = 1; } completion:^(BOOL done) {
        (void)done;
        [UIView animateWithDuration:0.25 delay:1.3 options:0 animations:^{ label.alpha = 0; }
                         completion:^(BOOL finished) {
            (void)finished;
            [label removeFromSuperview];
        }];
    }];
}

static void WCXAboutCopy(NSString *text, UIViewController *page, NSString *toast) {
    if (!text.length) return;
    UIPasteboard.generalPasteboard.string = text;
    [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    WCXAboutToast(page.view.window ?: page.view, toast);
}

static void WCXAboutPresentSheet(UIAlertController *sheet, UIViewController *page, UIView *source) {
    if (!WCXAboutCanPresent(page)) return;
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        if (source.window) {
            pop.sourceView = source;
            pop.sourceRect = source.bounds;
        } else {
            pop.sourceView = page.view;
            pop.sourceRect = CGRectMake(CGRectGetMidX(page.view.bounds), CGRectGetMidY(page.view.bounds), 1, 1);
            pop.permittedArrowDirections = 0;
        }
    }
    [page presentViewController:sheet animated:YES completion:nil];
}

static NSString *WCXAboutUpstreamRepoURL(void) {
    NSString *repo = kUpstreamRepositoryURL ?: @"";
    if (repo.length && ![repo containsString:@"://"]) repo = [@"https://" stringByAppendingString:repo];
    if (repo.length && ![repo hasSuffix:@"/"]) repo = [repo stringByAppendingString:@"/"];
    return repo;
}

#pragma mark - 文案

NSString *WCXAboutTitle(NSInteger item) {
    switch (item) {
        case kWCXForkRepoEntry: return @"WeChatX 仓库（二改维护）";
        case kWCXUpstreamRepoEntry: return @"上游 WCTabBarGlass 仓库";
        case kWCXUpstreamSourceEntry: return @"上游作者越狱源";
        case kWCXUpstreamTelegramEntry: return @"上游作者 Telegram";
        case kWCXUpstreamCoffeeEntry: return @"赞赏上游原作者 (Junhong)";
        default: return nil;
    }
}

NSString *WCXAboutSubtitle(NSInteger item) {
    switch (item) {
        case kWCXForkRepoEntry: return @"SOLHK/WeChatX";
        case kWCXUpstreamRepoEntry: return @"5hux1n/WCTabBarGlass";
        case kWCXUpstreamSourceEntry: return @"apt.mjh.im";
        case kWCXUpstreamTelegramEntry: return @"@junhongdev";
        case kWCXUpstreamCoffeeEntry: return @"支付宝 / 微信";
        default: return nil;
    }
}

#pragma mark - 面板

static void WCXAboutShowUpstreamCoffeeSheet(UIViewController *page, UIView *source) {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"赞赏上游原作者 Junhong ☕"
                                                                   message:@"底栏液态玻璃核心来自上游项目 WCTabBarGlass，赞赏直达原作者 Junhong。"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak UIViewController *weakPage = page;
    [sheet addAction:[UIAlertAction actionWithTitle:@"支付宝" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        WCXAboutOpenURL(kUpstreamCoffeeURL, ^{
            WCXAboutAlert(weakPage, @"无法打开支付宝", @"请确认已安装支付宝后重试。");
        });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"微信赞赏" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        void (^openReward)(void) = ^{
            if (!WCGOpenWechatReward(weakPage)) {
                WCXAboutAlert(weakPage, @"无法打开微信赞赏", @"当前微信版本未能打开赞赏页面。");
            }
        };
        dispatch_async(dispatch_get_main_queue(), ^{
            id<UIViewControllerTransitionCoordinator> transition = weakPage.presentedViewController.transitionCoordinator;
            if (![transition animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                if (!context.isCancelled) openReward();
            }]) {
                openReward();
            }
        });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    WCXAboutPresentSheet(sheet, page, source);
}

static NSString *WCXAboutIrisinAddURL(NSString *repo) {
    NSURLComponents *c = [NSURLComponents new];
    c.scheme = @"irisin";
    c.host = @"repository";
    c.path = @"/add";
    c.queryItems = @[ [NSURLQueryItem queryItemWithName:@"url" value:repo] ];
    return c.URL.absoluteString;
}

static void WCXAboutTryOpenSource(NSArray<NSString *> *urls, NSUInteger index, UIViewController *page) {
    if (index >= urls.count) {
        WCXAboutCopy(WCXAboutUpstreamRepoURL(), page, @"已复制上游源地址");
        return;
    }
    NSURL *url = [NSURL URLWithString:urls[index]];
    if (!url) {
        WCXAboutTryOpenSource(urls, index + 1, page);
        return;
    }
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
        if (success) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            WCXAboutTryOpenSource(urls, index + 1, page);
        });
    }];
}

static void WCXAboutOpenUpstreamSource(UIViewController *page) {
    NSString *repo = WCXAboutUpstreamRepoURL();
    if (!repo.length) return;
    WCXAboutTryOpenSource(@[
        [@"sileo://source/" stringByAppendingString:repo],
        WCXAboutIrisinAddURL(repo),
        [@"zbra://sources/add/" stringByAppendingString:repo],
    ], 0, page);
}

#pragma mark - 页脚

UIView *WCXAboutFooterView(void) {
    UIView *container = [UIView new];
    container.backgroundColor = UIColor.clearColor;

    UILabel *first = [UILabel new];
    first.text = [NSString stringWithFormat:@"WeChatX · v %@ · 二改维护：SOLHK", WCXVersion];
    first.font = [UIFont systemFontOfSize:12];
    first.textColor = UIColor.secondaryLabelColor;
    first.textAlignment = NSTextAlignmentCenter;
    first.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:first];

    UILabel *prefix = [UILabel new];
    prefix.text = @"基于 WCTabBarGlass (MIT) by ";
    prefix.font = [UIFont systemFontOfSize:12];
    prefix.textColor = UIColor.secondaryLabelColor;

    UIButton *author = [UIButton buttonWithType:UIButtonTypeSystem];
    [author setTitle:@"Junhong" forState:UIControlStateNormal];
    author.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    author.tintColor = UIColor.systemBlueColor;
    [author addAction:[UIAction actionWithHandler:^(UIAction *action) {
        (void)action;
        NSURL *url = [NSURL URLWithString:kUpstreamAuthorURL];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }] forControlEvents:UIControlEventTouchUpInside];

    UIStackView *second = [[UIStackView alloc] initWithArrangedSubviews:@[ prefix, author ]];
    second.axis = UILayoutConstraintAxisHorizontal;
    second.spacing = 0;
    second.alignment = UIStackViewAlignmentCenter;
    second.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:second];

    [NSLayoutConstraint activateConstraints:@[
        [first.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [first.topAnchor constraintEqualToAnchor:container.topAnchor constant:16],
        [second.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [second.topAnchor constraintEqualToAnchor:first.bottomAnchor constant:5],
        [second.bottomAnchor constraintLessThanOrEqualToAnchor:container.bottomAnchor constant:-8],
    ]];
    return container;
}

CGFloat WCXAboutFooterHeight(void) { return 72; }

#pragma mark - 点击

void WCXAboutHandleTapFromView(NSInteger item, UIViewController *page, UIView *sourceView) {
    switch (item) {
        case kWCXForkRepoEntry:
            WCXAboutOpenURL(kWCXForkRepoURL, nil);
            return;
        case kWCXUpstreamRepoEntry:
            WCXAboutOpenURL(kWCXUpstreamRepoURL, nil);
            return;
        case kWCXUpstreamTelegramEntry:
            WCXAboutOpenURL(kUpstreamTelegramURL, nil);
            return;
        case kWCXUpstreamSourceEntry:
            WCXAboutOpenUpstreamSource(page);
            return;
        case kWCXUpstreamCoffeeEntry:
            WCXAboutShowUpstreamCoffeeSheet(page, sourceView);
            return;
        default:
            return;
    }
}
