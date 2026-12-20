# 0018 - iOS 式文件夹

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-18
- **最后更新**: 2026-12-20
- **所属愿景**: [iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)
- **关联提案**: [iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](0016-ios-style-foundation.md)（用它的开关与 `SpringboardGlassLayer`）、[补上 macOS 15 的 App 角标与日历、时钟的实时图标](0017-badges-and-live-icons.md)（文件夹的角标）、[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)（文件夹归其中的「iOS 文件夹」开关）
- **实现分支 / PR**: `feature/ios-style-folders`（叠在 `feature/badges-and-live-icons` 上）
- **配套文档**: 实现说明 [Launchpad 复刻](../Internal/LaunchpadReplica.md)（iOS 风格的文件夹：几何、显示页、开与合、拖进拖出、改名框）
- **网页版**: 同目录同名的 `.html`

## 摘要

「iOS 文件夹」开关（提案《[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)》的四个开关之一，旧键 `springboard-style = ios` 读作开）打开时，文件夹照 iPhone 的样子开合：

- 点文件夹，它的图标直接放大成屏幕中央一块 3×3 的面板，里面的小图标长成完整的图标；面板上方是左对齐的粗体标题。
- 背后的主页模糊并蒙上一层暗色，不缩小、不消失。
- 每页 9 个，在面板里左右翻页，页码点在面板底部。
- 合上时面板缩回文件夹图标，图标从面板的大小一路缩回原处。
- 「玻璃」开关也开着时，面板与关着的文件夹图标底板是玻璃。

布局库不变，切换开关不改用户的文件夹；默认模式仍是 15 的通栏面板。

## 动机

完整动机见愿景《[iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)》。这一步特有的：

- **现在只有 15 的通栏面板**：`SpringboardFolderMetrics`（`LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderMetrics.swift`）让面板横跨几乎整个宽度（左右边距至少 90），列数等于主网格，行数随 App 数增长。`SpringboardFolderPanel.animateOpen`（`SpringboardFolderPanel.swift:205`）在 0.25 秒内把面板从文件夹图标的底板矩形拉到通栏，主页同时淡到 0 并缩到 0.95；面板只是半透明白（`folderBackdropColor`，白 0.9686、α 0.5），没有模糊。用户给的参考里，文件夹是从图标位置放大出来的一块小方面板，背后的主页模糊但还在。
- **用户要文件夹是玻璃**：除了整屏背景，其他模糊都换成玻璃，文件夹是用户点名的两处之一（另一处是搜索框）。

## 前期调研

### 现状代码

- **开合**：`SpringboardInterface.openFolder`（`SpringboardInterface.swift:530`）、`closeFolder(animated:)`（`:563`）、`dismissFolderImmediately`（`:649`）；主页的空位在文件夹合上 250 ms 后补上（`closeMainPagePlaceholder`，`:622`）。`isAnimatingFolder` / `isOpeningFolder` / `isClosingFolder` 挡住动画期间的输入。`animateClose` 能把还在进行的打开倒回去（`SpringboardFolderAnimationTests`、`SpringboardFolderInterruptionTests`）。`restore(_:)`（`:249`）重新打开上次开着的文件夹时用 `showOpen`，不做动画。
- **面板的图层**（`SpringboardFolderPanel.init`，`:45`）：`folderLayer` → 被 `maskLayer` 遮住的 `maskContainerLayer`（`tintLayer`、`pages.scrollLayer`、`pages.pagerControlLayer`），加 `titleLayer`（Light 28）与 `titleEditorLayer`。`folderLayer` 直接挂在 `containerLayer` 上，与 `springboardLayer` 同一坐标空间。
- **页的大小存在库里，等于主网格的一页**：`LaunchpadFolder.appending(_:itemsPerPage:)`（`SpringboardInterface+FolderMaking.swift:28`）用 `SpringboardPreferences.itemsPerPage`；`LaunchpadStoreEditing.tidyUp(itemsPerPage:)`（`Data/LaunchpadStoreEditing.swift:190`）按行数 × 列数溢出到下一页；整理窗口（`AppCore/LaunchpadOrganizer*`）编辑的是同一个库。
- **页格子跟着主网格**：`SpringboardPageGrid.init` 取主网格的列数与格子大小（`SpringboardPageGrid.swift:66-87`），`SpringboardPagedGrids` 按 `pageStride` 与 `pageFrame` 排页。
- **拖动编辑说的是库里的页**：`editForDrop`（`SpringboardInterface+Dragging.swift:806`）产出的编辑写着库里的页标识与序号；悬停在文件夹上 `springLoad`（`:494`）打开它，`carryDraggedItemIntoOpenFolder`（`:507`）按 `pageGrid.capacity` 把拖着的 App 放进当前页；拖出面板（`evaluateDrag` 按 `panelFrame` 判断，`:329`）走 `leaveFolder`（`:556`）。
- **新建文件夹**：快速放下走 `dropIntoNewFolder`（`+FolderMaking.swift:61`），两张图飞进缩略图 0 与 1，0.75 秒后打开；悬停走 `springLoadNewFolder`（`:167`）。
- **关着的文件夹图标**：`SpringboardItemLayer.makeFolderLayersIfNeeded`（`SpringboardItemLayer.swift:322`）建 `backdropLayer` 方圆与 3×3 的 `ECImageGridLayer`（间距 4，`thumbnailSide(forIconSide:)` 夹在 1…32 pt，`:419`）。
- **改名框**：`startRenaming`（`SpringboardInterface.swift:668`）经 `host.makeHostedTextField(configuration:)` 交给输入法辅助进程（注入版）或本地编辑（独立版）；配置 `SpringboardHostedTextFieldConfiguration`（`SpringboardHost.swift:291`）只有字号，没有字重与对齐，辅助进程照它建 `NSTextField`（`TextInputCore/TextInputService.swift:118-127`），消息是 `LaunchpadAwakenerShared/TextInputMessages.swift` 的 `TextInputFieldConfiguration`。

### iOS 的文件夹（iOS 27.2 真机 cache，SpringBoardHome）

- **弹簧**：`SBHFolderOpenSettings`（`0x1C4CCB218`）与 `SBHFolderCloseSettings`（`0x1C4CCB414`）相同：mass 1、stiffness 341.51、damping 36.96、曲线 linear，即阻尼比 1.0、response 约 0.34 秒。
- **淡入淡出**：打开时外层 0.4 秒 easeIn，内层 0.3 秒、延迟 0.1、easeIn；关闭时外层 0.3 秒、延迟 0.15、easeIn，内层 0.2 秒 easeOut。这两组数值的对象没查清；模拟器录屏表明不是主页的模糊（见下一节）。
- **什么在缩放**：文件夹图标从自身大小放大到面板的 `scalingViewFrame`，每个轴各算，scale = 1 + f·(Z − 1)，不强制正方形（`0x1C4BF5678`、`0x1C4B52044`）；同时与真面板交叉淡化（`setFloatyFolderCrossfadeFraction:`）；里面的小图标由 `_SBInnerFolderIconZoomAnimator` 放大成完整图标。主屏不缩放（`maxHomeScreenZoomScale` 为 1）。
- **面板与背景**：面板 `SBFolderBackgroundView` 是 `_UIViewGlass`（variant 1，identifier 5，`0x1C4B63424`）；背后的遮罩是 recipe `folderExpandedBackgroundHome`：模糊半径 9、backdropScale 0.25、浅白 0.157、α 0.25，打开时整体 α 0 → 1。降低透明度时改成黑 0.6 / 0.8。
- **尺寸**（`configureFloatyFolderConfiguration:` `0x1C4CA1544`）：iPhone 3×3，宽 = (n + 1)·列间距 + n·图标宽，高 = n·(图标高 + 行间距) + 16（显示标签时）+ 36（页码区），圆角 38；iPad 4×4，487 见方、圆角 55；大 iPad 617 见方、圆角 79。
- **标题**：`SBFolderTitleTextField`，system 34 pt Bold，白色，自然对齐（从左到右的语言即左对齐），放不下时缩小到最小 20 pt；编辑时是圆角 14 的圆角矩形背景；水平内缩 iPhone 7 / iPad 15，底边内缩 −3 / −8。
- **页码点**：页码区高 36，`pageControlCustomPadding` (0, 8)，只有一页时隐藏。
- **关着的文件夹图标的小格**（`0x1C4CA16A8`，格边长 / 间距）：56、60 pt 图标为 9.5 / 2.5，64 pt 为 10.25 / 2.75，68、76 pt 为 11 / 3，83 pt 为 12 / 3.5。

### 参考视频（Starbow）

逐帧看了打开与合上：点左下角的文件夹，面板从图标处一边放大一边移到屏幕中央，约 0.23 秒到位，背后主页同时模糊变暗；标题在面板上方、靠左；面板里 3×3，带标签，页码点在面板底部；在面板里左右翻页时内容被面板裁掉；合上时面板缩回图标位置，约 0.13 秒，背景的模糊随后退去。

### 模拟器里录到的时序

iPhone 18 Pro 模拟器（iOS 27.2），打开、合上第 2 页的「Utilities」文件夹，30 fps 录屏逐帧看：

- **打开**：面板从图标处约 0.3 秒长到位；背后主页的模糊在头 70 ms 内就已经很明显、约 0.1 秒到位，不是 0.4 秒 easeIn 慢慢起；标题约 0.1 秒后开始淡入，约 0.3 秒全显；整段画面在约 0.53 秒后不再变化。
- **合上**：面板约 0.13–0.17 秒缩回图标，模糊同时退去，没有延迟；标题在头一两帧就淡没了。
- 所以 SpringBoard 里「外层 / 内层」的淡入淡出不是主页的模糊。模糊跟着开合本身走。

## 提议方案

### 面板的尺寸与位置（iOS 风格）

- **格子沿用主网格的**：面板里每格与主页的格子一样大（图标、标题、间距都相同），面板里的图标与主页上的看起来一样大。
- **照 iPhone 的公式换算**：设主网格的格宽 w、格高 h、图标边长 i，列间距 s = w − i。面板宽 = 3·w + s，高 = 3·h + 16 + 36。圆角 = 面板宽 × 55/487（iPad 的比例），面板在主页区域里水平、竖直居中。
- **标题**：system 34 pt Bold，白色，左对齐，左边与面板左边对齐再内缩 15，底边在面板顶上 8 pt；放不下时缩小到最小 20 pt。
- **页码点**：在面板底部 36 pt 高的区域里居中，只有一页时不显示。
- **关着的文件夹图标**：缩略图照 15 的网格排（底板内缩十分之一、三等分取整、每格减去 4 点间距），只把底板换成玻璃（见下）。不照 iOS 的小格缩小：按 iOS 的比例，Mac 上的预览太小。

### 显示时分页，库不变

- **显示的页是库之上的一层**：把文件夹里所有 App 按库里的顺序（各页依次）排成一列，每 9 个切成一页显示。库里文件夹的页仍是主网格的一页那么大，切换开关、整理窗口都不受影响。
- **拖动编辑换算回库里的位置**：在显示的第 p 页第 k 格放下，取紧挨在前面的那个 App 在其他 App 里的序号 + 1（放在页首时取后面那个的序号，这页只有它时用 9·p + k），即这一列里的位置；沿库里各页累加个数，找到这个位置落在哪一页的第几个，再交给现有的编辑。正好落在两页交界时放进前一页的末尾，前一页满了就放进后一页的开头；溢出照旧交给 `tidyUp`。拖着 App 进入打开的文件夹（`carryDraggedItemIntoOpenFolder`）时放在当前显示页的末尾，同样换算。
- **拖动期间**：其他 App 正好填满已显示的每一页时多显示一个空页，和 iOS 一样可以拖到新的一页。
- **悬停打开**：悬停打开的文件夹里，拖着的图标在面板外；碰到面板之前页不让位、不翻页，离面板比打开时再远半个格宽才算离开，否则下一次移动就会把刚打开的文件夹合上。

### 开与合

- **打开**：
  - 文件夹图标所在的格子留空，面板从图标的底板矩形开始，按每个轴各自的比例放大到最终的面板矩形，同时圆角从图标的圆角变到面板的圆角。
  - 用 mass 1、stiffness 341.51、damping 36.96 的 `CASpringAnimation`，曲线 linear。
  - 面板里第一页的 9 个图标从文件夹图标上各自的缩略图位置放大到各自的格位：复用 15 的「缩小到缩略图格」那套几何。
  - 背后的主页加高斯模糊（半径 0 → 9）并盖一层暗色（灰 0.157，α 0 → 0.25；UIKit 的 white 0.157 是深灰），约 0.1 秒到位（easeOut）；主页不缩放、不消失。
  - 标题、图标标题与页码点延迟 0.1 秒、用 0.25 秒 easeIn 淡入（录屏里约 0.3 秒全显）。
- **合上**：
  - 同一个弹簧反过来，面板从当前的形状缩回文件夹图标的底板矩形，当前显示页的图标缩回各自缩略图的位置。
  - 文件夹图标照 iOS 的做法从面板的大小缩回来：底板（玻璃，以及按下时的压暗层）与缩略网格在合上开始时按每个轴各自的比例放大到面板当时的形状上，再用同一个弹簧缩回原处，每一刻都与面板的形状重合。玻璃的边缘与圆角随缩放一起变大。
  - 面板当前页上有图标的那几格缩略图，每一刻都落在对应图标的图片上（iOS 的 `_SBInnerFolderIconZoomAnimator`），交叉淡化时两套图标大小、位置一致；没有对应图标的缩略图随网格一起缩放，滚在网格外的缩略图在缩放期间不显示。缩放期间网格不裁剪缩略图，结束后恢复。
  - 文件夹的标题与角标留在原处、不缩放，随图标一起淡入。
  - 标题、图标标题与页码点 0.1 秒内淡出；背后的模糊与暗色随面板一起退去，约 0.15 秒，没有延迟。
  - 面板从 0.05 秒起用 0.1 秒线性淡出、文件夹图标同时淡入；0.15 秒交叉淡化结束即算合上完成、拿掉面板。图标的缩放在图标自己的图层上接着走，约 0.3 秒看上去落定，弹簧的 `settlingDuration`（约 0.5 秒）结束时停。
  - 缩放没走完时文件夹又打开，或面板被立即撤下，缩放当场拿掉、网格恢复裁剪。减少动态效果、或找不到文件夹图标时只淡入淡出，没有缩放。
- **中途反转**：合上时打开还没结束，从当前的呈现值开始反向，与 15 的处理相同。
- **恢复与减少动态效果**：`restore` 重新打开文件夹时直接显示打开状态；打开「减少动态效果」时面板与背景只淡入淡出。
- **15 模式不变**：仍是通栏面板与 0.25 秒的拉伸。

### 玻璃

- **面板与关着的文件夹图标的底板都是 `SpringboardGlassLayer`**：来自提案《[iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](0016-ios-style-foundation.md)》，归「玻璃」开关；它关着时面板是 15 的模糊、底板是 15 的白色方块，开合不变。
- **面板的玻璃跟着弹簧一起动**：形状矩形与圆角在同一个动画事务里设，背板随形状一起动。
- **底板一个文件夹一份玻璃**：底板是普通图层，跟着图标抖动、拖动、缩放。
- **建不出玻璃时退回**：面板与底板都退回 15 的模糊加同样的圆角，开合动画不变。

### 改名

点标题改名，与 15 相同。改名框照标题的样子：34 pt Bold、左对齐、圆角 14 的半透明底（白 0.2，与面板同宽，上下各比文字行宽 2 点）；缩小过的长标题进入改名时回到 34 pt，放不下就横向滚动，与 15 相同。托管给输入法辅助进程的配置加上字重与对齐两个字段（可选，缺省为现在的样子），辅助进程照着建框；两个字段可选，旧的辅助进程收到新消息照样解得开、只是忽略它们（照旧的样子建框），新的辅助进程收到旧消息也一样。

### 非目标

- **iPad 的 4×4 大文件夹**：用户的参考是 3×3，愿景定了照 iPhone。
- **拖动时 iOS 的悬停效果**（拖到 App 上时背后长出文件夹底板）：保留 15 的悬停与放下的视觉，只换开合与面板；交互模型不变是愿景定的。
- **改库里文件夹的页大小**：愿景定了数据层不变。
- **降低透明度时的黑色遮罩**：沿用同样的模糊与暗色，不额外分支；玻璃在降低透明度下的样子由系统的滤镜决定。

## 改动地图

路径省略前缀 `LaunchpadAwakenerPackage/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardIOSFolderMetrics.swift` · `SpringboardIOSFolderMetrics` | 新增 | 面板、标题、页码点、各页的矩形；面板圆角 | iOS 面板的几何，可单元测试 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderDisplayPages.swift` · `SpringboardFolderDisplayPages` | 新增 | 把库里的页排成一列、每 9 个一页；显示位置与库里位置互相换算 | 库不变 | 2 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardOpenFolder.swift` · `SpringboardOpenFolder` | 新增 | 两种面板共用的接口：开合、命中测试、页、标题编辑 | 界面不关心是哪种面板 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderPanel.swift` | 修改 | 实现 `SpringboardOpenFolder`，行为不变 | 15 模式 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardIOSFolderPanel.swift` · `SpringboardIOSFolderPanel`、`SpringboardFolderIconZoom` | 新增 | 玻璃面板、标题、页、页码点；弹簧放大与合上、淡入淡出、中途反转、恢复与减少动态效果；背后主页的模糊与暗色；合上时文件夹图标从面板大小缩回（`SpringboardFolderIconZoom`） | iOS 的开合 | 3、4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift` | 修改 | 按样式建面板；开合、`restore`、命中测试经 `SpringboardOpenFolder` | 接入 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardItemLayer.swift` | 修改 | iOS 风格下底板换成 `SpringboardGlassLayer`，缩略网格沿用 15 的；`folderIconZoom` 记着合上时留在图标上的缩放 | 关着的文件夹图标；缩放跨过面板的生命周期 | 3、4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderMetrics.swift` · `SpringboardFolderMetrics` | 修改 | 加 `thumbnailFrames(inBackdrop:)` 与 `thumbnailSpacing`：15 的缩略网格把九个缩略图排在哪 | 两种风格共用，iOS 面板开合对着它 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface+Dragging.swift` | 修改 | `evaluateDrag` 用 iOS 面板的矩形；`editForDrop`、`carryDraggedItemIntoOpenFolder` 经 `SpringboardFolderDisplayPages` 换算；拖动时的空页 | 拖进拖出 | 5 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPagedGrids.swift`、`SpringboardPageGrid.swift`、`SpringboardMetrics.swift` | 修改 | 可选的列数与页码点的居中宽度，默认值不变 | 面板里是 3 列、页码点按面板居中 | 3 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardControlLayers.swift`、`SpringboardTypography.swift` | 修改 | 标签层可换字体；加 Bold 34 的文件夹标题字体 | 标题 | 1、3 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/SpringboardGlassLayer.swift` | 修改 | 加 `animateShape(from:to:animation:)`，让弹簧驱动玻璃的形状 | 事务给不了弹簧曲线 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift` · `SpringboardHostedTextFieldConfiguration` | 修改 | 加字重与对齐 | 改名框照标题的样子 | 6 |
| `Sources/LaunchpadAwakenerShared/TextInputMessages.swift` · `TextInputFieldConfiguration` | 修改 | 加两个可选字段 | 消息格式 | 6 |
| `Sources/LaunchpadAwakenerPayloadCore/Host/SpringboardRemoteTextField.swift` | 修改 | 把两个字段传给辅助进程 | 注入版 | 6 |
| `Sources/LaunchpadAwakenerPayloadCore/Host/TextInputHelperClient.swift` | 修改 | 开始托管的请求带上两个新字段 | 注入版 | 6 |
| `Sources/LaunchpadAwakenerTextInputCore/TextInputService.swift` | 修改 | 照字重与对齐建 `NSTextField` | 辅助进程 | 6 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderPanel.swift`（`SpringboardTitleEditorLayer`） | 修改 | 本地编辑时的字体、对齐与圆角底跟着配置 | 独立版 | 6 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardIOSFolderMetricsTests.swift` | 新增 | 面板尺寸公式、居中、圆角比例、标题与页码点的位置 | 第 1 步的行为 | 1 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFolderMetricsTests.swift` | 修改 | 缩略图的位置 | 第 4 步的行为 | 4 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFolderDisplayPagesTests.swift` | 新增 | 切页、换算、交界、满页、拖动时的空页 | 第 2 步的行为 | 2 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardIOSFolderAnimationTests.swift` | 新增 | 起止几何、弹簧参数、淡入淡出时序、中途反转、恢复、减少动态效果；合上时图标的缩放与收尾 | 第 3、4 步的行为 | 3、4 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardIOSFolderDraggingTests.swift` | 新增 | 拖出面板关闭、拖进放在当前显示页末尾、放下的编辑换算正确 | 第 5 步的行为 | 5 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardIOSFolderRenamingTests.swift`、`Tests/LaunchpadAwakenerTextInputCoreTests/`（消息与建框的测试）、`Tests/LaunchpadAwakenerPayloadCoreTests/TextInputHelperClientTests.swift` | 新增 / 修改 | 新字段的编解码与缺省 | 第 6 步的行为 | 6 |
| `Documentations/Internal/LaunchpadReplica.md` | 修改 | iOS 式文件夹：几何、显示分页的换算规则、开合时序 | 文档与代码同批 | 1–6 |
| `Documentations/Glossary.md` | 修改 | 加「显示页」 | 新术语 | 2 |

## 架构图

改了什么：

```text
LaunchpadAwakenerSpringboardCore/Interface
+ SpringboardOpenFolder (protocol)       open / close / restore / hit tests / pages / title editing
~   SpringboardFolderPanel               conforms; macOS 15 behaviour unchanged
+   SpringboardIOSFolderPanel            glass panel (SpringboardGlassLayer), 3 × 3 pages, spring zoom
+ SpringboardIOSFolderMetrics            panel = 3w + s × 3h + 52, radius = width × 55/487
+ SpringboardFolderDisplayPages          stored pages ⇄ flat order ⇄ display pages of 9
~ SpringboardInterface                   style → which SpringboardOpenFolder
~ SpringboardInterface+Dragging          drop edits mapped through SpringboardFolderDisplayPages
~ SpringboardItemLayer                   .ios: glass plate under 15's thumbnail grid; + folderIconZoom while closing
+ SpringboardFolderIconZoom              closing: plate and thumbnail grid zoom back from the panel's shape
~ SpringboardFolderMetrics               + thumbnailFrames(inBackdrop:), thumbnailSpacing (15's grid, both styles)
~ SpringboardGlassLayer                  + animateShape(from:to:animation:) for the spring

LaunchpadAwakenerShared / TextInputCore / PayloadCore
~ TextInputFieldConfiguration            + fontWeight?, alignment?  (optional, default = today)
~ TextInputService / SpringboardRemoteTextField   pass and apply them
```

打开文件夹的时序（iOS 风格）：

```text
click folder icon
  └─ SpringboardInterface.openFolder ─▶ SpringboardIOSFolderPanel.animateOpen(from: folder icon)
       t = 0      folder icon hidden; panel glass shape = icon plate rect, radius = icon radius
                  page-1 icons at their mini-grid cells
       spring     panel shape → panel rect, radius → width × 55/487      (m 1, k 341.51, c 36.96)
                  icons → their cells
       0 – 0.1 s  springboard blur 0 → 9, dark tint (gray 0.157) α 0 → 0.25 (easeOut)
       0.1 – 0.35 title, icon labels, page dots α 0 → 1                   (easeIn)
close: labels out < 0.1 s · blur / tint out within 0.15 s
       spring     panel shape → icon plate; page icons → thumbnails
                  + folder icon plate + thumbnail grid: zoomed onto panel shape → home (same spring)
                  + thumbnails ride the panel icons' pictures
       0.05 – 0.15 s  panel α 1 → 0, folder icon α 0 → 1 (linear); close done, panel removed
       ≈ 0.3 s    folder icon lands; ≈ 0.5 s spring settles; title stays home, unscaled
```

拖动放下的换算：

```text
display page p, slot k ──▶ flat index after the neighbouring app ──▶ walk stored pages (counts c0, c1, …)
                                               ──▶ stored (page identifier, index) ──▶ existing edit
```

## 界面原型图

打开后的面板（iOS 风格）：

```text
┌──────────────────────── containerLayer (springboard, blurred 9 + gray 0.157 α 0.25) ─────────────────────────┐
│                                                                                                               │
│                  Other            ◀ title: 34 Bold, left, inset 15, 8 pt above panel                          │
│                ╭───────────────────────────────────╮                                                          │
│                │  [icon]      [icon]      [icon]    │  ◀ SpringboardIOSFolderPanel                             │
│                │  label       label       label     │     glass: SpringboardGlassLayer, radius = W × 55/487    │
│                │  [icon]      [icon]      [icon]    │     size: W = 3w + s, H = 3h + 52                         │
│                │  [icon]      [icon]      [icon]    │                                                          │
│                │                • •                 │  ◀ page dots (36 pt band)                                │
│                ╰───────────────────────────────────╯                                                          │
│                                                                                                               │
└───────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

```text
  containerLayer : CALayer
    background.layer : CALayer                          15 blurred wallpaper (unchanged)
~   springboardLayer : CALayer                          .ios: + gaussianBlur 0 → 9 while a folder is open
+     folderDimmingLayer : CALayer                       gray 0.157, α 0 → 0.25
-   folderLayer (SpringboardFolderPanel)                 .launchpad15 only
+   folderLayer : SpringboardIOSFolderPanel             .ios
+     glassLayer : SpringboardGlassLayer                 shape animates with the spring
+     maskContainerLayer : CALayer                       mask = panel shape (clips paging)
        pages.scrollLayer : CALayer                      display pages of 9, SpringboardFolderDisplayPages
          page grids (ECGridLayer / replica), 3 × 3
            SpringboardItemLayer
        pages.pagerControlLayer : CALayer                bottom 36 pt band
+     titleLayer : SpringboardLabelLayer                 34 Bold, left; click → startRenaming
+     titleEditorLayer : SpringboardTitleEditorLayer      radius 14 backing; hosted field: bold, left
```

关着的文件夹图标（iOS 风格）：

```text
  SpringboardItemLayer
    jitterLayer
~     backdropLayer → + glassLayer : SpringboardGlassLayer      radius = icon radius
~     thumbnailGridLayer : ECImageGridLayer / replica            15's grid in both styles
      labelLayer
```

## 详细设计

```swift
package struct SpringboardIOSFolderMetrics: Sendable, Equatable {
    package static let columnCount = 3
    package static let rowCount = 3
    package static let itemsPerPage = columnCount * rowCount     // 9
    package static let titleFontSize: CGFloat = 34
    package static let titleMinimumFontSize: CGFloat = 20
    package static let titleLeadingInset: CGFloat = 15
    package static let titleGapAbovePanel: CGFloat = 8
    package static let labelsBand: CGFloat = 16
    package static let pageControlBand: CGFloat = 36
    package static let cornerRadiusPerWidth: CGFloat = 55 / 487

    package let panelFrame: CGRect          // in the springboard layer's coordinate space
    package let panelCornerRadius: CGFloat
    package let titleFrame: CGRect
    package let pageControlFrame: CGRect
    package let pageSize: CGSize
    package init(metrics: SpringboardMetrics)
    package func pageFrame(at pageIndex: Int) -> CGRect
    package func scrollValue(forPageAt pageIndex: Int) -> CGFloat
}

extension SpringboardFolderMetrics {
    package static let thumbnailSpacing: UInt = 4
    /// Where a folder icon's nine thumbnails sit on its square, in both styles: ECImageGridLayer's layout.
    package static func thumbnailFrames(inBackdrop backdropFrame: CGRect) -> [CGRect]
}

package struct SpringboardFolderDisplayPages: Sendable, Equatable {
    package static let itemsPerDisplayPage = SpringboardIOSFolderMetrics.itemsPerPage   // 9
    /// `leavingOut` is the application being dragged: the existing edits detach it before inserting.
    package init(folder: LaunchpadFolder, leavingOut: LaunchpadItemIdentifier? = nil, addsEmptyPageWhenFull: Bool)
    package var applications: [LaunchpadApplication] { get }      // stored pages flattened in order
    package var pages: [[LaunchpadApplication]] { get }            // at least one, `[[]]` when empty
    /// Where a drop at `slot` of display page `displayPageIndex` goes in the stored folder; nil when the folder has no stored page.
    package func storedPosition(forDisplayPage displayPageIndex: Int, slot: Int, storedItemsPerPage: Int)
        -> (pageIdentifier: LaunchpadItemIdentifier, index: Int)?
    package func displayPosition(forStoredPage pageIdentifier: LaunchpadItemIdentifier, index: Int) -> (displayPageIndex: Int, slot: Int)?
}

@MainActor
protocol SpringboardOpenFolder: AnyObject {       // internal, like SpringboardFolderPanel
    var folder: LaunchpadFolder { get }
    var pages: SpringboardPagedGrids { get }
    var folderLayer: CALayer { get }
    var panelFrame: CGRect { get }
    var rowCount: Int { get }
    var isNew: Bool { get }
    var titleLayer: SpringboardLabelLayer { get }
    var titleEditorLayer: SpringboardTitleEditorLayer { get }
    func update(with newFolder: LaunchpadFolder, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void)
    func reload(with newFolder: LaunchpadFolder, pageIndex: Int, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void)
    func setTitle(_ title: String)
    func isInsidePanel(_ point: CGPoint) -> Bool
    func isOnTitle(_ point: CGPoint) -> Bool
    func isInTitleEditor(_ point: CGPoint) -> Bool
    func pointInTitleEditor(_ point: CGPoint) -> CGPoint
    func showOpen(over folderItemLayer: SpringboardItemLayer, springboardLayer: CALayer, containerLayer: CALayer)
    func animateOpen(from folderItemLayer: SpringboardItemLayer, springboardLayer: CALayer, containerLayer: CALayer,
                     completion: @escaping @MainActor (_ didFinishOpening: Bool) -> Void)
    func animateClose(to folderItemLayer: SpringboardItemLayer?, springboardLayer: CALayer, completion: @escaping @MainActor () -> Void)
    func removeAtOnce(springboardLayer: CALayer)
}
```

- **弹簧**：`CASpringAnimation(mass: 1, stiffness: 341.51, damping: 36.96)`，`timingFunction` linear；动画时长取 `settlingDuration`。
- **每个轴各自的比例**：起始矩形是文件夹图标的底板矩形（屏幕坐标），结束矩形是 `panelFrame`；形状矩形在两者之间插值，不强制正方形。
- **合上时图标的缩放**（`SpringboardFolderIconZoom`，在图标的 `jitterLayer` 坐标里算）：S0 是合上开始时面板 `maskLayer` 的呈现矩形，P 是底板矩形，每个轴 s = S0 / P。剩余比例 g(t) = (1 + ωt)·e^(−ωt)，ω = √(k / m)（阻尼比与 1 相差不到 1e-6，按临界阻尼算）；t 时刻的缩放把点 p 映到 P 中心 + (S0 中心 − P 中心)·g + (1 + (s − 1)·g)·(p − P 中心)。
  - 底板、压暗层与缩略网格（锚点在 a）各加一个 `transform` 弹簧：起点是自身的 transform 再缩放 s、平移 (S0 中心 − P 中心) + (s − 1)·(a − P 中心)，终点是自身的 transform。
  - 第 i 格缩略图在屏幕上的矩形 R(t) = T + (I − T)·g，I 是面板第 i 个图标的图片开始时的呈现矩形，T 是缩略图的静止矩形；`position` 与 `bounds` 的关键帧取 R(t) 在缩放之前的位置，每 1/120 秒一帧、linear，最后一帧是模型值。只加动画，不改 Dock 的 `ECImageGridLayer` 里各层的模型值。
  - 缩放期间关掉网格到缩略图之间各层的 `masksToBounds`，记在 `SpringboardItemLayer.folderIconZoom`。缩放结束（事务的完成回调，且仍是同一次缩放）、文件夹再打开（`showOpen` / `animateOpen`）或面板 `removeAtOnce` 时拿掉动画、恢复裁剪。
- **交界的规则**：`storedPosition` 落在两页交界时取前一页末尾，前一页已满（等于 `itemsPerPage`）则取后一页的 0。

## 影响

### 用户可见变化

「iOS 文件夹」开关打开时，文件夹的开合、面板、标题与翻页变成 iOS 的样子，关着的图标照旧是 15 的缩略网格；拖进拖出、悬停打开、新建文件夹、改名的操作不变。开关关着时完全不变。

### 可发现性

是拆开关提案里的「iOS 文件夹」开关，与另外三个开关并列在两个 App 的设置里。

### 数据与配置兼容

不改布局库：库里文件夹的页仍是主网格一页的大小，显示时才切成每页 9 个。切换开关、用整理窗口编辑都不受影响。辅助进程的消息多两个可选字段，缺省时与现在相同。

## 落地步骤

1. **iOS 文件夹的几何**（已完成） —— 改动地图 `SpringboardIOSFolderMetrics`、`SpringboardIOSFolderMetricsTests`
   - 依赖：提案《iOS 风格开关、液态玻璃、搜索胶囊与飞入动画》第 1 步
   - 行为：`sizesPanelFromMainGridCells`；`centersPanelInSpringboard`；`scalesCornerRadiusWithPanelWidth`；`placesTitleLeftAlignedAbovePanel`；`placesPageDotsInBottomBand`
   - 验收：`queued-build swift test --filter SpringboardIOSFolderMetricsTests` → 退出码 0（只有单元测试）
   - 证据：`queued-build swift test --filter SpringboardIOSFolderMetricsTests` 退出码 0（先红：类型不存在），现为 6 个测试；全量 `swift test` 退出码 0
2. **显示时分页与编辑换算**（已完成） —— `SpringboardFolderDisplayPages`、`SpringboardFolderDisplayPagesTests`、术语表
   - 依赖：无
   - 行为：`flattensStoredPagesInOrder`；`splitsIntoPagesOfNine`；`mapsDisplaySlotToStoredPosition`；`putsBoundaryDropAtEndOfEarlierPage`；`putsBoundaryDropOnLaterPageWhenEarlierIsFull`；`addsEmptyDisplayPageWhileDraggingIntoFullFolder`
   - 验收：单元测试退出码 0（只有单元测试）
   - 证据：`--filter SpringboardFolderDisplayPagesTests` 退出码 0，12 个测试通过（先红：类型不存在），其中 `storesDropWhereItWasShown` 把换算结果经 `LaunchpadStore.moveItem` 写进库再读回核对；全量 `swift test` 退出码 0
3. **iOS 面板的开与合**（已完成） —— `SpringboardOpenFolder`、`SpringboardFolderPanel`（遵循）、`SpringboardIOSFolderPanel`、`SpringboardInterface`、`SpringboardIOSFolderAnimationTests`
   - 依赖：步骤 1、2
   - 行为：`growsPanelFromFolderIconPlateOnEachAxis`；`growsFirstPageIconsFromMiniGridCells`；`usesSpringBoardFolderSpring`；`blursAndTintsSpringboardWithoutScalingIt`；`fadesLabelsAfterDelay`；`reversesOpeningWhenClosedMidway`；`showsOpenWithoutAnimationOnRestore`；`onlyFadesWhenReduceMotionIsOn`；`keepsLaunchpad15PanelInDefaultStyle`；`zoomsFolderIconPlateAlongClosingPanelShape`；`zoomsThumbnailsOntoClosingPanelIcons`；`keepsFolderTitleInPlaceWhileClosing`；`restoresThumbnailClippingWhenZoomEnds`；`leavesNoZoomWhenDismissedWhileClosing`；`leavesNoZoomWhenReopenedMidZoom`；`closesWithoutZoomWhenReduceMotionIsOn`；`keepsScrolledOutThumbnailsHiddenAsZoomEnds`
   - 验收：单元测试退出码 0；测试 MacBook 上录下开合，与模拟器的录屏（`/tmp/claude/folder-reference/`）逐帧对照：打开约 0.3 秒、模糊约 0.1 秒到位，合上约 0.15 秒；要你看：两段录屏
   - 证据：`--filter SpringboardIOSFolderAnimationTests` 11 个测试与 15 的两组文件夹动画测试退出码 0，全量 `swift test` 退出码 0，两个 scheme 构建退出码 0；MacBook 注入版录屏逐帧：打开约 0.3 秒、模糊约 0.07–0.1 秒到位、标题约 0.1 秒起淡入，合上约 0.13 秒、模糊同时退去，与模拟器录屏一致；合上时图标的缩放见实测结果；要你看：两段录屏
4. **玻璃面板与关着的文件夹底板**（已完成） —— `SpringboardIOSFolderPanel`（玻璃）、`SpringboardItemLayer`、`SpringboardIOSFolderAnimationTests`
   - 依赖：步骤 3，以及提案《iOS 风格开关、液态玻璃、搜索胶囊与飞入动画》第 3 步
   - 行为：`animatesGlassShapeWithPanelSpring`；`drawsFolderIconPlateAsGlass`；`fallsBackToBlurWhenGlassUnavailable`；`keepsPlateGlassUnderJiggleAndDrag`
   - 验收：离屏渲染单元测试退出码 0；要你看：测试 MacBook 与 26 虚拟机上面板与底板的样子
   - 证据：`SpringboardIOSFolderAnimationTests` 等 32 个测试与全量 `swift test` 退出码 0，两个 scheme 构建退出码 0；离屏一页 35 个文件夹：35 块玻璃，整屏重画每帧 0.32 ms（15 为 0.16 ms）；MacBook 注入版截图：底板是玻璃、缩略图与 15 一样大，面板是玻璃、背后主页模糊压暗，WindowServer 占用 4.9%（15 为 4.8%）；要你看：26 虚拟机上的样子（并入 C1）
5. **拖进拖出、悬停打开与新建文件夹**（已完成） —— `SpringboardInterface+Dragging`、`SpringboardIOSFolderDraggingTests`
   - 依赖：步骤 2、3
   - 行为：`closesFolderWhenDragLeavesIOSPanel`；`carriesDraggedItemToEndOfCurrentDisplayPage`；`writesDropEditAtMappedStoredPosition`；`opensNewFolderWithIOSAnimation`；`springLoadsFolderWithIOSAnimation`；`closesFolderOnClickOverBlurredMainPageIcon`（iOS 风格下主页看得见，点面板外的任何地方都合上，不沿用 15 打开期间点主页图标不合上的规则）；`writesForwardDropEditAtMappedStoredPosition`；`waitsForCarriedIconToReachIOSPanel`；`addsEmptyDisplayPageOnlyPastFullLastPage`
   - 验收：单元测试退出码 0；测试 MacBook 上拖动后用整理窗口（或读布局库）核对 App 在库里的位置；要你看：拖动的手感
   - 证据：`SpringboardIOSFolderDraggingTests` 9 个测试（6 个先红）与全量 `swift test` 退出码 0，两个 scheme 构建退出码 0；MacBook 注入版三个场景（面板里跨显示页拖、拖出面板、悬停打开后放进第 2 格）读回布局库与屏幕一致，之后布局库三个文件的 md5 与备份一致；要你看：拖动手感（面板边上的翻页区、悬停打开后把图标移进面板）
6. **标题与改名**（已完成） —— `SpringboardHostedTextFieldConfiguration`、`TextInputFieldConfiguration`、`SpringboardRemoteTextField`、`TextInputService`、`SpringboardRenaming` / `SpringboardTitleEditorLayer`、辅助进程的测试
   - 依赖：步骤 3
   - 行为：`decodesMessageWithoutNewFieldsAsBefore`；`buildsBoldLeftAlignedFieldWhenAsked`；`editsTitleInPlaceWithIOSFont`；`keepsLaunchpad15RenameFieldInDefaultStyle`
   - 验收：单元测试退出码 0；要你看：测试 MacBook 上用拼音改一次文件夹名（先切拼音再开界面）
   - 证据：改名与消息的 4 组测试、全量 `swift test` 与两个 scheme 构建退出码 0（先红：新类型不存在，编译失败）；MacBook 注入版点标题改名为「Test」：托管框 712×48、粗体左对齐、背后半透明圆角底，回车后标题就地变成「Test」，布局库已按备份还原、md5 一致；要你看：用拼音改一次名（切输入法的工具已不在测试机上，没测）

C1. **检查点：iOS 式文件夹在两版、两个系统上都对**（已完成） —— 依赖：步骤 3、4、5、6
   - 验收：要你看：测试 MacBook（27）与 26 虚拟机，注入版与独立版各开合一次文件夹、在面板里翻页、拖一个 App 进出、改一次名；关掉开关后文件夹回到 15 的样子，App 位置没变
   - 证据：MacBook 27.2.1 注入版开合、拖进拖出、改名见第 3–6 步，点第 2 个页码点翻到第 2 显示页；独立版打开「实用工具」是玻璃面板、点外面合上；关掉开关后回到 15 的通栏面板，主页文件夹位置不变、面板里的顺序与 iOS 显示页一致。26.6.2 虚拟机只换 payload 的注入版：底板与面板都是玻璃，23 个 Dock 方法核对无误、各批 hook 装上，测完还原。要你看：开合手感、拼音改名

## 实测结果

- **完整验证**：2026-12-20 在合并后的代码上（main 与各功能分支合并后同一棵树）全量 `swift test` 退出码 0，约 1000 个测试；注入版与独立版的 `RunScript.sh` 都退出码 0，daemon 与 payload 切片 `x86_64 arm64 arm64e`；测试 MacBook 部署最终构建后打开文件夹，四项全开时是 iOS 的 3×3 玻璃面板，四项全关时是 15 的通栏面板，两次都正常。
- **时序**：MacBook 注入版录屏逐帧，打开约 0.3 秒、模糊约 0.07–0.1 秒到位、标题约 0.1 秒起淡入，合上约 0.13 秒，与 iPhone 模拟器录屏一致。
- **合上时图标从面板大小缩回**（MacBook 注入版，60 帧录屏）：0.05 到 0.15 秒之间面板交叉淡化成正在缩放的文件夹图标，图标接着缩小、约 0.3 秒落回原位，做法与 iPhone 模拟器录屏一致；缩放结束那一帧文件夹下面不再露出一整列缩略图。
- **关着的文件夹**：缩略图改回 15 的网格后，MacBook 注入版截图里底板是玻璃、缩略图与 15 一样大。
- **开销**：离屏一页 35 个文件夹时 35 块玻璃，整屏重画每帧 0.32 ms（15 为 0.16 ms）；MacBook 上 Launchpad 静止时 WindowServer 4.9%（15 为 4.8%），面板打开时 5.8%。
- **用户看过的**：打开文件夹的样子，用户认可；关着的文件夹缩略图大小与合上的做法是用户看过后要求改的。

## 后续项

- **拖出文件夹后主页补空位的延时**：仍用 15 的 0.25 + 0.25 秒，比 iOS 合上的 0.15 秒长。
- **主网格只设 2 行或 2 列时面板超出屏幕**：面板按 3 格的公式算，不夹到主页区域以内；只有改过偏好的人会遇到，先不处理。
- **26 虚拟机上没做的**：只验了换 payload 的注入版（底板与面板是玻璃、各批 hook 装上）；独立版、拖进拖出、改名、合上时的图标缩放没在 26 上做。
- **用户未确认**：拼音改名（切输入法的工具已不在测试机上）；合上改成图标缩回之后的手感。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-18 | Created as Draft | 用户想要 iOS SpringBoard 那样的效果，并要求文件夹改成玻璃 |
| 2026-12-18 | 照 iPhone 的 3×3，不照 iPad 的 4×4 | 用户的参考用的是 3×3，见愿景 |
| 2026-12-18 | 显示时分页，库里的页大小不变 | 切换开关不改布局、整理窗口照旧，见愿景 |
| 2026-12-18 | 面板的格子沿用主网格的，尺寸用 iPhone 的公式换算，圆角按 iPad 的比例 | 面板里的图标与主页一样大；Mac 上的面板接近 iPad 的大小 |
| 2026-12-18 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 用户选择；本提案没有需要单独实验的技术未知，玻璃的实验在地基提案里 |
| 2026-12-18 | 用户批准，开始实现 | 三份提案一起批准，按地基、角标与实时图标、文件夹的顺序实现 |
| 2026-12-18 | 实现方式：每步交给 subagent；验收中的界面操作、开 26 虚拟机与 iOS 模拟器获授权 | 用户选择 |
| 2026-12-18 | 开始实现，功能分支叠在 `feature/badges-and-live-icons` 上 | 文件夹的角标要用那条分支的角标；两条前置分支已在本地合进 main |
| 2026-12-18 | 开合时序按模拟器录屏改：打开时模糊约 0.1 秒到位，合上约 0.15 秒、模糊同时退去 | 录屏推翻了按名字推断的「外层 / 内层」对应关系；录屏在 `/tmp/claude/folder-reference/`，不入库 |
| 2026-12-18 | 第 1 步：面板按主网格的页水平居中、在扣掉刘海的主页区域里竖直居中；坐标用 springboard 图层的（原点左下）；标题左右各内缩 15 | 实现者定，Dock 在侧边时面板仍对着页 |
| 2026-12-18 | 关着的文件夹的小格按底板边长换算，不按图标边长 | Mac 的底板（104 的图标配 84 的底板）比图标小，iOS 的比例是对着整块底板量的 |
| 2026-12-18 | 主网格只设 2 行或 2 列时面板会超出屏幕，记进后续项 | 非默认设置 |
| 2026-12-18 | 第 2 步：页标识用 `LaunchpadItemIdentifier`；`storedPosition` 返回可选值并多收库里每页容量；`init` 多收被拖的 App，换算时把它排除，它摘走后空了的库里的页保留 | 现有编辑收的是这个类型、先摘下被拖的 App 再插入；「前一页已满」要按库里的容量判断 |
| 2026-12-18 | 第 3 步：协议多带图层参数与若干属性（见详细设计），保持 internal；三处直接撤掉面板的代码改走 `removeAtOnce`；`SpringboardFolderInterruptionTests` 取面板改成 `as? SpringboardFolderPanel`，断言不变 | 界面经协议持有面板，属性类型只能是协议 |
| 2026-12-18 | 合上在交叉淡化结束（0.15 秒）时就完成，不等弹簧稳定；打开在弹簧 `settlingDuration`（0.5 秒）结束 | 等弹簧剩下的 0.35 秒会让输入多卡这么久；录屏里打开约 0.53 秒后画面不再变 |
| 2026-12-18 | 背后的「white 0.157 α 0.25」是暗色 | UIKit 的 white 0.157 是深灰；模拟器录屏里背景变暗 |
| 2026-12-18 | iOS 风格下点面板外的主页图标也合上文件夹，加进第 5 步 | iOS 的主页在背后看得见，点外面就该合上 |
| 2026-12-18 | 减少动态效果时只淡入淡出，时长 0.25 秒 | 实现者定 |
| 2026-12-18 | 第 4 步：面板的玻璃用单独的背板组，底板共用主页的组；自搭玻璃加 `animateShape(from:to:animation:)` 让弹簧驱动形状 | 同组背板共用采样的效果没实测，分开更稳；事务给不了弹簧曲线 |
| 2026-12-18 | 关着的文件夹按 152 点参考底板排 `ECImageGridLayer` 再整体缩放到底板 | Dock 的网格只收整数间距，直接按小格尺寸排会被截断 |
| 2026-12-18 | 玻璃底板按下变暗用盖一层灰 0.4 乘法混合的图层，不给底板加滤镜 | 离屏实测更接近 15 压暗背景的效果 |
| 2026-12-18 | 第 5 步：放下的位置按紧挨着的 App 换算，不直接用 9·p + k | 被拖的 App 往后跨显示页时，后面各页仍按含它的排列显示，直接算差一位 |
| 2026-12-18 | 悬停打开后，图标碰到面板之前不让位、不翻页，远离半个格宽才算离开 | 照 15 的规则下一次移动就会合上刚打开的文件夹 |
| 2026-12-19 | 第 6 步由第二个实现者接着做完 | 第一个实现者用量额度用尽，停在写文档，代码改动经复查保留 |
| 2026-12-19 | 改名的拼音验收留给用户看 | 切输入法的小工具已不在测试机上，重写的工具要先给用户看才能跑 |
| 2026-12-19 | 改动地图按实际改动对齐；改正旧辅助进程的兼容说明 | 第 1 轮自审发现正文与实现不符 |
| 2026-12-19 | 记住的文件夹页码带上它属于哪种风格，换风格时换算到含原页第一个 App 的那一页，换不了就开第一页 | 第 1 轮自审：iOS 记的是显示页、15 记的是库里的页 |
| 2026-12-19 | 格子造出来时就带上文件夹样式，iOS 的底板只建一次 | 第 1 轮自审：每次建页每个文件夹先白建一次 15 的缩略图层 |
| 2026-12-19 | 合上途中撤掉面板时摘掉图标上的淡入，被打断的合上回调不再动主页与图标（两种面板） | 第 1 轮自审补测试时查出：被打断的回调会关掉紧接着打开的文件夹，15 原来就有 |
| 2026-12-19 | iOS 文件夹里拖动时不设库里新页的标记 | 第 2 轮自审：它拿显示页号比库里的页数，含义不对；iOS 的放下路径本来就不读它 |
| 2026-12-19 | 文档按第 2 轮自审对齐：协议签名、时序图的暗色、配套文档、第 5 步的文件 | 正文与实现不符 |
| 2026-12-19 | 实现完成，待用户看过后收尾 | 自审两轮：第 1 轮 5 条（修 3 条、文档 1 条、不修 1 条），第 2 轮 4 条建议（修 2 条、文档 1 条、疑似误报 1 条），复核全部通过 |
| 2026-12-20 | 关着的文件夹的缩略图改回 15 的大小与排法，只保留玻璃底板；去掉 iOS 小格的换算与 152 点的参考底板 | 用户看过后觉得照 iOS 比例缩出来的预览太小；开合仍对着缩略图的位置，面板的打开与合上不变 |
| 2026-12-20 | 合上时文件夹图标照 iOS 从面板的大小缩回：底板与缩略网格随面板的形状一起缩，缩略图落在面板图标的图片上，标题留在原处淡入；玻璃的边缘与圆角随缩放一起变大 | 60 fps 录屏里面板还差约四分之三路程、比图标大不少时就淡没了，图标在原处整个冒出来；用户选了 iOS 的做法，没选让面板再多缩一段 |
| 2026-12-20 | 缩放期间网格不裁剪缩略图，滚在网格外的缩略图用一段透明的动画藏住 | 缩略图要跟着面板图标走出网格边界；文件夹多于 9 个 App 时网格下面还排着缩略图，不藏就会露出来 |
| 2026-12-20 | 网格外缩略图的透明动画不自己结束，和恢复裁剪一起撤掉 | MacBook 录屏里缩放结束那一帧，文件夹下面露出整列缩略图：缩放的结束晚一帧以上才传回主线程 |
| 2026-12-20 | Implemented，编号 0018 | 所有分支合进 main 后全量测试、两个 scheme 的构建与测试机上的终检都通过 |
| 2026-12-20 | 配套文档与新术语 | 配套文档是复刻实现说明「iOS 风格的文件夹」各段，不另写使用指南；新术语「显示页」已登记，收尾前改正了它的换算说法 |
