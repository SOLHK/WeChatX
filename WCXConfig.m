#import "WCXConfig.h"
#import "WCXDiagnostics.h"
#import <math.h>

NSNotificationName const WCXConfigDidChangeNotification = @"com.solhk.wechatx.configDidChange";
NSString *const WCXConfigChangedScopeKey = @"scope";
NSString *const WCXConfigScopeGlass = @"glass";
NSString *const WCXConfigScopeContentPop = @"contentPop";
NSString *const WCXConfigScopeInviteHide = @"inviteHide";
NSString *const WCXConfigScopeLogging = @"logging";
NSString *const WCXConfigScopeAll = @"all";

static NSString *const kWCXMigrationDoneKey = @"com.solhk.wechatx.migration.legacyGlassV1";

static NSString *const kWCXGlassEnabledKey = @"com.solhk.wechatx.glass.enabled";
static NSString *const kWCXGlassHideLargeTextKey = @"com.solhk.wechatx.glass.hideLargeText";
static NSString *const kWCXGlassDurationKey = @"com.solhk.wechatx.glass.duration";
static NSString *const kWCXGlassTransparencyKey = @"com.solhk.wechatx.glass.transparency";
static NSString *const kWCXGlassBlurKey = @"com.solhk.wechatx.glass.blur";

static NSString *const kWCXContentPopEnabledKey = @"com.solhk.wechatx.nav.contentPopEnabled";
static NSString *const kWCXHideInviteFriendEnabledKey = @"com.solhk.wechatx.ui.hideInviteFriendEnabled";
static NSString *const kWCXLoggingEnabledKey = @"com.solhk.wechatx.diag.loggingEnabled";

static NSString *const kLegacyGlassEnabledKey = @"com.mjh.wctabbarglass.enabled";
static NSString *const kLegacyGlassHideLargeTextKey = @"com.mjh.wctabbarglass.hideLargeText";
static NSString *const kLegacyGlassDurationKey = @"com.mjh.wctabbarglass.duration";
static NSString *const kLegacyGlassTransparencyKey = @"com.mjh.wctabbarglass.transparency";
static NSString *const kLegacyGlassBlurKey = @"com.mjh.wctabbarglass.blur";

static const float kWCXGlassMin[] = { 0.0f, 0.0f, 0.0f };
static const float kWCXGlassMax[] = { 0.6f, 1.0f, 1.0f };
static const float kWCXGlassDef[] = { 0.4f, 0.4f, 0.6f };

static NSString *WCXGlassKey(WCXGlassParameter parameter) {
    switch (parameter) {
        case WCXGlassDuration: return kWCXGlassDurationKey;
        case WCXGlassTransparency: return kWCXGlassTransparencyKey;
        case WCXGlassBlur: return kWCXGlassBlurKey;
        default: return nil;
    }
}

static void WCXPostConfigChange(NSString *scope) {
    void (^notify)(void) = ^{
        [NSNotificationCenter.defaultCenter postNotificationName:WCXConfigDidChangeNotification
                                                          object:nil
                                                        userInfo:@{ WCXConfigChangedScopeKey: scope ?: WCXConfigScopeAll }];
    };
    if (NSThread.isMainThread) notify();
    else dispatch_async(dispatch_get_main_queue(), notify);
}

void WCXConfigEnsureMigrated(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if ([defaults boolForKey:kWCXMigrationDoneKey]) return;

        NSDictionary<NSString *, NSString *> *legacyToNew = @{
            kLegacyGlassEnabledKey: kWCXGlassEnabledKey,
            kLegacyGlassHideLargeTextKey: kWCXGlassHideLargeTextKey,
            kLegacyGlassDurationKey: kWCXGlassDurationKey,
            kLegacyGlassTransparencyKey: kWCXGlassTransparencyKey,
            kLegacyGlassBlurKey: kWCXGlassBlurKey,
        };
        NSMutableArray<NSString *> *migrated = [NSMutableArray array];
        for (NSString *legacyKey in legacyToNew) {
            NSString *newKey = legacyToNew[legacyKey];
            if ([defaults objectForKey:newKey] == nil) {
                id legacyValue = [defaults objectForKey:legacyKey];
                if (legacyValue != nil) {
                    [defaults setObject:legacyValue forKey:newKey];
                    [migrated addObject:newKey];
                }
            }
        }
        [defaults setBool:YES forKey:kWCXMigrationDoneKey];
        if (migrated.count > 0) {
            WCXDiagLog(@"config", @"legacy-migration", 0, @"migrated %lu legacy WCTabBarGlass keys: [%@]",
                       (unsigned long)migrated.count, [migrated componentsJoinedByString:@", "]);
        }
    });
}

BOOL WCXConfigGlassEnabled(void) {
    WCXConfigEnsureMigrated();
    return [NSUserDefaults.standardUserDefaults boolForKey:kWCXGlassEnabledKey];
}

void WCXConfigSetGlassEnabled(BOOL enabled) {
    WCXConfigEnsureMigrated();
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kWCXGlassEnabledKey];
    WCXDiagLog(@"config", nil, 0, @"set glassEnabled=%@", enabled ? @"ON" : @"OFF");
    WCXPostConfigChange(WCXConfigScopeGlass);
}

BOOL WCXConfigHideTabLabels(void) {
    WCXConfigEnsureMigrated();
    return [NSUserDefaults.standardUserDefaults boolForKey:kWCXGlassHideLargeTextKey];
}

void WCXConfigSetHideTabLabels(BOOL hidden) {
    WCXConfigEnsureMigrated();
    [NSUserDefaults.standardUserDefaults setBool:hidden forKey:kWCXGlassHideLargeTextKey];
    WCXDiagLog(@"config", nil, 0, @"set hideTabLabels=%@", hidden ? @"ON" : @"OFF");
    WCXPostConfigChange(WCXConfigScopeGlass);
}

CGFloat WCXConfigGlassMinimum(WCXGlassParameter parameter) {
    if (parameter < 0 || parameter >= WCXGlassParameterCount) return 0.0;
    return kWCXGlassMin[parameter];
}

CGFloat WCXConfigGlassMaximum(WCXGlassParameter parameter) {
    if (parameter < 0 || parameter >= WCXGlassParameterCount) return 1.0;
    return kWCXGlassMax[parameter];
}

CGFloat WCXConfigGlassDefault(WCXGlassParameter parameter) {
    if (parameter < 0 || parameter >= WCXGlassParameterCount) return 0.0;
    return kWCXGlassDef[parameter];
}

CGFloat WCXConfigGlassValue(WCXGlassParameter parameter) {
    WCXConfigEnsureMigrated();
    if (parameter < 0 || parameter >= WCXGlassParameterCount) return 0.0;
    NSString *key = WCXGlassKey(parameter);
    id saved = key ? [NSUserDefaults.standardUserDefaults objectForKey:key] : nil;
    if (![saved respondsToSelector:@selector(doubleValue)]) return kWCXGlassDef[parameter];
    double value = [saved doubleValue];
    return isfinite(value) ? MIN(kWCXGlassMax[parameter], MAX(kWCXGlassMin[parameter], value)) : kWCXGlassDef[parameter];
}

void WCXConfigSetGlassValue(WCXGlassParameter parameter, CGFloat value) {
    WCXConfigEnsureMigrated();
    if (parameter < 0 || parameter >= WCXGlassParameterCount) return;
    double clamped = isfinite(value) ? MIN(kWCXGlassMax[parameter], MAX(kWCXGlassMin[parameter], value)) : kWCXGlassDef[parameter];
    NSString *key = WCXGlassKey(parameter);
    if (key) {
        [NSUserDefaults.standardUserDefaults setFloat:(float)clamped forKey:key];
        WCXDiagLog(@"config", key, 0.35, @"set %@=%.3f (%@)", key, clamped, WCXConfigGlassDisplayValue(parameter, (CGFloat)clamped));
        WCXPostConfigChange(WCXConfigScopeGlass);
    }
}

NSString *WCXConfigGlassDisplayValue(WCXGlassParameter parameter, CGFloat value) {
    if (parameter == WCXGlassTransparency || parameter == WCXGlassBlur) {
        return [NSString stringWithFormat:@"%.0f%%", value * 100.0];
    }
    if (parameter == WCXGlassDuration) {
        return [NSString stringWithFormat:@"%.0f ms", value * 1000.0];
    }
    return [NSString stringWithFormat:@"%.0f pt", value];
}

void WCXConfigResetGlassDefaults(void) {
    WCXConfigEnsureMigrated();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    for (WCXGlassParameter p = WCXGlassDuration; p < WCXGlassParameterCount; p++) {
        NSString *key = WCXGlassKey(p);
        if (key) [defaults removeObjectForKey:key];
    }
    [defaults removeObjectForKey:kWCXGlassHideLargeTextKey];
    WCXDiagLog(@"config", nil, 0, @"reset glass defaults (preserved glassEnabled=%@, contentPop=%@, hideInvite=%@)",
               WCXConfigGlassEnabled() ? @"ON" : @"OFF",
               WCXConfigContentPopEnabled() ? @"ON" : @"OFF",
               WCXConfigHideInviteFriendEnabled() ? @"ON" : @"OFF");
    WCXPostConfigChange(WCXConfigScopeGlass);
}

BOOL WCXConfigContentPopEnabled(void) {
    WCXConfigEnsureMigrated();
    return [NSUserDefaults.standardUserDefaults boolForKey:kWCXContentPopEnabledKey];
}

void WCXConfigSetContentPopEnabled(BOOL enabled) {
    WCXConfigEnsureMigrated();
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kWCXContentPopEnabledKey];
    WCXDiagLog(@"config", nil, 0, @"set contentPopEnabled=%@", enabled ? @"ON" : @"OFF");
    WCXPostConfigChange(WCXConfigScopeContentPop);
}

BOOL WCXConfigHideInviteFriendEnabled(void) {
    WCXConfigEnsureMigrated();
    return [NSUserDefaults.standardUserDefaults boolForKey:kWCXHideInviteFriendEnabledKey];
}

void WCXConfigSetHideInviteFriendEnabled(BOOL enabled) {
    WCXConfigEnsureMigrated();
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kWCXHideInviteFriendEnabledKey];
    WCXDiagLog(@"config", nil, 0, @"set hideInviteFriendEnabled=%@", enabled ? @"ON" : @"OFF");
    WCXPostConfigChange(WCXConfigScopeInviteHide);
}

BOOL WCXConfigLoggingEnabled(void) {
    WCXConfigEnsureMigrated();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id saved = [defaults objectForKey:kWCXLoggingEnabledKey];
    if (saved == nil) return YES; // Default ON in beta builds so startup and runtime behavior are captured immediately.
    return [defaults boolForKey:kWCXLoggingEnabledKey];
}

void WCXConfigSetLoggingEnabled(BOOL enabled) {
    WCXConfigEnsureMigrated();
    if (!enabled) {
        WCXDiagLog(@"config", nil, 0, @"set loggingEnabled=OFF");
    }
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kWCXLoggingEnabledKey];
    if (enabled) {
        WCXDiagLog(@"config", nil, 0, @"set loggingEnabled=ON");
    }
    WCXPostConfigChange(WCXConfigScopeLogging);
}
