# 代码库体检 2026-12-05

- **分支与提交**: `main` @ `8202be8`（工作树干净）
- **范围**: 首次体检。近 30 天的改动集（自 `ff359fd` 起）几乎就是全部源码，所以本轮直接深审 `LaunchpadAwakenerPackage/Sources/` 下 13 个模块与 5 个 App 外壳，约 28,600 行；全仓机械扫描
- **降级**:
  - 改动集与轮转合一，没有单独的改动集 finder；各模块 finder 另对 2026-11-20 以来的修复提交做了删除行为审计
  - 本机装了 `swiftlint`，但项目没有 `.swiftlint.yml`，没跑；没装 `jscpd`、`pmd`，重复全靠人工判断
  - 子 agent 预算（8 个）用在 6 个 finder 与 2 个严重 bug 复核上；结构类候选（规则、异味、效率、重复、死代码）由主线程逐条回到代码复核，补漏也由主线程做，没有新发现
  - 测试 target（约 13,500 行）与构建、发布脚本（`RunScript.sh`、`Release.zsh`、`.github/workflows/`）本轮没有深审
- **对照已裁决清单**: 没有候选与 `Documentations/Internal/ReviewAdjudications.md` 里的条目实质相同

## 总评

规则守得很好：`print`、单字母泛型、`DynamicObject`、类型编码字面量、SwiftUI、共用模块引入 AppKit 一处都没有，存量违规只有 6 处，都很小。最该先处理的是安全问题：以 root 运行的特权 daemon 不校验调用方，本机任何进程都能借它写任意文件、向任意进程注入代码；SIP 关着的机器本来就少一层保护，这个服务又把口子开到了 root。其次是两处会让 Dock 反复崩溃的问题：注入途中就崩的 Dock 不计入闪退保护（会无限「注入—崩溃」），以及文件夹改名框的光标下标没夹住。另有 4 条后果严重、但触发条件待确认的问题，集中在布局数据（外置卷上的 App、旧库导入、行号复用）。结构上的主要负担是两个上千行的类型：`SpringboardInterface` 与 `PayloadInjectionCoordinator`。

## 严重 bug

### 1. 特权 daemon 不校验调用方：本机任何进程都能借它以 root 写文件、注入代码

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerDaemonCore/DaemonMain.swift:29`；根子在依赖 swift-helper-service 0.1.4 的 `Sources/HelperServer/HelperServer.swift:25`（`XPCListener(type: .machService(name:), codeSigningRequirement: nil)`）
- **判定**: CONFIRMED
- **失败场景**: daemon 由 launchd 以 root 运行（生成的 plist 没有 `UserName`，也没有沙箱），挂着 `FilesService`（对任意路径 `write`、`remove`、`move`、`copy`）与 `InjectionService`（向任意 pid 注入任意 dylib）。SwiftyXPC 只在签名要求非 nil 时才设对端要求，接受连接时什么也不查，`XPCHelperHandler` 的处理函数也不看审计令牌。本机任一不在沙箱里的进程（不论哪个用户）向 `com.MxIris.LaunchpadAwakener.service` 发一条写 `/etc/sudoers.d/` 的 `FileOperationRequest`，就拿到了 root。
- **能复现吗**: 代码路径确定，未实际构造攻击进程（体检不运行）。前提只有「装了 daemon」，而它只在 SIP 全关的机器上装。
- **新的还是旧的**: 引入于 `43e7c1d`（2026-11-05，Rebuild the project on InjectionScaffold）；首次体检，不分新旧。1.0 到 1.2.1 各发布版都带着。
- **值不值得修**: 修。swift-helper-service 0.4.0 的 `HelperServer.init` 已经有 `codeSigningRequirement` 参数：升级依赖，传「本团队签名的这个 App」的要求即可；Debug 构建用开发证书签，要单独写一条要求。
- **以前修过吗**: 没有。`git log -S codeSigningRequirement` 无记录，文档里没讨论过 daemon 的调用方校验；输入法辅助进程（提案 0008）专门设了 `setPeerRequirement`，daemon 这一侧没有对应的设计。
- **同类实例**:
  - `LaunchpadAwakenerPayloadCore/Integration/PayloadPeer.swift:59`：payload 的匿名监听（库里 `HelperPeerServer.swift:81` 同样是 nil）。它的 endpoint 登记在 daemon 的 `InjectedEndpointRegistryService` 上，谁都能取；拿到后可以发 `LayoutEditRequest` 改这个用户的布局库，或发 `DockAppsIconRequest` 换 Dock 的 Apps 图标。CONFIRMED，危害低于上面：同一用户的进程本来就能改布局库文件，真正越过的是用户之间的边界。
  - 库里 `HelperPeerClient.swift:90,127`（App 一侧的匿名监听）同样是 nil（未复核）。
  - 同一个脚手架生成的其它项目多半带着同样的 daemon（未查）。

### 2. 注入途中就崩溃的 Dock 不计入闪退保护，会陷入「注入—崩溃」死循环

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerAppCore/PayloadInjectionCoordinator.swift:932-933`
- **判定**: CONFIRMED
- **失败场景**: 闪退保护（`QuickExitGuard`）只在 daemon 回报注入成功后才 `recordInjection`。payload 在构造函数里同步装 hook（`PayloadEntry.swift:52-53`）时崩溃，或 payload 副本损坏、被代码签名检查杀掉，都发生在 MachInjector 等 dlopen 结果的窗口里：daemon 报目标在加载中退出（MachInjector `MIMachInjector.m:136-150`），`inject` 走 catch 分支抛出，不记账，于是这次退出不计数。launchd 拉起的新 Dock 由 `injectIntoNewlyDiscoveredTarget`（:792-795）立即注入、不经冷却——每个新 Dock 都被注入、崩溃，无限循环，用户只看到 Dock 反复重启。
- **能复现吗**: 复核按 MachInjector 的实现推出。实测要在测试机上放一个构造函数里崩溃的 payload。
- **新的还是旧的**: 引入于 `5226915`（2026-11-09，控制面板照 DockIconOverride 重做）；各发布版都有。
- **值不值得修**: 修。平时不会触发，但这正是闪退保护要兜住的情形：哪天发出的 payload 在某版 Dock 上一加载就崩，用户的 Dock 会一直崩下去，只能靠退回开关脱身。修法：注入前就记下注入时间，或者注入失败且原因是目标在加载中退出时也算一次闪退。
- **以前修过吗**: 没有。实现说明「闪退保护」写的是「注入后 15 秒内退出的 Dock 算作 payload 弄崩的」，没有覆盖注入途中的崩溃。
- **同类实例**: 无。

### 3. 文件夹改名框按没夹住的下标取光标位置，输入法给出组合字符时崩溃

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardFolderPanel.swift:606, 618, 619`
- **判定**: CONFIRMED
- **失败场景**: `caretXOffsets` 按拼好的 `displayText` 的字素逐个算，共 `displayText.count + 1` 个（`SpringboardTextEditing.swift:394-398`）；`displayCaretOffset` 却是「选区起点 + 标记文本里的偏移」分开相加（`SpringboardTextEditing.swift:145`）。标记文本以组合附加符、或 emoji 加 ZWJ 后的字符开头时，会与前面的字符合成一个字素，`count` 变小、下标越界。例：名字是 `e`、光标在末尾，输入法给出标记文本 `\u{301}`：`displayText` 是 `é`，偏移只有 2 个，下标却是 2，崩溃。崩的是 Dock（注入版）或独立版。
- **能复现吗**: 数值推演确定，主线程与复核各核对了一遍；没有在真机上用输入法实测。
- **新的还是旧的**: 引入于 `4896e58`（2026-11-08，独立版的输入框接上输入法）。
- **值不值得修**: 修，代价三行：照搜索框（`SpringboardControlLayers.swift:338-344`）用 `min(…, caretXOffsets.count - 1)` 夹住。独立版改名一直走这条路；注入版在输入法辅助进程不在时退回这条路。触发要特定的输入法输入，概率不高，但后果是崩溃。
- **以前修过吗**: 搜索框那段在 `7b2ea34` 就夹住了，改名框是后来写的，没跟上。
- **同类实例**: `caretXOffsets[` 全仓 8 处，其余 3 处在搜索框（已夹住），2 处在 `SpringboardTextEditing.swift:406,414`，下标由 `indices` 或 `count - 2` 限定，安全。

### 4. 快速切换用户时，会把 payload 注入别的用户的 Dock

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerAppCore/TargetProcessMonitor.swift:107`（`ProcessTable.allProcessIdentifiers` 用 `PROC_ALL_PIDS`，只按可执行文件路径匹配）
- **判定**: CONFIRMED
- **失败场景**: 两个用户同时登录时，用户 A 的 App 发现用户 B 的 Dock，经 root daemon 把 payload 注入进去：B 的 Launchpad 被替换，payload 以 B 的身份改写 B 的布局库，而 B 可能根本没装这个工具。重启 Dock 时却专门放过了别人的 Dock（`PayloadInjectionCoordinator.swift:623-626`），前后不一致。
- **能复现吗**: 代码确定；实测要两个登录用户。
- **新的还是旧的**: 当前写法来自 `b423bca`（2026-11-10），按路径匹配从脚手架起就是如此；各发布版都有。
- **值不值得修**: 修，代价小：按 uid 过滤（`proc_pidinfo` 取进程的 uid，或改用 `PROC_UID_ONLY`）。这是用户之间的权限边界。
- **以前修过吗**: 提案 0003 第 50 行记过「快速切换用户时，监视器也会注入别的用户的 Dock（改之前就这样）。要不要只注入当前用户的 Dock，另行决定」，之后一直没定，也没登记为不修。
- **同类实例**: `LaunchpadAwakenerAppCore/TextInputHelperState.swift:121` 认输入法辅助进程时同样不按用户过滤，会把别的用户的辅助进程算进来（未复核）。

### 5. payload 暂存目录全机共用，开发版与正式版（或两个用户）互相覆盖

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerShared/InjectionServiceIdentity.swift:50`、`LaunchpadAwakenerAppCore/PayloadInjectionCoordinator.swift:716, 762`
- **判定**: CONFIRMED
- **失败场景**: 暂存路径是常量 `/Library/Application Support/LaunchpadAwakener`，Debug 与 Release 共用。后启动的那份 App 删掉重拷，前一份之后重启的 Dock 载入的就是另一份构建；`stagePayloadOncePerRun` 在本次运行暂存过、文件还在时直接复用，不核对内容，所以「Restart Dock」也换不回来，控制面板一直报 older build。删与拷之间正好有一次注入时，注入失败。
- **能复现吗**: 测试机上开发版开着时打开正式版即可。
- **新的还是旧的**: 路径常量引入于 `43e7c1d`（2026-11-05），复用逻辑于 `5226915`（2026-11-09）。
- **值不值得修**: 建议修，代价小：路径按服务名分开，复用前核对文件的 UUID。普通用户只在两个用户装了不同版本时碰到；对测试机上的验证影响更大——看到的可能不是自己刚部署的构建。
- **以前修过吗**: 没有记录。Debug 与 Release 分开服务名和 bundle ID 的设计（项目 `CLAUDE.md`「服务名有两处定义」）没覆盖到暂存目录。
- **同类实例**: 退回开关 `/tmp/LaunchpadAwakener.disabled` 也全机共用，看起来是有意的（要对所有构建都生效），不算问题。

### 6. 待确认：外置卷上的 App 在开机那次对账里被删出布局

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Data/ApplicationDiscovery.swift:151`（书签用 `.withoutMounting` 解析）、`Data/LaunchpadLibrary.swift:107`（启动对账 `keepsMissingApplications: false`）
- **判定**: PLAUSIBLE（后果是丢数据）
- **失败场景**: 布局里有装在外置盘或网络卷上的 App（只能经 15 的旧库导入进来——发现只扫标准目录），登录时 Dock 先于卷挂载启动：书签解析失败 → `.missing` → 启动那次对账不给宽限期，当场删掉条目和它在文件夹里的位置。卷挂上后也不会被重新发现，用户手排的位置永久丢失。
- **能复现吗**: 机制属实。还缺：确认 15 的旧库里真有外置卷上的 App，且登录时卷挂载晚于 Dock 启动。
- **新的还是旧的**: `.withoutMounting` 引入于 `04d5b81`（2026-11-09）；启动那次不等宽限期，是 `21fc07a`（2026-12-02，Finder 替换 App 后不再挪到最后）加宽限期时有意留下的。
- **值不值得修**: 待确认。修法可以是书签指向的卷不在时按「宽限中」处理，等卷出现。
- **以前修过吗**: 没有记录。

### 7. 待确认：15 旧库导入失败一次，就再也不会导入

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Data/LaunchpadLibrary.swift:198-204`
- **判定**: PLAUSIBLE（后果是丢数据）
- **失败场景**: 导入抛错只记一条日志，随即建默认布局；之后库不再为空，`populate` 不会再跑，全仓也没有重新导入的入口。旧库暂时打不开、缺表或缺列，任何一种都让用户 15 的布局被默认布局永久取代。导入器的注释（`LegacyLaunchpadImporter.swift:6`）却说旧库保持只读是为了「later re-import」。
- **能复现吗**: 机制属实。还缺一个导入会失败的真实 15 旧库。
- **新的还是旧的**: 引入于 `5f6849a`（2026-11-05）。
- **值不值得修**: 待确认。代价最小的是导入失败时记一个标记、下次启动再试导入，或在控制面板加「重新导入」。
- **以前修过吗**: 没有记录。

### 8. 待确认：过时的编辑带着可能已被复用的行号，落到别的条目上

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Data/LaunchpadLibrary.swift:345`（界面的单条编辑不核对版本）；`LaunchpadAwakenerAppCore/LaunchpadOrganizer.swift:187`（确认 sheet 时发「新版本号 + 旧编号」）、`:166`（不核对通道是不是布局的来源）、`:75`（用 `ObjectIdentifier` 认通道却不持有它）
- **判定**: PLAUSIBLE（后果是写坏数据）
- **失败场景**: `items.rowid` 没有 AUTOINCREMENT（`LaunchpadDatabaseSchema.swift:46`，这是 15 的表结构），删掉最大行号后新行会复用它。编号只对它所属的版本有效（`LaunchpadOrganizerLayout.swift:7`），而上面几处都能让旧编号在新版本上执行：拖动期间对账发布的新布局被暂存，放下时按旧编号写；整理窗口的改名、解散、按分类归组 sheet 开着时 3 秒刷新照样换版本，确认时版本校验被绕过；Dock 重启后版本号从 0 重数，撞上相同版本号时同样放行。
- **能复现吗**: 要「同一次对账删掉行号最大的条目又加入新条目」恰好落在窗口期。可构造：改名 sheet 开着时，在 Launchpad 里解散最新建的文件夹、再新建一个，然后确认改名。类型不符时整批回滚，所以多数情况只是编辑失败。
- **新的还是旧的**: 单条编辑引入于 `33622ab`（2026-11-05），整理窗口几处随提案 0005 落地。
- **值不值得修**: 待确认。修法：整理窗口在打开 sheet 时记下版本号并随编辑发出；通道用持有的引用或注入时的 pid 认。
- **以前修过吗**: 整理窗口「编辑带版本号」的设计（`Documentations/Internal/LaunchpadOrganizer.md`）本就是为此，漏的是 sheet 与通道切换这几处。

### 9. 待确认：事件 hook 不核对对象类型就当 `CGEvent` 用

- **位置**: `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerPayloadCore/Integration/PayloadHooks.swift:112`
- **判定**: PLAUSIBLE（后果是崩溃；现有的 Dock 不触发）
- **失败场景**: 这个 hook 的类型编码只有 `@`，安装时的核对分不出对象类型；`unsafeDowncast(eventObject, to: CGEvent.self)` 之前不查 `CFGetTypeID`。哪版 Dock 改传别的对象，hook 照样装上，随后每个事件都崩，Dock 进入「崩溃—重启—再注入」循环（叠加第 2 条就停不下来）。同类参数在 `DockAppsIconImage.swift:160` 先核对了类型。
- **能复现吗**: 26.0 到 27.2 传的都是 `CGEvent`（`Documentations/Internal/LaunchpadReplica.md` 有记录），只有将来的 Dock 能证实。
- **新的还是旧的**: 引入于 `62748a0`（2026-11-16）。
- **值不值得修**: 建议修，代价两行，也合项目「签名对不上就整批不装，绝不让宿主崩」的原则。
- **以前修过吗**: 没有记录。

## 规则

### 新增违规（上次体检以来）

首次体检，没有基线；存量违规逐条列在下面。

| 规则 | 位置 | 说明 |
|------|------|------|
| 系统框架导出的类在 `PrivateInterfaces` 头文件里声明、直接调用（项目 `CLAUDE.md`「私有方法的写法」） | `SpringboardCore/System/QuartzCorePrivate.swift:26` | `CABackdropLayer` 经 `NSClassFromString` 取类，再用 `responds(to:)` 加 KVC 设 `windowServerAware`；同文件的 `CAFilter` 已在头文件里声明。2026-11-08 |
| 不要手写 `os.Logger`，用 `@Loggable` + `#log`（全局指令「编码风格」） | `AppCore/TargetProcessMonitor.swift:31`、`PayloadCore/PayloadEntry.swift:19` | 两处都没写不得不手写的理由；同模块其它文件都用 `@Loggable`。2026-11-05 |
| 可选功能的 hook 各自成一批，不要并进已有的批（项目 `CLAUDE.md`「加 hook」） | `PayloadCore/Integration/PayloadHooks.swift:27` | 文档注释第 4 步教人把「Launchpad 离了也能用」的 hook 加进 `optionalDescriptors()`，与规则相反，照着做就违反。2026-11-11 |
| 不用 `info`、`temp` 这类缩写名（全局指令「编码风格」） | `AppUI/Organizer/OrganizerSidebarViewController.swift:136`、`OrganizerItemsViewController.swift:287`、`SpringboardCore/Data/ApplicationDirectoryMonitor.swift:48` | 两个 `info` 参数、一个 `guard let info`；另有 `endpointInfo`（`AppCore/PayloadChannel.swift:55` 等，约 14 次引用）机械式没数到 |

另有两处判断偏宽、供参考的「尽可能用 Swift 新特性」：`PayloadCore/Integration/SpringboardCurrentEvent.swift:8` 的 `nonisolated(unsafe) static var`（只在主线程用），`AppCore/TargetProcessMonitor.swift:21` 与 `SpringboardCore/Data/ApplicationDirectoryMonitor.swift:9` 的 `@unchecked Sendable` 加私有串行队列（部署目标 macOS 15，`Mutex` 可用）。

### 存量计数

| 规则 | 模块 | 本轮 | 上轮 | 变化 |
|------|------|------|------|------|
| 不手写 `os.Logger` | `LaunchpadAwakenerAppCore` | 1 | — | — |
| 不手写 `os.Logger` | `LaunchpadAwakenerPayloadCore` | 1 | — | — |
| 不用 `info`、`temp` 作名字 | `LaunchpadAwakenerAppUI` | 2 | — | — |
| 不用 `info`、`temp` 作名字 | `LaunchpadAwakenerSpringboardCore` | 1 | — | — |
| `PayloadCore/Host/` 之外不按类名字符串查类 | `LaunchpadAwakenerSpringboardCore` | 1 | — | — |

其余检查式（`print`、单字母泛型、`DynamicObject`、`Sources` 里的类型编码字面量、SwiftUI、共用模块引入 AppKit）全仓为 0。服务名、文本输入服务名、独立版 bundle ID、remap 入口符号的「两处定义」已核对一致。

## 代码异味与层次

1. **`SpringboardInterface` 职责过多**（`SpringboardCore/Interface/SpringboardInterface.swift`，主文件 1,670 行，加上 Dragging、Deleting、FolderMaking、DockDropping 四个扩展约 4,400 行，约 45 个存储属性）。搜索、改名、文件夹、拖动、删除、抖动、接 Dock 的放下都在一个类型里；扩展分在别的文件，`dragSession`、`deletionQuestion` 等只好放宽成 internal 可写。更简单的形状：拆出各自持有状态的子对象（拖动会话、删除流程、文本编辑），主类型只负责分派。证据是行数与属性数；随功能逐步长大；拆分代价大，适合在下一个大功能之前做；不是刻意保留。
2. **事件靠「当前事件」旁路传给宿主**（`SpringboardCore/Hosting/SpringboardHost.swift:335` 的 `forwardCurrentKeyEvent()`、`forwardCurrentMouseEvent()` 不带参数）。Dock 一侧由 `PayloadHooks.swift:114` 写全局 `SpringboardCurrentEvent.event`、`SpringboardRemoteTextField.swift:138` 读；独立版另存一份 `StandaloneInputMethod.currentEvent`。调用链上看不出数据依赖，嵌套处理事件或在调用之外读它都会拿错。更简单的形状：`SpringboardInputEvent` 带上不透明的原始事件，接口改成 `forward(_:)`，删掉两份全局。2026-11-08 起；改动中等；不是刻意保留。
3. **文件夹动画状态拆成四个字段**（`SpringboardInterface.swift:74-85`：`folderPanel`、`isAnimatingFolder`、`isOpeningFolder`、`isClosingFolder`，三十多处读写）。合法组合只有「关着、正在开、开着、正在关」四种，四个字段能拼出不该存在的组合。更简单的形状：`enum FolderPhase { closed, opening(panel), open(panel), closing(panel) }`，`isFolderOpen`、`isAnimatingFolder` 由它算出。（`reportedFolderOpenness` 是「上次报告过的值」，用来判断有没有变化，应当保留。）2026-11-22 前后成形；改动集中在一个文件。
4. **`PayloadInjectionCoordinator` 职责过多**（`AppCore/PayloadInjectionCoordinator.swift`，1,058 行）。暂存 payload、注入状态机、通道表与重连、自动注入偏好、Apps 图标请求转发、整理窗口的通道查找放在一个类里；严重 bug 第 2、5 条都落在这里。更简单的形状：拆出 `PayloadStager`（暂存与核对）和通道表（连上后补发设置、按 pid 查通道），协调器只编排注入。2026-11-09 照 DockIconOverride 重做时成形。

### 效率

- **图标缓存只进不出**（`SpringboardCore/Interface/SpringboardIconProvider.swift:32`）。键含图标样式与像素边长，全文件没有删除路径。Dock 常驻：浅色与深色自动切换、换图标样式、在不同缩放的屏幕间换屏，每种组合都留下一整套已渲染图标（数百个 App 时一套约几十 MB），删掉的 App 也一直占着。增长有上限（样式数 × 尺寸数），但 Dock 的内存只升不降。更简单的形状：`refreshIconStyle()` 发现样式或尺寸变了就清掉旧键，或改用 `NSCache`。2026-11-05 起。

## 重复代码

1. **两个 App 的「更新」设置区与菜单排法各写一份**：`StandaloneCore/StandaloneSettings.swift:84-128` 与 `AppUI/ControlPanel/ControlPanelViewController.swift:57-60, 207, 282-287, 370-377`（开关、「Check Now / Install…」按钮、按 `pendingUpdate` 改副标题与按钮标题、`viewWillAppear` 同步开关，约 25 行近乎相同，标题已开始分叉：「Updates:」与「Updates」）；菜单里「有待装更新就放最前加分隔线」的规则在 `StandaloneCore/StandaloneLaunchpad.swift:234-243` 与 `AppUI/MenuBar/StatusItemController.swift:143-152` 各一份。该合并到 `LaunchpadAwakenerUpdating`（例如 `ApplicationUpdater` 给出表单行与菜单项）。随提案 0015 引入；合并代价小。
2. **登录时启动有两套实现**：独立版的 `StandaloneCore/StandaloneSettings.swift:136` `StandaloneLoginItem` 与 `StandaloneLaunchpad.swift:96` `registerLoginItemOnFirstLaunch`，对照注入版的 `AppCore/LaunchAtLoginController.swift`（首次默认值的判断、「已在系统设置里关掉」的处理、错误文案，独立版都没有）。该合并到 `LaunchpadAwakenerSharedUI`：独立版不链接 `AppCore`，所以要先把控制器搬过去。两份规则已经不同，算不上逐行重复，代价是以后改一处另一处跟不上。
3. **`dlsym` 加 `RTLD_DEFAULT` 的写法复制了 6 份**：`SpringboardCore/System/SkyLightBridge.swift:37`、`WallpaperSnapshot.swift:35`、`QuartzCorePrivate.swift:9`、`StandaloneCore/StandaloneWatchdog.swift:86`、`PayloadCore/Host/DockGlobalScanner.swift:222`、`AppCore/SystemIntegrityProtectionConfiguration.swift:57`；其中 `SLSOrderWindow`、`SLSHWCaptureWindowList` 绕过了已有的 `SkyLightBridge.resolveFunction(named:as:)`，找不到符号时也不留日志。SkyLight 的函数该一律经 `SkyLightBridge`，`RTLD_DEFAULT` 句柄收成一处。

## 死代码

都用 `rg -n -w <名字> LaunchpadAwakenerPackage LaunchpadAwakener*` 搜过，只剩声明；都不是 `@objc`、不在宏声明的 proxy 或 hook 里、没有 KVC 字符串用到。删掉即可，没有一处是刻意保留。

| 位置 | 是什么 | 来历 |
|------|--------|------|
| `SpringboardCore/Interface/SpringboardFolderMetrics.swift:13` | `titleFontSize = 28`；字号实际用 `SpringboardTypography.swift:22` 的 `folderTitleFont`，那里又写了一次 28，两个值可能悄悄分叉 | `c96bc6e`（2026-11-06）引入后从未被用 |
| `SpringboardCore/Data/LaunchpadLayout.swift:155` | `clearingRecentlyAdded(forBundleIdentifiers:)`；清「新」标记实际由 `LaunchpadStore.swift:174-185` 直接改库 | 调用方在 `d9b3c34`（2026-11-08）去掉 |
| `SpringboardCore/Interface/SpringboardFolderPanel.swift:119` | `reloadPages(pageIndex:itemLayerWasFilled:)`；紧挨着的 `reload(with:…)` 已包含它的功能 | 调用方在 `cecf32b`（2026-11-08）去掉 |
| `SpringboardCore/Interface/SpringboardInputEvent.swift:97` | `hasCommandModifier` | `b8e2ca8`（2026-11-05）起无人用 |
| `SpringboardCore/Interface/SpringboardItemLayer.swift:544` | `showsCloseBox` | `ffb589d`（2026-11-08）引入后从未被用 |
| `AppCore/SystemIntegrityProtectionConfiguration.swift:43` | `isFullyEnabled`，**仅测试引用**（`SystemIntegrityProtectionConfigurationTests.swift:20`），生产代码只用 `isDisabled` | `e630d44`（2026-11-10）；可留作测试的观察口，也可删 |

## 建议不修（用户确认后登记进已裁决清单）

| 发现 | 理由 | 重新判断的条件 |
|------|------|---------------|
| 启动时 `~/Applications` 还不存在、之后建出来的不被监视，装进去的 App 要等 `/Applications` 有变化或 Dock 重启才出现（`SpringboardCore/Data/ApplicationDirectoryMonitor.swift:22`，CONFIRMED） | 后果只是新 App 晚出现，不丢数据；修起来要监视主目录 | 有用户报告网页 App 或 `brew` 装的 App 不出现 |
| 卸载还没回话时拖同页别的图标，被删的图标以 0.1 倍大小重现，落点差一格，悬停还能和它建文件夹（`SpringboardCore/Interface/SpringboardInterface+Deleting.swift:218`，PLAUSIBLE） | 要卸载慢于 0.5 秒的淡出动画又恰在此时拖动；后果是一次位置差一格，布局随即按库重建 | 卸载慢的 App 普遍出现这个现象 |
| 快速放下建的文件夹在布局回来之前改名，名字被旧名覆盖（`SpringboardInterface+FolderMaking.swift:95`，PLAUSIBLE） | 要库的 actor 被占住超过 0.75 秒；名字是看得见地退回旧名，可以再改 | 改名丢失在测试机上能稳定复现 |
| 等 daemon 回话时 Dock 退出，死 pid 留在注入记录里（`AppCore/PayloadInjectionCoordinator.swift:932`，PLAUSIBLE） | 窗口只有几毫秒，主要后果是漏记一次闪退 | 修第 2 条严重 bug 时顺手处理 |
| Dock 启动时正被替换的 App 指向同 bundle ID 的另一份副本（`SpringboardCore/Data/LaunchpadLibrary.swift:182`，PLAUSIBLE） | 一时的：拷贝完成后的对账自己恢复 | — |
| 15 旧库的 `image_cache` 若有重复行，导入出重复条目（`SpringboardCore/Data/LegacyLaunchpadImporter.swift:63`，PLAUSIBLE） | 15 自己的触发器保证每个条目只有一行 | 在 15.5 虚拟机的旧库上查到重复行 |
| 对账写库失败时宽限检查丢失，删掉的 App 留在布局里（`LaunchpadLibrary.swift:226`，PLAUSIBLE） | 只有 Dock 写这个库，失败只剩磁盘满一类；下次目录变化或重启自愈 | — |
| 扫描与解析书签之间 App 被替换，同一 App 暂时显示两份（`SpringboardCore/Data/LayoutReconciliation.swift:76`，PLAUSIBLE） | 窗口是一次对账的时长，下次对账去掉一份 | 替换 App 后常见两份 |
| payload 放弃等待后，迟到的删除确认 popover 可能留在屏幕上（`TextInputCore/TextInputPeerListener.swift:118`，PLAUSIBLE） | 要新 session 的请求先于旧 session 的取消送到辅助进程；下一次删除确认会替换它 | 有人报告 popover 留在屏幕上 |
| 整理窗口的编辑在「Launchpad 开着就拒绝」的检查与应用之间漏过（`PayloadCore/Integration/LayoutOrganizerService.swift:22`，PLAUSIBLE） | 窗口是一次 actor 跳转；后果与界面开着时来一次对账相同，界面会暂存新布局 | — |

## 处理结果（2026-12-05）

- **已修**：严重 bug 第 2、3、4、5、9 条，各带一条修复前失败、修复后通过的回归测试；第 4 条的同类实例（输入法辅助进程的识别）一并修了。「建议不修」表里「等 daemon 回话时 Dock 退出，死 pid 留在注入记录里」随第 2 条修掉。
- **不修**：「建议不修」表里其余 9 条，用户确认后登记进已裁决清单。
- **未处理**：第 1 条（daemon 不校验调用方）这次没选；第 6、7、8 条还缺证据，留待下一轮或有证据时再判。

## 下一轮

- 改动集：自 `8202be8` 起的提交。
- 轮转：测试 target（`LaunchpadAwakenerPackage/Tests/`，约 13,500 行，从未深审）与构建、发布脚本（`RunScript.sh`、`Release.zsh`、`.github/workflows/`）。
- 本轮覆盖偏薄、值得再看的：`SpringboardCore/Interface/`（9,700 行只有一个 finder）。
