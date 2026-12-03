#import <UIKit/UIKit.h>

typedef NSString *(^WCXDiagSectionProviderBlock)(void);

void WCXDiagStartSession(void);
void WCXDiagLog(NSString *category, NSString *eventKey, NSTimeInterval minInterval, NSString *format, ...) NS_FORMAT_FUNCTION(4, 5);
void WCXDiagLogMultiline(NSString *category, NSString *eventKey, NSTimeInterval minInterval, NSString *header, NSString *multilineBody);
void WCXDiagRegisterSectionProvider(NSString *sectionName, WCXDiagSectionProviderBlock provider);

NSString *WCXDiagBuildSanitizedReport(void);
NSString *WCXDiagReadCombinedLogs(NSUInteger maxBytes);
NSURL *WCXDiagCreateExportFileURL(NSError **errorOut);
unsigned long long WCXDiagTotalLogFileBytes(void);
NSUInteger WCXDiagInMemoryEventCount(void);
NSString *WCXDiagFormattedStorageSummary(void);
void WCXDiagClearEvents(void);
