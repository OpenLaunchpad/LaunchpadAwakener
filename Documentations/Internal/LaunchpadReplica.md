# Launchpad 复刻：实现说明

> 配套提案见 [在 macOS 27 的 Dock 中复刻 macOS 15 的 Launchpad](../Evolutions/draft-launchpad-replica.md)。
> 本文记录实际落地的实现、与提案的差异，以及当前覆盖范围与已知降级。面向维护者。

## 背景与目标

payload 注入 macOS 26.0 到 27.2 的 Dock，接管所有「打开 Apps」的入口，在 Dock 自己的窗口与图层类上画出 macOS 15 的 Launchpad。布局首次从 15 留下的数据库导入，之后存在 `~/Library/Application Support/LaunchpadAwakener/Launchpad.db`。完整动机见提案。

## 关键设计决策

**两个全局变量在运行时按类认出来，不按构建记地址。** `DockGlobalScanner` 扫 Dock 可执行文件 `__DATA` 段里的 `__common`、`__bss`、`__data` 三节，把每个指针槽当候选试一遍：槽里的值过了三道筛子——非空且按指针对齐、`malloc_size` 认得它且块不小于目标类的实例、从块头读出的类与目标类在同一个地址——那个槽就是全局。这个判断本身就是「要找的是什么」的定义，所以不需要另一张表来给它背书。

这替掉了原先的 `DockBuildProfile`：一张以 Dock 可执行文件 UUID 为键、记着两个全局变量地址的表，有 17 条，每条都要人工下固件包、建 IDA 库、从反汇编里读出两个数字。那张表漏一条整个功能就不生效（26.7 上发生过），而且它以 arm64e 切片的 UUID 为键，27 的 Dock.app 却有 `arm64e` 与 `arm64e.x1` 两个切片两个 UUID。扫描不比对 UUID，所以 26 与 27 的任何构建都直接工作。完整取舍见提案[在运行时找出 Dock 的两个全局变量，取消构建白名单](../Evolutions/0011-runtime-dock-global-discovery.md)。

**扫描为什么不会碰坏 Dock。** 数据段里全是别处留下的值——小整数、没映射的地址、指向块内部的指针、函数地址——每一个都会走到这三道筛子，所以每道都不能解引用还没证明过的内存。`malloc_size` 对任意野指针安全：它逐个内存 zone 调 `zone->size(zone, 指针)`，各 zone 的实现只比地址范围、不属于自己就返回 0（libmalloc 的 `malloc.c`，`malloc_size` 与 `_find_registered_zone`）；返回非 0 还顺带证明这个指针是某个 malloc 块的起始，而不是块内部。读类只读那个堆块头部的 8 字节、按 isa 的格式掩码，拿到的类指针只跟目标类比地址，绝不向候选发消息。**比较必须是地址比较**：原先比的是两个 `AnyClass`，而 `===` 会把两边都转成 `AnyObject` 交给 ARC retain、release，从一个根本不是对象的堆块上读出的「类」却是个野地址——release 它就崩在 `swift_unknownObjectRelease` 里（2026-11-11 实测，那条扫遍所有已加载镜像的测试十几次里中一次）。现在包装函数直接返回 `UnsafeRawPointer?`，两边都只是数字。**而目标类那一侧要取类对象自己的地址**，不能按位取 `AnyClass`：对 Objective-C 类，运行时交出来的元类型是包在类外面的一层壳，它的地址不会出现在任何 isa 里——按位取的那一版在 26 上让两个全局一个都找不到（2026-11-11 实测；本地的扫描器测试当时全用 Swift 类，所以全绿也没拦住）。桥接成 `AnyObject` 拿到的才是类对象，这一步在 `findGlobal` 里只做一次，而类是不朽对象，交给 ARC 安全——不朽这一点正是候选不能这么做的原因。拿类这一步走 `dlsym` 取到的 `object_getClass` C 入口，而不是 Swift 导入的那个版本：后者要先把候选变成 Swift 对象引用，而 `takeUnretainedValue()` 返回的是 ARC 管的值，编译器可以对它插 retain，retain 一个不是对象的东西就会去读一个垃圾 isa。槽里的指针没有指针认证签名——反汇编里取它用的是裸 `LDR X0, [X22]`，前后没有任何 `AUT*` 指令。

**扫描不当装 hook 的闸门。** 它在第一次真用到时才跑，找不到不缓存、下次重试。注入可能发生在 Dock 启动后 250 毫秒内（App 每 250 毫秒轮询一次新的 Dock 进程），那时 Dock 还没建好这两个单例，把扫描当闸门会把正常启动判成失败。而且五个用到 `DockBar` 的地方本来就都处理了拿不到的情况并各自降级（Dock 不滑走、玻璃背景不画、厚度取默认值、「点在 Dock 上」判否、刘海按 0 算），所以扫不到并不致命。控制面板显示的可达性由它每次刷新时现场问 payload，答案因此总是当下的。

**扫出多个槽位不算问题，扫出两个不同对象才算。** `DockBar` 与 `DockGlobals` 都是进程单例，Dock 从好几处读同一个全局，多个槽持有的必然是同一个对象，用哪个都一样。真扫出两个不同实例时一个也不用，并留一条日志——与 hook 要么整批装要么一个不装是同一个取向。

**`DockBar` 只能经全局变量拿到。** 27.2 里没有任何导出的路径通向它；`-[DockBar rect]` 和 `-[DockBar setRollTile:]` 在鼠标划过 Dock 时都不会被调用，所以「hook 这两个方法、在调用时记下接收者」的办法拿不到它（原型试过）。`DockGlobals` 同样只能经全局变量拿到。而全局变量本身在二进制里没有符号（Dock 被 strip 过，3116 个符号里只有 2 个数据符号），也没有任何属性链爬得过去——`DockBar` 没有单例访问器，五个事件处理器都不持有它，整个导出面里只有 `Tile` 有 `dock` 属性而 `Tile` 自己就难以随时拿到。所以认它只能靠它持有的对象是什么类。`DockGlobals` 的类名两个都试：26 上是 Objective-C 类 `DockGlobals`，27 改写成了 Swift，运行时名是改编过的 `_TtC8DockCore11DockGlobals`，哪个在这个系统上存在就用哪个。比较一律按类对象，不比类名，因为运行时给 Swift 类的名字是 `DockCore.DockGlobals`，不是查找它用的那个改编名。

**26 与 27 用同一套复刻。** 26 的 Dock 里旧 Launchpad 的类（`Springboard`、`LPSpringboard`、`ECSB*`、`ECPager*`）都还在，但 23 处入口经一个恒返回 1 的函数一律改道到 `-[Spotlight sendLaunchAppsBrowsing]`，和 27 一样，所以拦这一个方法就接管了 Launchpad 键、Dock 上的 Apps 图标、触发角与 Apps 本身。复刻调用的 23 个方法与两个 hook 在 26.0 到 27.2 的每个构建里签名都相同。几处差别：26 的 `-[DockAppEventHandler handleMachMessage:size:]` 在 Exposé 或旧 Springboard 捕获事件时不调 `handleDockBarEvent:type:`（后者在 26 上从不捕获，Mission Control 打开时复刻收不到事件，和 15 一样）；26 的玻璃控制器没有 `updateUsingLayoutConfiguration:environment:`，可选的玻璃背景退回模糊；26 与 27.0 的 Dock 自己接捏合（见已知降级）；26 的壁纸窗口（`Wallpaper-`）还是 Dock 自己画的，和 15 一样，到 27 才归 WindowManager（`Wallpaper`）。所以截壁纸时按属主进程认窗口：WindowManager 的优先，没有就用 Dock 自己的。不按属主名认，因为那是本地化的名字，中文系统上 26 的 Dock 叫「程序坞」。

**事件入口：hook 事件总入口加抢键盘焦点，不全局抢占事件。** 打开时 `CPSStealKeyFocusOnConnection(cid, 1152)`，关闭时归还，事件经 `-[DockAppEventHandler handleDockBarEvent:type:]` 接管——这正是 15 的做法。这个方法的事件参数声明为对象，类型编码是 `@`，装 hook 时的签名核对看不出传的是什么；26.0 到 27.2 传的都是 `CGEvent`，hook 仍先按 Core Foundation 的类型确认再转换（`DockAppEventHandlerHooks.asCoreGraphicsEvent`），哪版 Dock 改传别的对象，事件就原样交还 Dock，而不是每个事件都让 Dock 崩溃。没有走 27 的 Cmd-Tab 切换器那种自建连接加 `CGSSetEventCapture`：一旦失控，整台机器的输入都会被锁住，26 上那次只能重启就是这种情形。也没有改用 `ECModalEventController`：它自建连接时只按 Dock 栏窗口的坐标做命中测试，处理者栈又与堆栈展开、Cmd-Tab 共用，打开 Launchpad 时会互相挤掉。

**判断「点在 Dock 上」只能用 `DockBar` 的 `rect`。** 27.2 的 Dock 窗口几乎铺满屏幕，用窗口范围判断会把所有点击都当成点在 Dock 上。

**payload 里不用 AppKit，也不用 `Bundle.module`。** 27.2 的 Dock 不链接 AppKit，字体一律用 Core Text 建，显示器信息用 CoreGraphics 和 Dock 自己的 `DisplayDescriptor`。SwiftPM 生成的 `Bundle.module` 找不到资源时直接 `fatalError`，在注入的框架里就是让 Dock 崩溃，所以 15.5 的 `LaunchPadLayout.plist` 只放在测试资源里，排除名单与默认首页以 Swift 常量随 payload 发布，由测试逐项核对。界面贴图（`ecsb_*`、`ectl_*`）在运行时从 Dock.app 里读，26 与 27 的 Dock.app 都带着这些文件。

**调 Dock 内部方法一律先校验签名。** 系统框架导出的私有类（IconServices、QuartzCore 等）在 `LaunchpadAwakenerPrivateInterfaces` 的头文件里声明后直接调用，不在运行时核对；Dock 不导出任何类，它的调用与 hook 都经 FrameworkToolbox 的 ObjCRuntimeToolbox，选择子与类型编码一律由 Swift 声明推出、参数类型经编译器检查，代码里没有手写的编码：所有 hook 都是 `@RuntimeClassHook`；类名固定的类写成 `@RuntimeClassProxy` 协议，构造写成 `init?(…)`、类方法写成 `static func`、卸载的回调写成 `@escaping @convention(block)` 参数；经环境对象拿到的 Swift 类（`IconAppearance`、卸载器等）类名随版本变（环境对象在 26.6.2 叫 `Environment`，27.2 叫 `_TtC8DockCore11Environment`），写成 `@RuntimeObjectProxy` 协议，按对象自己的类核对。`DockHostInterface.requiredMethods` 汇总了界面层要调的 23 个 Dock 方法（各 proxy 的 `methodRequirements`，构造方法也在内），任何一个的类型编码与 Dock 不符，就整批不装 hook；`DockSignatureTests` 在开发机上把推出的编码与 27.2 元数据核对。经对象拿到的类在第一次遇到时校验，失败就降级。两个容易错的地方：`EC*` 类的 `scaleFactor` 都是 `float`（编码 `f`），proxy 里写成 `CGFloat` 编码就对不上；头文件里的 ivar 偏移是编译期的值，运行时会滑动，要用 `ivar_getOffset`。

**每页一个 Dock 的 `ECGridLayer`，内容变了就换一个新的。** `ECGridLayer` 只在初始化时问一次条目数，之后没有入口能改；15.5 的 `ECSBGridLayer` 是直接改父类 ivar 来增删图标的。这里选择页内条目一变就重建整页网格，代价可以忽略（一页最多几十个图层）。另外三点：`-[ECGridLayer layout]` 不是 `layoutSublayers`，Core Animation 不会自动调，要宿主调用；数据源被弱引用，由 `SpringboardPageGrid` 持有；`makeLayerForLayer:` 在协议上是可选的，实际必须实现。

**图层类不碰主线程隔离的单例。** Swift 写的 `CALayer` 子类必须实现 `init(layer:)`，Core Animation 做动画时会用它复制出呈现层；这些子类保持不隔离，图标由主线程上的 `SpringboardInterface` 查好再交给图层，图层自己不调用 `@MainActor` 的单例。首次布局一律关掉隐式动画，否则图层会从零尺寸「长」出来。

**自己的库沿用 15 的表与触发器，编辑时改为整组重排。** 导入与追加靠 15 的触发器维护 `ordering`；拖动类的编辑则先关掉触发器（`dbinfo` 的 `ignore_items_update_triggers` 置 1），把涉及的父项的子项按新顺序整组写回、编号从 1 开始，再打开触发器。被移动的项在同一个事务里先挂到父项 -1 上，否则之后再读兄弟列表时它还会出现在原处。编辑后照 15 收拾：一页超过容量就把末尾几项挤到下一页开头，空的文件夹页、文件夹和页面删除。App 移出文件夹后，文件夹只要还有东西就留着，只剩一个 App 也不解散：15 只在文件夹空了时才删它（`-[ECSBGroup canBeRemoved]` 15.5 `0x1000A1DA0`、删 App 时的 `-[Springboard _removeAllRemovedItems]` `0x100094CFC`）。复刻起初照逆向笔记的旧说法写成「只剩一个就解散」，2026-11-22 复核反汇编、又在 15.5 虚拟机里把「效率」文件夹两个 App 中的一个拖出来核实（文件夹留下、库里剩一个 App）后改正。唯一的例外是刚建好的新文件夹（停 1 秒弹开的，或快速松手后自动弹开的）：15 允许新文件夹带着被拖项共两项时解散，所以把其中一个拖出就解散成剩下那个。快速松手建的那个已经写进库，松手时界面把落点编辑包进 `.dissolvingFolder(of:after:)`，库在同一个事务里先做落点编辑、再解散原文件夹；编辑各自开 Task 交给库，先后没有保证，所以不能拆成两条。

**布局里的一个 App 条目只代表它书签指向的那一份 App。** 书签还能找到、那份 App 的 bundle ID 也没变，条目就留着，装在搜索目录以外的也一样。书签找不到（书签会跟着 App 进废纸篓，指到废纸篓里的也算找不到），或那份 App 已被换成别的 bundle ID（Setapp 版、自编的分支原地顶替了直装版），条目就删掉；两个条目指向同一份 App 时，后一个也删掉。只有没存书签的条目才按 bundle ID 认：搜索目录或 LaunchServices 里任何一份还没被别的条目占着的副本都算它的。搜索目录里没有条目指着的副本一律当新 App 加进来，所以装了几个版本的 Xcode、IDA 各有各的图标、各开各的，与 15 一样。

原来的规则是「搜索目录里没找到、书签解析不到、LaunchServices 也不认识」三者都成立才删，结果出了两种重复：App 原地换了 bundle ID 后，旧条目的书签还指向同一个文件，一直被当成还装着，新 ID 又被当成新 App 加了一遍；删掉的旧版 Xcode 因为系统里还有同 ID 的别的 Xcode，也一直留着。另外，读 bundle ID 不能用 `Bundle(url:)`：它在进程里按路径缓存第一次读到的 Info.plist，Dock 一跑好几天，原地替换的 App 会一直读成旧 ID，所以发现与对账都改用 `CFBundleCopyInfoDictionaryForURL` 每次从磁盘读。

**替换途中的对账不挪动 App。** Finder 替换 App 是先删旧的、再拷新的，几秒到几分钟里应用目录不断报告变化，对账会撞上中间状态。书签指向的东西读不出 bundle ID（拷了一半，或删了一半）时，条目原样留着，等它拷完或删完再说；书签什么也找不到时，条目先留 10 秒（`missingApplicationGracePeriod`），到时自己再对账一次，那份 App 还没回来才删。新 App 拷完后，旧条目的书签按原路径找到它，条目就留在原位。旧版被挪进废纸篓、不是删掉时也一样：书签认的是原路径上的新 App。只有 Dock 启动时那次对账不等，找不到就删。目录有变化后要安静 3 秒才对账，比目录监视在持续变化时每 2 秒回报一次的间隔长，免得在两次回报之间对账。以前只等 1 秒、找不到就当场删：被替换的 App 先被删掉，拷完后又被当成新装的 App 加到最后一页末尾。代价是一个一直读不出 bundle ID 的残缺 bundle 会让它的条目一直留着。

唯一的例外是「打开 Launchpad 或 Apps 的启动器」——27 的 `Apps.app` 与独立版 Launchpad（bundle ID 以 `com.MxIris.LaunchpadAwakener.Launchpad` 开头），它们装着也照样从布局里拿掉（`ApplicationExclusionList.isLaunchpadLauncher`）：独立版装进 `/Applications` 时曾被当作新 App 加进注入版的布局。排除名单的其余部分只挡新加入，不拿掉已在布局里的：15 的规则会把名字带 Uninstall 的 App 排除在外，可已经在布局里的（测试机上的 App Cleaner & Uninstaller）照样留着，与此前的行为一致。

**图标与 Dock 栏同一套样式。** 描述符复制自 `DockBar.environment.iconAppearanceMonitor.appearance.mitigatedIconDescription`，再经 IconServices 的 `-[ISIcon initWithURL:]` 取图（IconServices 导出这些类，在 `LaunchpadAwakenerPrivateInterfaces` 里声明后直接调用）；Dock 自己走的 `_LSBindingCreateWithURL` 是没有任何声明可依的 C 函数，所以没用。图标在后台队列渲染，布局一加载就全部预取（MacBook 上 149 个约 2 秒，之后命中 IconServices 的缓存只要几十毫秒）。

`IconAppearance` 有两个描述符（`IconAppearance_UpdateIconDescriptors_impl`，27.2 `0x10016A9AC`，26.6.2 `0x1002664D8`），用错了透明样式就画坏，所以单独说一下：

- Dock 栏的格子用 `iconDescription`。透明与着色样式（`IconStyle` 2–5）下它设了 `background = 1`，IconServices 因此给出一张只能叠在系统玻璃上的图，靠 `kCAFilterClearIconBlendMode`（27）或 Screen（26）和格子在图下面画的玻璃混合，单独画出来是黑底、红色图案、一圈蓝边。
- 堆栈与文件夹格子这些图下面没有玻璃的地方，Dock 用 `mitigatedIconDescription`：从不设 `background`，`appearanceVariant` 按样式 0–5 取 0、0、3、3、2、2，图像层也不加任何滤镜（27.2 `-[DOCKFolderTile iconChanged]` `0x1000A4268`、`ECSizedIconImageCacheRenderObject` 经 `0x10003DFC8`）。IconServices 给出的是自成一体的图。
- Launchpad 的图标下面同样没有玻璃，所以照后者：App 图标、文件夹缩略图、日历与时钟的实时图标都用 mitigated 描述符，图像层在任何样式下都不设 `compositingFilter`。独立版自己按同一张表建描述符（见[独立版实现说明](StandaloneLaunchpad.md)）。Dock 栏的 Apps 格子仍是 Dock 自己的格子，替换给它的图照旧用 `iconDescription`（见 [Dock 的 Apps 图标](DockAppsIcon.md)）。
- 角标与秒针要的 tint 从 `iconDescription` 读：Dock 只在着色样式下给它设 tint，而 mitigated 描述符在别的样式下也带着 tint（强调色不是多色时）。
- 缓存按样式与 tint 分：着色样式下 IconServices 按 tint 出图（variant 2），换了着色颜色要重画，不只是换了样式编号才重画。

逆向细节在 `/Volumes/RE/Dock/27.2/Notes/ClearIconStyle.md`。`mitigatedIconDescription` 和 `iconDescription` 一样经 `@RuntimeObjectProxy` 按对象自己的类核对（编码 `@16@0:8`），对不上时整个图标样式退回默认，不会退回到会画坏的那一个。

**给 Dock 留的高度照 15 从格子大小算，不量 27 的 Dock 栏。** 15 留 `ceilf(tileSize + distanceTop + distanceBottom)`：格子是设定的图标大小加两侧各一个内边距，上下留白按格子大小查一张表（15.5 `0x1000DBB44`），默认大小下是 68 + 1 + 10 = 79 点，与 15.5 虚拟机里量出的网格吻合。27.2 算格子的方法没变（`0x10001149C`），只是玻璃 Dock 换了一张表（`0x100078598`）：格子上方留 5 到 6 点（15 是 0 到 2），整条栏默认 94 点高。最初按栏高留位置，又误以为 15 只留约 59 点（逆向笔记把格子当成了 48 点），结果在 1487×936、1512×982 这类屏幕上图标比 15 小一档。现在经 `-[DockBar desiredTileSize]` 与 `tileSize` 读格子大小，套 15.5 的表算（`SpringboardMetrics.dockThickness(desiredTileSize:tileSize:)`）；Dock 放不下、格子被缩小时，留白按缩小后的格子查表，与 15 相同。代价是界面比 15 更贴近 Dock：27 的栏比 15 高出的约 15 点不再另外留出。

**文件夹照 15 用图层画，缩略图交给 Dock 的 `ECImageGridLayer`。** 15.5 根本不引用 Dock.app 里的 `ecsb_group`、`ecsb_arrow_*` 等贴图（10.7–10.9 时代的遗留），文件夹图标是半透明浅色方圆加 3×3 缩略图。`ECImageGridLayer` 与 `ECGridLayer` 不同，`layerSourceInvalidated:` 之后会重新问条目数，所以换内容不必重建；它不保证子图层顺序，取缩略图时按位置排序。

**选中项跟着前面的那组页面走。** 方向键、Return、Command-方向键作用于前面的页面：开着文件夹时是文件夹的，否则是主页的，规则照 15 的 `-[ECSBGroupPager navigate:withEvent:]` 与主页相同（`SpringboardKeyCommand`）。用键盘打开的文件夹（Return 或 Command-↓）在打开动画结束后选中第一项，点开的不选；文件夹关上后主页没有选中项，只有 Command-↑ 关上的会选中这个文件夹。选中的图层单独记着，翻页后旧页上的高亮会被清掉，此前翻回去还能看到残留的高亮。

**新装 App 的蓝点照 15 存在库里，标记与清除的时机按 27 能拿到的信号近似。** 15 的蓝点就是 `items.flags` 的 0x400 位：App Store 下载完成时置位，Dock 听到这个 App 启动时清除，跨重启保留，从 15 导入的库里也带着。27.2 的 Dock 只在 Swift 内部处理 App Store 下载完成，没有可替换的入口，所以复刻在对账时给带购买收据（`Contents/_MASReceipt/receipt`）的新 App 置位，首次建库不置位；从 Launchpad 启动时清除，每次打开前再看一眼带蓝点的 App：Spotlight 记的最近使用时间晚于这份拷贝放进来的时间，就算启动过，清掉（`RecentlyAddedApplications`）。没有 hook Dock 的 `handleApplicationLaunchNotification:time:data:asn:`：它的数据内容没逆向，而且每个 App 启动都会经过它。圆点照 15 的 `ECFlagLayer`（9 点圆、`GenericRGB(0, 122/255, 1)`）挂在标题图层上，随标题一起移动和淡入淡出；放不下时标题缩短、右移半个标记宽并左对齐，规则照 15。

**删除 App 用 Dock 自己的卸载器，确认由文本输入辅助进程弹真的 `NSPopover`。** 15 在抖动模式里给卸载器认可的 App（App Store 的、网页 App、快捷指令、带包装容器的）显示关闭按钮，按下后由 `com.apple.dock.ecap` 服务弹一个 `NSPopover` 确认，确认后经 `DockCore.SystemApplicationUninstaller` 交给 `uninstalld` 删除。卸载器判断能不能删，第一条只看 `Contents/_MASReceipt/receipt` 在不在，不读内容（15.5 `+[UNUninstallRequest uninstallablityOfFileAtURL:]`），所以对照用的 15.5 虚拟机里放一个带空收据的 App 就能看到原版的删除（见项目 `CLAUDE.md`）。27.2 的 Dock.app 里已经没有 ecap 服务，卸载器却还在（`DockBar.environment.applicationUninstaller`，Objective-C 可调，只是 Dock 自己不再调用）。复刻的关闭按钮照 15 用 Dock.app 的 `ecsb_closebox` 贴图，按下换 `ecsb_closebox_pressed`；能不能删在开始抖动时问卸载器（`uninstallabilityOfFileAtURL:` 为 1），每次打开问一遍。确认照 ecap 的做法，由下文的文本输入辅助进程弹出（逆向见 `/Volumes/RE/Dock/15.5/Notes/LaunchpadFoldersAndDragging.md` 第 6.3 节）：

- **上屏**：15 的气泡是 ecap 进程里一扇直接上屏的真窗口，不经 `CALayerHost`。辅助进程照做：把一扇 16×16 的透明锚点窗口挪到图标中心，以中心 20×20 的矩形、下边弹出 popover，再把 popover 窗口抬到层级 106，盖在 Launchpad（27）与 Dock（29）之上。锚点窗口不接点按，层级同样是 106，AppKit 把 popover 挂在它上面时也不会被压到 Launchpad 下面。锚点必须是 nonactivating panel：弹出时 popover 窗口照抄锚点窗口的这一项（26.6 `-[NSPopover showRelativeToRect:ofView:preferredEdge:]`），而在辅助进程这种不是活跃 App 的进程里，只有 nonactivating 窗口能成为 key；只有 key 窗口才把「删除」画成默认按钮。最初用普通的无边框窗口当锚点，「删除」就和「取消」一个样子。15 的锚点 mini view 窗口同样自称 nonactivating（逆向笔记见 `/Volumes/DyldSharedCaches/macOS/26.6/AppKit/Notes/DefaultButtonAndPopoverKey.md`）。
- **内容**照 ecap 的 nib：宽 400，图标 64 点在左上 (10, 10)，问句 13 点、最宽 304，右下是取消与删除，删除是默认按钮。高度随系统按钮而定，不低于 84。外观跟随系统，所以是 26/27 的玻璃样式，不是 15 的。图标由 payload 编成 PNG 发过去，与 15 相同；解不开时用 App 自己的图标。
- **按键与点按**：点按钮由窗口服务器直接送到辅助进程，它只回报按了哪个，自己不关。弹出后把 popover 窗口设成 key：AppKit 经辅助进程覆写的 `_stealKeyFocusWithOptions:` 认为拿到了焦点，系统键盘焦点仍在 Dock。普通按钮第一下点按就生效（`acceptsFirstMouse` 为 YES），不要给按钮设 `hasDestructiveAction`，那会吞掉第一下。键盘不转发：Return、Enter 删除，Esc 与 Command-句号取消，都由 Dock 判断。背景不变暗，点气泡以外被吞掉、没反应。
- **关闭**总由 Dock 发起：按钮、按键，或 Launchpad 开始收起（按取消处理，与 15 相同）。关闭后若辅助进程正托管着搜索框，把 key 窗口交还给那扇窗口，转发来的键才不落空。15 等服务关好才删；复刻关闭请求一发出就开始删除动画，气泡同时淡出。
- **辅助进程不在时**：连不上或弹不出，退回界面层自己画的气泡（`SpringboardDeletionPanel`，照 ecap 的尺寸画的平面近似）；气泡显示中辅助进程退出，按取消处理。一次只问一个 App，与 15 相同。
- **辅助进程 2 秒不回话也退回自己画的**（`TextInputHelperClient` 的 `presentationDeadline`）。等回话期间界面吞掉所有点按，不设时限，等不到就成了卡死、只能点 Dock 收起。等不到的情形真出现过：launchd 起不来辅助进程，却还留着它的 Mach 服务，请求就排在服务的队列里，既没人回，也不报错。那次是 launchd 里的任务挂着一条已经不在的登录项记录（`launchctl print` 里的 `BTM uuid` 在 `sfltool dumpbtm` 里查不到），每 10 秒拉起一次、每次 `EX_CONFIG` 失败，持续了一天，注销重新登录才能重建。超时后 payload 按辅助进程走了处理，放掉这个 session：之后才起来的辅助进程就算弹出了气泡，也会因为 Dock 走了而马上关掉；下一次请求再建新的 session，launchd 随之再试着拉起它。搜索框与改名框等不到回话时本来就在本地编辑，不吞点按，所以没设时限。
- **辅助进程的登录项与 launchd 任务会对不上，而 `SMAppService` 照样报「已启用」。** 见过三种坏法：
  - Ultra（2026-11-14 起）：任务挂着已经不在的登录项记录，起不来，Mach 服务却还在，请求石沉大海。出事前正式版 1.0（`/Applications`）与开发构建（同一个 bundle ID）轮流打开过。
  - 测试 MacBook（至少从 2026-11-13 起）：登录项记着「已启用」，launchd 里却没有这个任务，连接在查找服务时就失败，删除确认当场退回自己画的，输入法不可用。
  - 探针里（下文）：系统接口报「找不到」，注册与注销都报签名错误 `-67023`（资源目录或签名被改动过），旧任务还在照常拉起旧的辅助进程。
  为找触发条件，在测试 MacBook 上用一个独立 bundle ID 的探针（两份同 ID 的小 App，各带一个 LaunchAgent）照 Ultra 的顺序轮流打开：开发版注册、正式版注册、开发版再打开并结束它正在跑的辅助进程、等 launchd 重新拉起。只轮流打开、只把正式版改用 Developer ID 签、只把开发版副本原地换成重新编译的版本，都不坏；后两样同时出现的两次里坏了一次（第三种坏法），所以更像时机上的竞争，没能定下触发条件。第二种坏法在探针里重现过，先 `unregister()` 再 `register()` 就恢复。第一种后来在测试 MacBook 上用真 App 稳定重现了（2026-11-15）：登录项记录按 LaunchAgent 的标签记、不按 App 记，两份 App（哪怕 bundle ID 不同）注册同一个标签，就共用一条记录，launchd 从最先注册的那份里拉起辅助进程（改名前的开发版 `LaunchpadAwakener.app` 还在时，新的 `LaunchpadAwakenerDebug.app` 拉起的是旧 App 里的辅助进程）；把那份 App 删掉，任务立刻变成 `spawn scheduled`、`last exit code = 78: EX_CONFIG`，与 Ultra 上的一模一样。这时从留下的那份 App 先 `unregister()` 再 `register()`，launchd 会重新提交任务（`Submit job succeeded`），挂的却还是原来那条记录，照样起不来。Ultra 上多半也是这样：同一个开发构建有过不止一份（Xcode 自己的产物目录、`RunScript.sh` 的产物目录），先注册的那份后来没了。注销重新登录能不能让登录项记录改指留下的那份，还没验证。开发构建因此改了名字与 bundle ID（`LaunchpadAwakenerDebug.app`，`com.MxIris.LaunchpadAwakener.debug`），不再和装着的正式版共用一份登录项记录。App 启动时还会确认 launchd 拉得起辅助进程，拉不起来就重新注册（见 [控制面板的实现说明](ControlPanel.md)「启动时确认 launchd 拉得起辅助进程」）。查法：`launchctl print gui/<uid>/<label>` 看任务的 `state`、`BTM uuid`、`runs` 与 `last exit code`，`sfltool dumpbtm` 看登录项记录（经 ssh 在 MacBook 上跑要管理员授权，跑不了）。

文案 27 的 Dock.app 里没有了，取自 15.5 Dock.app 的各语言 `Localizable.strings`（`SpringboardDeletionStrings`），两种气泡共用。确认后照 15 用 0.5 秒把图标缩到一成并淡出，同时就调卸载器（15 的 `-[Springboard _uninstallRunnable:]` 15.5 `0x1000976A8` 把项挪进隐藏页、同时发出卸载请求）；图标一消失，本页就在 0.25 秒内补上空位（后面的页不前移），不等卸载的结果（15 的动画完成回调 `sub_1000F5C68` 一移走图层就重新排版）。卸载成功后库删掉这个 App，成功先于动画结束到达时等动画放完再删；失败时图标在原处恢复，已经合拢的空位重新让开（15 是放到下一个空位）。复刻起初是放完动画才调卸载器、成功后才补位，正在运行的 App 要先退出时，空格会留好几秒。卸载是永久删除，不进废纸篓，连同偏好设置与容器一起删，正在运行的会先被要求退出、再被强制结束，与 15 相同。

**拖动时自己摆放图标，不经 `ECGridLayer` 布局。** `ECGridLayer` 的布局在内部关掉隐式动画，借它没法做出 15 那种 0.4 秒的让位动画；拖动期间按「排列」（当前页的条目按新顺序排好、被拖的那个占一格）逐个设图标的 frame。被拖的图层离开网格挂到容器最上层跟手。松手时一次性写库，库发布的新布局再重建页面；拖动或文件夹开合期间到达的新布局先存着，动作结束后才换上（`replaceLayout` / `applyPendingLayoutIfIdle`）。

**拖搜索结果，就是从它真正所在的地方拖。** 15 在搜索结果上一开始拖就退出搜索（`-[ECSBDragCapture _cancelFiltering]` 及其两个完成回调）：结果层 0.25 秒淡出，搜索框清空、回到搜索前的那页，被拖的 App 挪到这页末尾，页面再淡入；期间图标照常跟手，别的都不响应，松手与 Esc 等页面进来后才处理；页面回来后 15 不立刻让位，等下一次移动，复刻同普通拖动一样等指针慢下来才让位。复刻照这个顺序做。拖动的来源记的是 App 在布局里的真实位置（`SpringboardDragging.location(of:in:)`）：在某页上就当作从那页拖起，在文件夹里就当作从那个文件夹拖出，所以松手时写的是「移到这里」或「移出文件夹」，Esc 时滑回那页或滑进那个文件夹的图标。这个 App 自己在各页上的图标先拿掉，由被拖的图标代表它，接到页末时页满了就占最后一格（那格原来的图标松手时挤到下一页，与拖出文件夹、拖到边缘翻页相同）。它所在的文件夹在松手前照旧显示它；悬停弹开这个文件夹时，面板里它自己的图标同样拿掉。Esc 时若来源文件夹正开着，面板按库里的文件夹重建、图标滑回原格；开着的是别的文件夹，就先关掉它，再滑进来源文件夹的图标。

**建文件夹先在界面上做出来，库稍后跟上。** 15 的三条路径都照逐帧时序复刻（RE 笔记 4.11）：快速松在 App 上，目标的格子当场换成文件夹图标，两张图片先后缩进缩略图，0.75 秒后自动弹开；停住 1 秒，弹开一个只有目标的文件夹，被拖的图标在面板里继续摆放；快速松在文件夹上，图片缩进缩略图、文件夹不打开。界面上的文件夹在库写好之前没有真实的标识符，用一个负数标识符的「未存的文件夹」代替；库发布的新布局到达时，再按第一个 App 找到真正的文件夹接上（`storedFolder(for:in:)`）。停住 1 秒弹开的那个文件夹在松手前根本不写库：在面板里松手时写一次建文件夹（顺序按面板），拖回面板外就在界面上解散，库里什么也没发生过。

**悬停只在碰到图标的那一下判定，之后每次移动照常判断让位。** 15 每次评估拖动位置时（`-[ECSBDragCapture _dragStateForEvent:itemFrame:]`，15.5 `0x1000B50B0`，汇编核对）：先按不带迟滞的命中找出图标中心所在的格子；还没悬停、那格是另一个图标、中心落在它的图片里，就进入悬停（`ECSBOpenGroupDragState`），这一次就到此为止；已经在悬停，移到别的格子就取消悬停，留在悬停目标那一格（在不在图片上都算）就保持。不论哪种，接着都按带迟滞的命中找新位置，离开原位超过一整格就让位（`ECSBMoveItemDragState`），让位会替换掉悬停。所以拖着图标向右挪过相邻的图标，越过它的中线它就让开；隔着几格的目标，悬停之后下一次移动就让位；要建文件夹得停在目标上不动（或在它靠近原位的那半边），等 1 秒或在那之前松手。复刻最初照逆向笔记 4.3 的旧描述写成「中心在目标图片里就一直悬停、不判断让位」，结果非得把图标拖出相邻图标的整张图片、落到它另一侧的空隙里才让开，用户对照 15 指出不如原版灵活；笔记已补正。复刻在一处故意不同：拖回自己原来的格子就取消悬停。15 在那里仍保持悬停，松手会和指针早已离开的那个图标建成文件夹。

**悬停在文件夹上，方块带动画放大；悬停在 App 上，方块一下子出现。** 文件夹当目标时，15 用的是文件夹自己那块方块，开着动画把 transform 放大到 1.1（默认 0.25 秒），离开时同样带动画缩回原大（`-[ECSBGroupItemLayer setHighlighted:]` 15.5 `0x1000771C4`）。复刻的方块保持外壳的大小与圆角，只放大 transform，倍数是 1.1 × 图标宽 ÷ 外壳宽：放大后和整个图标的 1.1 倍一样大（104 pt 图标的外壳 84，放到约 114），圆角随缩放同比例变大，形状和外壳一致，0.25 秒里一次平滑长到。照反汇编字面读，`setHighlighted:` 在放大之前还关着动画把方块的 frame 设成整个图标、圆角不变，于是方块先一下子跳到图标大小、再放大，而且偏方。复刻先照字面做，用户对照 15.5 指出偏方；改成外壳只放大 1.1 倍后，用户又指出比原版小，原版是字面读法的大小、外壳的圆角比例。所以以实机观察为准：大小照字面，形状照外壳。原版的圆角为什么没有变方，没有核实。App 当目标时，背后的方块与变暗层每次新建（`-[ECSBItemLayer setHighlighted:]` `0x1000608F8`），Core Animation 不给没提交过的图层做隐式动画，所以一下子出现、一下子拿走。两种目标的标题都是 0.25 秒淡出、淡入（drag state 开着动画设它的 opacity）。复刻起初把这些都放在关掉动画的事务里，用户对照 15 指出文件夹的放大太生硬，2026-11-22 改正。方块在 1.1 的缩放下一律按 bounds 与 position 设大小：原先在缩放还没撤的时候设 `frame`，Core Animation 按缩放后的尺寸反推大小，离开悬停后文件夹的方块会小一圈，直到下一次排版。

**速度门槛只推迟「进入新状态」，取消随时生效。** 速度门槛（每次移动的点数除以 `CGEventGetTimestamp` 的差再乘 10⁷，不小于 0.75 就算快）两边用的是同一个时间戳、同一个门槛；正常拖动几乎都算快。15 每次移动都照常求一遍状态（`-[ECSBDragCapture leftMouseDragged:in:]` 15.5 `0x1000B6058`），求的过程中该取消的当场取消——离开悬停的那一格就取消悬停（连同它 1 秒后弹开文件夹的计时），回到网格里就取消待翻页——只有求出的新状态（悬停、让位、翻页、离开文件夹）在指针快的时候等它停下 150 毫秒再执行。复刻起初把整次判断都推迟，悬停后快速移开，1 秒一到仍会弹开文件夹或把目标变成新文件夹；在边缘停一下再移回网格，照样会翻页。现在 `evaluateDrag(appliesNewState:)` 分两层：每次移动都做取消，`appliesNewState` 为假时不进入新状态。

**边缘等翻页时仍会让位，最后一页往右先挪到页末。** 15 在边缘的翻页计时开始后，下一次移动照常命中找新位置：它的命中把列号、行号转成无符号整数、不夹上限，网格左侧算第 0 列，右侧溢到下一行（`SpringboardDragging.itemIndex` 照此不再把列夹到最后一列）；找到的位置让位后替换掉翻页，计时作废，再下一次移动重新计时。在最后一页往右，第一次翻页（0.7 秒）向翻页器要一页不存在的页，被忽略，图标只挪到本页末尾；之后每 0.75 秒的重复翻页才在本页还有别的图标时新建一页（`ChangePageDragState_timerTick_700ms_750ms` 15.5 `0x10004FDAC`），文件夹里同样能这样加页（`-[ECSBGroup addPageForPager:]` `0x1000A31CC`，库里写 `.moveToNewFolderPage`），还没存进库的新文件夹不翻页。复刻起初第一次就建页，文件夹里建不了。

**Esc 的去处看拖动有没有动过。** 从文件夹里拖起、文件夹还开着时，只要还没让过位（15 的栈顶仍是起始状态，`0x10010D9CC`），Esc 让图标滑回面板里的原格；一旦动过，15 就把目标定成主页上的文件夹图标、关上文件夹（`-[ECSBMoveItemDragState cancelDrag:]` `0x1000DCAD4`）。复刻按 `hasRearranged` 选路线（`SpringboardDragging.cancelRoute`）。

**主页的空位跟着文件夹走。** 拖进文件夹（弹开的或快速松手后自动弹开的）时，被拖图标在主页上留下的空位不立刻合拢，而是保留到文件夹关上后 250 毫秒，这期间主页不按新布局重建（`mainPagePlaceholder`）。从文件夹里拖出时同样等面板关上 250 毫秒，主页才让位；文件夹拖空了此时消失，刚建好的新文件夹只剩一个 App 时解散成那个 App，别的文件夹留着。文件夹在抖动时，拖出的同时主页接着抖：15 关闭文件夹前读下它的抖动状态，再交给主页（`-[ECSBCloseGroupDragState beginTransition]` 15.5 `0x10011FE08`）。

**打开的文件夹是另一个翻页器。** 15 的 `ECSBGroupLayer` 本身就是 `ECPagerLayer`，所以主界面与文件夹共用 `SpringboardPagedGrids`（滚动层、页码、跟手、回弹、滚轮停顿）。面板只是一层白色 97%、不透明度一半的圆角矩形，不模糊身后：15 虽然建了 `CABackdropLayer` 并给了模糊 30、饱和度 1.8，但设在 `backgroundFilters` 上，backdrop 并不执行。macOS 15.5 虚拟机里打开文件夹时，正在淡出的主网格透过面板清晰可见，只被白色冲淡；同一台虚拟机里程序坞的 backdrop 照常模糊，可见不是虚拟机做不了模糊。面板看起来像毛玻璃，靠的是身后本来就模糊的壁纸背景。开合动画里动的是面板的形状，承载内容的容器始终铺满，靠遮罩裁出面板。开合时照 15 只动格子里的图片与标题：打开前把第一页每张图片缩到文件夹图标对应的缩略图上、标题放到图片下方并隐藏，页面随一个缩到文件夹单元格上的容器平移；打开时这些都在同一个事务里用隐式动画回到原位，与面板保持同一节奏。关闭反过来，且始终收第一页。三处容易做错：不能缩放整个格子（标题会跟着缩小）；不能用显式的线性动画（与面板的默认缓动不同步）；Dock 的 `ECGridLayer` 默认裁剪格子，要照 15 的 `ECSBGridLayer` 关掉，否则缩略图上的图片会被页面边缘裁掉。动画期间格子的图片与标题暂停排版（`isPictureAndTitleLayoutSuspended`，相当于 15 的 `disableLayout`），否则动画开始前的一次排版会把它们放回原位。这些动作都在 macOS 15.5 虚拟机里和真机录屏逐帧对照过。

**开着「玻璃」时，15 的通栏面板是玻璃。** 面板选型只看 `.iOSFolders`，材质只看 `.glass`（`SpringboardInterface.makeFolderPanel` 传 `usesGlass`），所以 iOS 文件夹关、玻璃开时，15 的面板把白色换成[自搭玻璃](../Glossary.md#self-built-glass自搭玻璃)，开合与别的一切照旧：

- **图层**：`SpringboardFolderPanel.glassLayer` 是一个和 `folderLayer` 一样大的 `SpringboardGlassLayer`，用 iOS 面板的背板组（`SpringboardIOSFolderPanel.glassGroupName`），明暗每次打开读系统的。它在 `folderLayer` 里、被遮罩的容器（`maskContainerLayer`）之下，不放进遮罩：玻璃的外缘与高光越过形状，放进去会被 `maskLayer` 剪掉，这一点与 iOS 面板相同。白色的 `tintLayer` 这时不加进容器；玻璃关时没有 `glassLayer`，白色照旧。
- **跟着面板的事务动**：凡是设遮罩形状的地方（建面板、打开的起止、合上）都经 `setPanelShape(frame:cornerRadius:)`，在同一个事务里同时设白色或遮罩的 frame 与圆角、玻璃的 `shapeFrame` 与 `shapeCornerRadius`。玻璃的背板、距离场、元素与随尺寸变的滤镜输入都按这个事务的 0.25 秒默认缓动做隐式动画，所以形状从底板长到面板、再缩回底板，每一刻都与遮罩重合；打开途中合上时，隐式动画从屏幕上的当前值出发，玻璃与遮罩一起原路收回。
- **背后是什么**：面板打开时主页已淡到 0，玻璃折射的是整屏背景（模糊壁纸或 Dock 的玻璃）；关着的文件夹底板在玻璃开时也是玻璃，打开时被面板盖住并隐藏，与 iOS 面板一样。减少动态效果时整块 `folderLayer` 淡出，它关着成组不透明度，玻璃各层各自变淡，不离屏绘制。
- **测试**：`SpringboardFolderAnimationTests` 在离屏渲染、时间停住手动拨的图层树上核对：玻璃开时建出玻璃、白色不加，恢复到开着的文件夹时形状就在面板上；玻璃关时（不论另外几项）仍是白色；玻璃在遮罩之外、在被遮罩的页之下；打开第 0、0.05、0.12、0.2 秒玻璃的形状都与遮罩的呈现矩形重合，在底板与面板之间；打开第 80 毫秒合上，玻璃不跳、0.1 秒后仍与遮罩重合并在缩小。

**点文件夹外面，松开时才关；打开途中也能关上。** 文件夹开着（包括正在打开）时，15 主页那一层先接走面板以外的按下（`-[ECSBLayer leftMouseDown:]` 15.5 `0x100081FB4`），到松开时才关文件夹（`leftMouseUp:` `0x10008217C`），中间怎么拖都不管；只有主网格缩到 0.95 后露出的屏幕最边缘，才落到 `-[Springboard leftMouseDown:]`（`0x10009216C`）一按就关，复刻没有区分这一圈。`-[ECSBPager hideGroup]`（`0x100058350`）只拦已经在关的那一次，不管是否还在打开，所以打开的 0.25 秒里松开在面板外的按下或按 Esc（`-[Springboard performCancel]` `0x1000985E8`），文件夹立刻开始关闭；打开途中按在被遮住的主页图标图片上则被吞掉（`-[ECSBEventHandler leftMouseDown:inLayer:ofPage:]` `0x10006E7EC`）。关闭用的是同样的隐式动画，Core Animation 的隐式动画从屏幕上的当前值出发，所以画面从打开到一半的地方原路收回。复刻照做（`isOpeningFolder`，指针跟踪 `.outsideFolder` 在松开时 `closeFolder()`），其余输入照旧等动画结束。复刻起初在按下时就关，2026-11-22 先加上的「打开途中可以关」一度也是按下就关，当天复核后都改为松开时关。被打断的打开不能再收尾：关闭替换掉打开的动画，打开那个事务的完成回调随即触发，要是照常执行，页码会在关闭途中淡入，图片与标题恢复排版、跳回格子，`isAnimatingFolder` 也会被提前清掉。所以面板一开始关闭就记下 `isClosing`，打开的完成回调见到它就只报「没打开完」，界面层也不再执行等着打开完成的事（键盘打开后选中第一个、换上搁置的新布局）。

**拖到 Dock 上：往 Dock 自己的事件队列里排事件，不经 CoreDrag。** 15 的 Launchpad 在指针进入 Dock 栏（`-[DockBar inBarRect]`）时把被拖图标的不透明度减半，为 App 建一个 CoreDrag（拖动内容是 App 的文件 URL），喂给 Dock 的拖放跟踪（`-[DockBar injectIntoCoreDragTrackingProcWithMessage:window:refCon:theDrag:]`），Dock 照常让出[间隙](../Glossary.md#dock-gap间隙)；在 Dock 上松手，Dock 收下这个 App，Launchpad 按「取消、不滑回」把图标直接放回原格；松在废纸篓上则对可删的 App 弹删除确认（15.5 逆向笔记 4.9、4.9.1）。26 与 27 上照搬不了：inject 方法的签名里含 HIServices 的整个 `OpaqueCoreDrag` 结构，26.6.2 与 27.2 不同，同一个声明过不了两版的签名核对；27.2 上「在内移动」的消息还会把 Dock 的全局指针卡在 (-1,-1)。逆向确认间隙与放下本来就是 Dock 事件队列里的事件，由动画线程每帧处理，所以复刻直接排这些事件（`DockDropTarget`；逆向见 `/Volumes/RE/Dock/27.2/Notes/DragToDock.md` 与 `/Volumes/RE/Dock/26.6.2/Notes/DragToDock.md`）：

- **进入**：把 `DragController` 的拖动内容标成 6（2 = 文件 URL，4 = App），在 `accessingLockedEventQueue:` 里排 DragEnter。此后 Dock 的动画线程每帧按真实指针摆放间隙；拖 App 时只在 App 区让出间隙，访达之前、文稿区与废纸篓上都不让。
- **移动**：只唤醒动画线程（`wakeup`，外加 `updateLastMouseEventTimestampToNow` 保持每秒 60 帧）。线程等不到自己的事件就会睡下，而 Launchpad 开着时指针的事件都归复刻。
- **松手**：先 `setFDragging:NO` 停住间隙，再确认间隙真的在。`dummyTileInDock` 会误报：指针直接落到某个图标正中时它为真，Dock 却没有让出间隙，这时放下，App 会被插到 App 区末尾。所以按占位图标（`dummyTile`）自己的位置，在 Dock 主锁内调 `findTileAtLocation:checkExactBounds:NO shouldLock:YES`，找到的必须正是它；这是唯一一个带锁读 Dock 图标列表的入口，跨了一帧就再查一次。不按松手点查：间隙落后于指针、刚张开时还在变宽，指针常在相邻的图标上。确认后用 `+[DOCKFileTileFactory tileForDock:url:bookmark:nil]` 建图标、排 DragDrop。已在 Dock 里的 App 按书签认出，原图标挪进间隙；只因运行而出现的图标转成常驻。保存是 Dock 自己的 `makeDirty`：四秒后才写 `persistent-apps`，这期间 Dock 被杀，这次添加就丢了，与 Dock 收下 Finder 的拖放相同。
- **废纸篓**：松手点在 `[[DockBar trashTile] axFrame]` 里就不排放下（Dock 收下落在废纸篓上的 App 会把它移进废纸篓），可删的 App 弹复刻自己的删除确认。
- **退出**：离开栏、松手之后、Esc、Launchpad 收起、界面拆除，每次拖动只收尾一次：排 DragLeave（不论指针在哪都会合上间隙；DragEnter 还没处理时它直接撤掉那个 DragEnter），再把内容标志清零。漏了前者，Dock 会留下一个永久的空位；漏了后者，下一次从 Finder 拖进来的文稿会被当成 App。Dock 对两者都没有超时复原，所以收尾集中在 `DockApplicationDrag` 一处，单元测试锁住顺序与成对。
- **不调的**：`startDragWithProcess:` 的参数是指向结构体的指针，宏推不出它的编码，它在 27.2 上还会装切换空间的屏幕边缘热区；`endDragForcingTrashRedraw:` 在没有 start 时也会无条件复位窗口拖动与 Exposé 的全局状态。间隙与放下这条路只读内容标志，两个都用不着。
- **被拖的图标从拖起到放下，一直在一扇高于 Dock 的透明窗口里**（`DockDragWindow`，层级 500，即 15 的拖动窗口所在的 `kCGDraggingWindowLevel`）：Launchpad 的窗口在 27 层、Dock 的窗口被抬到 29 层，图标留在 Launchpad 的窗口里，压到 Dock 上的那部分就会被 Dock 盖住。最初只在指针进入 Dock 栏后才挪进这扇窗口，用户拿 15 的录屏对照指出：原版图标始终在 Dock 之上，复刻在进栏之前、图标已经压到 Dock 上时被盖住了。那扇窗口里的容器与 Launchpad 的容器布局相同，却是另一棵图层树，所以被拖图标的几何一律先经 `rectInContainer(_:of:)` 换算到容器坐标再用（判断是否离开文件夹面板、图片飞进文件夹缩略图），不跨树直接 `convert`；回归测试给假窗口的根图层设了偏移，直接跨树换算就会算错。Launchpad 收起时先把图标挪回自己的容器，随界面一起淡出。图标在 Dock 上时界面自己不让位、不弹开文件夹、不翻页：否则停在 Dock 上会被悬停计时弹开文件夹，页面也会把图标排到页末，而松手时它却归了 Dock。
- 用到的 18 个方法在 26.6.2 与 27.2 签名相同，payload 启动时另成一批核对，不符只停用这一项；`DragController` 照 `DockBar` 的办法按类从全局里认出来（同在 `__DATA,__common`），第一次拖到 Dock 时才扫。独立版不支持拖到 Dock：它在另一个进程里，调不到这些方法。

**Dock 上开始的拖动归 Dock：整段手势交给 Dock，Dock 拖图标期间窗口让指针穿过。** 15 开着 Launchpad 时 Dock 栏照常可用，按住 Dock 里的图标拖出去松手，图标就从 Dock 里移除，Launchpad 不收起（2026-11-16 在 15.5 虚拟机里录屏核对过）。复刻起初只把 Dock 上的按下交给 Dock，之后的拖动全被界面收下，Dock 根本拖不动图标。做法（提案 [Launchpad 开着时拖动 Dock 栏里的图标](../Evolutions/0014-dock-icon-dragging.md)）：

- **整段手势归 Dock**：左键在 Dock 栏上按下时记下这次手势（`SpringboardDockGesture`，控制器经 `SpringboardDockGestureTracker` 分流左键事件），此后的拖动与松手不论指针在哪都不经界面、交给 Dock。松手时只有点击才照旧收起界面，判断照 Dock 自己的规则：指针离按下点在任一方向超过 5 点就算拖动，一旦算了就一直算（`-[DockBarMouseEventHandler _handleTileClickEvent:type:]`，27.2 `0x1000837CC`、26.6.2 `0x1001129A4`）。15 收起 Launchpad 是在图标的点击动作里（15.5 `0x10002CE10`），拖动不收起。
- **Dock 拖图标是同步的**：超过 5 点的那个拖动事件里，Dock 建 CoreDrag、调 `CoreDragStartDragging`，一直跟到松手才返回（27.2 `sub_100021EA0` → `sub_100105F8C`）；其间的鼠标事件照样经事件 hook 进来，Dock 用它们调 `-[DragController updateRemoveWithEvent:atLocation:]` 判断是否越过了「移除线」。所以这些嵌套进来的事件也必须交给 Dock，交不到图标就移除不了。
- **落点要穿过复刻的窗口**：Dock 的 CoreDrag 接收函数装在整个 Dock 连接上（`-[DockBar installCoreDragEventHandlers]`，窗口参数为 0），复刻的窗口也在这个连接上。松手落在复刻上，Dock 会当成放回 Dock：没有间隙时 `-[DockBar handleDockEventDropInternal:tile:oldPos:context:]` 把图标插回原位，不移除。15 是让 Dock 在 Launchpad 开着时把跟踪与接收消息都转给 Launchpad（15.5 `sub_100118D98`、`sub_100119510` 看 `springboardIsCapturingEvents`）；27 的 Dock 没有这层，接收函数又是 C 函数、ObjC hook 够不着，所以事件 hook 把这次手势的拖动事件交给 Dock 之前，给复刻的窗口换上「忽略鼠标事件」的窗口标记，Dock 处理完再换回（`SpringboardPointerPassThrough`）。每次切换写一条 debug 级日志（`Window … lets the pointer through` / `takes the pointer again`，要加 `--debug` 才看得到），失败时写 error 级。落点于是到达底下的窗口，与没开 Launchpad 时一样：越过移除线就移除，否则放回。
- **标记就是 `-[NSWindow setIgnoresMouseEvents:]` 用的那两位**：AppKit 27.2 的 `_NSSetIgnoresMouseEvents` 忽略时设第 9 位（0x200）、恢复时设第 10 位（0x400），各自清掉另一位；复刻的窗口建时就带 0x400（15 的 `-[Springboard init]` 也是）。经 `dlsym` 取 `CGSSetWindowTags` 与 `CGSClearWindowTags`，26.0 到 27.2 各版 Dock 都导入这两个函数。读回标记的 `CGSGetWindowTags` 对没上过屏的窗口报不出这两位（AppKit 自己设的也一样），所以单元测试只核对调用成功，效果靠在虚拟机里实拖。
- **嵌套只认最外层**：嵌套进来的事件也会走同一条路，只有最外层换标记、恢复的也是它换过的那扇窗口，即使其间界面收起或重开了。hook 在调 Dock 之前、之后各问一次控制器（`dockWillHandle(_:)`、`dockDidHandleEvent()`），不在跨过 Dock 调用的闭包里访问控制器的状态。
- Dock 拖图标前后会抢、还一次键盘焦点（`CPSStealKeyFocusOnConnection(…, 128)`，15 与 27 相同）。实测 26.6.2 与 15.5 上之后都没有收到让界面收起的焦点通知，Launchpad 保持打开。
- 拖进 Dock 栏松手照 27 的 Dock 让出间隙、调整顺序。15 那时把消息都转给了 Launchpad，栏内重排推断不生效；复刻不照搬这一点。

**Launchpad 开着时 Dock 一直露着，文件夹开着时 Dock 滑走。** 15 显示 Launchpad 时，给 Dock 的显隐控制器 `DockVisibility` 设一个显示覆盖（`setOverrideShowType:1`），开了自动隐藏的 Dock 也会露出来。文件夹面板一开始打开，它就调 `forceDockHiddenWithReason:`，Dock 借自己的自动隐藏滑走，默认大小下约 0.24 秒。面板一开始关闭、或 Launchpad 开始退场时撤销这个隐藏，显示覆盖则等退场动画结束才撤（`-[Springboard groupShownForItem:atIndex:]`、`groupHiddenForItem:`，15.5 `0x100093500`、`0x1000935A4`）。5 行的文件夹面板底边正好落在给 Dock 留的那条线上，靠的就是这一步。复刻起初漏了它：27 的玻璃 Dock 比 15 的高，面板于是压进了 Dock 底下。现在的分工是：界面层记录文件夹是否开着（`isFolderOpen`，从面板开始打开到开始关闭）；控制器把它与显示、退场合成 `SpringboardDockVisibility` 交给宿主；注入版的 `DockBarVisibility` 只在状态变了时调 Dock。
- 撤销一个 Dock 没登记过的原因，Dock 会抛异常、直接崩溃。所以只在拿过的那个对象上撤销，撤销前先读 `_dockForceHiddenReasons` 确认原因还在，原因也用自己的字符串 `LaunchpadAwakener-ShowGroup`。
- 重新显示时，先不撤上一次的显示覆盖、显示完再设（`finishHiding(updatingDockVisibility:)`）。否则开了自动隐藏的 Dock 会先开始滑走，再被叫回来。
- 这几个方法在 26.0、26.6.2、27.2 与 15.5 里签名相同；任何一个对不上，Dock 就保持原样，payload 启动时在日志里写明缺了什么。
- 独立版默认盖着 Dock，不需要这一步；设置成露出 Dock 时，用公开的 `NSApplication.PresentationOptions.hideDock` 让它滑走（见[独立版实现说明](StandaloneLaunchpad.md)）。
- 调用链与时长见逆向笔记 `/Volumes/RE/Dock/27.2/Notes/DockVisibilityAndFloor.md`。

**界面按屏幕尺寸铺，不按窗口根图层。** `WALayerKitWindow` 的根图层在建界面时 bounds 还是 0×0。图标的位置都由屏幕尺寸算出，不受影响，但按根图层定大小的容器与背景就成了 0×0：最初的壁纸背景因此看起来是透明的，换成玻璃后也只在屏幕左下角露出一小块。

**图标缩放时只设 bounds 与 position。** 解散中的文件夹图标缩到一成、被拖的图标放大到 1.1 倍时，页面可能正好在让位；给带 transform 的图层设 `frame`，Core Animation 会按缩放后的尺寸反推 bounds，图标恢复原大后就大了十倍、跑出原格。让位一律用 `setUntransformedFrame(_:)`。关闭文件夹的动画也只处理还在面板里的图标：网格的列表里仍有被拖出去的那个，碰了它就会在手上消失。

**新建的图层先提交上屏，再做动画。** Core Animation 不给从未提交过的图层做隐式动画。打开文件夹时面板、图标都是新建的，所以先在关掉动画的事务里摆好起点（面板缩在文件夹图标的方圆上、图片缩在缩略图上），`CATransaction.flush()` 提交，再开始动画；图标缩进缩略图、文件夹解散也是这样。漏掉这一步的症状就是「打开没有动画、关闭有」。

**改名只从标题文字上开始；会在眼前换的字一律直接换上。** 15 只认落在标题图层上的按下（这个图层只比文字宽 4 点），松手在哪都进入改名（`-[ECSBGroup leftMouseDown:in:]`、`leftMouseUp:in:`）。标题左右各宽 200 点的那一块是编辑框，平时隐藏，改名时框内的按下全被文本框收下，所以框内点击不结束改名（`isInTitleEditor`）。最初照逆向笔记把这一块当成了点击区，点标题那一行的空白处也会开始改名；现在那里照「面板外」处理，一按就关文件夹，用户在 15.5 上确认 15 也会关。另外，Core Animation 默认给文字图层重画出的新内容做 0.25 秒的交叉淡化：标题居中，每打一个字整行左移半个字宽，新旧两行于是叠在一起闪一下。改名的编辑框、标题标签与搜索框的文字图层因此都关掉了 `contents` 的隐式动画（`disableTextCrossfade()`）。单元测试里要先把图层交给离屏的 `CARenderer` 提交一次，它才会像屏幕上的图层那样做隐式动画，否则修没修都看不出差别。

**改名框照 15 的文本框编辑，选区自己维护。**（独立版经系统输入法组字时，组字中的文字也记在这个编辑模型里，见独立版实现说明「输入法经窗口的内容视图接」。） 15 的改名框是 Dock 的 `com.apple.dock.ecti` 服务里一个真正的 `NSTextField`，经 `CALayerHost` 贴进 Dock 的图层。服务一建好它就调 `selectText:`，所以进入改名时整个名字是选中的，打字直接替换；方向键、Shift 扩选、点击放光标、拖选、双击选词都是它字段编辑器的标准行为；Return、Enter 与 Esc 都结束编辑并按当前文字提交，Esc 并不撤销。复刻里没有 AppKit，改由 `SpringboardTextEditing` 维护文字与选区：按用户看到的整字计数，中文、emoji、带附加符号的字母都不会被拆开；按词移动用 Foundation 的分词，中文也按词。`SpringboardTextEditingCommand` 照标准键位把按键读成命令，编辑框按 Core Text 量出的字间位置画选区和光标。文字居中，放不下时横向滚动，只滚到光标看得见为止，不再在开头显示省略号。选区色 `#3F638B` 与光标、选区的高度是在 15.5 虚拟机的截图上量的，是深色外观下系统默认的选中文字色，不随系统强调色变化。复制粘贴走 HIServices 的 Pasteboard Manager（Dock 本来就加载了它，payload 用不了 AppKit 的 `NSPasteboard`），撤销是自己的快照栈，一段连续输入算一步（`SpringboardFieldEditor`）。这套本地编辑在下文的文本输入辅助进程不可用时才用；有它时，两个框都由它托管。

**搜索框与改名框共用一套编辑，按键照 15 分流。** 搜索框也由 `SpringboardFieldEditor` 维护文字、选区与撤销，光标画在实际位置，选中的部分用改名框同样的颜色，放不下时横向滚动，点击放光标、拖选、双击选词。哪些键归搜索框照 15 的 `-[ECSBLayer keyDown:]`：Tab、Return、Enter、Esc、↑↓ 从不给它；← 只在它有焦点时给它，→ 还要有文字；Command-方向键翻结果页；其余键先激活搜索框再交给它，所以没点进去时直接打字、删除、粘贴也行。

**输入法靠一个托管文本框的辅助进程，照 15 的 ecti 服务做**（提案 [用常驻辅助进程给搜索框与改名框接上输入法](../Evolutions/0001-input-method-helper.md)）。Dock 不加载 AppKit，输入法只认真正的文本框和激活状态的进程，所以 App 里多带一个 LaunchAgent `LaunchpadAwakenerTextInput`：

- **启动**：它放在 `Contents/Library/LoginItems/`，App 启动时用 `SMAppService.agent` 注册，不用用户批准。launchd 在 payload 连它的 Mach 服务时才拉起它。它只接受 Dock 的连接（见下文「几处细节」）。
- **通道**：系统 XPC 框架的 Swift 接口（提案 [文本输入通道改用系统的 Swift XPC 接口](../Evolutions/0008-text-input-swift-xpc.md)）。payload 一侧是 `XPCSession`，辅助进程一侧是 `XPCListener`，都在主队列上收发；消息是 `LaunchpadAwakenerShared` 里的 `Codable` 类型：payload 发 `TextInputRequest`（`begin`、`setString`、`setFocus`、`end`，以及删除确认的 `presentDeletionConfirmation`、`dismissDeletionConfirmation`；`begin` 回 `TextInputHosting`，`end` 回 `TextInputEnding`，`presentDeletionConfirmation` 回 `DeletionConfirmationPresentation`），辅助进程发 `TextInputHelperMessage`（文本框的变化，或删除确认按了哪个按钮）。消息按发送的先后处理。辅助进程一退出 session 就作废，payload 丢掉它，下一次 `begin` 再建一个，launchd 随之重新拉起辅助进程。
- **托管**：它在 Dock 图块的 mini view 窗口里放一个 `NSTextField`，那扇窗口能成为 key 窗口。payload 用 `CALayerHost` 显示这扇窗口的图层托管上下文；窗口本身虽在屏上，却是完全透明的（见下文「与 15 不同的地方」）。
- **转发**：payload 把这些事件复制一份，标上辅助进程的窗口编号与窗口内位置，用 `CGEventPostToPid` 发过去：
  - 搜索框该收的键；正在组字时是所有键；
  - 改名时的所有键；
  - 框里的点按与拖动。
- **回报**：辅助进程回报不含组字部分的文字、是否在组字、改名时是否按了 Return、Enter 或 Esc。输入法不让文本框报告组字，所以它用一个改写了 `setMarkedText`、`unmarkText` 的字段编辑器来报。
- **删除确认**：它还照 15 的 ecap 服务弹删除确认的 popover（见上文「删除 App」）。15 的 ecti 与 ecap 是两个服务，复刻并进这一个进程，共用连接与只认 Dock 的规矩。

与 15 不同的地方：

- 27.2 的 Dock 不再告诉 AppKit「mini view 已显示」，辅助进程要自己调 `_setMiniViewShown:`，否则窗口成不了 key，按键进不去。
- 窗口层级要设成 27，候选窗才出现在 Launchpad 上方。
- mini view 窗口显示过一次，AppKit 就把它一直留在屏上：第 27 层，正好在框的位置，界面收起后也不撤。辅助进程把它设成完全透明（`alphaValue` 为 0），屏上只剩 payload 显示的那一份。不透明时有两处露馅：
  - 它比 Launchpad 的窗口晚上屏时（辅助进程刚被拉起后的第一次打开），压在界面上面。点进搜索框再点开文件夹，光标不随主界面淡出，停在文件夹上方。
  - 界面靠点空白处或启动 App 收起后，搜索框里的字留在别的 App 上方，到下次打开才清掉。
  - 15 的这扇窗口不上屏。15 打开文件夹也不改搜索框焦点，光标随主界面一起淡出，关上文件夹后照旧闪；复刻照此不动焦点。
- 辅助进程只托管一个框，搜索框与改名框轮流用：开始改名时搜索框交出去，改完再接回来。每次换框都先结束上一段编辑，字段编辑器才会按新框的对齐方式重建，否则改名框会沿用搜索框的靠左。框的字重与对齐默认是 15 的（Light，搜索框自然对齐、改名框居中）；`begin` 带了 `fontWeight` 或 `alignment` 时照它们建，iOS 文件夹的改名框就是 Bold、靠左（见下文「iOS 文件夹：标题与改名」）。
- 组字时本地的占位文字「搜索」让开，不与组字中的文字叠在一起。
- 连不上辅助进程、它中途退出时，退回上文的本地编辑；下次打开时 launchd 会重新拉起它。
- 几处细节：
  - 搜索框没有焦点时，托管的框不显示光标，与 15 相同。框一直是第一响应者，只把光标颜色设成透明，转发来的键才不会落空。
  - 改名时还在组字就点到别处，辅助进程收尾时把组字原样上屏，回给 payload 的最终文字随后补进名字。只认辅助进程真正托管过的框：它还没托管上改名就结束了，名字以本地编辑的为准，辅助进程那次也不回报文字。补写直接写进布局库，界面这时已经收起也不丢。
  - 托管框的位置按几何规格算，不从图层换算：打开的文件夹、捏合与进场动画会让界面暂时缩放，辅助进程却一直用给它的位置放候选窗、量点按。
  - 辅助进程只认 Dock：每个 session 激活前设好签名要求「系统自带的二进制、签名标识 `com.apple.dock`」（`XPCPeerRequirement.isPlatformCode`，macOS 26 才有，更早的系统上一律拒绝），libxpc 逐条消息核对，不符就取消这个 session。要求设在 session 上而不是监听器上：监听器上不符的请求会被悄悄丢掉，设在 session 上才能在日志里留下拒绝记录。新 session 要先发来一条合法请求才接替旧的。Dock 的签名一旦不再有效（比如换了注入方式），它的请求都会被拒、输入法随之停用，辅助进程的日志里会留下拒绝原因。连接管理在 `TextInputPeerListener` 里，不碰 AppKit，测试在测试进程里用匿名监听驱动它。
  - 部署换掉了辅助进程的可执行文件时，它在下一次 `begin` 时自行退出，那一次退回本地编辑，再下一次由 launchd 拉起的新版本托管。收到解不开的消息时（新的 payload 改了消息格式）它也检查一次，所以以后改消息格式不必手动结束旧进程。

**背景默认是 15 的模糊壁纸，Dock 自己的液态玻璃是选项。** 每次打开都截一张 WindowManager 的壁纸窗口（27 的壁纸窗口归它，每个空间一扇叫 `Wallpaper` 的窗口），用 15 同样的 `SLSHWCaptureWindowList(…, 0x11944)`；截好的图放进栅格化的容器，套 15 的三个滤镜（模糊 30、饱和度 1.8、颜色矩阵压暗），只算一次，App 的窗口被它挡住，与 15 一样。截不到时是 15 自带的径向渐变。中途一度改成玻璃（用户想要更贴合新系统的效果），看过后又改回来，因为模糊效果不如原版；玻璃留作 `springboard-background` 设为 `glass` 时的选项。

玻璃来自 Dock 画 Dock 栏与 Cmd-Tab 切换器的那套控制器：Swift 写的，但经四个 Objective-C 类就能驱动（`DockGlassMaterialLayerController`、`DockGlassMaterialLayoutConfiguration`、`DockSDFElement`、`DockGlassMaterialEnvironment`），每个方法调用前都校验签名，校验不过就退回一层带 15 三个滤镜、由窗口服务器采样的模糊。三个容易踩的地方：

- 取环境的 `+currentDockMaterialEnvironmentWithColorScheme:` 在 `DockBar` 或 `DockGlobals` 还不存在时会让 Dock 直接崩溃，所以调用前两个全局变量都要读到；开发构建的离屏自检也因此等 Dock 起来 5 秒后才建玻璃，并且每个 payload 构建只试一次（在 `/tmp` 里留标记），万一崩了，Dock 重启后不会再试。
- 玻璃固定深色、不随背后亮度变化：图标标题沿用 15 的白字加阴影，浅色玻璃上看不清。玻璃向屏幕四边外扩 64 点，让它的边缘高光落在屏幕外。
- 玻璃由窗口服务器采样，所以界面整体淡入淡出时不能当作一组离屏绘制（`allowsGroupOpacity` 关掉，Cmd-Tab 也这样做），否则淡入期间玻璃后面什么也没有。代价是淡入时图标与玻璃各自半透明叠在一起。

选玻璃时 App 的窗口会被模糊进背景，与 15（只有壁纸）不同。`springboard-glass-variant` 偏好可以换成 Dock 的另外两种玻璃（2 去掉前景效果，4 是 Cmd-Tab 的），下次打开生效。

**样式开关每次打开读一次，这次的界面一直用它。** [iOS 风格](../Glossary.md#ios-styleios-风格)拆成四个各自独立的开关，`SpringboardStyle` 是对应的 `OptionSet`：`.iOSOpeningAnimation`、`.iOSFolders`、`.glass`、`.iOSBadges`，`.launchpad15` 是空集，`.ios` 是四项全开。四个布尔键 `springboard-ios-opening-animation`、`springboard-ios-folders`、`springboard-glass`、`springboard-ios-badges` 都在 `com.apple.dock`；每项只看自己的键，键存在就按 `bool(forKey:)` 读（终端里的 `-bool YES`、`-int 1`、字符串 `YES` 都算开）。键不存在时退回此前唯一的那个开关 `springboard-style`：它恰好是 `ios` 就读作开，其他值（大小写不同的 `iOS`、非字符串）或没有都读作关，所以开过「iOS 风格」的用户升级后四项全开。键名与取值定义在不依赖任何东西的 `LaunchpadStyleIdentity`（旧键是 `legacyKey` / `legacyIOSValue`），两个 App 写、两个宿主读用的是同一份。`SpringboardController.show` 读一次 `SpringboardPreferences.style`，交给新建的 `SpringboardInterface` 存成 `style`；显示期间改开关不动已经开着的界面，下次打开才换，和其他 `springboard-*` 键一样。离屏自检也照当前的开关建界面。打开时的日志（`Shown (…) … with style iOS opening animation on, iOS folders off, glass on, iOS badges off: …`）逐项写出这次读到的开关，在测试机上不打开界面也能确认。界面层按 `style` 分支的地方随 iOS 风格的各项功能逐步加上，见提案《[iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](../Evolutions/0016-ios-style-foundation.md)》。

**玻璃是自己搭的，两个宿主共用一份。** 开着「玻璃」时的搜索胶囊、两种文件夹面板与文件夹底板要一块能画成任意圆角形状、能跟着外层图层缩放淡出、能做形状动画、两个宿主都有的玻璃，所以 `SpringboardGlassLayer`（`SpringboardCore/System/`）照 `NSGlassEffectView` 在 26 与 27 上实际建出的图层，只用 QuartzCore 自己的类搭一份，术语叫[自搭玻璃](../Glossary.md#self-built-glass自搭玻璃)：

- **图层**：一个普通 `CALayer`，下面是 `CABackdropLayer`（`filters` 只有一个 `glassBackground` 滤镜，`inputSourceSublayerName` 为 `@0`），它的子层是名为 `@0` 的 `CASDFLayer`（`effect` 为 `CASDFOutputEffect`），再下面一个连续圆角的 `CASDFElementLayer` 就是形状。滤镜按名字找到这个距离场，只在形状里画玻璃。背板之上是它的兄弟层高光（见下文「按活动窗口的样子画」）。这几个类声明在 `LaunchpadAwakenerPrivateInterfaces` 的头文件里、弱链接：系统没有它们时 payload 照样能加载，代码先用 `NSClassFromString` 确认再碰。
- **背板的范围自己设**：27 的 `NSGlassEffectView` 靠 `sourceSublayerDefinesBounds` 让背板随形状定大小，26 的 `CABackdropLayer` 没有这个属性。所以背板的 frame 由我们设成形状外扩参数表里的 `marginWidth`，距离场铺满背板，元素在里面偏移同样的边距。活动窗口里这个边距不小（27 上小形状 16 点、大形状 0.35×短边，26 上到阴影或 bleed 够得着的地方），阴影与 bleed 就画在形状外的这一圈里。
- **一起动画**：改 `shapeFrame`、`shapeCornerRadius` 时，背板、距离场与元素的 frame 和圆角在同一个事务里设，各自按当前 `CATransaction` 的时长与曲线做隐式动画；随尺寸变的滤镜输入经键路径 `filters.glassBackground.<输入名>` 设，也一起动（实测这类键路径会产生隐式动画）。距离场的输出上限与高光的 spread 也随尺寸变：它们在 effect 对象上，layer 只在 `effect` 被重新设时才收到改动，所以每次换一个新建的 effect，动画则挂在键路径 `effect.maximum`、`effect.keySpread`、`effect.fillSpread` 上。要立刻到位就照界面层的惯例关掉 actions。离屏连续渲染核对过：动画半途的玻璃就在两个形状之间，没有被先跳到终点的背板裁掉。事务给不了的动画（文件夹面板的弹簧）经 `animateShape(from:to:animation:)`：调用方给出每个键路径的动画，它把上面这些属性（含高光层与它的元素、两个 effect 键路径）连同数值型滤镜输入一起挂上，键是 `SpringboardGlassLayer.shapeAnimationKey(for:)`。
- **只采样窗口里的内容**：背板 `windowServerAware = NO`，折射的是同一窗口里它下层的 Launchpad 图层，不是别的 App 的窗口；同一种玻璃共用一个 `groupName`。祖先图层若成组绘制（`allowsGroupOpacity` 且不透明度小于 1），背板只看得到组里的内容；放进界面时要留意它下层要折射的东西在不在同一个组里。玻璃图层自己关着 `allowsGroupOpacity`（系统的容器层也是），外层淡出时背板与高光各自变淡，不会合成一组画到屏幕外。
- **按活动窗口的样子画**：`NSGlassEffectView` 在窗口是 key 时与不是时用两套参数，只有 key 时才显示高光层。Launchpad 的窗口从来不是 key，但用户在宣传视频与 Dock 上看到的是活动的样子，所以参数表取的是活动窗口的读数，高光层也一直画。非活动窗口的读数里，滤镜的 `inputKeyFillHighlight*`（一道暗边）四周都露在外面，就是一圈 1 像素的暗线——2026-12-20 之前的表正是这样读来的。目标是宣传视频的样子：一圈亮边，左上角与右下角更亮，没有暗线。为此有两处不照读数，见下一条：高光的角度换算到我们的坐标系；27 的高光借 26 的几何、关掉滤镜的暗边。
- **高光层**：背板的兄弟层、在它之上，同是玻璃图层的子层，跟着玻璃一起缩放淡出。它是一个 `CASDFLayer`，里面放一个与背板里同形状、同连续圆角的 `CASDFElementLayer`（系统用的是指向形状的 portal，我们直接放元素），`effect` 为 `CASDFKeyFillHighlightEffect`：白色的 key 光与 fill 光，方向相反、各照一段弧（`spread`），强度 0.5、伸进形状 1 点；`filters` 是一个 `vibrantColorMatrix` 滤镜。26 的 effect 没有三个 `diffuse*Scale`（设之前先 `respondsToSelector:`）。两处刻意不照读数：
  - **角度上下翻转**：系统的高光层在 SwiftUI 的图层树里，那棵树 y 轴朝下（读数里 `frame=(0, 84, 0, 0)` 那类翻转用的容器就是证据），我们的图层 y 轴朝上，同一个角度照亮的是上下镜像的位置：26 的 −45°、135° 在我们这里照亮右上与左下。所以表里留读数原值，建 effect 时经 `SpringboardGlassLayer.angleInThisLayerTree(readAngle:)` 换成 π − θ，照亮左上与右下。滤镜暗边的角度 π/2 翻过来不变。
  - **27 照 26 与宣传视频，不照 27 自己**：27 的高光照在 0 与 π（上下两条边），左右直边落在亮斑外，滤镜的暗边（π/2，强度 0.4）在两侧留下 1 像素暗线，这是 27 系统本来的样子，却不是视频的样子。所以 27 的高光用 26 的几何（角度、spread 的规律、`curvature` 0.7、`smoothness` 0），颜色、强度、`diffuse*Scale` 与颜色矩阵仍用 27 的；27 背板滤镜暗边的色偏 `inputKeyFillHighlightColorBias` 设 0（读数 −0.25，负值就是压暗），去掉暗线。表里两处都注释了读数原值，读数测试对这几项改为核对它们等于 26 的、色偏为 0。
  - **暗边不能用强度 0 关**：起初把 `inputKeyFillHighlightAmount` 设成 0，MacBook 上底板与面板左右直边外侧随即出现一列 1 像素宽的杂色（纯绿、品红、白、黑），正在暗边对着的两侧；改回读数 0.4、只把色偏设 0 后就没了。离屏渲染（1 倍与 2 倍）都复现不出这列杂色，所以只有一条参数测试守着它（`turnsDarkEdgeOffByColorBias`）。参数表没有高光（退回 15 的模糊时）、或这个系统没有这个 effect 或滤镜时不建，只记一条日志。离屏渲染核对过（`SpringboardGlassLayerTests`）：26 与 27 上 84 点的深色底板，左上、右下两个角的亮度增量都比右上、左下大；铺纯灰的背景时，左右直边上没有比内外两侧都暗的列；玻璃中间不受高光影响。
- **画不出就退回 15 的模糊**：某个类不存在、`glassBackground` 滤镜不存在（未知类型的 `CAFilter` 照样建得出，只是 `inputKeys` 为空，所以按有没有 `inputSourceSublayerName` 判断）、或系统早于 26 没有参数表时，改用 `QuartzCorePrivate.blurAndSaturationFilters()` 的背板加同样的圆角，`isGlass` 为 false，`glassUnavailableReason` 写着原因，进程里只记一条错误日志。同一层模糊也能故意要（`init(appearance:groupName:material: .blur)`），给玻璃开关关着时的 iOS 文件夹面板用：画法与退回一样，但 `glassUnavailableReason` 为 nil、不记日志，那条日志是用来发现系统上的玻璃坏了的，不能被正常的设置刷屏。
- **参数是内置的表**：`SpringboardGlassParameters` 按系统大版本（26、27 及以后）、明暗与形状的短边给出活动窗口里 `NSGlassEffectView` regular 玻璃的全部滤镜输入，背板的 `scale`、`marginWidth`，距离场的 `smoothness`、输出上限，以及高光层的全部属性。新建的 `glassBackground` 滤镜所有输入都是 nil，所以表里是 AppKit 设的每一项，不只是变化的那些；每项只在当前系统的滤镜 `inputKeys` 里有时才设。取法与数值见下文「自搭玻璃：参数从哪来」。

**开着「玻璃」时搜索框是一枚玻璃胶囊，图层按展开后的大小摆，变的只是玻璃的形状。** 搜索框只看 `.glass`，与另外三项无关：建哪种图层、图层的 frame、点击范围、托管框的位置与自检那一行都只问 `style.contains(.glass)`。 `SpringboardSearchCapsuleLayer` 继承 15 的 `SpringboardSearchFieldLayer`，沿用它的编辑、光标、选区、文字区与清除按钮，只换掉 `layOutField()` 这一段排布：

- **收起**：高 30、圆角 15，宽 = 放大镜 12 + 3 + 「搜索」的字宽 + 两头各 11.5（iOS `SBHSearchPillView` 的公式），水平居中，竖直中心与 15 的搜索框相同。底是[自搭玻璃](../Glossary.md#self-built-glass自搭玻璃)，明暗在每次打开时读系统的 `AppleInterfaceStyle`；放大镜沿用 15 的贴图，字是 Medium 12、白色 60% 不透明。
- **展开**：有焦点、有字或输入法正在组字时，玻璃的形状在 0.25 秒内（easeInEaseOut）放宽到 250，放大镜移到左端（仍离边 11.5），占位文字移到 15 的文字起点；空了且没有焦点时收回。现有的激活规则不用改：点进去、直接打字、输入法组字都会给焦点，Tab、开始改名会拿走焦点。有字没焦点时仍是展开的，此时按清除按钮清空就收回；有焦点时清空不收，等着打下一个字。
- **图层不变大小**：胶囊图层的 frame 一直是展开后的 250×30（`metrics.searchCapsuleExpandedFrame`），只让玻璃的 `shapeFrame` 与放大镜、占位文字动画。文字区与清除按钮按展开的几何固定放：文字区就是 15 那个 25 高的框在胶囊里上下居中，绝对位置与 15 的文字区完全相同；收起时没有字、也没有焦点，光标与清除按钮都不显示，所以看不到它们。托管给输入法辅助进程的框（`searchFieldTextAreaFrame`）因此按展开后的几何算，收起时也一样，辅助进程不用改，独立版本地编辑也走同一套。
- **点击范围跟着形状**：哪里算点进搜索框按胶囊当前的形状判断（`shownFieldFrame`），收起时点胶囊旁边、展开后才会盖到的地方不算。
- **玻璃关时是 15 的框**：`style` 不含 `.glass` 时（另外三项开不开都一样）建 `SpringboardSearchFieldLayer`，贴图、250×25、排布与点击范围都和以前一样；重构只把它的 `layoutSublayers` 拆成 `layOutField()` 与 `layOutText(in:)` 两段，数值没动。
- 离屏自检多写一行 `Self-check: style iOS opening animation on, …; search capsule collapsed {…} expanded {…}, glass`（或 `no glass, macOS 15's blur instead`；玻璃关时写 `search field {…}, macOS 15's`），坐标在 springboard 图层里，测试机上不打开界面也能确认胶囊的几何与玻璃有没有建成。
- **测试**：`SpringboardSearchCapsuleTests` 除了胶囊本身的几何与展开收起，还按组合核对只看玻璃：只开玻璃、四项全开、玻璃配 iOS 文件夹时都是胶囊，收起时点胶囊旁边不算点进；玻璃关时不论另外几项都是 15 的框，点到框的右端也算；托管框按显示的那种框算，托管的文字落在那个框里。两种框的文字区按设计重合，所以托管框这一条靠框的类型区分。
- 玻璃的背板只看得到成组绘制的祖先里的内容：胶囊在 `containerLayer` 里，壁纸背景也在里面，进场淡入时整组半透明也照样折射得到壁纸。用 Dock 玻璃当整屏背景（`springboard-background`）时，那层是窗口服务器画的背板，胶囊的背板采不采得到它还没在真机上看过。

**开着「iOS 打开动画」时图标飞入、收起时飞出，动画只加在网格不设的属性上。** 照 iOS 27.2 解锁那一套（`SBCoverSheetIconFlyInAnimator`），不用开机进主屏的 center zoom。`SpringboardFlyIn` 算数、挂动画，`SpringboardInterface` 的 `animateEntrance`、`animateExit` 与 `setVisibility` 只问 `style.contains(.iOSOpeningAnimation)`，与另外三项无关；开着的文件夹面板挡不挡住主页由面板自己的 `hidesMainPages` 回答（15 的通栏面板为真，iOS 面板为假），飞不飞、缩放谁都按它定（`fliesMainPages`、`scalingLayers`）：

- **两段弹簧**：当前页每个图标挂一段叠加的 `transform.translation`，从 (P − C)·0.7 弹到 0（[散开值](../Glossary.md#spread散开值)的弹簧，阻尼比 1、response 0.36 秒）；再挂一段叠加的 `zPosition`，从视点距离的 2/3（约 3388，透视画成三倍大处，`SpringboardFlyIn.Configuration` 的 `depth(forScale: startScale)`；SpringBoard 是 10000，见下文「从三倍大开始」）弹到 0，阻尼比 0.82，response = 0.42 + (min(d/R, 1))³/1.4。P 是图标中心，C 是图标区中心往上 16 点，d 是两者的距离；R 在 iPad 13 寸（长边 1376 点）上是 666，这里按屏幕长边等比换算。外圈的纵深弹簧更慢，所以晚到。response 与阻尼比换成 `CASpringAnimation` 的 mass 1、stiffness (2π/response)²、damping 4π·阻尼比/response，`duration` 取 `settlingDuration`，否则默认的 0.25 秒会把弹簧截断。
- **为什么是这两个属性**：注入版用 Dock 的 `ECGridLayer`，独立版用等价图层，都在关掉动画的事务里直接设每个图标的 position 与 bounds，动画 frame 会被下一次排版覆盖。图标自己的 `transform` 留给悬停放大、拖动与文件夹动画，抖动在 `jitterLayer` 上。两段都是叠加动画，模型值始终是单位变换与 0（只有捏合途中例外，见下），飞入的终值为 0、结束即移除，不留任何残余，之后的抖动、悬停与拖动照旧。飞入途中（约 0.4 秒）就被拖起的图标，`beginDrag` 按键撤掉它身上的这两段动画（`SpringboardFlyIn.stopFlying`），否则它要等弹簧停下才跟上指针；页上其余图标照样飞完。图标的格位中心按 `position`、`anchorPoint` 与 bounds 算，不用 `frame`：捏合途中图标带着平移，`frame` 跟着它走。
- **透视放在图标的直接父图层上**：普通 `CALayer` 会把子图层压平到 z = 0，透视只对直接子图层的 `zPosition` 起作用。图标和 `mainPages.scrollLayer` 之间隔着网格的两层（网格本身、它的裁剪层与条目层），放在那么外面纵深就被压平了，所以透视放在当前页图标的 `superlayer`（Dock 的网格与等价图层都是条目层）的 `sublayerTransform` 上，m34 = −1/5082.2，消失点按那一层的锚点换算到它 bounds 的中心。图标本身不缩放，由大缩到正常全靠透视。
- **从三倍大开始，不从视点之后飞来**：SpringBoard 的纵深起点是 10000，在视点（约 5082）之后，图标要越过视点才画得出来，越过后的第一帧被透视画成好几倍乃至上百倍大；透视放得越大，其余图标被推得越远、出了屏幕，所以那一帧只剩离中心最近、纵深弹簧最快的那一个，满页时大到盖满整个屏幕。iOS 上这一刻被锁屏那层盖着，Launchpad 直接盖在桌面上，于是每次打开都闪一下（2026-12-20 在 Ultra 与测试 MacBook 上的 1.3 都录到了）。所以纵深从透视把图标画成三倍大的地方起跳（视点距离的 2/3，`SpringboardFlyIn.Configuration` 的 `startScale` 为 3），弹簧的参数不变：第一帧起每个图标都在，随 15 原有的整体淡入一起显出来，由外往里、由三倍大缩回原大，外圈的照样到得晚。试过的别的做法都只是把越过视点后的那几帧藏起来：1.3.1 藏到两倍以内再淡入，闪没了，可每个图标由大缩小的过程只剩两倍到一倍，外圈的像在原地出现；四倍起按大小渐显，图标出现时是半透明的；只藏六倍以上，开头仍是正中间几个四到六倍的大图标先冒出来，还是像闪。症结在越过视点那一下本身，藏哪一段都绕不开，所以改了起点。
- **模糊**：当前页的网格图层上临时加一个低质量的高斯模糊（`kCAFilterGaussianBlur`，`inputQuality` 为 `low`），滤镜另起专用的名字 `springboardFlyInBlur`（`SpringboardFlyIn.blurFilterName`），半径经键路径 `filters.springboardFlyInBlur.inputRadius` 跟散开值同样快地从 6 降到 0，但阻尼比固定为 1：散开弹簧调成会回弹时，半径若跟着回弹就会冲成负数。不用高斯模糊按类型得来的默认名 `gaussianBlur`：网格若本来就带一个高斯模糊，按默认名找会把它当成自己的拿来动画、结束时再把它撤掉。所有弹簧结束后撤掉透视与模糊；这时若已有别的动画挂上（飞出、再次飞入）或捏合正在用，就不撤。
- **背景照 15 淡入**：`containerLayer` 的不透明度照旧 easeIn、`springboard-show-duration` 的时长从 0 到 1；页面不再从 1.05 缩小。
- **只动当前页**：别的页看不见，不挂动画、不加透视与模糊。
- **再打开到开着的文件夹**：面板总是照 15 从 1.05 缩到 1 并淡入、收起时放大到 1.05 并淡出，主页怎么动看面板挡不挡住它：
  - **iOS 面板**（主页在它背后模糊着、仍看得见）：开着打开动画时主页的图标照样飞入飞出；关着时主页与面板一起从 1.05 缩到 1、收起时一起放大，各绕自己的中心。
  - **15 的通栏面板**（打开时把主页淡到 0、缩到 0.95）：主页看不见，打开动画开不开都不飞入飞出、也不缩放，主页保持面板留下的样子，只有面板缩放；飞出既然不挂，收起就照 15 在淡出事务的完成回调里结束。
- **先提交起点**：界面每次打开都是新建的，所以先在关掉动画的事务里摆好起点（页面的缩放复原、透视与模糊挂上），`CATransaction.flush()` 之后才挂动画。单元测试同理：图层要先交给离屏的 `CARenderer` 提交一次，否则没有渲染上下文的图层一提交，显式动画就被当作已经结束而移除，测试里看不到它们。
- **减少动态效果**：只淡入淡出，捏合也只改容器的不透明度，与 15 相同。`animateEntrance`、`animateExit` 与 `setVisibility` 都可以传入 `reducesMotion`，测试靠它。
- **打开动画关着时照 15**：打开时页面 1.05 缩到 1 并淡入，收起时放大到 1.05 并淡出，捏合时整体淡入淡出加缩放，没有任何逐个图标的动画；文件夹、玻璃、角标几项开着也一样。
- **收起时飞出**：反过来。散开值从 1 弹回 0：平移从当前值弹到 (P − C)·0.7，同一个弹簧；`zPosition` 从当前值弹到视点距离的一半（5082.2 / 2 ≈ 2541，`Configuration` 的 `exitScale` 为 2），阻尼比 0.82，response = 0.42 − (min(d/R, 1))³/1.4、至少 0.12 秒，所以外圈先走；当前页网格的模糊弹到 10。网格的不透明度按散开值的平方降：弹簧画不出平方，于是用一段 `CAKeyframeAnimation` 按散开值弹簧的解析式取 40 步（阻尼比为 1 时 s(t) = 终值 + (起值 − 终值)·(1 + ωt)·e^(−ωt)；`spread-damping-ratio` 调到 1 以下时用欠阻尼的解，(1 + ωt) 换成 cos ω_d t + ζω/ω_d·sin ω_d t、指数换成 e^(−ζωt)；ω = 2π/response，ω_d = ω√(1 − ζ²)），平方之前把散开值截在 0 到 1，免得冲过头时页面又显出来；时长取弹簧的 `settlingDuration`。背景照 15 以 `springboard-hide-duration` easeOut 淡出，页面不再放大到 1.05；开着的文件夹照 15 放大。飞出的动画停在终点（`fillMode` 为 forwards、结束不移除），模型值仍是静止的值，直到界面被拆掉。纵深终点不照 SpringBoard 的 10000：透视把视点放在 z ≈ 5082，越过它的图标在视点之后、不再画出，越过之前会被放大到盖满整个屏幕。飞出的 response 只有 0.12–0.42 秒，弹到 10000 时外圈约 34 毫秒、中心约 100 毫秒就越过视点，测试 MacBook 的录屏里整个 Launchpad 两三帧就没了，只看到一帧淡而散开的图标。iOS 的飞出发生在锁屏界面（Cover Sheet）底下，越过视点的图标被它遮住；Launchpad 收起时露出的是桌面，所以终点改在视点前一半处，图标最多放大到 2 倍，边放大边按 s² 淡出。`SpringboardFlyOutVisibilityTests` 用离屏 `CARenderer` 定格时钟逐帧画，确认 0.05 与 0.1 秒时没有图标越过视点、屏幕上还看得见图标。
- **收尾时刻**：与 15 一样，背景淡完（`springboard-hide-duration`，默认 0.25 秒）就调完成回调让控制器 `finishHiding`，不等弹簧停下。那时整个容器已经全透明，还在走的弹簧什么也看不见；再等下去，一扇看不见的全屏窗口会多挡住点击最多约 0.35 秒。飞出时不用事务的完成回调，延时经界面的 `scheduleExitFinish` 排上主队列，测试换掉它、自己决定何时执行；测「掉头」时把根图层的 `speed` 设为 0、用 `timeOffset` 拨时间，动画停在指定时刻，不靠睡眠——整套测试并行跑时主线程很忙，睡 80 毫秒醒来弹簧可能早已结束。
- **中途掉头**：每段弹簧都从图层此刻显示的值（`presentation()`）出发，所以飞入途中收起、飞出途中再打开，都从当时的位置、纵深、模糊与不透明度掉头，同一个键的动画直接替换掉另一方向的，不留残余；网格上的模糊滤镜按它的专用名字复用，不会叠出第二个。界面记着 `isExiting`：飞出途中再调 `animateEntrance` 就不先把一切归零，容器的淡入也从此刻的不透明度开始；每次进出都递增一个代号，掉过头的飞出到点后不再调完成回调。只有刚建好的界面才从散开的起点（平移 (P − C)·0.7、纵深为 `startScale` 倍大处、模糊 6）飞入。目前控制器在收起途中再打开时会拆掉旧界面、另建一个，所以「飞出途中再打开」只在界面层成立，日常走得到的是「飞入途中收起」与捏合接着飞出。
- **捏合**：手指逐帧调 `setVisibility(v)`，松手后 15 的 60 Hz 弹簧接着逐帧调，这时不挂弹簧，散开值直接取 v（截在 0 到 1）：图标的模型 `transform` 直接设成平移 (P − C)·0.7·(1 − v)，网格的模糊半径设成 10·(1 − v)、不透明度设成 v²，与飞出的规则一致，只是 `zPosition` 不动、保持 0；容器的不透明度照 15 设成 v，页面不缩放，开着的文件夹照 15 缩放；15 的通栏面板挡住主页时只缩放面板，主页不散开。飞入途中开始捏合时，平移、模糊与不透明度的弹簧让位给手指，纵深的弹簧自己落回 0。v 到 1 时一切回到静止的值并撤掉模糊（纵深弹簧也已结束时连透视一起撤）。捏合到一半松手又放弃、转而飞出时，飞出从捏合设下的值出发。飞入结束后撤透视与模糊之前，先确认网格的不透明度是 1，免得撤掉捏合正在用的模糊。

**飞入的手感可以在运行时调。** 上面这些数都收在 `SpringboardFlyIn.Configuration` 里，`standard` 就是现在的手感；每个数都能用 `com.apple.dock` 里的 `springboard-fly-in-<名字>` 覆盖（`SpringboardPreferences.flyInConfiguration`），两版都认。`SpringboardController.show` 每次打开读一次、交给新建的界面，所以改了值关掉再开一次 Launchpad 就生效，不用重编、不用重启 Dock；显示期间改键不影响这一次。`-float`、`-int` 与能读成数的字符串都收；越界、不是有限数、类型不对的那一项被忽略，其余照常，日志为每个被忽略的键写一句原因（如 `Ignored springboard-fly-in-start-scale: 0.5 is outside 1…20; …`）。打开时的那条 `Shown …` 日志在末尾列出与 `standard` 不同的项（如 `, fly-in start-scale 2.5`）。键名、字段与范围是同一张表 `Configuration.parameters`，测试逐项核对：

| 键（`springboard-fly-in-` 之后） | 默认 | 范围 | 管什么 |
|---|---|---|---|
| `start-scale` | 3 | 1 … 20 | 飞入时图标从几倍大缩回来。调大更有冲击力，但放大越多，透视把其他图标推得越远，开头越像只有正中间几个图标先冒出来（见上文「从三倍大开始」） |
| `spread-factor` | 0.7 | 0 … 5 | 图标从比自己格位远多少倍的地方往里收：起点在 C + (P − C)·(1 + 这个数)。0 是原地缩放，不往里收 |
| `center-raise` | 16 | −500 … 500 | 图标朝哪个点聚拢：图标区中心往上多少点 |
| `eye-distance` | 5082.2 | 100 … 100000 | 透视的视点距离，m34 = −1/它。调小透视更强、远近大小变化更猛；起点与飞出终点按倍数换算，跟着它走 |
| `spread-response` | 0.36 | 0.01 … 5 | 往里收（平移）与模糊散去的弹簧要多少秒，越小越快 |
| `spread-damping-ratio` | 1 | 0.05 … 1 | 往里收的弹簧阻尼比；小于 1 会冲过格位再弹回来。模糊只跟它一样快、不跟着回弹 |
| `depth-response` | 0.42 | 0.01 … 5 | 中心附近图标由大缩小的弹簧要多少秒，越小越快 |
| `depth-response-growth` | 0.714 | 0 … 5 | 外圈比中心慢多少：响应 = depth-response + 它·(min(d/R, 1))³，0 是全部一起到 |
| `depth-damping-ratio` | 0.82 | 0.05 … 1 | 由大缩小的弹簧阻尼比；越小缩到原大时回弹越明显 |
| `minimum-exit-depth-response` | 0.12 | 0.01 … 5 | 收起时外圈先走，最快不快过这么多秒 |
| `reference-radius` | 666 | 1 … 10000 | R：离中心多远以外的图标不再更慢（按屏幕长边 ÷ 1376 等比换算） |
| `exit-scale` | 2 | 1 … 20 | 收起时图标最多长到几倍大。纵深弹簧会冲过头，调大又配上很低的 `depth-damping-ratio`（比如 20 配 0.5、5 配 0.1）时会冲过视点，外圈图标收起时闪出巨大的一帧；单项范围挡不住这种组合 |
| `entrance-blur` | 6 | 0 … 100 | 飞入开始时图标区的模糊半径 |
| `exit-blur` | 10 | 0 … 100 | 飞出结束时图标区的模糊半径 |

```bash
defaults write com.apple.dock springboard-fly-in-start-scale -float 2.5   # 关掉再开一次 Launchpad 就生效
/usr/bin/log show --info --last 2m --predicate 'subsystem == "com.MxIris.LaunchpadAwakener"' | grep -E 'fly-in|Ignored'
defaults delete com.apple.dock springboard-fly-in-start-scale              # 回到默认
for key in $(defaults read com.apple.dock | grep -o 'springboard-fly-in-[a-z-]*' | sort -u); do defaults delete com.apple.dock "$key"; done   # 全部回到默认
```

**iOS 文件夹面板：iPhone 的 3×3 公式，格子用主网格的。** `SpringboardIOSFolderMetrics`（`SpringboardCore/Interface/`，纯计算）照 iOS 27.2 的 `configureFloatyFolderConfiguration:`（`0x1C4CA1544`）算面板，只是每格换成主网格的格子，面板里的图标与主页上的一样大。设主网格格宽 w、格高 h、图标边长 i，列间距 s = w − i：

- **面板**：宽 3w + s，高 3h + 16 + 36（16 是 iOS 给图标标题留的，这里格子本身带着标题，就留在第一行上方；36 是页码区）。圆角 = 宽 × 55/487，即 iPad 487 点的文件夹配 55 点圆角的比例。左右按主网格的页居中（Dock 在侧边时页的左右边距不同，面板仍对着页而不是整块屏幕），上下照 15 的文件夹在 springboard 里扣掉刘海后居中，原点取整。默认 7×5、1470×956 的屏幕上格子 167×151、图标 104，面板 564×505，圆角约 63.7。
- **页**：每页 3w × 3h，坐在页码区上面，左边内缩 s/2（取整），页与页相隔一个面板宽，翻页时被面板的边裁掉。
- **标题**：34 点 Bold 一行，左右各内缩 15，底边在面板顶上 8 点；放不下时缩小到 20 点（缩小由界面做）。
- **页码点**：15 的那条 15 点高的页码条，和面板一样宽，在底部 36 点里上下居中（偏移取整为 10）。
- **坐标**：面板、标题、页码条的矩形在 springboard 图层里（原点在左下，y 朝上，与 `SpringboardMetrics.searchFieldFrame` 相同）；`pageFrame(at:)` 在面板里。

主网格行数设成 2、或列数设成 2 时，三格高或三格宽的面板会超出 springboard，这种设置下没有另作处理。

**iOS 文件夹：显示页与库里的页。** 开着「iOS 文件夹」（`.iOSFolders`）时文件夹开成 iOS 的 3×3 面板，这一项只管面板的形状、开合与拖动，材质另看玻璃。布局库里文件夹的页仍和主网格的一页一样大（`appending(_:itemsPerPage:)`、`tidyUp(itemsPerPage:)` 都按主网格的容量），iOS 面板每页只放 9 个，所以面板显示的是[显示页](../Glossary.md#display-page显示页)：`SpringboardFolderDisplayPages`（`SpringboardCore/Interface/`，纯计算）把库里各页的 App 依次排成一列，每 9 个切一页。切换样式、用整理窗口编辑都不动文件夹。规则：

- **切页**：至少一页，空文件夹是一张空页。传 `addsEmptyPageWhenFull: true`（拖动期间）时，最后一页正好满 9 个就在后面多一张空页，好拖到新的一页上。
- **放下的换算**（`storedPosition(forDisplayPage:slot:storedItemsPerPage:)`）：显示的第 p 页第 k 格是这一列的第 9p + k 个；沿库里各页累加个数，落在某页中间就是那页的那个位置。正好落在两页交界时放进前一页的末尾，前一页已有 `storedItemsPerPage` 个则放进后一页的开头（后一页是空页也一样）。格号先夹到 0…8：越过一页最后一格就是最后一格，和 15 把拖进满页的图标放在最后一格相同；超过最后一个 App 的位置算在它后面。最后一页已满时仍返回它的末尾，由 `tidyUp` 溢出到新页。插进满页的中间也一样交给 `tidyUp` 把末尾挤到下一页，这一列的顺序不变。没有任何库里的页时返回 nil。
- **拖着的 App 不算在内**：现有的编辑（`LaunchpadStore.moveItem(_:toIndex:onPage:itemsPerPage:)`）先把被拖的 App 摘下再按序号插入，所以文件夹里的拖动用 `init(folder:leavingOut:addsEmptyPageWhenFull:)` 把它排除：显示页、格号与序号都只数其他 App；它摘走后空了的库里的页仍在，照样可以放进去（摘下时不删空页，删空页是 `tidyUp` 的事）。
- **反过来**：`displayPosition(forStoredPage:index:)` 把库里的页与序号换成显示页与格号。

单元测试 `SpringboardFolderDisplayPagesTests` 除了上面每条，还把换算出的位置真的交给 `LaunchpadStore.moveItem` 写进库，读回来核对顺序与显示时一致、每页不超过容量。

**iOS 文件夹：开与合。** 界面只认协议 `SpringboardOpenFolder`（开合、命中测试、页、标题），只看这次显示的 `.iOSFolders` 建 15 的 `SpringboardFolderPanel` 或 iOS 的 `SpringboardIOSFolderPanel`（`SpringboardInterface.makeFolderPanel`），后者的背景再按 `.glass` 选玻璃或 15 的模糊（构造参数 `usesGlass`）。立刻撤掉面板（文件夹被编辑删掉、拖动取消、不带动画地合上）也经协议的 `removeAtOnce(springboardLayer:)`，各自把主页还原：15 恢复不透明与原大小，iOS 摘掉模糊与暗色。文件夹图标随即显示，合上途中被撤掉时还要摘掉图标上那段交叉淡入（`dismissFolderImmediately`）。被撤掉的面板记着这一点：被打断的合上动画到点后不再动主页与文件夹图标，界面这一侧的收尾也只在面板仍是当前那个时才做，免得这期间又打开的文件夹被它关掉或露出图标。

- **图层**：`folderLayer` 和 springboard 图层一样大、叠在它上面，`SpringboardIOSFolderMetrics` 的矩形在里面原样可用。它下面依次是面板的玻璃（`backgroundLayer`，一个和 `folderLayer` 一样大的 `SpringboardGlassLayer`，形状就是面板）、被 `maskLayer` 按面板形状裁切的页与页码点、标题。玻璃和遮罩是同一个形状，开合时一起动；玻璃不放进被遮罩的图层里，背板在遮罩里取不到背后的画面。主页上的暗色层 `springboardTintLayer` 挂在 springboard 图层最上面，模糊是 springboard 图层上一个名叫 `springboardFolderBlur` 的高斯模糊滤镜。页码点在面板宽度里居中（`SpringboardPagedGrids` 的 `pagerCenteringWidth`），每页 3 列（`columnCount`）。
- **打开**：文件夹图标立刻隐藏；面板的形状从图标的底板矩形长到面板矩形，两个轴各按各的比例，圆角从图标的变到面板的；当前页的每个图标从底板上对应的缩略图位置（`SpringboardFolderMetrics.thumbnailFrames(inBackdrop:)`）长到自己的格位，标题跟在图标下面。这些都用 SpringBoard 的文件夹弹簧：`CASpringAnimation` 质量 1、刚度 341.51、阻尼 36.96、曲线线性，时长取 `settlingDuration`（0.5 秒），打开在弹簧走完时结束。主页在 0.1 秒内（easeOut）模糊到半径 9、盖上灰度 0.157 的暗色、不透明度 0.25，不缩小也不变淡。面板标题、图标标题与页码点在 0.1 秒后用 0.25 秒（easeIn）淡入。角标在飞行时隐藏，打开后 0.1 秒淡回。
- **合上**：同一个弹簧从当前画面跑回底板，图标回到缩略图的位置；标题与页码点 0.1 秒内淡出，模糊与暗色 0.15 秒内退去，都不延迟。面板在 0.05 秒起用 0.1 秒淡出、文件夹图标同时淡入；0.15 秒时弹簧才走到四分之三左右，面板还比图标大不少，所以文件夹图标照 iOS 的做法从面板的大小缩回来，交叉淡化的两头每一刻都对得上（见下一条）。合上在交叉淡化结束时就算完成，把面板拿掉；图标的缩放在图标自己的图层上接着走，约 0.3 秒看上去落定，0.5 秒弹簧停。没有文件夹图标可回（所在页被重建过）时，面板与模糊一起在 0.15 秒内淡出，没有缩放。
- **合上时图标从面板大小缩回**（`SpringboardIOSFolderPanel.zoomFolderIcon`，iOS 上是文件夹图标按每个轴放大到面板、再与真面板交叉淡化，里面的小图标由 `_SBInnerFolderIconZoomAnimator` 放大）：
  - **底板跟着面板的形状**：合上开始时取面板 `maskLayer` 的呈现矩形 S0（面板形状弹簧的起点）和底板矩形 P，在图标的 `jitterLayer` 坐标里算每个轴的比例 S0 / P。底板（玻璃开时是玻璃，关时是 15 的白色方块，缩回的做法相同）、按下时的压暗层与缩略网格各挂一个 `transform` 弹簧（键 `zoomAnimationKey`），起点把 P 映到 S0，终点是自身的 transform。两边同一个弹簧、同一个起点，所以缩放中的底板每一刻都与面板的形状重合。玻璃的边缘高光与圆角跟着放大，没有单独处理。
  - **缩略图跟着面板的图标**：面板当前页第 i 个图标的图片从开始时的呈现矩形 I 弹回第 i 格缩略图的位置 T，屏幕上是 T + (I − T)·g(t)，g 是弹簧还剩的比例（这组参数的阻尼比与 1 差不到百万分之一，按临界阻尼 (1 + ωt)·e^(−ωt) 算）。第 i 格缩略图挂 `position` 与 `bounds` 的关键帧，取这个矩形在网格缩放之前该在的位置，每 1/120 秒一帧、线性插值，最后一帧是模型值。没有对应图标的缩略图随网格一起缩放。Dock 的 `ECImageGridLayer` 里的图层只加动画、不改模型值。
  - **裁剪**：缩略图会跟着图标走出网格的边界，所以缩放期间关掉网格及其里面滚动层的 `masksToBounds`；文件夹多于 9 个 App 时网格下面还排着缩略图，这些用一段透明的动画藏住；这段动画停在透明上、不自己结束，和裁剪在同一个事务里一起撤掉，因为缩放的结束要晚一帧以上才传回主线程，藏到缩放结束为止就会在那一帧露出底下整列缩略图（2026-12-20 MacBook 录屏里见过）。关掉的图层记在图标的 `SpringboardItemLayer.folderIconZoom` 上，因为缩放比面板活得长：缩放走完（事务完成回调里，且仍是同一次缩放）、文件夹再打开（`showOpen`、`animateOpen`）或面板被 `removeAtOnce` 撤下（只撤自己留下的那次）时，拿掉动画、恢复裁剪。
  - **不动的**：文件夹的标题、角标与图标本身留在原处不缩放，只有整个图标的不透明度参与交叉淡化。减少动态效果与没有文件夹图标的路径没有缩放，15 样式与打开都不变。
- **时序从哪来**：弹簧参数来自 iOS 27.2 的 `SBHFolderOpenSettings` 与 `SBHFolderCloseSettings`；时长来自 iOS 27.2 模拟器的 30 fps 录屏：面板约 0.3 秒到位、约 0.53 秒后画面不再变化，模糊头 70 毫秒就很明显，合上约 0.13–0.17 秒回到图标，标题头一两帧就淡没。暗色「白 0.157」按 `UIColor(white:)` 读成深灰，录屏里背景是变暗而不是变亮。
- **中途反转**：打开没结束就合上时，每个弹簧和淡入淡出都从呈现层上的当前值出发，用同样的键替换掉打开的动画；打开的完成回调见到正在合上就什么也不做，角标留给合上处理。
- **恢复**：再次打开时回到开着的文件夹，用 `showOpen` 直接摆成打开后的样子，主页已经模糊、盖着暗色。页码是位置里记下的显示页，按显示页数夹取；上次是在 iOS 文件夹关着时记的，就换算过来（见下文「再次打开回到上次的位置」）。入场时面板照 15 从 1.05 缩回；主页在开着「iOS 打开动画」时照常飞入，关着时跟面板一起从 1.05 缩回（见上文「再打开到开着的文件夹」）。
- **减少动态效果**：面板直接是打开后的形状，整个 `folderLayer` 在 0.25 秒内淡入淡出，模糊与暗色同样只随时间变化，文件夹图标在合上时同步淡回。
- **面板的玻璃**（玻璃开着时）：弹簧不是事务能给的曲线，所以面板不靠在事务里改 `shapeFrame` 来动，而是调 `SpringboardGlassLayer.animateShape(from:to:animation:)`，把 SpringBoard 的文件夹弹簧交给它：背板、距离场与元素的 position 和 bounds、元素的圆角，以及随形状短边变的数值型滤镜输入（`filters.glassBackground.<输入名>`，比如在 27 上，84 点的底板内折射是 −42，面板是 −60），全都挂上同一个弹簧，起点是给定的形状或呈现层上的当前值，所以中途反转照样从画面上的位置出发。背板的 `scale` 这类非数值参数在终点直接设。面板的玻璃用自己的背板组 `com.MxIris.LaunchpadAwakener.glass.folder`（`SpringboardIOSFolderPanel.glassGroupName`），不和主页上的玻璃共用：主页上的玻璃在它下面，是它要折射的东西。系统里同组的背板共用一次采样，共用时面板会不会因此看不到下面的主页，没有实测，所以分开。
- **建不出玻璃时**：`SpringboardGlassLayer` 自己退回 15 的模糊加同样的圆角（见上文「玻璃是自己搭的」），`animateShape` 改为给这层模糊的 position、bounds 与圆角挂同一个弹簧，开合动画不变。
- **玻璃关着时**：15 没有这种面板，没有现成的材质可照，所以背景直接建成上一条那层模糊（`material: .blur`），同样随弹簧开合，不记「建不出玻璃」的日志。主页的模糊与暗色、标题、页码点都不变；关着的文件夹底板此时是 15 的白色方块，合上时它照样从面板大小缩回，面板淡出、图标淡入。
- **测试**：`SpringboardIOSFolderAnimationTests` 在离屏渲染的图层树上核对起止几何、弹簧参数、淡入的延迟与时长、合上的交叉淡化、恢复与减少动态效果，以及 15 样式不受影响；第 4 步加了玻璃随弹簧动、关着的文件夹底板是玻璃、建不出玻璃时的退回、底板跟着抖动拖动悬停按下仍是玻璃四项。拆成四个开关后又加了只开 iOS 文件夹时建 iOS 面板、玻璃关时面板是故意的模糊并随弹簧开合、底板只跟玻璃走、玻璃关时合上落在白色底板上四项。中途反转的测试把图层树的 `speed` 设成 0、手动拨 `timeOffset`，在打开第 80 毫秒处合上，不依赖测试跑得多快。立刻撤掉面板的几条路（不带动画地合上、打开或合上途中撤掉、布局里文件夹没了）都核对模糊、暗色与图标上的淡入一样不剩，图标重新显示；两种样式都核对合上途中撤掉之后马上再打开，被打断的合上不会关掉新面板。合上时图标的缩放：时间停住后在 0.03、0.08、0.12、0.25 秒取呈现树，核对底板落在面板的形状上、每格缩略图落在对应图标的图片上（误差 1 点以内）、网格外的缩略图不显示、标题不动，0.8 秒时都回到静止位置；缩放走完、合上途中撤掉、缩放途中再打开（带动画与直接摆开两种）之后都核对没有残留的缩放动画、网格恢复裁剪；减少动态效果时没有缩放。

**iOS 文件夹：拖进拖出。** 交互照 15（悬停、放下、新建文件夹的视觉都不变），只有几何与存储的位置随 iOS 的面板变。拖动期间 `dragSession.pageIndex` 与 `currentIndex` 就是面板上的显示页与格号，因为面板的页本来就是显示页（每页 3×3）。分支都只问 `.iOSFolders`，与另外三项无关，15 面板的路径一行没变。

- **拖出**：`evaluateDrag` 经协议拿面板矩形（`panelFrame` 换到容器里），图标的图片离开这块 3×3 的面板就走 15 的 `leaveFolder`，哪怕 15 的通栏面板此刻仍会在它下面。翻页的边是当前页网格的左右边，网格在面板里，所以翻页区是面板边上那一条：图标还压着面板、中心已越过网格边。
- **悬停打开的文件夹**：iOS 的面板开在主页正中，被悬停打开的文件夹图标多半在它外面，拖着的图标一开始就不在面板上。15 的规则（进过面板再离开就合上）放在这里，下一次移动就会把刚打开的文件夹合上。所以 `carryDraggedItemIntoOpenFolder` 在 iOS 文件夹开着时记下图标此刻离面板的距离（`folderPanelApproachDistance`）：图标碰到面板之前，面板上的页对它不作反应（不让位、不翻页），离面板比这个距离再远半个格宽才算离开；碰到面板之后照 15 的规则。这时松手，App 照旧放进当前显示页的末尾。
- **放下的位置**：`editForDrop` 在 iOS 文件夹开着时不再用「库里第 `pageIndex` 页第 `currentIndex` 个」，而是数被拖的 App 在其他 App 里排第几：显示页上紧挨在它前面的那个 App 在其他 App 的排列（`SpringboardFolderDisplayPages(folder:leavingOut:addsEmptyPageWhenFull:)` 的 `applications`）里排第 n 个，它就是第 n + 1 个；它在这页打头时取后面那个的序号；这页只有它时是 9·显示页 + 格号（夹到末尾）。再按这个序号的显示页与格号交给 `storedPosition`，得出库里的页与序号写成 `.move`；文件夹没有库里的页时写 `.moveToNewFolderPage`。不直接用 9·页 + 格号：被拖的 App 离开原来那页后，后面各页仍按含它的排列显示，往后拖时会差一位。库里每页的容量用主网格的行数 × 列数，与布局库的配置一致。
- **拖进打开的文件夹**：悬停打开时照 15 放在当前显示页的末尾（满页时占最后一格、把原来那格挤到下一页），放下的位置照上一条换算，所以显示页跨两张库里的页时也存在看到的地方。
- **拖动时多一页**：越过最后一页继续停在边上时，15 只要这页还有别的图标就加一页；iOS 面板的显示页按库里的顺序排，只有其他 App 正好填满已显示的每一页时，新的一页才是个不同的位置，否则放在那里与放在最后一页末尾等价，就不加。
- **新建文件夹与悬停打开**：两条路都经 `openFolder`，面板按 `.iOSFolders` 建，所以快速放下后自己打开的新文件夹、悬停打开的文件夹（含悬停在 App 上新建的）都用 iOS 的开法。
- **点面板外合上**：15 在文件夹打开途中，点被面板挡住的主页图标什么也不做；iOS 面板四周的主页看得见，所以打开途中点面板外任何地方（包括模糊了的主页图标）都在松开时合上文件夹，与打开后相同。
- **测试**：`SpringboardIOSFolderDraggingTests` 在不渲染的界面上用 `handleMouseDown/Dragged/Up` 驱动：拖出 3×3 面板就离开、悬停带进来的图标要远离面板才离开、带进来的 App 放在当前显示页末尾并写到第二张库里的页、往前和往后跨显示页放下都写到看到的位置、多一页的条件、两条打开路径用 iOS 面板、打开途中点主页图标合上，以及只开 iOS 文件夹时这几条规则照旧（`dragRulesFollowIOSFoldersAlone`、`pressOnMainPageIconClosesOpeningIOSFolderWithIOSFoldersAlone`）。15 的拖动测试没有改。2026-12-18 在测试 MacBook（27.2.1）上把一个 App 从第 2 显示页拖到第 1 页的末尾和第 4 格、从面板拖到主页、把主页上的 App 悬停在关着的文件夹上等它打开再拖进面板第 2 格，读回布局库，顺序都与屏幕上一致；悬停打开后图标在面板外，往面板移动时文件夹没有合上。

**iOS 文件夹：标题与改名。** 标题是 Bold 34、左对齐，按文字宽度定宽，放不下时缩到最小 20 点（`SpringboardIOSFolderPanel.setTitle`）。点标题照 15 进入改名，编辑框照 iOS 的 `SBFolderTitleTextField` 显示编辑状态的样子（iOS 27.2 `-[SBFolderTitleTextField initWithFrame:]`，`0x1C4B4D280`：圆角矩形背景、`_setRoundedRectBackgroundCornerRadius:`，水平内缩 iPad 为 15）：

- **外观**：编辑框 `SpringboardTitleEditorLayer` 按 `Appearance` 画，15 用 `.launchpad15`（Light 28、居中、没有背景），iOS 风格的面板建框时用 `.ios`：Bold 34，从左边起；背后一块和面板一样宽的半透明白（白 0.2）圆角矩形，圆角 14（连续曲率），上下在文字行外各留 2 点，标题下方给阴影留的空白不算在内。文字从框左边 15 点起，正好落在标题文字原来的位置，进入改名时字不挪动。框的高度按完整的 34 点算：缩小过的长标题进入改名时回到 34 点，放不下就像 15 那样横向滚动、光标留在视野里，不像 iOS 那样边打边缩小。字体与对齐对本地编辑（独立版，以及辅助进程还没托管上时）和托管框一样。
- **托管框**：`SpringboardHostedTextFieldConfiguration` 多了可选的 `fontWeight`（Core Text 的字重刻度，Bold 是 0.4）与 `alignment`（`.left` / `.center`），缺省就是 15 的样子。界面按编辑框的外观填它们（`SpringboardInterface.renameFieldConfiguration`）：15 的改名框两个都不填，发出去的消息和以前一样；iOS 风格填 Bold 与 `.left`。托管框的区域在 15 是整个编辑框，在 iOS 风格是文字区左右各宽 1 点（`hostedTextAreaFrame`），和搜索框的托管区一样，辅助进程那边文字的起点因此对得上本地画的。
- **消息**：`TextInputFieldConfiguration` 相应多了可选的 `fontWeight`（`NSFont.Weight` 的刻度）与 `alignment`（`TextInputFieldAlignment`）。辅助进程照它们建 `NSTextField`（`TextInputService.fieldAppearance(for:)`），缺省时是 15 的 Light，搜索框自然对齐、改名框居中。旧的 payload 发来的 `begin` 没有这两个键，照样解得开（可选字段缺省为 nil），旧的辅助进程收到新消息也只是忽略多出的键；两边仍按「改完代码之后要做什么」同批部署。
- **测试**：`SpringboardIOSFolderRenamingTests` 打开文件夹、点标题，核对 iOS 风格的编辑框是 Bold 34、文字起点与标题相同、背景圆角 14 且半透明、和面板一样宽，托管框的配置是 Bold、左对齐、在文字区上，打字按 Return 后存进库；15 样式的编辑框仍是居中的 Light 28、没有背景，托管框配置不带新字段。`TextInputFieldAppearanceTests` 核对辅助进程照配置建框，`TextInputMessageTests` 核对新字段经 XPC 原样往返、不带新字段的旧 `begin` 解成两个字段为 nil 的配置（`decodesMessageWithoutNewFieldsAsBefore`），`TextInputHelperClientTests` 核对 payload 把两个字段带给辅助进程。2026-12-19 在测试 MacBook（27.2.1）的注入版上点开文件夹的标题改名：辅助进程托管了改名框（日志 `Hosting the rename field, 712×48`，面板宽减去两边各 15 点再各加 1 点），全选时与打字后都是 Bold、靠左、文字起点与标题相同，背后是和面板一样宽的圆角半透明底；按 Return 后标题换成新名字。这次只打了英文，拼音输入还没在 iOS 风格的改名框里验过。

**文件夹图标的底板跟玻璃走：玻璃开时每个文件夹一块玻璃底板，缩略图照 15 排。** 底板只看 `.glass`，与文件夹开成哪种面板无关：两种面板合上时缩回的都是同一套缩略图位置，底板几何本来相同。主页的格子在建出来时就带着这次的样式（`SpringboardPagedGrids` 经 `SpringboardGridSource` 把 `folderStyle` 交给它造的每个 `SpringboardItemLayer`），所以文件夹的底板与缩略图网格第一次就按这个样式建，只建一次；`putIcons` 放缩略图之前再设一遍样式，只为别处造的格子。格子样式里的玻璃项真变了（只有测试会这样），底板与网格才重建，其余三项变了不重建。玻璃关时是 15 的白色方块，完全不变。

- **底板**：`backdropLayer` 换成一个 `SpringboardGlassLayer`，frame 是底板矩形（`folderBackdropFrame`），形状是它自己的 bounds，圆角是图标的圆角。它是 `jitterLayer` 里的一个普通图层，所以跟着抖动一起晃、被拖起时随格子放大 1.1 倍搬进容器图层、有东西悬停时照 15 放大到图标的 1.1 倍并闪两下，都不需要另外处理。所有底板共用主页的背板组（`SpringboardGlassLayer.springboardGroupName`），App 的格子没有玻璃；拖着 App 悬停在别的 App 上时的预览方块仍是 15 的。
- **按下变暗**：15 给底板设一个乘色滤镜。玻璃不能这样：滤镜让底板先单独画到离屏缓冲里，离屏渲染时，这样压暗的玻璃与「压暗的背景」差 73 个色阶，而在底板上面盖一层灰 0.4、混合模式为乘法（`kCAFilterMultiplyBlendMode`）的同形状图层只差 31，接近没压暗时玻璃与背景之差（66）的四成。所以玻璃底板变暗靠这层 `plateDarkeningLayer`，缩略图网格照旧用滤镜。
- **缩略图**：玻璃开关同一套网格，只换了底板。网格是底板内缩十分之一（取整），三等分取整，每格减去 4 点间距，整体往左上挪半个间距，与 Dock 的 `ECImageGridLayer` 排的一致（`SpringboardFolderMetrics.thumbnailFrames(inBackdrop:)`）；缩略图按 15 的尺寸渲染（`thumbnailSide(forIconSide:)`）。面板合上时图标缩回的就是这些位置，所以关着的图标必须正好画在这里。不照 iOS 的小格（底板边长的 11/76、间距 3/76）缩：Mac 上缩出来的预览太小。
- **建不出玻璃时**：同样退回 15 的模糊加图标圆角。测试经 `SpringboardItemLayer.glassComponents` 换掉一个类来看退回。
- **开销**：底板一个文件夹一块，页上有多少文件夹就有多少个 `CABackdropLayer`。离屏实测一页 35 个文件夹：玻璃开时比关时多 35 个玻璃、35 个背板，图层总数从 316 增加到 421（每块玻璃比 15 的平面方块多 3 层）。在 M3 Ultra 上用 `CARenderer` 以 2 倍分辨率整屏重画 120 帧，平均每帧从 0.16 毫秒增加到 0.32 毫秒。测试 MacBook（27.2.1）当前那页只有 8 个文件夹，打开后静止时 WindowServer 的 CPU 在 15 样式下是 4.8%，四项全开的 iOS 样式下是 4.9%，Dock 都是 0.4%，看不出差别。

**捏合读原始 DockSwipe 事件，且默认不接管。** 27 的「拇指加三指捏合」由 Spotlight 进程识别，Dock 的手势系统里已经没有它，`sendLaunchAppsBrowsing` 也不在这条路上；但 WindowServer 仍把 DockSwipe 事件送到 Dock 的连接上。payload 在已有的事件 hook 里照 15 的状态机读这些事件，跟手设可见度，松手后跑 15 的 60 Hz 弹簧。Spotlight 也会响应同一组事件，所以只有 `com.apple.spotlight` 的 `trackpadAppBrowseEnabled` 为 NO 时才接管；不要用系统设置里的「更多手势」开关代替，它很可能让 HID 层不再产生捏合事件。

**抖动模式抖的是图标里的一层，不是图标本身。** 15 的图标里有一层 `jitterLayer` 装着图片、标题、文件夹的方圆与缩略图，抖动只给它加两段永远循环、叠加（additive）的关键帧动画：绕中心转 ±0.0353 弧度（约 2°），以及在四个各坐标为 0 或 −1 点的位置之间游走，周期 0.25 秒，起始相位随机且是 0.05 秒的整数倍。复刻照搬这一层（`SpringboardItemLayer.jitterLayer`）：图标本身的 position 与 transform 留给排版、拖动、放大和文件夹动画用，要是把抖动加在图标上，这些隐式动画一跑就会盖掉它。两段动画都设了 Core Animation 的私有属性 `frameInterval = 0.05`，让抖动按每秒 20 下一跳一跳地走，这正是 15 那种生硬感的来源，27.2 的 QuartzCore 里它还在。抖动是「这几页」的状态（`SpringboardPagedGrids.isJiggling`），文件夹开着时归文件夹，与 15 的 `-[ECSBPager setDeleting:]` 一致；页面重建时新格子自动带上。被拖的、正被悬停的、长按中的图标用 `isHeldStill` 暂时不抖，与 15 相同。

**图标里的高亮穿过抖动层，和背后的壁纸混合。** 选中项的高亮是灰 232/255 配「变暗」混合（plus-darker，从背后减去 23/255），由 Dock 的 `-[CALayer setMaterialControl:3 appearance:1]` 设上，这个方法在 15.5 与 27.2 里逐字节相同；拖放目标背后的方圆上也有一层「取暗」混合的灰。它们都在抖动层里，效果全靠背后的壁纸。Core Animation 的图层默认成组混合（私有属性 `allowsGroupBlending`），直接子图层的混合只在这一层里面进行，所以 15 把抖动层设成不成组（`-[ECSBItemLayer initWithScaleFactor:layoutRTL:]`，15.5 `0x100060514`）。复刻起初漏了这一项：高亮背后什么也没有，灰色原样画了出来，搜索结果与方向键选中的图标顶着一块不透明的浅灰，白色标题几乎看不见；拖放目标的方圆也成了浅灰。图标图片另放在一个成组混合的容器里（时钟的秒针也挂在这里）；图片本身不带混合滤镜，见「图标与 Dock 栏同一套样式」。离屏的 `CARenderer` 对成组混合的处理与屏幕上相同，单元测试在那里画出图层比对像素。

**收起时先交还输入，再放退场动画。** 与 15 一样：退场一开始就归还键盘焦点、事件不再拦截，正在退场的窗口另存一份，动画结束后才移出屏幕；此时再打开会先立刻结束旧的那份。点图标启动的放大淡出放在窗口根图层上，不随界面一起淡出。

**开在 Dock 所在的那块屏，显示期间 Dock 不换屏。** 15 的 Launchpad 只开在 Dock 所在的显示器上：`-[Springboard display]`（15.5 `0x100008248`）就是 `[[DockBar display] identifier]`，F4、触发角、Dock 里的图标与捏合都只切换显隐，不看指针在哪；要开在另一块屏，先把 Dock 叫过去（「显示器具有单独的空间」开着时，指针推到那块屏的底边）。复刻照做：宿主报告 Dock 所在的屏（`SpringboardHost.dockDisplayIdentifier`），`SpringboardDisplay` 取它，读不到或那块屏已不在活动显示器里时退回主显示器；窗口、壁纸、尺寸、刘海高度与预渲染的图标都按这块屏取。注入版读 `DockBar.display` 而不是 `realDisplay`：前者在换屏一开始就设好，后者要等旧屏上的 Dock 窗口撤下才跟上。`DisplayDescriptor` 的 `identifier` 单独写成一个 proxy（`DockDisplayIdentity`），不在装 hook 前的那批核对里：对不上时只是选不了屏，界面照旧开在主显示器上。其余几条也照 15：

- 显示期间 Dock 不换屏。指针推屏走的是 `-[DockVisibility forceDockOntoDisplay:]`，15 的这个方法（`0x1000551AC`）在 Launchpad 可见时直接返回；26 与 27 只剩「stack 展开」那一条检查（27.2 `0x100035694`），所以 payload 替换了它，显示时不转给 Dock。这个 hook 单独成一批，在打开与接管事件的主批装好之后再装：哪天它对不上，只是显示期间 Dock 又能换屏，界面照常可用。
- 显示器插拔、改分辨率或改排列，立刻不带动画收起：15 的重配置回调（`sub_10010CEB4`）也是不管哪块屏变了都先收起。复刻用 `CGDisplayRegisterReconfigurationCallback`，两版共用。
- 失去键盘焦点就收起（`-[Springboard lostKeyFocus:]`，`0x10009262C`）。窗口服务器给持有键盘焦点的进程发 CGEvent 类型 21，字段 64 是一个码；15 对 0x1000、0xF102 收起，对 0x4000 不收，搜索框有焦点或有字、正在改名、删除确认开着时也不收（`SpringboardKeyFocus`）。27.2 的 `handleMachMessage:size:` 把每个事件都交给 `handleDockBarEvent:type:`，所以已有的事件 hook 收得到；26.6.2 只在调度中心截获事件时收不到。这几个码 Apple 没有命名，27.2 的 Dock 自己的用法（`-[DockBarNotificationEventHandler handleNotificationEvent:type:]`，`0x1000852A0`）显示 0x1000 是失去焦点、0x4000 是焦点交给了字段 73 里的那个进程。删除确认由辅助进程弹，弹出时它会把键盘拿走，所以那条例外照搬是必要的。
- Dock 换屏后按新屏的尺寸预渲染图标。图标缓存按像素尺寸分开存，换到尺寸不同的屏时，不预渲染的话第一次打开会先露出 15 留下的旧图标。`forceDockOntoDisplay:` 只是把换屏排进主队列（27.2 与 26.6.2 都是 `dispatch_async`），所以替换实现转给 Dock 之后再往主队列排一个块，轮到它时 `DockBar.display` 已是新屏；没有为此再替换 `-[DockBar setDisplay:]`。显示器重配置后等 1 秒、Dock 安顿好再渲染。

**再次打开回到上次的位置，靠收起时记下来，不是靠留着界面。** 15 的 Launchpad 在 Dock 的整个生命周期里只建一次，收起时只清掉搜索、选中与抖动模式，不动页码，也不关文件夹，所以再打开还在原处。复刻每次打开都重建窗口与界面，于是收起时记下 `SpringboardPosition`（主页的页号，开着的文件夹及其页号），下次打开时先不带动画地摆好，再放进场动画；文件夹开着时进场缩放的是文件夹面板，主页停在 0.95，与 15 相同。几条细则：搜索结果按进入搜索前的页记，因为 15 在退场后清空搜索、无动画回到那一页；正在关闭的文件夹和拖动中还没存进库的文件夹按已关闭记；期间布局变了，文件夹还在就在它现在所在的那页打开，页数少了就退到最后一页，文件夹没了就只回到那一页（`resolved(in:style:)`）。文件夹的页号连同记下它的样式一起记（`OpenFolder.pageStyle`），只看其中的 `.iOSFolders`：关着时数的是库里的页，开着时数的是显示页。两次打开之间切换了 iOS 文件夹，就换算成另一种页里含着原来那页第一个 App 的那页；原来那页已经不存在或是空页时，从文件夹的第一页打开。只改了玻璃、角标或打开动画时，页码原样保留。位置只在内存里，Dock 重启后回到第一页，与 15 相同。

**点 Apps 图标关掉 Launchpad，靠时间先后认出这次点击。** 15 的 Dock 点任何图标都先收起 Launchpad 再执行图标的动作，唯独 Launchpad 图标例外，它自己的动作就是切换。27.2 的 Dock 不告诉 payload 点的是哪个图标，所以点 Dock 一律先收起；而 Apps 图标的动作经 `-[WVExpose exitAndDoWork:]` 排到主队列的下一轮才调 `sendLaunchAppsBrowsing`，那时界面已经收起，于是又被打开，看起来就是「点 Apps 只会打开」。现在点 Dock 收起时记下时刻，此后 0.5 秒内到达的「打开 Apps」请求算作这次点击的，不再打开（`SpringboardEntry`）。没有照 15 按图标类型豁免：那要再依赖 Dock 的命中测试与图标类型两个接口，新构建上多两处可能对不上。代价见「已知降级」。

**运行中 App 的角标：读 LaunchServices 的 `StatusLabel`，显示期间每秒重读，因为它改了不发通知。** App 设 `NSDockTile.badgeLabel` 时，AppKit 除了经 `CoreDockSetProcessLabel` 告诉 Dock，还把它写进自己的 LaunchServices 信息，键是 `StatusLabel`，值形如 `{label = "3"}`，没有特殊权限的进程也读得到别的 App 的。`RunningApplicationStatusLabels`（`SpringboardCore/System/`）是两个宿主共用的这一路角标来源（Dock 的 type 0）：界面显示时先读一遍，作为整组替换报出去；之后每隔 `rereadInterval`（默认 1 秒，测试里注入 50 毫秒）在主线程之外重读，只报变了的；`stop()` 取消重读，之后不再回报。bundle ID 一律转小写，空字符串当作没有角标，同一个 bundle ID 有几个进程时取第一个有角标的。全扫一遍很便宜：本机（27.2.1）185 个进程首次约 22 ms，之后 5–8 ms。

本来打算订阅 LaunchServices 的变化通知，实测走不通。在 27.2.1 与 26.6.2 上订阅 0x100–0x4FF 的全部通知码，再从另一个进程改自己的 `StatusLabel`（直接调 `_LSSetApplicationInformationItem` 与设 `NSApp.dockTile.badgeLabel` 各一次），监听方一条也没收到，`lsappinfo listen +all` 也一样；同一时段别的键（`LSStoppedState`、`LSPersistenceSuppressRelaunchAtLogin`）的 KeyAdded（0x221）照常到达，值也确实写进去了——进程退出时的 death 通知里带着它，`ChangeCount` 每改一次加 1。原因在 launchservicesd 改键的函数里（27.2.1 的 `/System/Library/CoreServices/launchservicesd`，arm64e 切片 `0x10000b08c`）：键不在它自己那张「特殊键」表里时，`+0x4f8` 改完值就在 `+0x4fc` 跳到结尾，只打一条 `Item is not a special type, so just changing value in fInfo`，发 0x220–0x223 的代码在 `+0x564` 之后，走不到。App 启动与退出（0x101、0x102）照常广播，但没用上：全扫已经够便宜，不必另维护一份 App 名单。探针留在开发机的 `/tmp/probes/ls-status-label/`（`probe3.m` 一收一发对照，`probe4.m` 订阅全部通知码，`probe5.m` 全扫计时，`probe6.m` 给自己设 bundle ID 与角标再读回），`/tmp` 重启即清。

用到的四个函数都在 SDK 的 `LaunchServices.tbd` 里，声明在 `LaunchpadAwakenerPrivateInterfaces` 的头文件，`LaunchpadAwakenerSpringboardCore` 因此链接 CoreServices。签名是对着 27.2.1 的反汇编与背后 C++ 函数的 mangled 名读出来的，再用探针在 27.2.1 与 26.6.2 上实际调用过：

- `CFArrayRef _LSCopyRunningApplicationArray(LSSessionID)`：`LSSessionID` 是 `int`，-2 是调用者自己的会话；数组里是 `LSASNRef`。
- `CFTypeRef _LSCopyApplicationInformationItem(LSSessionID, LSASNRef, CFStringRef key)`：键 `StatusLabel` 与 `CFBundleIdentifier`；应用或键不存在时返回 NULL。
- `OSStatus _LSSetApplicationInformationItem(LSSessionID, LSASNRef, CFStringRef key, CFTypeRef value, CFDictionaryRef *newInformation)`：只有测试用它给测试进程自己设角标。没在 LaunchServices 登记过的进程返回 -600。
- `LSASNRef _LSGetCurrentApplicationASN(void)`：没登记过的进程拿到占位的 `{0x0-0x2}`。测试进程要先 `NSApplication.shared` 才算登记——登记成没有 Dock 图标的后台 App；`swift test` 的测试进程没有 bundle ID，测试会给它设一个。这组测试在 CI 上跳过：没人确认过 GitHub 的 runner 会给测试进程登记。
- 订阅通知的三个函数没用上，签名也记在这里，免得下回重读：`const void *_LSScheduleNotificationOnQueueWithBlock(LSSessionID, CFTypeRef ASN 或 ASN 数组或 NULL, dispatch_queue_t, block)`，block 是 `void (^)(uint32_t code, double time, const void *data, LSASNRef, LSSessionID, const void *notificationIdentifier)`，`data` 是 `CFDictionary`；`OSStatus _LSModifyNotification(const void *identifier, unsigned long addCount, const uint32_t *addCodes, unsigned long removeCount, const uint32_t *removeCodes, CFTypeRef, CFTypeRef)`，通知码 4 字节；`OSStatus _LSUnscheduleNotificationFunction(const void *identifier)`。

**通知中心的角标（注入版）：hook Dock 收消息的两个方法，先交给 Dock，再抄一份；payload 加载后请 usernoted 重发一遍。** usernoted 经 `com.apple.usernoted.dock` 把每个 App 的角标数（`message_type` 1，`bundle_identifier` 与 `badge_count`，0 表示清掉）和「关掉角标的 App」集合（`message_type` 2，`bundle_identifiers`）发给 Dock；它只认签名为 `com.apple.dock` 的对端，也只给当前唯一的那条连接发，payload 另开连接会把 Dock 自己的顶掉。Dock 收到后只把数量交给 Dock 栏里匹配的格子，不留按 bundle ID 的表。所以 `DockNotificationBadgeHooks`（`PayloadCore/Integration/PayloadHooks.swift`）替换 `-[DockNotificationCenterBadgeConnection _handleDockBadgeSet:]` 与 `_handleDisabledBadgesSet:`：先 `callOriginal` 让 Dock 照常处理，再把 XPC 字典里的 bundle ID（转小写）与数量、关掉的集合抄进 `DockNotificationBadges`（`PayloadCore/Host/`）。Dock 的这条连接在 26.0 到 27.2 的每个构建里都以主队列为目标队列，所以两个处理方法都跑在主线程上；hook 在收到消息的线程上读出字典，只把普通的值交给主 actor，不在主线程时才排到主队列。数量存成不带分隔符的十进制数字，文件夹才加得起来；Dock 自己显示时用 `NSNumberFormatter` 的十进制样式（带千分位）。

hook 装好后，payload 在主队列上对 Dock 现有的实例调一次 `_send_connection_authentication`：usernoted 每收到一次认证，就先回发关掉角标的集合，再把角标 ≥ 1 的所有 App 逐个发一遍，Dock 在 payload 到来之前早就收过的也就都补上了。这个方法不看 `_connection` 是不是 nil 就往上发，nil 时 Dock 会崩，所以先按名字读这个 ivar（先在对象自己的类上核对类型编码是 `@"NSObject<OS_xpc_object>"`，不按偏移读），nil 就不发；实例本身按类从 `__DATA,__common` 里认出来（`DockBarReference.notificationCenterBadgeConnection`，26.0 到 27.2 每个构建都在这一节，27.2 是 `0x100329BB0`，26.6.2 是 `0x100487FE8`），找不到也不发。这两种情形都不用补：实例没建或连接没开，说明 Dock 还没认证，等它认证时 usernoted 发来的一切都会经过已经装好的 hook。重发只做一次。

`DockBadgeSource`（`PayloadCore/Host/`）是注入版交给界面的角标来源（`DockSpringboardHost.badgeSource`，整个 Dock 进程只有一个）：开始时启动 `RunningApplicationStatusLabels`，再把已经抄到的关掉集合与全部数量一次报出去，之后每有变化就报一次，停止时两边都停。两个 hook 自成一批（`PayloadHooks.badgeDescriptors()`），在 Dock 栏图标那批之后原子安装；对不上时整批不装、留一条日志，界面只显示运行中 App 自己设的角标。用到的两个方法、`_send_connection_authentication` 与 `_connection` 的编码在 26.0 到 27.2 的 17 个 Dock 二进制的 Objective-C 元数据里完全相同（`v24@0:8@16`、`v16@0:8`），记在 `DockSignatureTests`。

**通知中心的角标（独立版）：只读 usernoted 的数据库，关掉的按 usernoted 的设置算。** 独立版收不到 usernoted 发给 Dock 的消息，改读它存数量的库（`~/Library/Group Containers/group.com.apple.usernoted/db2/db`），盯着 `db-wal` 的变化重读；「关掉角标的 App」照 usernoted 的算法从它群组容器里的设置算（允许通知 `flags & 0x2000000`、标记图标 `flags & 0x2`、授权 `auth & 0x1`，三条都成立才显示）。不读 `com.apple.ncprefs`：26 起它不再更新。细节见[独立版实现说明](StandaloneLaunchpad.md)「通知中心的角标读 usernoted 的数据库」。

**15 的角标（「iOS 角标与秒针」关着时）：照 15.5 的 `ECSBItemLayer` 放，注入版用 Dock 自己的 `ECStatusLabelLayer` 画。** 15.5 的图标有一个 `statusLayer`，就是 Dock 栏格子上那个 `ECStatusLabelLayer`：`-[ECSBItemLayer setStatus:]`（15.5 `0x100021638`）在第一次有角标时 `initWithMaxSize:128 scaleFactor:<图标的倍率> rightToLeft:<全局>` 建一个、加到 `jitterLayer` 的最上面（有下载进度条时插在它下面），角标没了就移除；`-[ECSBItemLayer layout]`（`0x100020A14`）每次都用图片的 frame 调 `layoutForFrame:`，所以角标跟着图标抖动、跟着拖动走，抖动与拖动时都不藏。文件夹图标没有自己的 `layout`，同样按整个图标的框放，不是按缩小的方块。复刻的 `SpringboardItemLayer.statusLabelLayer` 照此放在 `jitterLayer` 里、图片组（`imageGroupLayer`）之外，按图标静止时的 `iconFrame` 布局；图层经 `SpringboardLayerFactory.makeStatusLabelLayer(scaleFactor:appearance:)` 拿，标签与位置经 `setStatusLabel(_:of:in:)` 设。

角标的大小与位置都在 27.2 的 `ECStatusLabelLayer` 里，按「图标 128 个单位宽」算好再缩放到实际图标上：`_renderBadgeImage`（`0x1000103D4`）用 `CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 25)` 量文字，超过 128 × 1.01 = 129.28 就从中间截断（截断符是 Dock 本地化的 `ellipsis`），图片宽 max(文字宽 + 20, 54)、高 54，文字居中、单独一个「1」左移 1 个单位；背后的红色胶囊比图片窄 4、高 50，两端是半圆，下面垫两层阴影（不透明度都是 0.2，半径 3、向下 1，与半径 1.75、不偏移）。位置由描述的默认定位决定（`initWithDefaultPositioningAndString:` → `-[ECStatusLabelDescription normalizedBounds:normalizedCenter:]` `0x1000487F0` 的第 1 种）：以图标右上角 (1, 1) 为中心，再推回 (0, 0, 1.01, 1.02) 这个框里，所以角标的右缘最多伸出图标 1%、上缘 2%；`layoutForFrame:`（`0x1000101BC`）把归一化的框乘上图标的框、每一项四舍五入（`0x1000A1A28`）。64 点的图标上一位数的角标是 27 × 27，左下角在图标的 (38, 38)。这些在 26.0 到 27.2 的 17 个 Dock 构建里签名都一样：`initWithMaxSize:scaleFactor:rightToLeft:` `@32@0:8d16f24B28`、`setLabelDescription:` `v24@0:8@16`、`layoutForFrame:` `v48@0:8{CGRect=…}16`、`initWithDefaultPositioningAndString:` `@24@0:8@16`，记在 `DockSignatureTests`。

颜色由 Dock 自己读 `DockGlobals` 定（`updateBadgeColor` `0x1000A1AE0` 定胶囊，`_renderBadgeImage` 定文字）：默认与深色图标样式下胶囊是 sRGB (1, 0.2314, 0.1882, 0.92)，开了增强对比度或降低透明度时变成不透明的 (1, 0.259, 0.212)，深色 Dock 下再暗成 (0.843, 0, 0.082)，文字白色；透明样式（2、3）胶囊白、文字灰 0.35；着色浅色（4）的胶囊是着色亮度 −0.5 后再叠 90% 的白，文字是着色亮度 −0.5；着色深色（5）的胶囊是着色亮度 +0.1，文字是着色经 plus-darker 0.55。独立版的等价图层照这张表画，见[独立版实现说明](StandaloneLaunchpad.md)。

**数字怎么写照 15 与 Dock。** App 自己设的角标原样显示；通知中心的数量照 `_handleDockBadgeSet:`（27.2 `0x1000AE13C`）用 `NSNumberFormatter` 的十进制样式写，带当前地区的千分位（`BadgeLabelStore.displayLabel(forBundleIdentifier:)`）。文件夹显示里面所有页上 App 的纯数字角标之和，照 15.5 的 `-[LPGroup _recalculateStatusLabel]`（`0x10000EE18`）用 `-[NSNumber description]` 写成不带分隔符的数字（`folderCount(forBundleIdentifiers:)`）；15 拿已经带了千分位的字符串去加，「1,250」这样的会被漏掉，复刻存的是数字，不会漏。

**界面显示期间角标来源一直开着，收起时停掉。** `SpringboardController.show` 建好界面就调 `SpringboardInterface.startBadges(from: host.badgeSource)`，`tearDown()` 里停掉；来源报来的更新合进界面自己的 `BadgeLabelStore`，再按变了的 bundle ID 只更新对应的图标、以及装着它们的文件夹（主页、打开的文件夹、正被拖着的与拖动留下的空位里的图标都算）。图标的格子每次填好时也按当时的表放一次角标。最后启动来源的界面才有资格停它：收起后才拆掉的旧界面不会停掉新界面刚启动的来源。

**文件夹开合的缩略图动画期间，里面第一页的角标先藏起来。** 15.5 的 `-[ECSBGroupLayer _showItemElements:]`（`0x10004D07C`）在文件夹开始打开（`prepareForAnimatedShow`）与开始合上（`GroupLayer_animatedHideBlock` `0x10004E63C`）时不带动画地把第一页各图标 `statusLayer` 的不透明度设成 0，打开完成后（`0x10004E2C0`）与页码点一起在 0.1 秒里淡回 1。复刻的 `SpringboardItemLayer.showsStatusLabel` 在 `SpringboardFolderPanel` 的同样三处设。主页上那个文件夹图标在开合期间整个是透明的，它的角标随它一起淡出淡入。

**Dock 的这几个方法不在启动前的整批核对里。** `ECStatusLabelLayer` 与 `ECStatusLabelDescription` 的 4 个方法单独成一张清单（`DockLayerFactory.statusLabelMethods`），第一次建角标时核对；对不上时 `makeStatusLabelLayer` 给 nil，只是不显示角标，并留一条 `The Dock's badge layer is missing or changed (…)`；这时图标也不记下标签（`statusLabel` 为 nil），自检的计数与屏幕一致，文件夹的合计照旧从角标来源算、不受影响。开发构建的离屏自检会启动宿主的角标来源，5 秒后写一行 `Self-check: badges: N of M item(s) show a badge: …` 再拆掉界面；自检时若已有界面正显示着、来源在它手里，自检不去接管（接管了，那个界面就收不到更新，5 秒后来源还会被自检停掉），只写一行 `Self-check: a springboard showing has the badge source; badges not counted`。

**开着「iOS 角标与秒针」时的角标：照 iOS 27.2 的 `SBIconBadgeView` 自己画，两个宿主共用，不经工厂。** 角标与秒针只看 `.iOSBadges`，与另外三项无关：`SpringboardInterface.putBadge` 选文件夹和的写法、`SpringboardItemLayer.setStatusLabel(_:style:…)` 选哪种角标、`putClockSecondHand` 加不加秒针、`SpringboardPreferences.showsClockSecondHand(style:in:)` 读不读插件的偏好，都只问 `style.contains(.iOSBadges)`；两种文件夹面板里的 App 角标也照这一项画，所以 iOS 面板里可以是 15 的角标，15 的通栏面板里也可以是 iOS 的。按组合的测试：`SpringboardBadgeLayerTests` 核对只开这一项就是 iOS 的角标、带千分位的文件夹和与扫动的秒针，这一项关着时不论另外三项都是 15 的角标、不带分隔符的和、没有秒针，打开的 iOS 面板与 15 面板里的角标也照这一项（`drawsIOSBadgeWithIOSBadgesAlone`、`drawsHostBadgeWhenIOSBadgesIsOffEvenWithIOSFolders`、`groupsFolderBadgeDigitsOnlyWithIOSBadges`、`sweepsSecondHandOnlyWithIOSBadges`）；`LiveIconRendererTests` 核对插件的秒针偏好只在这一项关着时生效（`honoursPluginSecondHandPreferenceWhenIOSBadgesIsOff`）。`SpringboardBadgeLayer`（`SpringboardCore/Interface/`）本身就是那个圆，文字画进一张和角标一样大的图放在子图层里：直径 26 点，右缘伸出图标右缘 11 点、上缘高出图标顶 11 点；宽 max(文字宽 + 12, 26)；字是系统字体 16 点常规体，只有一个字符时用等宽数字（`kNumberSpacingType` 的 `kMonospacedNumbersSelector`），文字超过 65 点从中间截断（截断符「…」）。颜色按图标样式：默认浅色、深色是 UIKit 的 `systemRed`（浅 (255, 59, 48)，深 (255, 69, 58)）配白字；透明是白底配黑色 0.65 的字；着色浅色的底是着色色亮度 −0.5 再叠 90% 的白，字是着色色亮度 −0.5；着色深色的底是着色色亮度 +0.1，字是黑色 0.55；着色样式没拿到着色色时退回红色。着色色来自宿主的 `SpringboardIconStyle.tintColor`：注入版取 Dock 自己的 `IconAppearance` 描述符（`ISImageDescriptor.tintColor`，和 Apps 格子的图标用的是同一个），独立版取自己建的描述符；下文秒针的着色色同样从这里来。和 Dock 的角标不同，增强对比度与降低透明度不改它的颜色。出现与消失是 0.01 ↔ 1 的缩放，用 SpringBoard 那个 0.34071 秒、阻尼比 0.9 的动画器，按飞入动画的换算（`SpringboardFlyIn.springAnimation`）变成 `CASpringAnimation`；消失时先从图标上摘掉记录、缩完再移除图层；数字变化时整枚角标交叉淡化（`CATransition` 的 fade，Core Animation 一律存在 `kCATransition` 键下）。只有角标来源报来的单个变化才带动画；来源启动时发的整组报告（带 `replaceAll` 的那次更新）与填格子时放的角标直接出现，免得每次打开都满屏弹出。

SpringBoard 的这些数字是给 60–76 点的图标定的；Mac 上的图标框（`iconFrame`，常见屏幕上 96–104 点）里，App 图标的圆角方块只占 1024 里的 824（IconServices 按 1024 像素渲染时钟的图标，不透明区从第 100 到第 923 像素），约 77–84 点。所以角标量的是这个方块（`SpringboardItemLayer.iconShapeFrame(forIconFrame:)`），文件夹量的是它的磨砂方块；所有尺寸（直径、外伸、留白、字号、截断宽度）乘以「方块边长 ÷ 64」，让角标与图标的比例和 iPhone 上一样。iOS 自己在 83 点的 iPad 图标上只放大到 27 点、字号 18.5，比例更小；这里取的是 iPhone 上的比例，Mac 上看着嫌大时改这个除数即可（`SpringboardBadgeLayer.referenceIconSide`）。角标的位置按屏幕像素取整。数字照 iOS：通知中心的数量带千分位，文件夹的和也带（`BadgeLabelStore.folderLabel(forBundleIdentifiers:)`），这一项关着时文件夹的和仍不带。图层位置与 15 的角标相同：在 `jitterLayer` 上、图片组之外，文件夹开合时同样经 `showsStatusLabel` 藏起。界面的样式每次打开定一次，同一个图标换了这一项时（只有测试会这样）另一种角标图层被换掉，另外三项变了不换。图标外观变了，两种角标都就地换色：`SpringboardItemLayer` 记着上次给角标的外观，外观一变，iOS 角标照上面的规则换底色与字色，15 的角标经宿主的 `setAppearance(_:ofStatusLabelLayer:)` 交给图层工厂——独立版复刻的 `ECStatusLabelLayer`（`ReplicaStatusLabelLayer`）换胶囊的颜色并重画文字，Dock 自己的那枚随 Dock 的设置自己变，Dock 这一侧什么也不做。


**日历的实时图标：照 CalendarUIKit 的做法在本进程拼出当天的图，不加载 CalendarUIKit；缓存按「哪一天」分，换天时重画。** 15 的日历图标来自日历的 Dock 图标插件（`Calendar.app/Contents/Resources/Calendar.docktileplugin`），插件的 `-[CalDockImageView drawRect:]` 调 CalendarUIKit 给 `ISIcon` 加的分类方法 `initWithDate:calendar:format:`（format 传 0），得到一个 `CUIKIcon`。CalendarUIKit 一加载就把 AppKit、SwiftUI、EventKit、MapKit 等三十来个框架带进进程，而布局一预取就要画日历图标，等于每次注入都把它们带进 Dock，所以复刻不用它，照它在 26 与 27 上的做法自己拼（`LiveIconRenderer.makeCalendarImage(for:calendar:descriptor:)` 与 `CalendarIconText`，`SpringboardCore/System/`）。描述符与其他图标同一个，图标样式（浅色、深色、透明、着色）跟着一起变。下面的数都出自 27.2.1 的 `-[CUIKIcon prepareImagesForImageDescriptors:]` 与 `CUIKDefaultIconGenerator`；26.6 的同名函数除下文标出的一处外完全相同。

- **语言：跟系统走，不跟宿主走。** 星期名、日期数字、星期用全称还是简称、数字的字号，都按日历的 locale 定；这个 locale 由 `LiveIconRenderer.calendarInSystemLanguage(_:preferredLanguages:userLocaleIdentifier:)` 给出，等于 Foundation 替「本地化了系统全部语言的宿主」算出的 `Locale.current`：从用户的首选语言（`Locale.preferredLanguages`）里挑第一个系统有本地化的（拿 CalendarUIKit 的本地化列表比，它带系统的全部语言），套在用户在系统设置里定的 locale（`AppleLocale`）上，只换语言与文字，地区、日历、地区覆盖这些照留；用户选的数字系统在新语言里也有、又不是新语言的默认时才留（`CalendarIconText.systemLocale(preferredLanguages:userLocaleIdentifier:localizations:)`）。Dock 本地化了全部语言，它的 `Calendar.current` 本来就是这个 locale，注入版画出来与以前一样；独立版只带英文，系统语言是中文时它的 `Locale.current` 是 `en_CN`，以前照它写「Sat」、读英文的字符串表，现在与注入版一样写「周六」。`CalendarIconLanguageTests` 守着：喂首选语言、用户 locale 与宿主的本地化，核对中文写「周六」、韩语与阿拉伯语用全称、阿拉伯语用本地数字而用户选了西方数字时照用、系统没有的语言让给下一个；还拿 Foundation 自己的 `+[NSLocale _currentLocaleWithBundleLocalizations:disableBundleMatching:]` 在本机设置下对照几组本地化，确认算法一致（这条只在 Foundation 有那个私有方法的系统上跑，没有时跳过）。与 `CUIKIcon` 逐像素比的测试照旧：测试进程里的 CalendarUIKit 按进程的语言读字符串表，所以那条测试把「全称还是简称」按进程语言传进去。
- **画布**：文字画在 `-[IFIconSpecification imageSpecificationForSize:scale:]` 给描述符的尺寸与倍率上（64 点 @2x 的请求给的是 128 点 @2x），位图是 Generic RGB、alpha 在前，整张画布只画一行字；用 `IFImage`（倍率取描述符的）包进 `ISIconLayerElement`，IconServices 把它拉满整个图标。尺寸都按画布高度的 1/1024 计。
- **星期**：系统字体 Semibold 204/1024，基线在上方 300/1024 处，左右各留 34/1024，单行。用日历语言的独立格式星期名（`DateFormatter`，`formattingContext = .standalone`）：CalendarUIKit 自己的字符串表里键 `ccc` 的值是 `cccc` 的语言（阿拉伯语、韩语、越南语、匈牙利语）用全称，其余用简称；26 与 27 上不转大写。复刻按同样的键读 CalendarUIKit 框架目录里的字符串表（`Bundle(path:)` 只读资源，不加载代码），读的是日历语言那一份（`localizedString(forKey:value:table:localizations:)`），不是宿主进程的语言。全称缩到 0.8 倍仍放不下时换简称。放不下时 AppKit 会缩小字号：从 1 倍起每次减 1/160 试，字号四舍五入到 0.25 点，取第一个宽度不超、排出来的行高（升部取整加降部，21 点及以下降部向上取整、以上四舍五入）不超过「升部加降部」原值的倍数，到 0.8 附近再对半试两次；最小 0.8 倍，再放不下就截断。这套规则是在 27.2.1 上对照 `NSStringDrawingContext.actualScaleFactor` 一个个量出来的，所以就算字够窄，16、24、32 与 512 点的画布上星期也会缩一点。颜色：浅色外观红 `(1, 0.2196, 0.2353)`、深色 `(1, 0.2588, 0.2706)`、着色外观浅灰 `0.8196`（都是 sRGB）；日历语言的地区是日本或韩国时浅色黑、深色白。
- **日期数字**：`.SFSoftNumeric-Regular` 638/1024（日历语言是马拉雅拉姆语或泰米尔语、且数字是本地写法时 496 或 596；CalendarUIKit 看的是当前 locale，在 Dock 里两者相同），用 `CTFontCreateWithNameAndOptions` 建、选项 `0x20000` 照抄；基线在上方 850/1024 处，水平居中，`4`、`14` 左移 1 像素、`20`、`29` 右移 1 像素。数字由日历语言的 `NumberFormatter` 写，数字系统是 `arabext` 时文字语言标成 `ur`。颜色：浅色黑，深色与着色白。
- **基线的取整**：CalendarUIKit 用 AppKit 在「基线减升部」处画字，AppKit 把行内基线放在矩形顶端往下「升部四舍五入到整点」处，所以实际基线比要的偏上或偏下不到半点；复刻用 Core Text 画在同样的位置（`drawnBaseline(_:font:)`），不这样取整时星期会差 1 像素。
- **分层**：星期一组、数字一组，按星期在下、数字在上交给 `-[ISIcon initWithTypeIdentifier:layerGroups:]`，类型是不带日期的 `com.apple.application-icon.calendar.base`。两个元素不透明度都是 1、都开 `hasEffects`；数字在外观 1、2 下填白，星期在外观 2 下填 `IFColor` 系统色 13。数字组开高光、不合并子高光、阴影 0.5、样式 1；27 上高光位置 1、半透明 0.2，26 上半透明 0.3、外观 1 与 2 下 0.5。星期组不开高光、阴影样式 1、外观 2 下样式 0；27 上阴影 0.125、外观 0 下 0.05，26 上 0.5 与 0.3。「27 上」指 CalendarUIKit 的 `CUIKCalistogaIconEnabled`：`ISIconLayerGroup` 响应 `specularPlacement`（26.6 没有）且 SwiftUI 的特性开关 `Calistoga` 开着（`_os_feature_enabled_impl`）；26.6 的 CalendarUIKit 没有这个判断，只有「26 上」那一套。

保真度由 `CalendarIconCompositionTests` 守着：在测试里加载 CalendarUIKit 画同一天的 `CUIKIcon`，与复刻的图逐像素比，覆盖六种图标样式、IconServices 会给的 14 种画布（16、18、24、32、128、256、512 点，@1x 与 @2x）以及日、韩、埃及阿拉伯、法、泰米尔、缅甸、希腊、马拉雅拉姆语的一周七天，共 156 张，任一通道差都不超过 5/255（门限 6）。同一组里还有一条先跑的测试确认画日历图标之后测试进程里没有 CalendarUIKit。

`SpringboardIconProvider` 认出日历的 bundle ID（`com.apple.iCal`，不分大小写）时，缓存键里多一项「显示的内容」：日期在当前日历里的年月日，加上日历种类、时区与语言（`LiveIconRenderer.calendarContent(for:calendar:)`）。同一天里的请求都命中缓存；换了天、时区或语言，键变了就重画。重画期间先拿前一天的图顶着，不退回 15 缓存的旧图，新图出来后经 `iconDidBecomeAvailable` 换上，旧的那张从缓存里删掉。拼不出时（描述符的外观不是 0、1、2，或 IconServices 不出图）退回 App 自己的静态图标，并留一条 `No live icon for … the static icon stands in`；这一天之内不再重试，换天后再试。

**时钟的实时图标：照时钟的 Dock 图标插件拼出带指针的图，缓存按「几点几分」分，每个整分重画。** 26 与 27 的时钟插件（`Clock.app/Contents/PlugIns/ClockDockTile.docktileplugin`）不画位图，而是拼一个分层图标：从插件自己的 `Assets.car` 取 `HourHand`、`MinuteHand`（1024 像素见方、黑色、指向 12 点、以图片中心为轴）与 `Secondhand`，把整张图顺时针转到时刻的角度，用 `IFImage`（倍率 2）包进 `ISIconLayerElement`（不透明度 0.95；外观 1、2 下不透明度 1、填白），每根指针一个 `ISIconLayerGroup`（阴影 0.125、样式 1、不要高光），按时、分、秒的顺序交给 `-[ISIcon initWithTypeIdentifier:layerGroups:]`，类型是表盘 `com.apple.application-icon.clock.base`，当前语言用阿拉伯–印度数字或天城文数字时换成 `….arab`、`….deva`（插件经 `IntlUtility` 取数字系统、再看这个类型有没有声明；复刻经 `Locale.numberingSystem` 取，同样只在 `UTType` 有声明时才换）。「当前语言」与日历图标一样指系统语言，不是宿主的：数字系统取自 `LiveIconRenderer.systemLocale(preferredLanguages:userLocaleIdentifier:)`（`clockFaceTypeIdentifier(preferredLanguages:userLocaleIdentifier:)`），只带英文的独立版在阿拉伯语、印地语系统上也画本地数字的表盘，由 `LiveIconRendererTests` 的 `picksClockFaceInSystemLanguage` 守着。复刻照这个做法在本进程拼（`LiveIconRenderer.makeClockImage(hour:minute:second:descriptor:)`），描述符与其他图标同一个，所以六种图标样式都跟着变，透明与着色样式出来的同样是给合成滤镜用的底图。角度：时针 (时 mod 12)·π/6 + 分·π/360，分针 分·π/30 + 秒·π/1800（不显示秒针时秒取 0），秒针 秒·π/30。

SpringboardCore 不链接 AppKit，指针图不经 `NSBundle imageForResource:`，而是用 CoreUI 的 `CUICatalog` 直接读插件的 `Assets.car`：时针与分针只有一份，用 `imageWithName:scaleFactor:` 取；秒针分浅色、深色两份，不指定外观时拿到的是一张灰色的，所以用 `imageWithName:scaleFactor:appearanceName:` 取浅色（橙色）那份，深色与着色外观下 IconServices 本来就把指针填成白色。**CoreUI 给的图在第一次画时才解码，靠的是目录里的 rendition；目录一释放再画就抛 `unknown pixel format 0 rendition '(null)'`**——27.2.1 的独立版里第一次自检就因此崩过，开发机 27.2 上的单元测试怎么也复现不出来。所以读出来后趁目录还在立刻画进自己的位图，之后只用这份拷贝（`ClockHandImages.load(fromAssetCatalogAt:pixelSide:)`，整个进程只读一次）。拷贝缩到 256 像素见方：时钟图标最大画到 256 像素（图标边长最多 128 点，`SpringboardMetrics.maximumIconSide`，Mac 的屏幕最多 2 倍），三根 1024 像素的指针会在 Dock 里常驻约 12 MB，缩完约 0.75 MB。IconServices 把图层里唯一的那张图铺满整个图标，不论它多大，所以 `IFImage` 的倍率照旧写 2（写成 1 以下就什么也不画）。和用 1024 像素指针画的比，128 点 @2x 上逐字节最多差 58，差 32 以上的约 200 字节（26 万字节里），都在细的秒针边缘：在 256 像素上转比在 1024 上转再缩边缘略软，肉眼看不出；留 512 像素能把差压到 15 以内，代价是 3 MB。插件的 `Assets.car` 在 26.6.2 上也是这几个名字。取不到时针或分针就画不出，退回 App 的静态图标（同样留一条 `No live icon for …`），下一分钟再试；只缺秒针时不画秒针。

插件有两处毛病，复刻没有照抄：一是秒针那一支取的是分针的图与角度（`-[ClockDockTile rotateClockHands]` 里 `showSecondHand` 打开时加进去的第三组是分针），复刻用秒针的图与秒针的角度；二是图标外观变了它只在下一分钟才重画，复刻立刻重画（见下）。

这些私有接口（`ISIconLayerElement` 的 `initWithImages:` 与四个 setter、`ISIconLayerGroup` 的六个 setter、`ISIcon` 的 `initWithTypeIdentifier:layerGroups:`（实际在类簇的 `ISIconFactory` 上）、`IFImage initWithCGImage:scale:`、`+[IFColor white]`、`CUICatalog` 的 `initWithURL:error:` 与两个取图方法、`CUINamedImage image`）都声明在私有接口头文件里，编码在 26.6.2 虚拟机与 27.2.1 MacBook 上用 `osascript -l JavaScript` 读出、与开发机一致，`SystemPrivateInterfaceTests` 各实际调了一次。SpringboardCore 因此还链接了 IconFoundation、CoreUI 与 SkyLight。

`SpringboardIconProvider` 认出时钟的 bundle ID（`com.apple.clock`，不分大小写）时，缓存键的「显示的内容」是时、分（显示秒针时加上秒）与表盘的类型（`LiveIconRenderer.clockContent(hour:minute:second:locale:)`），时刻取自当前日历与时区。和日历一样，新的一分钟先拿上一分钟的图顶着，新图出来再换上、旧图删掉。整张重画在开发机上 128 点 @2x 约 35 毫秒（首次 110 毫秒），MacBook 上 120 点 @2x 约 31 毫秒，都在渲染队列上。

**画进图里的秒针只在「iOS 角标与秒针」关着、且插件的偏好打开时画。** 插件每次重画前用 `+[NSUserDefaults standardUserDefaults]` 读 `com.apple.clock.docktile.showSecondHand`，打开时每秒重画、多画一根秒针，默认没有这个键。26 与 27 的 Dock 把苹果自己的插件放进 `Dock.app` 里的 XPC 服务 `com.apple.dock.extra` 加载（第三方插件进 `com.apple.dock.external.extra.*`），这个服务没有另设偏好域，标准偏好就是 `com.apple.dock.extra` 域（加全局域）；15 则把插件加载进 Dock 本身，读的是 `com.apple.dock`。这是读二进制得出的，没有实际改这个键看插件的反应。复刻照 26、27 读 `com.apple.dock.extra`（`SpringboardPreferences.showsClockSecondHand(style:in:)`），用 `defaults write com.apple.dock.extra com.apple.clock.docktile.showSecondHand -bool YES` 打开。另外三项不影响这条判断；开着「iOS 角标与秒针」时不读它、不往图标里画秒针：那里的秒针要连续扫动，每秒整张重画撑不起来。

**开着「iOS 角标与秒针」时的秒针：单独一层叠在时钟的图上，一个 60 秒一圈的线性动画无限重复，连续扫动。** iOS 27.2 的 `SBHClockApplicationIconImageView` 用 display link 每秒画 10 次（低电量时每秒 1 次）；复刻不每秒重画整张图（一张约 30 毫秒），而是让 `SpringboardClockSecondHandLayer`（`SpringboardCore/Interface/`）盖住表盘、整层绕中心转：`transform.rotation.z` 从 −(秒 + 小数秒)/30·π 转到再少 2π（y 朝上时顺时针是负角），时长 60 秒、`repeatCount = .infinity`、线性。图标每次被重放（每个整分、改时间、时区、语言或图标外观之后）都从当时的时刻重新起转，换图标样式时顺带换色；`tearDown()` 里停掉动画、拿掉图层。底下的图照旧每分钟重画、不带秒针（这一项开着时不读插件的秒针偏好）。指针取 SpringBoard 的 `getMetrics:forIconImageInfo:` 在 1024 单位表盘上的尺寸，按表盘边长缩放：宽 2.7（至少 1 点）、从中心伸出 402、尾巴 44；表盘就是图标的圆角方块（同上，824/1024）。颜色：默认浅色、深色是 UIKit 的 `systemOrange`（浅 (255, 149, 0)，深 (255, 159, 10)），透明与着色浅色是白，着色深色是着色色乘 0.745（没有着色色时是 0.745 的灰）。这一层放在图片组（`imageGroupLayer`）里、`imageLayer` 之上：跟着图标抖，按下时同样变暗；透明与着色样式下不经过图片的合成滤镜，颜色就是上面那几种。文件夹开合的缩略图动画期间它随角标一起藏起（它不随图片缩小）。iOS 的秒针中心还有一个小圆点，SpringBoard 的尺寸没读出来，复刻没画。


刷新由 `SpringboardLiveIcons`（`SpringboardCore/Interface/`）负责，归界面所有：`SpringboardController.show` 建好界面后调 `startLiveIcons()`，`tearDown()` 里停掉，界面不显示时什么也不跑。它听 Foundation 在默认通知中心上发的四种变化——`NSCalendarDayChanged`、`NSSystemClockDidChange`、`NSSystemTimeZoneDidChange` 与 `NSLocale.currentLocaleDidChangeNotification`（时区变化时先照插件调一次 `NSTimeZone.resetSystemTimeZone()`）——另外按墙上时钟设两个定时器：下一个午夜后 1 秒醒一次，下一个整分（显示秒针时是下一个整秒）后 0.05 秒醒一次（`DispatchSourceTimer` 的 `wallDeadline`，睡眠期间也算时间；整分按参考日期 2001-01-01 起算，现今各时区的偏移都是整分）。醒来或收到通知都重排下一次，秒针开关每次重排时重读。每次都只是让界面把显示实时图标的图标（以及第一页缩略图里有它们的文件夹）重放一遍；内容没变时直接命中缓存，不会多画。

**图标外观变化：听 SkyLight 自己的通知中心，变了就按新样式把所有图标重放一遍。** 插件听的是 AppKit 的 `NSWorkspaceIconAppearanceConfigurationDidChangeNotification`，SpringboardCore 不链接 AppKit。这条通知的源头在 SkyLight：`-[SLSIconAppearanceConfiguration save]` 把外观写进全局偏好后发一条跨进程协调的通知，每个连着窗口服务器的进程在 `_CGSConnectionInitialize` 里登记的处理函数收到后，往 `SLSCoordinatedLocalNotificationCenter()` 这个进程内的通知中心发 `kSLSCoordinatedIconAppearanceConfigurationChangeNotificationName`，AppKit 再从这里转成上面那条。复刻直接听这里（两个宿主都连着窗口服务器；函数与常量在 26.6.2 与 27.2.1 上都导出），收到后等这一轮 run loop 跑完（宿主自己的图标样式可能也是听同一条通知更新的），再让图标提供者重读样式、给实时图标的缓存键加一代（换着色色时样式编号不变，也要重画），然后重放所有图标。没在测试机上实际换过图标外观，这条通路只读二进制和单元测试验证过。

开发构建的离屏自检在后台按当前样式画一次今天的日历和此刻的时钟，写两行 `Self-check: calendar icon for 2026-12-18, 256×256 pixels in N ms` 与 `Self-check: clock icon showing 17:50 over com.apple.application-icon.clock.base, second hand off, 256×256 pixels in N ms`；画不出时是 `Self-check: no calendar icon for …`、`Self-check: no clock icon for … (n of 3 hands in the plug-in)`。

**自动注入的两道保护。** 同一个 Dock 进程的注入与 payload 的暂存都只进行一次（App 启动时的注入与进程监视的注入会同时开始）；从交出 payload 起 Dock 连续 3 次在 15 秒内退出（注入途中就崩的也算），就自动关掉自动注入并说明原因，免得一个加载即崩溃的 payload 让 Dock 循环崩溃。

## 模块结构

复刻分在两个模块里：`LaunchpadAwakenerSpringboardCore` 是 Launchpad 本身（布局库与界面层），不认识 Dock，也不链接 AppKit，经宿主接口 `SpringboardHost` 拿它需要的窗口、图层类、壁纸与图标样式；`LaunchpadAwakenerPayloadCore` 是它在 Dock 里的宿主，加上 hook 与入口。payload 启动时先用 `SpringboardHostSystem.bootstrap(host:)` 选定 Dock 宿主，再装 hook。独立版 App 是另一个宿主，见提案[不注入 Dock 的独立版 Launchpad](../Evolutions/0002-standalone-launchpad.md)。

```
LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/
├── Hosting/
│   └── SpringboardHost.swift           # 宿主接口：窗口、图层工厂、Dock 几何、图标样式、壁纸、玻璃、托管文本框、托管的删除确认、卸载器、拖到 Dock 时的放下目标；选定宿主的 SpringboardHostSystem
├── System/                             # 系统框架的私有接口，两个宿主都能用
│   ├── QuartzCorePrivate.swift         # CA 私有滤镜与 CABackdropLayer
│   ├── SpringboardGlassLayer.swift     # 自搭玻璃：背板、glassBackground 滤镜与距离场，画不出时退回 15 的模糊
│   ├── SpringboardGlassParameters.swift # 自搭玻璃的参数表：26 与 27 的 NSGlassEffectView 按明暗与短边给的滤镜输入
│   ├── IconServicesBridge.swift        # IconServices 取图
│   ├── SkyLightBridge.swift            # 连接、窗口层级、键盘焦点、窗口服务器记的 Dock 矩形、让指针穿过的窗口标记
│   ├── WallpaperSnapshot.swift         # 截壁纸窗口（27 归 WindowManager，26 归 Dock）
│   ├── SystemPasteboard.swift          # HIServices 的 Pasteboard Manager
│   ├── ApplicationLauncher.swift       # LaunchServices 启动 App
│   ├── RunningApplicationStatusLabels.swift # 运行中 App 的角标：读 LaunchServices 的 StatusLabel，显示期间每秒重读
│   ├── LiveIconRenderer.swift          # 实时图标：照 CalendarUIKit 拼日历当天的图，照时钟插件拼带指针的图，缓存键里的「显示内容」
│   └── CalendarIconText.swift          # 日历图标的星期与日期数字：照 CalendarUIKit 用 Core Text 画在画布上，含 AppKit 的缩字与基线取整
├── Data/                               # 布局库
│   ├── LaunchpadStore*.swift           # 自己的库：读、追加、编辑、整理
│   ├── LegacyLaunchpadImporter.swift   # 只读导入 15 的库
│   ├── ApplicationDiscovery.swift      # 扫描应用目录与排除名单
│   ├── ApplicationDirectoryMonitor.swift # FSEvents
│   ├── LayoutReconciliation.swift      # 与已安装的 App 对账
│   ├── BadgeLabels.swift               # 角标：按来源存、照 Dock 的顺序合并、文件夹求和
│   └── LaunchpadLibrary.swift          # 把以上串起来的 actor；发布布局、接受编辑
└── Interface/                          # 界面层，按 15.5 的 ECSB* 划分
    ├── LaunchpadServices.swift         # 布局库的单例，配置取自宿主
    ├── SpringboardController.swift     # 显示、隐藏与进出场、事件分派、启动动画、捏合、保险机制
    ├── SpringboardDockGesture.swift    # Dock 上开始的手势：整段归 Dock，按 Dock 的 5 点规则分点击与拖动（SpringboardDockGestureTracker 给控制器分流）
    ├── SpringboardPointerPassThrough.swift # Dock 拖图标期间窗口让指针穿过，嵌套时只认最外层
    ├── SpringboardInputEvent*.swift    # 事件的跨线程表示，及从 CGEvent 的换算
    ├── SpringboardInterface.swift      # 页面、搜索、选中、点击、文件夹开合与改名、背景（ECSBSpringboard + ECSBLayer）
    ├── SpringboardInterface+Dragging.swift # 拖动整理（ECSBDragCapture 与各 DragState）
    ├── SpringboardInterface+DockDropping.swift # 拖到 Dock 上：交给 Dock、在 Dock 上方带着图标、松手不滑回与废纸篓
    ├── SpringboardInterface+FolderMaking.swift # 拖到图标上建文件夹、放进文件夹、未存的文件夹与解散
    ├── SpringboardInterface+Deleting.swift # 抖动模式的关闭按钮、删除确认（问谁、怎么答、何时撤）与删除
    ├── SpringboardDeletionPanel.swift  # 辅助进程弹不出 popover 时自己画的删除确认；按键的读法
    ├── SpringboardIconFlight.swift     # 图片缩进文件夹缩略图的动画
    ├── SpringboardJiggle.swift         # 抖动模式：15 的两段抖动动画、长按时长、Option 规则
    ├── SpringboardBackground.swift     # 背景：15 的模糊壁纸，或宿主给的玻璃
    ├── SpringboardPagedGrids.swift     # 主界面与文件夹共用的翻页器（ECPagerLayer）
    ├── SpringboardOpenFolder.swift     # 两种文件夹面板共用的接口：开合、命中测试、页、标题
    ├── SpringboardFolderPanel.swift    # 打开的文件夹（ECSBGroupLayer）与改名编辑框
    ├── SpringboardIOSFolderPanel.swift # iOS 文件夹的 3×3 面板：弹簧开合、主页的模糊与暗色，背景是玻璃或 15 的模糊
    ├── SpringboardTextEditing.swift    # 改名的文字与选区、按键的读法、字间位置（纯计算）
    ├── SpringboardPageGrid.swift       # 每页一个网格（Dock 里是 ECGridLayer）及其数据源
    ├── SpringboardItemLayer.swift      # 图标、文件夹图标、标题与角标（ECSBItemLayer、ECSBGroupItemLayer、ECSBLabelLayer、statusLayer），「iOS 角标与秒针」开着时时钟的秒针
    ├── SpringboardBadgeLayer.swift     # 「iOS 角标与秒针」开着时的角标（SBIconBadgeView）：尺寸、配色、弹簧缩放与交叉淡化
    ├── SpringboardClockSecondHandLayer.swift # 「iOS 角标与秒针」开着时时钟连续扫动的秒针：60 秒一圈的重复旋转，颜色随图标样式
    ├── SpringboardIconProvider.swift   # 图标：在渲染队列上按当前样式取图并缓存；日历按天、时钟按分缓存，画不出时退回静态图
    ├── SpringboardLiveIcons.swift      # 界面显示期间每个整分（秒）、换天、改时间、时区、语言与图标外观变化时让实时图标重放
    ├── SpringboardControlLayers.swift  # 页码、搜索框与 iOS 风格的搜索胶囊、无结果
    ├── SpringboardMetrics.swift        # 15.5 的主界面几何（纯计算）
    ├── SpringboardFolderMetrics.swift  # 15.5 的文件夹几何（纯计算）
    ├── SpringboardIOSFolderMetrics.swift # iOS 文件夹的 3×3 面板几何（纯计算）
    ├── SpringboardFolderDisplayPages.swift # iOS 文件夹的显示页：库里的页排成一列每 9 个一页，放下位置换算回库里的页与序号（纯计算）
    ├── SpringboardSearch.swift         # 15.5 的搜索规则（纯计算）
    ├── SpringboardPaging.swift         # 15.5 的翻页、方向键与拖动命中规则（纯计算）
    ├── SpringboardPinch.swift          # 15.5 的捏合映射与弹簧（纯计算）
    ├── SpringboardPosition.swift       # 再次打开时回到的页与文件夹，及其在新布局里的换算（纯计算）
    ├── SpringboardEntry.swift          # 「打开 Apps」请求的应答：打开、关闭，或认出点 Apps 图标后不动（纯计算）
    ├── SpringboardDisplay.swift        # 开在哪块屏：Dock 所在的屏，读不到或已拔掉时退回主屏；显示器的缩放与重配置回调
    ├── SpringboardKeyFocus.swift       # 失去键盘焦点时 15 收不收起（纯计算）
    ├── SpringboardReplicaLayers.swift  # Dock 的 EC* 图层类与角标（ECStatusLabelLayer）的等价实现（独立版用；见独立版实现说明）
    ├── SpringboardReplicaComparison.swift # 开发构建：在 Dock 里把等价图层与 Dock 的类对照
    └── SpringboardSelfCheck.swift      # 开发构建的离屏自检

LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerPayloadCore/
├── PayloadEntry.swift                  # 注入后的入口；选定 Dock 宿主，装 hook，再启动布局库
├── Host/                               # 调 Dock 内部的唯一地方，也是 Dock 这一侧的宿主
│   ├── DockSpringboardHost.swift       # Dock 宿主：把宿主接口接到下面这些类型上
│   ├── DockSpringboardWindow.swift     # 全屏窗口、27/29 层、键盘焦点
│   ├── DockGlobalScanner.swift         # 扫宿主数据段，按持有的对象的类认出全局
│   ├── DockHostInterface.swift         # 签名清单与校验；WALayerKitWindow 的 proxy 与 init
│   ├── DockBarReference.swift          # 经全局变量拿 DockBar、DockGlobals、DragController 与通知中心角标的连接
│   ├── DockNotificationBadges.swift    # 通知中心的角标：hook 抄来的数量与关掉的集合；请 usernoted 重发
│   ├── DockBadgeSource.swift           # 注入版的角标来源：运行中 App 的角标加通知中心的
│   ├── DockGlassMaterial.swift         # Dock 自己的液态玻璃（Cmd-Tab 切换器那套控制器）
│   ├── DockEnvironment.swift           # Dock 所在的屏、方向、厚度、刘海、图标样式；DockBar 与 DisplayDescriptor 的 proxy
│   ├── DockLayerFactory.swift          # ECGridLayer、ECImageGridLayer、ECTextLayer、ECShadowTextLayer、材质、角标（ECStatusLabelLayer，单独核对）
│   ├── DockApplicationUninstaller.swift # Dock 的卸载器
│   ├── DockDropTarget.swift            # 拖到 Dock：往 Dock 的事件队列里排进入、放下、离开，松手前确认间隙
│   ├── DockDragWindow.swift            # 图标在 Dock 上时所在的 500 层透明窗口
│   ├── SpringboardRemoteTextField.swift # 辅助进程托管的搜索框与改名框：CALayerHost 与事件转发
│   ├── SpringboardRemoteDeletionConfirmation.swift # 辅助进程弹的删除确认：图标编成 PNG，转达按钮、失败与关闭
│   └── TextInputHelperClient.swift     # 经 XPCSession 连文本输入辅助进程；给它发键鼠事件，请它弹、关删除确认
└── Integration/                        # hook 声明（@RuntimeClassHook），以及事件接管时记下的当前事件
```

## 核心数据流

- **显示**：入口 hook（`-[Spotlight sendLaunchAppsBrowsing]`）→ `SpringboardController.toggle`（按 `SpringboardEntry` 决定打开、关闭或不动）→ 读 Dock 的几何算出 `SpringboardMetrics` → 建窗口与 `SpringboardInterface`，摆到上次收起时的 `SpringboardPosition` → 窗口抬到 27 层、Dock 的窗口抬到 29 层、抢键盘焦点。
- **事件**：事件 hook 把 `CGEvent` 抄成 `SpringboardInputEvent` → 控制器换算成容器坐标（左下为原点、y 向上）→ 交给界面 → 界面返回「无 / 关闭 / 启动」三种动作之一。落在 Dock 栏上的点击交还 Dock。
- **布局**：`LaunchpadLibrary` 启动时打开库，首次导入，与已安装的 App 对账，发布布局；之后应用目录一有变化就再对账。每次发布都会触发图标预取。
- **取名字要串行**：发现流程用 `FileManager.displayName(atPath:)` 取每个包的名字（15 显示的就是 Finder 的本地化名字），而这会让 LaunchServices 登记它没见过的包，走一次没有超时的同步 XPC。十六个这样的调用同时占住 Swift 并发池的线程时，回复就不再来，一个线程也回不来——2026-11-11 在开发机上跑并行测试时因此挂住两次（74 与 42 分钟后被杀掉，而同一时刻从另一个进程查同样的名字仍在一秒内返回）。所以这一步用一把 `NSLock` 串起来：发现流程本来就是一趟串行循环，锁在真机上永不争用，已登记的包也只是读一次数据库；`ApplicationDiscoveryTests` 里那条「十六个并发发现」守着它（修之前三次全红，修之后六次全绿）。

## 与提案的差异

- App 的变更只靠 FSEvents 监听应用目录，没有接 LaunchServices 的私有通知（签名未逆向确认）。
- 搜索框的输入法靠文本输入辅助进程（另一份提案）；辅助进程不可用时直接把 Dock 收到的按键当文字，那时打不出中文。标题匹配不上时仍按 App 文件名匹配。
- 触控板翻页用滚动事件自带的阶段判断开始与结束。三指轻扫照 15 读导航轻扫事件（手势事件，字段 110 为 16），每个方向有效的事件翻一页，不看阶段（`-[ECPagerLayer gesture:]`）；只有触控板设成「用三指轻扫」在页面间切换时系统才会发出这种事件，Dock 是否收得到还要用户在真机上确认（开发构建会把每个导航轻扫写进日志）。
- 15.5 的 `LaunchPadLayout.plist` 没有作为资源随 payload 发布，改为 Swift 常量（原因见上）。
- 文件夹改名同样经辅助进程接输入法；光标、选区、复制粘贴、撤销与 Esc 都照 15 的文本框（Esc 按当前文字提交）。
- 拖动时文件夹不额外加一行。
- 拖着图标悬停在别的图标上之后又拖回自己原来的格子，复刻取消悬停；15 保持悬停，这时松手会建成文件夹（原因见上「悬停只在碰到图标的那一下判定」）。
- 拖到 Dock 不经 CoreDrag，往 Dock 的事件队列里直接排事件（原因见上）；图标在 Dock 上时界面不让位、不弹开文件夹、不翻页，15 是否也这样没有查证。
- 拖 Dock 自己的图标时，落点靠窗口标记穿过复刻，不是 15 那样把 Dock 的拖动消息转给 Launchpad（原因见上）；因此 Launchpad 开着时也能在 Dock 栏里重排，15 推断不能。
- 捏合没有接入 27 的 Dock 手势系统（那里已经没有它），而是读原始 DockSwipe 事件，并且要用户先关掉 Spotlight 的捏合。
- 背景默认照 15 截壁纸、加三个滤镜；另有 `springboard-background` 设为 `glass` 时的 Dock 液态玻璃，那时 App 的窗口会被模糊进来。
- 点 Apps 图标关闭 Launchpad，靠「点 Dock 收起后 0.5 秒内的请求」认出这次点击，不是 15 那样按图标类型豁免（原因见上）。
- 多显示器：提案的第一版只在主显示器上显示，后来照 15 改为开在 Dock 所在的屏，见提案[多显示器：照 macOS 15 开在 Dock 所在的那块屏](../Evolutions/0012-multi-display.md)。

## 验证

- 单元测试（`swift test`，只在开发机上跑，不碰 Dock）：库的建立、追加、编辑（移动、溢出、建文件夹及被拖的排在前面、放入、新的末页，以及文件夹只剩一个 App 时留着、空了才删，刚建好的新文件夹拖出一个后在同一事务里解散）与整理；界面在库跟上之前显示的文件夹与库的结果一致；旧库导入（含隐藏页、断了父项的页、下载中的 App、空页）；App 发现、排除名单与 15.5 原文件的逐项核对；对账（原地换了 bundle ID 的 App 只留新的一份、删掉的副本不顶替同 ID 的别的副本、每份副本各有条目并各开各的、原地更新的 App 留在原处（替换途中对账也不挪：路径上暂时没东西、拷了一半、拷了一半超过宽限期、文件夹里的不被移出，以及旧版被挪走而不是删掉）、真删掉的 App 过了宽限期自己走、拖进废纸篓的 App 同样离开布局、原地替换后重新读 bundle ID）；主界面与文件夹的几何（以 15.5 规格里 1470×956 屏的手算示例为准）；给 Dock 留的高度（15.5 留白表的各档与格子被缩小的情况，默认大小下的网格与 15.5 虚拟机实测一致）；搜索规则；翻页、方向键与拖动命中规则；主页与文件夹里的按键规则（Command-方向键在首尾页当作普通方向键，Command-↑ 关闭文件夹并选中它）；捏合映射与弹簧；三指轻扫的方向换算与事件读取；新装 App 的蓝点（库里的标记位、对账时只给带收据的 App 置位、启动后清除、标题让位的规则与圆点位置）；删除 App（关闭按钮的位置、确认气泡的位置与按键、删除后库里的页面与文件夹）；复制、剪切、粘贴与撤销（一段输入算一步）；搜索框的按键分流；再次打开的位置在布局变化后的换算；「打开 Apps」请求的应答规则；文件夹标题的命中区与改名编辑框的范围；改名编辑框、标题与搜索框换字时不做交叉淡化（在离屏的 `CARenderer` 里提交后检查）；改名的编辑规则（进入时全选、按字按词移动、Shift 扩选、各种删除、双击选词、按键的读法、字间位置与滚动）；选中高亮压暗背后的壁纸、拖放目标的方圆透出壁纸、图标图片的混合不碰壁纸（在离屏的 `CARenderer` 里画出来比对像素）；Dock 的显隐（显示、退场与文件夹开着时要 Dock 怎样，文件夹从开始打开、开始关闭、无动画关闭、被撤下、从库里消失时各报一次；对 Dock 的显示覆盖与隐藏成对设、成对撤，撤销的顺序与拿的相反，Dock 已不持有的原因不去撤，拿不到控制器时什么也不调）。
- 单元测试在 GitHub 的 runner 上（`.github/workflows/CI.yml`，推 main 与开 PR 时跑）：
  - **runner 开着「减弱动态效果」**：`actions/runner-images` 的 `configure-system.sh` 写了 `com.apple.universalaccess` 的 `reduceMotion` 与 `reduceTransparency`。所以界面层不直接读系统设置，而是问宿主（`SpringboardHost.reducesMotion`，注入版与独立版读 `SpringboardPreferences.systemReducesMotion`）；测试用的分离宿主固定答「关」，测试要看淡入淡出时经 `testReducesMotion` 打开，或者像飞入飞出那样把 `reducesMotion` 直接传进去。2026-12-20 推 main 后 CI 因此挂过 17 条文件夹开合与角标的测试：在本机让分离宿主答「开」，挂的正好是同样的 17 条。
  - **时间上限把等主线程的时间也算进去**：几个整体在主线程上的套件（实时图标、iOS 角标与秒针、图标样式）带时间上限，只为把卡死变成失败。Swift Testing 从测试开始就计时，排在别的套件后面等主线程的时间也算在内（临时探针实测：主线程被占 70 秒时，一条只等主线程的测试照样报超过 1 分钟），runner 上这段排队到过一分半，所以上限是 5 分钟；等图标经主线程送回的地方给 30 秒，等到了就立刻往下走。主队列上的定时器在 runner 上同样会被拖住：设在 0.06 秒后的一个，两轮 CI 里 30 秒都没等到。所以 `SpringboardLiveIcons` 的定时器经可注入的 `scheduleTimer` 设置，测时钟每整分报一次时用手动触发的假定时器；真实的墙上时钟定时器另有一条只在开发机上跑的测试。
  - **确实依赖本机状态的检查在 CI 上关掉**（各文件里的 `isContinuousIntegration`，按 `GITHUB_ACTIONS` 判断），开发机上照常跑：IconServices 实际画出的日历、时钟与透明样式的图（`LiveIconRendererTests`、`CalendarIconCompositionTests`、`StandaloneIconStyleTests`），LaunchServices 画不画「打不开」的禁止符号（`DockAppsIconHostTests`），测试进程登记进 LaunchServices 后读运行中 App 的角标（`RunningApplicationStatusLabelsTests`），改窗口标签（`SkyLightWindowTagTests`），以及上面说的真实定时器那条。
- MacBook 上的非交互验证：部署后与 Dock 重启后各注入一次、hook 装上、23 个 Dock 方法签名全部吻合；导入 3 页、2 个文件夹、149 个 App 与旧库一致；开发构建的离屏自检核对 Dock 的 `ECGridLayer` 建出的图标数量与位置、文件夹图标的方圆与 `ECImageGridLayer` 缩略图，以及 Dock 的玻璃建出的图层：一个由窗口服务器采样、带 `glassBackground` 滤镜、组名 `launchpad-background` 的 `CABackdropLayer`，加 `CASDFLayer` 与 `CAPortalLayer`，向屏幕四边外扩 64 点，Dock 未崩溃。
- 经用户同意的交互验证（2026-11-06，MacBook 上）：经 ssh 截图、录屏，用一个发 `CGEvent` 的小工具模拟点击与拖动，核对了玻璃背景、文件夹打开动画、快速松手建文件夹并自动弹开、从文件夹拖出后解散；录屏逐帧看过，测试用的文件夹已拆掉。
- 经用户同意的交互验证（2026-11-08，MacBook 上）：拖动搜索结果。搜「cal」后拖起文件夹里的计算器，录屏逐帧核对：结果淡出、搜索清空、回到搜索前的第 1 页再淡入，页面回来时不立刻让位；按 Esc 计算器滑回所在的文件夹，页面与存储的一致；拖到页末松手，计算器落在页末，只剩一个 App 的文件夹解散。测试前备份了布局库，测完关掉 App、重启 Dock 后放回备份，截图核对已还原。
- 经用户同意的交互验证（2026-11-08，MacBook 上）：输入法。
  - App 注册 LaunchAgent 不需要批准。打开界面时 Dock 一连接，launchd 就拉起辅助进程，搜索框由它托管。
  - 搜索框：英文直接打字、删除照常。切到拼音后，组字与候选窗出现在搜索框下方；空格上屏「日历」后搜到日历。
  - 改名框：进入时整段选中、居中；拼音「测试」上屏后按 Return 提交。
  - 结束辅助进程后改由本地编辑；再次打开时又由它托管。
  - 测试改过的文件夹名用备份的布局库还原，输入法切回了 ABC。
- 与 macOS 15.5 对照（2026-11-06）：用户在 Ultra 上用 VirtualBuddy 开了一台 15.5（24F74）虚拟机，经 ssh 录下真正的文件夹开合，与 MacBook 上的复刻逐帧对照了图片飞出、标题、页面平移与面板的透明度。虚拟机录屏会掉帧（连着几帧完全相同），只能对照画面构成，量不了时间曲线。用法见项目 `CLAUDE.md`。
- 交互验证（2026-11-07，MacBook 上，同样的截图与模拟点击）：翻到第 2 页后 Esc 关闭，再打开仍在第 2 页；开着文件夹时用「打开 Apps」关闭，再打开时文件夹仍开着，与关闭前的截图一致；打开时点 Dock 上的 Apps 图标，界面关闭且不再弹回（日志先是 `Hidden (clicked the Dock)`，再是 `Stays hidden`），关闭时再点则打开。测试后已翻回第 1 页。
- 交互验证（2026-11-08，MacBook 上，同样的录屏与模拟点击、按键）：改前改后各录一段 60 帧录屏逐帧对照改名。改前每打一个字，旧名字在原处淡出、新名字左移半个字宽淡入，两行叠在一起，点标题右边约 100 点处也会进入改名；改后打字一帧之内换上，同一处点击关上文件夹，提交改名时标题直接换成新名字。测试用的文件夹已改回原名。
- 改名框的编辑（2026-11-08，先在 15.5 虚拟机里看原版，再在 MacBook 上截图、录屏核对）：原版进入改名时整个名字蓝底选中，→ 后光标到末尾，← 逐字左移，Esc 后名字不变；复刻的选区高度与原版一致，颜色读数的细微差别来自 MacBook 截图的 P3 色彩空间。MacBook 上核对了进入时全选、→ ← 后在中间插字、拖选、超出框宽时横向滚动且光标贴在右边缘、↑ 回到开头、Esc 按当前文字提交；录屏里选区、打字、删除都在一帧之内换上。双击选词与按住 Shift、Option 的操作模拟工具发不出来，只有单元测试。测试用的文件夹已改回原名。
- 图标大小与 15.5 对照（2026-11-08）：在 15.5 虚拟机的截图（1487×936 屏，Dock 默认大小）上逐像素量网格：列距 169、行距 145、图标 96 点、首行图标顶边距屏幕顶 72 点，与公式在留 79 点时的结果一致；图标图片占图标框的比例两边相同（约 81%），文件夹方块都是图标边长减 20 点。改后部署到 MacBook，自检日志为 Dock 79、单元格 193×171、图标 120（1739×1080 屏），正是 15 在这块屏幕上的结果。没有做交互验证。
- 第 6 批的非交互验证（2026-11-08，MacBook 上）：部署后 hook 装上、23 个 Dock 方法签名全部吻合；开发构建的自检显示 Dock 的卸载器可用，149 个 App 里有 39 个可删（都是 App Store 的，只问不删）；19 个 App 带「新」标记，都是从 15 的库里带过来的，下次打开时启动过的会清掉。三指轻扫、文件夹方向键、关闭按钮与删除、搜索框编辑与复制粘贴都没有做交互验证。
- 各构建的离线核对（2026-11-08）：26.0 到 27.2 的 24 个正式构建都从 Apple 的完整更新包里取出 Dock，去重后 16 个二进制，逐个核对了复刻用到的类与方法的声明，并在 IDA 里读出两个全局变量；读法先在 27.2 上验证过，得出的正是档案里原有的两个地址。核对档案自洽的那组单元测试随 2026-11-11 取消档案一起删了；这条记录留着，因为它核对过的「方法签名在 26.0 到 27.2 的每个构建里都一致」这个结论仍然是现在只需看签名日志的依据。
- macOS 26 虚拟机上的验证（2026-11-08，26.6.2 25G83，Ultra 上的 VirtualBuddy）：日志认出这个 Dock（`Dock build 2427.6 of macOS 26.6.2`）、23 个方法签名全部吻合、两个 hook 装上；用户打开过界面，能打开、关闭。第一次背景是灰的：自检报 `No wallpaper window on display 1`，原因是 26 的壁纸窗口归 Dock 自己，复刻只认 WindowManager 的；改为按属主进程挑窗口后，自检报 `wallpaper captured, 2982×1804 pixels`。挑窗口的规则用两台机器上实际读到的窗口列表写了回归测试。同一个构建随后部署到 27.2 的 MacBook：认出 27.2 的 Dock、23 个方法签名全部吻合、两个 hook 装上，自检报 `wallpaper captured, 3478×2160 pixels`，改过的 WindowManager 那条路径照常。两台都没有做交互验证。
- 选中高亮（2026-11-08，MacBook 上，同样的截图与模拟按键）：用户指出搜索结果的选中项是白底；此前搜「日历」的截图里也是一块不透明的浅灰 232。修好后搜「s」，App Store 的高亮是压暗壁纸的深色圆角块，白色标题清楚，与 15 的截图一致；主页上用方向键选中的文件夹也是这样，图标与文件夹方块的样子没有变。拖放目标的方圆与透明、着色图标样式只有单元测试，没有在真机上看。
- Dock 的显隐（2026-11-09，MacBook 上）：部署后 hook 装上，23 个 Dock 方法签名全部吻合，payload 启动时的日志确认 `DockVisibility` 的四个方法与 `_dockForceHiddenReasons` 都对得上，Dock 没有崩溃。文件夹开合时 Dock 滑走、滑回由用户在真机上亲眼看过。开了自动隐藏时 Dock 露出没有在真机上看过。
- 改用 ObjCRuntimeToolbox（2026-11-09，MacBook 27.2 与 26.6.2 虚拟机上，非交互）：两台都认出 Dock、23 个方法签名全部吻合、两个 hook 经 `RuntimeMethodHook` 装上、`DockVisibility` 对得上；离屏自检的网格、缩略图、卸载器（27.2 上 145 个里 39 个可删）、壁纸与 27.2 上的玻璃都与改前一致，图标 205 个（27.2）与 97 个（26）全部取到；独立版的自检解析出图标样式，207 个图标全部取到。第一次部署时所有图标都取不到：`ISIcon` 是类簇，`+alloc` 给的是 `ISIconFactory`，`initWithURL:` 在它上面，改成按类名 `ISIcon` 核对就找不到。随后系统框架导出的私有类改为按头文件直接调用（见上文「调 Dock 内部方法一律先校验签名」），声明前在两台测试机上逐个核对过方法与编码，`SystemPrivateInterfaceTests` 在开发机上渲染一个图标锁住它。没有做交互验证，文本输入辅助进程里调 `NSDockTile` 私有方法的那几处只在开发机上编译过。
- 去掉手写类型编码（2026-11-09，同样两台、非交互）：构造、类方法、卸载的 block 参数改由 `@RuntimeClassProxy` 推出，经环境对象拿到的对象改用 `@RuntimeObjectProxy`（FrameworkToolbox 0.18.0）。两台都是 23 个方法全部吻合、两个 hook 装上；26.6.2 的环境对象类名是 `Environment`，27.2 是 `_TtC8DockCore11Environment`，两边都核对通过、图标样式照常取到；卸载器在 27.2 上仍是 145 个里 39 个可删，在 26.6.2 上找得到、0 个可删（虚拟机里没有 App Store 应用）；网格、图标（205 个与 97 个）、壁纸与 27.2 上的玻璃都与改前一致，独立版自检照旧。真正删除应用要交互，没有验证；回调闭包改标 `@Sendable`，让它在 XPC 队列上被调用时不被当成主 actor 的闭包。
- 重复条目（2026-11-09，开发机上，只读）：拿用户真实布局库的一份拷贝，用新规则在开发机上对账一遍：删掉的正好是 9 个过期条目（5 个原地换了 bundle ID 的 App 的旧条目，4 个已删除、靠同 ID 的别的副本留着的旧版本），新加了另外两个 Xcode 与 IDA 9.2 到 9.5；对账后 233 个条目都指向 bundle ID 相符的 App，没有两个条目指向同一份。没有在 Dock 里跑过。
- 搜索框光标露在打开的文件夹上方（2026-11-10，MacBook 上，经用户同意截图与模拟点击）：
  - 窗口列表显示，辅助进程的 mini view 窗口一直在屏上：第 27 层、不透明，就在搜索框文字区。
  - 复现：结束辅助进程，再第一次打开界面，点进搜索框、点开文件夹，连拍 6 张里 5 张看得到光标，与用户在 Ultra 上的截图一致。之后的打开里，Launchpad 的窗口压在它上面，看不出来。
  - 搜「q」后点空白处收起，「q」留在桌面上方。
  - 修复（窗口设成完全透明）只有单元测试，没有在实机上看过：MacBook 被拿去装 macOS 15 了。
- 删除确认改用辅助进程弹的 `NSPopover`（2026-11-10）：单元测试覆盖消息经真实 XPC 往返、Dock 一侧客户端（弹出的回答、按钮回报、关闭请求、辅助进程退出）、界面层的状态（问辅助进程要的内容与图标中心、按钮与按键都关掉它、一次只问一个、弹不出时退回自己画的、辅助进程退出时按取消、收起时撤下、答过之后迟到的按钮不算）、辅助进程里锚点的位置与 popover 的内容排版（与 nib 的框一致：问句 (82, 40, 308×34)，删除按钮右边缘 388）。之前先在 15.5 虚拟机里放了带空收据的「可删测试」，用户截到了原版的气泡。部署到 26.6.2 虚拟机（非交互）：认出 Dock 2427.6、23 个方法签名全部吻合、两个 hook 装上；同样放了「可删测试」后，对账把它加进第 2 页，自检报卸载器 69 个 App 里 1 个可删，正是它。用户在 26 虚拟机里看到 popover 照预期上屏、位置与内容都对，但「删除」没有画成默认按钮；锚点改成 nonactivating panel 后重新部署，单元测试锁住锚点的这几项（改前先失败）。改后用户看过，删除是蓝色的默认按钮，日志记的是 popover 窗口 `key true, application active true`。开发构建 20 秒没有输入就收起 Launchpad，点 popover 不算输入，所以那里的气泡最多停 20 秒。用户随后点「删除」：第一下就生效，半秒后卸载器删掉了 `/Applications/可删测试.app`，布局随即从 69 个 App 变成 68 个。27 上的样子没有试（MacBook 改装了 15）。
- 拖到 Dock（2026-11-11）：单元测试用假的 Dock 目标驱动真实的界面——进入时交给 Dock、不透明度减半并挪进 Dock 上方的窗口，在 Dock 上不让位，离开、Esc、收起、拆除都让 Dock 合上间隙，在 Dock 上松手不滑回、不写库，松在废纸篓上对可删的 App 弹删除确认；另用记录调用的假 Dock 锁住进入、移动、放下、离开的顺序与成对（放下排在离开之前，废纸篓上与没有间隙时不排放下，每次拖动只收尾一次）；签名测试记下 18 个方法的编码，与 26.6.2、27.2 的声明逐个对过。部署到 26.6.2 虚拟机（非交互）：23 个方法签名全部吻合、两个 hook 装上，拖到 Dock 的 18 个方法也吻合，`Found DragController in __DATA,__common, 1 slot(s)`；开发构建的只读检查读到 Dock 栏 (34, 752, 1212×74) 与废纸篓 (1190, 752, 48×64)，Dock 没有崩溃。真把 App 拖到 Dock 上属于交互操作，没有做；27 上没有试（MacBook 改装了 15）。用户随后在 26 虚拟机里试了（放大器、启动转换助理、无边记都被 Dock 收下），并与 15.5 虚拟机里原版的录屏对照：原版被拖图标始终在 Dock 之上，复刻在指针进栏之前被 Dock 盖住。改成整个拖动都在 Dock 上方的窗口里之后，重新部署到 26.6.2 虚拟机（非交互）：签名、hook、拖到 Dock 的 18 个方法与 `DragController` 都照旧吻合，Dock 没有崩溃。
- 删除确认等不到回话就卡死（2026-11-15，用户在 Ultra 上自己运行开发构建时遇到）：launchd 里辅助进程的任务挂着失效的登录项记录，见上文「辅助进程 2 秒不回话」。单元测试用一个过了时限才回话的替身辅助进程：界面在时限到时改为自己画气泡、只报一次，替身的 session 随即被放掉，迟到的回话不算。去掉时限时这个测试失败，修复后通过。没有在 Dock 里验证：出事的是开发机，不在上面运行注入；测试 MacBook 上辅助进程的任务根本没加载，请求当场失败、直接退回自己画的气泡，碰不到等待。
- 拖动 Dock 栏里的图标（2026-11-16）：单元测试覆盖 Dock 的 5 点规则（任一方向不超过 5 点是点击、超过就是拖动、拖回原处仍是拖动）、左键事件的分流（Dock 上按下后整段归 Dock、只有点击收起界面、别处按下结束没看到松手的手势）与窗口穿透的嵌套（嵌套事件不重复换标记、只恢复最外层换过的那扇窗口、没有窗口时不换、多出的结束不打乱计数），另有一条在开发机的窗口服务器上对一扇没上屏的窗口换两次标记、都返回成功（CI 上跳过）。`swift test` 合计 640 个测试通过（自审后），`RunScript.sh` 的完整构建与三个架构切片校验通过。先在 15.5 虚拟机里录屏核对原版：打开启动台，按住 Dock 里的「无边记」往上拖到屏幕中间、停 1.8 秒松手，图标出现「移除」后消失，Dock 存成 16 项，启动台一直开着。再把新 payload 换进 26.6.2 虚拟机上旧开发构建的包里（那个包名还是改名前的，换整个 App 要重新批准 daemon）注入：同样的手势下图标被移除、Dock 从 21 项变成 20 项，日志里窗口在 Dock 处理两次拖动事件时各「让指针穿过」再「重新接收」一次（当时是 info 级，自审后降到 debug 级），界面没有收起；按下后只动 2 点就松手照旧算点击，界面以「clicked the Dock」收起、访达到了前台；在 Dock 栏里把「日历」拖到「备忘录」之后，顺序改了、界面没收起。测完两台虚拟机的 Dock 设置与 26 上原来的 payload 都还原了。27 上没有试（MacBook 不在这次验证里）。
- 拖动让位与打断打开文件夹（2026-11-22，只在开发机上，不碰 Dock）：先在 15.5 的 Dock 里反汇编核对了拖动的状态判定与文件夹的开合入口（见上两段），再写测试。单元测试驱动真实的界面：碰到相邻图标的图片先悬停；之后越过它的中线就让位并结束悬停，没过中线、或离开图片但还在它那一格就保持悬停；从悬停的图标移到隔两格的图标上先让位、不改悬停那个；拖回原格取消悬停；打开途中按下面板以外或按 Esc 就开始关闭，按在面板里不理；被打断的打开不让页码淡入，关完之后还能再打开。修复前 7 个用例失败；临时拿掉「关闭开始后打开不收尾」的判断，页码那一条失败，放回后通过。`swift test` 合计 651 个测试通过，`RunScript.sh` 的完整构建与三个架构切片校验通过。部署到 MacBook（此时已是 macOS 27.2.1，26B131，非交互）：23 个方法签名全部吻合、两个 hook 与两批可选 hook 装上，`DockBar`、`DockGlobals`、`DragController` 都在 `__DATA,__common` 的一个槽里找到。手感留给用户在真机上试。
- 逆向笔记复核与 8 处修正（2026-11-22，开发机上，另经用户同意在 15.5 虚拟机里实拖一次）：用三个逆向 agent 按章节对照 15.5 的反汇编复核了逆向笔记 §1–§6，影响最大的几条（文件夹的删除条件、点外面松开才关）又亲自核过汇编。文件夹解散规则改动前，在 15.5 虚拟机里备份布局库，把「效率」文件夹两个 App 中的「计算器」拖到主页：文件夹留下、缩略图只剩「无边记」，库里该文件夹剩 1 个 App；之后换回备份、重启 Dock，截图核对已还原。单元测试覆盖：库里文件夹只剩一个 App 时留着、拖空才删、删 App 也一样，新文件夹在 `.dissolvingFolder` 里一个事务内解散；界面上拖出普通文件夹留下单 App 文件夹、拖出刚建好的新文件夹才解散并写那条编辑、抖动中拖出主页接着抖；快速移开悬停的图标立即取消悬停、快速移到图标上要等停下才悬停、快速移回网格立即取消待翻页、左缘等翻页时被拖项占到该行第 0 列并重新计时；命中计算左侧算第 0 列、右侧溢到下一行；最后一页往右第一次只挪到页末、第二次才建页，文件夹里也能建页并写 `.moveToNewFolderPage`；打开途中与打开后点外面都在松开时关，打开途中按在被遮住的主页图标上不关；在文件夹里调过位再按 Esc 关上文件夹、没调过位则留着；删除时确认即发卸载请求、图标放完就补位而库要等成功才改、成功先到时等动画放完、失败时图标放回原处并重新让出空位。锁定旧规则的测试（解散、删除后解散、组织窗口移出后解散）按 15 改了预期。修复前新用例都失败；对解散规则、抖动交接、快速移动时的立即取消各做了一次临时还原，对应用例变红，放回后通过。`swift test` 合计 678 个测试通过，`RunScript.sh` 的完整构建与三个架构切片校验通过。部署到 MacBook（27.2.1，非交互）：23 个方法签名全部吻合，hook 与两批可选 hook 装上，三个全局都找到，Dock 没有崩溃；手感留给用户试。
- 悬停目标的动画（2026-11-22，开发机上）：用户在 MacBook 上对照 15 指出，拖到文件夹上时方块放大太生硬。反汇编核对两种目标的 `setHighlighted:` 与 drag state 后，在离屏 `CARenderer` 里提交图层再检查：文件夹成为目标时方块的 transform 与标题的 opacity 有动画、大小不做动画，离开时 transform 与标题有动画、方块回到外壳大小；App 成为目标时方块没有动画、标题有。改前这 3 个用例都失败。部署后用户又指出放大后的方块偏方，改为保持外壳的大小与圆角、只放大 transform，并加了「悬停期间重新排版，方块仍是外壳大小」的用例，改前这两条失败。再部署后用户指出只放大 1.1 倍比原版小，把倍数改成 1.1 × 图标宽 ÷ 外壳宽，用例改为检查放大后的方块与整个图标的 1.1 倍同大、同心，改前失败。`swift test` 合计 682 个测试通过，`RunScript.sh` 的完整构建与三个架构切片校验通过，部署到 MacBook 后注入正常。
- 仍需用户亲自判断的部分：观感与手感、停住 1 秒弹开新文件夹、捏合；拖动时让位的手感是否与 15 一致、打开途中点外面收回的样子；第 6 批的三指轻扫（Dock 是否收得到）、删除确认在 27 上的样子；拖到 Dock（间隙是否跟手、松手后 App 是否进了 Dock 并在重启 Dock 后还在、废纸篓上的删除确认、Esc 与收起后 Dock 没有留下空位）；拖动 Dock 栏里的图标在 27 上的表现。

- 搜索胶囊（2026-12-18，只在开发机上）：单元测试核对收起时的宽高、居中与圆角，放大镜与 Medium 12 的文字的位置，收起时点胶囊旁边不算点进搜索框；点进去、直接打字、输入法组字都展开到 250×30，玻璃的背板与放大镜带 0.25 秒的动画，展开后点到只有宽胶囊才盖到的地方也算点进去；空了且没焦点才收回，有焦点时清空不收；托管框按展开后的几何放、收起时也一样；15 模式仍是 250×25 的贴图框，排布数值与以前相同。测试机上的自检与上屏见下一条「iOS 风格在测试机上」。
- 自搭玻璃（2026-12-18，开发机 27.2.1、测试 MacBook 27.2.1 与 26.6.2 虚拟机，都不碰 Dock）：头文件新声明的 `CABackdropLayer` 的 `groupName`、`scale`、`marginWidth`、`windowServerAware`，`CASDFLayer` 的 `effect`、`smoothness`，`CASDFOutputEffect` 的 `minimum`、`maximum` 与 `CAFilter` 的 `inputKeys`，在 MacBook 与虚拟机上用 `osascript -l JavaScript` 读出的类型编码完全一致（26 只少了不用的 `sourceSublayerDefinesBounds`）。离屏程序在 26 虚拟机上照「背板等于形状、不用 `sourceSublayerDefinesBounds`」的搭法渲染：单个形状、两个形状共用一个背板、外层缩放 0.5、形状与背板一起动画的中间帧都画出了玻璃，形状外的像素不变；26 的玻璃比 27 的更像磨砂（模糊 8、没有内折射高度），与 26 的 `NSGlassEffectView` 一致。单元测试在离屏 `CARenderer` 里核对层级与滤镜输入、背板随形状、同一事务里的动画（含随尺寸变的滤镜输入）、按短边与明暗取的参数、三种退回，以及玻璃与退回的模糊都画在形状里。没有放进界面，也没有在屏幕上看过。
- 自搭玻璃按活动窗口画（2026-12-20，测试 MacBook 27.2.1 与 26.6.2 虚拟机）：头文件新声明的 `CASDFKeyFillHighlightEffect` 的各属性，在 MacBook 与虚拟机上用 `osascript -l JavaScript` 读出的类型编码一致（颜色 `^{CGColor=}`，其余 `d`，`global` 为 `B`）；26 没有三个 `diffuse*Scale`。单元测试按夹具核对两个系统 11 个尺寸、浅深两色的每一项，离屏渲染核对高光画得出来、跟着形状动画。注入版部署到 MacBook（23 个签名全吻合、hook 装上），深色、iOS 风格下截了主页与打开的文件夹。照读数原样画时：文件夹底板、搜索胶囊、文件夹面板上下两条边各一道亮线，左右两边各一道 1 像素暗线（底板左边 8，外侧 27、内侧 57）；26 虚拟机上是右上角与左下角亮。角度换算、27 借 26 的几何、暗边色偏设 0 之后：MacBook 上底板左上、右下两个角的亮边比内侧高 17，右上、左下为 0；左右直边不再有暗线（底板左边 56、右边 96，面板左边 79、右边 59，都在内外两侧之间或更亮）；面板一圈亮边，左上与右下的弧最亮，与宣传视频那一帧一致。中间一版用强度 0 关暗边时，底板与面板左右直边外侧出现一列杂色（面板右边外侧一列到 139），改用色偏 0 后没有了。26 虚拟机只换 payload、临时设成 iOS 风格截图后还原：左上与右下的弧变亮，没有暗线。独立版部署到 MacBook，没有打开。
- iOS 风格在测试机上（2026-12-18，提案的检查点 C1）：MacBook 27.2.1 上装独立版，控制面板的「iOS style」开关切了三次，`defaults read com.apple.dock springboard-style` 依次读到 `ios`、没有这个键、`ios`；离屏自检写出 `the iOS style, search capsule collapsed 62×30 expanded 250×30, glass`。60 帧录屏里飞入约 0.4 秒、外圈的图标最后到；收起时飞出原先两三帧就没了（纵深弹到 10000，图标越过视点），把终点改到视点距离的一半后约 0.13 秒、边放大边淡出；关掉开关后回到 15 的淡出。胶囊点进去展开，打「safari」出了结果。26.6.2 虚拟机上：独立版的自检建成了玻璃；只换 payload 的注入版 23 个方法签名全部吻合、hook 装上，截图里有玻璃胶囊。没验的：27 上的注入版（MacBook 上注入版的开发构建卡在等 daemon 回话，与 iOS 风格无关），以及独立版设置窗口里的开关（要从 Dock 菜单打开，没点）。
  - 2026-12-18 补验 MacBook 上的注入版：开发版的登录项记录一直指着正式版的路径（开发构建改名前装在 `/Applications/LaunchpadAwakener.app`），launchd 按它拉起正式版的 daemon、申请正式版的服务名被拒；在那个路径放一个指向 `LaunchpadAwakenerDebug.app` 的临时符号链接后，开发版注入成功，23 个签名全吻合，打开 Launchpad 是 iOS 风格、顶部玻璃胶囊。
- 全局扫描（2026-11-11，只在开发机上，不碰 Dock）：单元测试覆盖找到持有目标类实例的那个槽、类不匹配时不误报、堆块小于实例大小时被筛掉、不是堆块的值（小整数、没映射的地址、未对齐的地址）一个都不解引用、多个槽持有同一对象时都报出来且用那个对象、持有不同对象时一个也不用、先扫的段有命中就不看后面的段、区域起点不按指针对齐时仍能找到里面对齐位置上的对象、堆块够大而第一个字根本不是类时既不认错也不把那个野地址交给 ARC、按类名查来的 Objective-C 类也能匹配（Dock 的两个全局走的就是这条路）。另有一条遍历本进程全部已加载镜像的真实 `__DATA` 段、拿一个没有全局持有的类去扫：那些段装满了别处留下的值，跑完不崩就是「三道筛子没有解引用不该碰的内存」的证据。`swift test` 合计 538 个测试通过，`RunScript.sh` 的完整构建与三个架构切片校验通过。
- **在真实的 Dock 里验证过了**（2026-11-11，用户亲自在一台 27.2（26B123）上运行）：`DockBar` 与 `DockGlobals` 都在 `__DATA,__common` 里，各只有一个槽持有它们——日志是 `Found DockBar in __DATA,__common, 1 slot(s)` 与 `Found DockCore.DockGlobals in __DATA,__common, 1 slot(s)`。控制面板开着时每三秒现场扫一次，近百次里每次都只找到那一个槽（那时每扫一次都写一行日志，这之后改成只有答案变化时才写）。
- **macOS 26 上也验证过了**（2026-11-11，在 26.6.2 的虚拟机里非交互跑的）：注入后两个全局同样各在 `__DATA,__common` 的一个槽里被找到，26 上 `DockGlobals` 是 Objective-C 类，日志写的就是 `Found DockGlobals in __DATA,__common, 1 slot(s)`；同一次注入 23 个方法签名全部吻合、两个 hook 都装上，离屏自检的网格、缩略图、选中材质、壁纸与 97 个图标都与改前一致。玻璃退回模糊是 26 上本来就有的降级（见「已知降级」），与这次改动无关。
- 多显示器（2026-11-11，只在开发机上，不碰 Dock）：单元测试覆盖选屏（开在 Dock 所在的屏；读不到、或那块屏已拔掉时退回主屏）、重配置回调的判断（Begin 之后的每个回调都算）、失去键盘焦点的判断表（0x1000 与 0xF102 收起，0x4000 等不收，正在输入或删除确认开着时不收）与类型 21 事件的读法、搜索框有字就算正在输入、`forceDockOntoDisplay:` 的替换与 `DisplayDescriptor.identifier` 的编码。`swift test` 合计 554 个测试通过，`RunScript.sh` 的完整构建与三个架构切片校验通过。没有部署到测试机：MacBook 改装了 15，26 虚拟机上当时装着另一项功能等用户验收的构建。多屏的效果、Dock 被拦住不换屏、失焦时 Dock 实际收到哪个码，都要在接着第二块屏的真机上看。

- 15 样式的角标（2026-12-18，只在开发机上，不碰 Dock）：先在 15.5 与 27.2 的 Dock 里读了 `ECSBItemLayer` 放角标、`ECSBGroupLayer` 开合时藏角标、`ECStatusLabelLayer` 定大小、位置与颜色的那几个函数（地址见上文「15 的角标」），4 个方法的编码从 26.0 到 27.2 的 17 个 Dock 二进制的 Objective-C 元数据里逐个读出、完全相同。单元测试（`StatusLabelLayerTests`）：64 点图标上一位数的角标落在 (48, 58, 27, 27)，图标上的角标按 `iconFrame` 放、伸出右缘与上缘不超过 1% 与 2%（`placesBadgeAsLaunchpad15Did`）；角标随文字变宽、过长时截断，图片按倍率出图；六种样式与两项辅助功能的胶囊与文字颜色，以及离屏 `CARenderer` 画出的红色胶囊与白字（`replicaMatchesDockColorsForEachIconStyle`）；文件夹显示所有页的纯数字之和，降到 0 时角标移除（`showsFolderSumOnFolderIcon`）；文件夹开合时第一页的角标藏起、打开完成后回来、合上时立刻藏起（`hidesBadgeDuringFolderThumbnailAnimation`）；角标在 `jitterLayer` 上、图片组之上之外，抖动时还在（`keepsBadgeOutOfImageGroupBlending`）；经控制器显示时启动来源、收起时停掉，更新只到点名的 App 与装着它们的文件夹，被新界面接管的来源不被旧界面停掉。`DockSignatureTests` 记下 4 个方法的编码，并核对它们不在启动前的整批清单里。没有在 Dock 里跑过，信息的「250」与 Dock 栏的角标是否同色同字要在测试 MacBook 上看。
- 日历的实时图标（2026-12-18，只在开发机上，不碰 Dock）：`initWithDate:calendar:format:` 的编码在 MacBook 27.2.1、26.6.2 虚拟机与开发机上都是 `@40@0:8@16@24q32`。单元测试（`LiveIconRendererTests`）：同一天画两次只差渲染噪声（几十个字节差 2 以内），与 App 自己的静态图标、与第二天的图都差上万个字节（`rendersCalendarForGivenDate`、`rendersDifferentImagesForDifferentDays`，这两条在 GitHub Actions 上跳过）；显示期间发 `NSCalendarDayChanged` 后图标先由前一天的图顶着、再换成新一天的，`tearDown()` 之后再发不再画（`rerendersAfterDayChangeWhileShown`）；CalendarUIKit 画不出时显示静态图标（`fallsBackToStaticIconWhenRenderingFails`）。`SystemPrivateInterfaceTests` 实际建了一个 `CUIKIcon`。CalendarUIKit 给出的图最小 256 像素见方，64 点 @2x 的请求也是这个尺寸，与静态图标相同。
- 日历图标改为自己拼、不再加载 CalendarUIKit（2026-12-18，只在开发机上）：见上文「日历的实时图标」最后一段的对照测试；之前那条记录里的 `CUIKIcon` 分类声明与 `OnDemandFramework` 已删掉。
- 时钟的实时图标（2026-12-18，开发机加测试 MacBook 上的独立版离屏自检，不碰 Dock）：新加的私有接口在 MacBook 27.2.1、26.6.2 虚拟机与开发机上编码一致，26.6.2 的时钟插件里也是 `HourHand`、`MinuteHand`、`Secondhand`。单元测试（`LiveIconRendererTests`）：10:08 画两次一样、与没有指针的表盘差上万个字节，3 点的时针与一刻的分针落在右半边（`composesHourAndMinuteHandsIntoClockFace`），10:08 与 10:38、有无秒针都画得不同（`rendersDifferentImagesForDifferentMinutes`，这两条在 GitHub Actions 上跳过）；没有指针图时画不出、提供者退回静态图标；整分与整秒的延迟、一个 0.01 秒后到来的整分真的叫醒定时器（`schedulesNextRenderOnMinuteBoundary`）；显示期间改时间、时区、语言各重画一次新的一分钟，外观变化重画同一分钟（`rerendersOnClockTimeZoneLocaleAndAppearanceChange`）；`tearDown()` 后定时器与通知都停（`stopsTimersOnTearDown`）；15 样式下偏好打开时按秒出图、定时器 1 秒内醒，iOS 风格下不读（`readsShowSecondHandPreferenceInDefaultStyle`）。六种样式里四种的预览图与小实验拼出的对照一致。MacBook 上独立版自检第一次在画指针时崩溃（见上文 CoreUI 那段），改为读出即拷贝后两次自检都是 `clock icon showing 17:50 … 256×256 pixels in 31 ms`，预取 209 个图标 0 个失败。没在 Dock 里跑过，换图标外观的通知与秒针偏好也没在测试机上实际触发过。
- iOS 风格的角标与秒针（2026-12-18，只在开发机上，不碰 Dock）：单元测试（`SpringboardBadgeLayerTests`）：64 点方块上一位数的角标是 26 × 26、右上各伸出 11 点，长文字加 12 点留白，单个字符用等宽数字；Mac 图标上量的是 824/1024 的圆角方块、尺寸按它与 64 点之比放大，文件夹量磨砂方块（`sizesBadgeAsSpringBoard`）；超过 65 点（随比例放大）从中间截断（`truncatesBadgeTextBeyond65Points`）；六种样式的底色与字色，离屏 `CARenderer` 画出红底白字与白底灰字（`colorsBadgeForEachIconStyle`）；来源报来时弹簧缩放进来、换数字时交叉淡化、清掉时先缩再移除，填格子时不带动画（`popsBadgeInAndOutWithSpring`）；秒针的旋转动画从当前秒起、60 秒一圈、无限重复、线性，指针尺寸照 SpringBoard，界面里只有时钟有，`tearDown()` 后停掉（`sweepsSecondHandContinuously`）；秒针六种样式的颜色与离屏画出的橙色指针（`colorsSecondHandForEachIconStyle`）；15 样式的界面仍是 Dock 的角标、文件夹的和不带分隔符、时钟没有秒针，iOS 样式换成自己的角标、带千分位、有秒针（`switchesAppearanceWhenStyleToggles`）。测试机上开关打开后的样子还没看。
- 透明图标样式画成红黑色的修复（2026-12-19，开发机加两台测试机的非交互验证，没有切换测试机的图标样式）：原因是复刻拿了 Dock 格子用的 `iconDescription`，却没有画格子下面的玻璃，见上文「图标与 Dock 栏同一套样式」。单元测试：独立版按浅色透明样式建的描述符画计算器，不透明处的平均颜色改前是 (0.229, 0.008, 0.031)，即黑底红图，改后是 (0.617, 0.617, 0.617) 的灰（`clearIconIsDrawnWhole`，在 GitHub Actions 上跳过）；四种透明与着色样式的描述符都不设 `background`、variant 依次是 3、3、2、2（`clearAndTintedStylesDrawNoBackground`）；六种样式下 App 图标的图像层都没有合成滤镜（`applicationIconCarriesNoCompositingFilter`）；着色样式换了 tint 会重画（`newTintRedrawsIcons`）；注入版把 mitigated 描述符交给界面、tint 仍从格子的描述符读（`DockIconAppearanceTests`）；`DockSignatureTests` 记下 `mitigatedIconDescription` 的编码。测试机上：MacBook（27.2.1）注入后 23 个方法签名全部吻合、日志 `Icon style is now 1: variant 0, background 0`、预取 272 个图标 0 个失败、Apps 格子照常出图，独立版自检 209 个 0 个失败；26.6.2 虚拟机只换 payload，同样拿到描述符、99 个 0 个失败，测完换回了原来的 payload。
- 日历图标的语言跟系统走（2026-12-19，开发机加测试 MacBook 上的独立版离屏自检，不碰 Dock）：开发机上先把新的 seam 接成旧行为，`CalendarIconLanguageTests` 失败在「宿主只带英文、系统中文时写 Sat」与「韩语、阿拉伯语、越南语、匈牙利语的全称跟着进程语言（英文）走」，改完全部通过，与 `CUIKIcon` 逐像素比的测试照旧通过；整套单元测试与两个 scheme 的构建都通过。MacBook（27.2.1，系统语言 `zh-Hans-CN`、`AppleLocale` 为 `zh_CN`）上独立版自检写出 `calendar icon for 2026-12-19 writing 周六 in zh_CN, 256×256 pixels in 15 ms`。同一天接着把时钟表盘的数字系统也改成跟系统语言走：先接成旧行为，`picksClockFaceInSystemLanguage` 失败在阿拉伯语与印地语该用 `.arab`、`.deva` 表盘却得到西方数字的表盘，改完通过；测试机上的系统语言是中文，表盘本来就是西方数字，没有再上测试机。注入版没在 Dock 里重跑：Dock 的 `Calendar.current` 本来就是系统语言，算法与 Foundation 的对照由单元测试守着。

## 已知降级

- 透明与着色图标样式下，图标照 Dock 画堆栈与文件夹格子的样子画，背后没有 Dock 栏格子那块透出背景的玻璃底，看上去和 Dock 栏上的同一个图标不完全一样。照搬格子的玻璃要给每个图标配一块背景采样层，一页几十个、翻页时都在动，没有做。
- 文本输入辅助进程不可用时（在「登录项」里关掉了它，或它反复退出），搜索与改名没有输入法，退回本地编辑。
- 文本输入辅助进程只在 27.2 上验证过，macOS 26 上没有试过。
- 改名的选区色固定为 15 深色外观下的蓝色，不随系统强调色变化。
- 辅助进程 2 秒内没起来时（刚登录、刚换了构建），那一次的删除确认是自己画的气泡；它随后才弹出的气泡会一闪即关。
- 删除确认是辅助进程弹的系统 `NSPopover`，样子随 26/27 的系统（玻璃材质、按钮形状），与 15 的不同。辅助进程不在时退回自己画的气泡，那是照 15 的尺寸画的平面近似：没有半透明材质，箭头与边框不连成一体，按钮按下时没有高亮。网页 App 与快捷指令在 15 里用「移除」的文案，复刻一律写「删除」。
- 玻璃背景：打开期间切换深浅色或辅助功能里的透明度、对比度，要到下次打开才跟上（界面每次打开都重建，没有注册 Dock 的外观观察者）。
- 背景是打开那一刻的静态截图，动态壁纸不会动（与 15 相同）；截不到时是 15 的径向渐变。
- 快速放进文件夹后，文件夹图标的缩略图在库发布新布局、页面重建时就滚回顶部；15 要等下次打开再关上这个文件夹才滚回。
- 捏合在用户关掉 Spotlight 的捏合之前不生效；Dock 能否收到捏合事件尚未在真机上确认。26 与 27.0 上捏合不归 Spotlight 进程，而由 Dock 自己的 `Spotlight` 对象跟手打开系统的 Apps（`-[Spotlight fluidGestureStart:]` 一族，27.2 删掉了），不经过 `sendLaunchAppsBrowsing`，复刻拦不到；同样要先在触控板设置里关掉系统的捏合。
- 点 Dock 上别的图标关闭界面后 0.5 秒内按 Launchpad 键或触发角，这一下会被当作 Apps 图标的请求吞掉。
- 再次打开的位置不跨 Dock 重启保存（与 15 相同）。
- 满 5 行的 15 式文件夹在 15 的公式里只在底边高于 30 点时才往下多伸 30 点；按公式，1920×1080 上 Dock 在侧边时也照样伸到离屏幕底边约 2 点，没有在真机上看过。不伸时每页的格子比主页的矮 6 点，界面层拖动的落点与让位按页格子自己的格子算（网格的 bounds 除以行列数取整，与 `ECGridLayer` 同一公式），不会因此偏移。独立版里伸完会贴到屏幕底边时就不伸，面板下沿离屏幕底边约 31 点。
- 文件夹开着时让 Dock 滑走，只在指针不在 Dock 上、Dock 没有键盘焦点时立刻开始，15 与 27.2 的 Dock 都是这样；Dock 藏起来时指针推到屏幕边会不会把它叫回来，没有验证。
- 拖到 Dock：没有 15 那种悬停在 Dock 图标上的效果（弹开堆栈、悬停进 App Exposé），那些来自复刻不发的「在内移动」消息。开着放大时，松手后 Dock 可能一直放大到下一次鼠标移动（逆向推断，没有验证）。独立版不支持拖到 Dock：它在另一个进程里，露出 Dock 时也一样。从文件夹里拖出的 App 松在废纸篓上不问删除：它回到了关着的文件夹里，没有自己的图标可以指向。
- 拖动 Dock 栏里的图标：Launchpad 开着时拖 Dock 的分隔条改了 Dock 大小，给 Dock 留的高度要到下次打开才跟上。只跟左键；Dock 拖图标的那段时间里，复刻的窗口对指针是透明的，指针下要是另有 App 的窗口，它会看到拖动经过（Dock 图标的拖动不允许任何操作，它收不下）。
- 多显示器只做到 15 的程度：只开在 Dock 所在的那块屏，不同时出现在几块屏上。这套做法还没有在接着第二块屏的真机上验证过。
- 在另一块屏点别的 App 时，Dock 收到的焦点通知是 0x1000 还是 0x4000 没有实机核对；是 0x4000 时照 15 不收起。每个通知的码都写进 info 日志（`Key focus notification …`）。
- 图标缓存不清旧尺寸：在尺寸不同的几块屏之间来回换 Dock，Dock 进程里就多存几份图标。
- 新装 App 的蓝点：从 Launchpad 以外启动后，要到下次打开 Launchpad 才消失，并且依赖 Spotlight 记下的使用时间；关掉 Spotlight 索引时只有从 Launchpad 启动才会清掉。测试版 App 的黄点与屏幕使用时间的沙漏标记没有做。
- 27 上的自搭玻璃刻意不照 27 的 `NSGlassEffectView`：高光借 26 的几何、滤镜暗边关掉，为的是与 26 和宣传视频一致。它和 27 系统里活动窗口的玻璃因此不完全一样；Dock 自己的玻璃走 SwiftUI 的材质管线，它的参数没有读过。
- macOS 26 上没有玻璃背景：26 的 `DockGlassMaterialLayerController` 用的是 `configureUsingConfiguration:` 与 `rebuildLayersWithEnvironment:`，签名核对不过，`springboard-background` 设成 `glass` 也退回带 15 三个滤镜的模糊。
- 透明与着色样式下的图标在 26 与 27 的测试机上都还没有亲眼看过：修好之后只在开发机上画出、量了颜色，测试机上的图标样式没有切过去。
- 2026-11-22 复核 15.5 反汇编时查出、没有照做的小差异（多为静态推断，没在 15 上实测，细节在逆向笔记 §1.5、§2.8、§3、§4.6）：改名时点面板空白处，15 不结束改名，复刻会提交；点隐藏搜索框所在的位置，15 不关文件夹而是激活那个看不见的搜索框；文件夹打开途中点标题，15 照样进入改名，复刻不理；主网格缩小后露出的屏幕最边缘一圈，15 按下就关文件夹，复刻也是松开才关；翻进满页后原地松手，15 落在指针下（左缘时是该行第 0 列），复刻落在最后一格。
- 自搭玻璃的参数只在 26.6.2 与 27.2.1 上读过：26 的其他小版本按 26.6.2 的表，28 及以后按 27 的表，系统改了 `NSGlassEffectView` 的参数也不会跟着变，要照「自搭玻璃：参数从哪来」重新取。
- 新一代芯片的 Mac 上，27 的 Dock 可能加载另一个切片 `arm64e.x1`（macOS 27 新增的 `CPU_SUBTYPE_ARM64E_X1`）。这不再影响找全局变量——扫描不比对 UUID、也不用按切片记的地址，2026-11-11 起两个切片一视同仁；但手边没有这类 Mac，payload 能否注入这种进程仍未验证过。
- 系统录屏与屏幕共享的画面里，玻璃文件夹面板（iOS 的与 15 的都会）上的图标背后会多出一块屏幕上并没有的浅色方块，出现在面板里的图标重画的那一刻（打开动画收尾时每个图标重画一次，时钟的秒针一直在重画）。屏幕上实际没有：2026-12-20 用户开盖目视过，同一时刻 `screencapture -x` 的无损截图也没有；`screencapture -v`、ScreenCaptureKit 的整屏与单窗口录制都有。推测是系统录制只重新合成变化区域时，玻璃背板的采样与整屏合成不一致。录宣传片时用一扇每帧都在变、肉眼看不出的全屏透明覆盖层逼系统每帧合成整屏，绕开了它；产品里没有处理。
- 2026-12-20 录宣传片时见过两次、没有查的图标样式小毛病：打开期间从透明切到着色，录像里有一帧闪回浅色图标；切换图标样式时图标偶尔空白一秒左右，事后没能重现。
- App 与文件夹的名字不随系统语言变：App 的名字只在第一次发现它时用 `FileManager.displayName(atPath:)` 取一次（取的是当时的语言），存进布局库后不再更新（布局库里没有改 `apps.title` 的语句）；文件夹名本来就是存下的文字。2026-12-20 把测试 MacBook 改成英文后看到，「系统设置」「网易云音乐」和几个中文文件夹名都没变。15 改语言后会不会更新这些名字，没有在 15 的虚拟机上核对过。

## 自搭玻璃：参数从哪来

`SpringboardGlassParameters` 的数值都是从 `NSGlassEffectView` 身上读的：在一扇**成为 key 的窗口**里放一个 regular 样式的玻璃视图，等它建好图层，再从图层树里读背板、滤镜、距离场与高光层。2026-12-20 在测试 MacBook 的 27.2.1（26B131）与 26 虚拟机的 26.6.2（25G83）上各读了一遍，11 个形状（30×250，以及短边 48、64、70、84、96、120、160、192、400 的正方形和 560×640），浅色深色各一份；每个形状先读活动态，再让同一 App 的另一扇窗口成为 key、读一遍非活动态作对照。全部活动态读数整理成测试夹具 `GlassActiveReadings.json`，`SpringboardGlassReadingsTests` 逐个采样点、逐项核对表。

2026-12-18 第一次取参时窗口从不上屏、也不是 key，读到的是非活动态：没有高光层，滤镜换了一组参数，`inputKeyFillHighlight*` 那道暗边露在外面，就是玻璃边上那圈 1 像素的暗线。窗口要成为 key，App 必须在前台，所以取参程序要打成 `.app`、经 `open` 启动；经 ssh 直接跑可执行文件拿不到前台，窗口一直不是 key。

**结论**（代码注释里有每个系统几个尺寸的原始读数）：

- 两个系统的变化都只看形状的短边（下面记作 s），不看长边，也不看圆角。很多量在 s 从 64 到 160 之间线性变大，记 g = (s − 64)/96，夹在 0 到 1 之间。
- 27 的背板：内折射 −min(s/2, 60)、高 min(s/4, 20)；外折射 max(16, s/4)、高 max(16, 0.2s)、不透明度 0.6；模糊半径 5，模糊不透明度 0.8g、0.4g、0.5、1，模糊距离 −s/2、−1、0、0；bleed 0.35s，模糊半径 s > 64 时 min(0.35s, 160)、否则 0，不透明度浅色 0.5g、深色 0.8g；阴影不透明度浅色 0.04 + 0.36g、深色 0.04 + 0.56g，半径 4 + 20g，向下偏 8，填充黑色 α 0.3；环形阴影 0.06。面：浅色白点 1.03、黑点 0.4，深色白点 1.125、黑点 0.125，深色的最大亮度从 0.6 按每点 1/160 降到 0.35。滤镜里的暗边（`inputKeyFillHighlight*`）：读数是强度 0.4、色偏 −0.25，spread 浅色 96°、深色 75°，SDR 下浅色 106°；表里色偏刻意设 0、强度照读数（见上文「高光层」）。`inputClamp` 浅色 1.0696、深色 1.3083。背板 `scale` 浅色 s 不到 145、深色不到 154 时为 0.5，否则 0.25；`marginWidth` s > 64 时 0.35s（bleed 够得着的地方），否则 16（外折射够得着的地方）；距离场 `smoothness` 8。
- 26 的背板：内折射 −min(0.8s, 60)、高 0；外折射 0.2s、高 0.125s、不透明度 0.3；模糊半径从 s = 48 的 16/3 线性涨到 s = 160 的 8，模糊不透明度 1、0.5、0.5、1、1，模糊距离 −s/2、−1、0、0、0.2s；bleed 0.35s，模糊半径 s > 64 时 min(0.7s, 160)，不透明度同 27；阴影量 min(0.625s, 75)、高 0.4s、半径 24、s > 64 时模糊 40，不透明度从 s = 48 到 160 浅色 0.5 降到 0.25、深色 0.4 降到 0.25，SDR 阴影 0.08 涨到 0.24，振动贡献 g；SDR 保持色调开、白点 0.97，SDR 渐变距离 −1、−0.5；`inputClamp` 浅色 1.0696、深色 1。面：s > 64 时换一组值（浅色黑点 0.85→0.5，深色白点 0.45→0.6、黑点 0.1→0.2，填充 α 0.25→0.4），浅色白点恒为 1.03。`marginWidth` s > 64 时取阴影（阴影量加 8 点偏移）与 bleed（0.35s）里够得远的那个，否则 0.2s；`scale` 0.25，`smoothness` 0。26 的滤镜没有 `inputKeyFillHighlight*`、`inputBlurFill*`、`inputRingShadow*`、`inputAberration*` 与 `inputFaceColorMatrixMaxLuma*`，表里也就没有。
- 距离场的输出上限（`CASDFOutputEffect.maximum`）没找到公式：它随阴影的半径与不透明度变（27 浅色 s = 160 与 26 深色读到同一个 37.9028，两处都是半径 24、不透明度 0.4），但试过的高斯衰减形式误差到 0.39，所以按采样点之间直线插值，采样点之外取端点的值。27 的采样点在 70、84、96、120、160，26 的在 48、64、70、84、96、120、160。
- 高光层（读数；表里 27 的几何换成 26 的、角度都按 π − θ 换算，见上文「高光层」）：27 上 key 光角度 0、fill 光 π，spread 在 s ≤ 96 时 80°、s ≥ 192 时 90°、中间线性，`curvature` 0.75，`smoothness` 8，三个 `diffuse*Scale` 为 8、0.15、0.65，颜色矩阵浅深相同；26 上 key 光 −45°、fill 光 135°，spread 在 s ≤ 160 时 90°、192 时 141.56°、s ≥ 400 时 160°（中间只有一个读数，所以按读数之间直线插值），`curvature` 0.7，`smoothness` 0，颜色矩阵浅深各一个。两边都是白色、强度 0.5、高 1，scale 1、offset 0，滤镜的 `inputClamp` 1。颜色矩阵是滤镜打印出来的四位小数。
- 提案原想按「小于 100、100–300、更大」三档取值，读出来的却是随短边连续变化（只在 64 点处有几项跳一次），所以表照读到的规律写成按短边算，动画途中不会在档位之间跳变。
- `NSGlassEffectView` 的内容支里还有一层白底、带 `vibrantColorMatrix` 滤镜的面，它的矩阵透明度一行全为 0，不画东西，是给内容做振动效果的，没有照搬。

**系统升级后重新取一次**（玻璃明显不对时，或者想确认参数没变）。取参程序会让窗口上屏几秒、抢走前台，**只在测试机上跑**，开发机上不跑：

1. 在开发机上编下面的程序并打成 `.app`，拷到测试机（26 用虚拟机，它没装开发工具，不能在那里编）。

   ```bash
   mkdir -p ActiveGlassHarvest.app/Contents/MacOS
   xcrun swiftc -O -target arm64-apple-macos26.0 ActiveGlassHarvest.swift -o ActiveGlassHarvest.app/Contents/MacOS/ActiveGlassHarvest
   /usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string ActiveGlassHarvest' \
       -c 'Add :CFBundleIdentifier string com.MxIris.LaunchpadAwakener.ActiveGlassHarvest' \
       -c 'Add :CFBundlePackageType string APPL' ActiveGlassHarvest.app/Contents/Info.plist
   codesign --force --sign - ActiveGlassHarvest.app
   rsync -a ActiveGlassHarvest.app JH@192.168.50.13:/tmp/
   ```

2. 在测试机上经 `open` 启动，让它进前台（`-W` 等它跑完，`--stdout` 收输出）：

   ```bash
   ssh JH@192.168.50.13 'caffeinate -u -t 3; open -W --stdout /tmp/active-glass-27.txt /tmp/ActiveGlassHarvest.app --args \
       30x250x15 48x48x10 64x64x12 70x70x18 84x84x13 96x96x16 120x120x18 160x160x20 192x192x24 400x400x30 560x640x38'
   ```

   参数是「宽x高x圆角」。每个尺寸、每种明暗打印两遍整棵图层树：`== size … key=true active=true` 之后是活动态，`== same, after another window took key` 之后是非活动态。先看第一行的 `key=true active=true`，不是 true 就是没拿到前台，读数作废。读出来对不上表里的规律时，在附近加密采样找新的拐点。
3. 把输出拷回开发机，用下面的脚本重新生成夹具，跑 `SpringboardGlassReadingsTests`：对不上的输入、尺寸和读数都会写在失败信息里，照着改表和代码注释里的读数。脚本从 `active-glass-27.txt`、`active-glass-26.txt` 读整棵树，从 `active-glass-27-matrix.txt` 读 27 高光层的颜色矩阵：2026-12-20 读 27 时程序还把矩阵打印成截断的字节，于是另用会打印矩阵的版本（就是下面这份）读了 84 与 560×640。现在重读时，把 27 的同一份输出再存一份叫这个名字即可。

   ```bash
   python3 -I extract_fixture.py <放三份输出的目录> LaunchpadAwakenerPackage/Tests/LaunchpadAwakenerSpringboardCoreTests/Resources/GlassActiveReadings.json
   ```

4. 在两台测试机上用 `osascript -l JavaScript` 读一遍头文件里声明的方法的类型编码（`class_getInstanceMethod` 加 `method_getTypeEncoding`；方法不存在时 `method_getTypeEncoding` 会抛异常，要逐个 `try`），确认没变；再跑 `SpringboardGlassLayerTests` 与 `SystemPrivateInterfaceTests`（前者核对「表里的每个输入都是这台机器上的滤镜认得的」，以及高光在离屏渲染里画得出来）。新的大版本（28）先沿用 27 的表，读出来不同时再加一张表。

<details>
<summary>取参程序 <code>ActiveGlassHarvest.swift</code></summary>

```swift
import AppKit
import ObjectiveC

// Prints the whole layer tree NSGlassEffectView builds for regular glass while its window is key, then again
// after another window of this app took key status, for each "WIDTHxHEIGHTxRADIUS" argument, light and dark:
// every layer's class, name, frame, opacity, compositing filter and own properties, every filter's inputs, and
// every CASDFLayer's effect with all of its properties. The windows go on screen for about two seconds each.

final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

func describe(_ value: Any?) -> String {
    guard let value else { return "nil" }
    let object = value as AnyObject
    if CFGetTypeID(object) == CGColor.typeID {
        let color = object as! CGColor
        let extended = color.converted(to: CGColorSpace(name: CGColorSpace.extendedSRGB)!, intent: .defaultIntent, options: nil) ?? color
        return "color(" + (extended.components ?? []).map { String(format: "%.4g", $0) }.joined(separator: ",") + ")"
    }
    if let number = object as? NSNumber {
        return String(format: "%.9g", number.doubleValue) + "<" + String(cString: number.objCType) + ">"
    }
    if let structValue = object as? NSValue, !(object is NSNumber), String(cString: structValue.objCType).hasPrefix("{CAColorMatrix") {
        var floats = [Float32](repeating: 0, count: 20)
        floats.withUnsafeMutableBytes { structValue.getValue($0.baseAddress!, size: $0.count) }
        return "matrix(" + floats.map { String(format: "%.6g", $0) }.joined(separator: ",") + ")"
    }
    if let data = object as? Data {
        // A colour matrix: 20 floats, four rows of five.
        let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float32.self)) }
        return "floats(" + floats.map { String(format: "%.6g", $0) }.joined(separator: ",") + ")"
    }
    if let array = object as? [Any] {
        return "[" + array.map { describe($0) }.joined(separator: ", ") + "]"
    }
    return "\(value)".replacingOccurrences(of: "\n", with: " ")
}

/// The declared properties of `object`'s class and its superclasses, stopping before `stopClass`.
func propertyNames(of object: AnyObject, stoppingBefore stopClass: AnyClass) -> [String] {
    var names: [String] = []
    var currentClass: AnyClass? = type(of: object)
    while let someClass = currentClass, someClass != stopClass {
        var count: UInt32 = 0
        if let properties = class_copyPropertyList(someClass, &count) {
            for index in 0 ..< Int(count) {
                names.append(String(cString: property_getName(properties[index])))
            }
            free(properties)
        }
        currentClass = class_getSuperclass(someClass)
    }
    return names
}

/// Private CALayer keys worth seeing on any layer, read only where the layer answers to them.
let extraLayerKeys = ["gain", "wantsExtendedDynamicRangeContent", "contentsHeadroom", "allowsGroupBlending", "allowsGroupOpacity"]

func dump(_ layer: CALayer, depth: Int, reference: CALayer) {
    let indent = String(repeating: "  ", count: depth)
    let className = NSStringFromClass(type(of: layer))
    var line = "\(indent)\(className) name=\(layer.name ?? "nil") frame=\(layer.convert(layer.bounds, to: reference)) opacity=\(layer.opacity)"
    line += " hidden=\(layer.isHidden) compositingFilter=\(describe(layer.compositingFilter)) cornerRadius=\(layer.cornerRadius)"
    print(line)
    for key in extraLayerKeys where layer.responds(to: NSSelectorFromString(key)) {
        print("\(indent)  .\(key)=\(describe(layer.value(forKey: key)))")
    }
    for key in propertyNames(of: layer, stoppingBefore: CALayer.self) {
        print("\(indent)  .\(key)=\(describe(layer.value(forKey: key)))")
    }
    for case let filter as NSObject in (layer.filters ?? []) + (layer.backgroundFilters ?? []) {
        print("\(indent)  filter type=\(describe(filter.value(forKey: "type"))) name=\(describe(filter.value(forKey: "name")))")
        for inputName in filter.value(forKey: "inputKeys") as? [String] ?? [] {
            print("\(indent)    \(inputName)=\(describe(filter.value(forKey: inputName)))")
        }
    }
    if className == "CASDFLayer", let effect = layer.value(forKey: "effect") as? NSObject {
        print("\(indent)  effect \(NSStringFromClass(type(of: effect)))")
        for key in propertyNames(of: effect, stoppingBefore: NSObject.self) {
            print("\(indent)    \(key)=\(describe(effect.value(forKey: key)))")
        }
    }
    for sublayer in layer.sublayers ?? [] {
        dump(sublayer, depth: depth + 1, reference: reference)
    }
}

func pump(seconds: Double, views: [NSView]) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        for view in views {
            view.layoutSubtreeIfNeeded()
            view.window?.displayIfNeeded()
        }
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
}

func harvest(size: NSSize, cornerRadius: CGFloat, isDark: Bool) {
    let window = KeyableWindow(contentRect: NSRect(x: 200, y: 200, width: size.width + 200, height: size.height + 200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    let contentView = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
    contentView.wantsLayer = true
    window.contentView = contentView
    let glassView = NSGlassEffectView(frame: NSRect(x: 100, y: 100, width: size.width, height: size.height))
    glassView.cornerRadius = cornerRadius
    contentView.addSubview(glassView)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    pump(seconds: 1.5, views: [contentView])
    print("== size \(Int(size.width))x\(Int(size.height)) radius \(cornerRadius) \(isDark ? "dark" : "light") key=\(window.isKeyWindow) active=\(NSApp.isActive)")
    dump(contentView.layer!, depth: 0, reference: glassView.layer!)

    // Another window of this app takes key status: the glass's window is now inactive.
    let otherWindow = KeyableWindow(contentRect: NSRect(x: 20, y: 20, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
    otherWindow.makeKeyAndOrderFront(nil)
    pump(seconds: 1.5, views: [contentView])
    print("== same, after another window took key: key=\(window.isKeyWindow)")
    dump(contentView.layer!, depth: 0, reference: glassView.layer!)
    otherWindow.orderOut(nil)
    window.orderOut(nil)
}

_ = NSApplication.shared
NSApp.setActivationPolicy(.regular)
print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
for argument in CommandLine.arguments.dropFirst() {
    let numbers = argument.split(separator: "x").map { CGFloat(Double($0)!) }
    for isDark in [false, true] {
        harvest(size: NSSize(width: numbers[0], height: numbers[1]), cornerRadius: numbers[2], isDark: isDark)
    }
}
```

</details>

<details>
<summary>生成夹具的脚本 <code>extract_fixture.py</code></summary>

```python
# -*- coding: utf-8 -*-
"""Turns the active-window glass readings into the test fixture GlassActiveReadings.json."""
import json, re, sys

def parse_value(raw):
    raw = raw.strip()
    if raw == "nil":
        return None
    match = re.fullmatch(r"(-?[\d.e+-]+)<([a-zA-Z])>", raw)
    if match:
        number, code = float(match[1]), match[2]
        return {"flag": bool(number)} if code in ("c", "B") else {"number": number}
    match = re.fullmatch(r"color\(([^)]*)\)", raw)
    if match:
        return {"color": [float(part) for part in match[1].split(",")]}
    match = re.fullmatch(r"NSSize: \{(-?[\d.]+), (-?[\d.]+)\}", raw)
    if match:
        return {"size": [float(match[1]), float(match[2])]}
    match = re.fullmatch(r"matrix\(([^)]*)\)", raw)
    if match:
        return {"matrix": [float(part) for part in match[1].split(",")]}
    return {"raw": raw}

def read(path, matrix_by_appearance):
    samples = []
    sample = None
    context = None
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n")
        if line.startswith("== size"):
            match = re.match(r"== size (\d+)x(\d+) radius ([\d.]+) (\w+) key=true", line)
            sample = {"width": int(match[1]), "height": int(match[2]), "cornerRadius": float(match[3]), "appearance": match[4],
                      "backdrop": {}, "inputs": {}, "field": {}, "highlight": {"effect": {}}}
            samples.append(sample)
            context = None
            continue
        if line.startswith("== same"):
            sample = None
            continue
        if sample is None:
            continue
        stripped = line.strip()
        if stripped.startswith("CABackdropLayer name=@0"):
            context = "backdrop"; continue
        if stripped.startswith("CASDFLayer name=@0"):
            context = "field"; continue
        if stripped.startswith("CASDFLayer name=@2"):
            context = "highlight"
            sample["highlight"]["opacity"] = float(re.search(r"opacity=([\d.]+)", stripped)[1])
            continue
        if re.match(r"^(CALayer|CASDFElementLayer|_TtC|CAPortalLayer|NSView|SwiftUI|filter type|effect )", stripped):
            if stripped.startswith("filter type") or stripped.startswith("effect "):
                if context == "highlight" and stripped.startswith("effect "):
                    context = "highlightEffect"
                continue
            if context in ("field", "highlight", "highlightEffect"):
                context = None
            continue
        if context is None:
            continue
        match = re.match(r"^(\.?)(\w+)=(.*)$", stripped)
        if not match:
            continue
        is_layer_property, key, raw = match[1] == ".", match[2], match[3]
        value = parse_value(raw)
        if value is None:
            continue
        if context == "backdrop":
            if is_layer_property and key in ("scale", "marginWidth"):
                sample["backdrop"][key] = value["number"]
            elif not is_layer_property and key.startswith("input") and key != "inputSourceSublayerName":
                sample["inputs"][key] = value
        elif context == "field":
            if key in ("smoothness", "minimum", "maximum"):
                sample["field"][key] = value["number"]
        elif context == "highlight":
            if is_layer_property and key in ("smoothness", "gaussianRadius", "effectOffset"):
                sample["highlight"][key] = value["number"]
            elif key == "inputColorMatrix":
                sample["highlight"]["colorMatrix"] = value.get("matrix") or matrix_by_appearance[sample["appearance"]]
            elif key == "inputClamp":
                sample["highlight"]["colorMatrixClamp"] = value["number"]
        elif context == "highlightEffect":
            sample["highlight"]["effect"][key] = value
    return samples

def matrices(path):
    found = {}
    appearance = None
    in_highlight = False
    for line in open(path, encoding="utf-8"):
        if line.startswith("== size"):
            appearance = re.match(r"== size \S+ radius \S+ (\w+)", line)[1]
        stripped = line.strip()
        if stripped.startswith("CASDFLayer name=@2"):
            in_highlight = True
        match = re.match(r"inputColorMatrix=matrix\(([^)]*)\)", stripped)
        if match and in_highlight:
            matrix = [float(part) for part in match[1].split(",")]
            assert found.get(appearance, matrix) == matrix
            found[appearance] = matrix
            in_highlight = False
    return found

harvest = sys.argv[1]
output = sys.argv[2]
fixture = {
    "27": read(f"{harvest}/active-glass-27.txt", matrices(f"{harvest}/active-glass-27-matrix.txt")),
    "26": read(f"{harvest}/active-glass-26.txt", {}),
}
for version, samples in fixture.items():
    assert len(samples) == 22, (version, len(samples))
    for sample in samples:
        assert sample["highlight"].get("opacity") == 1.0 and "colorMatrix" in sample["highlight"], (version, sample["width"])
with open(output, "w") as file:
    file.write("{\n")
    for versionIndex, (version, samples) in enumerate(sorted(fixture.items())):
        file.write(f' "{version}": [\n')
        file.write(",\n".join("  " + json.dumps(sample, sort_keys=True, separators=(",", ":")) for sample in samples))
        file.write("\n ]" + ("," if versionIndex == 0 else "") + "\n")
    file.write("}\n")
print("wrote", output)
```

</details>

几个读数上的坑：同一进程里连续建很多窗口偶尔会崩，崩了就把剩下的尺寸分开跑；`inputShadowOffset` 是 `CGSize`（两个 double），按 float 读会读错；`inputColorMatrix` 一类是 `NSValue`，不是 `NSData`；数值按 float 存的会读成 0.959999979 这样，表里写 0.96，测试按 float 的精度比。

## 新的 Dock 构建：什么都不用做

payload 不认 Dock 的构建号，也不带任何按构建登记的地址。它要的两个全局变量在第一次用到时现找（见上文「关键设计决策」），所以 macOS 26 与 27 的任何 Dock 构建——包括还没发布的——装上就能用，升级系统当天不需要做任何事。

这是日志里应该看到的两行，默认级别，不加 `--info` 也看得到：

```
Found DockBar in __DATA,__common, 1 slot(s)
Found DockCore.DockGlobals in __DATA,__common, 1 slot(s)
```

第二行的类名是 `class_getName` 给的：27 的 `DockGlobals` 是 Swift 类，新的 Objective-C 运行时把它反混淆成「模块.类名」（查找时用的仍是改编名 `_TtC8DockCore11DockGlobals`）。26 上它是 Objective-C 类，那一行写作 `Found DockGlobals in __DATA,__common, 1 slot(s)`。

每一行只在答案变化时写一次，不是每次扫描都写：控制面板开着时每隔几秒就问一次状态，而每次问都现场扫一遍。所以一次 Dock 的生命周期里通常就这两行。重复的那些落在 debug 级，而 debug 级默认根本不记录，`log show --debug` 也看不到；要看它们就在扫描发生时开着 `log stream --level debug`（2026-11-11 在 26.6.2 的虚拟机上这样看过，控制面板开着时每三秒一对）。

真正可能被新构建打破的只剩方法签名。安装 hook 之前，复刻会把它要调的全部 Dock 方法按类型编码整批核对，一处不符就一个 hook 都不装，并把实际读到的编码写进日志。所以升级系统后只需要看一眼：

```bash
ssh JH@192.168.50.13 '/usr/bin/log show --last 5m --predicate '"'"'subsystem == "com.MxIris.LaunchpadAwakener"'"'"''
```

`Checked N Dock method(s), 0 mismatch(es)` 加 `Installed 2 hook(s)` 就是好的；随后的 `Installed 1 optional hook(s)` 是显示期间把 Dock 留在原屏的那一个，换成 `Optional hooks not installed` 时只是少了这一项。通知中心的角标那批装好时是 `Installed 2 hook(s) on the Dock's Notification Center badges`，接着一行 `Asked Notification Center to send every badge again`（Dock 还没建好连接时换成 `… it will send every badge when it authenticates`）；装不上时是 `The hooks on the Dock's Notification Center badges are not installed: …`，只是少了通知中心的角标。有 mismatch，或者两行 `Found …` 里缺了一行，才进入下一节。

拖到 Dock 用到的 18 个方法另成一批核对（`DockDropTarget.requiredMethods`），对上时是 info 级的 `The Dock's drag events match`，不符时只停用这一项，默认级别多一行 `The Dock lacks …; nothing dragged onto the Dock is kept there`，同样照下一节核对。它要的 `DragController` 第一次拖到 Dock 时才扫，找到时日志是 `Found DragController in __DATA,__common, 1 slot(s)`。

这四行都是默认级别，留在日志库里，所以上面的命令不必加 `--info`，隔几天回头查也还在。在 2026-11-11 之前它们是 info 级，而 info 只留在内存缓冲里：那时注入过了两小时就查不到了（实测，同一次注入的 `Channel to the app is open` 还在），所以改成了默认级别。

**2026-11-08 曾经为 26.0 到 27.2 的 24 个正式构建各登记过一条构建档案**（去重后 16 个二进制），每条都要下完整更新包、取出 Dock、建 IDA 库、从反汇编里读出两个全局变量的地址。那套流程连同它维护的表一起取消了，取而代之的是运行时扫描；留在下面的是其中仍然用得上的部分——只在要核对一个构建的方法签名时才需要。

## 方法签名不符时：取那个构建来核对

1. 取那个构建的 Dock。`/Volumes/Firmwares/macOS/` 存着 26.0 到 27.2 的全部完整更新包（`<版本>_<build>_universal.zip`，只给特定机型的构建以机型命名）。更新的版本用 `ipsw download appledb --os macOS --type ota --release --json` 查出 `active_url` 与 `sha256`，`aria2c` 开 16 个连接下载，再用 `openssl dgst -sha256` 核对（`aria2c` 自带的校验是单线程的，17 GB 要十几分钟）。旧包所在的 CDN 节点慢，一个包十几 MiB/s，多个包要并行下。
2. 取出 Dock：`ipsw ota extract <包> --pattern 'System/Library/CoreServices/Dock\.app/Contents/(MacOS/Dock|Info\.plist|version\.plist)$' --confirm --output <目录>`，约一分钟。`TMPDIR` 与输出目录要在同一个卷上，否则最后一步改名报 `cross-device link`。先比 arm64e 切片的 UUID（`dwarfdump --uuid`）：和已经核对过的某个构建相同，就不必再往下走。
3. 把新 Dock 放进 `/Volumes/RE/Dock/<版本>/`，用 reverse-engineering skill 的脚本导出头文件，用 `idax binary --arch arm64e` 建 IDA 库（27 的 Dock 另有 `arm64e.x1` 切片，不加 `--arch` 会选错）。
4. 核对签名：用 `ipsw class-dump <Dock> --arch arm64e --re -V` 导出声明，把复刻用到的类（`WALayerKitWindow`、`WAWindow`、`DockBar`、`DisplayDescriptor`、`EC*` 图层、`Spotlight`、`DockAppEventHandler`、玻璃的四个类、`IconAppearance`、`Environment`、卸载器与 `CALayer` 的分类，以及拖到 Dock 的 `DockAnimationThread`、`DockEventQueue`、`DragController`、`DOCKFileTileFactory`、`Tile`）和同一大版本里已核对过的构建逐个对照。26.0 到 27.2 里不同的只有复刻没用到的方法。
5. 部署到同一大版本的测试机，看日志里 `Checked N Dock method(s), M mismatch(es)`：日志会写出不符的那几个的新编码，逐个核对后改对应 proxy 协议或 hook 方法的 Swift 类型（编码由它推出；init 的签名直接改字符串），并更新 `DockSignatureTests` 里记的编码。

两行 `Found …` 里缺了一行时，要查的是另一回事：那个构建把单例放在了扫描没覆盖的地方，或者 Dock 还没建好它。先在测试机上多等一会儿再看一次日志；确实一直找不到，就在那个构建的 IDA 库里看 `-[DockBarSystemDefinedEventHandler handleSystemDefinedEvent:type:]` 处理 Launchpad 键（系统定义事件子类型 9、键码 104）的分支，顺着向一个全局发 `keyFocusController`（那是 `DockBar`）、向另一个发 `slowMotionAllowed`（那是 `DockGlobals`）的两处 `ADRL` 加 `LDR`，确认那两个地址落在哪一节——`DockGlobalScanner` 扫的是 `__DATA` 的 `__common`、`__bss`、`__data`。

## 延伸阅读

- [术语表](../Glossary.md)
- 15.5 的界面规格：`/Volumes/RE/Dock/15.5/Notes/LaunchpadMainInterface.md`
- 15.5 的文件夹与拖动：`/Volumes/RE/Dock/15.5/Notes/LaunchpadFoldersAndDragging.md`（建文件夹与放进文件夹的逐帧时序在 4.11）
- 15.5 的背景与进出场、27.2 的壁纸来源：`/Volumes/RE/Dock/15.5/Notes/LaunchpadBackgroundAndAnimations.md`
- Launchpad 怎样让 Dock 露出与滑走（15.5、26.x、27.2），27.2 玻璃 Dock 的上沿：`/Volumes/RE/Dock/27.2/Notes/DockVisibilityAndFloor.md`
- 27.2 的 `EC*` 图层与图标：`/Volumes/RE/Dock/27.2/Notes/ECLayerReuse.md`
- 27.2 的玻璃材质：`/Volumes/RE/Dock/27.2/Notes/GlassMaterial.md`
- 捏合手势：`/Volumes/RE/Dock/27.2/Notes/PinchGesture.md`
