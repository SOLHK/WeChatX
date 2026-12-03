#import "WCXSettingsViewController.h"
#import "WCXConfig.h"
#import "WCXAboutSection.h"
#import "WCXDiagnostics.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <ptrauth.h>

typedef NS_ENUM(NSInteger, WCXSettingsSection) {
    WCXSettingsSectionGlass = 0,
    WCXSettingsSectionNavigation,
    WCXSettingsSectionCleanup,
    WCXSettingsSectionDiagnostics,
    WCXSettingsSectionAbout,
    WCXSettingsSectionCount
};

typedef NS_ENUM(NSInteger, WCXToggleTag) {
    WCXToggleGlassEnabled = 100,
    WCXToggleHideTabLabels = 101,
    WCXToggleContentPopEnabled = 200,
    WCXToggleHideInviteFriendEnabled = 300
};

BOOL WCXSettingsMethodsAreLocal(void) {
    Dl_info plugin, method;
    if (!dladdr(ptrauth_strip(&WCXSettingsMethodsAreLocal, ptrauth_key_function_pointer), &plugin)) return NO;
    for (NSString *name in @[ @"slider:", @"toggle:", @"tableView:didSelectRowAtIndexPath:" ]) {
        SEL sel = NSSelectorFromString(name);
        if (!class_getInstanceMethod(WCXSettingsViewController.class, sel)) return NO;
        IMP imp = class_getMethodImplementation(WCXSettingsViewController.class, sel);
        if (!dladdr(ptrauth_strip(imp, ptrauth_key_function_pointer), &method) || method.dli_fbase != plugin.dli_fbase) {
            return NO;
        }
    }
    return YES;
}

@implementation WCXSettingsViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WeChatX";
    self.tableView.estimatedRowHeight = 52.0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return WCXSettingsSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch (section) {
        case WCXSettingsSectionGlass: return WCXGlassParameterCount + 3;
        case WCXSettingsSectionNavigation: return 1;
        case WCXSettingsSectionCleanup: return 1;
        case WCXSettingsSectionDiagnostics: return 1;
        case WCXSettingsSectionAbout: return WCXAboutRowCount;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch (section) {
        case WCXSettingsSectionGlass: return @"底栏玻璃";
        case WCXSettingsSectionNavigation: return @"导航增强";
        case WCXSettingsSectionCleanup: return @"界面净化";
        case WCXSettingsSectionDiagnostics: return @"适配诊断";
        case WCXSettingsSectionAbout: return @"关于与支持";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == WCXSettingsSectionNavigation) {
        BOOL ios26 = NO;
        if (@available(iOS 26.0, *)) ios26 = YES;
        if (ios26) {
            return @"在支持的页面中，从屏幕中间向右滑动返回上一页。需要 iOS 26 或更高版本。该开关独立于底栏玻璃。";
        }
        return @"在支持的页面中，从屏幕中间向右滑动返回上一页。需要 iOS 26 或更高版本（当前系统低于 iOS 26，开启后仅保留设置，不改动宿主返回行为）。";
    }
    if (section == WCXSettingsSectionCleanup) {
        return @"隐藏会话列表底部的邀请入口。该开关独立于底栏玻璃与内容区返回。若当前微信版本结构变化未匹配，可点击下方适配诊断导出脱敏结构报告。";
    }
    return nil;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == WCXSettingsSectionAbout) return WCXAboutFooterView();
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == WCXSettingsSectionAbout) return WCXAboutFooterHeight();
    return UITableViewAutomaticDimension;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (indexPath.section == WCXSettingsSectionAbout) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.textLabel.text = WCXAboutTitle(indexPath.row);
        cell.detailTextLabel.text = WCXAboutSubtitle(indexPath.row);
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (indexPath.section == WCXSettingsSectionDiagnostics) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text = @"查看 / 复制适配诊断报告";
        cell.detailTextLabel.text = @"按需采集系统与界面结构摘要，不含聊天正文、联系人、手机号或账号标识";
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.detailTextLabel.numberOfLines = 0;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.detailTextLabel.numberOfLines = 0;

    if (indexPath.section == WCXSettingsSectionNavigation) {
        cell.textLabel.text = @"原生内容区右滑返回";
        cell.detailTextLabel.text = @"使用 iOS 26+ 原生交互式内容区返回手势";
        UISwitch *toggle = [UISwitch new];
        toggle.tag = WCXToggleContentPopEnabled;
        toggle.on = WCXConfigContentPopEnabled();
        [toggle addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }

    if (indexPath.section == WCXSettingsSectionCleanup) {
        cell.textLabel.text = @"隐藏邀请朋友开通账号";
        cell.detailTextLabel.text = @"隐藏主会话列表底部的邀请入口及自身占位";
        UISwitch *toggle = [UISwitch new];
        toggle.tag = WCXToggleHideInviteFriendEnabled;
        toggle.on = WCXConfigHideInviteFriendEnabled();
        [toggle addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }

    // WCXSettingsSectionGlass
    if (indexPath.row == 0 || indexPath.row == 1) {
        BOOL isHideLarge = (indexPath.row == 1);
        cell.textLabel.text = isHideLarge ? @"隐藏底栏文字标签" : @"启用底栏玻璃";
        UISwitch *toggle = [UISwitch new];
        toggle.tag = isHideLarge ? WCXToggleHideTabLabels : WCXToggleGlassEnabled;
        toggle.on = isHideLarge ? WCXConfigHideTabLabels() : WCXConfigGlassEnabled();
        [toggle addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    } else if (indexPath.row == WCXGlassParameterCount + 2) {
        cell.textLabel.text = @"恢复默认参数";
        cell.textLabel.textColor = self.view.tintColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else {
        WCXGlassParameter p = (WCXGlassParameter)(indexPath.row - 2);
        cell.textLabel.text = @[ @"换页动画时长", @"玻璃透明度", @"模糊程度" ][p];
        CGFloat val = WCXConfigGlassValue(p);
        cell.detailTextLabel.text = WCXConfigGlassDisplayValue(p, val);
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 132, 36)];
        slider.minimumValue = (float)WCXConfigGlassMinimum(p);
        slider.maximumValue = (float)WCXConfigGlassMaximum(p);
        slider.value = (float)val;
        slider.tag = p;
        slider.accessibilityLabel = cell.textLabel.text;
        [slider addTarget:self action:@selector(slider:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = slider;
    }
    return cell;
}

- (void)toggle:(UISwitch *)sender {
    switch (sender.tag) {
        case WCXToggleGlassEnabled:
            WCXConfigSetGlassEnabled(sender.on);
            break;
        case WCXToggleHideTabLabels:
            WCXConfigSetHideTabLabels(sender.on);
            break;
        case WCXToggleContentPopEnabled:
            WCXConfigSetContentPopEnabled(sender.on);
            break;
        case WCXToggleHideInviteFriendEnabled:
            WCXConfigSetHideInviteFriendEnabled(sender.on);
            break;
        default:
            break;
    }
}

- (void)slider:(UISlider *)sender {
    WCXGlassParameter p = (WCXGlassParameter)sender.tag;
    WCXConfigSetGlassValue(p, sender.value);
    NSIndexPath *path = [NSIndexPath indexPathForRow:(NSInteger)p + 2 inSection:WCXSettingsSectionGlass];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
    cell.detailTextLabel.text = WCXConfigGlassDisplayValue(p, sender.value);
}

- (void)wcx_presentDiagnosticsReport {
    NSString *report = WCXDiagBuildSanitizedReport();
    NSString *preview = report.length > 1400 ? [[report substringToIndex:1400] stringByAppendingString:@"\n...(完整内容请点击复制)"] : report;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"WeChatX 适配诊断"
                                                                   message:preview
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制完整报告" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        UIPasteboard.generalPasteboard.string = report;
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"清空日志缓存" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        WCXDiagClearEvents();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == WCXSettingsSectionGlass && indexPath.row == WCXGlassParameterCount + 2) {
        WCXConfigResetGlassDefaults();
        [tableView reloadSections:[NSIndexSet indexSetWithIndex:WCXSettingsSectionGlass] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    if (indexPath.section == WCXSettingsSectionDiagnostics) {
        [self wcx_presentDiagnosticsReport];
        return;
    }
    if (indexPath.section == WCXSettingsSectionAbout) {
        WCXAboutHandleTapFromView(indexPath.row, self, [tableView cellForRowAtIndexPath:indexPath]);
    }
}

@end
