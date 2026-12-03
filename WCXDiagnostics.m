#import "WCXDiagnostics.h"
#import "WCXConfig.h"
#import "WCXSettingsViewController.h"
#import <os/lock.h>
#import <os/log.h>

static const NSUInteger kWCXMaxLogEntries = 100;
static const NSUInteger kWCXMaxLineLength = 320;
static const NSUInteger kWCXMaxThrottleKeys = 128;

static os_unfair_lock kWCXDiagLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSString *> *kWCXDiagEvents = nil;
static NSMutableDictionary<NSString *, NSNumber *> *kWCXDiagLastLoggedAt = nil;
static NSMutableArray<NSString *> *kWCXDiagProviderOrder = nil;
static NSMutableDictionary<NSString *, WCXDiagSectionProviderBlock> *kWCXDiagProviders = nil;

static os_log_t WCXDiagOSLog(void) {
    static os_log_t logger = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        logger = os_log_create("com.solhk.wechatx", "diagnostics");
    });
    return logger;
}

static void WCXDiagEnsureStorageLocked(void) {
    if (!kWCXDiagEvents) kWCXDiagEvents = [NSMutableArray arrayWithCapacity:kWCXMaxLogEntries];
    if (!kWCXDiagLastLoggedAt) kWCXDiagLastLoggedAt = [NSMutableDictionary dictionaryWithCapacity:32];
    if (!kWCXDiagProviderOrder) kWCXDiagProviderOrder = [NSMutableArray arrayWithCapacity:8];
    if (!kWCXDiagProviders) kWCXDiagProviders = [NSMutableDictionary dictionaryWithCapacity:8];
}

void WCXDiagLog(NSString *category, NSString *eventKey, NSTimeInterval minInterval, NSString *format, ...) {
    if (!format.length) return;
    CFTimeInterval now = CFAbsoluteTimeGetCurrent();

    if (eventKey.length && minInterval > 0) {
        os_unfair_lock_lock(&kWCXDiagLock);
        WCXDiagEnsureStorageLocked();
        NSNumber *last = kWCXDiagLastLoggedAt[eventKey];
        if (last && (now - last.doubleValue) < minInterval) {
            os_unfair_lock_unlock(&kWCXDiagLock);
            return;
        }
        if (kWCXDiagLastLoggedAt.count >= kWCXMaxThrottleKeys) {
            [kWCXDiagLastLoggedAt removeAllObjects];
        }
        kWCXDiagLastLoggedAt[eventKey] = @(now);
        os_unfair_lock_unlock(&kWCXDiagLock);
    }

    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    if (message.length > kWCXMaxLineLength) {
        message = [[message substringToIndex:kWCXMaxLineLength] stringByAppendingString:@"..."];
    }

    static NSDateFormatter *formatter = nil;
    static dispatch_once_t fmtOnce;
    dispatch_once(&fmtOnce, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss";
    });

    NSString *safeCategory = category.length ? category : @"core";
    NSString *timestamp = nil;
    @synchronized(formatter) {
        timestamp = [formatter stringFromDate:[NSDate date]];
    }
    NSString *entry = [NSString stringWithFormat:@"[%@][%@] %@", timestamp ?: @"--:--:--", safeCategory, message];

    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    if (kWCXDiagEvents.count >= kWCXMaxLogEntries) {
        [kWCXDiagEvents removeObjectAtIndex:0];
    }
    [kWCXDiagEvents addObject:entry];
    os_unfair_lock_unlock(&kWCXDiagLock);

    os_log_info(WCXDiagOSLog(), "%{public}@", entry);
}

void WCXDiagRegisterSectionProvider(NSString *sectionName, WCXDiagSectionProviderBlock provider) {
    if (!sectionName.length || !provider) return;
    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    if (!kWCXDiagProviders[sectionName]) {
        [kWCXDiagProviderOrder addObject:sectionName];
    }
    kWCXDiagProviders[sectionName] = [provider copy];
    os_unfair_lock_unlock(&kWCXDiagLock);
}

void WCXDiagClearEvents(void) {
    os_unfair_lock_lock(&kWCXDiagLock);
    [kWCXDiagEvents removeAllObjects];
    [kWCXDiagLastLoggedAt removeAllObjects];
    os_unfair_lock_unlock(&kWCXDiagLock);
}

NSString *WCXDiagBuildSanitizedReport(void) {
    NSMutableString *report = [NSMutableString string];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *appShort = info[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *appBuild = info[@"CFBundleVersion"] ?: @"unknown";
    NSString *iosVersion = UIDevice.currentDevice.systemVersion ?: @"unknown";
    BOOL isRTL = UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
#if defined(WCX_DEV_BUILD) && WCX_DEV_BUILD
    NSString *buildKind = @"dev (debugger allowed)";
#else
    NSString *buildKind = @"release";
#endif

    [report appendString:@"=== WeChatX Sanitized Diagnostic Report ===\n"];
    [report appendFormat:@"WeChatX: %@ (%@)\n", WCXVersion, buildKind];
    [report appendFormat:@"Upstream Base: WCTabBarGlass %@ (%@)\n", WCXUpstreamVersion, [WCXUpstreamCommit substringToIndex:7]];
    [report appendFormat:@"Host WeChat: %@ (%@)\n", appShort, appBuild];
    [report appendFormat:@"iOS: %@ | Layout: %@ | ReduceTransparency: %@ | ReduceMotion: %@\n",
     iosVersion,
     isRTL ? @"RTL" : @"LTR",
     UIAccessibilityIsReduceTransparencyEnabled() ? @"YES" : @"NO",
     UIAccessibilityIsReduceMotionEnabled() ? @"YES" : @"NO"];
    [report appendFormat:@"Switches: glass=%@ hideTabLabels=%@ contentPop=%@ hideInvite=%@ settingsLocal=%@\n",
     WCXConfigGlassEnabled() ? @"ON" : @"OFF",
     WCXConfigHideTabLabels() ? @"ON" : @"OFF",
     WCXConfigContentPopEnabled() ? @"ON" : @"OFF",
     WCXConfigHideInviteFriendEnabled() ? @"ON" : @"OFF",
     WCXSettingsMethodsAreLocal() ? @"YES" : @"NO"];

    NSArray<NSString *> *order = nil;
    NSDictionary<NSString *, WCXDiagSectionProviderBlock> *providers = nil;
    NSArray<NSString *> *events = nil;

    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    order = [kWCXDiagProviderOrder copy];
    providers = [kWCXDiagProviders copy];
    events = [kWCXDiagEvents copy];
    os_unfair_lock_unlock(&kWCXDiagLock);

    for (NSString *sectionName in order) {
        WCXDiagSectionProviderBlock block = providers[sectionName];
        if (!block) continue;
        [report appendFormat:@"\n--- %@ ---\n", sectionName];
        NSString *body = block();
        if (body.length) {
            [report appendString:body];
            if (![body hasSuffix:@"\n"]) [report appendString:@"\n"];
        } else {
            [report appendString:@"(empty)\n"];
        }
    }

    [report appendFormat:@"\n--- Recent Events (%lu) ---\n", (unsigned long)events.count];
    if (events.count == 0) {
        [report appendString:@"(no recent events)\n"];
    } else {
        for (NSString *line in events) {
            [report appendFormat:@"%@\n", line];
        }
    }
    [report appendString:@"=== End Report (No chat text/contacts/phone/account IDs collected) ===\n"];
    return report;
}
