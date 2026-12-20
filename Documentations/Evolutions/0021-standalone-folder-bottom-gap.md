# 0021 - 独立版里满 5 行的 15 式文件夹面板不再铺到屏幕底边

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-20
- **最后更新**: 2026-12-20
- **所属愿景**: 无
- **关联提案**: [独立版不再给 Dock 留位置，网格铺到屏幕底边](0020-standalone-fills-dock-strip.md)（本提案修它带出来的面板位置）
- **实现分支 / PR**: `feature/standalone-folder-bottom-gap`
- **配套文档**: 实现说明 [独立版](../Internal/StandaloneLaunchpad.md)（「网格不给 Dock 留位置」、「验证」）
- **网页版**: 同目录同名的 `.html`

## 摘要

独立版不再给 Dock 留位置之后，满 5 行的 15 式文件夹面板会一直铺到屏幕底边，下沿的圆角贴着屏幕边。改动后，独立版里面板往下伸那 30 点会让底边离屏幕底边不到 30 点时就不伸，底边停在离屏幕底边约 31 点处，面板里每行比主页矮 6 点；落点、让位与删除后的补位按面板里实际的格子算。4 行及以下的文件夹和注入版都不变。

## 动机

- **用户在测试机上看过，嫌它贴边**：2026-12-20 在测试 MacBook（1920×1080）上把独立版的「其他」凑满 29 个 App 打开：面板从标题下方一直铺到屏幕底边，下沿的圆角贴着屏幕边，看起来像被切掉一截。用户要求留出底边。
- **原因是 15 的公式在独立版里少了 Dock 那一条**：15 的面板居中后，只要底边离屏幕底边超过 30 点，就再往下伸 30 点（`SpringboardFolderMetrics.init`，`Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderMetrics.swift:48-54`，照 15.5 `-[ECSBPager showGroupForItemLayer:onPage:selectingFirstItem:]` `0x100057AEC` 与 `-[ECSBGroupLayer layout]` `0x10004C734`）。注入版里网格从 Dock 那一条加 30 点之上开始，伸下来正好停在 Dock 上沿；独立版的网格已经铺到离底边 30 点处（提案《[独立版不再给 Dock 留位置，网格铺到屏幕底边](0020-standalone-fills-dock-strip.md)》），满 5 行时居中的底边离屏幕底边 31 点，伸下来就到了 1 点。

## 前期调研

- **面板的几何**：`SpringboardFolderMetrics(metrics:applicationCount:isDragging:)` 按行数算 `folderHeight = 行数 × 格子高 + 主页底边距 + 主页顶边距 + 30`，在 `springboardFrame` 里竖直居中得 `folderY`；`folderY > 30` 时 `folderY -= 30`、`folderHeight += 30`。面板里的滚动层、页、磨砂方块都按 `folderHeight - 30` 算，所以伸了这 30 点，页高才正好等于「行数 × 主页格子高」；不伸时页矮 30 点，页格子按自己的 bounds 排（`ECGridLayer` 与替身都如此），每行矮 30 / 行数。唯一的调用方是 15 的面板 `SpringboardFolderPanel`（`SpringboardFolderPanel.swift:59`）；iOS 式面板用自己的 `SpringboardIOSFolderMetrics`，不受影响。
- **「不伸」本来就是 15 公式里的一条路**：居中后底边离屏幕底边不超过 30 点时就不伸，页矮 30 点、格子比主页矮。复刻实现说明的「已知降级」推断 Dock 在侧边时会走到这条路；按公式，1920×1080 上侧边 Dock 的满 5 行面板其实照样伸到底（`folderFrame.minY == 2`）。
- **界面层按主页的格子算文件夹页**：`SpringboardPageGrid` 的 `cellSize` 取的是主页的 `metrics.cellSize`，`cellFrame(at:)`、落点换算（`SpringboardDragging.itemIndex`）、拖动让位、删除后的补位与卸载失败后放回都用它；而页格子（Dock 的 `ECGridLayer` 与替身）按自己的 bounds 除以行列数取整排图标（`SpringboardReplicaLayers.swift` 的 `layoutItemLayers`）。伸了 30 点时两者相等；不伸时每行差 6 点，到第 5 行差 30 点，第 5 行上沿 24 点的落点会算进第 4 行。
- **按公式核算测试 MacBook 上的数**（1920×1080，7 列 5 行，主页格子 215×186，顶边距 35、底边距 52，取自 C1 自检的 metrics）：

| 文件夹 | 伸 30 点（现在） | 不伸 |
|---|---|---|
| 满 5 行 | 底边离屏幕底边 1 点，页高 930，每行 186 | 底边 31 点，页高 900，每行 180 |
| 4 行 | 底边 94 点，页高 744，每行 186 | 底边 124 点，每行 178 |

  面板的顶（磨砂方块上沿）两种情况都在 1013 点（5 行）或 920 点（4 行），标题不动。
- **区分不出独立版**：metrics 的输入只有「给 Dock 留的位置」（独立版是在下方、厚度 0），注入版没有厚度为 0 的 Dock，按厚度猜能分开，但那是把两件事混成一个值，上一份提案的决策日志刚否过同样的做法。

## 提议方案

- `SpringboardMetrics.Input` 带上宿主的 `reservesDockRoom`：便利构造照传，原来的构造默认为真（直接构造 metrics 的三十来个测试不变）。
- 15 的面板往下伸 30 点之前多看一条：不给 Dock 留位置时，伸完底边离屏幕底边会不到 `SpringboardMetrics.edgeGap`（30 点），就不伸。给 Dock 留位置时（注入版，含 Dock 在侧边）照 15 原样伸。
- 不伸时走 15 公式里已有的那条路：底边停在居中的位置，页矮 30 点，每行矮 30 / 行数。
- 页格子的 `cellSize` 改成按它自己的 bounds 算，公式与页格子排图标的一样（除以行列数后取整）；还没排过版、bounds 为空时退回主页的格子。主页的页与满格的文件夹页算出来就是主页的格子，不变；不伸的文件夹页从此落点、让位、补位都对得上。
- 4 行及以下的文件夹伸完底边仍在 30 点以上，照伸，与现在相同。

### 非目标

- **注入版不变**：Dock 露在面板下面那一条上，伸到 Dock 上沿是 15 的样子；Dock 在侧边时铺到底边也是 15 的样子。
- **不挪面板顶上的留白来保住格子高度**：那样几何不再照 15，用户选了不伸。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardMetrics.swift` · `SpringboardMetrics.Input` | 修改 | 加 `reservesDockRoom: Bool`；原构造多一个默认为 `true` 的参数，便利构造把宿主的值传进来 | 面板要知道有没有给 Dock 留位置 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderMetrics.swift` · `SpringboardFolderMetrics.init` | 修改 | 往下伸 30 点的条件加上「留位置，或伸完底边仍不低于 `edgeGap`」 | 独立版满 5 行时留出底边 | 1 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFolderMetricsTests.swift` | 修改 | 下文步骤 1 的几何用例 | 行为清单 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardPageGrid.swift` · `SpringboardPageGrid.cellSize` | 修改 | 从存主页的格子改成按网格自己的 bounds 算，bounds 为空时退回主页的格子 | 不伸的文件夹页每行比主页矮，界面层要用页格子实际的格子 | 2 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardFolderPageCellTests.swift` | 新增 | 下文步骤 2 的用例 | 行为清单 | 2 |
| `Documentations/Internal/StandaloneLaunchpad.md` | 修改 | 「网格不给 Dock 留位置」一段里满 5 行文件夹的说法改成留底边；「验证」补本次截图 | 文档与代码同批 | 1、C1 |
| `Documentations/Evolutions/0020-standalone-fills-dock-strip.md`（与 `.html`） | 修改 | 后续项里「满 5 行的 15 式文件夹面板铺到屏幕底边」改成指向本提案 | 那条后续项由本提案处理 | 1 |

## 架构图

```text
SpringboardController.metrics(onDisplay:)
  SpringboardMetrics.Input(screenSize:dockGeometry:reservesDockRoom:...)
~     + reservesDockRoom stored in the input (primary init: defaults to true)

SpringboardFolderPanel ─▶ SpringboardFolderMetrics(metrics:applicationCount:isDragging:)
      folderY = centred in springboardFrame
~     stretch 30 pt down when folderY > 30
~       and (input.reservesDockRoom or folderY − 30 ≥ edgeGap)
      otherwise: 15's unstretched path (page 30 pt shorter, rows sized from the page)

SpringboardPageGrid
~     cellSize: from the grid's own bounds (÷ rows / columns, truncated), as ECGridLayer lays out
        -> cellFrame(at:), SpringboardDragging.itemIndex, making room, closing up after a deletion

Unchanged
  SpringboardIOSFolderMetrics (iOS panel), injected geometry (reservesDockRoom = true)
```

## 界面原型图

只改满 5 行的 15 式面板在独立版窗口里的位置与页高，没有新视图。坐标按 1920×1080 的测试 MacBook。

改前：

```text
┌─ StandaloneSpringboardWindow (1920 x 1080) ─────────────────────────────┐
│                               Other                                     │
│  ┌─ panel ─────────────────────────────────────────────────────────┐   │
│  │  o  o  o  o  o  o  o        rows 186 pt                         │   │
│  │  o  o  o  o  o  o  o                                            │   │
│  │  o  o  o  o  o  o  o                                            │   │
│  │  o  o  o  o  o  o  o                                            │   │
│  │  o                                                              │   │
└──┴─────────────────────────────────────────────────────────────────┴───┘
     panel bottom at 1 pt: its rounded corners run off the screen's edge
```

改后：

```text
┌─ StandaloneSpringboardWindow (1920 x 1080) ─────────────────────────────┐
│                               Other                                     │
│  ┌─ panel ─────────────────────────────────────────────────────────┐   │
│  │  o  o  o  o  o  o  o        rows 180 pt                         │   │
│  │  o  o  o  o  o  o  o                                            │   │
│  │  o  o  o  o  o  o  o                                            │   │
│  │  o  o  o  o  o  o  o                                            │   │
│  │  o                                                              │   │
│  └─────────────────────────────────────────────────────────────────┘   │
│  ~~~ 31 pt to the screen's bottom edge ~~~                              │
└─────────────────────────────────────────────────────────────────────────┘
```

## 详细设计

```swift
// SpringboardMetrics.swift
package struct Input: Sendable, Equatable {
    // …
    /// Whether the springboard leaves the Dock its room (the host's ``SpringboardHost/reservesDockRoom``).
    /// macOS 15's folder panel stretches into the gap above that room; without the room it must not run off
    /// the screen's edge.
    package var reservesDockRoom: Bool

    package init(screenSize:dockOrientation:dockThickness:notchHeight:rowCount:columnCount:zoomStyle:labelLineHeight:reservesDockRoom: Bool = true)
}

// SpringboardFolderMetrics.swift, init
var folderY = springboardFrame.minY + CGFloat(Int((springboardFrame.height - folderHeight - notchHeight) * 0.5))
let stretchedBottom = folderY - 30
if folderY > 30, metrics.input.reservesDockRoom || stretchedBottom >= SpringboardMetrics.edgeGap {
    folderY = stretchedBottom
    folderHeight += 30
}

// SpringboardPageGrid.swift
/// The size the grid gives each cell: its bounds over its rows and columns, truncated, as
/// `-[ECGridLayer layout]` does; the main grid's cell until the grid is first laid out.
var cellSize: CGSize {
    let bounds = gridLayer.bounds
    guard bounds.width > 0, bounds.height > 0 else { return metricsCellSize }
    return CGSize(width: CGFloat(Int(bounds.width / CGFloat(columnCount))), height: CGFloat(Int(bounds.height / CGFloat(rowCount))))
}
```

## 影响

### 用户可见变化

- 独立版里满 5 行的 15 式文件夹面板底边离屏幕底边约 30 点，不再贴边；面板里每行比主页矮约 6 点（1920×1080 上 180 对 186），图标大小不变。
- 4 行及以下的文件夹、iOS 式文件夹、注入版都没有变化。
- 在这样的面板里拖动、删除 App 时，落点、让位与补位都落在面板实际的格子上。

### 可发现性

改动即生效，没有设置项。

## 落地步骤

1. **独立版里 15 的面板伸完会贴边时就不伸**（已完成） —— 改动地图里步骤 1 的各行
   - 依赖：无
   - 行为：
     - `standaloneFullFolderStopsAboveTheBottomEdge`：1920×1080、不给 Dock 留位置、35 个 App（满 5 行）时，`folderFrame.minY == 31`，页高 900
     - `standaloneShorterFolderStillStretches`：同上、28 个 App（4 行）时，`folderFrame.minY == 94`，页高 744，与伸 30 点的结果相同
     - `injectedFullFolderStretchesAsMacOS15Did`：给 Dock 留 79 点（在下方）时，满 5 行的面板照 15 伸 30 点，与改动前相同
     - `injectedSideDockFolderStillReachesTheBottom`：Dock 在左侧 79 点、留位置时，满 5 行的面板照 15 伸到 `folderFrame.minY == 2`
   - 验收：`queued-build swift test --scratch-path /Volumes/DerivedData/Agents.noindex/<agent>/SwiftPM/<worktree>`（只有单元测试）→ 退出码 0，上面四条通过，`SpringboardFolderMetricsTests` 与 `SpringboardMetricsTests` 原有用例照旧通过
   - 证据：四条 `swift test --filter` → 退出码 0；改前只有 `standaloneFullFolderStopsAboveTheBottomEdge` 失败，另三条是守护，分别在「只看 30 点」「只看留没留位置」「留了位置反而不伸」三种临时改坏下失败
     全量 `swift test`（967 个）退出码 0；两个 scheme 的 `RunScript.sh` 退出码 0，切片 `x86_64 arm64 arm64e`
2. **界面层按页格子实际的大小算格子**（已完成） —— 改动地图里步骤 2 的各行
   - 依赖：步骤 1
   - 行为：
     - `folderPageCellsMatchTheGridLayout`：独立版满 5 行的文件夹页里，`cellFrame(at:)` 与每个图标实际的 frame 一致，格高 180
     - `dropNearTheTopOfTheLastRowLandsInIt`：落点在第 5 行上沿往下 5 点处时，换算出第 5 行的第一个
     - `mainPageCellsStayTheMetricsCells`：主页的格子仍是 `metrics.cellSize`，与图标实际的 frame 一致
   - 验收：`queued-build swift test --filter SpringboardFolderPageCellTests` → 退出码 0；全量退出码 0（只有单元测试）
   - 证据：三条 `swift test --filter SpringboardFolderPageCellTests` → 退出码 0；改前文件夹页两条失败（35 个格子全对不上、第 5 行上沿的落点算进第 4 行），主页那条是守护、改前改后都过；全量 `swift test`（970 个）退出码 0，两个 scheme 的 `RunScript.sh` 退出码 0

C1. **检查点：测试 MacBook 上独立版满 5 行的 15 式文件夹留出底边**（已完成） —— 依赖：步骤 1
   - 验收：照 CLAUDE.md 部署独立版；备份独立版布局库，临时删掉 `springboard-style`，把一个 App 拖进 28 个 App 的「其他」凑满 5 行，打开它 `screencapture -x` 截图；然后结束独立版、从备份还原布局库（核对 md5）、把 `springboard-style` 设回 `ios` → 截图里面板下沿离屏幕底边约 30 点、圆角完整可见。测试机与另一个会话共用，用前先知会。
   - 证据：MacBook 27.2.1 独立版，「其他」凑满 29 个 App：截图里面板下沿离屏幕底边约 32 点，四个圆角都完整可见，最后一行只有 Bob；改前同样的操作面板铺到底边、下沿圆角被屏幕边切掉。之后布局库按 md5 还原，`springboard-style` 设回 `ios`

## 实测结果

- **完整验证**：`queued-build swift test`（全量 970 个）退出码 0；两个 scheme 的 `RunScript.sh` 退出码 0，daemon 与 payload 切片 `x86_64 arm64 arm64e`。
- **合并后终检**：2026-12-20 在合并了全部 iOS 风格与独立版改动的 main 上，全量 `swift test` 退出码 0（约 1000 个测试），注入版与独立版的 `RunScript.sh` 退出码 0，切片 `x86_64 arm64 arm64e`；MacBook 上最终构建四项全开与全关各开一次文件夹，样子正确。
- **测试机**（MacBook 27.2.1，1920×1080，Dock 在下方、默认大小）：满 5 行的「其他」面板下沿离屏幕底边约 32 点（公式算 31），圆角完整；行距比主页略紧，与公式算的每行 180 对 186 一致。
- **没做的验证**：在这样的面板里拖动、删除 App 没在真机上试（单元测试核对了格子与落点）；26 虚拟机没跑。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-20 | Created as Draft | 用户在测试机上看了独立版满 5 行的 15 式文件夹，面板铺到屏幕底边、圆角贴边，要求留出底边 |
| 2026-12-20 | 轻量档；可选工序：用了带验收，没用独立方案对比与做小实验 | 用户选择；改动只在一个公式的条件上，没有查不清的技术未知 |
| 2026-12-20 | 不伸那 30 点，接受面板里每行矮 6 点，不挪面板顶上的留白 | 用户选择；不伸是 15 公式里已有的路（Dock 在侧边时就走），挪留白会让几何不再照 15 |
| 2026-12-20 | 由 metrics 的输入带上 `reservesDockRoom`，不按「厚度为 0」猜是不是独立版 | 与上一份提案同理：「Dock 多厚」和「给不给它留位置」是两件事 |
| 2026-12-20 | 只在伸完会低于 30 点时才不伸，4 行及以下照伸 | 不伸会让每行变矮，只在必须时才付这个代价 |
| 2026-12-20 | 用户批准，开始实现 | 看过简报后批准；在当前会话里做，带验收 |
| 2026-12-20 | 界面层的页格子按自己的 bounds 算格子，与页格子排图标同一公式；撤掉「不修落点偏差」那条非目标 | 自审发现不伸时界面层仍按主页 186 点的格子算，补位、让位、落点到第 5 行差 30 点，比起草时说的「偏几点」严重；用户看过后选修 |
| 2026-12-20 | 前期调研里「Dock 在侧边时常常不伸」改成按公式核算的结论 | 1920×1080 上侧边 Dock 的满 5 行面板其实照样伸到底 |
| 2026-12-20 | 实现完成，待用户看过后收尾 | 自审两轮：第 1 轮查出格子错位（用户同意在本提案里修）与两处文档不准，第 2 轮没有问题，剩下的两条措辞已改 |
| 2026-12-20 | Implemented，编号 0021 | 所有分支合进 main 后全量测试、两个 scheme 的构建与测试机上的终检都通过 |
| 2026-12-20 | 配套文档与新术语 | 配套文档是独立版实现说明（「网格不给 Dock 留位置」「验证」），不另写使用指南：没有设置项；没有新术语 |
