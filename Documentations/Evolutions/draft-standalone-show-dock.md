# Draft - 独立版可以让 Dock 露在 Launchpad 上面

- **状态**: In Progress
- **作者**: JH
- **创建日期**: 2026-12-26
- **最后更新**: 2026-12-26
- **所属愿景**: 无
- **关联提案**: [不注入 Dock 的独立版 Launchpad](0002-standalone-launchpad.md)（当时把「让 Dock 浮在界面上方」列为做不到，本提案推翻这一条）、[独立版不再给 Dock 留位置，网格铺到屏幕底边](0020-standalone-fills-dock-strip.md)（选项关着时仍照它）
- **实现分支 / PR**: `feature/standalone-show-dock`
- **配套文档**: 待定 —— 落地时登记实现说明 [独立版](../Internal/StandaloneLaunchpad.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

独立版「Launchpad」的设置里多一个开关「Keep the Dock Visible:」，默认关。打开后，Launchpad 显示时 Dock 露在它上面，能点、能右键，图标网格给 Dock 让出一条，菜单栏随界面淡出，与 macOS 15 的样子一致；打开文件夹时 Dock 滑走。关着时与现在完全一样：窗口盖住整块屏幕，网格铺到底边。注入版没有变化，仍然不需要关 SIP。

## 动机

- **macOS 15 的 Launchpad 上面一直有 Dock。** 点 Dock 里的 App 就切过去，Launchpad 随之收起。独立版把 Dock 整个盖住（窗口层级 27，Dock 是 20，`StandaloneSpringboardWindow.swift:13`），用户要切到 Dock 里的 App 只能先收起界面。
- **当初不做，是因为判断做不到。** 0002 的非目标写着「让 Dock 浮在界面上方：独立 App 改不了 Dock 窗口的层级」。这句话本身没错，但漏了反过来的做法：不动 Dock，把自己的窗口放到 Dock 下面一层。
- **已有同类 App 这样做并发布了。** LaunchpadRevived 不关 SIP，窗口放在层级 19，Dock 就露在上面（见前期调研）。

## 前期调研

### 窗口层级

2026-12-26 用 `CGWindowListCopyWindowInfo` 在三台机器上只读查得：

| 窗口 | 27.2.1（开发机、测试 MacBook） | 26.6.2（虚拟机） |
|---|---|---|
| Dock（铺满整块屏幕，只有 Dock 栏那一块收事件） | 20 | 20 |
| 通知中心（横幅） | 23 | 当时没有显示 |
| 菜单栏 | 24 | 24 |
| 状态栏图标 | 画在菜单栏窗口里 | 25，控制中心的一组独立窗口 |

所以窗口放到 19 就在 Dock 下面，又在普通窗口（0）和浮动窗口（3、8）上面；代价是菜单栏与状态栏图标也会露在上面，要另想办法藏掉。

### 菜单栏怎么藏

- **公开接口做不到只藏菜单栏。** `NSApplication.PresentationOptions` 的 `hideMenuBar` 单独用会抛异常（AppKit 27.2 的报错原文：`NSApplicationPresentationHideMenuBar specified without NSApplicationPresentationHideDock`）；`autoHideMenuBar` 只是自动隐藏，指针碰到屏幕顶边菜单栏又会出来。
- **SkyLight（系统窗口服务的私有框架）导出的 `SLSSetMenuBarSystemOverrideAlpha` 可以。** 签名是 `(连接, 空间编号, Float 不透明度)`，空间编号 0 表示所有空间，不透明度为负表示撤销；`SLSResetMenuBarSystemOverrideAlphas(连接)` 全部撤销。26.6 与 27.2 的 dyld shared cache 里都有，客户端代码逐条相同（27.2 `0x182A250CC`、`0x182A2511C`；26.6 `0x18708D32C`、`0x18708D37C`），只发一条单向 Mach 消息，可以在任何线程调。
- **不查权限。** 窗口服务器一侧（27.2 `__CGXSetMenuBarSystemOverrideAlpha` `0x182935CD0`，26.6 `0x186FAC3E0`）从头到尾没有 entitlement 判断，只要求调用者有一个活着的连接。
- **状态栏图标一起变。** 它改完菜单栏窗口后，再走一遍该空间的状态栏图标逐个设不透明度（`update_menu_bar_alpha_on_space`，27.2 `0x182935F04`，26.6 `0x186FAC67C`），所以 26 上单独的那组窗口也会淡掉。
- **透明以后不挡点击。** 窗口服务器做命中判断时，不透明度低于 0.05 的窗口直接跳过（27.2 `_WSWindowHitTest` `0x1829FF380`，26.6 `0x1870691DC`），点击落到下面的 Launchpad 窗口。
- **App 崩溃、被杀时自动恢复。** 这个覆盖经 `WSConnectionTrackOverrideImpl` 记在调用者的连接上，连接一断，窗口服务器就执行登记的撤销动作，并写日志 `Clearing override '_CGXSetMenuBarSystemOverrideAlpha' set by … due to connection death`。两个系统都有这条日志字串。

以上都是读反汇编得出的，还没有在测试机上由独立版实际调用过；落地步骤的检查点会验。

### 前人怎么做的

LaunchpadRevived（`github.com/nfzerox/LaunchpadRevived`，提交 `3eaec13`）从 macOS 26 beta 的 Dock 反编译出 Launchpad 再改写成独立 App：

- 窗口层级 `kCGDockWindowLevel - 1`，即 19；菜单栏用上面同一个 SkyLight 函数，60 Hz 定时器逐步改不透明度。
- 文件夹打开时设 `NSApplicationPresentationHideDock`，关闭时还原。
- 它的仓库没有许可证，代码又来自反编译 Apple 的二进制，所以只借鉴做法，不抄代码。

### 现状代码里相关的地方

- **给不给 Dock 留位置已经由宿主说了算**：`SpringboardHost.reservesDockRoom`（`Hosting/SpringboardHost.swift:36`），独立版恒答 `false`；答 `true` 时网格照 15 的公式让出 Dock 的厚度（默认 79 点）再加 30 点间隙，这条路注入版一直在用。
- **Dock 该露该藏，控制器已经算好了**：`SpringboardController.updateDockVisibility()`（`Interface/SpringboardController.swift:212`）在显示、开合文件夹、退场时把 `SpringboardDockVisibility` 交给宿主，独立版的实现是空的。
- **收起的几条路都够用**：点 Dock 里的别的 App，它被激活，`applicationDidResignActive` 收起界面。只有点 Launchpad 自己的图标例外：App 本来就在前台，收到的是 `applicationShouldHandleReopen`，现在一律当作「打开」（`StandaloneLaunchpad.swift`），界面开着时没有反应。
- **落在 Dock 上的点击不经过我们**：Dock 是另一个进程、窗口在上面，窗口服务器直接把事件给它，所以宿主的 `isOnDock` 照旧答 `false`。
- **看门狗只会撤窗口**：主线程卡住 3 秒后，`StandaloneWatchdog` 在自己的线程上把窗口撤下，不知道菜单栏的事。
- **图标按网格算出的大小提前渲染**：`SpringboardController.prefetchIcons(onDisplay:)`。留不留 Dock 的位置会改变图标大小（1920×1080 上 120 与 128 点），拨动开关后要重新预取一次。

## 提议方案

### 三种摆法

一个设置加上 Dock 自己的「自动隐藏」，决定这次显示用哪种摆法：

| 摆法 | 什么时候 | 窗口层级 | 菜单栏 | 网格给 Dock 留位置 |
|---|---|---|---|---|
| 盖住（`covered`） | 开关关着，或系统里没有藏菜单栏的函数 | 27 | 被窗口盖住 | 不留 |
| 露出（`visible`） | 开关开着，Dock 一直显示 | 19 | 淡出 | 照 15 留 |
| 边缘唤出（`revealedAtEdge`） | 开关开着，Dock 设了自动隐藏 | 19 | 淡出 | 不留 |

- 窗口建好时定下摆法，这次显示中途不变；设置的改动下次打开生效，与别的开关一样。
- Dock 设了自动隐藏时，指针移到屏幕边 Dock 才出来，出来就在 Launchpad 上面。15 会强制让它露出来，那要在 Dock 进程里调它自己的方法，独立版做不到；替用户改掉自动隐藏的偏好不可取。

### 菜单栏

- 界面进场时菜单栏跟着淡出，用进场动画的时长；开始退场时淡入，用退场动画的时长。窗口撤下时无条件撤销覆盖，不管淡入走到哪。
- 进场没走完就收起时，菜单栏从当时的不透明度淡入，不跳。退场没走完又打开时，旧窗口先撤下、菜单栏随它恢复，再跟着新窗口从头淡出，与界面自己的做法一致。
- 看门狗撤窗口时一并恢复菜单栏，并在下次打开之前不许再改：否则主线程缓过来后，没走完的淡出会在界面已经不在时又把菜单栏藏掉。
- 覆盖对所有空间生效，不分显示器。

### Dock

- 文件夹从开始打开到开始关闭，Dock 滑走，与 15 和注入版相同；两种文件夹样式都这样。用公开的 `NSApplication.PresentationOptions.hideDock`，它只在 App 处于前台时有效，切走就自动失效。
- 露出或边缘唤出时，界面开着再点一次 Launchpad 自己的 Dock 图标就收起。盖住时照旧不理会。

### 设置

- 独立版设置窗口在「Open at Login」下面加一行「Keep the Dock Visible:」，写进独立版自己的偏好 `StandaloneShowsDock`。它不进 `com.apple.dock`：那四个样式开关是两版共用的，这一个只有独立版有意义。
- 拨动后立即按新的网格重新预取图标。

### 非目标

- **把 App 从 Launchpad 拖进 Dock 固定**：现在的拖动是界面自己画的，跨进程要换成系统拖放，改动大，另起提案（见后续项）。
- **强制露出自动隐藏的 Dock**：理由见上文「三种摆法」。
- **多显示器上只藏 Launchpad 那块屏的菜单栏**：见后续项。
- **注入版**：Dock 本来就露在上面，不动。

## 改动地图

路径省略 `LaunchpadAwakenerPackage/`；`Standalone/` 指 `Sources/LaunchpadAwakenerStandaloneCore/`，`Springboard/` 指 `Sources/LaunchpadAwakenerSpringboardCore/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Standalone/StandaloneDockPlacement.swift` · `StandaloneDockPlacement` | 新增 | 三种摆法的枚举；由设置、自动隐藏、有没有藏菜单栏的函数推出摆法；各摆法的窗口层级、留不留位置、藏不藏菜单栏、对 Dock 显隐的 `PresentationOptions` | 规则集中一处，纯值类型好测 | 1 |
| 同上 · `StandaloneDockPreference` | 新增 | 读写 `StandaloneShowsDock`，缺省为关 | 设置窗口与宿主读同一处 | 1 |
| `Standalone/StandaloneMenuBar.swift` · `StandaloneMenuBar` | 新增 | 菜单栏的淡出、淡入、立即恢复、看门狗恢复 | 要跨线程、要防止卡死后又藏掉，单独成类 | 1 |
| `Springboard/System/SkyLightBridge.swift` · `SkyLightBridge` | 修改 | 加 `canSetMenuBarAlpha`、`setMenuBarAlpha(_:)` | 窗口服务器的私有函数都在这里按名字解析；解析不到就退回盖住 | 1 |
| `Standalone/StandaloneSpringboardWindow.swift` · `StandaloneSpringboardWindow` | 修改 | 构造时收下摆法、按它定层级；`orderIn` 开始淡出，`releaseKeyFocus` 开始淡入，`orderOut` 恢复；自检说明写出摆法 | 窗口与菜单栏同进同退 | 2 |
| `Standalone/StandaloneSpringboardHost.swift` · `StandaloneSpringboardHost` | 修改 | 记下这次窗口的摆法，文件夹开着时藏不藏 Dock、再次打开时收不收起都问它；`reservesDockRoom`、`makeWindow` 按摆法答；`setDockVisibility` 设 `presentationOptions`；`isOnDock`、`dockDropTarget` 的注释改准 | 宿主的回答不再恒定 | 2 |
| `Standalone/StandaloneWatchdog.swift` · `StandaloneWatchdog` | 修改 | 撤窗口后调 `StandaloneMenuBar.shared.restoreAfterHang()` | 卡死时菜单栏也要回来 | 2 |
| `Standalone/StandaloneLaunchpad.swift` · `StandaloneApplicationDelegate` | 修改 | `applicationShouldHandleReopen` 按摆法与是否显示决定打开还是收起 | 点自己的 Dock 图标能收起 | 2 |
| 同上 · `StandaloneLaunchpad` | 修改 | 自检多写一行：设置、自动隐藏、摆法、有没有藏菜单栏的函数；`setKeepsDockVisible(_:)` 写偏好并重新预取图标 | 不上屏也能核对；设置窗口只管界面 | 2、3 |
| `Standalone/StandaloneSettings.swift` · `StandaloneSettingsViewController` | 修改 | 加一行开关与悬停提示；拨动后调 `setKeepsDockVisible(_:)`；窗口出现时读回 | 设置入口 | 3 |
| `Standalone/StandaloneEnvironment.swift` · `StandaloneEnvironment` | 修改 | 加 `dockHidesAutomatically`；`dockGeometry(onDisplay:)` 的注释改准 | 读 Dock 的 `autohide` | 1、2 |
| `Springboard/Hosting/SpringboardHost.swift`、`Interface/SpringboardMetrics.swift`、`Interface/SpringboardFolderMetrics.swift` | 修改 | 只改注释：`reservesDockRoom`、`setPassesPointerEventsThrough`、`dockThickness` 与文件夹面板里「窗口盖住 Dock」的说法 | 独立版不再总是盖住 | 2 |
| `Tests/LaunchpadAwakenerStandaloneCoreTests/StandaloneDockPlacementTests.swift` | 新增 | 摆法规则、再次打开的规则、偏好缺省值 | 行为清单 | 1、2 |
| `Tests/LaunchpadAwakenerStandaloneCoreTests/StandaloneMenuBarTests.swift` | 新增 | 淡入淡出的取值、恢复、看门狗恢复后不再改；用记录下来的不透明度，不碰真菜单栏 | 行为清单 | 1 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SkyLightMenuBarTests.swift` | 新增 | 两个函数在本机解析得到；只调「撤销」，看不出变化 | 升级系统后函数没了能发现 | 1 |
| `Tests/LaunchpadAwakenerStandaloneCoreTests/StandaloneHostTests.swift` | 修改 | 「宿主不给 Dock 留位置」改成照设置回答；加「显示期间改设置不改这次的摆法」 | 原断言写死 `false` | 2 |
| `Tests/LaunchpadAwakenerStandaloneCoreTests/StandaloneInputMethodTests.swift` | 修改 | `StandaloneSpringboardWindow.windowLevel` 换成摆法的层级，27 与 19 各测一次 | 静态常量没了 | 2 |
| `Documentations/Internal/StandaloneLaunchpad.md` | 修改 | 新增「露出 Dock」一段；改「窗口盖住一切」「网格不给 Dock 留位置」「已知降级」「验证」 | 文档与代码同批 | 3 |
| `Documentations/Internal/LaunchpadReplica.md` | 修改 | 三处「独立版盖住了 Dock」的说法 | 不再总成立 | 3 |
| `Documentations/Glossary.md` | 修改 | 新术语「Dock 的摆法」；「独立版」词条改准 | 代码与文档都用它 | 3 |
| `Documentations/Internal/AutomaticUpdates.md` | 修改 | 独立版打开时的窗口层级 | 不再总是 27 | 3 |
| `README.md`（仓库根） | 修改 | 对照表「拖进 Dock」一行的理由、独立版的设置与「盖住整块屏幕」一句 | 现在的说法不再总成立 | 3 |
| `CLAUDE.md` | 修改 | 独立版的介绍补上这个设置与偏好键；看门狗也恢复菜单栏 | 同上 | 3 |

## 架构图

类型与依赖：

```text
  LaunchpadAwakenerStandaloneCore
+   StandaloneDockPreference          UserDefaults.standard "StandaloneShowsDock"
+   StandaloneDockPlacement           covered | visible | revealedAtEdge
+     <- StandaloneDockPreference.showsDock
+     <- StandaloneEnvironment.dockHidesAutomatically      (com.apple.dock "autohide")
+     <- SkyLightBridge.canSetMenuBarAlpha
+   StandaloneMenuBar                 fade out / fade in / restore / restoreAfterHang
+     -> SkyLightBridge.setMenuBarAlpha(_:)
~   StandaloneSpringboardWindow       level from placement, drives StandaloneMenuBar
~   StandaloneSpringboardHost         reservesDockRoom, makeWindow, setDockVisibility
~   StandaloneWatchdog                -> StandaloneMenuBar.restoreAfterHang()
~   StandaloneApplicationDelegate     reopen: show or hide
~   StandaloneLaunchpad               setKeepsDockVisible: preference, prefetchIcons
~   StandaloneSettingsViewController  -> StandaloneLaunchpad.setKeepsDockVisible
  LaunchpadAwakenerSpringboardCore
~   SkyLightBridge                    + canSetMenuBarAlpha, + setMenuBarAlpha(_:)
    SpringboardController             unchanged
    SpringboardMetrics                unchanged
```

一次显示的流程（露出时）：

```text
  SpringboardController.show
    host.reservesDockRoom                 -> true            grid keeps 79 + 30 pt clear
    host.makeWindow                       -> level 19        below the Dock (20)
    window.orderIn
+     StandaloneMenuBar.fadeOut           1 -> 0 over the entrance
    host.setDockVisibility(.keptVisible)
  folder opens
    host.setDockVisibility(.hidden)
+     NSApp.presentationOptions = [.hideDock]                Dock slides away
  folder closes
    host.setDockVisibility(.keptVisible)
+     NSApp.presentationOptions = []                         Dock slides back
  click on another app's Dock icon
    applicationDidResignActive -> SpringboardController.hide
  click on Launchpad's own Dock icon
+   applicationShouldHandleReopen -> hide (was: ignored)
  SpringboardController.hide
    window.releaseKeyFocus
+     StandaloneMenuBar.fadeIn            0 -> 1 over the exit
    window.orderOut
+     StandaloneMenuBar.restore           override cleared

  Ways the menu bar comes back without the main thread
+   main thread hangs 3 s  -> StandaloneWatchdog -> restoreAfterHang, held until the next showing
    app crashes or is killed -> window server clears the override with the connection
```

## 界面原型图

露出时的 Launchpad（1920×1080，Dock 在下方、默认大小；数字与注入版同一公式）：

```text
┌─ screen 1920 x 1080 ────────────────────────────────────────────────────┐
│ ~ menu bar: Window Server, level 24, faded to 0                         │
│ ┌─ ~ StandaloneSpringboardWindow (level 19) ──────────────────────────┐ │
│ │                 [ search field ]                                    │ │
│ │  ~ page grid  1510 x 871, cells 215 x 174, icons 120                │ │
│ │     o  o  o  o  o  o  o     (5 rows x 7 columns)                    │ │
│ │                      . . o . .   page dots                          │ │
│ │  30 pt gap                                                          │ │
│ │  79 pt left for the Dock                                            │ │
│ │        ┌─ the real Dock: process Dock, level 20 ──────────┐         │ │
│ │        │ clicks and right-clicks go to it                 │         │ │
│ │        └──────────────────────────────────────────────────┘         │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────────────────┘
```

设置窗口：

```text
┌─ StandaloneSettingsWindowController : XiblessWindowController ──┐
│ Launchpad Settings                                              │
├─ ~ StandaloneSettingsViewController (width 380) ────────────────┤
│ FormView > FormSectionView                                      │
│ ┌─────────────────────────────────────────────────────────────┐ │
│ │ Show Launchpad:                          [ Record Shortcut ]│ │
│ │ Open at Login                                         ( o ) │ │
│ │ + Keep the Dock Visible:                              ( o ) │ │
│ │ iOS Opening Animation:                                ( o ) │ │
│ │ iOS Folders:                                          ( o ) │ │
│ │ Glass:                                                ( o ) │ │
│ │ iOS Badges and Second Hand:                           ( o ) │ │
│ │ Check for Updates Automatically:                      ( o ) │ │
│ │ Updates:                                      [ Check Now ] │ │
│ └─────────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────────┘
```

```text
  StandaloneSettingsWindowController : XiblessWindowController<NSWindow>
~   StandaloneSettingsViewController : XiblessViewController<XiblessView>
      FormView
        FormSectionView
          FormRowView "Show Launchpad:"          KeyboardShortcuts.RecorderCocoa
          FormRowView "Open at Login"            openAtLoginSwitch : NSSwitch
+         FormRowView "Keep the Dock Visible:"   toolTip
+           dockSwitch : NSSwitch                value: StandaloneDockPreference.showsDock
+                                                action: StandaloneLaunchpad.setKeepsDockVisible(_:)
          FormRowView x 4                        the four style switches
          FormRowView x 2                        updates
```

## 详细设计

```swift
// StandaloneDockPlacement.swift

/// Whether the Dock stays in sight over the standalone springboard: the settings' "Keep the Dock Visible".
/// Off until the user turns it on. Read each time the springboard shows.
enum StandaloneDockPreference {
    static let key = "StandaloneShowsDock"

    static func showsDock(in userDefaults: UserDefaults = .standard) -> Bool
    static func setShowsDock(_ showsDock: Bool, in userDefaults: UserDefaults = .standard)
}

/// Where the springboard's window sits against the Dock for one showing, and what follows from it.
enum StandaloneDockPlacement: Equatable, Sendable {
    /// The window covers the Dock and the menu bar.
    case covered
    /// The Dock shows above the window, and the grid leaves it its room, as on macOS 15.
    case visible
    /// The Dock hides itself: it comes out above the window at the edge of the screen, and the grid leaves
    /// it no room.
    case revealedAtEdge

    init(showsDock: Bool, dockHidesAutomatically: Bool, canHideMenuBar: Bool)

    /// What the settings and the Dock ask for now.
    static var current: StandaloneDockPlacement { get }

    /// 27, where macOS 15 put Launchpad, or 19, right below the Dock's 20.
    var windowLevel: NSWindow.Level { get }
    var reservesDockRoom: Bool { get }
    /// Below the Dock is below the menu bar too, so it has to go by itself.
    var hidesMenuBar: Bool { get }

    /// The Dock slides away while a folder is open, unless the window covers it anyway.
    func presentationOptions(for visibility: SpringboardDockVisibility) -> NSApplication.PresentationOptions

    /// Whether opening the app again — a click on its own Dock icon — hides a springboard that shows.
    func hidesOnReopen(isVisible: Bool) -> Bool
}
```

```swift
// StandaloneMenuBar.swift

/// Fades the system's menu bar out while the springboard shows below it, and always brings it back.
final class StandaloneMenuBar: Sendable {
    static let shared = StandaloneMenuBar { SkyLightBridge.setMenuBarAlpha($0) }

    /// - Parameter applyAlpha: Sets the menu bar's opacity; nil gives it back to the system.
    init(currentTime: @escaping @Sendable () -> CFTimeInterval = { CACurrentMediaTime() }, applyAlpha: @escaping @Sendable (Float?) -> Void)

    /// Also lifts the hold ``restoreAfterHang()`` left.
    @MainActor func fadeOut(duration: CFTimeInterval)
    @MainActor func fadeIn(duration: CFTimeInterval)
    @MainActor func restore()
    /// From any thread; nothing changes the menu bar again until the next ``fadeOut(duration:)``.
    func restoreAfterHang()

    /// The opacity `progress` of the way through a fade: ease-in going out, ease-out coming back, as the
    /// springboard's own entrance and exit.
    static func alpha(at progress: Double, from startAlpha: Float, to endAlpha: Float) -> Float
}
```

```swift
// SkyLightBridge.swift

/// `SLSSetMenuBarSystemOverrideAlpha(connection, space, alpha)`; space 0 is every space.
private typealias SetMenuBarAlphaFunction = @convention(c) (UInt32, UInt64, Float) -> Int32
/// `SLSResetMenuBarSystemOverrideAlphas(connection)`.
private typealias ResetMenuBarAlphasFunction = @convention(c) (UInt32) -> Int32

/// Whether both functions are there.
package static let canSetMenuBarAlpha: Bool

/// Sets the opacity of the menu bar and its status items on every space; nil gives it back to the system.
/// Under 0.05 the window server also stops routing clicks to it. The window server drops the setting by
/// itself when this process's connection goes away.
@discardableResult
package static func setMenuBarAlpha(_ alpha: Float?) -> Int32?
```

- 淡入淡出用主队列上 60 Hz 的 `DispatchSource` 定时器，与 `SpringboardController.runVisibilitySpring` 同一种做法。曲线用二次函数近似 `easeIn` / `easeOut`：0.25 秒里看不出与贝塞尔曲线的差别。
- `StandaloneMenuBar` 的当前不透明度与「看门狗已接管」标记放在一把锁里；定时器每走一步都在锁内先看标记，再设不透明度，所以不会在恢复之后又补一笔。
- `releaseKeyFocus(returningToPreviousApplication:)` 现在开头就可能返回（从界面里打开了 App 时不交还焦点），淡入要放在那个判断之前。
- `setDockVisibility(_:)` 只在选项真的变了时才写 `NSApp.presentationOptions`。

## 影响

### 用户可见变化

- 设置里多一个开关，默认关；不打开的人没有任何变化。
- 打开后：Dock 露在上面能点能右键，菜单栏淡出，网格给 Dock 让出一条、图标在不少屏幕上小一档（1920×1080 上 128 → 120 点），打开文件夹时 Dock 滑走，再点 Launchpad 的 Dock 图标收起。
- 打开后，层级在 19 与 27 之间的东西会出现在 Launchpad 上面，原来被盖住：通知横幅、Cmd-Tab 切换器，以及个别 App 的高层级悬浮窗。前两样 15 上也看得到。

### 可发现性

只在设置窗口里，悬停提示写明开与关的样子、下次打开生效；README 与发布说明各提一句。默认关，因为它依赖一个私有函数，也会改变现有用户网格的大小。

### 数据与配置兼容

新增一个布尔偏好，缺省等于关。降级到旧版本时这个键被忽略。

### 发布

不需要新权限或 entitlement，不影响公证与自动更新。SkyLight 的函数按名字解析，不增加链接依赖。

## 落地步骤

测试机上的验收要打开界面、截图，并用发 `CGEvent` 的小工具点几下 Dock；批准本提案即同意这些操作。开工前先看 MacBook 上装的是谁的构建，测完还原偏好、布局库与原来的 App。

1. **规则、菜单栏与私有函数**（已完成） —— 改动地图里步骤 1 的各行；不接线，行为不变
   - 依赖：无
   - 行为：
     - 开关关着，不管 Dock 是否自动隐藏，都是盖住：层级 27、不留位置、不藏菜单栏
     - 开关开着、Dock 一直显示：层级 19、留位置、藏菜单栏
     - 开关开着、Dock 自动隐藏：层级 19、不留位置、藏菜单栏
     - 藏菜单栏的函数缺一个，开关开着也是盖住
     - 偏好没写过时读作关
     - 淡出从 1 走到 0，单调不回头；淡入走到 1 后撤销覆盖，不停在 1
     - 淡出到一半改成淡入，从当时的不透明度接着走
     - 看门狗恢复后，没走完的淡出不再改菜单栏；下一次淡出照常
     - 两个 SkyLight 函数在本机解析得到；撤销一次返回 0（CI 上跳过这半条）
   - 验收：`queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/<agent>/SwiftPM/LaunchpadAwakener --filter 'StandaloneDockPlacement|StandaloneMenuBar|SkyLightMenuBar'`（只有单元测试）→ 退出码 0
   - 证据：`swift test`（全量，1038 个）退出码 0，摆法、菜单栏、两个 SkyLight 函数的测试都在其中
2. **接到窗口、宿主、看门狗与再次打开**（已完成） —— 改动地图里步骤 2 的各行
   - 依赖：步骤 1
   - 行为：
     - 宿主留不留位置与当前摆法一致
     - 文件夹开着时，露出与边缘唤出给出 `hideDock`，盖住给出空选项；其余状态都是空选项
     - 露出时界面开着再次打开就收起；没开着就打开；盖住时开着也不收起
     - 输入法问到的窗口层级是实际的 27 或 19
     - 显示期间改了设置，这次的摆法不变
   - 验收：全量 `swift test` 退出码 0；MacBook 上 `defaults write com.MxIris.LaunchpadAwakener.Launchpad.debug StandaloneShowsDock -bool YES` 后带 `--self-check` 启动 → 日志里摆法是 `visible`、窗口 `level 19`、共用自检一行 `springboard {{0, 109}, …}` 与 `Dock room bottom 79`；删掉这个键再跑一次 → `covered`、`level 27`、`{{0, 30}, …}`，与现在相同
   - 证据：`swift test` 退出码 0；把宿主的两处回答改回读设置后，`showingKeepsItsPlacement` 失败 2 处，还原后通过
     - MacBook 自检：开关开着 `placement visible`、`level 19`、`springboard {{0, 109}, {1920, 971}}`、图标 120；删掉键后 `covered`、`level 27`、`{{0, 30}, {1920, 1050}}`、图标 128
3. **设置开关与文档**（已完成） —— 改动地图里步骤 3 的各行
   - 依赖：步骤 2
   - 行为：
     - 设置窗口出现时，开关显示存着的值，终端里改的也看得到
     - 拨动开关写进偏好，并按新网格预取图标
   - 验收：`RunScript.sh` 两个 scheme 退出码 0；MacBook 上打开设置窗口截图 → 新的一行在「Open at Login」下面，窗口高度放得下所有行；拨动后日志里有一条 `Prefetching … icon(s) at 120 points`
   - 证据：两个 scheme 的 `RunScript.sh` 退出码 0，切片 `x86_64 arm64 arm64e`；MacBook 上新的一行在「Open at Login」下面，窗口放得下所有行
     - 每拨一下即存下；日志先后是 `Prefetching 148 icon(s) at 128 points` 与 `at 120 points`

C1. **检查点：macOS 27 上 Dock 露出、能用、都能恢复**（测试 MacBook，27.2.1；已完成） —— 依赖：步骤 2、3
   - 验收：
     - 打开界面截图 → Dock 完整露出，菜单栏与状态栏图标看不见，网格不压 Dock
     - 点屏幕顶边原来菜单栏的位置 → 界面当作点空白处收起，没有弹出菜单
     - 点 Dock 里的访达 → 界面收起，前台是访达；点 Launchpad 自己的图标 → 收起，再点 → 打开；右键它 → 菜单出现，「Settings…」能打开设置
     - 打开一个满 5 行的文件夹截图 → Dock 滑走；关上 → Dock 回来
     - 界面开着时 `pkill -9 -x Launchpad` 后截图 → 菜单栏与 Dock 都在
     - 搜索框里用拼音组字截图 → 候选窗在界面上面
     - 临时打开 Dock 的自动隐藏再打开界面 → 网格铺到底边，指针移到底边 Dock 出来；测完还原
   - 证据：截图：Dock 完整露出，菜单栏与状态栏图标都看不见；点顶边，日志 `Hidden (clicked outside the icons)`；点访达，界面收起、前台是访达；自己的图标一开一关，右键菜单与「Settings…」正常
     - 文件夹打开时 Dock 滑走、关上后回来（用的是 4 行的文件夹，没凑满 5 行）；拼音候选窗在界面之上（层级 20）；自动隐藏时网格铺满（`{{0, 30}, …}`），指针推到底边 Dock 出来
     - 显示中 `pkill -9` 后菜单栏与 Dock 都在，窗口服务器写日志 `Clearing override '_CGXSetMenuBarSystemOverrideAlpha' … due to connection death`

C2. **检查点：macOS 26 上同样成立**（26.6.2 虚拟机；已完成） —— 依赖：步骤 2、3
   - 验收：部署独立版，重复 C1 的前两条与 `pkill -9` 那一条 → 状态栏图标那组单独的窗口也看不见，其余结果相同；测完删掉部署的 App
   - 证据：26.6.2 虚拟机，截图：状态栏图标那组单独的窗口也看不见，Dock 完整露出；点顶边，界面收起；`pkill -9` 后菜单栏立刻回来。测完删掉部署的 App，布局库与偏好已还原

看门狗恢复菜单栏只有单元测试：没有现成的办法让独立版的主线程在测试机上卡住，为此加一个调试入口不值得。

## 实测结果

- **完整验证**：全量 `swift test` 1038 个退出码 0；两个 scheme 的 `RunScript.sh` 退出码 0，注入版包里有独立版。
- **测试机**：macOS 27.2.1 与 26.6.2 上都与读反汇编得出的结论一致：菜单栏连同状态栏图标一起消失、透明后不挡点击、App 被强杀后由窗口服务器恢复。
- **网格**：两个系统上都从离底边 109 点处开始；1920×1080 上格子 215×174、图标 120 点，与注入版同一公式。
- **没预料到的一处**：App 意外退出的系统提示框（窗口列表里层级是 8）仍显示在界面之上，原因没查。
- **没做的验证**：接第二块屏、Dock 在左右两侧、带刘海的屏、全屏 App 的空间里打开、满 5 行的文件夹、主线程真的卡住时看门狗恢复菜单栏（只有单元测试）。

## 后续项

- **把 App 从 Launchpad 拖进 Dock 固定**：15 与注入版都能做。独立版要在图标移到 Dock 上时换成系统拖放（`NSDraggingSession`），并处理取消与放回，单独一份提案。
- **多显示器只藏一块屏的菜单栏**：这个函数能按空间设，但要先查出每块屏当前的空间编号，又只能接第二块屏在真机上验；先对所有屏一起生效。
- **全屏 App 的空间里打开**：那里 Dock 本来就不显示，网格仍会给它留一条。还没看过实际样子，看过再决定要不要按「不留」处理。
- **显示期间 Dock 搬到另一块屏**：注入版照 15 拦住，独立版拦不住，界面会留在原屏、底部空着一条。可以在 Dock 换屏时收起界面，要接第二块屏在真机上验。
- **26 虚拟机上独立版的背景与桌面壁纸不是同一张图**：验收时看到的，桌面是紫蓝色的那张，界面背后是湖景。与本提案无关，`main` 上取壁纸的代码没有动过，另查。
- **点开 Dock 里的文件夹堆栈时不收起界面**：堆栈不激活任何 App，独立版收不到通知。15 点 Dock 上的任何东西都会收起 Launchpad。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-26 | Created as Draft | 看到 LaunchpadRevived 不关 SIP 就让 Dock 露在 Launchpad 上面，查清做法后，用户决定给独立版加一个同样效果的选项 |
| 2026-12-26 | 轻量档；可选工序：用了带验收，没用独立方案对比与做小实验 | 用户选了带验收。轻量档，两个系统的窗口服务器代码已经读到能定步骤，后两道没有问 |
| 2026-12-26 | 开关默认关 | 用户选定：现有用户升级后样子不变，新做法又依赖一个私有函数 |
| 2026-12-26 | 这次只做露出、能点、能右键，拖进 Dock 另起提案 | 用户选定：拖进 Dock 要另写一套系统拖放，改动大得多 |
| 2026-12-26 | 藏菜单栏用 SkyLight 的不透明度覆盖，不用第二扇窗口盖住它 | 盖一条的话，进出场的缩放与飞入动画要在两扇窗口里对齐；覆盖函数两个系统都有，断开连接还会自动撤销 |
| 2026-12-26 | 函数按名字解析，不在私有头文件里声明后直接调 | 缺了它要能退回盖住，直接链接做不到；窗口服务器的同类函数也都在 `SkyLightBridge` 里这样取 |
| 2026-12-26 | Dock 自动隐藏时不留位置 | Dock 平时不在那里，留着就是空的一条，与 0020 的理由相同 |
| 2026-12-26 | 偏好放在独立版自己的域里，不进 `com.apple.dock` | 只有独立版有意义；样式开关放在那里是因为两版共用 |
| 2026-12-26 | 显示期间问摆法，一律问这次窗口建好时定下的，不重读设置 | 终端里改了设置，露着的 Dock 也要能随文件夹滑走、点自己的图标也要能收起 |
| 2026-12-26 | 用户批准，开始实现；在当前会话里做，三步前后相依，不并行 | 用户选定；批准时一并同意在两台测试机上打开界面、截图、点几下 Dock |
| 2026-12-26 | 实现完成，待用户看过后收尾 | 两台测试机上的检查点都通过；审查三轮，改出的是「显示期间摆法不变」和几处过时的文档 |
