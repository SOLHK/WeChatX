#import <UIKit/UIKit.h>

typedef NSString * _Nonnull (^WCXDiagSectionProviderBlock)(void);

void WCXDiagLog(NSString *category, NSString *eventKey, NSTimeInterval minInterval, NSString *format, ...) NS_FORMAT_FUNCTION(4, 5);
void WCXDiagRegisterSectionProvider(NSString *sectionName, WCXDiagSectionProviderBlock provider);
NSString *WCXDiagBuildSanitizedReport(void);
void WCXDiagClearEvents(void);
