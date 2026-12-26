# 独立版 Launchpad：实现说明

> 配套提案见 [不注入 Dock 的独立版 Launchpad](../Evolutions/0002-standalone-launchpad.md)。
> 本文记录实际落地的实现、与提案的差异，以及当前覆盖范围与已知降级。面向维护者。
> 注入版的实现说明见 [Launchpad 复刻：实现说明](LaunchpadReplica.md)，两版共用的界面层细节都在那里。

## 背景与目标

独立版是一个普通的 App，自己开一扇盖住 Dock 所在那块屏幕的窗口，画出与注入版相同的 macOS 15 Launchpad，不注入 Dock、不需要关 SIP。两版共用 `LaunchpadAwakenerSpringboardCore` 里的布局库与界面层；界面层要的窗口、图层类、壁纸、图标样式这些，经宿主接口 `SpringboardHost` 向各自的宿主要（见[术语表](../Glossary.md)「Host（宿主）」）。

注入版的包里带着一份压缩的独立版（`Contents/Resources/Launchpad.zip`）。SIP 没关时注入版不注入，控制面板一键把它装进「应用程序」并打开，见[控制面板的实现说明](ControlPanel.md)。

## 关键设计决策

**宿主照现有调用的形状抽出，注入版只是把静态调用换成经宿主调用。** 图层工厂沿用 `DockLayerFactory` 的形状：网格对调用方就是一个 `CALayer`，排版、填充与滚动都交回造它的工厂。曾考虑给页面网格与缩略图网格各定一个协议，那样每处调用都要多包一层，注入版这边的改动面也大得多。宿主在每个进程里只选定一次（`SpringboardHostSystem.bootstrap(host:)`），在 payload 里是装 hook 之前、在后台线程上选的，所以宿主本身是 `Sendable` 的，界面层在主线程以外要读的三样（图层工厂、偏好、布局库配置）是它的 `nonisolated` 属性：Core Animation 在自己的线程上复制图层，图层的初始化方法会建文字图层。没有选定宿主时（单元测试）用 `DetachedSpringboardHost`：不给窗口、壁纸、玻璃、托管文本框与卸载器，Dock 取默认大小，图层用下文的等价图层。

**等价图层逐条照 Dock 的二进制写，在 Dock 里逐像素对照过。** 独立版拿不到 Dock 的 `ECGridLayer`、`ECImageGridLayer`、`ECTextLayer` 与 `ECShadowTextLayer`，也没有 Dock 给 `CALayer` 加的 `setMaterialControl:appearance:`，于是在共用模块里用纯 Core Animation 重写（`SpringboardReplicaLayers.swift`）。每个取整方式、子图层的插入顺序、哪些属性设了哪些没设，都取自 27.2 的 Dock（`/Volumes/RE/Dock/27.2/Notes/ECLayerReuse.md` 1.1、1.3、1.4 与第 5 节）。几处不看二进制就会写错的地方：

- 网格新建的条目层一律插到最底下，所以第一项画在最上面。
- 缩略图网格建的条目层与 App 一样多，不封顶到 9 个，多出的行在滚动层里排到下方、被裁掉。滚到「下一个空位」时，最后一行是满的要再多滚一行；不满一屏的什么也不做。
- 缩略图网格的滚动层左移、上移半个间距，这半个间距截断成整点；摆放条目时用的半个间距却是精确的。
- 带阴影的文字把阴影画在字里，偏移与模糊以点存、画时乘内容缩放，大于 1 时再乘 0.6；交给 Core Animation 的 `shadowOffset` 结果不同。阴影色默认是 Generic Gray 的黑。
- 选中高亮的灰是 sRGB 的 232/255，配 `plusD` 合成滤镜，两个参数之外什么都不读。

这些图层不碰 `CATransaction`：动不动画由调用方当前的事务决定，与 Dock 的类一样。开发构建的离屏自检在 Dock 里把同一页网格、同一组缩略图、选中材质和同一行标题用两套各做一遍，逐项比对并写进日志（`SpringboardReplicaComparison`）；注入版仍然只用 Dock 自己的类。

**窗口默认盖住一切，事件交给与注入版相同的控制器。** 无边框 `NSWindow`，默认层级 27（15 的 Launchpad 窗口所在，高于菜单栏的 24 与 Dock 的 20），在所有空间与全屏 App 之上都能出现（`.canJoinAllSpaces`、`.fullScreenAuxiliary`）。内容视图是层托管视图，根图层整个交给界面，与 Dock 的 `WALayerKitWindow` 一样。窗口覆写 `sendEvent(_:)`，把每个事件的 `cgEvent` 转成 `SpringboardInputEvent` 交给 `SpringboardController.handle(_:)`，没被拿走的才照常派发；所以按键、点击、滚动、翻页的规则与注入版一字不差。宿主的 `isOnDock` 恒为否：Dock 要么被盖住，要么在另一个进程里自己收下落在它身上的点击（见下一条）。

**要露出 Dock，就把自己放到 Dock 下面一层。** 15 是把 Dock 的窗口提到 Launchpad 之上，那只有 Dock 自己做得到；设置里的「Keep the Dock Visible:」（偏好 `StandaloneShowsDock`，默认关）反过来做：窗口放到层级 19，正好在 Dock 的 20 下面，其余普通窗口与浮动窗口之上。`StandaloneDockPlacement` 由这个设置、Dock 自己的自动隐藏、系统里有没有藏菜单栏的函数推出这次显示的摆法，窗口建好时定下：

| 摆法 | 什么时候 | 层级 | 菜单栏 | 给 Dock 留位置 |
|---|---|---|---|---|
| `covered` | 设置关着，或缺藏菜单栏的函数 | 27 | 被窗口盖住 | 不留 |
| `visible` | 设置开着，Dock 一直显示 | 19 | 淡出 | 照 15 留 |
| `revealedAtEdge` | 设置开着，Dock 自动隐藏 | 19 | 淡出 | 不留，指针到屏幕边 Dock 才出来 |

- **菜单栏要另外藏**：它在 24，会和 Dock 一起露在上面。AppKit 只肯把菜单栏和 Dock 一起藏（单独用 `hideMenuBar` 会抛异常），所以用 SkyLight 的 `SLSSetMenuBarSystemOverrideAlpha`（`SkyLightBridge.setMenuBarAlpha(_:)`）把它调成透明，26 上单独成窗口的状态栏图标也跟着变。不透明度低于 0.05 时，窗口服务器连点击也不给它，点击落到 Launchpad 上。这个函数不查权限，26.6 与 27.2 上签名相同。
- **`StandaloneMenuBar` 负责淡出淡入，并保证菜单栏一定回来**：`orderIn` 时随进场动画淡出，`releaseKeyFocus`（退场开始）时随退场动画淡入，`orderOut` 时无条件撤销。主线程卡住时看门狗撤窗口后也撤销它，并锁住到下次显示，免得主线程缓过来又把没走完的淡出做完。App 退出或崩溃时不用管：窗口服务器把这个设置记在 App 的连接上，连接一断自己撤销。
- **文件夹开着时 Dock 滑走**，与 15 和注入版相同：宿主的 `setDockVisibility(_:)` 用公开的 `NSApplication.PresentationOptions.hideDock`，它只对前台 App 有效，切走就自动失效。
- **收起**：点 Dock 里别的 App，它被激活，界面照旧因失去激活而收起。点 Launchpad 自己的图标时 App 本来就在前台，收到的是「再次打开」，露着 Dock 时把它当作收起。

**网格不给 Dock 留位置（露出 Dock 时除外）。** 15 在屏幕边上给 Dock 留出一条（默认大小 79 点）再加 30 点间隙，因为显示 Launchpad 时 Dock 就露在那一条上；注入版与独立版的 `visible` 摆法照做。窗口盖住 Dock 或 Dock 自动隐藏时，那一条只剩壁纸，所以宿主的 `reservesDockRoom` 为假，控制器组 metrics 时改用 `SpringboardDockGeometry.withoutRoom`：当作 Dock 在下方、厚度 0，刘海照旧。四周因此只留 30 点间隙，网格与文件夹、页点、搜索框一起往下铺开（1920×1080 的屏上格子从 174 点高变成 186 点，图标从 120 点变成 15 的上限 128 点）。15 的文件夹面板离底边 30 点以上时会再往下伸 30 点，原来这一伸停在 Dock 那一条之上；独立版里满 5 行的面板这样伸会贴到屏幕底边，所以不给 Dock 留位置时，伸完底边会低于 30 点就不伸（metrics 输入里的 `reservesDockRoom`，见 `SpringboardFolderMetrics`）：底边停在离屏幕底边约 31 点处，面板里每行比主页矮 6 点，走的是 15 公式里本来就有的不伸那条路。界面层的落点、让位与删除后的补位按页格子自己的大小算格子（`SpringboardPageGrid.cellSize`，与页格子排图标同一公式），所以跟着变矮的格子走。4 行及以下照伸。按「在下方」而不是 Dock 自己的那一边排，是因为侧边 Dock 只会让放大系数减 0.1，理由是网格变窄，Dock 不占地方时不成立，所以 Dock 在哪一边，网格都一样。宿主的 `dockGeometry` 仍报 Dock 的真实位置与厚度，独立版自检照旧打印它（`Dock bottom 79`）；共用自检里那行几何写的是给 Dock 留的位置（`Dock room bottom 0`）和网格的起点（`springboard {{0, 30}, …}`）。

**焦点：打开时激活自己，退场一开始就把自己藏起来交还。** `orderIn` 先 `NSApp.activate()` 再 `makeKeyAndOrderFront`；从别的 App 按快捷键打开时，这一刻 App 还没激活、窗口不是 key，等激活完成 AppKit 会让它成为 key、内容视图仍是第一响应者，不用另外处理。`releaseKeyFocus` 调 `NSApp.hide(nil)`：与 Command-H 一样，系统随即激活之前那个 App，这正是 15「退场一开始就交还输入」的效果；窗口设了 `canHide = false`，不随 App 藏起来，留到退场动画结束才撤下。起初用的是 `NSApp.deactivate()`，在 27 上它不交出激活——退场时这扇窗口还在最前面，App 照样是前台，菜单栏还是它的；下次显示前先 `unhideWithoutActivation()`。两种收起不交还：从界面里打开了 App（那个 App 自己拿焦点，再交给之前的 App 会抢它的），以及打开设置（焦点留给设置窗口），宿主接口为此给 `releaseKeyFocus` 加了 `returningToPreviousApplication`，注入版不看它。代价是设置窗口开着时收起界面，设置窗口会随 App 一起藏起来，下次打开 App 时再出现。App 失去激活（Cmd-Tab、点到别处）就收起；点 Dock 图标走 `applicationShouldHandleReopen` 打开；登录时由「打开时登录」启动的那一次不打开，等第一次点图标（看打开事件的 `keyAELaunchedAsLogInItem`）。

**Dock 在哪块屏，问窗口服务器。** 两版都照 15 开在 Dock 所在的那块屏（见[注入版实现说明](LaunchpadReplica.md)「开在 Dock 所在的那块屏」）。独立版读不到 Dock 的 `DockBar`，改问窗口服务器给 Dock 记的矩形——`SLSGetDockRectWithOrientation`，AppKit 正是用它从屏幕的可用区域里扣掉 Dock——取矩形中心所在的屏；Dock 藏到边外、中心不在任何屏上时，取离中心最近、且不超过 Dock 自身长度的那块屏；都没有就用主显示器。矩形是左上角原点的全局坐标：单块屏上光看「落在哪块屏」分不出两种原点，所以有一条测试在开发机上把它换成 AppKit 坐标，核对它正好接在 Dock 那块屏可用区域的下沿。刘海高度取那块屏的 `safeAreaInsets.top`。显示期间拦不住 Dock 换屏：换了，界面留在原屏，下次打开才跟过去。盖住 Dock 时看不出差别，露出 Dock 时见「已知降级」。显示器一变就收起这一条是两版共用的。

**壁纸绝不申请权限。** 截壁纸窗口要「录屏」权限，所以只在 `CGPreflightScreenCaptureAccess()` 为真时才截——这个函数只查询、不弹窗；截的是 Dock 自己的壁纸窗口时要传 Dock 的进程号，不再是本进程。否则读 `NSWorkspace.desktopImageURL(for:)` 的文件：动态 HEIC 按 XMP 里 `apple_desktop:` 的日程取当前那一张——`apr` 与 `solar` 的 `ap` 按浅色、深色取，`h24` 按一天中的时刻取「已过去的最后一个时刻」，天亮前取前一天最后一张。读不出图（视频壁纸之类）就是 15 的径向渐变。

**图标样式照 Dock 的表自己建。** `+[SLSIconAppearanceConfiguration fetchCurrentIconAppearanceConfiguration]` 读主题、明暗、着色色名与自定义色，按 27.2 Dock 给没有玻璃底的图标（堆栈、文件夹格子）用的那张表设 `ISImageDescriptor` 的 `appearance` 与 `appearanceVariant`：透明两种样式 variant 3，着色两种 variant 2，从不设 `background`（理由见[复刻实现说明](LaunchpadReplica.md)「图标与 Dock 栏同一套样式」）；着色的两种样式另设 `tintColor`：色名 2…9 用 `-[IFColor initWithSystemColor:appearance:contrast:vibrancy:]`（与 Dock 拿到同一个颜色），10 用自定义色，0 跟随 `AppleAccentColor`。这些类由 SkyLight、IconServices、IconFoundation 导出，在 `LaunchpadAwakenerPrivateInterfaces` 的头文件里声明后直接调用，运行时不再核对；声明在 26.6.2 与 27.2 上核对过，`StandaloneIconStyleTests` 会在开发机上把它们实际调用一遍。

**15 的资源从系统的 Dock.app 读。** 搜索框的底、放大镜与清除按钮、抖动模式的叉是 Dock 包里的 PNG（`ectl_search_*`、`ecsb_closebox`，26 与 27 的 Dock.app 都还带着）；「搜索」「无结果」用哪种语言、新建文件夹的「未命名」也取自 Dock 的包。共用模块原先从 `Bundle.main` 读它们——在 Dock 里那就是 Dock.app，在独立版里却是 Launchpad.app，于是独立版的搜索框只剩一行英文「Search」。宿主为此多了 `resourceBundle`：注入版给 `Bundle.main`，独立版给 `/System/Library/CoreServices/Dock.app`（只读其中的文件，不加载它）。语言不能直接问那个包：主包以外的包跟着主包的语言走，Launchpad.app 只有英文，问出来就是英文；所以拿 Dock 包自己的语言列表对照用户的语言偏好来算（`Bundle.preferredLocalizations(from:forPreferences:)`），「未命名」再按算出的语言取（`localizedString(forKey:value:table:localizations:)`，macOS 15.4 起有）。在 Dock 里两种算法结果相同。

**布局库各用各的，首次从注入版的库导入。** 库在 `~/Library/Application Support/LaunchpadAwakener/Standalone/Launchpad.db`；第一次启动时注入版的库存在就从它导入，否则从 15 的旧库。注入版的库沿用 15 的表，所以用的是同一个导入器，页、文件夹、顺序与新装标记都带过来（单元测试 `injectedLibraryImports`）。15 的 `springboard-*` 偏好照样从 `com.apple.dock` 读。独立版自己在 `/Applications` 里，按启动器的规矩从两边的布局里拿掉（见注入版实现说明「App 只在确实卸载时才从布局里删除」）。

**输入法经窗口的内容视图接，字照共用的画法画。** 注入版的输入法靠辅助进程里的真 `NSTextField`；独立版是普通 App，窗口本身就拿得到键盘，于是内容视图遵循 `NSTextInputClient`、做第一响应者，AppKit 自动给它一个 `NSTextInputContext`。没有照搬辅助进程的做法（把真文本框放进同进程的另一扇窗口、经 `CALayerHost` 贴进界面）：一个进程同时只有一扇 key 窗口，那扇窗口还得用 AppKit 私有的 `_contextForLayerHosting` 才贴得进来。宿主多了一项 `inputMethod`，界面层在原来转交托管文本框的几个地方，把按键先交给它：改名时与组字时是每个键，搜索框里只是会打字的键（方向键、删除、回车这些照旧走界面层自己的 15 规则）；Shift 这类修饰键也给它，输入法靠它切换中英文。输入法回调界面层（`SpringboardInputMethodClient`）：打出的字照打字插入，组字中的文字记在编辑模型里（`SpringboardTextEditing.markedText`），显示时代替选区、加下划线，不算进文字，所以搜索不会搜半个拼音，撤销也跳过它。按下鼠标、改名结束、界面收起时，组字中的文字照文本框的规矩当作打出的字收下。候选窗的位置取光标图层在容器里的位置：容器从它所在那块屏的左下角起排，加上那块屏在 Cocoa 屏幕坐标里的原点，就是候选窗要的位置。内容视图还要实现 `windowLevel()`、报出窗口自己的层级（27，露出 Dock 时 19），候选窗才出现在界面上方：不报时输入法把候选窗放在浮动窗口之上一层，被界面盖住（`NSTextView` 自己会报，所以注入版的辅助进程不用管）。

**看门狗经窗口服务器撤窗口。** 一扇在一切之上、不再响应的全屏窗口会让整台机器没法用。后台线程每秒向主线程打一次招呼，超过 3 秒没回应就调 SkyLight 的 `SLSOrderWindow` 把窗口移出屏幕——这一步不经 AppKit，主线程卡住时也做得到——每次显示最多做一次，并记一条 fault 日志。淡出的菜单栏同时恢复（见「要露出 Dock」一条）。开发构建 20 秒无输入自动收起、Esc、退回开关这些保险与注入版共用。

**快捷键默认不设，设置从 Dock 图标的菜单进。** 全局快捷键用 [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)：设置里的录制控件，底下是 Carbon 的 `RegisterEventHotKey`，不需要任何权限；按下时切换显示与收起。15 的「显示 Launchpad」快捷键默认是空的，这里也一样。界面打开时菜单栏被盖住或淡出，所以除了 App 菜单里的「设置…」，Dock 图标的菜单也放一个「设置…」，先收起界面再打开设置窗口（`StandaloneSettings.show()`）。设置窗口是 AppKit 的窗口控制器，直接打开；SwiftUI 时期只能去执行 App 菜单里那个「设置…」菜单项，因为 SwiftUI 的设置场景不理会顺着响应链发出的 `showSettingsWindow:`。录制快捷键用 KeyboardShortcuts 的 AppKit 控件 `RecorderCocoa`。设置窗口另有「登录时打开」，经 `SMAppService.mainApp` 增删；「Keep the Dock Visible:」写独立版自己域里的 `StandaloneShowsDock`，并立即按新的网格重新预取图标（见「要露出 Dock」一条）；四个样式开关「iOS Opening Animation:」「iOS Folders:」「Glass:」「iOS Badges and Second Hand:」，照这个表单的写法标题带冒号、没有副标题，各管什么与「下次打开生效」写在悬停提示里；它们与注入版控制面板的四行是同一份 `LaunchpadStyleSetting`，各写 `com.apple.dock` 里的一个布尔键，第一次拨动时写全四个键并删掉旧的 `springboard-style`（读法与迁移见[控制面板实现说明](ControlPanel.md)），下次显示界面时生效（设置窗口打开前界面已经收起），窗口每次出现时读回一次，终端里改的值也看得到；以及自动检查更新的开关和「Updates」一行（版本号与「Check Now」）。Dock 菜单与 App 菜单也有「Check for Updates…」；定时检查到更新时不让 Sparkle 自己开窗口（藏起来的 App 的窗口看不见，界面开着时又会被盖住），改为 Dock 图标的角标和 Dock 菜单顶上的「Install Update <版本>…」，见[自动更新实现说明](AutomaticUpdates.md)。被 Sparkle 重新打开以完成更新时，与登录时启动一样不显示界面。

**通知中心的角标读 usernoted 的数据库，只读、不挡它的路。** 注入版从 Dock 收到的消息里抄通知中心的角标，独立版收不到：usernoted 只给签名为 `com.apple.dock` 的对端发。好在它把每个 App 的数量都存在自己的库里——`~/Library/Group Containers/group.com.apple.usernoted/db2/db`，表 `app(app_id, identifier, badge)`，identifier 全小写，在不在 Dock、运行没运行都有。没有任何 entitlement、没有完全磁盘访问权限的 App 读它不弹授权框，27.2.1 与 26.6.2 上都实测过（见「验证」）。`NotificationCenterBadgeDatabase`（`StandaloneBadgeSource.swift`）每次读都用 `SQLITE_OPEN_READONLY` 打开、跑一条 `SELECT identifier, badge FROM app WHERE badge > 0`、随即关掉，两次读之间什么也不占着。usernoted 让这个库跑在预写日志（WAL）模式下：这种模式的读者不挡写者，最多在查询那几毫秒里让检查点不覆盖它正读的页；只读连接关闭时既不做检查点、也不删日志，库不存在时也不会新建。没有用 `immutable=1` 或 `nolock=1`：它们会跳过日志或锁，读到旧的或写了一半的页。usernoted 的每次改动都先写进 `db-wal`，所以界面显示期间用 dispatch source 盯着这个文件的写入（以及所在目录，日志被删掉、重建时换盯新文件），变了就等 250 毫秒、把这一阵的改动并成一次重读，只报出变了的数量。库打不开时这一路什么也不报，界面只有运行中 App 自己设的角标。

**角标是照 27.2 的 `ECStatusLabelLayer` 写的等价图层，颜色从图标样式与系统设置算。** 独立版没有 Dock 的 `ECStatusLabelLayer`，`ReplicaStatusLabelLayer`（`SpringboardReplicaLayers.swift`）照它的大小、位置、字体与两层阴影画（规则见[复刻实现说明](LaunchpadReplica.md)「15 样式的角标」）。颜色交给 `SpringboardBadgeAppearance`：图标样式与着色色取自宿主的 `SpringboardIconStyle`（独立版用 IconFoundation 的 `-[IFColor cgColor]` 把描述符里的着色交出来，这个方法在 26.6 与 27.2.1 的 dyld shared cache 里都在，签名 `^{CGColor=}16@0:8`，`StandaloneIconStyleTests` 实际调了一次），增强对比度与降低透明度读 `com.apple.universalaccess` 的 `increaseContrast`、`reduceTransparency`，深色看 `AppleInterfaceStyle`，每次显示时随图标样式读一次。着色用 Dock 的颜色矩阵算：亮度、plus-darker、源叠加与矩阵的复合都照 QuartzCore 的 `CAColorMatrixMake*` 与 `CA::concat` 写成 `SpringboardColorMatrix`，结果截到 0…1。与 Dock 的两处不同：文字宽度用 `CTLineGetTypographicBounds` 量，Dock 用的是私有的 `CTLineGetDefaultBounds`；截断符用「…」，Dock 用自己本地化的 `ellipsis`。着色样式缺着色色时 Dock 不画胶囊，等价图层改用默认的红色。

**用户关掉的角标照 usernoted 自己的算法从它的设置里算。** Dock 从 usernoted 收「关掉角标的 App」集合，独立版照 usernoted 的算法自己算（27.2.1 的 usernoted，发集合的 `0x1000cb78c` 逐个 App 调 `0x10002b700` 判断能不能显示角标）：一个 App 允许通知、被授权显示角标、用户没关「标记应用程序图标」，三条都成立才显示，否则进集合。设置存在 usernoted 群组容器的偏好里，`~/Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist` 的 `apps` 数组，每项有 `bundle-id`、`flags` 与（请求过授权的 App 才有的）`auth`：「允许通知」是 `flags` 的 `0x2000000`（usernoted 记授权的 `0x10002f85c` 允许时置位、拒绝时清掉），「标记应用程序图标」是 `0x2`，授权里的角标是 `auth` 的 `0x1`；没有 `auth` 的 App 拿 usernoted 给的默认授权，算作能显示。15 时期的 `~/Library/Preferences/com.apple.ncprefs.plist` 也是同样的数组，但 26 起不再写它：测试 MacBook 上它停在 2025 年 8 月，26 的虚拟机上干脆没有这个域，读它会拿到升级那天的设置。`NotificationCenterBadgeSettings` 每次界面显示时读一次，库每次变了也跟着重读，变了就报新的集合；读不到时当作一个都没关。合并时这个集合同样屏蔽运行中 App 自己设的角标，与 Dock 一样（`BadgeLabelStore`）。`StandaloneBadgeSource` 把这一路与 `RunningApplicationStatusLabels` 合在一起，由 `StandaloneSpringboardHost.badgeSource` 交给界面，整个 App 只有一个。

**`--self-check` 让测试机上不看屏幕也能核对。** 开发构建带这个参数启动时不显示界面、不注册登录项，只把这次会用的 Dock 摆法与它的三个依据、宿主找到的 Dock 几何、壁纸来源、图标样式、运行中带角标的 App、通知中心的角标与关掉角标的 App 数（以及其中有数量却被藏起来的）、布局库与窗口写进日志，加上共用的离屏自检，15 秒后退出。共用自检里日历图标那一行带着它写的星期与所用的 locale（`calendar icon for 2026-12-19 writing 周六 in zh_CN, …`）：独立版只带英文本地化，`Locale.current` 跟着成了英文，日历图标却要照系统语言写（见[复刻实现说明](LaunchpadReplica.md)「日历的实时图标」的「语言」一条），这一行不上屏就能核对。

## 模块结构

```
LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/
├── Hosting/SpringboardHost.swift          # 宿主接口、SpringboardHostSystem、没有宿主时的 DetachedSpringboardHost
└── Interface/
    ├── SpringboardReplicaLayers.swift     # Dock 的 EC* 图层类、选中材质与角标的等价实现，及造它们的工厂
    └── SpringboardReplicaComparison.swift # 开发构建：在 Dock 里把等价图层与 Dock 的类对照

LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerStandaloneCore/
├── StandaloneLaunchpad.swift              # 启动、显示与收起、登录时打开、自动更新的接线、--self-check；App 的 delegate
├── StandaloneSpringboardHost.swift        # 独立版的宿主
├── StandaloneSpringboardWindow.swift      # 盖住全屏的窗口，层级照摆法，事件交给控制器
├── StandaloneDockPlacement.swift          # 盖住 Dock 还是露出它：设置、三种摆法与各自的规则
├── StandaloneMenuBar.swift                # 露出 Dock 时菜单栏的淡出、淡入与恢复
├── StandaloneEnvironment.swift            # Dock 所在的屏、Dock 的偏好与几何、布局库的位置与首次导入
├── StandaloneWallpaper.swift              # 壁纸：已允许录屏才截，否则读文件；动态壁纸取当前那一张
├── StandaloneIconStyle.swift              # 由 SkyLight 的图标外观配置建 ISImageDescriptor
├── StandaloneInputMethod.swift            # 系统输入法：遵循 NSTextInputClient 的内容视图
├── StandaloneWatchdog.swift               # 主线程卡住时经窗口服务器撤窗口、恢复菜单栏
├── StandaloneBadgeSource.swift            # 角标：运行中 App 的加通知中心数据库里的，关掉的按 usernoted 的设置算
└── StandaloneSettings.swift               # 设置窗口：快捷键录制、登录时打开、露出 Dock、四个样式开关、自动更新

LaunchpadAwakenerStandalone/main.swift     # App 外壳：建 delegate 并运行
```

## 与提案的差异

- 宿主接口的形状与提案「详细设计」里的草图不同：网格不各自成为协议，而是 `CALayer` 加工厂里的排版、失效与滚动方法；偏好与布局库配置也放进了宿主。原因见上文第一条决策。
- 宿主多了一项 `offersGlassBackground`：独立版没有 Dock 的玻璃，`springboard-background` 设成 `glass` 时照样显示 15 的模糊壁纸，而不是退到会把 App 窗口一起模糊进来的替代模糊。
- 宿主多了一项 `reservesDockRoom`，独立版的网格不再照 15 给 Dock 留位置（见上文「网格不给 Dock 留位置」）。提案当初要网格与 15 逐格一致、便于对照；后来提案《[独立版不再给 Dock 留位置，网格铺到屏幕底边](../Evolutions/0020-standalone-fills-dock-strip.md)》改掉了这一条，注入版不变。
- 提案把「让 Dock 浮在界面上方」列为非目标，理由是独立 App 改不了 Dock 窗口的层级。后来提案《[独立版可以让 Dock 露在 Launchpad 上面](../Evolutions/draft-standalone-show-dock.md)》改为把自己的窗口放到 Dock 下面，加了一个默认关的设置。
- 独立版被加进两边的排除名单，且「启动器」即使装着也从布局里拿掉；提案没写这一条，是部署到测试机后发现注入版把它当新 App 加了进去。

## 验证

- 单元测试 `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardReplicaLayerTests.swift`：页面网格在 1739×1080 屏上的排法与 27.2 Dock 的自检日志一致（第一格 `{{0, 686}, {193, 171}}`、第 27 格 `{{965, 173}, {193, 171}}`），第一项在最上面，裁剪只在唯一的子图层上；缩略图的位置与 15.5 的公式一致、数量不封顶、滚到空位的行数（8、9、11、12 个 App）、失效后重新取数量；阴影的缩放、标题的阴影设置、选中材质。
- 2026-11-08 在 MacBook（27.2）上部署注入版的开发构建，离屏自检报告页面网格（27 项）、缩略图（12 项，滚到 `{0, -40}`）、选中材质（sRGB 0.9098、`plusD`）与标题像素（2 倍屏 14080 个像素）全部与 Dock 的类一致。
- 单元测试 `Tests/LaunchpadAwakenerStandaloneCoreTests/StandaloneHostTests.swift`：动态壁纸按明暗与按时刻取图、时刻换算、图标样式表（与 27.2 Dock 的表逐项对照）、着色色名与强调色的映射、默认大小的 Dock 真实厚度 79 点、宿主照设置给不给 Dock 留位置而总是报真实厚度、显示期间改设置不改这次的摆法、库的位置；`StandaloneDockPlacementTests` 里三种摆法各自的层级、留不留位置、藏不藏菜单栏，文件夹开着时藏不藏 Dock，再次打开时收起还是打开；`StandaloneMenuBarTests` 里菜单栏的淡出、淡入、掉头、恢复与看门狗恢复之后不再改（只记下不透明度，不碰真菜单栏）；`SkyLightMenuBarTests` 里本机有那两个函数；`SpringboardMetricsTests` 里不留位置时网格从离底边 30 点处开始、侧边 Dock 与下方 Dock 排出的网格相同，`SpringboardDockRoomTests` 里控制器照宿主的回答排网格；`LaunchpadLibraryTests` 里启动器从布局里拿掉、名字带 Uninstall 的已放置 App 留下；`LegacyLaunchpadImporterTests` 里从注入版写的库导入；`StandaloneInputMethodTests` 里内容视图向输入法报出窗口自己的层级（27 与 19）。
- 单元测试 `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardInputMethodTests.swift`：组字中的文字代替选区显示、不算进文字，上屏、打字代替组字、空组字结束组字，撤销跳过组字，中文与 emoji 的 UTF-16 换算（含切到 emoji 中间时补齐整字、光标位置保持为空），经界面层组字、上屏、按下鼠标收下组字，候选窗的光标位置落在搜索框里。
- 2026-11-08 在 MacBook（27.2）上用 `--self-check` 启动独立版：从注入版的库导入 4 页、6 个文件夹、149 个 App（与注入版一致），Dock 在下方、留 79 点，壁纸取自文件（5517×3327，没有录屏权限、也没有弹窗），图标样式 1（与 Dock 的相同），窗口铺满 1739×1080、层级 27、所有空间可见；共用的离屏自检里等价网格的格子与 Dock 版逐项相同，207 个图标零失败，15 秒后自行退出，什么也没上屏。
- 网格不给 Dock 留位置（2026-12-20，测试 MacBook 27.2.1，Dock 在下方、默认大小）：自检里独立版那行仍是真实几何 `Dock bottom 79.000000, notch 0.000000`，共用自检那行是 `springboard {{0, 30}, {1920, 1050}}, page 1510×933, cell 215×186, icon 128, 4 page(s), Dock room bottom 0, notch 0`。打开一次界面截图：Dock 被盖住，页点离屏幕底边约 55 点，下面只有壁纸，不再有一条空着的 Dock 带。之前同一块屏上网格从离底边 109 点处开始。
- 满 5 行的 15 式文件夹留出底边（2026-12-20，测试 MacBook 27.2.1）：临时去掉 `springboard-style`、把一个 App 拖进 28 个 App 的「其他」凑满 5 行后打开：改前面板铺到屏幕底边、下沿圆角被切掉，改后下沿离屏幕底边约 32 点、圆角完整，行距略紧。之后布局库按 md5 还原、偏好设回 `ios`。`SpringboardFolderMetricsTests` 里满 5 行不伸、4 行照伸、注入版（下方与侧边 Dock）照 15 伸。
- 2026-11-08 经用户同意在 MacBook（27.2）上做了交互验证，测试前备份了独立版的布局库、测后还原：界面盖住菜单栏与 Dock；Esc 收起后前台立刻回到之前的 App（访达）；搜索框与改名框用拼音组字，组字带下划线、候选窗在框下方的界面之上，空格上屏后搜到「日历」、文件夹改名为「测试」；从界面里打开 Safari 后前台是 Safari；Dock 图标菜单的「Settings…」打开设置窗口，录下 F13，从访达按 F13 打开界面并能直接打字，再按一次收起、前台回到访达。测出并修好了三处：收起后焦点不交还、候选窗被界面盖住、设置窗口打不开。
- 2026-11-08 用户看出独立版的搜索框没复刻完：没有圆角底和放大镜，占位符是英文。改成从 Dock.app 读资源后，两版的离屏自检都报「resources from /System/Library/CoreServices/Dock.app, language zh_CN ("搜索"), 3 of 3 search field image(s)」，同一块屏上两版搜索框的截图一致；整屏对照没有别的差别。单元测试 `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardResourceTests.swift`：Dock 包里四张图两种倍率都在、缺的图返回空、按用户的语言偏好挑 Dock 的语言（地区退到语言，都没有时英文）、「未命名」在中文偏好下取自 Dock 的字串；`StandaloneResourceTests`：独立版的宿主指向 `com.apple.dock`。
- 多显示器（2026-11-11，只在开发机上）：单元测试覆盖 Dock 矩形到显示器的换算（中心所在的屏；藏到底边外时归上面那块；离所有屏都远时不归任何一块）。另有两条在开发机（27.2）上实际问窗口服务器：Dock 的矩形落在一块活动显示器上，换成 AppKit 坐标后正好接在 Dock 那块屏可用区域的下沿。没有在接着第二块屏的真机上看过。
- 单元测试 `Tests/LaunchpadAwakenerStandaloneCoreTests/NotificationCenterBadgeDatabaseTests.swift`：在临时目录里按 usernoted 的表结构建一个 WAL 模式的库、写一份同格式的设置，读出数量且库与日志的字节不变（`readsBadgeCountsReadOnly`）；写库后经 `db-wal` 的变化报出新数量、`stop()` 之后不再报（`rereadsWhenWriteAheadLogChanges`）；照 MacBook 上信息、提醒事项、电话的真实 `flags` 算出关掉的集合，合并后关掉的 App 连自己设的角标也不显示，库一变设置也跟着重读（`appliesUserDisabledBadges`）；库不存在时什么也不报、也不新建（`reportsNothingWhenDatabaseIsMissing`）。把重读改成空操作、把没有 `auth` 改成未授权时，对应的测试变红。
- 2026-12-18 在 26 虚拟机（26.6.2）上用临时签名、`LSUIElement` 的小 App 经 `open` 启动（它自己是责任进程），照独立版的方式只读打开通知中心的库：打开成功，日志模式 `wal`，表结构与 27 相同（`CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR, badge INTEGER NULL)`），没有弹授权框，TCC 日志里没有它；同一个小 App 读群组容器里的设置也成功（65 项，`flags` 与 `auth` 的格式与 27 相同）。虚拟机里没有带数量的 App，也没有用户关掉角标的 App，所以没能在 26 上看到具体的数量和关掉的开关。27.2.1 上不授权能读库，是提案阶段的小实验证实的。
- 关掉角标的算法对照（2026-12-18，测试 MacBook 27.2.1）：按上面的三条从群组容器的设置算出 78 个 App，注入版同一天从 usernoted 收到的集合是 79 个，差 1 个没查出是哪个；信息（`0x233A80008`，没有 `0x2`）与电话（`0x10A0000E`，没有 `0x2000000`）都在算出的集合里，与注入版没收到它们的数量一致。
- 测试工具的两处坑（不是独立版的问题）：经 ssh 从别的进程切输入法，要在界面打开之前切，已激活的输入上下文不跟着变；用发 `CGEvent` 的小工具按 F13 这类功能键后，系统的 Fn 修饰键状态会卡住，之后的字母都成了 Fn+字母（Fn-A 把焦点移到 Dock），要补发一次 Fn 键（虚拟键码 63）。

- 角标的等价图层（2026-12-18，只在开发机上）：`StatusLabelLayerTests` 核对六种图标样式、增强对比度与深色 Dock 下胶囊与文字的颜色，离屏 `CARenderer` 画出的胶囊是 0.92 的红叠在黑底上的 (235, 54, 44)、中间有白字；大小、位置与截断见复刻实现说明的「验证」。测试 MacBook 上的自检与上屏没有做。

- 露出 Dock（2026-12-26，MacBook 27.2.1 与 26.6.2 虚拟机，经用户同意的交互验证，测后还原了布局库、偏好与原来的 App）：两台上截图里 Dock 都完整露出，菜单栏与状态栏图标看不见；点屏幕顶边原来菜单栏的位置，界面当作点空白处收起；显示中 `pkill -9` 后菜单栏立刻回来，窗口服务器写日志 `Clearing override '_CGXSetMenuBarSystemOverrideAlpha' … due to connection death`。MacBook 上另看过：点 Dock 里的访达即切过去并收起，点自己的图标能开能关、右键菜单能打开设置；文件夹打开时 Dock 滑走、关上后回来；拼音候选窗在界面之上（层级 20）；Dock 自动隐藏时网格从离底边 30 点处铺满，指针推到底边 Dock 出来。自检里 `Dock placement visible` 配 `level 19`、`springboard {{0, 109}, …}`，关掉设置后是 `covered`、`level 27`、`{{0, 30}, …}`。
- 测试机上不必自己写发事件的工具：`osascript -l JavaScript` 里 `ObjC.import("CoreGraphics")` 后用 `CGEventCreateMouseEvent` / `CGEventCreateKeyboardEvent` 加 `CGEventPost` 就能点击与按键，虚拟机没装开发工具也能用。点 Dock 之前先截图认位置：来电、新开的 App 都会让图标挪位。

## 已知降级

- 等价文字图层固定左对齐；Dock 的 `ECTextLayer` 在 Dock 处于从右到左的语言时右对齐。界面层给每个文字图层都显式设了对齐，不受影响。
- Dock 的格子因为放不下而被缩小时，独立版只读得到设定的图标大小，自检报的 Dock 厚度按没缩小算；露出 Dock 时网格因此会多留一点。
- 强调色设成「硬件」（彩色 iMac）时按系统蓝着色：硬件色存在系统外观主题文件里，键名没查。
- 26 虚拟机上只验过打开、收起与露出 Dock；Cmd-Tab 切到它时不会打开界面这一点是推测，测试工具按不了修饰键，没在真机上看。
- 盖住 Dock 时通知横幅在界面之下：「登录项已添加」的通知在界面打开时看不到，收起后才看到。音量提示与 Cmd-Tab 切换器没有试。
- 露出 Dock 时，层级在 19 与 27 之间的窗口都在界面之上，包括个别 App 的高层级悬浮窗。
- 露出 Dock 时，接着的每块屏的菜单栏都会淡出，不只是 Launchpad 所在的那块。
- 露出 Dock 时接着两块屏，把指针推到另一块屏的底边，Dock 会搬过去：界面留在原屏，底部空着给 Dock 留的那一条，收起重开才跟过去。注入版照 15 拦住这次搬动，独立版在另一个进程里拦不住。没有在真机上看过。
- 露出 Dock、文件夹开着时主线程卡住：看门狗撤下窗口、恢复菜单栏，Dock 却要等切到别的 App 才回来，因为藏 Dock 用的 `presentationOptions` 只能在主线程上改，而它随 App 失去前台自动失效。
- 露出 Dock 时，点开 Dock 里的文件夹堆栈不会收起界面：堆栈不激活任何 App，独立版无从知道。15 点 Dock 上的任何东西都会收起。
- 露出 Dock 时，不能把 App 从界面拖进 Dock：图标从 Dock 下面经过，松手照落在界面上处理。
- 界面打开时按 Cmd-逗号，设置窗口开在界面下面，收起界面才看得到；从 Dock 图标菜单打开不受影响。
- 输入法只试了拼音。组字时下划线只有一种，不分输入法给的「当前段」；`characterIndex(for:)` 不回答点在哪个字上，点选候选以外的鼠标操作照文本框的规矩先收下组字。
- 独立版自己的文字（设置窗口、Dock 菜单的「Settings…」）只有英文。
- 关掉角标只看用户自己的设置：MDM 描述文件强加的通知设置在 usernoted 里优先于用户的，这里不读。按三条算出的集合与 usernoted 发给 Dock 的在 MacBook 上差 1 个（78 对 79），没有查出是哪个 App。
- usernoted 的设置由 cfprefsd 写回文件，用户在系统设置里刚拨的开关可能过一会儿才落到文件里；界面下次显示或库下次变化时才重读。
- 角标的文字宽度用公开的 `CTLineGetTypographicBounds` 量，截断符是「…」，与 Dock 的私有量法与本地化截断符可能差一两个像素或一个字。
- Dock 设成自动隐藏时，窗口服务器还给不给 Dock 的矩形没有核对过；给不出时开在主显示器上，与有这项功能之前一样。

## 延伸阅读

- 配套提案：[不注入 Dock 的独立版 Launchpad](../Evolutions/0002-standalone-launchpad.md)
- 注入版实现说明：[Launchpad 复刻：实现说明](LaunchpadReplica.md)
- Dock 图层类的逆向笔记：`/Volumes/RE/Dock/27.2/Notes/ECLayerReuse.md`
