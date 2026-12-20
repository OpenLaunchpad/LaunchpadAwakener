# 0017 - 补上 macOS 15 的 App 角标与日历、时钟的实时图标

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-18
- **最后更新**: 2026-12-20
- **所属愿景**: [iOS 风格的 Launchpad](../Visions/IOSStyleLaunchpad.md)
- **关联提案**: [iOS 风格开关、液态玻璃、搜索胶囊与飞入动画](0016-ios-style-foundation.md)（本提案第 8 步用它的开关）、[iOS 式文件夹](0018-ios-style-folders.md)、[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)（iOS 角标与秒针归其中的「iOS 角标与秒针」开关）
- **实现分支 / PR**: `feature/badges-and-live-icons`（叠在 `feature/ios-style-foundation` 上）
- **配套文档**: 实现说明 [Launchpad 复刻](../Internal/LaunchpadReplica.md)（角标的来源与图层、实时图标）、[独立版](../Internal/StandaloneLaunchpad.md)（通知中心数据库、替身角标）
- **网页版**: 同目录同名的 `.html`

## 摘要

Launchpad 里的 App 图标右上角显示红色数字角标（信息、邮件这类 App 的未读数），文件夹显示里面各 App 数字之和；日历图标显示今天的星期与日期，时钟图标的指针随时间走。这些都是 macOS 15 的 Launchpad 本来就有的，复刻版一直漏着。两种模式下都显示：默认模式照 15 的样子画，「iOS 角标与秒针」开关（提案《[把「iOS 风格」拆成四个独立开关](0019-split-ios-style-switches.md)》的四个开关之一，旧键 `springboard-style = ios` 读作开）打开时角标按 iOS 的尺寸与配色画，时钟多一根连续扫动的秒针。注入版与独立版都有。

## 动机

- **15 有，复刻版没有**：15.5 的 Launchpad 在 `-[DockNotificationCenterBadgeConnection _handleDockBadgeSet:]` 之后调 `-[LPSpringboard setStatusLabel:forPushNotificationWithBundleID:]`（15.5 `0x1000B239C`），按 bundle ID 存进 `_pushLabels`，图标的 `ECSBItemLayer` 有 `statusLayer` 显示它；文件夹由 `-[LPGroup _recalculateStatusLabel]` 合计子项的纯数字角标。实时图标来自各 App 的 Dock 图标插件：`-[LPSpringboard registerObservationOfItem:]` 对 `hasExtraPlugin` 的 App 调 `_addAppDockExtra:`，经 `DockExtraManager` 加载插件，插件画的图经 `dockExtraSetCustomIconImage:withContext:` → `-[LPItem setCustomIcon:]` 换上。复刻版的 `SpringboardItemLayer`（`LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardItemLayer.swift`）只有图标、标题、蓝点与文件夹的缩略图，整个代码库里没有角标来源；图标由 `SpringboardIconProvider` 按 bundle 渲染一次后一直缓存，日历永远是 IconServices 给的那张静态图。
- **用户看得到的差别**：测试 MacBook 上信息有 250 条未读（通知中心数据库里 `com.apple.mobilesms` 的 `badge` 是 250），打开 Launchpad 却看不到；日历图标不显示今天的日期，时钟的指针永远停在 10:09。
- **iOS 风格要它们**：用户给的参考（Starbow 的宣传视频）里播客的角标从 3 涨到 11、时钟指针在走、日历显示「Tue 15」。角标与实时图标两种模式都显示是用户定的；iOS 风格只改它们的外观（见愿景）。

## 前期调研

依据全部来自本机 macOS 27.2.1（26B131）与 `/Volumes/RE/Dock/` 下的 Dock 二进制，27.2 的 Dock 与本机的 md5 相同；地址都是 arm64e 切片的未滑动地址。逆向记录另存在 `~/.claude/agent-memory/reverse-explorer/dock-badges-and-live-icons-27-2.md`。

### 现状代码

- **图标怎么来**：`SpringboardInterface.putIcons(in:)`（`SpringboardInterface.swift:378`）→ `icon(for:side:)`（`:389`）→ `SpringboardIconProvider.shared.icon(forApplicationAt:pointSide:scale:)`。缓存键是 bundle 路径、像素边长与图标样式，从不按 bundle 失效；渲染在 `renderQueue` 上，完成后经 `iconDidBecomeAvailable` 回到界面（`SpringboardController.swift:64`、`SpringboardInterface.swift:397`）。`IconServicesBridge`（`SpringboardCore/System/IconServicesBridge.swift`）只有 `ISIcon(url:)` 一条路。
- **图标里的图层**（`SpringboardItemLayer.init`，`:186`）：`jitterLayer` 装着 `imageGroupLayer` → `imageLayer`、`labelLayer`（带蓝点），以及文件夹的 `backdropLayer`、`thumbnailGridLayer`，抖动时的 `closeBoxLayer`（左上角，`closeBoxFrame`，`:573`）。`imageGroupLayer` 成组混合，给透明与着色样式的合成滤镜用，角标不能放进去。
- **Dock 的图层类经工厂拿**：`SpringboardLayerFactory`（`SpringboardHost.swift:102`）给出页格子、缩略图格子、文字图层与选中材质；注入版用 Dock 的真类（`DockLayerFactory`），独立版与测试用 `ReplicaSpringboardLayerFactory`（`SpringboardReplicaLayers.swift:14`）的等价图层。
- **可选 hook 各成一批**：`PayloadHooks.optionalDescriptors()`、`dockAppsIconDescriptors()`（`PayloadCore/Integration/PayloadHooks.swift:62`、`:71`），由 `PayloadEntry.swift:98` 在主批之后逐批原子安装。
- **SQLite 封装现成**：`SQLiteDatabase`（`SpringboardCore/Data/SQLiteDatabase.swift:61`）读写 15 的布局库，可以复用来只读通知中心的库。
- **界面里没有定时器**：SpringboardCore 里唯一重复的定时器是捏合的弹簧；`SpringboardInterface.tearDown()`（`:345`）是界面收起时统一收尾的地方。

### Dock 里的角标（27.2）

- **三种来源都汇到 `-[Tile setStatusLabel:forType:]`**（`v32@0:8@16q24`，`0x100010BFC`）：type 0 是运行中 App 的 `NSDockTile.badgeLabel`（AppKit 同时写进 LaunchServices 的 `StatusLabel`），type 1 是 Dock 图标插件，type 2 是通知中心（usernoted）。`-[Tile statusLabel]`（`0x100010D68`）按 0 → 1 → 2 取第一个非空的，该 App 的角标被用户关掉时返回 nil。
- **通知中心的角标只给 Dock 栏里的格子**：`-[DockNotificationCenterBadgeConnection _handleDockBadgeSet:]`（`v24@0:8@16`，`0x1000AE13C`）遍历 `[DockBar tiles]`，按 bundle ID 不分大小写匹配；不在 Dock 栏里的 App 的角标直接丢掉，没有按 bundle ID 的表，数量变化也没有通知。
- **usernoted 的协议**：Dock 用裸 XPC 连 `com.apple.usernoted.dock`，`message_type` 1 是认证；usernoted 每收到一次认证，先回发「关掉角标的 App」集合（`message_type` 2，`bundle_identifiers`，全小写，Dock 侧 `_handleDisabledBadgesSet:`），再把角标 ≥ 1 的**所有** App 逐个发一遍（`message_type` 1，`bundle_identifier` 与 `badge_count`）。usernoted 只认签名标识为 `com.apple.dock` 的对端，也只给当前唯一的 Dock 连接发——payload 另开连接会顶掉 Dock 自己的。
- **让它重发一遍**：对现有实例调 `_send_connection_authentication`（`v16@0:8`）。实例在全局 `0x100329BB0`，也可经 `DockAgent.dockNotificationCenterBadgeConnection` 拿；这个方法直接用 `_connection`（偏移 16），为 nil 时会崩，调之前要判空。重发有没有副作用没有实测，读汇编没看到 usernoted 有防重复的状态。
- **用户的「显示角标」开关**：`-[DockNotificationCenterBadgeConnection badgesDisabledForIdentifier:]`（`B24@0:8@16`，内部先转小写）。它屏蔽该 App 的全部三种角标。
- **画角标的图层**：`-[DOCKTileLayer setStatusLabel:]` 先 `-[ECStatusLabelLayer initWithMaxSize:128.0 scaleFactor:<屏幕倍率> rightToLeft:<全局字节 0x100329C08>]`（`@32@0:8d16f24B28`），再 `setLabelDescription:`（`v24@0:8@16`），描述是 `-[ECStatusLabelDescription initWithDefaultPositioningAndString:]`（`@24@0:8@16`），最后 `layoutForFrame:`（`v48@0:8{CGRect=…}16`）。配色读 `DockGlobals` 的图标外观、高对比、降低透明度与深色 Dock：默认 sRGB (1, .2314, .1882, α .92)；高对比或降低透明度时浅色 (1, .259, .212, 1)、深色 (.843, 0, .082, 1)；图标样式 2、3（透明）时变白，4、5（着色）时套颜色矩阵；字体 `CTFontCreateUIFontForLanguage(2, 25)`，按最大尺寸 128 计。`layoutForFrame:` 在 `0x1000101BC`（它调用的 `0x1000a1a28` 只是把归一化的框乘到图标上的辅助函数）：以图标右上角 (1, 1) 为中心，再推回 (0, 0, 1.01, 1.02) 的框里；图片宽 max(文字宽 + 20, 54)、高 54，胶囊比图片窄 4、高 50，文字超过 129.28 从中间截断。
- **26.6.2 的差别**：锁换成 pthread mutex，结构相同；`_handleDockBadgeSet:` 之后仍调 `-[LPSpringboard setStatusLabel:forPushNotificationWithBundleID:]`（全局 `0x100488018`），运行时有没有实例没查。

### 不注入时能拿到什么

- **运行中 App 的角标**：`_LSCopyApplicationInformationItem(-2, asn, CFSTR("StatusLabel"))`，值形如 `{label = "3"}`。没有特殊权限的进程读得到别的 App 的值（`lsappinfo -all list` 里有别的 App 的 `StatusLabel`）。**改它时不发通知**：小实验在 27.2.1 与 26.6.2 上订阅了 0x100–0x4FF 的全部通知码，再从另一个进程改自己的 `StatusLabel`（`_LSSetApplicationInformationItem` 与 `NSApp.dockTile.badgeLabel` 各一次），一条也没收到，`lsappinfo listen +all` 也没有；同时别的键照常广播。原因在 launchservicesd 改键的函数里（27.2.1 `0x10000b08c`）：不在「特殊键」表里的键只改值、打日志 `Item is not a special type, so just changing value in fInfo` 就返回，不发 0x220–0x223。Dock 拿这类角标走的是 AppKit 的 `CoreDockSetProcessLabel`（MIG），我们用不了。App 启动与退出的通知（0x101、0x102）照常广播。全扫一遍运行中的进程读 `StatusLabel`，本机 185 个进程首次约 22 ms、之后 5–8 ms。这几个函数在 SDK 的 `LaunchServices.tbd` 里都有（还有 `_LSCopyRunningApplicationArray`），能直接链接，签名与探针见实现说明。
- **通知中心的数据库**：`~/Library/Group Containers/group.com.apple.usernoted/db2/db`，表 `app(app_id, identifier, badge)`，identifier 全小写，存所有 App 的数量，不管在不在 Dock、有没有运行。
- **usernoted 的 XPC 不行**：`com.apple.usernoted.dock` 核对对端签名标识必须是 `com.apple.dock`（usernoted `0x1000f7c8c`）。
- **插件的角标（type 1）**：App Store、系统设置的角标属于这一类，普通 App 只能自己加载插件，可行性没验证。

### 日历与时钟

- **日历有现成接口**：日历的插件在 `Calendar.app/Contents/Resources/Calendar.docktileplugin`，`-[CalDockImageView drawRect:]` 调 `[[ISIcon alloc] initWithDate:calendar:format:0]`。这是 CalendarUIKit 给 `ISIcon` 加的分类（`@40@0:8@16@24q32`，26.6 的 cache 里也有），返回 `CUIKIcon`，按 `ISImageDescriptor` 的外观、变体与着色出图。iOS 的 SpringBoard 用的是同一个生成器（`CUIKDefaultIconGenerator`）。
- **日历图标的分层**（27.2.1 与 26.6 的 `-[CUIKIcon prepareImagesForImageDescriptors:]`，两版绘制代码一致）：`initWithTypeIdentifier:@"com.apple.application-icon.calendar.base" layerGroups:`，星期与日期各一个 `ISIconLayerGroup`，文字由 AppKit 画成 Generic RGB 位图；日期用 `.SFSoftNumeric-Regular`，星期用 semibold 系统字体、放不下时缩到 0.8 倍。只有 27 且 `SwiftUI/Calistoga` 开着时走 27 的样子（日期组高光位置 1、半透明 0.2），否则日期组半透明 0.3（深色与着色 0.5）。
- **时钟要自己拼**：`ClockDockTile.docktileplugin` 的做法——从插件的 Assets.car 取 `HourHand`、`MinuteHand`（1024×1024，黑色，以图片中心为轴）与 `Secondhand`；用 `NSAffineTransform` 把整张图顺时针转好，`[[IFImage alloc] initWithCGImage:scale:2.0]` 包成 `ISIconLayerElement`（`initWithImages:`，`@24@0:8@16`；`setOpacity:` 0.95；外观 1、2 的 `setOpacity:forAppearance:` 1.0 与 `setFillColor:forAppearance:` `[IFColor white]`；`setHasEffects:YES`），每根指针一个 `ISIconLayerGroup`（`setOpacity:1`、`setHasOverlappingChildSpecularsCombined:NO`、`setHasSpecular:NO`、`setShadow:0.125`、`setShadowStyle:1`、`setLayers:`），按时、分、秒的顺序交给 `-[ISIcon initWithTypeIdentifier:@"com.apple.application-icon.clock.base"[.<数字系统>] layerGroups:]`（`@32@0:8@16@24`）。角度：时针 (h mod 12)·π/6 + m·π/360，分针 m·π/30 + s·π/1800，秒针 s·π/30。默认每分钟整点重画一次；`com.apple.clock.docktile.showSecondHand` 打开时每秒一次，这个键默认没有。插件自己有两处毛病：秒针分支取的是分针的图与角度，外观变化后要等下一分钟才重画——复刻不照抄。
- **iOS 的时钟**（iOS 27.2 `SBHClockApplicationIconImageView`）：表盘同样是 `com.apple.application-icon.clock.base`，指针用路径画。秒针连续扫动，角度 (秒 + 小数秒)/30·π；display link 首选 10 fps。秒针颜色：浅、深外观为橙色，透明与着色浅色为白，着色深色为着色乘白 0.745。
- **iOS 的角标**（iOS 27.2 `SBIconBadgeView`）：26×26 的圆，右缘伸出图标右缘 11 pt、上缘高出图标顶 11 pt；宽 = max(文字宽 + 12, 26)；字体 system 16 regular，单个字符用等宽数字；数字经十进制 `NSNumberFormatter`，带千分位，没有「99+」，文字最宽 65 pt，超出时中间截断。颜色：浅、深外观底 `systemRed` 字白；透明底白字黑 0.65；着色浅色底是着色亮度 −0.5 再混 90% 白，字是着色亮度 −0.5；着色深色底是着色加亮度 0.1，字黑 0.55。出现与消失是 0.01 ↔ 1 的缩放，0.34071 秒、阻尼比 0.9 的弹簧；数字变化时交叉淡化。

### 验证过什么

- **小实验：不注入的进程能不能按日期画日历、拼出带指针的时钟，六种图标样式是否都对** —— 做法：一个只做离屏渲染的 Objective-C 命令行程序，用 `StandaloneIconStyle` 的描述符表（默认、深色、透明浅/深、着色浅/深）渲染 `initWithDate:` 的日历、`com.apple.application-icon.clock.base` 的表盘、照插件拼的时钟；结论：全部成功，日历显示今天的「Fri 18」，表盘没有指针，拼出的时钟指针随样式变色（透明与着色样式出来的是给合成滤镜用的底图，和现有 App 图标一样）；照插件设色，深色样式下秒针是白的而不是橙的。每次新建指针组并整张重画要 205 ms（128 pt @2x，30 次平均），每秒重画太重。证据：`/tmp/spikes/live-icons/LiveIconsSpike /tmp/spikes/live-icons/output` → `clockcomposed-*.png: written 256x256 (ISLayeredIcon)`、`clock re-render: 205.4 ms each`；与项目无关，放在 `/tmp/spikes/live-icons/`。
- **小实验：独立版不经授权能不能读到通知中心的角标数据库** —— 做法：一个临时签名、`LSUIElement` 的小 App，在测试 MacBook（27.2.1）上用 `open` 启动（它自己是责任进程，不沿用 ssh 的权限），`sqlite3_open_v2` 只读打开后查 `badge > 0` 的行；结论：直接读到，没有弹授权框，TCC 日志里没有它的记录。证据：`/tmp/BadgeDatabaseSpike.txt` → `open(): ok`、`row: com.apple.mobilesms badge 250`、`row: com.apple.mobilephone badge 1`；与项目无关，放在 `/tmp/spikes/badge-database/`，MacBook 上的拷贝已删。macOS 26 上没验证（虚拟机没开着），留到第 4 步。

### 推测，待验证

- 独立版怎么知道用户关掉了某个 App 的角标（第 4 步查清）：设置在 usernoted 群组容器里的偏好文件 `~/Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist` 的 `apps` 数组，不在 `com.apple.ncprefs`（26 起不再更新，26 的虚拟机上没有这个域）。照 27.2.1 usernoted 的判断：允许通知（`flags & 0x2000000`）、授权显示角标（`auth & 0x1`，没有 `auth` 的按默认授权）、「标记应用程序图标」（`flags & 0x2`）三条都成立才显示。
- `_send_connection_authentication` 重发一次没有副作用：第 3 步在测试机上看 usernoted 与 Dock 的日志。
- 15 的 Launchpad 里角标的位置与显隐（第 5 步查清）：`-[ECSBItemLayer setStatus:]`（15.5 `0x100021638`）把 `ECStatusLabelLayer` 加到 `jitterLayer` 最上面，`layout` 按图片的框调 `layoutForFrame:`；抖动、拖动时不藏；文件夹开合时第一页的角标不带动画地藏起，打开完成后 0.1 秒里与页码点一起淡回（`-[ECSBGroupLayer _showItemElements:]` `0x10004D07C`）；文件夹的和用 `-[NSNumber description]`，不带分隔符。

## 提议方案

### 角标从哪来

- **合并规则照 Dock**：每个 App 最多三份角标（运行中 App 自己设的、插件的、通知中心的），按这个顺序取第一个非空的；用户关掉了该 App 的角标就一份都不显示。文件夹的角标是里面各 App 的纯数字角标之和，没有数字的不算，和为 0 不显示，与 15 的 `-[LPGroup _recalculateStatusLabel]` 相同。这套规则放在 SpringboardCore 的数据层，两个宿主共用。
- **宿主只负责送数据**：`SpringboardHost` 加一个可选的角标来源，开始后把「某个来源下，某个 App 的角标变成了什么」与「哪些 App 关掉了角标」送给界面；界面收起时停掉。
- **运行中 App 的角标两版共用**：读 LaunchServices 的 `StatusLabel`；改它时不发通知，所以界面显示期间每秒重读一次（打开时先读一次），只报出变了的。注入版也走这条，不去读 Dock 格子上的 type 0：两条路的结果相同，共用一份代码。
- **通知中心的角标分宿主**：
  - 注入版 hook `DockNotificationCenterBadgeConnection` 的 `_handleDockBadgeSet:` 与 `_handleDisabledBadgesSet:`，先交给 Dock 原来的实现，再把 bundle ID 与数量、关掉的集合抄进自己的表；payload 加载后对现有实例调一次 `_send_connection_authentication`，让 usernoted 把全部角标重发一遍。这两个 hook 自成一批（`badgeDescriptors()`），对不上只失去角标。消息在 XPC 队列上来，抄完转回主线程。
  - 独立版只读打开通知中心的数据库，界面显示时读一次，并监视 `db-wal` 的变化重读。
- **插件的角标（type 1）这次不做**：见非目标。

### 角标怎么画

- **默认模式照 15**：注入版用 Dock 的 `ECStatusLabelLayer` 与 `ECStatusLabelDescription`，独立版用照它画的等价图层，经 `SpringboardLayerFactory` 拿，和页格子一样。位置照 15.5 的 `ECSBItemLayer`：角标加在抖动层最上面，按图标图片的框调 `layoutForFrame:`（结论与地址见实现说明「15 样式的角标」）。
- **iOS 风格照 SpringBoard**：26 pt 的圆、外伸 11/11、16 pt 字、按图标样式配色、出现与消失带弹簧缩放。这一版不经工厂，两个宿主共用一个自己画的图层。
- **放在抖动层最上面、图片组之外**：照 15 的 `-[ECSBItemLayer setStatus:]`，角标跟着图标抖，不在装图片与秒针的图片组里；抖动时左上角是删除按钮，角标在右上角，互不遮挡。文件夹打开与合上的缩略图动画期间角标随文件夹图标淡出淡入。

### 实时图标

- **只做日历与时钟**：两版都用 IconServices 在本进程里画，和其他图标用同一个描述符，所以样式一致。日历照 CalendarUIKit 的 `CUIKIcon` 在 26、27 上的分层自己拼（星期与日期各一个 `ISIconLayerGroup`，叠在 `com.apple.application-icon.calendar.base` 上），任何时候都不加载 CalendarUIKit；保真由与 `CUIKIcon` 逐像素对照的测试守着。`SpringboardIconProvider` 遇到这两个 bundle ID 时不走普通缓存，改由实时图标的渲染器按「日期」或「时、分」出图，缓存键里带上它。
- **刷新**（时钟出图实测 10–32 ms，比小实验量的 205 ms 低：小实验是用 NSImage 在 1024 像素上转指针）：
  - 日历在跨午夜、系统时间或时区变化、语言变化时重画。
  - 时钟在每个整分重画表盘与时、分针（在渲染队列上做）；系统时间、时区、语言、图标外观变化时也重画，不照插件那样等下一分钟。
  - 定时器只在界面显示时跑，`tearDown()` 里停掉。
- **语言跟系统走，不跟宿主走**：日历的星期名、日期数字与全称还是简称，按用户的首选语言与系统设置里的 locale 定（`LiveIconRenderer.calendarInSystemLanguage(_:preferredLanguages:userLocaleIdentifier:)`，即 Foundation 替本地化了系统全部语言的宿主算出的 locale）；时钟表盘的数字系统也照它选（`clockFaceTypeIdentifier(for:)`，阿拉伯语、印地语用本地数字的表盘）。独立版只本地化了英文，照进程的 locale 会写出英文星期；Dock 本地化了全部语言，注入版本来就对。
- **秒针**：默认模式照插件读 `com.apple.clock.docktile.showSecondHand`，默认不显示。iOS 风格显示秒针：不每秒重画整张图，而是在图标上叠一层只画秒针的图层，用一个 60 秒一圈、无限重复的旋转动画连续扫动，颜色按 iOS 的规则随图标样式变。

### 非目标

- **插件的角标与插件画的其他实时图标**：App Store、系统设置的更新角标来自它们的 Dock 图标插件，要照 15 用 `DockExtraManager` 加载插件，独立版还要自己托管插件进程。先把占绝大多数的通知中心角标做好，插件这一路列进后续项。
- **角标的点击行为**：15 与 iOS 的角标都不可点。
- **在 App 里设置哪些 App 显示角标**：沿用系统设置「通知」里每个 App 的开关。

## 改动地图

路径省略前缀 `LaunchpadAwakenerPackage/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/LaunchpadAwakenerSpringboardCore/Data/BadgeLabels.swift` · `BadgeLabelSource`、`BadgeLabelStore` | 新增 | 三种来源的枚举；按 bundle ID（小写）存每个来源的角标与关掉的集合，给出单个 App 的角标与文件夹的和 | 合并规则两版共用，可单元测试 | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift` · `SpringboardHost`、`SpringboardBadgeSource` | 修改 / 新增 | 宿主加 `badgeSource`；协议定义开始、停止与回送更新；`DetachedSpringboardHost` 给 nil | 来源归宿主，界面不认识 Dock | 1 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/RunningApplicationStatusLabels.swift` · `RunningApplicationStatusLabels` | 新增 | 读运行中 App 的 `StatusLabel`，显示期间每秒重读 | 两版共用的 type 0 来源 | 2 |
| `Sources/LaunchpadAwakenerPrivateInterfaces/include/LaunchpadAwakenerPrivateInterfaces.h` | 修改 | 声明 LaunchServices 的 `_LSCopyRunningApplicationArray`、`_LSCopyApplicationInformationItem`（测试另用 `_LSSetApplicationInformationItem`、`_LSGetCurrentApplicationASN`）；IconServices / IconFoundation 的 `initWithTypeIdentifier:layerGroups:`、`ISIconLayerElement`、`ISIconLayerGroup`（含按外观的 translucency / shadow / shadowStyle 与 `setSpecularPlacement:`）、`IFImage`、`IFColor`（`white`、`initWithSystemColor:`、`cgColor`）、`IFIconSpecification`、`IFImageSpecification`；CoreUI 的 `CUICatalog`、`CUINamedImage`；SkyLight 的图标外观通知；libSystem 的 `_os_feature_enabled_impl` | 系统框架导出的私有接口一律在这里声明 | 2、5、6、7 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/CalendarIconText.swift` · `CalendarIconText` | 新增 | 照 CalendarUIKit 的规则排星期与日期的文字（字体、基线、缩字、语言），用 Core Text 画成位图；`systemLocale` 算出系统语言的 locale | 不加载 CalendarUIKit：它会把 AppKit、EventKit 等三十来个框架带进 Dock | 6 |
| `Sources/LaunchpadAwakenerPayloadCore/Host/DockNotificationBadges.swift` · `DockNotificationBadges`、`DockNotificationCenterBadgeConnection` proxy | 新增 | 拿 Dock 的通知中心连接实例，判空后请它重发；查某个 App 关没关角标；把 hook 抄来的数据转成 `BadgeLabelStore` 的更新 | 注入版的 type 2 来源 | 3 |
| `Sources/LaunchpadAwakenerPayloadCore/Integration/PayloadHooks.swift` · `DockNotificationBadgeHooks`、`PayloadHooks.badgeDescriptors()` | 新增 | hook `_handleDockBadgeSet:` 与 `_handleDisabledBadgesSet:`，自成一批 | 对不上只失去角标 | 3 |
| `Sources/LaunchpadAwakenerPayloadCore/PayloadEntry.swift` | 修改 | 在 Dock 栏图标那批之后装角标这一批 | 逐批原子安装 | 3 |
| `Sources/LaunchpadAwakenerPayloadCore/Host/DockSpringboardHost.swift` · `DockBadgeSource` | 修改 / 新增 | 注入版的角标来源：LaunchServices 加通知中心 | 宿主接口的实现 | 3 |
| `Sources/LaunchpadAwakenerStandaloneCore/StandaloneBadgeSource.swift` · `StandaloneBadgeSource`、`NotificationCenterBadgeDatabase` | 新增 | 只读打开通知中心的数据库、监视 `db-wal`；读用户关掉角标的设置；加上 LaunchServices | 独立版的来源 | 4 |
| `Sources/LaunchpadAwakenerStandaloneCore/StandaloneSpringboardHost.swift` | 修改 | 给出 `badgeSource` | 宿主接口的实现 | 4 |
| `Sources/LaunchpadAwakenerSpringboardCore/Hosting/SpringboardHost.swift` · `SpringboardLayerFactory` | 修改 | 加 `makeStatusLabelLayer(scaleFactor:)` 与 `setStatusLabel(_:of:in:)` | 15 的角标图层经工厂拿 | 5 |
| `Sources/LaunchpadAwakenerPayloadCore/Host/DockLayerFactory.swift` · `ECStatusLabelLayer`、`ECStatusLabelDescription` proxy | 修改 | 用 Dock 的真类 | 注入版与 Dock 栏画法一致 | 5 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardReplicaLayers.swift` · `ReplicaStatusLabelLayer` | 新增 | 照 `ECStatusLabelLayer` 画的等价图层：颜色、字体、宽度与位置 | 独立版与测试 | 5 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardItemLayer.swift` · `statusLabelLayer` | 修改 | 加角标图层、布局、文件夹动画期间的显隐 | 角标挂在图标上 | 5 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardInterface.swift` | 修改 | 开始与停止角标来源；把更新分发到对应图标与所在文件夹 | 界面持有来源的生命周期 | 5 |
| `Sources/LaunchpadAwakenerSpringboardCore/System/LiveIconRenderer.swift` · `LiveIconRenderer` | 新增 | 按日期画日历；按时、分拼时钟；指针图从时钟插件取，取不到就退回静态图；按系统语言选日历的 locale 与表盘 | 两版共用的实时图标 | 6、7 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardIconProvider.swift` | 修改 | 日历、时钟改由 `LiveIconRenderer` 出图，缓存键带日期或时刻 | 普通缓存不会过期 | 6、7 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardLiveIcons.swift` · `SpringboardLiveIcons` | 新增 | 界面显示期间的整分定时器与日期、时间、时区、语言、外观变化通知；`tearDown()` 停掉 | 刷新只在显示时跑 | 6、7 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardBadgeLayer.swift` · `SpringboardBadgeLayer` | 新增 | iOS 风格的角标：尺寸、配色、弹簧缩放与交叉淡化 | iOS 风格的外观 | 8 |
| `Sources/LaunchpadAwakenerSpringboardCore/Interface/SpringboardClockSecondHandLayer.swift` · `SpringboardClockSecondHandLayer` | 新增 | iOS 风格下叠在时钟上的秒针，60 秒一圈的重复旋转，颜色随样式 | 不每秒重画整张图 | 8 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/BadgeLabelStoreTests.swift` | 新增 | 合并顺序、关掉角标、文件夹求和、大小写 | 第 1 步的行为 | 1 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/RunningApplicationStatusLabelsTests.swift` | 新增 | 测试进程给自己设 `StatusLabel` 后能读回，下一次重读报出变化 | 第 2 步的行为 | 2 |
| `Tests/LaunchpadAwakenerPayloadCoreTests/DockSignatureTests.swift` | 修改 | 记下新调用与 hook 的编码 | 项目约定 | 3、5 |
| `Tests/LaunchpadAwakenerStandaloneCoreTests/NotificationCenterBadgeDatabaseTests.swift` | 新增 | 用临时目录里按同样表结构建的库，测读取与 `db-wal` 变化 | 第 4 步的行为 | 4 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/StatusLabelLayerTests.swift` | 新增 | 等价图层的宽度、位置，离屏 `CARenderer` 比对像素 | 第 5 步的行为 | 5 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/LiveIconRendererTests.swift` | 新增 | 两个日期画出的日历不同；两个时刻画出的时钟不同；取不到指针图时退回；表盘按系统语言选 | 第 6、7 步的行为 | 6、7 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/CalendarIconLanguageTests.swift` | 新增 | 喂首选语言、用户 locale 与宿主的本地化，核对星期名、全称简称与数字跟系统语言走，并与 Foundation 自己的算法对照 | 语言跟系统走 | 6 |
| `Tests/LaunchpadAwakenerSpringboardCoreTests/SpringboardBadgeLayerTests.swift` | 新增 | iOS 角标的宽度、配色、截断 | 第 8 步的行为 | 8 |
| `Documentations/Internal/LaunchpadReplica.md`、`Documentations/Internal/StandaloneLaunchpad.md` | 修改 | 角标的来源与合并、实时图标的刷新、已知降级 | 文档与代码同批 | 3–8 |
| `Documentations/Glossary.md` | 修改 | 加「角标来源」「实时图标」 | 新术语 | 1、6 |

## 架构图

改了什么：

```text
LaunchpadAwakenerSpringboardCore
  Data/
+   BadgeLabels.swift            BadgeLabelSource, BadgeLabelStore (merge 0 → 1 → 2, disabled set, folder sum)
  Hosting/SpringboardHost.swift
~   SpringboardHost              + badgeSource: SpringboardBadgeSource?
+   SpringboardBadgeSource       start(update:), stop()
~   SpringboardLayerFactory      + makeStatusLabelLayer, setStatusLabel
  System/
+   RunningApplicationStatusLabels.swift   LaunchServices StatusLabel, reread every second while shown
+   LiveIconRenderer.swift                 Calendar (ISIconLayerGroup text) / Clock (ISIconLayerGroup hands)
+   CalendarIconText.swift                 weekday / day text laid out as CalendarUIKit does (Core Text)
  Interface/
~   SpringboardItemLayer         + statusLabelLayer (in jitterLayer, outside imageGroupLayer)
~   SpringboardIconProvider      Calendar / Clock → LiveIconRenderer
+   SpringboardLiveIcons         minute timer, day / clock / time zone / locale / appearance changes
+   SpringboardBadgeLayer        iOS style badge
+   SpringboardClockSecondHandLayer   iOS style sweeping second hand
~   SpringboardReplicaLayers     + ReplicaStatusLabelLayer

LaunchpadAwakenerPayloadCore
  Host/
+   DockNotificationBadges.swift      proxy: _send_connection_authentication
~   DockLayerFactory.swift            + ECStatusLabelLayer, ECStatusLabelDescription proxies
~   DockSpringboardHost.swift         + DockBadgeSource
  Integration/PayloadHooks.swift
+   DockNotificationBadgeHooks        _handleDockBadgeSet:, _handleDisabledBadgesSet:  (batch: badgeDescriptors)

LaunchpadAwakenerStandaloneCore
+ StandaloneBadgeSource.swift         NotificationCenterBadgeDatabase (read-only, watches db-wal) + LaunchServices
~ StandaloneSpringboardHost.swift     + badgeSource
```

角标的数据流：

```text
injected (Dock process)
  usernoted ──xpc──▶ DockNotificationCenterBadgeConnection._handleDockBadgeSet:
                       ├─ callOriginal (Dock tiles, unchanged)
                       └─ DockNotificationBadgeHooks ─▶ main queue ─▶ DockBadgeSource ─┐
  payload load ─▶ _send_connection_authentication ─▶ usernoted resends every badge ──┘
  LaunchServices StatusLabel ─▶ RunningApplicationStatusLabels ─────────────────────────┤
                                                                                       ▼
standalone                                                                SpringboardInterface
  db2/db (+ db-wal watch) ─▶ NotificationCenterBadgeDatabase ─▶ StandaloneBadgeSource ─▶ BadgeLabelStore
  LaunchServices StatusLabel ─▶ RunningApplicationStatusLabels ─────────────┘            │
                                                                                       ▼
                                                       SpringboardItemLayer.statusLabelLayer
                                                       (15: factory layer · iOS: SpringboardBadgeLayer)
```

实时图标的刷新：

```text
SpringboardInterface.show ─▶ SpringboardLiveIcons.start
   ├─ minute boundary timer ──────────────┐
   ├─ NSCalendarDayChanged / clock / time zone / locale / icon appearance ──┤
   ▼                                                                       ▼
SpringboardIconProvider (render queue) ─▶ LiveIconRenderer ─▶ iconDidBecomeAvailable ─▶ putIcons
SpringboardInterface.tearDown ─▶ SpringboardLiveIcons.stop
iOS style only: SpringboardClockSecondHandLayer (CABasicAnimation, 60 s per turn, repeats)
```

## 界面原型图

只在图标上加一层，不改任何排布：

```text
┌─ SpringboardItemLayer ─────────────┐
│ jitterLayer                        │
│  ┌ closeBox ┐          ┌+ badge ─┐ │   15: statusLabelLayer (factory)
│  └──────────┘          └─────────┘ │   iOS: SpringboardBadgeLayer, 26 pt, out 11/11
│      ┌ imageGroupLayer ──────┐     │
│      │ imageLayer            │     │   Clock, iOS style:
│      │ (+ secondHand layer)  │     │   + SpringboardClockSecondHandLayer over the image
│      └───────────────────────┘     │
│        labelLayer (· blue dot)     │
└────────────────────────────────────┘
```

```text
  SpringboardItemLayer : CALayer
    jitterLayer : CALayer
      imageGroupLayer : CALayer
        imageLayer : CALayer                       contents: SpringboardIconProvider (Calendar / Clock live)
+       secondHandLayer : SpringboardClockSecondHandLayer   iOS style, Clock only
      labelLayer : SpringboardLabelLayer
      closeBoxLayer : CALayer                      jiggle only
+     statusLabelLayer : CALayer                   15: SpringboardLayerFactory.makeStatusLabelLayer
+                                                  iOS: SpringboardBadgeLayer; value: BadgeLabelStore
```

## 详细设计

```swift
/// Where a badge came from, in the order the Dock prefers them (`-[Tile statusLabel]`).
package enum BadgeLabelSource: Int, CaseIterable, Sendable {
    case application = 0      // NSDockTile.badgeLabel, read from LaunchServices' StatusLabel
    case dockTilePlugIn = 1   // not filled yet (see 后续项)
    case notificationCenter = 2
}

package struct BadgeLabelUpdate: Sendable, Equatable {
    package enum Change: Sendable, Equatable {
        case label(String?, bundleIdentifier: String, source: BadgeLabelSource)
        case disabledBundleIdentifiers(Set<String>)
        case replaceAll(source: BadgeLabelSource, labels: [String: String])
    }
    package let changes: [Change]
}

package struct BadgeLabelStore: Sendable, Equatable {
    package mutating func apply(_ update: BadgeLabelUpdate) -> Set<String>   // bundle IDs whose label changed
    package func label(forBundleIdentifier bundleIdentifier: String) -> String?
    /// The sum of the numeric labels of `bundleIdentifiers`; nil when it is 0.
    package func folderLabel(forBundleIdentifiers bundleIdentifiers: [String]) -> String?
}

@MainActor
package protocol SpringboardBadgeSource: AnyObject {
    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void)
    func stop()
}

package enum LiveIconRenderer {
    static let calendarBundleIdentifier = "com.apple.iCal"
    static let clockBundleIdentifier = "com.apple.clock"
    /// Blocks while IconServices renders; call it on the render queue.
    static func makeCalendarImage(for date: Date, calendar: Calendar, descriptor: NSObject) -> CGImage?
    static func makeClockImage(hour: Int, minute: Int, second: Int?, descriptor: NSObject) -> CGImage?
    /// `calendar` with the locale a host localized in every system language would have: the first preferred
    /// language the system has, over the user's own locale.
    static func calendarInSystemLanguage(_ calendar: Calendar, preferredLanguages: [String], userLocaleIdentifier: String?) -> Calendar
    /// The clock face for `locale`'s numbering system, where the system declares one; the plain face otherwise.
    static func clockFaceTypeIdentifier(for locale: Locale) -> String
}
```

- **角度**：时针 (h mod 12)·π/6 + m·π/360，分针 m·π/30（整分重画时秒取 0）；iOS 秒针图层的初始角度是 (秒 + 小数秒)/30·π，动画从这个角度起转一整圈、`repeatCount = .infinity`、线性。
- **数字格式**：App 自己设的角标原样显示；通知中心的数量照 Dock 的 `_handleDockBadgeSet:` 用十进制 `NumberFormatter`（带千分位）；15 样式下文件夹的和照 15 不带分隔符，iOS 样式下带千分位，与 iOS 一致。
- **iOS 角标宽度**：`max(textWidth + 12, 26)`，文字超过 65 pt 时中间截断。

## 影响

### 用户可见变化

- 两种模式下 App 图标都显示红色数字角标，文件夹显示里面的和；用户在「系统设置 › 通知」里关掉某个 App 的角标，Launchpad 里也不显示。
- 日历显示今天的星期与日期，时钟显示当前时刻，星期与表盘数字跟系统语言走；「iOS 角标与秒针」开关打开时时钟多一根连续扫动的秒针，角标换成 iOS 的样子。

### 可发现性

不需要入口：打开 Launchpad 就看得到。没有开关，与 15 相同。

### 数据与配置兼容

只读通知中心的数据库与 LaunchServices 的信息，不写任何东西；不改布局库。

### 平台与最低版本

最低系统不变。独立版读通知中心数据库在 27.2.1 与 26.6.2 上都不需授权；读不到时独立版只有运行中 App 的角标。

### 发布

不需要新的 entitlement。独立版读别的 App 的数据库，若哪天系统改成要授权，会弹「访问其他 App 的数据」的询问；现在两个系统上都没有弹。

## 落地步骤

1. **角标的数据模型与合并规则**（已完成） —— 改动地图 `BadgeLabels.swift`、`SpringboardHost`（协议与 `DetachedSpringboardHost`）、`BadgeLabelStoreTests`、术语表
   - 依赖：无
   - 行为：`appliesSourcesInDockOrder`；`hidesEveryLabelOfDisabledApplication`；`matchesBundleIdentifiersCaseInsensitively`；`sumsNumericLabelsForFolder`；`ignoresNonNumericLabelsInFolderSum`；`returnsNoFolderLabelForZero`；`replaceAllDropsLabelsMissingFromTheNewSet`
   - 验收：`queued-build swift test --filter BadgeLabelStoreTests --scratch-path …` → 退出码 0（只有单元测试）
   - 证据：`swift test --filter BadgeLabelStoreTests` → 退出码 0（7 个；先跑时编译失败），全量退出码 0
2. **运行中 App 的角标（两版共用）**（已完成） —— `RunningApplicationStatusLabels.swift`、私有接口头文件的 LaunchServices 部分、`RunningApplicationStatusLabelsTests`
   - 依赖：步骤 1
   - 行为：`readsStatusLabelOfRunningApplications`；`reportsChangeWithinOneReadInterval`；`treatsEmptyLabelAsNoBadge`；`stopsRereadingOnStop`
   - 验收：测试进程给自己设 `StatusLabel`，经来源读回，改值后一个重读周期内报出变化 → 测试退出码 0；测试 MacBook 上独立版 `--self-check` 的日志列出运行中带角标的 App
   - 证据：`swift test --filter RunningApplicationStatusLabelsTests` → 退出码 0（4 个；把 `stop()` 改成空操作、把读出的角标改错时有 2 个失败），全量退出码 0；独立版构建退出码 0；测试机上的自检并入 C1
3. **注入版：通知中心的角标**（已完成） —— `DockNotificationBadges.swift`、`DockNotificationBadgeHooks`、`PayloadEntry.swift`、`DockBadgeSource`、`DockSignatureTests`
   - 依赖：步骤 1、2
   - 行为：`recordsBadgeCountsAfterDockHandlesThem`；`asksUsernotedToResendOnLoad`；`skipsResendWhenConnectionIsNil`；`tracksDisabledBundleIdentifiers`；`losesOnlyBadgesWhenSignaturesMismatch`
   - 验收：在 26 与 27 的 Dock 二进制上核对编码（`DockSignatureTests`）；测试 MacBook 部署后重启 Dock，payload 日志出现 `com.apple.mobilesms` 250，usernoted 与 Dock 的日志里没有连接错误
   - 证据：17 个 Dock 构建（26.0–27.2）的 ObjC 元数据编码一致，`DockSignatureTests` 与 `DockNotificationBadgesTests` 退出码 0；MacBook 27.2.1 上注入后日志依次为「Installed 2 hook(s) on the Dock's Notification Center badges」「Asked Notification Center to send every badge again」「badges turned off for 79 application(s)」。具体角标数没观察到：MacBook 上有未读数的信息与电话都关着角标，usernoted 不发
4. **独立版：通知中心数据库与关掉角标的设置**（已完成） —— `StandaloneBadgeSource.swift`、`StandaloneSpringboardHost.swift`、`NotificationCenterBadgeDatabaseTests`
   - 依赖：步骤 1、2
   - 行为：`readsBadgeCountsReadOnly`；`rereadsWhenWriteAheadLogChanges`；`appliesUserDisabledBadges`（查不到设置时此条改为记进已知降级）；`reportsNothingWhenDatabaseIsMissing`
   - 验收：测试 MacBook（27）与 26 虚拟机上 `open -n /Applications/Launchpad.app --args --self-check`，日志列出 `com.apple.mobilesms`，两台都不弹授权框（TCC 日志里没有 Launchpad 的询问）
   - 证据：`NotificationCenterBadgeDatabaseTests` 与全量 `swift test` 退出码 0；MacBook 27.2.1 独立版自检「Notification Center badges: com.apple.mobilephone 1, com.apple.mobilesms 250」「badges turned off for 78 application(s); hidden counts: com.apple.mobilephone, com.apple.mobilesms」，TCC 日志里没有询问；26.6.2 虚拟机上用同样读法的小 App 只读打开成功、没有询问（那里没有带数量的 App）
5. **15 样式的角标图层**（已完成） —— `SpringboardLayerFactory`、`DockLayerFactory`、`ReplicaStatusLabelLayer`、`SpringboardItemLayer`、`SpringboardInterface`、`StatusLabelLayerTests`、`DockSignatureTests`
   - 依赖：步骤 1
   - 行为：`placesBadgeAsLaunchpad15Did`（位置读自 15.5 与 27.2，结论写进实现说明）；`replicaMatchesDockColorsForEachIconStyle`；`showsFolderSumOnFolderIcon`；`hidesBadgeDuringFolderThumbnailAnimation`；`keepsBadgeOutOfImageGroupBlending`
   - 验收：离屏 `CARenderer` 画出等价图层与预期像素比对 → 测试退出码 0；要你看：测试 MacBook 上 Launchpad 里信息图标的「250」与 Dock 栏里的角标同色同字
   - 证据：离屏 `CARenderer` 读到替身胶囊 (235, 54, 44) 带白字，`StatusLabelLayerTests` 等与全量 `swift test` 退出码 0；4 个 Dock 方法的编码在 17 个构建（26.0–27.2）里一致；两个 scheme 构建退出码 0；`-[IFColor cgColor]` 在 MacBook 27.2.1 与 26.6.2 虚拟机上用 JXA 读到 `^{CGColor=}16@0:8`。上屏对照并入 C1
6. **日历的实时图标**（已完成） —— `LiveIconRenderer`（日历）、`CalendarIconText`、`SpringboardIconProvider`、`SpringboardLiveIcons`（日期变化）、私有接口头文件、`LiveIconRendererTests`、`CalendarIconCompositionTests`
   - 依赖：无
   - 行为：`rendersCalendarForGivenDate`；`rendersDifferentImagesForDifferentDays`；`rerendersAfterDayChangeWhileShown`；`fallsBackToStaticIconWhenRenderingFails`；`drawsCalendarWithoutCalendarUIKit`；`matchesCalendarUIKitInEveryStyle`；`namesWeekdayAsCalendarUIKitDoes`；`numbersDayInCalendarLanguage`；`coloursWeekdayByRegion`
   - 验收：单元测试退出码 0；测试 MacBook 上 `--self-check` 日志写出「calendar icon for 2026-12-…」
   - 证据：全量 `swift test` 退出码 0；拼出的日历与 `CUIKIcon` 在 6 种样式、8 种语言共 156 张图上任一通道最大差 5/255；payload 与独立版的 `otool -L`、`dyld_info -dependents` 里没有 CalendarUIKit；MacBook 独立版自检「calendar icon for 2026-12-18, 256×256 pixels in 12 ms」
7. **时钟的实时图标**（已完成） —— `LiveIconRenderer`（时钟）、`SpringboardLiveIcons`（整分定时器与通知）、`LiveIconRendererTests`
   - 依赖：步骤 6
   - 行为：`composesHourAndMinuteHandsIntoClockFace`；`rendersDifferentImagesForDifferentMinutes`；`schedulesNextRenderOnMinuteBoundary`；`rerendersOnClockTimeZoneLocaleAndAppearanceChange`；`stopsTimersOnTearDown`；`readsShowSecondHandPreferenceInDefaultStyle`
   - 验收：单元测试退出码 0；`--self-check` 日志写出时钟出图的时刻与耗时
   - 证据：`LiveIconRendererTests` 与全量 `swift test` 退出码 0；新声明的编码在 MacBook 27.2.1 与 26.6.2 虚拟机上一致；MacBook 独立版自检「clock icon showing 17:50 … second hand off, 256×256 pixels in 32 ms」，连跑两次正常
8. **iOS 风格的角标与秒针**（已完成） —— `SpringboardBadgeLayer`、`SpringboardClockSecondHandLayer`、`SpringboardItemLayer`、`SpringboardBadgeLayerTests`
   - 依赖：步骤 5、7，以及提案「iOS 风格开关、液态玻璃、搜索胶囊与飞入动画」的开关（第 1 步）
   - 行为：`sizesBadgeAsSpringBoard`；`colorsBadgeForEachIconStyle`；`truncatesBadgeTextBeyond65Points`；`popsBadgeInAndOutWithSpring`；`sweepsSecondHandContinuously`；`colorsSecondHandForEachIconStyle`；`switchesAppearanceWhenStyleToggles`
   - 验收：离屏渲染单元测试退出码 0；要你看：开关打开后测试 MacBook 上角标与秒针的样子
   - 证据：`SpringboardBadgeLayerTests`（7 个，离屏渲染红底白字、白底灰字、橙色秒针）与全量 `swift test` 退出码 0；两个 scheme 构建退出码 0；上屏并入 C1

C1. **检查点：两版、两个系统上角标与实时图标都对**（已完成） —— 依赖：步骤 3、4、5、6、7
   - 验收：要你看：测试 MacBook（27）与 26 虚拟机，注入版与独立版各打开一次 Launchpad，信息的角标、日历的日期、时钟的时刻都对；切换一次图标样式，日历与时钟随之变
   - 证据：MacBook 27.2.1 注入版（临时放进一个给自己设角标「7」的探针 App）：15 样式是 Dock 那种圆角角标、压在图标角上，iOS 风格是外伸的红色圆形；文件夹缩略图里日历显示「18」，时钟 18:12，iOS 风格下橙色秒针两张截图间走了一截，15 样式没有秒针；独立版同样显示。26.6.2 虚拟机：独立版自检出日历与时钟，只换 payload 的注入版截图里日历「周五 18」、时钟带秒针。没做：切换图标样式后看日历、时钟随之变（有单元测试，没上屏）；日历改为自己拼之后重验：MacBook 注入版与独立版都画出「周五 18」，Dock 进程里只映射了 CalendarUIKit 的字符串资源、没加载它的代码；26 虚拟机注入版截图里的日历与改拼之前（调 CalendarUIKit）那张逐像素一致（最大差 0）

## 实测结果

- **完整验证**：2026-12-20 在合并后的代码上（main 与各功能分支合并后同一棵树）全量 `swift test` 退出码 0，约 1000 个测试；注入版与独立版的 `RunScript.sh` 都退出码 0，daemon 与 payload 切片 `x86_64 arm64 arm64e`；测试 MacBook 部署最终构建后打开文件夹，四项全开时是 iOS 的 3×3 玻璃面板，四项全关时是 15 的通栏面板，两次都正常。
- **测试机**：见 C1 的证据。
- **出图耗时**：日历 11–15 ms、时钟 10–32 ms（MacBook 独立版几次自检）；26 虚拟机日历 159 ms。
- **日历保真**：与 `CUIKIcon` 在 6 种样式、8 种语言共 156 张图上任一通道最大差 5/255（27.2 单元测试）；26 上截图逐像素一致。
- **语言**：MacBook（系统语言中文）独立版自检写出 `calendar icon for 2026-12-19 writing 周六 in zh_CN`，此前写的是「Sat」；阿拉伯语、印地语用本地数字的表盘只有单元测试。
- **Dock 多占的内存**：时钟指针常驻约 0.75 MB（256 像素见方三张）；CalendarUIKit 不再加载。
- **前期调研里待验证的几条**：关掉角标的设置确在 usernoted 群组容器的偏好文件里，按三条规则算（见决策日志）；15 里角标的位置与显隐在第 5 步读清，写进实现说明「15 样式的角标」；请 usernoted 重发一遍有没有副作用，没在日志里核对过（列进后续项）。

## 后续项

- **插件的角标与插件画的图**：App Store、系统设置的更新角标来自它们的 Dock 图标插件。注入版可以照 15 用 `DockExtraManager dockExtraForEnvironment:url:context:delegate:`（`@48@0:8@16@24@32@40`，27.2 仍在）加载，独立版要自己托管插件；这次不做，留给单独的提案。
- **普通图标换着色色不重画**：普通图标的缓存键只带样式编号，只换着色色时不重画；本提案之前就如此。
- **实时图标画不出时每次都留 error 日志**：时钟每分钟一条；画不出的情况罕见，先不节流。
- **全量测试里偶发超时的一条**：`ApplicationDiscoveryTests` 的「sixteen discoveries at once all finish」在一次全量运行中 30 秒超时，前后都通过；注释说超时意味着死锁，与本提案无关，留给单独排查。
- **iOS 秒针中心的小圆点**：SpringBoard 里它的尺寸没读出来，先不画。
- **显示期间换图标样式要上屏看一次**：复刻在外观通知后等一轮主队列就向宿主读样式；Dock 若更晚才更新自己的样式，这次显示期间图标停在旧样式。没有证据表明会发生，要在测试机上切换样式时核对。
- **注入版通知中心角标的数字没上过屏**：测试 MacBook 上有未读数的信息与电话都关着角标，usernoted 不发；第 5 步「信息的 250 与 Dock 栏的角标同色同字」也就没对照。
- **请 usernoted 重发一遍的副作用**：没在 usernoted 与 Dock 的日志里核对。
- **26 虚拟机里没有带数量的 App**：独立版只验了读库不弹授权，没看角标显示。
- **用户未确认**：透明与着色图标样式修好之后（整张画图标、不再当玻璃上的叠层），没有再看一次。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-18 | Created as Draft | 用户想要 iOS SpringBoard 那样的效果；调研发现 15 的 Launchpad 本来就有角标与实时图标，复刻版漏了 |
| 2026-12-18 | 角标与实时图标两种模式都显示，iOS 风格只改外观 | 用户批准；15 本来就有，放进开关反而离 15 更远 |
| 2026-12-18 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 用户选择 |
| 2026-12-18 | 实时图标两版都在本进程用 IconServices 画，不照 15 加载插件 | 一套代码两版共用；iOS 风格要连续扫动的秒针，插件只给整分的位图 |
| 2026-12-18 | 时钟整分重画，iOS 秒针单独一层旋转 | 小实验量得整张重画 205 ms，每秒一次太重 |
| 2026-12-18 | 通知中心的角标注入版走 hook 加重发，独立版读数据库 | usernoted 只认 Dock 的签名，另开连接会顶掉 Dock 的；小实验证实不授权也读得到数据库 |
| 2026-12-18 | 用户批准，开始实现 | 三份提案一起批准，按地基、角标与实时图标、文件夹的顺序实现 |
| 2026-12-18 | 实现方式：每步交给 subagent；验收中的界面操作、开 26 虚拟机与 iOS 模拟器获授权 | 用户选择 |
| 2026-12-18 | 功能分支从 `feature/ios-style-foundation` 切出 | 第 8 步要用地基的开关，地基已合进本地 `main` 但还没推送 |
| 2026-12-18 | 「纯数字」指去掉首尾空格后全是 ASCII 数字；空字符串当作没有角标；文件夹的和按当前地区带千分位 | 与 15 的 `_recalculateStatusLabel` 只合计数字角标一致 |
| 2026-12-18 | 两个宿主先各给一个返回 nil 的 `badgeSource`，不用协议扩展给默认值 | 以后漏实现时编译器会报错 |
| 2026-12-18 | 运行中 App 的角标改为界面显示期间每秒重读，不订阅通知 | 第 2 步的小实验证实 LaunchServices 改 `StatusLabel` 时不发通知（26、27 都一样）；全扫一遍只要 5–8 ms |
| 2026-12-18 | 测试进程先 `NSApplication.shared` 让 LaunchServices 登记它，再给自己设角标；在 GitHub Actions 上跳过 | 不登记就拿不到自己的 ASN；runner 上登记不一定成功 |
| 2026-12-18 | `RunningApplicationStatusLabels` 直接遵循 `SpringboardBadgeSource`；打开时整组以 `replaceAll` 报出，之后只报变化 | 第 3、4 步的宿主来源合用它 |
| 2026-12-18 | 连接实例按类扫全局拿，判空先核对 `_connection` 的类型编码再用 `object_getIvar` 按名字读；处理消息的方法实际在主线程，不在主线程时才排到主队列 | `DockAgent` 的那个属性是 Swift ivar、没有 getter；沿用项目读 `_dockForceHiddenReasons` 的做法，不按偏移读 |
| 2026-12-18 | 不加 `badgesDisabledForIdentifier:` 的 proxy | 关掉角标的集合已由 hook 抄全，加了是死代码 |
| 2026-12-18 | 通知中心的数量存成不带分隔符的数字 | 文件夹求和要能算进去；显示时是否带千分位由第 5 步定 |
| 2026-12-18 | 关掉角标的设置改读 usernoted 群组容器里的偏好文件，规则照 usernoted 的三条 | `com.apple.ncprefs` 从 26 起不再更新；只看 0x2 一位不够（电话开着这一位但不允许通知） |
| 2026-12-18 | 独立版每次读库都只读打开、跑一条 `SELECT` 就关，不用 `immutable` / `nolock`；监视 `db-wal` 与所在目录，250 ms 内的改动并成一次重读 | WAL 下读者不挡 usernoted 写，也读不到写了一半的页 |
| 2026-12-18 | 已知降级：独立版算出关掉角标的 App 78 个，注入版同一天从 usernoted 收到 79 个，差的 1 个没查出来；MDM 描述文件强加的设置不读 | 影响只在极个别 App 是否显示角标 |
| 2026-12-18 | 工厂建角标图层时多传一份外观（样式、着色色、增强对比度、降低透明度、深色），只给替身用；`SpringboardIconStyle` 加 `tintColor` | 替身要照 Dock 的配色表画，Dock 的真类自己读 `DockGlobals` |
| 2026-12-18 | Dock 的 4 个角标方法单独成一张清单，第一次用时核对，对不上只是不显示角标 | 角标是可选功能 |
| 2026-12-18 | 最后启动角标来源的那个界面才停它 | 离屏自检启动来源 5 秒后才拆界面，期间真正打开的界面会接管来源 |
| 2026-12-18 | 已知降级（独立版替身）：文字宽用 `CTLineGetTypographicBounds` 量、截断符用「…」、着色样式缺着色色时画默认红色 | Dock 用的是私有函数与自己的本地化字符串 |
| 2026-12-18 | 日历的缓存键带年月日、日历种类、时区与语言；重画期间先用前一天的图顶着；画不出时用静态图标顶一整天 | 换天、换时区、换语言都自动重画，换图不闪 |
| 2026-12-18 | `SpringboardLiveIcons` 听日期、时钟、时区、语言四种 Foundation 通知，另按墙上时钟在下一个午夜后 1 秒醒一次 | SpringboardCore 不链接 AppKit；睡眠期间也计时 |
| 2026-12-18 | 指针图用 CoreUI 的 `CUICatalog` 直接读插件的 `Assets.car`，趁目录还在就画进自己的位图；秒针取 Aqua 外观那份（橙色） | SpringboardCore 不链接 AppKit；目录释放后再画，27.2.1 上会崩 |
| 2026-12-18 | 秒针偏好读 `com.apple.dock.extra` 域（加全局域） | 26、27 把苹果自己的插件加载进 Dock.app 的 `com.apple.dock.extra` XPC 服务，它没另设偏好域 |
| 2026-12-18 | 图标外观变化听 SkyLight 的 `SLSCoordinatedLocalNotificationCenter()` 上的外观配置通知，变化后所有图标重放、实时图标的缓存键加一代 | 插件听的是 AppKit 的私有通知，源头在 SkyLight |
| 2026-12-18 | iOS 角标与秒针的尺寸按「图标圆角方块边长 ÷ 64」缩放，圆角方块取图标框的 824/1024 | SpringBoard 的数值对应 60–76 pt 的图标，Mac 的图标更大；比例一致 |
| 2026-12-18 | 只有来源报来的单个变化带弹簧缩放与交叉淡化，打开时整组出现的角标直接显示 | 否则每次打开 Launchpad 所有角标都会弹出来 |
| 2026-12-18 | iOS 角标的浅深按图标样式编号的奇偶取；增强对比度、降低透明度不改它的颜色 | 照 SpringBoard 的 appearanceType |
| 2026-12-18 | 秒针放在 `imageGroupLayer` 里、`imageLayer` 之上；每次时钟重画都从当时的时刻重新起转 | 跟着图标抖、按下时一起变暗，不经过图片的合成滤镜 |
| 2026-12-18 | CalendarUIKit 不再硬链接，第一次画日历时才加载，加载不了或不响应那个初始化方法就用静态图标 | 自审发现硬链接会把三十来个框架带进 Dock，违背「payload 要尽量小」 |
| 2026-12-18 | 时钟指针只按 256 像素见方保留（最大图标 128 点 × 2 倍） | 原图 1024 像素三张约 12 MB 常驻 Dock；256 时与原图最大差 58、肉眼无别 |
| 2026-12-18 | 15 样式的替身角标随图标外观就地换色；Dock 的真类自己换色 | 自审发现显示期间换图标样式后替身不变色 |
| 2026-12-18 | 日历改为照 `CUIKIcon` 的分层自己拼，两版都不再加载 CalendarUIKit | 第 2 轮自审发现按需加载在注入版里一预渲染就发生，照样把 AppKit 等带进 Dock；拼出的图与 `CUIKIcon` 在 6 种样式、8 种语言下最大差 5/255 |
| 2026-12-18 | 新声明（`IFColor initWithSystemColor:`、`IFIconSpecification`、`IFImageSpecification`、`ISIconLayerGroup` 的 translucency / shadow / shadowStyle 按外观、`setSpecularPlacement:`）在 MacBook 27.2.1 与 26.6.2 虚拟机上用 JXA 核对；26 没有 `setSpecularPlacement:`，代码先判断 `specularPlacement` 再调 | 项目规则要求两台测试机上核对 |
| 2026-12-18 | 已知偏差：星期名连 0.8 倍都放不下时，AppKit 停在 0.8 之上一两步，我们停在 0.8；两边都截断 | 只出现在极窄的画布或很长的星期名 |
| 2026-12-18 | 注入版的图标样式也带上 Dock 描述符的着色色 | 第 3 轮自审发现注入版着色样式下 iOS 角标退回红底、秒针用灰色；独立版本来就带 |
| 2026-12-18 | 15 样式下宿主建不出角标图层时不记标签 | 第 3 轮自审发现自检会把没显示的角标计进去；文件夹合计直接从角标表算，不受影响 |
| 2026-12-18 | 「显示期间换样式时 Dock 晚更新」登记为不修、记进后续项 | 第 3 轮自审的推测，没有证据 |
| 2026-12-18 | 实现完成，待用户看过后收尾 | 自审三轮：第 1 轮 7 条、第 2 轮 5 条、第 3 轮 4 条，修 14 条（各带回归测试），文档 2 条，1 条登记为不修 |
| 2026-12-19 | 透明与着色样式下图标整张画、不带合成滤镜（另一处修复）；角标仍放在图片组之外 | 角标的位置照 15 的 `-[ECSBItemLayer setStatus:]`，与图片组是否成组混合无关 |
| 2026-12-19 | 日历的星期、日期数字与时钟表盘的数字系统按用户的首选语言与地区定，不按宿主进程的 locale | 独立版只本地化了英文，照进程会写出英文星期、给阿拉伯语或印地语系统画西方数字的表盘；系统自己的图标跟系统语言走 |
| 2026-12-20 | Implemented，编号 0017 | 所有分支合进 main 后全量测试、两个 scheme 的构建与测试机上的终检都通过 |
| 2026-12-20 | 配套文档与新术语 | 配套文档是复刻实现说明（角标来源与图层、15 样式的角标、日历与时钟的实时图标）与独立版实现说明（通知中心数据库、替身角标），不另写使用指南：没有设置项；新术语「角标来源」「实时图标」已登记 |
