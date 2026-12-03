#import <UIKit/UIKit.h>

#define WCXVersion @"1.0.0~beta1"
#define WCXUpstreamVersion @"1.0.3+11~dev1"
#define WCXUpstreamCommit @"0332e4473a7a1da0129a93a9ba9b8b3af6a291ae"

typedef NS_ENUM(NSInteger, WCXGlassParameter) {
    WCXGlassDuration = 0,
    WCXGlassTransparency,
    WCXGlassBlur,
    WCXGlassParameterCount
};

FOUNDATION_EXPORT NSNotificationName const WCXConfigDidChangeNotification;
FOUNDATION_EXPORT NSString *const WCXConfigChangedScopeKey;
FOUNDATION_EXPORT NSString *const WCXConfigScopeGlass;
FOUNDATION_EXPORT NSString *const WCXConfigScopeContentPop;
FOUNDATION_EXPORT NSString *const WCXConfigScopeInviteHide;
FOUNDATION_EXPORT NSString *const WCXConfigScopeLogging;
FOUNDATION_EXPORT NSString *const WCXConfigScopeAll;

void WCXConfigEnsureMigrated(void);

BOOL WCXConfigGlassEnabled(void);
void WCXConfigSetGlassEnabled(BOOL enabled);

BOOL WCXConfigHideTabLabels(void);
void WCXConfigSetHideTabLabels(BOOL hidden);

CGFloat WCXConfigGlassMinimum(WCXGlassParameter parameter);
CGFloat WCXConfigGlassMaximum(WCXGlassParameter parameter);
CGFloat WCXConfigGlassDefault(WCXGlassParameter parameter);
CGFloat WCXConfigGlassValue(WCXGlassParameter parameter);
void WCXConfigSetGlassValue(WCXGlassParameter parameter, CGFloat value);
NSString *WCXConfigGlassDisplayValue(WCXGlassParameter parameter, CGFloat value);
void WCXConfigResetGlassDefaults(void);

BOOL WCXConfigContentPopEnabled(void);
void WCXConfigSetContentPopEnabled(BOOL enabled);

BOOL WCXConfigHideInviteFriendEnabled(void);
void WCXConfigSetHideInviteFriendEnabled(BOOL enabled);

BOOL WCXConfigLoggingEnabled(void);
void WCXConfigSetLoggingEnabled(BOOL enabled);
