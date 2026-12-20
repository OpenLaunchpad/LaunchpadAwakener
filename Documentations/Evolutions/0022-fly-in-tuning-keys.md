# 0022 - 飞入动画的参数可在运行时调

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-20
- **最后更新**: 2026-12-21
- **所属愿景**: [iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)
- **关联提案**: [iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](0016-ios-style-foundation.md)（飞入动画本身）、[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)（「iOS 打开动画」开关）
- **实现分支 / PR**: `feature/fly-in-tuning-keys`
- **配套文档**: 实现说明《[复刻 macOS 15 的 Launchpad](../Internal/LaunchpadReplica.md)》飞入一节末尾的参数表与命令
- **网页版**: 同目录同名的 `.html`

## 摘要

「iOS 打开动画」的十几个参数（起始放大倍数、散开距离、两段弹簧的快慢与阻尼、视点距离、模糊、飞出的终点）收进一个配置 `SpringboardFlyIn.Configuration`，默认值就是 1.3.2 的样子。每个参数都能用 `defaults write com.apple.dock springboard-fly-in-<名字> <数>` 覆盖，下次打开 Launchpad 生效，不用重编、不用重启 Dock；`defaults delete` 就回到默认。两版（注入版、独立版）都认。

## 动机

1.3.1 与 1.3.2 之间为去掉打开时的闪烁，飞入动画的起点前后试了四种（藏到两倍、四倍起渐显、只藏六倍以上、从三倍大开始），每试一种都要改常量、编译、在测试 MacBook 上摆替身、换开发版、重启 Dock、注入、录屏，一轮十几分钟，而且每次都要把 MacBook 从另一个会话手里借过来。用户想以后自己调手感，在 MacBook 上改一个值、开一下 Launchpad 就能看到。

参数现在是 `SpringboardFlyIn` 里散着的 `static let`（`LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFlyIn.swift`），运行时改不了。

## 前期调研

- **现状代码怎么走的**：`SpringboardInterface.animateEntrance` / `animateExit` / `setVisibility` 在开着「iOS 打开动画」时调 `SpringboardFlyIn.animate(_:of:in:page:screenSize:fromCurrentState:)` 与 `setSpread`；`SpringboardFlyIn(iconAreaBounds:screenSize:)` 用 `centerRaise`、`referenceRadius`、`referenceScreenLongerSide` 算 `C` 与 `R`，`motion(forItemAt:isEntering:)` 用 `spreadFactor`、`baseZResponse`、`minimumExitZResponse`、`zDampingRatio`。全部是 `static let`。
- **偏好怎么读的**：`SpringboardPreferences`（`Interface/SpringboardPreferences.swift`）读 `com.apple.dock` 里的 `springboard-*` 键；四个样式开关由 `SpringboardController.show` 每次打开读一次、交给新建的 `SpringboardInterface` 存成 `style`（`SpringboardController.swift:114`）。两个宿主的 `preferences` 都是 `com.apple.dock` 那个域（独立版是 `StandaloneEnvironment.dockPreferences`），所以同一组键两版都认。
- **前人怎么做的**：macOS 15 自己的 Launchpad 就有一批隐藏的 `springboard-*` 键（`springboard-rows`、`springboard-show-duration`、`springboard-page-duration`……），复刻已经照读。新键沿用这个前缀，再加 `fly-in-` 一段，与 15 的键分开。
- **验证过什么**：无需小实验：读偏好、把值传进动画的路径与现有的样式开关完全一样。

## 提议方案

1. **一个配置值**：`SpringboardFlyIn.Configuration`，`Equatable`、`Sendable` 的值类型，字段见详细设计；`static let standard` 是 1.3.2 的值。`SpringboardFlyIn` 里与这些参数有关的 `static let` 都改成从配置取；`springAnimation(keyPath:response:dampingRatio:)`、`spread(atTime:from:to:)` 这类纯计算照旧是静态函数，参数由调用方传。
2. **偏好覆盖**：`SpringboardPreferences.flyInConfiguration` 从 `standard` 出发，逐个读 `springboard-fly-in-<名字>`：有值、是有限数、落在该参数的合理范围内才采用，否则用默认值，并在打开时的日志里写一句哪个键被忽略、为什么。范围只挡住会让动画失效或出错的值（比如响应时间 0、阻尼比超过 1、起始倍数小于 1），不替用户判断好不好看。
3. **每次打开读一次**：和样式开关一样，`SpringboardController.show` 读一次配置交给新建的 `SpringboardInterface`，这次显示期间不变；所以改了值，关掉再开一次 Launchpad 就生效，不用重启 Dock。
4. **日志**：有任何一个键生效时，打开的那条日志附上生效的配置（只列与默认不同的），用户在测试机上 `log show` 就能确认改动被读到了。
5. **文档**：实现说明的飞入一节加一张表：键名、含义、默认值、允许范围、调大调小各是什么效果，以及改值、恢复默认的命令。

### 非目标

- **不做界面上的设置项**：这些是给开发者调手感用的，普通用户不需要；控制面板和独立版的设置窗口都不加。
- **不做显示期间实时生效**：每次打开读一次已经够快，实时生效要监听偏好变化、在动画途中换参数，复杂得多。
- **不开放 15 式（不开「iOS 打开动画」时）的进场动画参数**：那一套照 15 用 `springboard-show-duration` 等 15 自己的键，已经能调。
- **不改默认手感**：默认值与 1.3.2 完全一致。

## 改动地图

| 文件 / 类型 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|
| `SpringboardCore/Interface/SpringboardFlyIn.swift` · `SpringboardFlyIn.Configuration`（新增） | 新增配置值与 `standard` | 参数集中到一处 | 1 |
| `SpringboardCore/Interface/SpringboardFlyIn.swift` · `SpringboardFlyIn` | `init`、`motion`、`animate`、`setSpread` 改为带配置；删掉被配置取代的 `static let` | 让参数可换 | 1 |
| `SpringboardCore/Interface/SpringboardInterface.swift` · `SpringboardInterface` | 构造时收下 `flyInConfiguration` 并存着，调飞入时传进去 | 一次显示用一份配置 | 1 |
| `SpringboardCore/Interface/SpringboardController.swift` · `SpringboardController.show` | 读 `SpringboardPreferences.flyInConfiguration` 交给界面；日志附上生效的覆盖 | 每次打开读一次 | 2 |
| `SpringboardCore/Interface/SpringboardPreferences.swift` · `SpringboardPreferences` | 新增 `flyInConfiguration` 与逐键校验 | 偏好覆盖 | 2 |
| `Tests/…/SpringboardFlyInTests.swift` | 现有用例改用 `Configuration.standard`；加「换一份配置，动画跟着变」的用例 | 行为不变、配置生效 | 1 |
| `Tests/…/SpringboardPreferencesTests.swift` | 加覆盖、越界、类型不对时的用例 | 校验 | 2 |
| `Documentations/Internal/LaunchpadReplica.md` | 飞入一节加参数表与命令 | 用户自己调时查 | 3 |

## 架构图

```text
  SpringboardController.show
~   ├─ SpringboardPreferences.style
+   ├─ SpringboardPreferences.flyInConfiguration   // com.apple.dock springboard-fly-in-*, validated
~   └─ SpringboardInterface(…, style:, flyInConfiguration:)
          ├─ animateEntrance / animateExit
~         │     └─ SpringboardFlyIn.animate(…, configuration:)
~         └─ setVisibility (pinch)
~               └─ SpringboardFlyIn.setSpread(…, configuration:)

  SpringboardFlyIn
+   Configuration { startScale, spreadFactor, centerRaise, eyeDistance, spreadResponse,
+                   spreadDampingRatio, depthResponse, depthResponseGrowth, depthDampingRatio,
+                   minimumExitDepthResponse, referenceRadius, exitScale,
+                   entranceBlurRadius, exitBlurRadius }
-   static let startScale, spreadFactor, centerRaise, perspective, … (moved into Configuration)
```

## 界面原型图

无：不加任何界面，参数只经 `defaults` 改。

## 详细设计

```swift
extension SpringboardFlyIn {
    /// The fly-in's numbers. `standard` is what Launchpad uses unless `springboard-fly-in-*` keys say otherwise.
    package struct Configuration: Equatable, Sendable {
        package var startScale: CGFloat               // 3       springboard-fly-in-start-scale             1 ... 20
        package var spreadFactor: CGFloat             // 0.7     springboard-fly-in-spread-factor           0 ... 5
        package var centerRaise: CGFloat              // 16      springboard-fly-in-center-raise         -500 ... 500
        package var eyeDistance: CGFloat              // 5082.2  springboard-fly-in-eye-distance         100 ... 100000
        package var spreadResponse: CFTimeInterval    // 0.36    springboard-fly-in-spread-response      0.01 ... 5
        package var spreadDampingRatio: CGFloat       // 1       springboard-fly-in-spread-damping-ratio 0.05 ... 1
        package var depthResponse: CFTimeInterval     // 0.42    springboard-fly-in-depth-response       0.01 ... 5
        package var depthResponseGrowth: CFTimeInterval // 1/1.4 springboard-fly-in-depth-response-growth  0 ... 5
        package var depthDampingRatio: CGFloat        // 0.82    springboard-fly-in-depth-damping-ratio  0.05 ... 1
        package var minimumExitDepthResponse: CFTimeInterval // 0.12 springboard-fly-in-minimum-exit-depth-response 0.01 ... 5
        package var referenceRadius: CGFloat          // 666     springboard-fly-in-reference-radius        1 ... 10000
        package var exitScale: CGFloat                // 2       springboard-fly-in-exit-scale              1 ... 20
        package var entranceBlurRadius: CGFloat       // 6       springboard-fly-in-entrance-blur           0 ... 100
        package var exitBlurRadius: CGFloat           // 10      springboard-fly-in-exit-blur               0 ... 100

        package static let standard = Configuration(…)
        /// Where the perspective draws an icon at `scale` times its size: eyeDistance · (1 − 1 / scale).
        package func depth(forScale scale: CGFloat) -> CGFloat
    }
}
```

- 深度响应：`depthResponse ± depthResponseGrowth · (min(d / R, 1))³`，飞入加、飞出减且不低于 `minimumExitDepthResponse`；`R = referenceRadius · 屏幕长边 / 1376`（1376 是 iPad 13 寸的长边，保持常量）。
- 透视：`m34 = −1 / eyeDistance`；起点纵深 `depth(forScale: startScale)`，飞出终点 `depth(forScale: exitScale)`。
- 散开曲线：`spread(atTime:…)` 按 `spreadResponse` 与 `spreadDampingRatio` 算，阻尼比小于 1 时用欠阻尼的解析解；淡出关键帧在平方之前把散开值截在 0 到 1。
- 模糊：图标区的模糊用 `spreadResponse`，阻尼比固定为 1，散开调成会回弹时不跟着冲成负数。
- 校验：`Double` 或 `Int` 都收（`defaults write … -float 2.5`、`-int 3`、字符串 `"2.5"` 都认），NaN、无穷、越界的忽略并记日志。范围写在 `Configuration` 旁边的一张表里，测试逐项核对。
- `springAnimation(keyPath:response:dampingRatio:)` 照旧是静态函数：角标的弹出动画也在用它，与飞入的配置无关。

## 影响

### 用户可见变化

默认没有任何变化。设了 `springboard-fly-in-*` 键的人，下次打开 Launchpad 时飞入、飞出、捏合按新值走。

### 可发现性

只写在实现说明的参数表里，不在界面与发布说明中出现（与 15 的其他隐藏键一样）。

## 落地步骤

1. **配置值，行为不变**（已完成）：新增 `Configuration` 与 `standard`，`SpringboardFlyIn` 与 `SpringboardInterface` 改为带配置，删掉被取代的常量。
   - 行为：`standard` 的每个字段等于 1.3.2 的值；用 `standard` 飞入、飞出、捏合时挂的动画与改动前逐项相同（现有测试改用 `standard` 后全过）。
   - 行为：换一份配置（如起始 2 倍、散开 0.5、深度响应 0.6），飞入挂的纵深起点、平移起点、弹簧参数都跟着变。
2. **偏好覆盖与日志**（已完成）：`SpringboardPreferences.flyInConfiguration`、`SpringboardController.show` 读取与传递、日志。
   - 行为：没有任何键时得到 `standard`；设了某个键，只有那一项变。
   - 行为：越界、NaN、类型不对的值被忽略，其余照常生效，日志写明忽略了哪个键。
   - 行为：显示期间改键不影响这一次，关掉再开才用新值。
3. **文档与实机**（已完成）：实现说明加参数表；在测试 MacBook 上设一个键（如 `springboard-fly-in-start-scale -float 2`），打开一次，日志里看到生效的配置，录屏看到图标从 2 倍起飞；删掉键后恢复。

## 实测结果

- **测试 MacBook（27.2.1，注入版开发构建，2026-12-20）**：设 `springboard-fly-in-start-scale -float 2` 与越界的 `springboard-fly-in-depth-damping-ratio -float 3`，打开一次。日志一条 `Ignored springboard-fly-in-depth-damping-ratio: 3 is outside 0.05…1; the fly-in keeps its standard value`，`Shown …` 那条末尾是 `…, iOS badges on, fly-in start-scale 2`；录屏里图标从约两倍大缩回（默认是三倍）。删掉两个键再开一次，`Shown …` 末尾不再列任何 `fly-in` 项。不用重启 Dock。
- **单元测试**：`SpringboardPreferencesTests` 19 个、`SpringboardFlyInTests` 与 `SpringboardFlyOutVisibilityTests` 33 个全过（含自审补的 `keepsBlurAtOrAboveZeroWithBouncySpread`）；参数表与本提案详细设计的表逐项核对。整包测试只有负载高时偶发超时的 `sixteen discoveries at once all finish` 失败，单独重跑通过，main 上同样偶发。
- **没做的验证**：独立版没有在实机上设键再打开。它经 `UserDefaults(suiteName: "com.apple.dock")` 读同一个域，路径与四个样式开关相同，样式开关在独立版上实测过。

## 后续项

- 在独立版上实机设一次键、打开确认生效：它读同一个域，路径与样式开关相同，风险低。

## 决策日志

| 日期 | 决定 | 理由 |
|---|---|---|
| 2026-12-20 | Created as Draft | 用户在 1.3.2 定下飞入手感后，要求把动画参数抽出来以后自己调，并选了「运行时可调」 |
| 2026-12-20 | 键名用 `springboard-fly-in-` 前缀，放在 `com.apple.dock` | 与 15 的隐藏键同一个域、同一种命名，两版宿主都已读这个域 |
| 2026-12-20 | 每次打开读一次，不做显示期间实时生效 | 与样式开关一致，改值后开一下就能看到，实现简单 |
| 2026-12-20 | 可选工序：不带验收，没做独立方案对比与小实验 | 前两步是纯代码与单元测试，第三步在测试 MacBook 上设一个键、看日志与录屏确认一次即可；读偏好、传配置的路径与样式开关相同，没有要先摸清的技术未知 |
| 2026-12-20 | 用户批准，开始实现 | |
| 2026-12-20 | 第 1 步：`SpringboardFlyIn` 的 `init`、`animate`、`setSpread` 都必须显式传配置，只有 `SpringboardInterface` 的构造参数默认 `.standard` | 调用方不会漏传；界面在第 2 步改由控制器传入读到的配置 |
| 2026-12-20 | 第 1 步：散开曲线 `spread(atTime:…)` 改为按传入的响应与阻尼比算，阻尼比小于 1 时用欠阻尼的解析解，淡出关键帧在平方前把散开值限制在 0 到 1 | 散开弹簧的阻尼比可调到 1 以下后，原来只对临界阻尼成立的公式会与弹簧对不上，冲过头时页面还会再显出来 |
| 2026-12-20 | 第 1 步：被配置取代的 `static let`（`startZPosition`、`exitZPosition`、`eyeDistance`、`perspective` 等）全部删掉，只留 `referenceScreenLongerSide`；配置另有 `perspective` 与 `depth(forScale:)` 两个计算值 | 一个数只在一处；1376 是 iPad 13 寸的长边，不随手感调 |
| 2026-12-20 | 第 2 步：键名、字段与范围放在一张表 `SpringboardFlyIn.Configuration.parameters` 里，偏好读取与测试都照它走；测试逐项核对它与本提案详细设计的表一致 | 一处定义，不会漏改 |
| 2026-12-20 | 第 2 步：`SpringboardPreferences.flyInConfiguration` 一次返回配置与被忽略的键及原因；布尔值算类型不对，字符串去掉首尾空白再解析，`nan`、`inf` 按非有限数忽略；不论「iOS 打开动画」开没开都读、都记日志 | 控制器只读一遍；日志让用户在测试机上确认改动被读到 |
| 2026-12-20 | 自审后：图标区的模糊只跟散开弹簧一样快，阻尼比固定为 1，不跟着回弹 | 散开阻尼比调到 1 以下时，模糊半径跟着回弹会冲成负数（0.3 时约 −2），交给高斯模糊的是负半径；图标的平移仍按设定回弹 |
| 2026-12-20 | 自审后：`exit-scale` 调大又配很低的 `depth-damping-ratio` 时飞出会冲过视点，不做跨参数校验，参数表写明后果，记进已裁决清单 | 只在两项都调到极端时出现，这些键给开发者调手感用 |
| 2026-12-21 | 实现完成，待用户看过后收尾 | 三步都已完成；整体自审三轮（最后一轮无发现），整包测试只剩负载高时偶发超时的「sixteen discoveries at once all finish」，单独重跑通过，main 上同样偶发 |
| 2026-12-21 | Implemented，编号 0022 | 用户看过后收尾。配套文档：实现说明《复刻 macOS 15 的 Launchpad》飞入一节已有参数表与命令，不另写使用指南（这些键给开发者调手感用）；没有新术语要登记（`springboard-fly-in-*` 是键名，列在参数表里） |
