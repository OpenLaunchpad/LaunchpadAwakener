# 代码库体检账本

由 `audit-codebase` 维护。每轮体检先读它决定范围，跑完再更新。

## 模块表

源码行数只数 `.swift`、`.m`、`.h`。

| 模块 | 路径 | 源码行数 | 最近深审 | 深审时的提交 | 未结的严重问题 |
|------|------|---------|---------|-------------|---------------|
| LaunchpadAwakenerSpringboardCore | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore/` | 13,292 | 2026-12-05 | `8202be8` | 0（另 3 待确认；第 3 条已修） |
| LaunchpadAwakenerAppCore | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerAppCore/` | 5,144 | 2026-12-05 | `8202be8` | 0（另 1 待确认，与 SpringboardCore 共一条；第 2、4、5 条已修） |
| LaunchpadAwakenerPayloadCore | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerPayloadCore/` | 3,893 | 2026-12-05 | `8202be8` | 0（第 1 条的同类实例在这里；第 9 条已修） |
| LaunchpadAwakenerAppUI | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerAppUI/` | 2,655 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerStandaloneCore | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerStandaloneCore/` | 1,169 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerTextInputCore | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerTextInputCore/` | 780 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerSharedUI | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSharedUI/` | 533 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerUpdating | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerUpdating/` | 350 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerPayloadInterface | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerPayloadInterface/` | 275 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerShared | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerShared/` | 274 | 2026-12-05 | `8202be8` | 0（第 5 条已修） |
| LaunchpadAwakenerPrivateInterfaces | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerPrivateInterfaces/` | 111 | 2026-12-05 | `8202be8` | 0 |
| LaunchpadAwakenerDaemonCore | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerDaemonCore/` | 40 | 2026-12-05 | `8202be8` | 1 |
| LaunchpadAwakenerAppKitPrivateInterfaces | `LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerAppKitPrivateInterfaces/` | 33 | 2026-12-05 | `8202be8` | 0 |
| App 外壳（5 个 target） | `LaunchpadAwakener/`、`LaunchpadAwakenerDaemon/`、`LaunchpadAwakenerPayload/`、`LaunchpadAwakenerTextInput/`、`LaunchpadAwakenerStandalone/` | 96 | 2026-12-05 | `8202be8` | 0 |
| 测试 target（10 个） | `LaunchpadAwakenerPackage/Tests/` | 13,537 | 从未 | — | — |
| 构建与发布脚本 | `RunScript.sh`、`Release.zsh`、`.github/workflows/` | 623（脚本行） | 从未 | — | — |

**不审**：`PrecompiledLibraries/`（预编译的 swift-syntax 聚合包）、`Products/` 与 `build/`（构建产物）、`Appcasts/`（发布时生成的更新源）、各 target 的 `Assets.xcassets`、`AppIcon.icon` 等资源。

## 规则检查式

`<路径>` 是 `LaunchpadAwakenerPackage/Sources LaunchpadAwakenerPackage/Tests LaunchpadAwakener LaunchpadAwakenerDaemon LaunchpadAwakenerPayload LaunchpadAwakenerTextInput LaunchpadAwakenerStandalone`，下面的 `rg` 都在仓库根执行。

| 规则 | 来源 | 检查式 | 2026-12-05 |
|------|------|--------|-----------|
| 不用 `print` 打日志 | 全局指令「编码风格」 | `rg -cP --type swift --type objc '\bprint\(' <路径>` | 0 |
| 不手写 `os.Logger` / `OSSignposter` | 全局指令「编码风格」 | `rg -cP --type swift --type objc '\bLogger\(\|OSSignposter\(\|\bos_log\(\|NSLog\(' <路径>` | 2 |
| 泛型参数不用单字母或首字母 | 全局指令「编码风格」 | `rg -cP --type swift '(func\|struct\|class\|enum\|actor\|init\|typealias\|protocol)\s*\w*\s*<\s*[A-Z]{1,2}\s*[:,>]' <路径>` | 0 |
| 不用 `info`、`temp` 作名字 | 全局指令「编码风格」 | `rg -cP --type swift '^\s*[^/\s].*(?:\b(?:let\|var\|guard let\|if let)\s+(?:info\|temp)\b\|[(,]\s*(?:_\s+)?(?:info\|temp)\s*:)' <路径>` | 3 |
| 不用 `DynamicObject` | 项目 `CLAUDE.md`「私有方法的写法」 | `rg -cP --type swift '\bDynamicObject\b' <路径>` | 0 |
| 不写 SwiftUI | 项目 `CLAUDE.md`「界面」 | `rg -cP --type swift '^\s*(@_exported\s+)?import SwiftUI' <路径>` | 0 |
| 生产代码不写类型编码字面量 | 项目 `CLAUDE.md`「私有方法的写法」 | `rg -cP '"[^"\n]*@0:8[^"\n]*"' LaunchpadAwakenerPackage/Sources` | 0 |
| 共用模块与私有接口不引入 AppKit | 项目 `CLAUDE.md`「结构」 | `rg -c '^\s*import (AppKit\|Cocoa)\|#import <(AppKit\|Cocoa)' LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerSpringboardCore LaunchpadAwakenerPackage/Sources/LaunchpadAwakenerPrivateInterfaces` | 0 |
| 系统私有类在头文件里声明，`PayloadCore/Host/` 之外不按类名字符串查类 | 项目 `CLAUDE.md`「私有方法的写法」 | `rg -n 'NSClassFromString\(' LaunchpadAwakenerPackage/Sources \| grep -v 'PayloadCore/Host/'` | 1 |

表格里的 `\|` 是 Markdown 转义，复制到 shell 时写成 `|`。`rg -c` 按文件输出，计数是各文件之和。只保留最近 6 轮的计数列。规则改了就新增一行；旧行保留到计数归零或规则作废，作废时在「规则」栏注明。

## 运行记录

| 日期 | 分支 | 提交 | 范围 | 严重 bug | 结构类 | 报告 |
|------|------|------|------|---------|--------|------|
| 2026-12-05 | `main` | `8202be8` | 首次：近 30 天改动集即全部源码，深审 13 个模块与 5 个外壳（约 28,600 行），测试与脚本未审 | 9（4 待确认） | 18 | [CodebaseAudit20261205.md](CodebaseAudit20261205.md) |
