# WeChatX

基于上游项目 [5hux1n/WCTabBarGlass](https://github.com/5hux1n/WCTabBarGlass) 二改开发的微信 iOS 增强插件。

- **当前版本**：`1.0.0~beta1`
- **上游基线**：[5hux1n/WCTabBarGlass](https://github.com/5hux1n/WCTabBarGlass) `main` @ `0332e4473a7a1da0129a93a9ba9b8b3af6a291ae`（版本 `1.0.3+11~dev1`）
- **上游原作者**：Junhong（`5hux1n`）
- **WeChatX 二改维护**：SOLHK（[SOLHK/WeChatX](https://github.com/SOLHK/WeChatX)）
- **许可证**：[MIT](LICENSE)（完整保留上游 MIT 许可证与原版权声明）

---

## 功能说明

三项能力在设置页中**完全独立控制**，关闭底栏玻璃不影响另外两项设置。

### 1. 底栏玻璃（继承自上游 WCTabBarGlass）

完整保留上游核心能力与默认外观：

- 在支持的 iOS 26 环境中启用系统原生液态玻璃底栏，其余环境使用仿玻璃效果。
- 保留微信原有图标、文字标签与未读角标，支持隐藏文字标签及调整动画时长、透明度和模糊程度。
- 支持点击和底栏内部横滑切换标签，适配浅色/深色模式、转场快照、前后台恢复及关闭后恢复原状。
- 保留双指长按底栏约半秒、微信设置页（`NewSettingViewController`）及 `WCPluginsMgr` 插件管理入口（统一显示为 `WeChatX`）。
- 自动无损迁移旧版 `com.mjh.wctabbarglass.*` 玻璃参数至 `com.solhk.wechatx.glass.*`，不清空已有用户配置。

### 2. 原生内容区右滑返回（WeChatX 新增，默认关闭）

- **设置位置**：`WeChatX` -> `导航增强` -> `原生内容区右滑返回`（默认关闭，开启后持久化）。
- **实现方式**：
  - 使用 iOS 26+ 公开只读 API `UINavigationController.interactiveContentPopGestureRecognizer`，不自建/替换该属性，不读取系统私有 `_targets`，不清空或替换系统返回手势 `delegate`，不接管微信 `navigationController.delegate`。
  - 在真实 `UINavigationController`（覆盖 `MMUINavigationController` 及其他标准导航容器）的生命周期与转场完成后按需同步，不在 `UIView.layoutSubviews` 中安装或轮询手势。
  - 通过只作用于受管 `contentPop` 的轻量协调门控手势 `WCXContentPopGateGestureRecognizer` 处理冲突区优先级，且不全局放开 `simultaneousRecognition` 或批量改写 `UIScrollView`：
    - 底栏内部横滑（`WCTabBarView` / `MMTabBar` / `WCGNativeTabBar` / `UITabBar`）优先切换标签。
    - 滑块、开关、分段控件、输入栏、键盘、文本编辑/选区、地图、水平翻页、未到达首边缘（区分 LTR/RTL）的横向列表、`WKWebView.canGoBack == YES`、以及子视图自定义 `UIPanGestureRecognizer` 保持原有优先级。
    - 根页面（`viewControllers.count <= 1`）、Modal 弹出中、小程序容器（`WA*`）、特殊媒体/全屏/VoIP/扫描/自定义转场页以及宿主 `shouldInteractivePop` / `m_bInteractivePopEnabled` 为 `NO` 或 `interactivePopGestureRecognizer.enabled == NO` 的页面保持原行为。
  - 记录宿主原始 `enabled` 基线：关闭开关时仅撤销本插件修改的状态并移除门控与观察者，不会误关宿主原本已启用的返回能力。
  - iOS 26 以下或系统返回 `nil` 时保留原行为并写入限频诊断日志。
  - 交互返回完成或半程取消后通过 `transitionCoordinator` 回调同步导航栈状态与玻璃底栏布局。

### 3. 隐藏“邀请朋友开通账号”（WeChatX 新增，默认关闭）

> **当前状态：邀请入口适配待运行时定位（真机验证待完成）**

- **设置位置**：`WeChatX` -> `界面净化` -> `隐藏邀请朋友开通账号`（默认关闭，开启后持久化）。
- **识别与安全边界**：
  - 不读取手机号、不修改地区或账号状态，不全局隐藏含“邀请/朋友”的文本，不按颜色或固定坐标判断，不触碰聊天正文、普通会话 cell、置顶/折叠会话、搜索栏或整体 `contentInset`。
  - 基于公开微信历史头文件确认的 `NewMainFrameViewController` 结构（`m_tableView`、`m_inviteFriendFooterView`、`initFooterView`、`showInviteFriendList`）实施严格多信号保守匹配：仅当目标位于 `NewMainFrameViewController` 的 `tableFooterView` 内且通过 `m_inviteFriendFooterView` 或 `showInviteFriendList` + 限定文案锚点 `"邀请朋友开通账号"` 验证时，才隐藏视觉/点击热区/无障碍聚焦并折叠自身高度占位。
  - 支持主线程即时生效与关闭后按宿主当前实际状态恢复；若宿主已不再显示该入口，绝不根据旧缓存重新制造入口。
  - **若当前运行微信版本已将该入口重构出 `m_inviteFriendFooterView` / `tableFooterView`**：插件不会猜测删除未知视图，而是记录未匹配原因。用户可进入 `WeChatX` -> `适配诊断` -> `查看 / 复制适配诊断报告`，按需导出**严格脱敏**的结构摘要（仅包含微信/iOS 版本、`NewMainFrameViewController` 及 `tableFooterView`/末尾 section footer/底部同级候选视图的类名、父视图链、frame、约束摘要、控件 action 与锚点命中布尔标记；**不含**聊天正文、联系人、手机号、账号标识或截图）。

### 4. 运行日志记录与导出（WeChatX 新增）

- **设置位置**：`WeChatX` -> `日志与适配诊断`
  - **记录运行日志**（开关，Beta 版默认开启，可随时关闭）：通过后台串行 I/O 队列将插件全模块事件持久化写入应用缓存目录 `Library/Caches/WeChatX/Logs/wechatx.log`（满 2 MB 自动单次轮转至 `wechatx.prev.log`，磁盘总上限约 4 MB，不阻塞主线程、不逐帧刷屏）。
  - **记录范围**：涵盖插件启动/初始化与权限校验（`core`/`session`）、旧配置迁移与开关/参数变更（`config`/`settings`）、前后台生命周期（`lifecycle`）、底栏玻璃安装/恢复/横滑与转场快照（`glass`）、原生内容区返回的适用性判断/门控拦截/放行/手势状态与转场完成（`contentPop`）、主会话列表邀请入口生命周期/命中或未匹配原因与脱敏结构树快照（`inviteHide`/`inviteStruct`）。
  - **查看日志与诊断详情**：内置等宽字体滚动查看器（支持刷新、复制、清空、右上角一键导出）。
  - **导出日志文件 (.log)**：合并实时脱敏结构快照与完整持久化日志历史，生成 `WeChatX-Log-YYYYMMDD-HHmmss.log` 并拉起系统原生 `UIActivityViewController` 分享面板（支持 AirDrop、存储到“文件”等）。
  - **隐私边界**：日志与导出文件均严格脱敏，**不采集**聊天正文、联系人、手机号、账号标识或截图。

---

## 模块结构

全部源码编译进同一个 `WeChatX.dylib`，沿用上游 Theos + Logos `internal` 方案（无额外 Hook 运行时依赖）：

| 文件 | 职责 |
| --- | --- |
| `Tweak.x` | 底栏玻璃核心逻辑、设置入口注册、导航/主界面生命周期钩子与 `%ctor` 初始化（开发构建跳过 `P_TRACED` 便于调试） |
| `WCXConfig.h/.m` | 稳定配置键、旧 `com.mjh.wctabbarglass.*` 无损迁移、分作用域变更通知 |
| `WCXSettingsViewController.h/.m` | `WeChatX` 统一设置页及同 dylib `WCXSettingsMethodsAreLocal()` 校验 |
| `WCXLogViewerViewController.h/.m` | 运行日志/诊断滚动查看器与系统原生 `.log` 分享导出面板 |
| `WCXAboutSection.h/.m` | 关于与支持页（明确区分上游原作者 Junhong 与二改维护者 SOLHK，完整保留原作者赞赏与越狱源信息） |
| `WCGSupportPanel.h/.m`、`WCGWechatRewardCode.h` | 保留自上游原作者的微信赞赏支持面板与数据 |
| `WCXContentPopManager.h/.m` | 功能 A：iOS 26+ 原生内容区右滑返回状态管理、适用性判断与门控协调 |
| `WCXInviteHideManager.h/.m` | 功能 B：主会话列表邀请入口保守识别、隐藏/恢复与按需脱敏结构诊断 |
| `WCXDiagnostics.h/.m` | 全模块限频日志、2 MB×2 自动轮转持久化文件存储、脱敏结构诊断与 `.log` 导出 |
| `Artwork.S`、`Artwork/Rim.png` | 上游玻璃边框资源 |

---

## 编译与 CI 构建

仓库包含 GitHub Actions 工作流 [`.github/workflows/build.yml`](.github/workflows/build.yml)，在 `macos-26`（Xcode 26 + iOS 26 SDK + Theos）上执行：

1. **上游基线验证**：检出上游原始提交 `0332e4473a7a1da0129a93a9ba9b8b3af6a291ae` 并验证 `WCTabBarGlass` Rootless 构建通过。
2. **WeChatX Rootless Release**（iOS 15.0+，`arm64` / `arm64e`）：
   ```bash
   make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless
   ```
3. **WeChatX Rootful Release**（iOS 14.0+，`arm64` / `arm64e`）：
   ```bash
   make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=
   ```
4. **WeChatX Rootless Debug 开发构建**（启用 `DEBUG=1` / `WCX_DEV_BUILD=1`，允许附着调试器）：
   ```bash
   make clean stage DEBUG=1 THEOS_PACKAGE_SCHEME=rootless
   ```

> **构建范围说明**：
> - 标准 Theos CI 实际产出 Rootless `.deb` / `WeChatX.dylib`、Rootful `.deb` / `WeChatX.dylib` 以及 Debug `WeChatX-debug.dylib`。
> - **RootHide 版本未在当前 CI 构建**（需要 RootHide 专用版 Theos；Makefile 中已保留 `THEOS_PACKAGE_SCHEME=roothide` 规则供本地 RootHide Theos 构建）。
> - `.deb` 编译通过仅证明 Mach-O 与打包结构有效，不代表自动兼容所有非越狱 IPA 注入方式，也不替代真机运行验证。

---

## 验证状态

- **已通过（CI 编译与产物校验）**：上游基线构建、WeChatX Rootless/Rootful Release 与 Debug 编译、`-Werror=unguarded-availability-new` 校验、`arm64 + arm64e` 架构校验、`otool -L` 依赖检查（无额外 Hook 依赖）、`dpkg-deb` 包信息检查。
- **待真机验证**：
  - iOS 26+ 真机微信内容区慢拖/快滑/半程取消/连续返回、根页面与特殊容器隔离、底栏横滑与横向内容优先级、LTR/RTL、转场后玻璃/角标/安全区一致性、关闭恢复及 iOS < 26 回退。
  - 当前微信版本主会话列表底部“邀请朋友开通账号”的真实运行时组件定位（若已脱离 `m_inviteFriendFooterView` / `tableFooterView`，需收集脱敏适配诊断报告补充精准适配）、隐藏占位与关闭恢复、消息刷新/前后台/复用/切换账号回归。
  - 三项开关独立组合切换与重启持久化回归。

---

## 版权与隐私声明

- 本项目遵循 [MIT License](LICENSE)，保留原项目 [WCTabBarGlass](https://github.com/5hux1n/WCTabBarGlass) 作者 Junhong（`5hux1n`）的版权声明、上游来源及赞赏信息，未将上游功能宣称为原创。
- 仓库、CI 日志与诊断输出均不包含私人聊天截图、聊天正文、联系人、手机号或账号标识。
- 仅用于学习研究。
