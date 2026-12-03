#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, WCXAboutRow) {
    kWCXForkRepoEntry = 0,
    kWCXUpstreamRepoEntry,
    kWCXUpstreamSourceEntry,
    kWCXUpstreamTelegramEntry,
    kWCXUpstreamCoffeeEntry,
    WCXAboutRowCount
};

NSString *WCXAboutTitle(NSInteger item);
NSString *WCXAboutSubtitle(NSInteger item);
void WCXAboutHandleTapFromView(NSInteger item, UIViewController *page, UIView *source);
UIView *WCXAboutFooterView(void);
CGFloat WCXAboutFooterHeight(void);
