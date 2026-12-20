# 0019 - 把「iOS 风格」拆成四个独立开关

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-20
- **最后更新**: 2026-12-20
- **所属愿景**: [iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)
- **关联提案**: [iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](0016-ios-style-foundation.md)（拆它的开关；它的玻璃、胶囊与飞入飞出不变）、[补上 macOS 15 的 App 角标与日历、时钟的实时图标](0017-badges-and-live-icons.md)（iOS 角标与秒针改由第四个开关决定）、[iOS 式文件夹](0018-ios-style-folders.md)（文件夹改由第二个开关决定，玻璃与它脱钩）
- **实现分支 / PR**: `feature/split-ios-style-switches`
- **配套文档**: 实现说明 [Launchpad 复刻](../Internal/LaunchpadReplica.md)（样式开关与各项归属）、[控制面板](../Internal/ControlPanel.md)（四个样式开关）、[独立版](../Internal/StandaloneLaunchpad.md)（设置窗口的四行）
- **网页版**: 同目录同名的 `.html`

## 摘要

两个 App 设置里的「iOS 风格」一行换成四个各自独立的开关，默认都关（即 macOS 15 的样子）：

- **iOS 打开动画**、**iOS 文件夹**、**玻璃**、**iOS 角标与秒针**，四个可以任意组合，每种组合都画得通。
- 和现在一样，改了开关下次打开 Launchpad 生效。已经打开「iOS 风格」的用户升级后看到四个都开着，样子不变。

## 动机

完整动机见愿景《[iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)》。这一步特有的：

- **一个开关管全部，只能全要或全不要**：`SpringboardStyle` 只有 `.launchpad15` 与 `.ios` 两个值（`LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPreferences.swift:6-16`），由 `com.apple.dock` 的 `springboard-style` 一个键决定（`:93-101`）。界面层二十几处分支都问同一个问题「是不是 `.ios`」，所以飞入飞出、3×3 文件夹、玻璃、搜索胶囊、iOS 角标、扫动的秒针总是一起出现、一起消失。
- **用户想分开选**：比如要 iOS 的文件夹但保留 15 的打开动画，或者只要玻璃。现在做不到，只能在终端里也找不到对应的键。
- **玻璃被绑在文件夹样式上**：关着的文件夹图标底板按 `folderStyle` 选 15 的白色方块还是玻璃（`SpringboardItemLayer.swift:391-402`），iOS 面板永远是玻璃（`SpringboardIOSFolderPanel.swift:186-189`），搜索胶囊永远是玻璃（`SpringboardControlLayers.swift:384-405`），15 的通栏面板永远是白色半透明。「材质」与「形状和动画」是两件事，现在却分不开。

## 前期调研

### 样式从哪来、在哪被读

- **读取**：`SpringboardPreferences.style`（`SpringboardPreferences.swift:95`）经 `style(in:)`（`:99-101`）只认严格等于 `ios` 的字符串。`SpringboardController.show` 建界面时读一次（`SpringboardController.swift:114`），存进这次的 `SpringboardInterface.style`（`SpringboardInterface.swift:37`、`:215`）；显示期间改偏好不影响已开着的界面。离屏自检同样读一次（`SpringboardSelfCheck.swift:29`），并把 `style.description` 写进日志（`:42`）；「Shown」日志也写它（`SpringboardController.swift:153`）。
- **只有界面层分支**：所有分支都在 `LaunchpadAwakenerSpringboardCore/Interface/`。其他模块只经 `LaunchpadStyleSetting` 读写这个键（`LaunchpadAwakenerSharedUI/LaunchpadStyleSetting.swift:16-58`），键名与取值在 `LaunchpadAwakenerShared/LaunchpadStyleIdentity.swift:10-14`。
- **宿主读哪个域**：注入版读 Dock 进程的 `UserDefaults.standard`，即 `com.apple.dock`（`PayloadCore/Host/DockSpringboardHost.swift:20`）；独立版读 `StandaloneEnvironment.dockPreferences`（`StandaloneCore/StandaloneSpringboardHost.swift:20`），同一个域。

### 每处分支属于哪一项

| 位置 | 现在问什么 | 拆开后归哪个开关 |
|---|---|---|
| `SpringboardInterface.swift:217-220`、`:254`、`:1153-1181`、`searchFieldDescription`（`:1889`） | 建 15 的搜索框还是玻璃胶囊，框与托管文字区的几何 | 玻璃 |
| `:225`（`SpringboardPagedGrids` 的 `folderStyle`）、`:508`（`putIcons` 设 `itemLayer.folderStyle`） | 关着的文件夹图标底板 | 玻璃 |
| `:288`（`OpenFolder.pageStyle`）、`:295`（`position.resolved(in:style:)`） | 文件夹页码是库里的页还是显示页 | iOS 文件夹 |
| `:826-835` `makeFolderPanel` | 15 的通栏面板还是 iOS 面板 | iOS 文件夹（面板材质另看玻璃） |
| `:1580` | 按在主页图标上能不能关掉正在打开的文件夹 | iOS 文件夹 |
| `:317-341` `setVisibility`、`:355`（`animateEntrance`）、`:403`（`animateExit`） | 1.05 缩放还是飞入飞出 | iOS 打开动画 |
| `:530-536` `putClockSecondHand`、`:567-576` `startLiveIcons`（经 `showsClockSecondHand(style:in:)`，`SpringboardPreferences.swift:118-120`） | 扫动的秒针与插件自己的秒针偏好 | iOS 角标与秒针 |
| `:743-757` `putBadge`、`SpringboardItemLayer.setStatusLabel(style:)`（`SpringboardItemLayer.swift:634-693`） | 15 的宿主角标还是 `SpringboardBadgeLayer`；文件夹角标带不带千分位 | iOS 角标与秒针 |
| `SpringboardInterface+Dragging.swift:564`、`:749`、`:776`、`:892-906` | iOS 面板的悬停、空页与显示页换算 | iOS 文件夹 |

### 文件夹与面板的材质

- **关着的文件夹图标**：`folderStyle` 的 `didSet`（`SpringboardItemLayer.swift:232-242`）重建底板与缩略网格；`makeFolderPlate`（`:391-402`）15 用白 0.9686、α 0.5 的普通图层（`folderBackdropColor`，`:165`），iOS 用 `SpringboardGlassLayer`。按下变暗、布局、缩放（`:318`、`:405`、`:561`）已经按 `backdropLayer is SpringboardGlassLayer` 分支，不看样式。缩略网格两种样式的几何相同（`SpringboardIOSFolderAnimationTests` 约 `:985-995` 断言两者的图标框与九个缩略图框一致），所以底板材质可以单独跟玻璃走。
- **15 的通栏面板**（`SpringboardFolderPanel.swift`）：`folderLayer` 下是被 `maskLayer` 遮住的 `maskContainerLayer`，里面依次是白色 `tintLayer`（`:78`，同一个 `folderBackdropColor`）、页与页码点；开合时 `tintLayer` 与 `maskLayer` 在同一个 0.25 秒的隐式动画事务里从文件夹底板的矩形与圆角变到面板矩形与圆角 36（`animateOpen` `:217-308`、`animateClose` `:310-373`）。面板打开时主页淡到 0、缩到 0.95（`showOpen` `:195-205`），所以面板背后只剩背景。它的页 `folderStyle` 固定 `.launchpad15`（`:64`），里面只有 App，没有文件夹，不受影响。
- **iOS 面板**（`SpringboardIOSFolderPanel.swift`）：`backgroundLayer` 是 `SpringboardGlassLayer`（`:89`、`makeBackgroundLayer` `:186-189`），挂在 `folderLayer` 下、`maskContainerLayer` 之外；标题编辑器 `SpringboardTitleEditorLayer(appearance: .ios)`（`:94`）；页 `folderStyle: .ios`（`:140`）。打开时主页模糊 9、蒙 25% 暗色但仍可见。
- **玻璃的退回**：`SpringboardGlassLayer` 建不出玻璃时用 `makeFallback`（`System/SpringboardGlassLayer.swift:290-300`）：一个带 15 模糊 30 与饱和度 1.8（`QuartzCorePrivate.blurAndSaturationFilters()`）的 `CABackdropLayer`，同样的圆角；`animateShape(from:to:animation:)` 对它照样动 position、bounds、cornerRadius（`:350-380`）。测试替换 `Components`（`:47-60`）就能走到它，`SpringboardIOSFolderAnimationTests.fallsBackToBlurWhenGlassUnavailable`（约 `:998`）验证过 iOS 面板在退回时照常弹簧开合。退回时会记一条「建不出玻璃」的日志（`:136-145`）。
- **玻璃形状随事务动画**：`SpringboardGlassLayer` 的 `shapeFrame` 与 `shapeCornerRadius` 改动按当前事务做隐式动画（类注释，`:21-24`），所以它能跟 15 面板那种 0.25 秒的隐式事务。

### 设置界面

- **控制面板**（`AppUI/ControlPanel/ControlPanelViewController.swift`）：`launchpadStyleSwitch` 与 `launchpadStyleRow`（`:89-90`，副标题「Glass search field and iOS animations. Takes effect the next time Launchpad opens.」）、悬停提示（`:226`）、SIP 开着时「Launchpad」一节只放这一行（`:234-243`）、正常时排在 `dockAppsIconRow` 与 `dockBuildRow` 之间（`:257-263`）、动作（`:324-326`）、观察（`:437-439`）、每次刷新读回（`:209`）。
- **独立版设置**（`StandaloneCore/StandaloneSettings.swift`）：`StandaloneSettingsViewController` 一个分组，行标题带冒号、没有副标题，「下次打开生效」写在悬停提示里（`:88-90`、`:100-101`、`:123-125`、`:144`）。
- **两边的设置**都持有一个 `LaunchpadStyleSetting`，经 swift-navigation 的 `observe` 把它的 `isIOSStyle` 同步到开关。

### 钉着样式的测试

`SpringboardPreferencesTests`、`LaunchpadStyleSettingTests`（SharedUI）、`SpringboardFlyInTests`、`SpringboardFlyOutVisibilityTests`、`SpringboardIOSFolderAnimationTests`、`SpringboardIOSFolderDraggingTests`、`SpringboardIOSFolderRenamingTests`、`SpringboardPositionTests`、`SpringboardSearchCapsuleTests`、`SpringboardBadgeLayerTests`、`LiveIconRendererTests`、`SpringboardGlassLayerTests`。它们大多用 `style: .ios` 或 `.launchpad15` 建界面，新模型里两者仍是「全开」与「全关」，读起来不变。

### 推测，待验证

- 15 的通栏面板换成玻璃后，开合 0.25 秒内多一块几乎通栏的背板滤镜，帧率应与 iOS 面板（面积小得多）或整屏的 Dock 玻璃背景相当；C1 在测试 MacBook 上录屏看是否掉帧。

## 提议方案

### 四个开关

- **iOS 打开动画**：开时打开 Launchpad 图标飞入、收起时飞出，捏合时按可见度散开；关时是 15 的整体 1.05 → 1 缩放与淡入。
- **iOS 文件夹**：开时是 3×3 面板、每 9 个一页的显示页、弹簧开合、合上时文件夹图标从面板大小缩回、面板背后主页的模糊与暗色、iOS 的改名框与标题字体、窄面板上的页码点、iOS 的拖动规则、记位置时按显示页记；关时是 15 的通栏面板与它的拖动规则。
- **玻璃**：决定文件夹面板、关着的文件夹图标底板与搜索框三处的材质，与文件夹样式无关。
  - 开：三处都是自搭玻璃（`SpringboardGlassLayer`），搜索框是 iOS 的玻璃胶囊。
  - 关：三处都是 15 的材质：底板是 15 的白 97%、α 0.5，搜索框是 15 的贴图框。iOS 面板在 15 里没有对应物，玻璃关时用 `SpringboardGlassLayer` 现成的非玻璃退回：15 的模糊与饱和度、同样的圆角、跟着同样的形状动画。
  - 15 的通栏面板在玻璃开时，白色的 `tintLayer` 换成一块 `SpringboardGlassLayer`，跟着面板原有的 0.25 秒隐式事务从底板形状长到面板形状、再缩回去。
  - 现有的 `springboard-background`（整屏背景是模糊壁纸还是 Dock 的玻璃）不归这个开关，仍是另一项设置。
- **iOS 角标与秒针**：开时是 iOS 的 `SpringboardBadgeLayer`（弹出、交叉淡化，文件夹角标带当前地区的千分位）与时钟上扫动的秒针；关时是宿主的 15 角标，时钟照插件自己的秒针偏好（`com.apple.clock.docktile.showSecondHand`）。

### 偏好与迁移

- **四个布尔键，都在 `com.apple.dock`**：`springboard-ios-opening-animation`、`springboard-ios-folders`、`springboard-glass`、`springboard-ios-badges`。和其他 `springboard-*` 键放在一起，两个宿主已经读这个域，不需要经 payload 通道。
- **读法**：每个开关单独看自己的键；键存在就按布尔值读。键不存在时，旧键 `springboard-style` 是 `ios` 则读作开，否则读作关。所以已开「iOS 风格」的用户什么都不用做，四项全开；在终端里只写了一个新键的，其余三项仍按旧键读。
- **写法**：任何一个 App 的设置里第一次改动任何一个开关，把四个键全部按当时显示的值写下，并删掉旧键。之后旧键不再存在，迁移只发生一次；没在设置里改过的用户，旧键一直留着、一直按它读，也不出错。
- **每次打开读一次**：四个开关在 `show` 时一起读，存进这次的界面；显示期间改开关只影响下一次打开。

### 每种组合怎么画

每个界面部件只问它自己那一项，规则如下；没列出的部件只受一项控制，组合不影响它。

- **iOS 打开动画 + 15 文件夹**：
  - 打开时没有文件夹开着：主页图标飞入，与现在的 iOS 风格相同。
  - 恢复上次开着的 15 面板时：15 面板打开时主页已淡到 0，飞入看不见，所以不挂飞入动画，只照 `setVisibility` 把面板从 1.05 缩到 1、淡入；收起时同理只放大淡出面板。
  - 捏合：可见度同时驱动开着的面板的缩放与主页的散开（主页在 15 面板下不可见时只缩放面板）。
- **15 打开动画 + iOS 文件夹**：iOS 面板背后主页仍可见，所以 `setVisibility` 与进退场把开着的 iOS 面板和主页一起从 1.05 缩到 1（各自绕自己的中心），不飞入；没有文件夹开着时与现在的 15 相同。
- **iOS 文件夹 + 玻璃关**：面板背景用 `SpringboardGlassLayer` 的退回（15 的模糊加同样圆角），开合弹簧、主页的模糊与暗色、标题与页码不变；底板是 15 的白色方块，合上时它照常从面板大小缩回，面板淡出、白色底板淡入。故意选的退回不记「建不出玻璃」的日志。
- **15 文件夹 + 玻璃开**：通栏面板的白色换成玻璃，形状在同一个隐式事务里从底板长到面板；底板是玻璃，打开时被面板盖住并隐藏，与现在相同。面板背后主页已淡出，玻璃折射的是背景（模糊壁纸或 Dock 玻璃）。
- **搜索框只看玻璃**：玻璃开就是胶囊，关就是 15 的贴图框，与另外三项无关。
- **角标与秒针只看第四项**：与文件夹样式无关，iOS 面板里的 App 角标也按这一项画。

### 两个 App 的设置

- **控制面板「Launchpad」一节**：原来的「iOS style」一行换成四行 `NSSwitch`，标题「iOS opening animation」「iOS folders」「Glass」「iOS badges and second hand」，各带一行副标题，以「Takes effect the next time Launchpad opens.」结尾；放在原来那一行的位置，即「Use the Launchpad icon for Apps」之后、「Dock build」之前。SIP 开着时这一节仍只有这四行。
- **独立版设置窗口**：原来的「iOS Style:」一行换成四行，照这个表单的写法：标题带冒号（「iOS Opening Animation:」「iOS Folders:」「Glass:」「iOS Badges and Second Hand:」）、没有副标题，说明与「下次打开生效」写在悬停提示里。
- **两边共用 `LaunchpadStyleSetting`**：它变成四个开关的设置，界面出现时与控制面板每次刷新时 `refresh()` 从偏好读回，终端里改的值也看得到。

### 自检与日志

离屏自检与「Shown」日志写出四个开关各自开没开（取代现在的「macOS 15's / the iOS style」），测试机上不打开界面也能确认读到了什么。

### 非目标

- **显示期间切换立即生效**：和其他 `springboard-*` 键一样下次打开生效，界面层的「每次显示读一次」不变。
- **改 `springboard-background`**：整屏背景是另一项设置，与玻璃开关无关，愿景也排除了把背景换成玻璃。
- **上面没写到的新样子**：只做四项的组合；比如「iOS 面板配 15 的白色」「15 面板配 iOS 的开合弹簧」这类新的混搭不做。

## 改动地图

路径省略前缀 `LaunchpadAwakenerPackage/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/LaunchpadAwakenerShared/LaunchpadStyleIdentity.swift` · `LaunchpadStyleIdentity` | 修改 | 加四个新键名；旧键改名为 `legacyKey` / `legacyIOSValue`，只留作迁移 | App 与界面层共用一处定义 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPreferences.swift` · `SpringboardStyle`、`SpringboardPreferences.style` / `style(in:)` | 修改 | `SpringboardStyle` 改成 `OptionSet`；按四个键加迁移读；`description` 写出四项 | 模型与读取 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardSelfCheck.swift`、`SpringboardController.swift` | 修改 | 自检与「Shown」日志写出四项 | 测试机上确认读到了什么 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift` | 修改 | 第 1 步所有分支先改成「四项全开」的判断，行为不变；之后各步把各自的分支改成只问自己那一项 | 每步都能单独构建、行为可验证 | 1–5 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardPreferencesTests.swift` | 修改 | 四个键、迁移、新键优先、`.launchpad15` 与 `.ios` 的含义 | 第 1 步的行为 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift`（`setVisibility`、`animateEntrance`、`animateExit`） | 修改 | 只问 `.iOSOpeningAnimation`；15 打开动画下 iOS 面板开着时主页一起缩放；15 面板挡住主页时不飞 | iOS 打开动画单独成立 | 2 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardOpenFolder.swift` · `SpringboardOpenFolder` | 修改 | 加 `hidesMainPages`（15 面板为真，iOS 面板为假） | 进退场按它决定缩放谁、飞不飞 | 2 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFlyInTests.swift`、`SpringboardFlyOutVisibilityTests.swift` | 修改 | 打开动画与文件夹样式的两种交叉组合 | 第 2 步的行为 | 2 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift`（`makeFolderPanel`、`position`、`restore`、`:1580` 的按压规则） | 修改 | 面板选型只问 `.iOSFolders`，面板材质另传玻璃项 | iOS 文件夹与玻璃脱钩 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface+Dragging.swift` | 修改 | 四处拖动规则只问 `.iOSFolders` | 同上 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPosition.swift` · `OpenFolder.pageStyle`、`resolved(in:style:)` | 修改 | 换算只看两边的 `.iOSFolders` | 只改玻璃等其他项时页码不跳 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardIOSFolderPanel.swift` · `SpringboardIOSFolderPanel` | 修改 | 构造时收「用不用玻璃」，不用时背景直接建成退回 | iOS 面板配玻璃关 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/SpringboardGlassLayer.swift` · `SpringboardGlassLayer` | 修改 | 加一个直接建退回模糊的入口，故意选的不记「建不出玻璃」日志 | 玻璃关时的 iOS 面板 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardItemLayer.swift` · `folderStyle`、`makeFolderPlate` | 修改 | 底板只看 `.glass`；`didSet` 只在玻璃项变了才重建 | 底板跟玻璃走 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPagedGrids.swift`、`SpringboardPageGrid.swift` | 修改 | `folderStyle` 照旧透传整份样式，只更新注释 | 底板跟玻璃走 | 3 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardIOSFolderAnimationTests.swift`、`SpringboardIOSFolderDraggingTests.swift`、`SpringboardIOSFolderRenamingTests.swift`、`SpringboardPositionTests.swift`、`SpringboardGlassLayerTests.swift` | 修改 | iOS 文件夹单开、配玻璃关；底板跟玻璃；页码换算只看文件夹项；故意的退回 | 第 3 步的行为 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderPanel.swift` · `SpringboardFolderPanel` | 修改 | 构造时收「用不用玻璃」；用时在 `maskContainerLayer` 之下加 `glassLayer`，开合时与 `maskLayer` 在同一事务里设形状，`tintLayer` 不加 | 15 面板配玻璃开 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift`（搜索框的建法、几何、托管文字区、`searchFieldDescription`） | 修改 | 只问 `.glass` | 胶囊与贴图框跟玻璃走 | 4 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFolderAnimationTests.swift`、`SpringboardSearchCapsuleTests.swift` | 修改 | 15 面板的玻璃随隐式事务；搜索框只看玻璃 | 第 4 步的行为 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift`（`putClockSecondHand`、`startLiveIcons`、`putBadge`）、`SpringboardPreferences.showsClockSecondHand(style:in:)`、`SpringboardItemLayer.setStatusLabel(style:)` | 修改 | 只问 `.iOSBadges` | 角标与秒针单独成立 | 5 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardBadgeLayerTests.swift`、`LiveIconRendererTests.swift` | 修改 | 角标与秒针只看第四项 | 第 5 步的行为 | 5 |
| `Sources/LaunchpadAwakenerSharedUI/LaunchpadStyleSetting.swift` · `LaunchpadStyleSetting` | 修改 | 四个开关的读（带迁移）与写（第一次写全四个键、删旧键），保留 `refresh()` | 两个 App 共用 | 6 |
| `Tests/LaunchpadAwakenerSharedUITests/LaunchpadStyleSettingTests.swift` | 修改 | 读、迁移、写、读回 | 第 6 步的行为 | 6 |
| `Sources/LaunchpadAwakenerAppUI/ControlPanel/ControlPanelViewController.swift` · `ControlPanelViewController` | 修改 | 一行换四行：开关、行、副标题、悬停提示、动作、观察；SIP 开着时那一节也换成四行 | 注入版的入口 | 6 |
| `Sources/LaunchpadAwakenerStandaloneCore/StandaloneSettings.swift` · `StandaloneSettingsViewController` | 修改 | 一行换四行，悬停提示 | 独立版的入口 | 6 |
| `Documentations/Visions/IOSStyleLaunchpad.md` | 修改 | 「我们选的方向」第 1、4、5 条从一个开关改写为四个开关 | 文档与代码同批 | 6 |
| `Documentations/Evolutions/0016-ios-style-foundation.md`、`0017-badges-and-live-icons.md`、`0018-ios-style-folders.md` | 修改 | 提到「iOS 风格」那一个开关的地方改成现状写法并链接本提案 | 关联提案写现状 | 6 |
| `Documentations/Internal/LaunchpadReplica.md` | 修改 | 「样式开关每次打开读一次」改写成四个开关与迁移；玻璃、搜索胶囊、飞入飞出、iOS 文件夹各段、iOS 角标、秒针各段写明归哪一项；加「15 面板的玻璃」与组合规则 | 实现说明跟上 | 1–6 |
| `Documentations/Internal/ControlPanel.md`（`:68`、`:86`）、`Documentations/Internal/StandaloneLaunchpad.md` | 修改 | 四行开关、迁移的写法、测试 | 实现说明跟上 | 6 |
| `Documentations/Glossary.md` | 修改 | 「iOS 风格」条目改写成四个开关的总称，列出各自的键 | 术语跟上 | 6 |
| `CLAUDE.md` | 修改 | 「结构」表 SharedUI 一行把「iOS 风格」开关改成四个样式开关 | 项目指令跟上 | 6 |

## 架构图

改了什么：

```text
LaunchpadAwakenerShared
~ LaunchpadStyleIdentity
+   springboard-ios-opening-animation / springboard-ios-folders / springboard-glass / springboard-ios-badges
    springboard-style = "ios"          (legacy, read only while a new key is absent)

LaunchpadAwakenerSharedUI
~ LaunchpadStyleSetting               four switches, migration on first write, refresh()
     ▲                                   ▲
LaunchpadAwakenerAppUI                LaunchpadAwakenerStandaloneCore
~ ControlPanelViewController          ~ StandaloneSettingsViewController
- "iOS style" row                     - "iOS Style:" row
+ 4 switch rows                       + 4 switch rows

LaunchpadAwakenerSpringboardCore
  Interface/
~   SpringboardStyle                  enum { launchpad15, ios }  →  OptionSet
                                      [.iOSOpeningAnimation, .iOSFolders, .glass, .iOSBadges]
~   SpringboardPreferences.style      four keys + legacy fallback
~   SpringboardInterface              each decision point asks for one option
~   SpringboardOpenFolder             + hidesMainPages
~   SpringboardFolderPanel            + glassLayer : SpringboardGlassLayer (when .glass)
~   SpringboardIOSFolderPanel         background: glass or deliberate blur
~   SpringboardItemLayer              plate follows .glass, not the folder style
~   SpringboardPosition               page index conversion by .iOSFolders only
  System/
~   SpringboardGlassLayer             + build the blur fallback on purpose (no failure log)
```

开关从四个键流到界面的决策点：

```text
com.apple.dock
  springboard-ios-opening-animation ─┐
  springboard-ios-folders ───────────┤   absent key → springboard-style == "ios"
  springboard-glass ─────────────────┤
  springboard-ios-badges ────────────┘
        │
        ▼
SpringboardPreferences.style  ──(once per show)──▶  SpringboardInterface.style : SpringboardStyle
        │
        ├─ .iOSOpeningAnimation ─▶ setVisibility / animateEntrance / animateExit
        │                           on: SpringboardFlyIn   off: 1.05 zoom
        │                           scales the open panel; main pages too when !hidesMainPages
        │
        ├─ .iOSFolders ──────────▶ makeFolderPanel        on: SpringboardIOSFolderPanel  off: SpringboardFolderPanel
        │                          position / restore      display pages vs stored pages
        │                          Dragging (4 rules), press on main-page icon closes opening folder
        │
        ├─ .glass ───────────────▶ panel background        on: SpringboardGlassLayer      off: 15 tint / blur fallback
        │                          SpringboardItemLayer    plate: glass vs white 97 % α 0.5
        │                          search field            capsule vs SpringboardSearchFieldLayer
        │
        └─ .iOSBadges ───────────▶ putBadge / setStatusLabel   SpringboardBadgeLayer vs host badge
                                   putClockSecondHand / startLiveIcons
                                                           sweeping hand vs plug-in preference
```

## 界面原型图

两个设置界面都只是一行换成四行，排布不变。

控制面板「Launchpad」一节（SIP 关着时；SIP 开着时这一节只有四行开关）：

```text
┌─ ControlPanelViewController : XiblessViewController ──────────────────┐
│ ReadinessBannerView                                                   │
├─ FormView (in NSScrollViewController) ────────────────────────────────┤
│ ┌ FormSectionView "General" ─────────────────────────────────────────┐│
│ │ …                                                                   ││
│ └─────────────────────────────────────────────────────────────────────┘│
│ ┌ FormSectionView "Launchpad" ───────────────────────────────────────┐│
│ │ Open the system's Apps instead                           [NSSwitch] ││
│ │ Use the Launchpad icon for Apps                          [NSSwitch] ││
│ │+iOS opening animation                                    [NSSwitch] ││
│ │+  Icons fly in and out. Takes effect the next time Launchpad opens. ││
│ │+iOS folders                                              [NSSwitch] ││
│ │+  3 × 3 folders that spring open. Takes effect the next time …      ││
│ │+Glass                                                    [NSSwitch] ││
│ │+  Glass folders and search field. Takes effect the next time …      ││
│ │+iOS badges and second hand                               [NSSwitch] ││
│ │+  iOS badges, Clock's sweeping hand. Takes effect the next time …   ││
│ │ Dock build                                       StatusIndicatorView││
│ │ Layout                                                [Organize…]   ││
│ └─────────────────────────────────────────────────────────────────────┘│
│ ┌ FormSectionView "Dock Injection" ┐  ┌ FormSectionView "Last Error" ┐ │
└───────────────────────────────────────────────────────────────────────┘
```

```text
  ControlPanelViewController : XiblessViewController<XiblessView>
    bannerContainer : XiblessView
      bannerView : ReadinessBannerView
    formScrollController : NSScrollViewController
      formView : FormView
        FormSectionView "General"
~       FormSectionView "Launchpad"
          killSwitchRow : FormRowView              action: killSwitchController.setEngaged(_:)
          dockAppsIconRow : FormRowView            action: dockAppsIconController.setEnabled(_:)
-         launchpadStyleRow : FormRowView          "iOS style"
-           launchpadStyleSwitch : NSSwitch        action: launchpadStyleSetting.setIOSStyle(_:)
+         openingAnimationRow : FormRowView        "iOS opening animation"
+           openingAnimationSwitch : NSSwitch      action: launchpadStyleSetting.setEnabled(_:for: .iOSOpeningAnimation)
+                                                  value: launchpadStyleSetting.options.contains(.iOSOpeningAnimation)
+         foldersRow : FormRowView                 "iOS folders"
+           foldersSwitch : NSSwitch               action / value: .iOSFolders
+         glassRow : FormRowView                   "Glass"
+           glassSwitch : NSSwitch                 action / value: .glass
+         badgesRow : FormRowView                  "iOS badges and second hand"
+           badgesSwitch : NSSwitch                action / value: .iOSBadges
          dockBuildRow : FormRowView               value: StatusLine.dockBuild(reportedBy:)
          layoutRow : FormRowView                  action: showOrganizer()
        FormSectionView "Dock Injection"
        errorSection : FormSectionView "Last Error"
```

独立版设置窗口：

```text
┌─ StandaloneSettingsWindowController ─ NSWindow (380 wide) ──────┐
│ ┌ FormSectionView (one section) ──────────────────────────────┐ │
│ │ Show Launchpad:                     [RecorderCocoa]          │ │
│ │ Open at Login                       [NSSwitch]               │ │
│ │+iOS Opening Animation:              [NSSwitch]               │ │
│ │+iOS Folders:                        [NSSwitch]               │ │
│ │+Glass:                              [NSSwitch]               │ │
│ │+iOS Badges and Second Hand:         [NSSwitch]               │ │
│ │ Check for Updates Automatically:    [NSSwitch]               │ │
│ │ Updates:                            [Check Now]              │ │
│ └──────────────────────────────────────────────────────────────┘ │
└──────────────────────────────────────────────────────────────────┘
```

```text
  StandaloneSettingsViewController : XiblessViewController<XiblessView>
    formView : FormView
~     FormSectionView
        FormRowView "Show Launchpad:"            KeyboardShortcuts.RecorderCocoa(.toggleLaunchpad)
        FormRowView "Open at Login"              openAtLoginSwitch : NSSwitch   action: StandaloneLoginItem.setOpensAtLogin(_:)
-       launchpadStyleRow : FormRowView "iOS Style:"
-         launchpadStyleSwitch : NSSwitch        action: launchpadStyleSetting.setIOSStyle(_:)
+       FormRowView "iOS Opening Animation:"     NSSwitch  action / value: launchpadStyleSetting, .iOSOpeningAnimation
+       FormRowView "iOS Folders:"               NSSwitch  action / value: .iOSFolders
+       FormRowView "Glass:"                     NSSwitch  action / value: .glass
+       FormRowView "iOS Badges and Second Hand:" NSSwitch action / value: .iOSBadges
        FormRowView "Check for Updates Automatically:"   automaticUpdatesSwitch : NSSwitch
        updatesRow : FormRowView "Updates:"      checkForUpdatesButton  action: updater.checkForUpdates()
```

窗口按内容定高（`fittingContentHeight()`），多三行后自动变高，不定新的尺寸。

## 详细设计

### 样式的形状

建议的形状，最终照 `apple-style-api-design` skill 在实现时定：

```swift
// LaunchpadAwakenerShared
public enum LaunchpadStyleIdentity {
    public static let preferencesDomain = "com.apple.dock"
    public static let iOSOpeningAnimationKey = "springboard-ios-opening-animation"
    public static let iOSFoldersKey = "springboard-ios-folders"
    public static let glassKey = "springboard-glass"
    public static let iOSBadgesKey = "springboard-ios-badges"
    /// The single switch before these four; read only while a new key is absent, removed on the first write.
    public static let legacyKey = "springboard-style"
    public static let legacyIOSValue = "ios"
}

// SpringboardCore
package struct SpringboardStyle: OptionSet, Sendable, Hashable, CustomStringConvertible {
    package let rawValue: Int
    package init(rawValue: Int)

    package static let iOSOpeningAnimation = SpringboardStyle(rawValue: 1 << 0)
    package static let iOSFolders = SpringboardStyle(rawValue: 1 << 1)
    package static let glass = SpringboardStyle(rawValue: 1 << 2)
    package static let iOSBadges = SpringboardStyle(rawValue: 1 << 3)

    /// macOS 15's Launchpad: every option off.
    package static let launchpad15: SpringboardStyle = []
    /// Every option on: what the single "iOS style" switch turned on.
    package static let ios: SpringboardStyle = [.iOSOpeningAnimation, .iOSFolders, .glass, .iOSBadges]

    /// "iOS opening animation on, iOS folders off, glass on, iOS badges off", for the logs.
    package var description: String { get }
}

extension SpringboardPreferences {
    package static var style: SpringboardStyle { get }
    static func style(in preferences: UserDefaults) -> SpringboardStyle
}
```

- `.launchpad15` 与 `.ios` 留着，现有测试的 `style: .ios` / `.launchpad15` 读起来仍是「全开」与「全关」。
- 现在的 `switch style { case .launchpad15: … case .ios: … }` 都改成 `if style.contains(.<那一项>)`。
- `SpringboardItemLayer.folderStyle` 照旧收整份样式，只读 `.glass`；`didSet` 比较 `folderStyle.contains(.glass) != oldValue.contains(.glass)` 才重建底板。
- `SpringboardPosition.OpenFolder.pageStyle` 照旧存这次的整份样式；`folderPageIndex(of:in:style:)` 只比较两边的 `.iOSFolders`。只改了玻璃或角标时，页码原样保留。

### 读法与迁移

```swift
static func style(in preferences: UserDefaults) -> SpringboardStyle {
    let legacyIsIOS = preferences.string(forKey: LaunchpadStyleIdentity.legacyKey) == LaunchpadStyleIdentity.legacyIOSValue
    func isOn(_ key: String) -> Bool {
        preferences.object(forKey: key) == nil ? legacyIsIOS : preferences.bool(forKey: key)
    }
    var style: SpringboardStyle = []
    if isOn(LaunchpadStyleIdentity.iOSOpeningAnimationKey) { style.insert(.iOSOpeningAnimation) }
    if isOn(LaunchpadStyleIdentity.iOSFoldersKey) { style.insert(.iOSFolders) }
    if isOn(LaunchpadStyleIdentity.glassKey) { style.insert(.glass) }
    if isOn(LaunchpadStyleIdentity.iOSBadgesKey) { style.insert(.iOSBadges) }
    return style
}
```

- 键存在时按 `bool(forKey:)` 读，终端里的 `-bool YES`、`-int 1`、字符串 `YES` 都算开。
- `LaunchpadStyleSetting` 用同一套规则读（经 `LaunchpadStyleIdentity` 的键，SharedUI 不依赖 SpringboardCore，规则写一份在 `LaunchpadStyleSetting` 里，两处由各自的测试钉住同一张真值表）。

### 设置的形状

```swift
@Observable @MainActor
public final class LaunchpadStyleSetting {
    public struct Options: OptionSet, Sendable, Hashable {
        public static let iOSOpeningAnimation, iOSFolders, glass, iOSBadges: Options
    }
    /// What the springboard would read now, legacy key included.
    public private(set) var options: Options
    public init(userDefaults: UserDefaults = LaunchpadStyleSetting.dockPreferences)
    /// Writes all four keys as `options` with this change, and removes the legacy key.
    public func setEnabled(_ isEnabled: Bool, for option: Options)
    public func refresh()
}
```

- `setEnabled(_:for:)` 先算出新的 `options`，再把四个键都按布尔值写下、删掉 `springboard-style`。四个都关时也写四个 `false`：旧键已删，写下的值就是用户的选择。
- `refresh()` 照旧只读不写，值没变时不改属性（`@Observable` 对相等的值也通知，控制面板每 3 秒刷新一次）。

### 进退场与开着的面板

```swift
protocol SpringboardOpenFolder {
    /// Whether the main pages are out of sight while this panel shows: macOS 15's panel fades them to 0.
    var hidesMainPages: Bool { get }
}
```

- `setVisibility(_:)`：
  - `.iOSOpeningAnimation` 开：开着的面板照现在缩放；`hidesMainPages` 为假（或没有面板）时主页按可见度散开。
  - 关：开着的面板缩放；没有面板或 `hidesMainPages` 为假时 `springboardLayer` 也缩放。
- `animateEntrance` / `animateExit`：飞入飞出只在 `.iOSOpeningAnimation` 开、且没有挡住主页的面板时挂；被缩放的图层取法与 `setVisibility` 相同。

### 15 面板的玻璃

- `SpringboardFolderPanel.init` 多一个 `usesGlass: Bool`（`makeFolderPanel` 传 `style.contains(.glass)`）。
- 用玻璃时：
  - 建 `glassLayer = SpringboardGlassLayer(appearance: .system, groupName: SpringboardIOSFolderPanel.glassGroupName)`，frame 为 `folderLayer.bounds`，插在 `maskContainerLayer` 之下。玻璃的外缘与高光会越过形状，放在遮罩里会被剪掉，这一点与 iOS 面板的做法相同。
  - `tintLayer` 不加进 `maskContainerLayer`。
- 凡是现在 `for panelLayer in [tintLayer, maskLayer]` 设 frame 与圆角的地方（`init`、`animateOpen` 的起止、`animateClose`），同一事务里再设 `glassLayer.shapeFrame` 与 `shapeCornerRadius`。玻璃形状随事务做隐式动画，时长、曲线与遮罩一致；中途反转时也从呈现值出发，与遮罩相同。
- 「减少动态效果」时 `folderLayer.opacity = 0` 整体淡出，`folderLayer.allowsGroupOpacity` 已是 false，玻璃单独淡出，不离屏绘制。

### iOS 面板的故意退回

- `SpringboardGlassLayer` 加一个入口，直接建退回的模糊。建议用一个静态工厂，或给 `Components` 加一个 `.blurOnly`。它与「建不出玻璃」走同一个 `makeFallback`，只是不调 `logFallback`。
- `SpringboardIOSFolderPanel.init` 多一个 `usesGlass: Bool`，`makeBackgroundLayer` 据此二选一。其余代码只认 `SpringboardGlassLayer` 的形状接口，不用改。

## 影响

### 用户可见变化

- 两个 App 的设置里，「iOS style」/「iOS Style:」一行换成四行开关。
- 现在能单独要某一项：比如只开玻璃，文件夹仍是 15 的通栏面板但材质是玻璃、底板是玻璃、搜索框是玻璃胶囊，打开动画与角标仍是 15 的。
- 两种新样子：15 的通栏面板配玻璃，iOS 面板配 15 的模糊。其余每种组合都由已有的部件拼成。
- 四项全开与原来的「iOS 风格」完全相同，四项全关与原来的默认完全相同。

### 可发现性

四行开关在原来那一行的位置。控制面板每行的副标题说明这一项管什么，且都写「下次打开生效」；独立版写在悬停提示里。四项默认都关：项目的定位是复刻 15。

### 数据与配置兼容

- **已开「iOS 风格」的用户**：`springboard-style = ios` 还在，四个新键都没有，四项都读作开，样子不变。在任何一个 App 里第一次改开关时，四个键按当时的值写下，旧键删掉。
- **没开过的用户**：没有任何键，四项都关，与现在相同。
- **回退到旧版 App**：旧版只认 `springboard-style`。迁移前回退一切照旧；迁移后旧键已删，旧版显示 15 的样子，用户在旧版里重新打开「iOS 风格」即可。
- 布局库不变，切换任何一项都不改用户的布局。

### 性能（玻璃配 15 的通栏面板）

15 面板几乎通栏，玻璃开时，开合的 0.25 秒内多一块大背板的 `glassBackground` 滤镜。玻璃参数按形状短边计算、在大尺寸处封顶，所以滤镜本身不随面积变复杂，代价主要在背板采样的面积上，与整屏的 Dock 玻璃背景是同一量级。面板打开后主页已淡出、静止不动，背板只在开合与翻页时重绘。C1 在测试 MacBook 上录屏核对开合时不掉帧；掉帧的话，先在决策日志记下实测，再决定是否在开合期间把玻璃换成退回的模糊。

## 落地步骤

1. **样式模型、四个键、迁移与读取**（已完成） —— 改动地图 `LaunchpadStyleIdentity`、`SpringboardStyle` / `SpringboardPreferences`、`SpringboardSelfCheck` / `SpringboardController`、`SpringboardInterface`（判断改成「四项全开」）、`SpringboardPreferencesTests`
   - 依赖：无
   - 行为：`readsEveryOptionOffWhenNoKeyIsSet`；`readsEachOptionFromItsOwnKey`；`readsAbsentKeysAsOnWhileLegacyStyleIsIOS`；`prefersNewKeyOverLegacyStyle`；`ignoresLegacyValueOtherThanLowercaseIOS`；`launchpad15IsEmptyAndIOSHoldsAllFourOptions`；`describesEachOptionForTheLogs`；`readsStyleOncePerShow`
   - 验收：`queued-build swift test --filter SpringboardPreferencesTests` → 退出码 0；不带过滤的全量 `swift test` 退出码 0，证明界面行为不变（只有单元测试）
   - 证据：`--filter SpringboardPreferencesTests` 10 个测试退出码 0（改前新 API 不存在、编译失败）；全量 `swift test` 退出码 0（566 个测试等全部通过）。混搭组合这一步整体按 15 画，由第 2–5 步各自拆开
2. **iOS 打开动画单独成立**（已完成） —— `SpringboardInterface`（`setVisibility`、`animateEntrance`、`animateExit`）、`SpringboardOpenFolder.hidesMainPages`、`SpringboardFlyInTests`、`SpringboardFlyOutVisibilityTests`
   - 依赖：步骤 1
   - 行为：`fliesInWithIOSOpeningAnimationAlone`；`zoomsFrom105WithoutIOSOpeningAnimationEvenWithIOSFolders`；`scalesOpenIOSPanelAndMainPagesTogetherInLaunchpad15Opening`；`scalesOpenLaunchpad15PanelInIOSOpening`；`skipsFlyInWhileLaunchpad15PanelHidesMainPages`；`pinchSpreadsMainPagesOnlyWhenTheyShow`
   - 验收：`queued-build swift test --filter "SpringboardFlyInTests|SpringboardFlyOutVisibilityTests"` → 退出码 0；全量退出码 0；测试机上的录屏并入 C1
   - 证据：`--filter "SpringboardFlyInTests|SpringboardFlyOutVisibilityTests"` 26 个测试退出码 0（改前 11 个 issue）；全量退出码 0（572 个）。「iOS 面板配 15 打开」要等第 3 步建得出 iOS 面板，先以 `withKnownIssue` 写好，第 3 步去掉。录屏并入 C1
3. **iOS 文件夹与玻璃脱钩，底板跟玻璃，iOS 面板的退回**（已完成） —— `makeFolderPanel` / `position` / `restore` / 按压规则、`SpringboardInterface+Dragging`、`SpringboardPosition`、`SpringboardIOSFolderPanel`、`SpringboardGlassLayer`（故意的退回）、`SpringboardItemLayer`、`SpringboardPagedGrids` / `SpringboardPageGrid`、第 3 步的测试
   - 依赖：步骤 1
   - 行为：`buildsIOSPanelWithIOSFoldersAlone`；`iOSPanelUsesBlurFallbackWhenGlassIsOff`；`deliberateBlurDoesNotLogGlassFailure`；`iOSPanelBlurFallbackSpringsWithThePanel`；`folderPlateFollowsGlassNotFolderStyle`；`closingZoomLandsOnPlainPlateWhenGlassIsOff`；`keepsFolderPageIndexWhenOnlyGlassOrBadgesChanged`；`convertsFolderPageIndexWhenIOSFoldersChanged`；`dragRulesFollowIOSFoldersAlone`；`pressOnMainPageIconClosesOpeningIOSFolderWithIOSFoldersAlone`
   - 验收：`queued-build swift test --filter "SpringboardIOSFolder|SpringboardPositionTests|SpringboardGlassLayerTests"` → 退出码 0；全量退出码 0；测试机上的截图与录屏并入 C1
   - 证据：`--filter "SpringboardIOSFolder|SpringboardPositionTests|SpringboardGlassLayerTests"` 93 个测试退出码 0（改前 10 条新测试加第 2 步那条失败）；全量退出码 0（582 个）；第 2 步的已知问题已去掉、正常通过。实机样子并入 C1
4. **15 面板与底板的玻璃，胶囊与贴图框**（已完成） —— `SpringboardFolderPanel`（`glassLayer`）、`SpringboardInterface`（搜索框）、`SpringboardFolderAnimationTests`、`SpringboardSearchCapsuleTests`
   - 依赖：步骤 3
   - 行为：`launchpad15PanelUsesGlassWhenGlassIsOn`；`launchpad15PanelGlassGrowsFromPlateInTheSameTransactionAsTheMask`；`launchpad15PanelGlassTurnsBackWithACloseWhileOpening`；`launchpad15PanelKeepsWhiteTintWhenGlassIsOff`；`launchpad15PanelGlassSitsOutsideTheMask`；`searchFieldIsCapsuleOnlyWhenGlassIsOn`；`searchFieldIsLaunchpad15FieldWhenGlassIsOffWhateverElseIsOn`；`hostsSearchTextAtTheGeometryOfTheFieldShown`
   - 验收：`queued-build swift test --filter "SpringboardFolderAnimationTests|SpringboardSearchCapsuleTests"` → 退出码 0；全量退出码 0；独立版 `--self-check` 在测试 MacBook 上写出四项与搜索框（胶囊或 15 的框）并入 C1
   - 证据：`--filter "SpringboardFolderAnimationTests|SpringboardSearchCapsuleTests"` 19 个测试退出码 0（改前面板的 5 条编译不过、胶囊与托管框共 3 例失败）；全量退出码 0（590 个）。独立版 `--self-check` 与只开玻璃的实机样子并入 C1
5. **角标与秒针的开关**（已完成） —— `putClockSecondHand` / `startLiveIcons` / `putBadge`、`showsClockSecondHand`、`setStatusLabel`、`SpringboardBadgeLayerTests`、`LiveIconRendererTests`
   - 依赖：步骤 1
   - 行为：`drawsIOSBadgeWithIOSBadgesAlone`；`drawsHostBadgeWhenIOSBadgesIsOffEvenWithIOSFolders`；`groupsFolderBadgeDigitsOnlyWithIOSBadges`；`sweepsSecondHandOnlyWithIOSBadges`；`honoursPluginSecondHandPreferenceWhenIOSBadgesIsOff`
   - 验收：`queued-build swift test --filter "SpringboardBadgeLayerTests|LiveIconRendererTests"` → 退出码 0；全量退出码 0；自检日志里的时钟出图与秒针并入 C1
   - 证据：`--filter "SpringboardBadgeLayerTests|LiveIconRendererTests"` 32 个测试退出码 0（改前 5 条新测试 10 个问题）；全量退出码 0（595 个）；源码里不再有 `style == .ios` 这类整体判断。自检日志里的时钟出图与秒针并入 C1
6. **两个 App 的四行开关与写入时迁移**（已完成） —— `LaunchpadStyleSetting`、`LaunchpadStyleSettingTests`、`ControlPanelViewController`、`StandaloneSettings`、文档各行
   - 依赖：步骤 1
   - 行为：`readsFourSwitchesFromTheirKeys`；`readsLegacyIOSValueAsAllFourOn`；`firstChangeWritesAllFourKeysAndRemovesLegacyKey`；`writesFalseForSwitchesTurnedOff`；`refreshReadsBackValuesChangedInTerminal`；`refreshDoesNotWrite`
   - 验收：`queued-build swift test --filter LaunchpadStyleSettingTests` → 退出码 0；两个 scheme 的 `queued-build ./RunScript.sh --no-launch` 退出码 0、切片校验通过；测试 MacBook 上 `defaults write com.apple.dock springboard-style ios` 后打开控制面板四项都开，切一项后 `defaults read com.apple.dock` 有四个新键、没有 `springboard-style`；要你看：两边四行开关的位置与文字
   - 证据：`--filter LaunchpadStyleSettingTests` 9 个测试退出码 0（改前新 API 不存在、编译失败）；全量退出码 0（595 个）；两个 scheme 的 RunScript 退出码 0，daemon / payload 切片 x86_64 arm64 arm64e。控制面板四项与迁移的实机核对并入 C1

C1. **检查点：四个开关在两版上各自成立、任意组合都画得通**（已完成） —— 依赖：步骤 2、3、4、5、6
   - 验收：
     - 在测试 MacBook（macOS 27）上，注入版与独立版各做：每个开关单开一次、四项全开、四项全关，各打开一次 Launchpad；用 `screencapture -v` 录下文件夹的开与合、Launchpad 的打开与收起，或在关键帧截图。
     - 看到什么算成功：四项全开与原「iOS 风格」相同，四项全关与 15 相同；单开玻璃时 15 通栏面板是玻璃、从底板长出，搜索框是胶囊；单开 iOS 文件夹时 iOS 面板是 15 的模糊、底板是白色，合上时缩回白色底板；单开打开动画时图标飞入、文件夹是 15 的；单开角标时角标与秒针是 iOS 的。录屏里 15 面板配玻璃开合不掉帧。
     - 26 虚拟机：照「只换 payload」的做法换上新 payload，验四项全开（注入后签名全吻合、打开是 iOS 风格），测完还原。
   - 证据：MacBook 27.2.1 两个 App 部署后 23 个 Dock 方法 0 不符、各批 hook 装上；只有旧键时控制面板四项全开，拨「Glass」写下四个新键并删掉旧键；A–F 六种配置逐一截图与录屏，样子与提案一致（只开玻璃时 15 通栏玻璃面板开合 60 fps），每次「Shown」行与设置一致；独立版自检全开写 `search capsule …, glass`、全关写 `search field …, macOS 15's`；26.6.2 虚拟机只换 payload、四项全开后 0 不符、文件夹开成 3×3 玻璃面板，测完还原。要你看：只开 iOS 文件夹时面板的模糊边缘很淡；角标没有可显示的计数，iOS 角标的样子没上屏

## 实测结果

- **完整验证**：2026-12-20 在合并后的代码上（main 与各功能分支合并后同一棵树）全量 `swift test` 退出码 0，约 1000 个测试；注入版与独立版的 `RunScript.sh` 都退出码 0，daemon 与 payload 切片 `x86_64 arm64 arm64e`；测试 MacBook 部署最终构建后打开文件夹，四项全开时是 iOS 的 3×3 玻璃面板，四项全关时是 15 的通栏面板，两次都正常。
- **测试机**（详见检查点 C1 的证据）：A–F 六种配置、迁移（只有旧键时四项全开，在设置里拨一次写下四个新键并删掉旧键）、独立版自检、26 虚拟机（只换 payload、四项全开）都通过；只开玻璃时 15 的通栏玻璃面板开合 60 fps。

## 后续项

- **用户未确认：只开 iOS 文件夹时面板的模糊边缘**：iOS 面板的模糊落在已经模糊压暗的主页上，边缘很淡。
- **用户未确认：iOS 角标的样子**：测试 MacBook 上暂时没有可显示的角标计数，没上屏看过。
- **用户未确认：独立版设置窗口里的四行开关**：没上屏看过。
- **26 虚拟机只验了四项全开**：照「只换 payload」的做法注入，其余组合没在 26 上看。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-20 | Created as Draft | 一个「iOS 风格」开关只能全要或全不要，用户想分别选择打开动画、文件夹、玻璃、角标与秒针 |
| 2026-12-20 | 拆成四个独立开关，默认都关 | 用户批准；四项各管一块互不重叠，默认关延续「复刻 15」的定位 |
| 2026-12-20 | 玻璃单独成一项，管文件夹面板、文件夹底板与搜索框三处材质，与文件夹样式无关 | 用户批准；材质与形状、动画是两件事 |
| 2026-12-20 | iOS 面板在玻璃关时用 `SpringboardGlassLayer` 现成的模糊退回；15 面板在玻璃开时把白色换成跟着隐式事务的玻璃 | 用户批准；iOS 面板在 15 里没有对应物，退回已有测试覆盖 |
| 2026-12-20 | `springboard-background` 仍是另一项设置 | 用户批准；整屏背景与部件材质无关 |
| 2026-12-20 | 仍是每次打开读一次，下次打开生效 | 用户批准；与其他 `springboard-*` 键一致 |
| 2026-12-20 | 四个布尔键放 `com.apple.dock`；新键缺失时旧键为 `ios` 即读作开；第一次在设置里改动写全四个键并删旧键 | 用户批准；老用户升级后样子不变，迁移只发生一次 |
| 2026-12-20 | 建议 `SpringboardStyle` 改成 `OptionSet`，`.launchpad15` 为空、`.ios` 为全开，各分支只问自己那一项；最终形状实现时照 `apple-style-api-design` 定 | 用户批准；现有测试读起来不变 |
| 2026-12-20 | 底板材质跟玻璃走，不跟文件夹样式 | 用户批准；两种文件夹样式的底板几何本来相同 |
| 2026-12-20 | 控制面板与独立版各把一行换成四行开关，`LaunchpadStyleSetting` 变成四个开关的设置并保留 `refresh()`；SIP 开着时那一节只有这四行 | 用户批准 |
| 2026-12-20 | 自检与「Shown」日志写出四项 | 用户批准；测试机上不打开界面也能确认读到了什么 |
| 2026-12-20 | 可选工序：用了带验收，没用独立方案对比与做小实验 | 用户选了带验收；轻量档且没有技术未知，后两道没有问 |
| 2026-12-20 | 15 打开动画下 iOS 面板开着时，面板与主页一起从 1.05 缩放；iOS 打开动画下 15 面板挡住主页时不挂飞入 | 起草时定：iOS 面板背后主页可见，只缩面板会让两者不一致；15 面板下主页已淡出，飞入看不见 |
| 2026-12-20 | 15 面板的玻璃放在遮罩容器之外，不原地替换 `tintLayer` | 起草时定：玻璃的外缘与高光越过形状，放进遮罩会被剪掉；iOS 面板也是这样摆的 |
| 2026-12-20 | 故意选的模糊退回不记「建不出玻璃」的日志 | 起草时定：那条日志用来发现系统上玻璃坏了，不能被正常设置刷屏 |
| 2026-12-20 | 独立版四行照它表单的写法：标题带冒号、没有副标题，说明写在悬停提示里 | 起草时定：沿用 iOS 风格地基提案定下的独立版表单写法 |
| 2026-12-20 | 用户批准，开始实现；每步交给新开的 subagent 实现，带验收 | 简报看过后批准 |
| 2026-12-20 | 第 2 步「iOS 面板配 15 打开」的测试先以已知问题写好，第 3 步去掉 | 那个组合要等第 3 步按 `.iOSFolders` 选面板才建得出来；第 2 步实际也依赖第 3 步的面板选型 |
| 2026-12-20 | Implemented，编号 0019 | 所有分支合进 main 后全量测试、两个 scheme 的构建与测试机上的终检都通过 |
| 2026-12-20 | 配套文档与新术语 | 配套文档是复刻、控制面板与独立版三份实现说明，不另写使用指南：设置里四个开关的副标题已说明；没有新术语，术语表「iOS 风格」条目已改写成四个开关的总称 |
