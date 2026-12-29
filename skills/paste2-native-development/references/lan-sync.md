# 局域网剪贴板同步

用于开发、维护或排查本项目的 LAN 同步。下列语义来自本次需求和当前源码；后续用户改变同步范围时按新需求调整，不把固定一分钟或当前格式限制当成所有同步产品的通用要求。

## 当前行为与复用入口

用户选择的是每 **60 秒同步新增历史、收藏和收藏夹**，新增历史可按偏好更新当前剪贴板。同步默认关闭；同组 Mac 使用相同同步码。首度开启该组不回填普通旧历史，但补齐已有收藏及自定义收藏夹（包括空收藏夹和手动新建片段）。暂停记录同时暂停收发；普通历史的离线补齐仅覆盖同步开启期间采集、且发送端仍保留的内容。普通历史删除、改名和历史置顶仍只影响本机；收藏及分组变更按下述规则传播。

| 变更涉及 | 复用位置与职责 |
| --- | --- |
| 采集与用户主动复制历史 | [AppModel.swift](../../../Sources/Paste2/AppModel.swift) 的 `enqueueCapture`、`didCopyHistory`、`startServices` / `stopServices`；沿用串行写入链 |
| 原始格式、分类、还原 | [ClipboardReader.swift](../../../Sources/Paste2Core/ClipboardReader.swift) 的 `draft`、`preparedPayload`、`write` 与 `ClipboardMonitor` |
| 周期、暂停、并发接收、当前剪贴板保护 | [LANSyncService.swift](../../../Sources/Paste2Core/LANSyncService.swift) 的 `configure`、`synchronize`、`accept`、`observeClipboardChange` |
| 发现、TCP 分帧、超时与取消 | [LANSyncTransport.swift](../../../Sources/Paste2Core/LANSyncTransport.swift)；有界连接、帧大小和主队列回调 |
| 同步组、加密认证、消息与格式限制 | [LANSyncProtocol.swift](../../../Sources/Paste2Core/LANSyncProtocol.swift) 的 `LANSyncGroup`、`LANSyncRecord`、请求/响应结构 |
| 增量队列、持久化身份与接收进度 | [HistoryStore.swift](../../../Sources/Paste2Core/HistoryStore.swift) 的 `capture(syncGroupID:)`、`syncBatch`、`syncCursor`、`importSyncBatch` |
| 收藏修订、首次补齐、成员及删除标记 | [HistoryStore+Collections.swift](../../../Sources/Paste2Core/HistoryStore+Collections.swift)、[LANSyncCollections.swift](../../../Sources/Paste2Core/LANSyncCollections.swift)；复用 `setPinned` / `saveBoard` / `assign` / `remove` / `rename` / `delete` |
| 偏好、状态与平台声明 | [Preferences.swift](../../../Sources/Paste2/Preferences.swift)、[LANSyncSettingsView.swift](../../../Sources/Paste2/Views/LANSyncSettingsView.swift)、[Info.plist](../../../Resources/Info.plist) |

原参考项目为同级 `feige_transfer` 的 `src/engine.cpp`、`src/transfer.cpp`，借鉴稳定身份、发现与传输分离、超时及去重思路。Paste2 已有 Swift 原生实现，不依赖该仓库存在，不引入 Qt，也不实现飞鸽协议兼容或占用其 2425 端口。已有实现满足需求时直接复用，不重做 UDP 广播或另一套剪贴板监听。

同步码已改用 `SyncCodeStorage` / `KeychainStore` 保存。修改存储、旧偏好迁移、重试入口或相关测试时，读 [Pico 借鉴与迁移](pico-reuse.md#同步码钥匙串)；隔离 UserDefaults 的测试还需注入独立密钥存储替身。

## 增量事务与防回传

`v3-lan-sync` 迁移新增身份、队列和游标，`v4-shared-sync-receipts` 新增跨通道收据；都在同一个数据库中，后续结构变化继续新增迁移。

| 表 | 保留的语义 |
| --- | --- |
| `syncIdentity` | 数据库持久化设备身份，用于关联对端游标；重启不重新生成 |
| `syncOutbox` | 按组记录本地采集的 clip 引用、原始复制时间和来源；payload 仍在现有表中 |
| `syncCursors` | 按组与对端身份保存已接收序号；独立于内容是否被删除 |
| `syncReceipts` | 按来源设备、payload 指纹和原始复制时间识别同一次导入，独立于同步组与 clip |

- 本地 `capture` 与 outbox 入队在同一事务中完成。`syncGroupID` 和 `additionalSyncGroupIDs` 先去重，一次 capture 写多个组，不能按通道重复采集。每组每条内容仅保留最新一次复制，但重复复制仍获得递增序号；不能用置顶顺序或列表 `lastCopied` 分页替代这个序号。
- outbox 随对应 clip 删除而级联清理，不另留一份已删除 payload。接收游标继续保留，避免重试或重启让已删内容复活。
- 远端入库与推进游标由 `importSyncBatch` 同一事务提交；重复批次不能再次增加复制次数。导入复用现有 capture 逻辑并保留较新的本机时间、来源、改名和收藏等状态。
- 同一事件从 LAN 和 iCloud 到达时可能有不同的组/序号；用 `syncReceipts` 防止重复计数和删除后重现，不能只查本组游标或当前 clips。共享收据保留原始时间精度，具体语义和跨通道测试见 [iCloud Drive 同步](icloud-drive-sync.md#共享收据与隐私)。
- 导入记录不写 outbox；写入剪贴板继续保留 `ownMarker`，阻止轮询再次采集。用户主动选择历史卡片则通过 `didCopyHistory` 显式记录这次复制，不能因此取消 marker 过滤。
- 分页发送一分钟内采集的多条不同内容，沿用现有单批条数、字节数、并发和每周期页数上限。排除或删除的记录也要正确推进扫描位置，避免反复卡在同一页。

不要把历史索引中截断后的 `text` 作为传输正文；发送现有 `ClipPayload`，接收后用共享 reader 生成索引和缩略图。

## 收藏与收藏夹增量

`v6-lan-collections` 保留已有迁移，在同一数据库增加 `collectionSyncState`（每个收藏夹/内容指纹的最新修订，包括删除标记）和 `syncClipOrigins`（原始复制设备与精确时间）。本地收藏 action 与修订写入同事务；不另建监听器或计时器。收藏变更的游标复用 `syncCursors`，用 `lan-collections:` 前缀与历史进度区分。

- `LANSyncRequest.collectionsAfter` 和 `LANSyncBatch.collections` 为可选扩展。仅新端请求时发送收藏，旧端继续同步历史；iCloud 文件流不请求该扩展。
- 收藏条目的星标、标题及全部成员关系作为一个状态，以内容指纹匹配；收藏夹以稳定 ID 匹配，名称/颜色/位置一并同步。修订取本机时间与已知修订的递增值，同修订按作者设备 ID 决胜；同一条目并发编辑以胜出状态为准，不逐字段合并。同名独立收藏夹不自动合并。
- 导入保留原修订和作者，只有胜出的新状态才获得本机发送序号；这允许第三台设备从中继补齐收藏，同时避免状态无限回传。收藏内容不写历史 outbox，不更新当前剪贴板；原始复制身份写共享收据，防止之后从 LAN/iCloud 到达同一次复制再计数。
- 取消收藏、移除成员和删除收藏夹均保留修订。删除收藏夹只删关系；本机删除收藏条目向对端移除收藏关系，不删除对端普通历史。删除标记不级联到 payload，也不保留被删内容的标题或正文。
- 分页可能先到成员、后到收藏夹。待解析的收藏修订阻止自动清理丢失其内容，收藏夹到达后再还原关系。删除当前选中收藏夹后，`AppModel.reload` 回到历史。
- 一次网络批次共用原有 20 MB 内容预算，收藏元数据另限 512 KB、最多 100 项；两个游标均校验、并与历史/收藏的写入同事务推进。全部格式校验在入库之前完成，来源排除和文件引用限制复用已有逻辑。

新增回归在 `LANCollectionSyncTests.swift`，覆盖首次补齐、双向编辑、旧状态防复活、第三设备中继、分页与清理、跨通道计数、隐私、协议兼容、整批拒绝及真实回环 TCP。原一分钟用例同时检查普通历史与已有收藏夹的到达。

## 时间精度与当前剪贴板

同步 `copiedAt` 使用 `DOUBLE` 保存 `date.timeIntervalSince1970`。本次曾因数据库日期的毫秒舍入，将极短间隔内的先后顺序判断错；不要把同步时钟改为格式化日期字符串或直接套用列表日期精度。测试普通历史时间字段时考虑其既有毫秒精度，同步字段则验证实际顺序。

`observeClipboardChange` 记录 `changeCount` 和本地变化版本，包括保密、排除和暂停期间的复制。拉取前保存版本，接收入库后的 `await` 返回时再检查；期间本机新复制应保留，远端内容仍可加入历史。服务自己还原剪贴板后更新已知计数，避免把自己的写入误判为用户新复制。不同对端并发返回时沿用复制时间与设备身份的比较，防止旧批次覆盖已应用的新内容。

暂停、改同步码或停止服务会取消任务并改变 generation。每个异步阶段恢复时检查所属 generation/组，防止旧会话继续还原剪贴板或更新新会话状态。复用该机制，不用延长 sleep 处理竞争。

## 格式、隐私与网络

- 本地采集保留整个 pasteboard 的保密标记过滤；共享 `draft` 校验接收 payload，发送和接收都应用当前来源排除规则。来源后来被排除的待发记录也不能继续发送。
- 同步限于可在对端还原的文本、富文本、链接、图片及 PDF 数据，单条沿用 20 MB 上限。拒绝 Finder `.fileURL` 和 `public.url` 中的 `file:` 引用；不要把本机路径同步成“可粘贴文件”。用户若新增实际文件传输需求，再单独设计文件收发和生命周期。
- 同步码在设置中显式应用，沿用 `LANSyncGroup` 的规范化与校验。传输使用 CryptoKit AES-GCM；响应校验协议版本、随机 `requestID` 与设备身份，不接受旧会话的响应。复制同步码保留 Concealed 标记，不把码或正文写入日志、技能示例或版本库。
- 校验完整批次的格式、序号、时间与大小后才入库；LAN 和 iCloud 共用 `LANSyncBatch.validatedDrafts`，该方法在 MainActor 调用现有 reader 分类与生成缩略图。TCP 不保证一次读取对应一条消息，沿用长度前缀、分段读取、EOF、超时和取消处理；上限也适用于解密后的 payload。
- 当前网络回调运行在 `.main`，`MainActor.assumeIsolated` 依赖这个前提；若改调度队列，应同步调整 actor 切换，不能只消除编译警告。
- 自动发现使用 `_paste2-sync._tcp` 的本地 Bonjour 服务。保留 `NSBonjourServices` 和 `NSLocalNetworkUsageDescription`；设备数表示发现结果，成功收发才更新上次同步时间。
- `.waiting` 的网络错误在周期运行时应继续可见，`.failed` 的 listener/browser 按现有恢复流程重建。排查“找不到设备”先区分未启用、码不匹配、权限、访客网络/AP 隔离与防火墙；不能从回环收发成功推断 Bonjour 已可用。

## 飞鸽文字接入

这不是 Mac 之间的一分钟拉取。手机飞鸽收到新文字后，用同一条同步码立刻加密推到 `_feige-paste._tcp`。Paste2 在「局域网同步」里单独开关「接收飞鸽发来的文字和链接」；默认关闭。开启后整段原文进入历史，并在「写入当前剪贴板」开启且接收期间本机没有新复制时成为当前剪贴板。

- 只有整条去掉空白后就是一个 http(s) 链接时才附加 `public.url`。说明文字加链接仍是全文，不抽成单独网址。`file:` 不按链接同步。
- 同一消息编号只接收一次。解密失败直接断开，不记录正文或同步码。暂停记录时停止监听。
- 帧格式、密钥和回执在 `FeigeIngest.swift`。飞鸽侧不写自己的系统剪贴板。改这条路径时跑 `swift test --filter FeigeIngestTests`，不要把它当成局域网同步的 60 秒用例。

## 验证入口与证据边界

复用 [LANSyncTests.swift](../../../Tests/Paste2CoreTests/LANSyncTests.swift) 与 [SelfTest.swift](../../../Sources/Paste2/SelfTest.swift) 的 `verifyLANSyncWiring`，从项目根目录执行：

```sh
# 核心全量验证，包含真实一分钟等待。
swift test -j 8

# 仅验证同步领域，也包含真实定时用例。
swift test -j 8 --filter LANSyncTests

# 普通回归的快速迭代；不能据此报告一分钟调度通过。
swift test -j 8 --skip automaticMinuteTickPullsAllCopiesOverRealTCP
```

按改动选择其中一个入口，不默认连续运行三次。改动定时、启停或拉取流程时保留真实定时用例；它应验证首次周期前未导入、约一分钟后多条历史齐全且最新内容进入剪贴板，而不只是断言常量等于 60。完成测试后按 [构建与验收](build-and-validation.md) 选择应用冒烟，文档和技能修改只做相应静态检查。

测试使用命名剪贴板、临时数据库和独立偏好；`LANSyncService(discovery: false)` / `AppModel(networkDiscovery: false)` 只监听测试回环地址，不广播到用户局域网。模拟新复制先 `clearContents()` 再写入：单独 `writeObjects` 可能不改变已有所有权下的 `changeCount`，会产生错误的冲突测试结论。

根据变更保留相关行为用例：多条增量与分页、重启后游标去重、导入不回传、原始格式往返、当前排除规则、暂停不补录、本地新复制优先、畸形整批拒绝。设置变更检查 `settings-sync.png`，让同步开关、连接状态和错误在默认视野内易于找到；详细说明可放在滚动区域后方。

2026-10-03 的实现验证通过 33 项核心测试，其中真实定时用例约 61 秒完成；最终状态提示调整另通过 32 项快速回归，并完成通用 Release 签名、迁移冒烟与设置截图检查。本机证据位于 `artifacts/lan-sync/`，被 Git 忽略，可能已被清理；这些是历史证据，不是以后改动的测试结果。

回环用例中的两个实例属于同一台 Mac，发现阶段由测试端点代替。`verifyLANSyncWiring` 验证应用接线和周期配置，不真实等待一分钟。尚未完成的两台真实 Mac Bonjour 发现、系统本地网络权限与目标网络连通性，应继续明确标注；只有在任务包含相应设备验收、取得实际证据后才能更新该结论。
