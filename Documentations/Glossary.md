# 术语表

本项目专有名词与约定用法。

跨项目通用的术语收录在全局术语表中，本表只收本项目特有的，不重复登记。全局表不在本仓库内，位于 iCloud Global 镜像的 `Documentations/Glossary.md`。

## 收录范围

**收**：项目自造词与内部代号、本项目内反复出现的缩写、通用术语在本项目里的特定含义、容易混淆的近义词对。

**不收**：语言与框架的通用术语（Swift 的 `optional`、Core Animation 的 `CALayer`）。

## 维护约定

提案或专题文章引入新术语时，同批次登记进本表。文档里首次出现该术语时展开一次并链到这里。

## 术语

按英文名 / 标识符字母序排列。

### Appcast（更新源）

Sparkle 读的一份 XML，列出可装的版本、各自的下载地址、EdDSA 签名与发布说明。本项目两个 App 各有一份（`LaunchpadAwakenerAppcast.xml`、`LaunchpadAppcast.xml`），每次发布只列这一版，作为附件挂在那次的 GitHub Release 上；App 读 `releases/latest/download/<文件名>`，所以只认最新的正式版。

- **主要出现在**：`Release.zsh`、两个 App 的 `Info.plist`（`SUFeedURL`）、[实现说明](Internal/AutomaticUpdates.md)

### Apps tile（Apps 格子）

Dock 里打开 Apps 的那一格。Dock 没有「Apps 格子」这个概念——Apps（`/System/Applications/Apps.app`，标识符 `com.apple.apps.launcher`）在它眼里就是一个普通的 App 格子，所以复刻按格子代表的包来认它，读 `-[Tile fileURL]` 再比路径与标识符。注入成功后它显示的是 Launchpad 的图标，因为点它打开的已经是复刻的 Launchpad；配置 App 自己的图标另带一个齿轮，好把两者区分开。

- **主要出现在**：`LaunchpadAwakenerPayloadCore/Host/DockAppsTile.swift`、[实现说明](Internal/DockAppsIcon.md)

### Badge source（角标来源）

App 图标右上角那个红色角标的出处。和 Dock 一样分三种，按这个顺序取第一个非空的：App 自己设的（`NSDockTile.badgeLabel`，经 LaunchServices 的 `StatusLabel` 读）、App 的 Dock 图标插件给的（暂未接入）、通知中心给的未读数。用户在「系统设置 › 通知」里关掉了某个 App 的角标，三种都不显示。文件夹的角标是里面各 App 纯数字角标之和，和为 0 不显示，与 15 相同。代码里的枚举是 `BadgeLabelSource`，合并规则在 `BadgeLabelStore`，两版共用；把数据送给界面的是宿主的 `SpringboardBadgeSource`，各宿主自己去拿，没有来源的宿主（如单元测试里的）不显示角标。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Data/BadgeLabels.swift`、`LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift`、[提案](Evolutions/0017-badges-and-live-icons.md)

### Display page（显示页）

[iOS 风格](#ios-styleios-风格)下打开的文件夹里显示的一页：把文件夹里的 App 按布局库里的顺序（库里各页依次）排成一列，每 9 个切成一页。它只存在于界面上，布局库里文件夹的页（「库里的页」）仍和主网格的一页一样大，所以切换样式、用整理窗口编辑都不改文件夹。在显示页上放下时，界面按紧挨在落点前面的那个 App 在这一列里的位置加 1 换算（落在页首时取后面那个的位置，这页只有它时才用 9p + k），再找到它落在库里哪一页的第几个，交给现有的编辑；直接用 9p + k 会在被拖的 App 往后跨显示页时差一位。说「文件夹的页」时要分清是哪一种：15 的面板显示的就是库里的页。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderDisplayPages.swift`、[实现说明](Internal/LaunchpadReplica.md)「iOS 风格的文件夹：显示页与库里的页」、[提案](Evolutions/0018-ios-style-folders.md)

### Dock gap（间隙）

拖着东西停在 Dock 上时，Dock 在自己的图标之间让出的空位：它往图标列表里插一个占位图标（`dummyTile`），每帧按指针挪动，放下时新图标顶替它。拖 App 时只在 App 区出现（访达之后、分隔条之前）。Dock 的 `dummyTileInDock` 标志会误报——指针直接落到某个图标正中时它为真，却没有让出空位——所以复刻松手前在 Dock 的锁内确认占位图标真在图标列表里，才让 Dock 收下 App。

- **主要出现在**：`LaunchpadAwakenerPayloadCore/Host/DockDropTarget.swift`、`LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface+DockDropping.swift`、[实现说明](Internal/LaunchpadReplica.md)「拖到 Dock 上」

### DockGlobalScanner（全局扫描）

在宿主自己的可写数据段里按「这个槽持有的对象是什么类」认出一个全局变量的做法。扫 Dock 可执行文件 `__DATA` 段的 `__common`、`__bss`、`__data` 三节，逐个指针槽过三道筛子：非空且按指针对齐、`malloc_size` 认得它且块不小于目标类的实例、读出的类正好等于目标类。复刻靠它拿到持有 `DockBar` 与 `DockGlobals` 的那两个全局；这两个全局在二进制里没有符号，也没有任何导出的路径通向它们。

它替掉了原先的「构建档案」——一张以 Dock 可执行文件 UUID 为键、按构建记着两个全局地址的表。那张表每条都要人工逆向，漏一条整个功能就不生效，所以取消了；现在 macOS 26 与 27 的任何 Dock 构建都直接工作。

- **主要出现在**：`LaunchpadAwakenerPayloadCore/Host/DockGlobalScanner.swift`、[实现说明](Internal/LaunchpadReplica.md)「关键设计决策」

### Dock placement（Dock 的摆法）

独立版一次显示里，窗口与 Dock 谁在上面。有三种：盖住（`covered`，窗口层级 27）、露出（`visible`，层级 19，网格给 Dock 留位置）、边缘唤出（`revealedAtEdge`，层级 19，Dock 设了自动隐藏，不留位置）。由设置「Keep the Dock Visible:」、Dock 的自动隐藏和系统能不能藏菜单栏推出，窗口建好时定下。注入版没有这个概念：它总是把 Dock 提到自己上面。

- **主要出现在**：`LaunchpadAwakenerStandaloneCore/StandaloneDockPlacement.swift`、[实现说明](Internal/StandaloneLaunchpad.md)「要露出 Dock，就把自己放到 Dock 下面一层」

### DockSwipe

系统手势在 Dock 那里的原始形态：CGEvent 类型 30、HID 事件类型 23 的事件，字段 123 是动作（3 为捏合或张开），124 是进度，132 是阶段。捏合手势就是读它实现的；它不是 macOS 27 的 Gestures.framework 识别出的手势。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardInputEvent.swift`、`SpringboardInputEvent+CoreGraphics.swift`

### Gentle reminders（温和提醒）

Sparkle 给后台 App 的一组代理方法：定时检查找到的更新先交给 App 决定怎么提醒，而不是由 Sparkle 直接开窗口（它对后台 App 会把窗口开在别的 App 后面）。注入版让 Sparkle 照常显示，开在后面时在菜单栏菜单顶上加「Install Update <版本>…」；独立版总是自己提醒，用 Dock 图标的角标和 Dock 菜单。用户主动检查不经过它。

- **主要出现在**：`LaunchpadAwakenerUpdating/UpdateReminder.swift`、`ApplicationUpdater.swift`、[实现说明](Internal/AutomaticUpdates.md)

### Host（宿主）

画 Launchpad 的那个进程，以及它提供给界面层的那组能力（`SpringboardHost`）：窗口、图层类、Dock 的几何、图标样式、壁纸、玻璃、托管文本框、输入法、卸载器、拖到 Dock 时的放下目标，以及读 15 的资源（贴图、语言）用的 Dock 包。Dock 里的宿主由 payload 提供，用 Dock 自己的类；独立版 App 是另一个宿主。每个进程启动时选定一次（`SpringboardHostSystem.bootstrap(host:)`），界面层只经它拿这些东西。不要和注入时的「目标进程」混用：目标进程只说注入到哪，宿主说的是界面层靠谁画。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift`、`LaunchpadAwakenerPayloadCore/Host/DockSpringboardHost.swift`、[实现说明](Internal/LaunchpadReplica.md)「模块结构」

### Injected build（注入版）

注入 Dock 的那一版：`LaunchpadAwakener.app` 经特权 daemon 把 payload 注入 Dock，Launchpad 画在 Dock 自己的窗口里，用 Dock 的图层类与玻璃，要关 SIP。与「独立版」相对：两版共用 `LaunchpadAwakenerSpringboardCore`，差别只在宿主。

- **主要出现在**：项目 `CLAUDE.md`、[实现说明](Internal/LaunchpadReplica.md)

### iOS style（iOS 风格）

与默认的「15 的样子」相对的四个样式开关的总称，四项各自独立、可以任意组合，默认都关：

- **iOS 打开动画**（`springboard-ios-opening-animation`）：图标打开时像 iOS 解锁那样从屏幕外围飞进格位、收起时飞出。
- **iOS 文件夹**（`springboard-ios-folders`）：3×3 的文件夹面板、每 9 个一页的[显示页](#display-page显示页)、弹簧开合与它的拖动规则。
- **玻璃**（`springboard-glass`）：文件夹面板、关着的文件夹底板与搜索框三处用自搭的液态玻璃，搜索框是一枚玻璃小胶囊。
- **iOS 角标与秒针**（`springboard-ios-badges`）：iOS 的角标与时钟上扫动的秒针。

四个键都是 `com.apple.dock` 域里的布尔值，两个 App 的设置里各有四行开关写它们（`LaunchpadStyleSetting`）。键不存在时按旧的单个开关读：旧键 `springboard-style` 是 `ios` 就读作开，所以以前打开「iOS 风格」的用户升级后四项都开；设置里第一次拨动任何一项时写全四个键并删掉旧键。每次打开读一次、存进那次的界面（`SpringboardInterface.style`），显示期间改开关只影响下一次打开。整屏背景不归这几个开关，仍是另一项设置（`springboard-background`）。代码里是 OptionSet `SpringboardStyle`（`.iOSOpeningAnimation`、`.iOSFolders`、`.glass`、`.iOSBadges`；`.launchpad15` 是全关，`.ios` 是全开），键名定义在 `LaunchpadStyleIdentity`。说「iOS 风格」不加限定时指四项全开。

- **主要出现在**：`LaunchpadAwakenerShared/LaunchpadStyleIdentity.swift`、`LaunchpadAwakenerSpringboardCore/Interface/SpringboardPreferences.swift`、`LaunchpadAwakenerSharedUI/LaunchpadStyleSetting.swift`、[提案](Evolutions/0016-ios-style-foundation.md)、[拆成四个开关的提案](Evolutions/0019-split-ios-style-switches.md)

### Jiggle mode（抖动模式）

长按图标或按住 Option 后，当前页面（文件夹开着时是文件夹里）的图标一起抖动的状态，可以接着拖动整理。15 的代码管它叫 `deleting`，因为 15 在这个状态下给 App Store 的 App 显示关闭按钮用来删除；注入版照做，独立版只抖动、不显示关闭按钮。不要和 15 代码里的 `editing` 混淆：那是「正在按着或拖着图标」，与抖动无关。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardJiggle.swift`、`SpringboardPagedGrids.isJiggling`、[实现说明](Internal/LaunchpadReplica.md)「关键设计决策」

### Kill switch（退回开关）

文件 `/tmp/LaunchpadAwakener.disabled`（路径常量 `KillSwitchIdentity.path`）。它存在时，所有「打开 Apps」的入口退回系统的 Apps，正在显示的界面在下一个事件时收起。界面失控、屏幕不能用时，经 ssh 创建它是出路；平时在注入版 App 的窗口与菜单栏里叫「Open the system's Apps instead」。在 `/tmp` 里，重启后自动消失。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardController.swift`、`LaunchpadAwakenerAppCore/KillSwitchController.swift`、项目 `CLAUDE.md`

### Live icon（实时图标）

图标随时间变的 App：日历显示今天的星期与日期，时钟显示当前时刻。15 的 Launchpad 靠各 App 的 Dock 图标插件画；复刻不加载插件，两版都在本进程用 IconServices 拼（`LiveIconRenderer`；日历照 CalendarUIKit 的做法自己画星期与日期，不加载 CalendarUIKit），所以跟着图标样式变。`SpringboardIconProvider` 按「显示的内容」（日历是哪一天，时钟是几点几分）缓存它们，界面显示期间由 `SpringboardLiveIcons` 在每个整分、换天、改时间、时区或语言变化时让它们重放，图标外观一变就按新样式全部重放，收起时停掉。15 样式下时钟按插件的偏好画秒针、每秒重画；iOS 风格的秒针是叠在图上的一层，连续扫动。画不出时显示 App 自己的静态图标。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/System/LiveIconRenderer.swift`、`LaunchpadAwakenerSpringboardCore/System/CalendarIconText.swift`、`LaunchpadAwakenerSpringboardCore/Interface/SpringboardLiveIcons.swift`、`LaunchpadAwakenerSpringboardCore/Interface/SpringboardClockSecondHandLayer.swift`、[实现说明](Internal/LaunchpadReplica.md)「日历的实时图标」「时钟的实时图标」、[提案](Evolutions/0017-badges-and-live-icons.md)

### Payload channel（payload 通道）

注入版 App 与 Dock 里的 payload 之间的直连 XPC 通道。payload 监听，App 连过去问状态：payload 镜像的 UUID、hook 装上没有、Dock 构建。payload 把自己的端点登记进 daemon 的注册表，所以 App 重开后能找回已经注入的 Dock。通道断了只说明 App 能说的少了，不说明 Dock 没注入。

- **主要出现在**：`LaunchpadAwakenerAppCore/PayloadChannel.swift`、`LaunchpadAwakenerPayloadCore/Integration/PayloadPeer.swift`、`LaunchpadAwakenerPayloadInterface/PayloadRequests.swift`、[控制面板实现说明](Internal/ControlPanel.md)

### Quick-exit guard（闪退保护）

从把 payload 交给 Dock 起 15 秒内退出的 Dock（注入途中就崩的也算）算作被 payload 弄崩的，连续三次就关掉自动注入，免得每个新起的 Dock 都被注入、再崩一次。用户在 App 里点「重启 Dock」退出的那个不算。

- **主要出现在**：`LaunchpadAwakenerAppCore/QuickExitGuard.swift`、[控制面板实现说明](Internal/ControlPanel.md)「关键设计决策」

### Replica layers（等价图层）

独立版用来代替 Dock 的 `ECGridLayer`、`ECImageGridLayer`、`ECTextLayer`、`ECShadowTextLayer` 与选中材质的纯 Core Animation 实现，照 Dock 的二进制逐条写成，在 Dock 里逐像素对照过。没有选定宿主时（单元测试）也用它们。注入版仍用 Dock 自己的类。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardReplicaLayers.swift`、[独立版实现说明](Internal/StandaloneLaunchpad.md)「关键设计决策」

### Resident payload（常驻 payload）

已经在 Dock 里、并经 [payload 通道](#payload-channelpayload-通道)回过话的 payload。payload 是映射进 Dock 的镜像，卸不掉，所以重新编译后要重启 Dock 才能换上新的；镜像 UUID 不是 App 包里那份的任何一个切片时，窗口把它标成「older build」。

- **主要出现在**：`PayloadInjectionCoordinator.ResidentPayload`、[控制面板实现说明](Internal/ControlPanel.md)「关键设计决策」

### Self-built glass（自搭玻璃）

`SpringboardGlassLayer`：照 `NSGlassEffectView` 在 macOS 26 与 27 上实际建出的图层，只用 QuartzCore 自己的类（`CABackdropLayer` 加 `glassBackground` 滤镜、`CASDFLayer`、`CASDFElementLayer`）搭出的一块液态玻璃，按活动窗口的样子画：背板之上还有一层 `CASDFKeyFillHighlightEffect` 的高光。注入版与独立版共用。它是图层树里普通的一层，能画成任意圆角形状、跟着外层缩放淡出、随事务做形状动画；只折射同一窗口里它下层的内容，不透出别的 App 的窗口。参数是从活动窗口里的 `NSGlassEffectView` 身上读来的内置表（`SpringboardGlassParameters`），系统升级后要重新读一次。系统缺类或滤镜时退回 15 的模糊。与「玻璃背景」不同：那是 `springboard-background` 设为 `glass` 时借 Dock 自己的玻璃控制器画的整屏背景，只在注入版的 27 上有。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/System/SpringboardGlassLayer.swift`、`SpringboardGlassParameters.swift`、[实现说明](Internal/LaunchpadReplica.md)「自搭玻璃：参数从哪来」

### Self-check（离屏自检）

开发构建在 Dock 启动、布局第一次加载时，不上屏地建一次界面，把 Dock 图层类的产物（网格类名、图标与标题的位置、文件夹缩略图、壁纸截图尺寸）写进日志，并把等价图层与 Dock 的类逐项对照。用来在不打开界面的情况下核对接线。正式构建没有它。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardSelfCheck.swift`

### Spread（散开值）

[iOS 风格](#ios-styleios-风格)飞入飞出里描述图标离格位多远的一个数 s：0 是散开，1 是归位。图标的位置是 C + (P − C)·(1.7 − 0.7·s)，P 是格位中心，C 是图标区中心再往上 16 点，所以 s 为 0 时图标在比格位远 0.7 倍距离的地方。打开时 s 以阻尼比 1、response 0.36 秒的弹簧从 0 走到 1，图标区的模糊随它从 6 降到 0；收起时以同一个弹簧走回 0，模糊升到 10，图标区的不透明度是 s²。捏合时 s 直接取手指给出的可见度。它只决定图标在平面里的位置；每个图标的纵深（`zPosition` 从 10000 到 0）是另一段按到 C 的距离定时长的弹簧，不跟着 s 走。取自 iOS 27.2 的 `SBCoverSheetIconFlyInAnimator`。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardFlyIn.swift`、[实现说明](Internal/LaunchpadReplica.md)「iOS 风格打开时图标飞入」

### Springboard

本项目沿用 macOS 15 的叫法：Launchpad 的主界面及其主控。代码里的 `Springboard*` 类型分别对应 15.5 的 `Springboard`、`ECSBSpringboard`、`ECSBLayer`、`ECSBGroupLayer` 等；与 iOS 的 SpringBoard 无关。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/`

### Standalone app（独立版）

不注入 Dock 的那一版：App「Launchpad」（`Launchpad.app`，bundle ID 前缀 `com.MxIris.LaunchpadAwakener.Launchpad`）自己开一扇盖住 Dock 所在那块屏幕的窗口（默认层级 27，连 Dock 与菜单栏一起盖住；可以设成露出 Dock，见[Dock 的摆法](#dock-placementdock-的摆法)），用等价图层画同一套 Launchpad，不需要关 SIP。布局存在自己的库里，首次启动从注入版的库导入；注入版把它当作启动器，即使装着也不放进布局。

- **主要出现在**：`LaunchpadAwakenerStandaloneCore/`、`LaunchpadAwakenerStandalone/`、[独立版实现说明](Internal/StandaloneLaunchpad.md)

### Text input helper（文本输入辅助进程）

嵌在 App 里的 LaunchAgent `LaunchpadAwakenerTextInput`，替 Launchpad 托管搜索框或改名框（一次一个），好让输入法能用；相当于 15 的 Dock 包里的 `com.apple.dock.ecti` 服务。payload 在 Dock 里用 `CALayerHost` 显示它的文本框，把按键与点按转发给它；它不可用时 payload 退回本地编辑。

它一旦被 launchd 拉起就常驻到注销，换了新构建也不会自己重启；控制面板显示它在不在运行、是不是旧版，App 启动时自动换掉被重新构建过的那份。

- **主要出现在**：`LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerTextInputCore/`、`LaunchpadAwakenerPayloadCore/Host/SpringboardRemoteTextField.swift`、`LaunchpadAwakenerAppCore/TextInputHelperState.swift`、[实现说明](Internal/LaunchpadReplica.md)「输入法靠一个托管文本框的辅助进程」、[控制面板实现说明](Internal/ControlPanel.md)「输入法辅助进程看进程表」

### Unsaved folder（未存的文件夹）

拖动时界面上已经出现、库里还没有的文件夹：停在 App 上 1 秒弹开的那个，或快速松手后库写好之前的那个。它的标识符是负数（`LaunchpadItemIdentifier.unsavedFolder`），库发布的新布局到达时按第一个 App 换成真正的文件夹；停住弹开的那个要在面板里松手才写库，拖出面板就解散，库里什么也不留。

- **主要出现在**：`LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface+FolderMaking.swift`、[实现说明](Internal/LaunchpadReplica.md)「建文件夹先在界面上做出来」
