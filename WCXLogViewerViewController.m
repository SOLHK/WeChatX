#import "WCXLogViewerViewController.h"
#import "WCXDiagnostics.h"

void WCXPresentLogExportSheet(UIViewController *presenter, UIView *sourceView, UIBarButtonItem *barButtonItem) {
    if (!presenter || !presenter.isViewLoaded || !presenter.view.window) return;

    NSError *error = nil;
    NSURL *fileURL = WCXDiagCreateExportFileURL(&error);
    if (!fileURL) {
        NSString *msg = error.localizedDescription ?: @"无法写入临时日志文件。";
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"导出日志失败"
                                                                       message:msg
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
        return;
    }

    WCXDiagLog(@"diag", nil, 0, @"exported log file: %@", fileURL.lastPathComponent);

    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[ fileURL ]
                                                                        applicationActivities:nil];
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        if (barButtonItem) {
            pop.barButtonItem = barButtonItem;
        } else if (sourceView && sourceView.window) {
            pop.sourceView = sourceView;
            pop.sourceRect = sourceView.bounds;
        } else {
            pop.sourceView = presenter.view;
            pop.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
            pop.permittedArrowDirections = 0;
        }
    }
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@interface WCXLogViewerViewController ()
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UILabel *summaryLabel;
@end

@implementation WCXLogViewerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"运行日志与诊断";
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    UIBarButtonItem *exportItem = [[UIBarButtonItem alloc] initWithTitle:@"导出"
                                                                   style:UIBarButtonItemStyleDone
                                                                  target:self
                                                                  action:@selector(wcx_exportTapped:)];
    UIBarButtonItem *copyItem = [[UIBarButtonItem alloc] initWithTitle:@"复制"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(wcx_copyTapped)];
    self.navigationItem.rightBarButtonItems = @[ exportItem, copyItem ];

    UIView *headerBar = [UIView new];
    headerBar.backgroundColor = UIColor.secondarySystemBackgroundColor;
    headerBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:headerBar];

    UILabel *summary = [UILabel new];
    summary.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    summary.textColor = UIColor.secondaryLabelColor;
    summary.translatesAutoresizingMaskIntoConstraints = NO;
    [headerBar addSubview:summary];
    self.summaryLabel = summary;

    UIButton *refreshBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [refreshBtn setTitle:@"刷新" forState:UIControlStateNormal];
    refreshBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [refreshBtn addTarget:self action:@selector(wcx_reloadContent) forControlEvents:UIControlEventTouchUpInside];
    refreshBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [headerBar addSubview:refreshBtn];

    UIButton *clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [clearBtn setTitle:@"清空" forState:UIControlStateNormal];
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    clearBtn.tintColor = UIColor.systemRedColor;
    [clearBtn addTarget:self action:@selector(wcx_clearTapped) forControlEvents:UIControlEventTouchUpInside];
    clearBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [headerBar addSubview:clearBtn];

    UITextView *tv = [UITextView new];
    tv.editable = NO;
    tv.selectable = YES;
    tv.alwaysBounceVertical = YES;
    tv.backgroundColor = UIColor.systemBackgroundColor;
    tv.textColor = UIColor.labelColor;
    tv.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    tv.textContainerInset = UIEdgeInsetsMake(10, 10, 20, 10);
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:tv];
    self.textView = tv;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [headerBar.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [headerBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [headerBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [headerBar.heightAnchor constraintEqualToConstant:40.0],

        [summary.leadingAnchor constraintEqualToAnchor:headerBar.leadingAnchor constant:14.0],
        [summary.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],
        [summary.trailingAnchor constraintLessThanOrEqualToAnchor:refreshBtn.leadingAnchor constant:-8.0],

        [clearBtn.trailingAnchor constraintEqualToAnchor:headerBar.trailingAnchor constant:-14.0],
        [clearBtn.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],

        [refreshBtn.trailingAnchor constraintEqualToAnchor:clearBtn.leadingAnchor constant:-14.0],
        [refreshBtn.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],

        [tv.topAnchor constraintEqualToAnchor:headerBar.bottomAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [tv.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [self wcx_reloadContent];
}

- (void)wcx_reloadContent {
    self.summaryLabel.text = WCXDiagFormattedStorageSummary();
    self.textView.text = WCXDiagBuildSanitizedReport();
}

- (void)wcx_exportTapped:(UIBarButtonItem *)sender {
    WCXPresentLogExportSheet(self, nil, sender);
}

- (void)wcx_copyTapped {
    NSString *full = WCXDiagBuildSanitizedReport();
    UIPasteboard.generalPasteboard.string = full;
    [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制到剪贴板"
                                                                   message:@"完整脱敏诊断摘要与近期日志已复制；如需更长历史记录请点击右上角「导出」。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)wcx_clearTapped {
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"清空全部日志"
                                                                     message:@"将清空内存缓存和本地持久化日志文件，是否继续？"
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        WCXDiagClearEvents();
        [self wcx_reloadContent];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

@end
