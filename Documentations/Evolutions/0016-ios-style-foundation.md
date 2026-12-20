# 0016 - iOS 风格开关、液态玻璃、搜索胶囊与飞入动画

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-18
- **最后更新**: 2026-12-20
- **所属愿景**: [iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)
- **关联提案**: [补上 macOS 15 的 App 角标与日历、时钟的实时图标](0017-badges-and-live-icons.md)（第 8 步用本提案的开关）、[iOS 式文件夹](0018-ios-style-folders.md)（用本提案的开关与玻璃）、[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)（本提案的开关拆成了四个）
- **实现分支 / PR**: `feature/ios-style-foundation`
- **配套文档**: 实现说明 [Launchpad 复刻](../Internal/LaunchpadReplica.md)（「iOS 风格」各段、「自搭玻璃：参数从哪来」、验证里的「iOS 风格在测试机上」）、[独立版](../Internal/StandaloneLaunchpad.md)、[控制面板](../Internal/ControlPanel.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

两个 App 的设置里加一个「iOS 风格」开关，默认关，下次打开 Launchpad 生效。打开后：

- 打开 Launchpad 时，图标像 iOS 解锁后那样从屏幕外围飞进各自的格位，外圈的晚到；收起时反过来飞出。
- 顶部的搜索框变成一枚液态玻璃的小胶囊，点进去或直接打字时展开成输入框。

本提案还搭好两个宿主共用的玻璃。整屏背景仍是 15 的模糊壁纸；文件夹的样子在另一份提案里。这一个开关现在由提案《[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)》拆成四个：飞入飞出归「iOS 打开动画」，玻璃与搜索胶囊归「玻璃」，旧键 `springboard-style = ios` 读作四个都开。

## 动机

完整动机见愿景《[iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)》。这一步特有的：

- **没有「样式」的概念**：`SpringboardPreferences`（`LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPreferences.swift`）里的键全是 15 的 `springboard-*`，两个 App 也都没有改它们的界面，只能在终端里 `defaults write com.apple.dock …`。后两份提案都要一个开关来分支，没有它就无从下手。
- **进场只有一种**：`SpringboardInterface.animateEntrance(duration:)`（`SpringboardInterface.swift:287`）把整个界面从 1.05 倍缩到 1 并淡入，`animateExit` 反过来；没有任何逐个图标的动画。用户给的参考视频（Starbow）开场就是 iOS 那种图标从外围收拢进格位的动画。
- **玻璃只有整屏一种，且只在注入版的 27 上有**：`DockGlassMaterial`（`PayloadCore/Host/DockGlassMaterial.swift`）借 Dock 的玻璃控制器画一整块圆角矩形，不带动画；独立版完全没有玻璃（`StandaloneSpringboardHost.offersGlassBackground` 为 false）。用户要求文件夹与搜索框改成玻璃，需要一份能画成小形状、能动画、两个宿主都有的玻璃。
- **搜索框是 15 的贴图**：`SpringboardSearchFieldLayer`（`SpringboardControlLayers.swift:71`）用 Dock 资源里的 `ectl_search_background` 拉伸成 250×25 的框，和 iOS 的小胶囊不一样。

## 前期调研

### 现状代码

- **偏好怎么读**：`SpringboardPreferences` 每次访问都经 `SpringboardHostSystem.preferences` 读：注入版是 Dock 进程的 `UserDefaults.standard`，即 `com.apple.dock` 域（`DockSpringboardHost.swift:18`）；独立版是 `UserDefaults(suiteName: "com.apple.dock")`（`StandaloneEnvironment.swift:9`）；单元测试读测试进程自己的 `.standard`。行列数等在每次 `show` 时读（`SpringboardController.metrics(onDisplay:)`，`:242`），所以别的进程写进 `com.apple.dock` 的值下次打开就生效——提案 0004 设计控制面板开关时核实过这条路，它被否是因为玻璃背景不好看，不是因为写偏好的做法。
- **两个 App 的设置**：注入版控制面板的「Launchpad」一节（`AppUI/ControlPanel/ControlPanelViewController.swift:246`）有退回开关、Apps 图标、Dock 构建、布局四行；`DockAppsIconController`（`AppCore/DockAppsIconController.swift`）是带可注入 `UserDefaults` 的设置控制器的先例，测试在 `DockAppsIconControllerTests`。独立版的 `StandaloneSettingsViewController`（`StandaloneCore/StandaloneSettings.swift:59`）一节里有快捷键、登录时打开与更新。两个 App 都没开沙盒。
- **进场与退场**：`SpringboardController.show(reason:animated:)`（`:91`）每次新建 `SpringboardInterface`，`setVisibility(0)` → 窗口上屏 → `animateEntrance`；`hide`（`:158`）→ `animateExit` → `finishHiding`。`setVisibility(_:)`（`:274`）设 `containerLayer.opacity`，并把 `scalingLayer`（开着的文件夹或 `springboardLayer`）缩到 `SpringboardPinch.gridScale(v)` = 1.05 − 0.05·v；捏合期间由 60 Hz 的弹簧逐帧调用它（`runVisibilitySpring`，`:612`）。打开「减少动态效果」时只淡入淡出。时长取 `springboard-show-duration` / `springboard-hide-duration`，默认 0.25 秒。
- **图标的位置归网格**：每页一个 `ECGridLayer`（注入版是 Dock 的真类，独立版是等价图层），它排版时关掉隐式动画、直接设每个图标的 frame。逐个图标的动画只能加在 frame 以外的属性上：图标的 `jitterLayer` 已经挂着抖动的叠加动画；每次 `show` 都新建图层，动画前要先 `CATransaction.flush()` 提交起始状态（实现说明 `LaunchpadReplica.md:128`）。
- **页面的图层**：`springboardLayer` → `mainPages.scrollLayer`（各页的网格并排其中）、`pagerControlLayer`、`searchFieldLayer`；背景是 `containerLayer` 里 `springboardLayer` 下面的 `background.layer`。
- **搜索框**：`SpringboardSearchFieldLayer` 由 `backgroundLayer`（贴图）、`loupeLayer`、`placeholderLayer`、`clippingLayer`（选区、文字、光标）与 `clearButtonLayer` 组成，`layoutSublayers` 在「占位文字居中」与「输入中」两种排布之间做 easeInEaseOut 动画（`:317`）。尺寸 `SpringboardMetrics.searchFieldSize = 250×25`（`SpringboardMetrics.swift:56`），水平居中、离顶 `topMargin + notch + 15`（`:154`），字体 Light 16。托管给输入法辅助进程的框的大小与位置按几何规格算（`searchFieldTextAreaFrame`，`SpringboardInterface.swift:876`），辅助进程照配置里的大小与字号建 `NSTextField`。
- **QuartzCore 的私有类**：`QuartzCorePrivate`（`SpringboardCore/System/QuartzCorePrivate.swift`）已经用 `CAFilter` 建背景的三个滤镜与 `CABackdropLayer`。

### iOS 的飞入飞出（iOS 27.2 真机 cache，`SBCoverSheetIconFlyInAnimator` 与 `CSCoverSheetFlyInSettings`）

- **散开值 s**：0 表示散开，1 表示归位。图标位置 = C + (P − C)·(1.7 − 0.7·s)，C 是图标区中心再往上 16 pt（`_effectiveCenterPoint` `0x224D13298`）。s 的弹簧：阻尼比 1、response 0.36 秒（`_setFlyInResponseMultiplier:` `0x2244FA690`），飞出相同。
- **每个图标的纵深**：`zPosition` 从 10000 弹到 0，透视 m34 = −1/5082.2（`0x224D1328C`），消失点在图标区中心。起点在视点之后，z 降到 5082 以下才出现，由大缩到正常——近大远小全靠透视，图标自身不缩放。
- **纵深的弹簧**：阻尼比 min(0.82, 0.82 − 0.22·(v − 3)/7)，v 是手势速度，按键打开时 v = 0，即 0.82（`0x224D1382C`）；response = 0.42 ± (min(d/R, 1))³/1.4，d 是图标中心到 C 的距离，R 在 iPhone 是 366、iPad 是 666（`_responseForPoint:center:` `0x224D13BF0`、`0x2253961b0`）。飞入取「+」，外圈更慢更晚到；飞出取「−」。
- **模糊与不透明度**：图标容器加低质量高斯模糊，飞入半径 6·(1 − s)，飞出 10·(1 − s)；飞出时容器不透明度再乘 s²（`0x224D147A0`、`0x224D14798`）。图标自身的不透明度不变。
- **减少动态效果**：改用 `SBIconFadeAnimator`，只淡入淡出。
- **另一套经典的 center zoom**（`SBCenterIconZoomAnimator`，透视 −1/300，按跳数给质量）是开机进主屏用的，本提案不用：用户的参考与模拟器上录到的都是解锁那一套。
- **实测**：iPad Pro 13 寸模拟器（iOS 27.3）锁屏后按主屏幕键解锁，逐帧看：图标先大、向外散开，带一点回弹收拢到格位，约 0.3 到 0.5 秒，离中心越远的越晚到，最外圈从屏幕外进来。关掉 App 回主屏幕时不走这个动画。

### iOS 的搜索胶囊（`SBHSearchPillView`）

高 30；宽 = 文字 + 放大镜 + 3 + 2×11.5；圆角为高的一半；文字是 `SEARCH_LABEL`，Caption1 Medium 12 pt；放大镜是 SF Symbol `magnifyingglass` semibold，点大小同文字（`0x1C4A1D1B4`、`0x1C4AA6DE4`、`0x1C4AA6918`）。iOS 上它的底是 `dockLight` / `dockDark` 的模糊材质，不是玻璃；用户要求改成玻璃。

### 玻璃（27.2 的 Dock、27.2.1 的 AppKit 与 QuartzCore，26.6.2 的 Dock）

- **`NSGlassEffectView` 实际建的图层**（27.2.1 实测）：宿主层下的 `SwiftUI.SDFLayer` 分两支。玻璃支是 `CABackdropLayer`（name `@0`，`filters` 是一个 `glassBackground` 滤镜，`sourceSublayerDefinesBounds = 1`、`scale 0.5`、`marginWidth 0.5`、`windowServerAware = 0`，即只采样同一窗口里下层的内容），它的子层是 `CASDFLayer`（name `@0`，`effect` 为 `CASDFOutputEffect`，minimum −10000、maximum 1.5，`smoothness` 8），再下面是 `CASDFElementLayer`（`mode "bounds"`、`operation "union"`、连续圆角）。另有一个只在窗口是 key 时才显示的高光层：背板的兄弟层 `CASDFLayer`（name `@2`），`effect` 为 `CASDFKeyFillHighlightEffect`，挂一个 `vibrantColorMatrix` 滤镜。全部是 QuartzCore 的类。这一段的数值（`marginWidth 0.5`、maximum 1.5）是在非活动窗口里读的；活动窗口里背板外扩、输出上限都随尺寸变大，见实现说明「自搭玻璃：参数从哪来」。
- **用 `NSGlassEffectView` 子视图不行**：它们只能是根图层的兄弟视图，插不进图层树中间，不知道外层图层的缩放，改圆角也不通知容器；搜索胶囊会盖在打开的文件夹上面。
- **Dock 的玻璃**：Dock 不链接 AppKit，走 SwiftUI 的材质管线，最后落成的也是 `CABackdropLayer` + `glassBackground` + `CASDFLayer`；一个控制器一个背板，可以放多个形状。27 的 `update` 不关隐式动画时，根图层与形状的 frame、圆角会跟着当前事务做隐式动画（现有封装关掉了，所以不动）。26 的控制器接口不同（`-configureUsingConfiguration:` 与 `-rebuildLayersWithEnvironment:`），没有 clear 变体。
- **参数随形状尺寸变**：`NSGlassEffectView` 在 250×36 时内折射为 −18/9，120×120 时为 −60/20。regular 浅色：FaceWhite 0.96 / Black 0.4，填充白色 α 0.2，BlurFill 提亮 0.9；regular 深色：FaceWhite 1.125 / Black 0.08，MaxLuma 0.35，BlurFill 压暗 0.9（都是非活动窗口的读数；活动窗口里浅色 FaceWhite 1.03、深色 Black 0.125）。明暗跟 `effectiveAppearance`，不按背后亮度自适应（`tracksLuma = 0`）。
- **26 与 27 的差别**：26.0 与 26.7 也有 `glassBackground`、`inputSourceSublayerName` 与这几个 SDF 类，但 26 的 `CABackdropLayer` **没有** `sourceSublayerDefinesBounds`，26.7 的滤镜也没有 `inputKeyFillHighlight*` / `inputBlurFill*` 两组输入。

### 验证过什么

- **小实验：用 QuartzCore 原语自搭的玻璃能不能画成任意圆角形状、放在缩放变换下、做形状动画** —— 做法：离屏程序照上面的配方搭玻璃（`CABackdropLayer` 设 `scale 0.5`、`groupName`，`filters` 放 `+[CAFilter filterWithType:@"glassBackground"]`，`inputSourceSublayerName` 设 `@0`；子层 `CASDFLayer` 与 `CASDFElementLayer`），叠在彩色条纹上用 `CARenderer` 离屏渲染；结论：单个形状、两个形状共用一个背板、0.5 倍缩放、对形状的 `bounds` / `position` / `cornerRadius` 做 0.3 秒 `CABasicAnimation` 都正确，连续渲染的中间帧也对（每帧新建 `CARenderer` 渲单帧会出垃圾，是离屏渲染器的问题）。证据：`/tmp/spikes/glass/recipe.swift` → `single.png`、`two.png`、`scaled.png`、`seq15.png` / `seq21.png` / `seq30.png`；与项目无关，放在 `/tmp/spikes/glass/`。
- **小实验：同一个搭法在 macOS 26 上能不能画** —— 做法：去掉 26 没有的 `sourceSublayerDefinesBounds`、背板的 frame 自己设成形状大小，同一个离屏程序用 `xcrun swiftc -target arm64-apple-macos26.0` 编好，在 26.6.2 的虚拟机上跑；结论：能画，形状内与原图的差 62.98、形状外 0.00，两个形状、0.5 倍缩放、动画中间帧都对。证据：探针退出码 0，渲染图在 `/tmp/glass-step3/probe/out26/`。所以方案在两个系统上都不用 `sourceSublayerDefinesBounds`。
- **新声明的私有成员两个系统一致**：`osascript -l JavaScript` 读出的编码在 27 的 MacBook、26 的虚拟机与开发机上逐字相同（如 `groupName @16@0:8`，`scale` / `marginWidth` / `smoothness` / `minimum` / `maximum` 为 `d16@0:8`，`windowServerAware B16@0:8`，`+filterWithType: @24@0:8@16`）；26 只少了用不到的 `sourceSublayerDefinesBounds`。
- **`NSGlassEffectView` 的参数随形状短边连续变化**：在两个系统上按 70×70、250×30、560×640 三个尺寸、浅深两种外观读滤镜输入，随尺寸变的几项都是短边 s 的连续函数（如 27 的内折射量 −min(s/2, 60)、26 的 −min(0.8·s, 60)），只有 26 的「面」在 s > 64 时换一组值；26 与 27 的规律不同。完整的表与采集程序在实现说明 `LaunchpadReplica.md`「自搭玻璃：参数从哪来」。

### 推测，待验证

- 背板设 `windowServerAware = NO` 时能采到同一窗口里它下层的 Launchpad 图层（壁纸与图标），而不是空白——`NSGlassEffectView` 就是这样设的，第 3 步在测试机上看。

## 提议方案

### 开关

- **现状**：下面这个键与两行开关已换成拆开关提案的四个布尔键（`springboard-ios-opening-animation`、`springboard-ios-folders`、`springboard-glass`、`springboard-ios-badges`）与各自的开关；`springboard-style` 只在新键缺失时读，值为 `ios` 时四项都读作开。
- **一个偏好键，两个 App 共用**：`com.apple.dock` 域的 `springboard-style`，值为 `ios` 时是 iOS 风格，其他或没有时是 15。和其他 `springboard-*` 键放在一起，注入版的 Dock 与独立版都已经读这个域，下次打开就生效，不需要经 payload 通道传。键名与取值定义在不依赖任何东西的 `LaunchpadAwakenerShared`，App 与界面层都从这里取。
- **两个 App 各加一行**：
  - 注入版控制面板「Launchpad」一节加「iOS style」开关，副标题「Glass search field and iOS animations. Takes effect the next time Launchpad opens.」（文件夹的玻璃在另一份提案里，落地时再补进副标题）；SIP 开着、只装独立版时这一行同样显示。
  - 独立版设置窗口加「iOS Style:」开关。
  - 两边经同一个 `LaunchpadStyleSetting` 读写，界面每次出现时从偏好读回，终端里改的值也能看到。关掉时删掉这个键，不在 Dock 的偏好里留痕迹。
- **界面层的分支**：`SpringboardPreferences.style` 返回 `SpringboardStyle`（`.launchpad15` 或 `.ios`），在每次 `show` 时读一次，存在这次的 `SpringboardInterface` 里；显示期间改开关不影响已经开着的界面。

### 两个宿主共用的玻璃

- **自己搭，放在 SpringboardCore**：`SpringboardGlassLayer` 是一个普通的 `CALayer`，里面照 `NSGlassEffectView` 的配方建背板、`glassBackground` 滤镜、`CASDFLayer` 与一个 `CASDFElementLayer`，背板之上再建一层同形状的高光。它就是图层树里的一层，跟着外层缩放、淡入淡出，可以插在任何两层之间。
- **背板的范围自己定**：不用 26 没有的 `sourceSublayerDefinesBounds`，背板的 frame 设成形状外扩滤镜的边距，与形状一起设、一起动画。
- **只采样窗口里的内容**：背板 `windowServerAware = NO`，折射的是它下面的 Launchpad 图层，而不是别的 App 的窗口；同一种玻璃共用一个 `groupName`。
- **形状可以动画**：在一个动画事务里改 `shapeFrame` 与 `cornerRadius`，背板与形状按事务的时长和曲线一起动；文件夹的放大动画用它（另一份提案）。
- **参数是内置的表**：活动窗口里 regular 的浅色、深色各一组，26 与 27 各一套；随尺寸变的输入按形状短边连续计算，规律是从两台测试机上的 `NSGlassEffectView` 读出来的，取自哪个构建写在代码注释与实现说明里。滤镜的每个输入都设（新建的滤镜输入全是空的），设之前按本机滤镜的 `inputKeys` 过滤，26 缺的输入自然不设。随尺寸变的输入经 `filters.glassBackground.<输入名>` 设，和形状一起随事务动画。明暗跟系统外观，每次 `show` 读一次。
- **画不出就退回**：某个类或滤镜在当前系统上不存在（创建失败）时，`SpringboardGlassLayer` 退回 15 的模糊（`QuartzCorePrivate.blurAndSaturationFilters()` 的背板）加同样的圆角，并留一条日志；不会让 iOS 风格整个失效。
- **按活动窗口的样子画，带高光层**：`NSGlassEffectView` 只在窗口是 key 时显示高光层，参数也换一套。Launchpad 的窗口从来不是 key，但用户在宣传视频与 Dock 上看到的是活动的样子：一圈柔和亮边。所以参数取活动窗口的读数，高光层一直画：一个与形状相同的 `CASDFLayer`，`effect` 是 `CASDFKeyFillHighlightEffect`，经 `vibrantColorMatrix` 滤镜着色，跟着形状一起动画。目标是宣传视频的样子：左上角与右下角更亮，没有暗线。为此高光的角度从 SwiftUI 那棵 y 轴朝下的树换算到我们 y 轴朝上的树（π − θ）；27 的高光借 26 的几何，背板滤镜暗边的色偏设 0、强度照读数，刻意不照 27 系统。
- **整屏背景不变**：两种模式下都是 15 的模糊壁纸（或 `springboard-background` 选的 Dock 玻璃）。

### 搜索胶囊

- **不在输入时**：水平居中、竖直中心与 15 的搜索框相同；高 30，宽 = 放大镜 + 3 + 文字宽 + 2×11.5，圆角 15；底是 `SpringboardGlassLayer`；放大镜沿用 15 的 `loupeLayer` 贴图，文字沿用 15 的占位文字（「Search」的本地化），字号 12、Medium。SpringboardCore 不链接 AppKit，拿不到 SF Symbols，放大镜不换。
- **输入时**：点进去或直接打字，胶囊在 0.25 秒内展开到 250 宽，放大镜移到左边，文字区与清除按钮照 15 的排布；清空且失去焦点时收回。托管给输入法辅助进程的框的大小与位置按展开后的几何算，辅助进程不用改。
- **15 模式不变**：仍是贴图的 250×25。

### 打开与收起的飞入飞出

- **打开**：
  - 当前页里图标的直接父图层（页网格里装图标的那一层）的 `sublayerTransform` 设透视 m34 = −1/5082.2，消失点在那一层 bounds 的中心。普通 `CALayer` 会把子图层压平到 z = 0，透视放在更外层，图标的 `zPosition` 就不产生纵深。
  - 当前页每个图标挂两段叠加的 `CASpringAnimation`：一段是 `transform` 的平移，从 (P − C)·0.7 到 0，阻尼比 1、response 0.36；一段是 `zPosition`，从 10000 到 0，阻尼比 0.82，response 0.42 + (min(d/R, 1))³/1.4。
  - C 是图标区中心往上 16 pt。R 按屏幕换算：iPad 13 寸（1376 pt 长边）用 666，Mac 上取 666 × 长边 / 1376。
  - 当前页网格的高斯模糊半径随散开值从 6 降到 0（追加在网格已有的滤镜之后，撤时按名字只撤它）；别的页不加，省去离屏绘制。
  - 所有弹簧结束后撤掉透视与模糊；那时图标上若已有新的纵深动画（再次打开），留给它。
  - 背景照 15 淡入，时长不变。
- **收起**：反过来。平移从 0 到 (P − C)·0.7；`zPosition` 从 0 到视点距离的一半（5082.2 / 2 ≈ 2541，图标最多放大到 2 倍、不越过视点），response 0.42 − (min(d/R, 1))³/1.4，至少 0.12；模糊从 0 到 10，图标区不透明度按 s² 降。背景淡完（收起时长，默认 0.25 秒）就收尾：这时整层已全透明，后面的弹簧看不见，不等它们，免得透明的全屏窗口挡住点击。飞入途中开始拖动的图标立即停飞，跟着指针走。
- **弹簧参数的换算**：response 与阻尼比换成 Core Animation 的弹簧：mass 1，stiffness (2π/response)²，damping 4π·阻尼比/response。
- **只动当前页**：别的页不可见，不加动画。
- **开着的文件夹**：打开时如果要恢复一个开着的文件夹（`restore`），文件夹照 15 淡入，主页的图标照样飞入。
- **捏合**：可见度 v 由手指逐帧给出，这时不跑弹簧：散开值直接取 v，平移、模糊、不透明度按 v 设，`zPosition` 不变（保持 0）；松手后 15 的 60 Hz 弹簧把 v 推到 0 或 1，途中照同样的规则设。
- **减少动态效果**：只淡入淡出，与 15 相同。
- **15 模式不变**：仍是整体 1.05 → 1 的缩放与淡入。

### 非目标

- **整屏背景换玻璃**：愿景已排除，用户明确保留模糊壁纸。
- **文件夹的 iOS 样子与玻璃底板**：在提案《[iOS 式文件夹](0018-ios-style-folders.md)》里。
- **iOS 的 App 打开动画**（App 从图标放大出来）：Launchpad 打开 App 后自己就收起了，15 的「图标放大淡出」保留。
- **放大镜换成 SF Symbol**：SpringboardCore 不链接 AppKit，Dock 也不链接；15 的放大镜贴图形状相同。
- **跟着系统自动更新玻璃参数**：参数是内置的表；系统升级后照实现说明重新取一次。运行时从 `NSGlassEffectView` 取参数列进后续项。
- **显示期间切换样式立刻生效**：和其他 `springboard-*` 键一样下次打开生效。

## 改动地图

路径省略前缀 `LaunchpadAwakenerPackage/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/LaunchpadAwakenerShared/LaunchpadStyleIdentity.swift` · `LaunchpadStyleIdentity` | 新增 | 偏好域 `com.apple.dock`、键 `springboard-style`、取值 `ios` | App 与界面层共用一处定义 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPreferences.swift` · `SpringboardStyle`、`SpringboardPreferences.style` | 修改 / 新增 | 读开关 | 界面层的分支 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardController.swift`、`SpringboardInterface.swift` | 修改 | `show` 时读一次样式，存进这次的界面 | 显示期间不变 | 1 |
| `Sources/LaunchpadAwakenerSharedUI/LaunchpadStyleSetting.swift` · `LaunchpadStyleSetting` | 新增 | `@Observable`，读写偏好键（可注入 `UserDefaults`），关掉时删键 | 两个 App 的开关共用 | 2 |
| `Sources/LaunchpadAwakenerAppUI/ControlPanel/ControlPanelViewController.swift` | 修改 | 「Launchpad」一节加「iOS style」一行 | 注入版的入口 | 2 |
| `Sources/LaunchpadAwakenerStandaloneCore/StandaloneSettings.swift` | 修改 | 设置窗口加「iOS Style:」一行 | 独立版的入口 | 2 |
| `Sources/LaunchpadAwakenerPrivateInterfaces/include/LaunchpadAwakenerPrivateInterfaces.h` | 修改 | 声明 `CABackdropLayer`（`groupName`、`scale`、`marginWidth`、`windowServerAware`）、`CASDFLayer`、`CASDFElementLayer`、`CASDFOutputEffect`、高光用的 `CASDFEffect` 与 `CASDFKeyFillHighlightEffect` 的用到的成员 | 系统框架的私有类一律声明后直接调 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/SpringboardGlassLayer.swift` · `SpringboardGlassLayer` | 新增 | 自搭玻璃；背板之上一层高光；形状、背板与高光一起设、一起动画；建不出时退回 15 的模糊；玻璃类弱链接，先 `NSClassFromString` 确认再用 | 两个宿主共用的玻璃 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/SpringboardGlassParameters.swift` · `SpringboardGlassParameters` | 新增 | 26、27 各一套、浅深各一组、按形状短边连续计算的参数表，取自活动窗口，含高光的参数 | 参数单独一处，系统升级后照实现说明重取 | 3 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardGlassLayerTests.swift` | 新增 | 层级与滤镜输入、背板随形状、动画、退回；离屏渲染 | 第 3 步的行为 | 3 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SystemPrivateInterfaceTests.swift` | 修改 | 实际调用一次新声明的方法 | 项目规则 | 3 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardGlassReadingsTests.swift`、`Tests/LaunchpadAwakenerSpringboardCoreTests/Resources/GlassActiveReadings.json`、`Package.swift` | 新增 / 修改 | 两个系统 11 个尺寸、浅深两色的活动窗口读数存成夹具，逐项核对参数表；测试目标带上这份资源 | 下次重读后改表有据可查 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardMetrics.swift` | 修改 | iOS 胶囊的收起与展开尺寸、位置；托管框的几何 | 搜索胶囊 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardControlLayers.swift` · `SpringboardSearchCapsuleLayer` | 新增 | 玻璃底、放大镜、占位文字；收起与展开两种排布及其动画；复用 15 的文字区与清除按钮 | 搜索胶囊 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift` | 修改 | 按样式建 15 的搜索框或胶囊；托管框的几何取展开后的 | 搜索胶囊 | 4 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardSearchCapsuleTests.swift` | 新增 | 尺寸、展开与收回、托管框几何 | 第 4 步的行为 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFlyIn.swift` · `SpringboardFlyIn` | 新增 | 由图标位置、中心与屏幕算出每个图标的平移、`zPosition` 弹簧参数；弹簧换算；挂与撤动画 | 飞入飞出 | 5、6 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift` | 修改 | `animateEntrance` / `animateExit` / `setVisibility` 按样式分支；图标区的透视与模糊 | 飞入飞出 | 5、6 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFlyInTests.swift` | 新增 | 散开位置、按距离的 response、弹簧换算、只动当前页、捏合映射、减少动态效果 | 第 5、6 步的行为 | 5、6 |
| `Documentations/Internal/LaunchpadReplica.md`、`Documentations/Internal/StandaloneLaunchpad.md`、`Documentations/Internal/ControlPanel.md` | 修改 | 样式开关、玻璃的搭法与参数的取法、搜索胶囊、飞入飞出 | 文档与代码同批 | 1–6 |
| `Documentations/Glossary.md` | 修改 | 加「iOS 风格」「自搭玻璃」「散开值」 | 新术语 | 1、3、5 |
| `CLAUDE.md` | 修改 | 「结构」表里 SpringboardCore 的说明提一句样式；改玻璃参数时要做什么 | 项目指令跟上 | 3 |

## 架构图

改了什么：

```text
LaunchpadAwakenerShared
+ LaunchpadStyleIdentity            domain com.apple.dock, key springboard-style, value "ios"

LaunchpadAwakenerSharedUI
+ LaunchpadStyleSetting             @Observable read / write (injectable UserDefaults)
     ▲                       ▲
     │                       │
LaunchpadAwakenerAppUI      LaunchpadAwakenerStandaloneCore
~ ControlPanelViewController ~ StandaloneSettingsViewController
  + "iOS style" row           + "iOS Style:" row

LaunchpadAwakenerSpringboardCore
  Interface/
~   SpringboardPreferences      + style: SpringboardStyle (.launchpad15 / .ios)
~   SpringboardController       reads style once per show
~   SpringboardInterface        style-dependent entrance / exit / visibility / search field
+   SpringboardFlyIn            per-icon spread + z springs, perspective, blur
~   SpringboardMetrics          + capsule geometry (collapsed / expanded)
~   SpringboardControlLayers    + SpringboardSearchCapsuleLayer
  System/
+   SpringboardGlassLayer       CABackdropLayer(glassBackground) ▸ CASDFLayer ▸ CASDFElementLayer
                                + highlight CASDFLayer (CASDFKeyFillHighlightEffect, vibrantColorMatrix) above
                                fallback: 15 blur backdrop
LaunchpadAwakenerPrivateInterfaces
~   + CABackdropLayer / CASDFLayer / CASDFElementLayer / CASDFOutputEffect / CASDFKeyFillHighlightEffect declarations
```

打开与收起的流程（iOS 风格）：

```text
SpringboardController.show
  └─ interface.style = SpringboardPreferences.style            (read once)
  └─ setVisibility(0) ─ orderIn ─ animateEntrance
        ├─ .launchpad15: scalingLayer 1.05 → 1, containerLayer opacity 0 → 1   (unchanged)
        └─ .ios:
             containerLayer opacity 0 → 1 (background, as 15)
             current page: items' parent sublayerTransform.m34 = −1/5082.2, grid blur 6 → 0
             for item in current page:
               SpringboardFlyIn.parameters(item.position, center, screen)
               + additive spring transform.translation (P − C)·0.7 → 0   ζ 1, response 0.36
               + additive spring zPosition 10000 → 0                     ζ 0.82, response 0.42 + (d/R)³/1.4

SpringboardController.hide ─ animateExit (.ios: reverse, blur 0 → 10, opacity s²) ─ finishHiding
pinch (60 Hz) ─ setVisibility(v) (.ios: spread = v, blur, opacity; z stays 0)
```

## 界面原型图

只有搜索框换了样子与大小，其余排布不变。收起与展开两种状态：

```text
collapsed (.ios)                          expanded (.ios, focused or typing)
┌──────── springboardLayer ─────────┐      ┌──────── springboardLayer ─────────┐
│        ╭─────────────╮            │      │   ╭──────────────────────────╮    │
│        │ 🔍  Search   │  h 30       │      │   │ 🔍 text|              ⊗  │ w 250│
│        ╰─────────────╯            │      │   ╰──────────────────────────╯    │
│   icons (7 × 5)                   │      │   icons / search results         │
│                 • •               │      │                 • •               │
└───────────────────────────────────┘      └───────────────────────────────────┘
```

```text
  springboardLayer : CALayer
    noResultsLayer : CATextLayer
    mainPages.scrollLayer : CALayer
~     page grids (ECGridLayer / replica)          .ios, current page: blur filter; items' parent: sublayerTransform m34
        SpringboardItemLayer                       ~ .ios: fly-in springs (transform, zPosition)
    mainPages.pagerControlLayer : CALayer
~   searchFieldLayer : SpringboardSearchFieldLayer          .launchpad15 (unchanged)
+   searchFieldLayer : SpringboardSearchCapsuleLayer        .ios
+     glassLayer : SpringboardGlassLayer                     backdrop ▸ CASDFLayer ▸ element; highlight above
      loupeLayer : CALayer                                   15 texture
      placeholderLayer : CATextLayer                         "Search", Medium 12
      clippingLayer : CALayer                                selection, text, caret (as 15)
      clearButtonLayer : CALayer                             action: clear search (as 15)
```

控制面板与独立版设置只各加一行开关：

```text
ControlPanelViewController : NSViewController       (FormView, section "Launchpad")
  killSwitchRow
  dockAppsIconRow
+ launchpadStyleRow : FormRowView     "iOS style" / NSSwitch   action: LaunchpadStyleSetting.isIOSStyle
  dockBuildRow
  layoutRow

StandaloneSettingsViewController : NSViewController (FormView, one section)
  "Show Launchpad:" recorder
  "Open at Login" switch
+ "iOS Style:" NSSwitch                                    action: LaunchpadStyleSetting.isIOSStyle
  update rows
```

## 详细设计

```swift
// LaunchpadAwakenerShared
public enum LaunchpadStyleIdentity {
    public static let preferencesDomain = "com.apple.dock"
    public static let key = "springboard-style"
    public static let iOSValue = "ios"
}

// SpringboardCore
package enum SpringboardStyle: Sendable, Equatable {
    case launchpad15
    case ios
}

extension SpringboardPreferences {
    /// `springboard-style`: `ios` for the iOS style; anything else, or nothing, is macOS 15's.
    package static var style: SpringboardStyle { get }
}

/// One shape of glass, drawn the way `NSGlassEffectView` draws it, inside our own layer tree.
package final class SpringboardGlassLayer: CALayer {
    package enum Appearance: Sendable { case light, dark }
    /// `components`: the QuartzCore classes and filter it is built from; tests swap them to reach the fallback.
    package init(appearance: Appearance, groupName: String, components: Components = .system)
    /// The shape, in this layer's coordinates. Set inside an animated transaction to animate it,
    /// together with the backdrop that follows it.
    package var shapeFrame: CGRect { get set }
    package var shapeCornerRadius: CGFloat { get set }
    /// False when this system could not build the glass, and the layer shows 15's blur instead.
    package private(set) var isGlass: Bool
}

package struct SpringboardFlyIn {
    package struct ItemMotion: Equatable {
        package let startTranslation: CGVector     // (P − C)·0.7
        package let zResponse: CFTimeInterval      // 0.42 ± (min(d/R, 1))³/1.4
        package let zDampingRatio: CGFloat         // 0.82 when opened by key or click
    }
    package static let spreadResponse: CFTimeInterval = 0.36
    package static let perspective: CGFloat = -1 / 5082.2
    package static let startZPosition: CGFloat = 10_000
    package init(iconAreaBounds: CGRect, screenSize: CGSize)
    package func motion(forItemAt position: CGPoint, isEntering: Bool) -> ItemMotion
    /// mass 1, stiffness (2π/response)², damping 4π·dampingRatio/response.
    package static func springAnimation(keyPath: String, response: CFTimeInterval, dampingRatio: CGFloat) -> CASpringAnimation
}
```

- **R 的换算**：R = 666 × max(屏宽, 屏高) / 1376。
- **收尾时刻**：容器的淡出结束（收起时长）就 `finishHiding`，与 15 相同。
- **飞入的模糊滤镜**：专用名字 `springboardFlyInBlur`，键路径由它拼出，网格原有的同类滤镜不受影响。
- **背板的外扩**：滤镜边距取参数表里的 `marginWidth` 对应的点数；`shapeFrame` 变化时背板 frame 等于形状外扩这个边距。

## 影响

### 用户可见变化

- 两个 App 的设置里多一个「iOS style」/「iOS Style:」开关，默认关。
- 打开后，下次打开 Launchpad：图标从外围飞入、收起时飞出；搜索框变成玻璃小胶囊，点进去或打字时展开。关掉开关一切回到 15。

### 可发现性

开关在控制面板「Launchpad」一节与独立版的设置窗口里，副标题说明下次打开生效。默认关：项目的定位是复刻 15，iOS 风格是选择。

### 数据与配置兼容

只多一个 `com.apple.dock` 里的 `springboard-style` 键；关掉时删掉。布局库不变，两种模式来回切换不改用户的布局。

### 平台与最低版本

最低系统不变。自搭玻璃在 26.6.2 与 27.2.1 上都能画出；哪个系统上建不出时那个部件退回 15 的模糊，其余 iOS 风格照常。

### 发布

不需要新的 entitlement；新声明的 QuartzCore 私有类在两台测试机上核对过签名才合入。

## 落地步骤

1. **样式开关的偏好与界面层的分支**（已完成） —— 改动地图 `LaunchpadStyleIdentity`、`SpringboardPreferences`、`SpringboardController` / `SpringboardInterface`（读一次）、术语表
   - 依赖：无
   - 行为：`readsLaunchpad15StyleWhenKeyIsMissing`；`readsIOSStyleWhenKeyIsIOS`；`treatsUnknownValueAsLaunchpad15`；`readsStyleOncePerShow`
   - 验收：`queued-build swift test --filter SpringboardPreferencesTests` → 退出码 0（只有单元测试；测试用临时的偏好域，不碰开发机的 `com.apple.dock`）
   - 证据：`queued-build swift test --filter SpringboardPreferencesTests` → 退出码 0，`Test run with 7 tests in 1 suite passed`；不带过滤的全量 `swift test` 退出码 0（SpringboardCore 372 个、其余 192 个）
2. **两个 App 的开关**（已完成） —— `LaunchpadStyleSetting`、`ControlPanelViewController`、`StandaloneSettings`
   - 依赖：步骤 1
   - 行为：`writesIOSValueWhenSwitchedOn`；`removesKeyWhenSwitchedOff`；`readsBackValueChangedInTerminal`
   - 验收：单元测试退出码 0；测试 MacBook 上在两个 App 里各切一次，`defaults read com.apple.dock springboard-style` 随之出现与消失；要你看：两行开关的位置与文字
   - 证据：`queued-build swift test --filter LaunchpadStyleSettingTests` → 退出码 0（6 个）；两个 scheme 的 `RunScript.sh --no-launch` 退出码 0，切片校验通过；测试机上的切换与 `defaults read` 并入 C1
3. **两个宿主共用的玻璃**（已完成） —— 私有接口头文件、`SpringboardGlassLayer`、`SpringboardGlassLayerTests`、`SystemPrivateInterfaceTests`、`CLAUDE.md`
   - 依赖：无
   - 行为：`buildsBackdropWithGlassFilterAndSignedDistanceFieldShape`；`keepsBackdropAroundShapeWhenShapeMoves`；`animatesShapeAndBackdropInOneTransaction`；`picksParametersByShapeSize`；`picksLightOrDarkParameters`；`fallsBackToBlurWhenGlassCannotBeBuilt`；`rendersUnderScaleTransform`；`buildsHighlightOverBackdrop`；`animatesHighlightWithShape`；`lightsTopLeftAndBottomRightCorners`；`leavesNoDarkLineAlongStraightEdges`；`turnsDarkEdgeOffByColorBias`；`tableEqualsReadings`；`highlightEqualsReadings`
   - 验收：先在 26 虚拟机与测试 MacBook 上用 `osascript -l JavaScript` 读新声明方法的类型编码，两边一致才写声明；26 虚拟机上跑「前期调研」那个离屏实验，记下能不能搭出（搭不出就在 26 上退回模糊）；离屏 `CARenderer` 渲染的单元测试退出码 0；参数表的数值与取自哪个系统写进实现说明
   - 证据：新声明的编码在 26.6.2 虚拟机、27.2.1 MacBook 与开发机上逐字相同；26 上同一搭法的离屏探针退出码 0（形状内差 62.98、形状外 0.00）；`swift test --filter "SpringboardGlassLayerTests|SystemPrivateInterfaceTests"` → 退出码 0（19 个），全量退出码 0
4. **搜索胶囊**（已完成） —— `SpringboardMetrics`、`SpringboardSearchCapsuleLayer`、`SpringboardInterface`、`SpringboardSearchCapsuleTests`
   - 依赖：步骤 1、3
   - 行为：`sizesCollapsedCapsuleFromTextAndLoupe`；`expandsToSearchFieldWidthWhenFocused`；`expandsWhenTypingStartsAnywhere`；`collapsesWhenClearedAndUnfocused`；`hostsTextFieldAtExpandedGeometry`；`keepsLaunchpad15FieldInDefaultStyle`
   - 验收：单元测试退出码 0；测试 MacBook 上开关打开后 `--self-check`（独立版）日志写出胶囊的收起与展开 frame 与玻璃是否建成；要你看：胶囊的样子、点进去展开、输入法能用
   - 证据：`swift test --filter SpringboardSearchCapsuleTests` → 退出码 0（7 个），全量退出码 0；两个 scheme 的 `RunScript.sh --no-launch` 退出码 0；测试机上的 `--self-check` 与看界面并入 C1
5. **打开时的飞入**（已完成） —— `SpringboardFlyIn`、`SpringboardInterface.animateEntrance`、`SpringboardFlyInTests`
   - 依赖：步骤 1
   - 行为：`spreadsItemsAboutCenterRaisedBy16Points`；`delaysOuterItemsByDistance`；`convertsResponseAndDampingToCoreAnimationSpring`；`animatesOnlyCurrentPage`；`fadesOnlyWhenReduceMotionIsOn`；`keepsLaunchpad15EntranceInDefaultStyle`
   - 验收：单元测试退出码 0；要你看：测试 MacBook 上录屏（`screencapture -v`）逐帧对照模拟器解锁的录屏，图标从外围收拢、外圈晚到
   - 证据：`swift test --filter SpringboardFlyInTests` → 退出码 0（临时关掉飞入时 4 个行为测试失败），全量退出码 0；两个 scheme 的 `RunScript.sh --no-launch` 退出码 0；测试机上的录屏对照并入 C1
6. **收起时的飞出与捏合**（已完成） —— `SpringboardFlyIn`、`SpringboardInterface.animateExit` / `setVisibility`、`SpringboardFlyInTests`
   - 依赖：步骤 5
   - 行为：`fliesItemsOutAndFadesBySquareOfSpread`；`clampsExitResponseAtMinimum`；`finishesHidingWhenContainerFadeEnds`；`mapsPinchVisibilityToSpreadWithoutDepth`；`reversesCleanlyWhenReopenedWhileClosing`
   - 验收：单元测试退出码 0；要你看：测试 MacBook 上点空白处收起、捏合打开与收起的录屏
   - 证据：`swift test --filter SpringboardFlyInTests` → 退出码 0（14 个；界面层退回 15 做法时 4 个失败），全量连跑两次退出码 0；两个 scheme 的 `RunScript.sh --no-launch` 退出码 0；录屏并入 C1

C1. **检查点：iOS 风格的地基在两版、两个系统上都能用**（已完成） —— 依赖：步骤 2、3、4、5、6
   - 验收：要你看：测试 MacBook（27）与 26 虚拟机，注入版与独立版各打开开关、打开与收起一次 Launchpad、点一次搜索；关掉开关后一切回到 15
   - 证据：MacBook 27.2.1 独立版：控制面板开关三次切换，`defaults read` 依次为 `ios`、无、`ios`；自检「the iOS style, search capsule collapsed 62×30 expanded 250×30, glass」；60 帧录屏里飞入约 0.4 秒、外圈最后到，收起约 0.13 秒边放大边淡出，关掉开关后回到 15 的淡出；胶囊点进去展开、打「safari」出结果。26.6.2 虚拟机：独立版自检玻璃建成；只换 payload 的注入版签名 23 个全吻合、hook 装上，截图里有玻璃胶囊。MacBook 上注入版：注入后 23 个签名全吻合，打开 Launchpad 是 iOS 风格、顶部玻璃胶囊；独立版设置窗口的开关没点（要从 Dock 菜单打开）

## 实测结果

- **完整验证**：2026-12-20 在合并后的代码上（main 与各功能分支合并后同一棵树）全量 `swift test` 退出码 0，约 1000 个测试；注入版与独立版的 `RunScript.sh` 都退出码 0，daemon 与 payload 切片 `x86_64 arm64 arm64e`；测试 MacBook 部署最终构建后打开文件夹，四项全开时是 iOS 的 3×3 玻璃面板，四项全关时是 15 的通栏面板，两次都正常。
- **测试机**（C1，详见实现说明「iOS 风格在测试机上」）：

| 项目 | MacBook 27.2.1 | 26.6.2 虚拟机 |
|---|---|---|
| 开关写偏好 | 控制面板切三次，`defaults read` 依次为 `ios`、无、`ios` | 没测 |
| 玻璃建成（自检） | 是，胶囊 62×30 / 250×30 | 是 |
| 飞入 | 约 0.4 秒，外圈最后到（60 帧录屏） | 截图正常，没录屏 |
| 收起 | 约 0.13 秒边放大边淡出 | 没录 |
| 搜索胶囊 | 点进去展开、打「safari」出结果 | 截图里有玻璃胶囊 |
| 注入版 | 23 个签名全吻合，打开是 iOS 风格与玻璃胶囊 | 只换 payload 注入，23 个签名全吻合 |

- **玻璃按活动窗口画**（2026-12-20，详见实现说明「验证」）：新声明的 `CASDFKeyFillHighlightEffect` 各属性的类型编码在两个系统上一致；夹具逐项核对两个系统 11 个尺寸、浅深两色的读数。MacBook 注入版深色、iOS 风格下：文件夹底板左上、右下两个角的亮边比内侧高 17，左右直边没有暗线，面板一圈亮边、左上与右下的弧最亮，与宣传视频那一帧一致。26 虚拟机只换 payload：左上与右下的弧变亮，没有暗线。
- **前期调研里待验证的那条已证实**：背板 `windowServerAware = NO` 采得到同一窗口里下层的内容，C1 截图里胶囊透出下面的壁纸，不是空白。

## 后续项

- **全量测试里偶发失败的一条**：`DockAppsIconHostTests` 的「an executable that cannot run puts the cannot-open slash…」在负载高时失败过，单独跑与重跑都通过；与本分支无关，留给单独排查。
- **补齐两处插值**：距离场的输出上限没找到公式，26 的高光 spread 在短边 160 到 400 之间只有 192 一个读数，两处都按读数之间直线插值。下次在测试机上取参时，在这两段加密采样，找到规律再改表。
- **运行时取玻璃参数**：独立版可以离屏建一个隐藏的 `NSGlassEffectView`，按目标尺寸把滤镜的输入拷过来，参数就跟着系统走；注入版没有 AppKit，要由 App 取好经 payload 通道送进去。先用内置的表，系统升级后玻璃明显不对再做。
- **26 虚拟机上没测的**：开关写偏好，飞入与收起的录屏（26 上只有截图）。
- **没上屏的**：独立版设置窗口里的开关没点过（要从 Dock 菜单打开）；玻璃改成活动窗口的样子后，独立版只部署、没打开看。
- **用户未确认**：玻璃改成活动窗口的样子后的亮边。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-18 | Created as Draft | 用户想要 iOS SpringBoard 那样的效果，选了做成开关；后又要求除了整屏背景，其他模糊都换成玻璃 |
| 2026-12-18 | 做成两个 App 设置里的开关，默认关 | 用户选择 |
| 2026-12-18 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 用户选择 |
| 2026-12-18 | 飞入照 iOS 解锁那一套（`SBCoverSheetIconFlyInAnimator`），不用开机的 center zoom | 用户的参考与模拟器上录到的都是这一套 |
| 2026-12-18 | 玻璃两个宿主共用一份自搭的，不用 `NSGlassEffectView` 子视图，也不借 Dock 的控制器 | 子视图插不进图层树、不知道外层缩放；Dock 的控制器 26、27 接口不同，独立版也没有它 |
| 2026-12-18 | 背板范围自己设，不用 `sourceSublayerDefinesBounds` | 26 的 `CABackdropLayer` 没有这个属性，一套做法两个系统通用 |
| 2026-12-18 | 开关存在 `com.apple.dock` 的 `springboard-style`，不经 payload 通道 | 与其他 `springboard-*` 键一致，两个宿主都已读这个域，下次打开即生效 |
| 2026-12-18 | 用户批准，开始实现 | 三份提案一起批准，按地基、角标与实时图标、文件夹的顺序实现 |
| 2026-12-18 | 实现方式：每步交给 subagent；验收中的界面操作、开 26 虚拟机与 iOS 模拟器获授权 | 用户选择 |
| 2026-12-18 | 测试经 `SpringboardPreferences.style(in:)` 传入临时偏好域，对外的 `style` 照常读宿主的偏好 | 单元测试的宿主读测试进程自己的 `.standard`，不能碰开发机真的 `com.apple.dock` |
| 2026-12-18 | `springboard-style` 严格等于小写 `ios` 才算 iOS 风格，不是字符串也按 15 | 与「其他或没有时是 15」一致，避免大小写变体被误认 |
| 2026-12-18 | 「Shown」日志与离屏自检写出这次的样式 | 测试机上不打开界面也能确认开关读到了，第 2、4 步的验收靠它 |
| 2026-12-18 | 第 2 步验收里测试机上的部分（两个 App 各切一次、`defaults read`）并入检查点 C1 | 一次部署看完所有界面验收，不每步部署一次 |
| 2026-12-18 | SIP 开着时控制面板多出一节「Launchpad」，只有「iOS style」一行；独立版那一行没有副标题，「下次打开生效」写在悬停提示里 | 提案要求这一行在 SIP 开着时同样显示；独立版的表单其他行都没有副标题 |
| 2026-12-18 | 玻璃参数不分三档，按形状短边连续计算，26、27 各一套 | 从 `NSGlassEffectView` 读出来的就是连续规律，照抄它动画途中也不会跳变 |
| 2026-12-18 | 四个玻璃类在头文件里弱链接，用前 `NSClassFromString` 确认；滤镜在不在按 `inputKeys` 里有没有 `inputSourceSublayerName` 判断 | 未知类型的 `CAFilter` 照样建得出、只是没有输入，退回路径不能靠建不建得出来判断 |
| 2026-12-18 | 参数表单独放 `SpringboardGlassParameters.swift` | 系统升级后只改这一处 |
| 2026-12-18 | 胶囊图层的 frame 一直是展开后的 250×30，只让玻璃形状、放大镜与占位文字动；里面套 15 那个 25 高的框上下居中 | 托管框的位置与大小和 15 完全一样，辅助进程不用改 |
| 2026-12-18 | 展开后放大镜离左边 11.5、占位文字移到 15 的文字起点；占位文字用白色 60% 不透明 | 与收起时的内缩一致；15 的 36% 在玻璃上太淡 |
| 2026-12-18 | 所有自搭玻璃共用一个 group 名 `com.MxIris.LaunchpadAwakener.glass`，明暗每次打开读 `AppleInterfaceStyle` | 文件夹的玻璃以后共用 |
| 2026-12-18 | 透视放在当前页图标的直接父图层上，模糊放在当前页的网格上，而不是整个图标区 | 普通 `CALayer` 把子图层压平到 z = 0，放在外层 `zPosition` 不产生纵深；只模糊当前页省离屏绘制 |
| 2026-12-18 | 第 5 步只做进场；iOS 风格下捏合暂时沿用 15 的整体淡入与缩放，第 6 步改成按散开值映射 | 按落地步骤拆分 |
| 2026-12-18 | 收起时网格不透明度用 40 步的关键帧动画画 s²，动画停在终点直到界面拆掉；收尾时刻取最长弹簧（截到 0.6 秒）与背景淡出两者中较长的 | 背景淡出不被截断；s² 不是线性的，单段弹簧画不出来 |
| 2026-12-18 | 捏合时网格不透明度取 v²、模糊取 10·(1 − v)，容器照 15 取 v；打开途中开始捏合时平移、模糊、不透明度交给手指，纵深弹簧自己落回 0 | 照收起的规则映射；纵深不跟手 |
| 2026-12-18 | 「收起途中再打开」的原地掉头只在界面层成立：控制器仍照旧先收尾、再新建界面 | 复用正在收起的界面要改窗口、焦点与 Dock 显隐，超出本提案；日常走得到的「打开途中收起」与「捏合放弃后飞出」都能掉头 |
| 2026-12-18 | 飞出的纵深终点从 SpringBoard 的 10000 改成视点距离的一半（约 2541） | C1 在测试机上录到收起时图标 0.03–0.1 秒就越过视点消失、越过前放大到盖满全屏：iOS 的飞出发生在锁屏盖下来时，被锁屏挡住；Launchpad 收起时露出的是桌面，照抄就一闪而过 |
| 2026-12-18 | 收尾时刻改为容器淡完（收起时长）即收，不再等最长弹簧 | 自审发现：容器 0.25 秒已全透明，多等的 0.35 秒里透明的全屏窗口会吃掉点击 |
| 2026-12-18 | 飞入的模糊滤镜用专用名字；飞入途中开始拖动的图标立即撤掉飞行动画，放大也不带动画 | 自审发现：按类型名会误撤网格自带的模糊；残留的叠加动画让被拖的图标偏离指针 |
| 2026-12-18 | 控制面板副标题先不提玻璃文件夹 | 本分支没有文件夹的玻璃，单独合入时说明要与实际一致 |
| 2026-12-18 | 实现完成，待用户看过后收尾 | 自审两轮后还要第三轮，结果写在报告里 |
| 2026-12-20 | 自搭玻璃改照活动窗口画：26 与 27 的参数表都换成活动窗口的读数，背板之上加高光层 | 用户要玻璃边缘像宣传视频与 Dock 那样，有一圈左上与右下更亮的柔和亮边。原先的表是在非活动窗口里读的，滤镜的暗边四周都露在外面，成了一圈暗线。实机截图后：26 的暗线没了，27 只有上下两边被高光盖住，亮边方向两个系统都与视频不同，见下面两行 |
| 2026-12-20 | 输出上限与 26 的高光 spread 按读数之间直线插值，全部读数存成测试夹具逐项核对 | 两者都没找到能吻合每个读数的公式；夹具让下次重读后改表有据可查 |
| 2026-12-20 | 高光的角度按 π − θ 换算到我们的图层 | 系统的高光在 SwiftUI 那棵 y 轴朝下的树里，我们的 y 轴朝上，照读数原值画是上下镜像：26 的读数照亮右上与左下，换算后才是宣传视频的左上与右下 |
| 2026-12-20 | 27 的高光借 26 的几何，背板滤镜暗边的色偏设 0（强度照读数） | 27 自己的高光只照上下两边，暗边在左右留下 1 像素暗线；用户要与宣传视频一样，26 的几何正是视频的样子。起初用强度 0 关暗边，MacBook 上左右两侧外面多出一列杂色，改用色偏 0。读数原值留在表的注释里 |
| 2026-12-20 | Implemented，编号 0016 | 所有分支合进 main 后全量测试、两个 scheme 的构建与测试机上的终检都通过 |
| 2026-12-20 | 配套文档与新术语 | 配套文档用现有的三份实现说明（复刻、独立版、控制面板），不另写使用指南：开关在两个 App 的设置里，副标题已说明；新术语「iOS 风格」「自搭玻璃」「散开值」已在术语表 |
