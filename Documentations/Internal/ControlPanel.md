# 注入版 App 的控制面板：实现说明

> 配套提案见 [照 DockIconOverride 重做注入版 App 的控制面板](../Evolutions/0003-app-control-panel.md)。
> 本文记录实际落地的实现、与提案的差异，以及没在代码里写明、下一任维护者会踩到的决策。面向维护者。

## 背景与目标

注入版 App 是个菜单栏工具：装 daemon、把 payload 注入 Dock、Dock 重启后再注入，窗口说明现在能不能用、卡在哪一步。它的规则大多来自同一套脚手架生成的姊妹项目 DockIconOverride，那边每条都是在真机上出过事才定下的；这里的代码注释说明了没有这条规则时会出什么事。

## 结构

| 位置 | 是什么 |
|---|---|
| `AppUI/Application/ApplicationDelegate.swift` | `ApplicationDelegate`：持有全部控制器，跑启动流程（检查 daemon → 找已在的 payload → 注入），处理「App 已在运行时再打开」；外壳 `LaunchpadAwakener/main.swift` 只建它并运行 |
| `AppUI/ControlPanel/`、`AppUI/MenuBar/` | 窗口：状态横幅，以及常规（开机启动、自动更新、daemon、输入法辅助进程）、Launchpad（退回开关、Apps 图标、四个样式开关、Dock 构建、打开整理窗口）、注入、错误四节；菜单栏菜单。界面层怎么搭见 [AppKit 界面层的实现说明](AppKitInterface.md) |
| `AppUI/Organizer/` 等 | 整理 Launchpad 的窗口，见[它的实现说明](LaunchpadOrganizer.md) |
| `AppCore/ReadinessPresentation.swift`、`StatusLine.swift` | 横幅与两行状态的文字、图标与颜色角色 |
| `AppCore/PayloadInjectionCoordinator.swift` | 暂存、注入、自动再注入、重启 Dock、payload 通道、状态刷新、闪退保护 |
| `AppCore/PrivilegedDaemonController.swift` | daemon 的登记与连接；`ensureDaemonUsable()` 连不上、10 秒内不答话或版本不对就重装，60 秒冷却。登记与 XPC 通道经 `PrivilegedDaemonBackend`（同目录），测试里换成替身 |
| `AppCore/ControlPanelReadiness.swift` | 横幅说什么：按顺序检查，返回第一个挡路的原因 |
| `AppCore/PayloadChannel.swift` | App 这一侧的 [payload 通道](../Glossary.md#payload-channelpayload-通道)，以及读 daemon 注册表的 `InjectedPayloadRegistry` |
| `AppCore/MachOFileUUIDReader.swift` | 读包里 payload 每个切片的 `LC_UUID` |
| `AppCore/LaunchAtLoginController.swift`、`TextInputAgentController.swift`、`KillSwitchController.swift` | 开机启动、文本输入辅助进程、[退回开关](../Glossary.md#kill-switch退回开关)三个开关的状态，每次都从系统读回；辅助进程还有它在不在运行、是不是旧版，以及重启 |
| `AppCore/TextInputHelperState.swift`、`ProcessTable.swift` | 从进程表认出正在运行的输入法辅助进程，判断它是不是这个 App 里的那份、启动后有没有被换过 |
| `AppCore/TextInputHelperStartCheck.swift` | 启动时连一次输入法辅助进程，看 launchd 拉不拉得起它；拉不起来就重新注册再看 |
| `AppCore/SystemIntegrityProtectionConfiguration.swift` | 读内核正在执行的 SIP 配置，判断这次启动能不能注入 |
| `AppCore/StandaloneLaunchpadInstaller.swift`、`StandaloneLaunchpadController.swift` | 从包里的 `Launchpad.zip` 安装独立版、认出已装的那份、打开它 |
| `PayloadInterface/PayloadRequests.swift` | 通道上的请求与回报类型，两边只共享这一个文件 |
| `PayloadCore/Integration/PayloadPeer.swift` | payload 这一侧的通道：监听、把端点登记进 daemon、回答状态 |

## 关键设计决策

**输入法辅助进程看进程表，旧版本自动换掉。** 辅助进程是 LaunchAgent，launchd 拉起后一直常驻到注销，重新构建或覆盖安装 App 都不会换掉它，重装 daemon 也不碰它；旧进程读不懂新消息时输入法就失效（提案 [在控制面板里显示输入法辅助进程，并自动换掉旧版本](../Evolutions/0009-text-input-helper-status.md)）。所以「Input method helper」一行在注册启用之后，改为显示进程的状态：没在运行（下次打开 Launchpad 时由 launchd 拉起）、在运行且是当前版本、在运行但是旧版本。旧版本分两种：这个 App 里的那份在进程启动后被换过，或者运行的是别处的一份。认进程按可执行文件名加所在 `.app` 的 bundle ID，Debug 与 Release 不会混。「被换过」比的是文件的状态变更时间（ctime）与进程的启动时间：构建、拷贝、改名都会更新 ctime，而 `rsync -a` 会把修改时间（mtime）拷成源文件的，不能用来比。路径按 `realpath` 解析，与 `proc_pidpath` 报的一致（`URL.resolvingSymlinksInPath()` 会把 `/private/var` 写回 `/var`）。行上的「Restart」给它发 `SIGTERM`，下次打开 Launchpad 时 launchd 拉起这个 App 里的那份。App 启动时只自动重启「这个 App 里的那份被换过」的情况，与 daemon 版本不符时自动重装一个道理；「别处的一份」只提示不自动处理：同一个服务名可能正被另一份构建注册着，自动重启会让两份来回抢。

**启动时确认 launchd 拉得起辅助进程，拉不起来就重新注册。** `SMAppService` 报「已启用」并不保证 launchd 拉得起它：登录项记录与 launchd 的任务会对不上（见 [Launchpad 复刻的实现说明](LaunchpadReplica.md)「辅助进程的登录项与 launchd 任务会对不上」），App 和 Launchpad 都不会收到任何通知，只是从此没有输入法。所以 App 启动、做完上面的自动重启之后，在后台像 payload 那样连一次它的 Mach 服务、发一条 `end`，再看进程表里有没有它（`TextInputHelperStartCheck`）。辅助进程只认 Dock，会马上拒掉这条连接，看的是 launchd 拉起的那个进程，不看回话；查不到服务、或 15 秒内没有进程（超过 launchd 对刚被结束的任务 10 秒的重启间隔），就先 `unregister()` 再 `register()`、再看一次。还是没有，这一行改成红色的「Registered, but launchd does not start it — log out and back in.」。重新注册修得好「登录项记着已启用、launchd 里却没有任务」，修不好「任务挂的登录项记录指着一份已经删掉的 App」（两种坏法见 Launchpad 复刻的实现说明），后者只能靠注销重新登录。辅助进程从别的一份 App 里起来也算拉得起（这一行显示「Another copy is running」），因为输入法能用；同一个标签被几份 App 注册时，launchd 认的是最先注册的那份，从这份 App 重新注册改不过来。2026-11-15 在测试 MacBook 上验证：新 App 第一次启动就修好了那台至少从 11-13 起就没有任务的辅助进程（重新注册后 0.3 秒拉起）；`launchctl bootout` 掉任务再开 App，又修好一次；辅助进程好好的、或刚被自动重启结束时，不重新注册。刚被自动重启结束的那个进程在被回收之前不算数。代价是辅助进程在 App 启动时就被拉起，而不是等第一次打开 Launchpad；重新注册时系统可能再弹一次「已添加后台项目」的通知。

**payload 是不是旧的，比镜像 UUID。** payload 是映射进 Dock 的镜像，卸不掉；重新编译后再注入，Dock 里跑的还是旧代码。DockIconOverride 让 payload 报一个手写的版本号，这边 payload 改得太勤，版本号一定会忘了递增。所以 payload 报自己镜像的 `LC_UUID`（`#dsohandle` 指向的头），App 读包里 payload 每个切片的 UUID，都对不上才算旧的。链接器按内容算 UUID，代码不变 UUID 就不变，正好是「是不是同一份代码」。包里那份读不出来时不判旧，免得叫用户白白重启 Dock。

**payload 不答话，只断通道，不撤注入记录。** 「payload 不答」不等于「Dock 没了」，也不等于「没注入」：镜像卸不掉，注入过就一直在。DockIconOverride 曾把两者混为一谈：通道一断就把 Dock 从已注入列表里删掉，下一轮发现又把它当成没注入过，每隔几秒注入一次。判断表在 `HostRefreshDecision`，刚注入的 payload 还有 30 秒握手宽限：那时就断开，等于关掉它正要连的端点。

**先读注册表，再决定哪个 Dock 没注入。** 进程监视器在启动流程之前就开始跑，一启动就看到 Dock；它要是先注入，会把一个已经有 payload 的 Dock 当成没注入（第二次 `dlopen` 什么也不做），再用一个 payload 永远不会来连的新通道顶掉刚找回的那条——payload 的通道只在它启动时开一次。测试机上实测过：找回通道一百毫秒后，监视器又「注入」了一次。所以每次注入在确认 daemon 可用之后，先确认注册表读过（`hasReadRegistry`），没读过就先读。注册表里有某个 Dock 就说明它有 payload，即使 payload 这次没答话，也照样记为已注入。

**同时到达的请求合成一次。** 启动时启动流程、监视器的首次发现、首轮发现几乎同时检查 daemon。各查各的，第一个去重装，其余的被 60 秒的重装冷却挡下，报一次「冷却中」的失败，还触发 15 秒的自动重试退避，可 daemon 一秒后就好了。`SingleFlight` 让后到的等前一个的结果；读注册表也一样。

**等 payload 一律限时，而且限时不靠任务组。** 握手最多等 5 秒，每次问状态最多 2 秒（`withTimeLimit`）。任务组要等所有子任务结束才返回：DockIconOverride 那种「组里等两个非结构化任务」的写法，取消组并不取消它等的任务，所以每次注入都要等满 5 秒才出结果；而一个永不回复的 XPC 请求不响应取消，放在组里，限时就失效了，一个卡住的 Dock 会让窗口的刷新循环永远停住。`withTimeLimit` 用续体加锁，先到的结果胜出，另一个只取消、不等它。

**等 daemon 也一律限时：10 秒不答话就重装。** 检查 daemon 时，连接的 ping、版本查询各限 10 秒，重装后等新 daemon 答话的总时长也是 10 秒，每次尝试只给到截止时刻为止的剩余时间（`withTimeLimit`）。launchd 可能替一个根本不读的 daemon 占着 Mach 端口：测试 MacBook（macOS 27.2.1）上，launchd 按开发版的标签拉起了 daemon，进程却在另一个 Mach 服务名上监听、激活失败（`failed activation … Operation not permitted`），App 的连接照样建得起来，发过去的请求却永远没有回话。以前检查不限时，启动流程就一直停在「Checking the privileged daemon…」，每次注入经 `SingleFlight` 也排在同一次检查后面等，daemon 再也修不好；卡在重装后的等待里时，「Uninstall」按钮（重装期间隐藏）也一直不出来。现在超时与连不上一样判为要重装，走原来的重装与 60 秒冷却；检查最多约 10 秒就返回，启动流程离开「Checking…」，重装一结束「Uninstall」就回来。10 秒与重装后的等待一致：正常的 daemon 几毫秒就答，launchd 刚按需拉起的（开机后、负载高时）也有与新装的一样长的时间。注入等其他请求（`send(request:)`）仍不限时，只有建连接那一步受限。

**闪退保护从把 payload 交出去那一刻算起。** 闪退保护（`QuickExitGuard`）把 15 秒内退出的 Dock 算作 payload 弄崩的，连续三次就关掉自动注入。起点是 App 向 daemon 发注入请求之前（`injectionWillStart`），不是 daemon 回报成功之后：加载时就崩的 payload 在 daemon 回话之前就让 Dock 退出了，daemon 随后报的是失败，只认成功的话这种崩溃一次也记不上，自动注入会给 launchd 拉起的每个新 Dock 都注入一次、崩一次，没有尽头（2026-12-05 代码体检发现，此前就是这样）。注入失败而 Dock 还活着（比如 daemon 连不上），说明 payload 没进去，就把它从记录里去掉（`injectionDidFail`）；daemon 回报成功时 Dock 已经退出、退出也已计数，就不把它记成已注入（`injectionDidSucceed` 返回假），报「Dock 在注入时退出」，免得一个死掉的进程号一直留在记录里。

**用户点「重启 Dock」，退出的那个 Dock 不算闪退。** 重启按钮先 `prepareForTargetRestart()` 忘掉旧 Dock（连同它的注入时间），再发 `SIGTERM`，所以连按几次不会误关。退出不论是监视器的退出源先看到，还是窗口的状态刷新先发现进程没了，都走同一个 `hostDidExit(_:)` 计数。被忘掉的旧 Dock 在退出之前另记在 `processIdentifiersBeingRestarted` 里，任何注入都跳过它：否则一轮刚好在发信号前跑过的发现会把它当成「漏注入的」，注入一个正在退出的进程，它的退出又被算成一次闪退。

**只认当前用户的进程。** 快速切换用户时每个登录的用户都有一个同路径的 Dock 和输入法辅助进程。进程表（`ProcessTable.processIdentifiersOfCurrentUser()`）只列这个 App 所属用户的进程，进程监视器与辅助进程的识别都经它：以前列的是全机进程，App 会经 root daemon 把 payload 注入别的用户的 Dock，那个用户未必装了、也没同意（2026-12-05 代码体检发现，提案 0003 当时记作「另行决定」）。重启时遇到发不了信号的进程（`belongsToAnotherUser`）照旧留着不动、不报错，只作防御。

**payload 暂存在各配置、各用户自己的目录里。** 暂存目录是 `/Library/Application Support/LaunchpadAwakener/<服务名>/<用户号>/`（`InjectionServiceIdentity.payloadInstallationDirectory`）。每个 App 启动后第一次注入时都会删掉重拷，以前开发版与正式版、两个用户的 App 共用一个目录，后启动的那个会换掉前一个的 payload，之后前一个重启的 Dock 载入的是别人的构建；一次运行只暂存一次，「重启 Dock」也换不回来。改目录之前暂存在 `/Library/Application Support/LaunchpadAwakener/LaunchpadAwakenerPayload.framework` 的旧副本没人再用，留着无害。

**更新后第一次启动，Dock 里是旧 payload 就自动重启一次。** 自动更新（或手动换上新版本）之后，Dock 里跑的还是上一版的 payload，以前要等用户看到横幅的「older build」再点「Restart Dock」。现在 App 记着上次启动的构建号（`LaunchedBuildRecord`），第一次启动新构建、启动流程重连驻留 payload 之后，`hasStalePayload` 为真就调一次 `restartTargets()`，与按钮走同一条路；SIP 开着时不注入，也就不重启。之后的启动不再自动重启，旧 payload 照旧由横幅提示。Sparkle 为完成更新重新打开 App 时，控制面板不弹出，与登录时启动一样。菜单栏菜单与「General」节里的更新入口、提醒方式见[自动更新实现说明](AutomaticUpdates.md)。

**SIP 没关时不注入，引导用户改用独立版。**（提案 [SIP 没关时引导用户改用独立版，并一键安装](../Evolutions/0010-system-integrity-protection-guide.md)）
- **判断**：App 启动时经 `csr_get_active_config` 读一次内核正在执行的配置，改 SIP 要重启，所以不再重读。只有 `csrutil disable` 写入的那组标志都在才算关了；`csrutil enable --without …` 只放开一部分，照样算没关。读不出来时按「关了」处理，照旧去注入，失败由横幅报告。
- **没关时**：不登记 daemon（否则会叫用户去登录项批准一个用不上的东西），不登记输入法辅助进程，不开自动注入，启动流程不跑。横幅的第一条原因换成「System Integrity Protection is on」，按钮是「Install Launchpad」或「Open Launchpad」；菜单栏菜单里也有同样的一项。表单只留「登录时启动」与四个样式开关：SIP 关着时登记过开机启动、后来又打开 SIP 的，要能在这里关掉它；样式开关是独立版也读的偏好，只装独立版时照样有用。主菜单去掉整理窗口，它要经 Dock 里的 payload 改布局。
- **安装**：独立版由注入版的 scheme 顺带编出，压成 `Contents/Resources/Launchpad.zip`。直接把 `.app` 放进包里，有被 LaunchServices 登记、被 Spotlight 列成第二个 Launchpad 的风险。安装时用 `ditto` 解到「应用程序」旁边的临时目录，再整个挪进去，中途失败不会留下半个 App；`/Applications` 写不了时退到 `~/Applications`。那里已有同名的别的 App 就报错，不覆盖。
- **认出已装的**：按独立版的 bundle ID 先查 LaunchServices，再看两个「应用程序」文件夹，后者能认出刚拷进去、还没登记的。读 `Info.plist` 不用 `Bundle`：`Bundle` 按路径缓存，删掉的 App 它还会报在。废纸篓里的不算。
- **测试**：测试机的 SIP 都关着，开发构建带启动参数 `--assume-system-integrity-protection-enabled` 时按没关处理。

**横幅的顺序就是修的顺序。** SIP 没关排在最前：那时下面每一条都修不了，启动流程也不跑。其余 `ControlPanelReadiness` 依次看：启动是否还在跑、daemon 是否可用、退回开关、有没有注入、hook 装上没有、payload 旧不旧。退回开关排在注入之前：开着它，别的都改变不了 Dock 的行为。「hook 没装上」排在「payload 旧了」之前：这个 Dock 的方法签名对不上时，重启 Dock 换上新 payload 也一样什么都装不上。注入了但 payload 还没回话，按「可用」算：注入已经发生，没有要修的。

**四个样式开关只写 Dock 的偏好，不经 payload 通道。**（提案 [iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](../Evolutions/draft-ios-style-foundation.md) 加了最初的一个「iOS style」开关，[把「iOS 风格」拆成四个独立开关](../Evolutions/draft-split-ios-style-switches.md) 把它换成四行）「Launchpad」一节在「Use the Launchpad icon for Apps」与「Dock build」之间有四行开关：「iOS opening animation」「iOS folders」「Glass」「iOS badges and second hand」，各带一行副标题，都以「Takes effect the next time Launchpad opens.」结尾。它们各对应 `com.apple.dock` 里的一个布尔键：`springboard-ios-opening-animation`、`springboard-ios-folders`、`springboard-glass`、`springboard-ios-badges`。注入版的 Dock 与独立版每次打开 Launchpad 都读一次这些键，所以下次打开就生效，不用告诉 payload，也不用重启 Dock；显示期间改它们不影响已经开着的界面。读写都经 SharedUI 的 `LaunchpadStyleSetting`，与独立版设置窗口的四行是同一份代码。
- **读法与 Launchpad 相同**：键存在就按布尔值读（终端里写的 `-bool YES`、`-int 1`、字符串 `YES` 都算开）；键不存在时，旧的单个开关留下的 `springboard-style` 是 `ios` 就读作开，否则读作关。所以以前打开过「iOS style」的用户升级后四行都开着。规则在 SpringboardCore 与 SharedUI 各写一份（SharedUI 不链接 SpringboardCore），由两边的测试钉住同一张真值表。
- **第一次拨动就迁移**：拨动任何一行时，把四个键都按当时显示的值写下（关的写 `false`，不删键），并删掉 `springboard-style`。旧键删了以后，没写下的键会读作关，可能和开关显示的不一样，所以四个一起写。没拨过开关的用户旧键一直留着、一直按它读。
- **读回只读不写**：键也能在终端里改，所以面板每次刷新（出现时与之后每 3 秒）都读回一次；读回不写任何键，旧键原样留着，直到用户拨动开关。值没变时不改属性：`@Observable` 对相等的值也通知，每 3 秒刷新一次会让开关的观察闭包白跑。

**开机启动只默认打开一次。** 原来开机启动跟着「自动注入」开关一起开关，每次启动都强行打开。现在它是独立的开关，第一次注入成功时，用户没表过态就登记一次，之后以用户为准（`LaunchAtLoginDefault`）。早先版本已经登记过的，原样保留。启动时不弹窗口的条件后来又改了一次：改用 AppKit 之后，只有登录时的自动启动才不弹，从 Finder 或 Dock 手动打开都弹（读启动时的 Apple 事件，见 [AppKit 界面层的实现说明](AppKitInterface.md)）。

**窗口按内容开，但不超过屏幕的可见区域。** SwiftUI 时期照 DockIconOverride 让表单坚持完整高度，内容一高过屏幕，窗口就伸到 Dock 后面（测试 MacBook 的可见高度只有 960 点）。现在 `ControlPanelWindowController` 第一次打开时按完整内容定高，最多到可见区域（已去掉菜单栏和 Dock）减去标题栏的余量 72 点（`ContentSizedWindowPlacement`），再多就在表单里滚动。说明文字都收进了悬停提示，daemon 与输入法辅助进程各占一行，与横幅重复的提示删了，测试 MacBook 上窗口从高过 960 点降到 617 点（含标题栏）。开发构建打开窗口后会把窗口与可见区域的 frame 写进日志（类别 `ApplicationActivationPolicyController`），不看屏幕也能核对。

**App 只链接一个包产物。** 原来是 `LaunchpadAwakenerAppCore`，改用 AppKit 后是 `LaunchpadAwakenerAppUI`，AppCore 经它间接链接。通道的回报类型在 `LaunchpadAwakenerPayloadInterface` 里，AppCore 不把它们放进自己的公开接口，而是转成 `ResidentPayload`。App target 再链接一个包产物，Xcode 有可能把 payload 框架也链进 App 里，而 payload 只该注入别的进程。

## 与提案的差异

- 落地步骤原本把 AppCore 与 payload 通道分成两步。协调器重写时两者分不开，合成了一步。
- 提案外加了一处：横幅在有一键可做的下一步时带一个按钮（安装、打开登录项、重新打开 Launchpad、立即注入、重启 Dock）。

**启动流程停下后，App 回到前台时再跑一次。** 启动流程停下多半是因为 daemon 还在等批准。用户从系统设置切回来时 App 被激活，启动流程就从头再走一遍，走到当前能走到的地方。不这样的话，横幅会一直显示批准之前的原因；自动注入关着时，已经有 payload 的 Dock 也不会被找回。

## 验证

- `LaunchpadAwakenerAppCoreTests`：重装冷却、注入死循环、状态过期、重启 Dock、进程监视器（这五组搬自 DockIconOverride），以及闪退保护、payload 构建识别、横幅顺序、开机启动默认值、退回开关、限时、同时到达的请求、重启时的进程选择与发信号。`DaemonCheckTimeLimitTests` 用不答话的替身 daemon 检查：版本查询不答话时检查在限时内返回并重装，连 ping 都不答时重装后报不可恢复，两种情况下隐藏「Uninstall」的忙碌标志都已清掉。
- 样式开关：`LaunchpadAwakenerSharedUITests` 的 `LaunchpadStyleSettingTests` 用临时的偏好域验证：从未设置时四项都关；各项按自己的键读、终端里的几种写法都认；旧键为 `ios` 时四项都开、存在的新键优先；不认的旧值读作关；第一次拨动写全四个键并删旧键；关掉写 `false`；读回终端里改的值；读回不写；值没变时读回不通知观察者。单个「iOS style」开关的时期，2026-12-18 在测试 MacBook（27.2.1）上点过控制面板的开关；四行开关还没在测试机上点过。
- SIP 引导（2026-11-10）：单元测试覆盖 SIP 标志的判断（`csrutil disable` 的 0x7F 与零售机上的 0x6F、只放开一部分、读不出来、开发构建的启动参数）、SIP 排在横幅最前、两种文案，以及安装（解到「应用程序」、不可写时退到下一个、保留已装的、不覆盖同名的别的 App、压缩包里不是独立版时什么都不装、认出已装的那份）。`RunScript.sh` 构建后核对包里有 `Launchpad.zip` 且装着独立版。没有在真机上看过：测试机的 SIP 都关着，要带上面的启动参数在测试机上点一次「Install Launchpad」。
- 测试机（MacBook，macOS 27.2）上看日志验证过：daemon 从 1.0.0 自动重装成 1.1.0；payload 装上两个 hook、开通道、把端点登记进 daemon；App 退出重开后从注册表找回了 Dock。
- 真机上的行为（payload 回话、重开 App 后找回 Dock、重启 Dock 后再注入）只能在测试机上看，见项目 `CLAUDE.md`「只在测试机上运行」。
