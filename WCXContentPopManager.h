#import <UIKit/UIKit.h>

typedef void (^WCXContentPopPostTransitionBlock)(void);

void WCXContentPopInitialize(WCXContentPopPostTransitionBlock postTransitionBlock);
void WCXContentPopSyncNavigationController(UINavigationController *nav, NSString *reason);
void WCXContentPopSyncAfterTransition(UINavigationController *nav, NSString *reason);
void WCXContentPopSyncAll(NSString *reason);
BOOL WCXIsContentPopGestureRecognizer(UIGestureRecognizer *gesture);
