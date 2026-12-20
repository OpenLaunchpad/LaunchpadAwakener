# 0020 - 独立版不再给 Dock 留位置，网格铺到屏幕底边

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-20
- **最后更新**: 2026-12-20
- **所属愿景**: 无
- **关联提案**: [不注入 Dock 的独立版 Launchpad](0002-standalone-launchpad.md)
- **实现分支 / PR**: `feature/standalone-fills-dock-strip`
- **配套文档**: 实现说明 [独立版](../Internal/StandaloneLaunchpad.md)（「网格不给 Dock 留位置」、「与提案的差异」、「验证」）
- **网页版**: 同目录同名的 `.html`

## 摘要

独立版「Launchpad」的窗口盖住整块屏幕，Dock 也被盖在下面，可页面网格仍照 15 给 Dock 留出一条（默认 79 点），那一条在独立版里空着。改动后独立版排网格时当作 Dock 不占地方，四周只留与其他边相同的间隙，Dock 在哪一边都一样；同一块屏上图标会大一档。注入版不变，Dock 照旧露在那一条上。

## 动机

- **那一条在独立版里是白白空着的。** 独立版的窗口是层级 27 的无边框窗口，高于 Dock 的 20，盖住 Dock 所在的整块屏幕（[独立版实现说明](../Internal/StandaloneLaunchpad.md)「窗口盖住一切」）。但它的宿主照 15 的公式算出 Dock 的厚度交给界面层（`StandaloneEnvironment.dockGeometry(onDisplay:)`），网格因此从 Dock 厚度加 30 点间隙之上才开始。
- **数字**：测试 MacBook 的屏幕是 1920×1080 点，Dock 在下方、图标大小 64，厚度算出 79 点。整块屏幕底部 1920×79 点（屏高的 7.3%）只有壁纸，网格从离底边 109 点处才开始。
- **注入版里那一条有用处**：15 显示 Launchpad 时让 Dock 一直露着（见下文前期调研），注入版照做，Dock 正好画在那一条上。独立版没有这件事，留着这一条只是照抄了一个在这里不成立的前提。

## 前期调研

- **读 Dock 几何的地方只有一处会影响排版。** 宿主接口 `SpringboardHost.dockGeometry(onDisplay:)`（`Sources/LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift:33`）交出 `SpringboardDockGeometry`（方向、厚度、刘海高度）。全仓的用处：
  - `SpringboardController.metrics(onDisplay:)`（`Interface/SpringboardController.swift:246-258`）把它原样填进 `SpringboardMetrics.Input`；打开界面、离屏自检与预取图标三处都经这个函数取几何（同文件 `:104`、`:226`、`:237`）。
  - `SpringboardMetrics.init`（`Interface/SpringboardMetrics.swift:102-124`）按方向与厚度扣出 `springboardFrame` 与左右边距；`:132` 在 Dock 不在下方时把放大系数减 0.1（侧边 Dock 让网格变窄）。主界面、15 的文件夹（`SpringboardFolderMetrics`）、iOS 式文件夹（`SpringboardIOSFolderMetrics`）、页点、搜索框、飞入飞出都从这份 metrics 派生，不再单独读 Dock。
  - 日志：`SpringboardInterface.geometryDescription`（`Interface/SpringboardInterface.swift:1902`）打印 `metrics.input` 里的方向与厚度；独立版自检（`StandaloneLaunchpad.swift:124-125`）直接打印宿主给的真实几何。
- **其余与 Dock 有关的行为不读厚度，独立版里本来就关着。** 点在 Dock 上（`isOnDock`）恒为否、Dock 的显隐（`setDockVisibility`）什么也不做、拖到 Dock 上（`dockDropTarget`）为 nil（`StandaloneSpringboardHost.swift:85-96`）。开在哪块屏由 `dockDisplayIdentifier` 问窗口服务器的 Dock 矩形决定（`StandaloneEnvironment.swift:38-60`），与厚度无关。多显示器下每块屏各算一份 metrics，规则相同。
- **厚度怎么算**：`SpringboardMetrics.dockThickness(desiredTileSize:tileSize:)`（`SpringboardMetrics.swift:266-280`）照 15.5 的留白表算，默认大小 79 点；注入版从 `DockBar` 读格子大小（`DockEnvironment.swift:67-77`，经 `DockSpringboardHost.swift:37-41`），独立版只读得到 `tilesize` 偏好（`StandaloneEnvironment.swift:26-35`）。
- **15 为什么留这一条**：15 显示 Launchpad 时给 Dock 的显隐控制器设显示覆盖，开了自动隐藏的 Dock 也露出来，只有文件夹开着时让 Dock 滑走（[复刻实现说明](../Internal/LaunchpadReplica.md)「Launchpad 开着时 Dock 一直露着，文件夹开着时 Dock 滑走」，15.5 `0x1000B0434`、`0x100093500`）。15 也总是留出这一条，不管 Dock 藏没藏（`LPSpringboard.showsDock` 恒为 YES，见 `StandaloneEnvironment.dockGeometry` 的注释）。所以留位置的理由是「Dock 会画在那里」，独立版不满足这一条。
- **独立版当初为什么也留**：0002 落地时的目标是网格与 15 逐格一致，便于与注入版、15 的虚拟机对照（实现说明「验证」：2026-11-08 自检报「Dock 在下方、留 79 点」）。这一条现在不再要求。
- **推算的效果**（推测，按 `SpringboardMetrics` 的公式手算，标签行高取 `SpringboardReplicaLayerTests` 用的 17）：1920×1080、7 列 5 行、Dock 在下方 79 点时，`springboardFrame` 是 `{{0, 109}, {1920, 971}}`，页 1510×871、格子 215×174、图标 120；不留位置后是 `{{0, 30}, {1920, 1050}}`，页 1510×933、格子 215×186、图标 136。

## 提议方案

- 宿主接口加一项「界面要不要给 Dock 留位置」。注入版与单元测试用的 `DetachedSpringboardHost` 回答要（后者可由测试改成不要），独立版回答不要。
- 控制器组 metrics 输入时看这一项：要留就照旧把宿主给的方向与厚度填进去；不留就填「Dock 在下方、厚度 0」，刘海高度照旧。
- 填「在下方、厚度 0」而不是保留真实方向，是因为方向在 metrics 里只用来决定往哪边扣厚度、要不要把放大系数减 0.1；后者的理由是侧边 Dock 让网格变窄，Dock 不占地方时这个理由不存在。这样 Dock 在哪一边，独立版的网格都一样：底边留 30 点间隙，左右边距只有公式本身的那部分。
- 宿主的 `dockGeometry(onDisplay:)` 仍交出真实的方向与厚度，独立版自检照旧打印它；只有 metrics 输入换成了留出的那一条。
- `geometryDescription` 改为说明这是「给 Dock 留的位置」，并加上 `springboardFrame`，测试机上看自检日志就能确认网格从哪里开始。
- 文件夹、页点、搜索框、飞入飞出照旧从 metrics 派生，不另做处理：它们都相对 `springboardFrame` 摆，跟着网格一起铺开。

### 非目标

- **注入版不变**：Dock 在那里露着，那一条是 Dock 的。
- **不加开关**：独立版里留着那一条没有任何用处，没有人需要换回去。
- **不改厚度的算法**：注入版还在用它，`dockThickness` 系列函数原样保留。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift` · `SpringboardHost` | 修改 | 加 `var reservesDockRoom: Bool { get }` | 宿主说清界面要不要给 Dock 留位置 | 1 |
| 同上 · `DetachedSpringboardHost` | 修改 | 实现为测试可改的 `testReservesDockRoom`，默认 `true` | 单元测试照旧得到 15 的网格；控制器的接线要有测试能把它设成 `false` | 1 |
| 同上 · `SpringboardDockGeometry` | 修改 | 加 `withoutRoom`（在下方、厚度 0、刘海照旧）；`thickness` 的注释改为「宿主交出的真实厚度」 | 给不留位置的情况一个有名字的值 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardMetrics.swift` · `SpringboardMetrics.Input` | 修改 | 加便利构造 `init(screenSize:dockGeometry:reservesDockRoom:rowCount:columnCount:zoomStyle:labelLineHeight:)`；`dockOrientation`、`dockThickness` 的注释改为「给 Dock 留的位置」 | 选几何的规则放在可单测的地方 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardController.swift` · `metrics(onDisplay:)` | 修改 | 改用上面的便利构造，传 `host.reservesDockRoom` | 打开、自检、预取三处同时生效 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift` · `geometryDescription` | 修改 | 写成 `Dock room bottom 0`，加 `springboard {{x, y}, {w, h}}` | 日志能看出网格从哪开始 | 1 |
| `Sources/LaunchpadAwakenerPayloadCore/Host/DockSpringboardHost.swift` · `DockSpringboardHost` | 修改 | 实现为 `true` | Dock 露在那一条上 | 1 |
| `Sources/LaunchpadAwakenerStandaloneCore/StandaloneSpringboardHost.swift` · `StandaloneSpringboardHost` | 修改 | 实现为 `false`；`setDockVisibility` 的注释去掉「面板占了 Dock 的位置」那句 | 窗口盖住 Dock | 1 |
| `Sources/LaunchpadAwakenerStandaloneCore/StandaloneEnvironment.swift` · `dockGeometry(onDisplay:)` | 修改 | 只改注释：这是 Dock 的真实几何，界面不再按它留位置 | 注释现在说「网格与 15 一致」，不再成立 | 1 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardMetricsTests.swift` | 修改 | 加下文步骤 1 的几何用例 | 行为清单 | 1 |
| `Tests/LaunchpadAwakenerStandaloneCoreTests/StandaloneHostTests.swift` | 修改 | 加「独立版的宿主不给 Dock 留位置」；`defaultDockRoom` 原样保留（真实厚度仍是 79） | 行为清单 | 1 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardDockRoomTests.swift` | 新增 | 一条用例：经分离宿主驱动控制器各显示一次，宿主说留与不留时网格分别从 109 与 30 点处开始 | 打开、自检、预取都经 `metrics(onDisplay:)`，接线要有测试守着 | 1 |
| `Tests/LaunchpadAwakenerPayloadCoreTests/DockSpringboardHostTests.swift` | 新增 | 一条用例：「Dock 的宿主给 Dock 留位置」（这个测试目标里还没有宿主的测试文件） | 注入版不变要有测试守着 | 1 |
| `Documentations/Internal/StandaloneLaunchpad.md` | 修改 | 「窗口盖住一切」后加一段「网格不给 Dock 留位置」及理由；「与提案的差异」加一条；「验证」里「默认 Dock 留 79 点」改成真实厚度 79、网格不留，补本次自检与截图；「已知降级」里 Dock 格子被缩小只影响自检报的厚度 | 文档与代码同批 | 1、C1 |

`SpringboardReplicaLayerTests` 不改：它按 79 点的 metrics 对照 27.2 Dock 自己的 `ECGridLayer`，属于注入版的几何，仍然成立。其余三十来个测试直接构造 `SpringboardMetrics.Input`，不经宿主，也不受影响。

## 架构图

```text
SpringboardController.metrics(onDisplay:)
  host.dockGeometry(onDisplay:)            -> SpringboardDockGeometry (real: orientation, thickness, notch)
+ host.reservesDockRoom                    -> Bool
+ SpringboardMetrics.Input(screenSize:dockGeometry:reservesDockRoom:...)
      reservesDockRoom ? dockGeometry : dockGeometry.withoutRoom   (bottom, 0, same notch)
  SpringboardMetrics(input)
      springboardFrame  = screen minus (reserved thickness + 30) at the reserved edge
      margins, pageSize, cellSize, iconSide, searchFieldFrame, pagerControlFrame
        -> folder metrics, iOS folder metrics, fly-in / fly-out

Hosts
  DockSpringboardHost         reservesDockRoom = true    (Dock shows over the strip)
  DetachedSpringboardHost     reservesDockRoom = true    (unit tests keep 15's grid; a test may set false)
  StandaloneSpringboardHost   reservesDockRoom = false   (window covers the Dock)

Unchanged, never read the thickness
  isOnDock, setDockVisibility, dockDropTarget, dockDisplayIdentifier
  standalone self-check line "Dock bottom 79" (real geometry)
```

## 界面原型图

只改网格在独立版窗口里的位置与大小，没有新视图；按技能的规则只画线框图，不画层级树。坐标按 1920×1080 的测试 MacBook、Dock 在下方 79 点推算。

改前：

```text
┌─ StandaloneSpringboardWindow : NSWindow (level 27, 1920 x 1080) ────────┐
│ notch / menu bar covered                                                │
│                 [ search field ]                                        │
│   ┌─ page grid  1510 x 871, cells 215 x 174, icons 120 ──────────────┐  │
│   │  o  o  o  o  o  o  o                                             │  │
│   │  o  o  o  o  o  o  o      (5 rows x 7 columns)                   │  │
│   │  o  o  o  o  o  o  o                                             │  │
│   └──────────────────────────────────────────────────────────────────┘  │
│                      . . o . .   page dots                              │
│ ~~~ 30 pt gap ~~~                                                       │
├─ wasted strip: 79 pt reserved for a Dock that is covered ───────────────┤
│                         (wallpaper only)                                │
└─────────────────────────────────────────────────────────────────────────┘
```

改后：

```text
┌─ StandaloneSpringboardWindow : NSWindow (level 27, 1920 x 1080) ────────┐
│ notch / menu bar covered                                                │
│                 [ search field ]                                        │
│ ~ ┌─ page grid  1510 x 933, cells 215 x 186, icons 128 ──────────────┐  │
│   │  o  o  o  o  o  o  o                                             │  │
│   │  o  o  o  o  o  o  o      (5 rows x 7 columns)                   │  │
│   │  o  o  o  o  o  o  o                                             │  │
│   │                                                                  │  │
│   └──────────────────────────────────────────────────────────────────┘  │
│                      . . o . .   page dots                              │
│ ~~~ 30 pt gap to the screen's bottom edge ~~~                           │
└─────────────────────────────────────────────────────────────────────────┘
```

## 详细设计

```swift
// SpringboardHost.swift
@MainActor
package protocol SpringboardHost: AnyObject, Sendable {
    // …
    /// Whether the springboard leaves the Dock its room at the edge of the display, as macOS 15 did because
    /// the Dock showed above it there. False where the springboard's window covers the Dock.
    var reservesDockRoom: Bool { get }
}

extension SpringboardDockGeometry {
    /// The room left when the springboard leaves the Dock none: nothing at the bottom edge, the camera
    /// housing as it is. Bottom rather than the Dock's own edge, because a side Dock only shrinks the zoom
    /// factor for narrowing the grid, and a Dock that takes no room narrows nothing.
    package var withoutRoom: SpringboardDockGeometry {
        SpringboardDockGeometry(orientation: .bottom, thickness: 0, notchHeight: notchHeight)
    }
}

// SpringboardMetrics.swift
extension SpringboardMetrics.Input {
    package init(
        screenSize: CGSize,
        dockGeometry: SpringboardDockGeometry,
        reservesDockRoom: Bool,
        rowCount: Int,
        columnCount: Int,
        zoomStyle: Int,
        labelLineHeight: CGFloat
    ) {
        let reservedGeometry = reservesDockRoom ? dockGeometry : dockGeometry.withoutRoom
        self.init(
            screenSize: screenSize,
            dockOrientation: reservedGeometry.orientation,
            dockThickness: reservedGeometry.thickness,
            notchHeight: reservedGeometry.notchHeight,
            rowCount: rowCount,
            columnCount: columnCount,
            zoomStyle: zoomStyle,
            labelLineHeight: labelLineHeight
        )
    }
}
```

`SpringboardMetrics.init` 不改：厚度为 0、在下方时它算出的 `springboardFrame` 就是 `{{0, 30}, {宽, 高 − 30}}`，左右边距只剩 `sideMargin` 加放大的那部分。

`geometryDescription` 的新格式（日志里的样子，数字是测试 MacBook 上 C1 自检写出的）：

```text
springboard {{0, 30}, {1920, 1050}}, page 1510×933, cell 215×186, icon 128, 4 page(s), Dock room bottom 0, notch 0
```

## 影响

### 用户可见变化

- 独立版的网格往下铺满原来空着的那一条：同一块屏上行距变大，图标在不少屏幕上大一档（1920×1080 上从 120 点到 15 的上限 128 点）；Dock 在左右两侧时，网格也不再往那一侧让。
- 满 5 行的 15 式文件夹面板随网格变高、下移；照 15 往下伸 30 点会贴到屏幕底边，所以伸完会低于 30 点时不伸，底边停在离屏幕底边约 31 点处（提案《[独立版里满 5 行的 15 式文件夹面板不再铺到屏幕底边](0021-standalone-folder-bottom-gap.md)》）。
- 注入版没有任何变化。
- 没有失效的操作习惯。

### 可发现性

改动即生效，不需要发现；没有设置项。

## 落地步骤

1. **宿主说明要不要给 Dock 留位置，独立版不留**（已完成） —— 改动地图里步骤 1 的各行
   - 依赖：无
   - 行为：
     - `standaloneGridReachesTheBottomEdgeGapWithABottomDock`：1920×1080、Dock 在下方 79 点、不留位置时，`springboardFrame.minY == 30`，高 1050
     - `standaloneGridIgnoresASideDock`：Dock 在左侧 79 点、不留位置时，metrics 与 Dock 在下方、不留位置的完全相同（边距、放大系数都相同）
     - `injectedGridKeepsTheDefaultDockRoom`：留位置时 `springboardFrame.minY == 79 + 30`，与改动前直接构造的 metrics 相同
     - `withoutRoomKeepsTheNotch`：`withoutRoom` 保留刘海高度
     - `standaloneHostLeavesTheDockNoRoom`：`StandaloneSpringboardHost.shared.reservesDockRoom == false`，`dockGeometry` 仍报真实厚度（默认 79）
     - `dockHostLeavesTheDockItsRoom`：`DockSpringboardHost` 的 `reservesDockRoom == true`
     - `controllerLeavesTheDockTheRoomTheHostAsksFor`：分离宿主说留时，控制器显示的界面里 `springboardFrame.minY == 79 + 30`；说不留时为 30、厚度 0、方向在下方
   - 验收：`queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/<agent>/SwiftPM/LaunchpadAwakener`（只有单元测试）→ 退出码 0，上面七条通过，`SpringboardReplicaLayerTests` 与 `defaultDockRoom` 照旧通过
   - 证据：七条 `swift test --filter` → 退出码 0；接口先保留旧行为时其中五条失败，守注入版不变的两条在临时改坏实现（Dock 宿主答不留、便利构造一律不留）后失败
     全量 `swift test`（963 个）退出码 0（负载高时的两条偶发失败见实测结果）；两个 scheme 的 `RunScript.sh` 退出码 0，切片 `x86_64 arm64 arm64e`

C1. **检查点：测试 MacBook 上独立版的网格铺到底边**（已完成） —— 依赖：步骤 1
   - 验收：照 CLAUDE.md 部署独立版，`open -n /Applications/Launchpad.app --args --self-check`，再用 `/usr/bin/log show --info --last 2m --predicate 'subsystem == "com.MxIris.LaunchpadAwakener"'` 读日志 → 自检一行写着 `Dock bottom 79`（真实几何），共用自检一行写着 `springboard {{0, 30}, …}` 与 `Dock room bottom 0`。另经用户同意打开一次独立版界面、`screencapture -x` 截一张图 → 网格底下只剩页点与 30 点间隙，不再有一条空着的壁纸带；截图后 `pkill -x Launchpad` 收起。打开界面属于交互操作，用户没同意就只做自检那一半并写明。
   - 证据：MacBook 27.2.1 独立版自检写出 `Self-check (standalone): Dock bottom 79.000000, notch 0.000000` 与 `Self-check: springboard {{0, 30}, {1920, 1050}}, page 1510×933, cell 215×186, icon 128, 4 page(s), Dock room bottom 0, notch 0`
     截图：Dock 被盖住，页点离底边约 55 点，下面只有壁纸，没有空着的 Dock 带；图标 128 点（格子 186 高，按公式可到 138，被 15 的上限截住）

## 实测结果

- **完整验证**：`queued-build swift test`（全量 963 个）退出码 0；两个 scheme 的 `RunScript.sh` 退出码 0，daemon 与 payload 切片 `x86_64 arm64 arm64e`，注入版包里有独立版。
- **合并后终检**：2026-12-20 在合并了全部 iOS 风格与独立版改动的 main 上，全量 `swift test` 退出码 0（约 1000 个测试），注入版与独立版的 `RunScript.sh` 退出码 0，切片 `x86_64 arm64 arm64e`；MacBook 上最终构建四项全开与全关各开一次文件夹，样子正确。
- **测试机**（MacBook 27.2.1，1920×1080，Dock 在下方、默认大小）：网格从离底边 109 点改为 30 点处开始，页高 871 → 933、格子高 174 → 186（改前的数按公式算），图标 120 → 128 点（15 的上限）；截图里页点离底边约 55 点，下面没有空着的 Dock 带。
- **偶发失败**：此前两次全量在机器负载高时各有一条失败——`sixteen discoveries at once all finish`（30 秒超时）与 `an executable that cannot run puts the cannot-open slash across the icon`，都是别的提案后续项里登记过的，所在代码本分支没动；单跑重跑都过，基线全量那次也都过。
- **没做的验证**：Dock 在左右两侧、带刘海的屏、多显示器没在真机上看（侧边 Dock 与刘海有单元测试）；26 虚拟机没跑；铺开后只看了主页一张截图，没打开文件夹、没点搜索。

## 后续项

- **满 5 行的 15 式文件夹面板铺到屏幕底边**：用户在测试机上看过，要求留出底边，由提案《[独立版里满 5 行的 15 式文件夹面板不再铺到屏幕底边](0021-standalone-folder-bottom-gap.md)》处理。
- **没在真机上看的情形**：Dock 在左右两侧、带刘海的屏、多显示器、macOS 26 虚拟机；铺开后的搜索框与 iOS 式文件夹也只在主页截图里看了搜索胶囊。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-20 | Created as Draft | 独立版的窗口盖住 Dock，网格却照 15 给 Dock 留出一条，那一条只剩壁纸；用户决定独立版不再留，注入版不变。 |
| 2026-12-20 | 轻量档；可选工序：用了带验收，没用独立方案对比与做小实验 | 用户为这一轮选了带验收；轻量档、没有读代码查不清的技术未知，后两道没有问。 |
| 2026-12-20 | 由宿主说要不要留位置，不把独立版的厚度直接报成 0 | 报成 0 会让独立版自检里的真实 Dock 几何消失，也把「Dock 多厚」和「给它留多少」混成一个值。 |
| 2026-12-20 | 不留位置时按「Dock 在下方、厚度 0」排 | 侧边 Dock 减放大系数的理由是网格变窄，Dock 不占地方时不成立；这样 Dock 在哪一边，网格都一样。 |
| 2026-12-20 | 不加开关 | 独立版里那一条没有用处，没有换回去的需要。 |
| 2026-12-20 | 用户批准，开始实现；交给同仓库另一个会话实现，与拆开关并行，用测试 MacBook 前互相知会 | 简报看过后批准 |
| 2026-12-20 | 实现方式：在当前会话里做，带验收；功能分支从本地 `main` 切出 | 交给本会话时就定了；本地 `main` 领先远端的提交都等正式收尾，不推送 |
| 2026-12-20 | 分离宿主的 `reservesDockRoom` 做成测试可改、默认 `true`，另加一条经控制器的测试 | 打开、自检、预取都经 `metrics(onDisplay:)`，只测便利构造守不住这处接线 |
| 2026-12-20 | 1920×1080 上图标按实测写成 128 点，不是推算的 136 | 推算漏了 15 的图标上限 `maximumIconSide`（128）；格子 186 高时公式给 138，被截到 128 |
| 2026-12-20 | 满 5 行的 15 式文件夹面板照公式铺到屏幕底边，不另做处理，列进后续项 | 提案定了文件夹照旧从 metrics 派生；单独挪独立版的面板超出范围，先请用户看效果 |
| 2026-12-20 | 实现完成，待用户看过后收尾 | 自审两轮，各有两条建议，都是文档对不上，已改；没有代码问题 |
| 2026-12-20 | 用户看过满 5 行的面板后要求留出底边，另起提案处理 | 用户选了不往下伸、接受每行矮 6 点 |
| 2026-12-20 | Implemented，编号 0020 | 所有分支合进 main 后全量测试、两个 scheme 的构建与测试机上的终检都通过 |
| 2026-12-20 | 配套文档与新术语 | 配套文档是独立版实现说明（「网格不给 Dock 留位置」「与提案的差异」「验证」），不另写使用指南：没有设置项；没有新术语，「给 Dock 留的位置」只在实现说明里讲清 |
