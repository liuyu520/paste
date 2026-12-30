---
name: paste2-native-development
description: "开发、维护和验收本项目 Paste2 原生 macOS 应用。用于剪贴板历史搜索、拼音与 OCR 高亮、置顶保留、快速回车、⌘↑ 恢复搜索、前后复制记录回溯、面板重开与分组切换、历史卡片悬停居中与防抖、历史/临时标签与回到最左边悬浮 100ms 触发、置顶与收藏卡片单击即用、原生点击与悬浮手势自测、剪贴板历史原地编辑与拖动排序、24 小时临时区与合并复制、快捷键截屏卡顿、多屏选区与截图编辑、标注文字回车延迟切回选择、同步、电量告警、充电中间隔、右上角电量卡片的关闭与 20/30 分钟压制、钥匙串与诊断、Markdown 预览、用 Nimble Commander 打开本地文件夹、本地项目源码借鉴、粘贴和旧副本排障、本机安装和跨 Mac 打包，以及空间预算不足、强制打包和用 rz 下载 DMG；不用于网页 Clipboard API 或无源码第三方应用控制。"
---

# Paste2 原生应用开发

在现有实现上完成用户要求，优先复用已经验证的业务入口、依赖和测试。下面的目录、应用标识和默认参数是本项目约定；源码变化后以实际代码为准，不把它们当成其他 macOS 应用的固定要求。

## 找到现有入口

本技能位于 `skills/paste2-native-development/`；从技能目录向上两级是项目根目录。下面的命令均在项目根目录执行，文件链接相对于本文件。

| 工作内容 | 优先复用 |
| --- | --- |
| 读取、还原、暂停、应用排除 | [ClipboardReader.swift](../../Sources/Paste2Core/ClipboardReader.swift)：`ClipboardReader`、`ClipboardMonitor` |
| 类型判断、payload、哈希 | [Models.swift](../../Sources/Paste2Core/Models.swift)：`ClipPayload`、`CaptureDraft`、`Clip` |
| 去重、迁移、搜索、收藏、清理 | [HistoryStore.swift](../../Sources/Paste2Core/HistoryStore.swift)：GRDB actor 与事务 |
| 局域网定时同步、增量接收、剪贴板冲突 | [LANSyncService.swift](../../Sources/Paste2Core/LANSyncService.swift)：`LANSyncService`，复用同一个 `HistoryStore` |
| 设备发现、可靠传输、同步码与协议 | [LANSyncTransport.swift](../../Sources/Paste2Core/LANSyncTransport.swift)、[LANSyncProtocol.swift](../../Sources/Paste2Core/LANSyncProtocol.swift) |
| iCloud Drive 文件交换与状态 | [ICloudDriveSyncService.swift](../../Sources/Paste2Core/ICloudDriveSyncService.swift)、[ICloudDriveFiles.swift](../../Sources/Paste2Core/ICloudDriveFiles.swift) |
| 电量读取、五分钟检查、分档提醒与语音 | [BatteryMonitor.swift](../../Sources/Paste2Core/BatteryMonitor.swift)、[BatteryAlerts.swift](../../Sources/Paste2/BatteryAlerts.swift)、[BatterySpeech.swift](../../Sources/Paste2/BatterySpeech.swift)：`BatteryReader`、`BatteryMonitor`、`BatteryStatus.shouldAlert`（充电中 30 分钟，已接电源未充电则静默）、`BatteryNotificationEnvironment`、`BatterySpeechEnvironment` |
| 关键词、应用与日期筛选、拼音、容错、相关度、命中摘要 | [HistorySearch.swift](../../Sources/Paste2Core/HistorySearch.swift) 的 `HistorySearch`、`searchExcerpt` 和 `HistoryStore.forEachClip` |
| 状态、搜索防抖、刷新竞争 | [AppModel.swift](../../Sources/Paste2/AppModel.swift)：共享状态与 action |
| 历史拖动排序、置顶与移动后定位 | [ClipCard.swift](../../Sources/Paste2/Views/ClipCard.swift) 的 `HistoryClipDropDelegate` → `AppModel.moveHistoryClip` → `HistoryStore.moveHistoryClip`；[ShelfView.swift](../../Sources/Paste2/Views/ShelfView.swift) 的 `ShelfScrollPosition`。收起时保留前两张置顶和其余命中的置顶，走 `Clip.visibleShelfCards` / `AppModel.visibleClips`，不改查询或导出 |
| 历史卡片悬停 500ms 居中、静止连跳、Home 后回弹 | [ClipCard.swift](../../Sources/Paste2/Views/ClipCard.swift) 的 `onContinuousHover` → `AppModel.hoverHistoryCard` → `ShelfCardLayout.reveal`。只滚动视口，保留选择和排序。见[悬停居中与防抖](references/history-ordering.md#悬停居中与防抖) |
| 历史/临时标签与回到最左边悬浮 100ms 触发 | [ShelfView.swift](../../Sources/Paste2/Views/ShelfView.swift) 的 `collectionButton` / `scroll-to-start` → `AppModel.hoverCollection` / `hoverScrollToStart`；其他分组标签只响应点击 |
| 置顶与收藏卡片单击即用 | `ClipCard` 的 `CardTapGesture` → `AppModel.usesOnSingleClick`、`useOnSingleClick` → 同一个 `onUse`；`AppDelegate.hideShelf` 取消未触发的那次 |
| 在自测里驱动点击与悬浮 | [paste2-native-gesture-verification](../paste2-native-gesture-verification/SKILL.md)：`SelfTest` 的 `shelfWindow`、`scrollAreas`、`click` 与手动开启的 `PASTE2_HOVER_TRACKING=1` |
| 同步码钥匙串与旧偏好迁移 | [SyncCodeStorage.swift](../../Sources/Paste2Core/SyncCodeStorage.swift)、[KeychainStore.swift](../../Sources/Paste2Core/KeychainStore.swift)、`Preferences.setLANSyncCode`：写入并回读成功才移除旧偏好；测试注入 `.memory()` |
| 本机诊断导出 | [DiagnosticLog.swift](../../Sources/Paste2Core/DiagnosticLog.swift)、[DiagnosticsReport.swift](../../Sources/Paste2/DiagnosticsReport.swift)：有界类型化事件与字段白名单，不记录内容或原始错误 |
| Markdown 预览 | [MarkdownCard.swift](../../Sources/Paste2Core/MarkdownCard.swift)、[MarkdownPreview.swift](../../Sources/Paste2/Views/MarkdownPreview.swift)：解析与原生显示；复制沿用原始 payload |
| 完整筛选结果导出 | [HistoryMarkdownExport.swift](../../Sources/Paste2Core/HistoryMarkdownExport.swift)：复用 `HistoryStore.clipsQuery` 与原始 payload，流式写入同一查询快照 |
| 悬浮预览与贴图 | [FloatingPreviewController.swift](../../Sources/Paste2/FloatingPreviewController.swift)：每条记录一个窗口，复用 `PreviewView` 与 `AppModel.onUse` |
| 菜单栏、面板、前台目标、键盘 | [Application.swift](../../Sources/Paste2/Application.swift)：`AppDelegate`、`ShelfPanel` |
| 用 Nimble Commander 打开文件夹 | [paste2-nimble-commander](../paste2-nimble-commander/SKILL.md) |
| 直接粘贴、权限与事件投递 | `AppDelegate.use`、[PasteEnvironment.swift](../../Sources/Paste2/PasteEnvironment.swift)：共用业务入口与可替换的系统调用 |
| 系统截图与标注 | [ScreenshotEnvironment.swift](../../Sources/Paste2/ScreenshotEnvironment.swift)、[ImageEditorModel.swift](../../Sources/Paste2/ImageEditorModel.swift)、[ImageEditorWindowController.swift](../../Sources/Paste2/ImageEditorWindowController.swift) |
| 图片编辑窗口置顶与重新唤出 | `ImageEditorWindowController` 配置窗口层级；[WindowPresentation.swift](../../Sources/Paste2/WindowPresentation.swift) 统一激活、恢复最小化及前置 |
| 选区光标、多屏坐标与取消 | [ScreenshotCursor.swift](../../Sources/Paste2/ScreenshotCursor.swift)、[ScreenshotSelectionController.swift](../../Sources/Paste2/ScreenshotSelectionController.swift)、[ScreenshotSelection.swift](../../Sources/Paste2Core/ScreenshotSelection.swift) |
| 标注、裁剪、命中与原尺寸导出 | [ImageAnnotation.swift](../../Sources/Paste2Core/ImageAnnotation.swift)、[ImageEditorGeometry.swift](../../Sources/Paste2Core/ImageEditorGeometry.swift)、[ImageEditorView.swift](../../Sources/Paste2/Views/ImageEditorView.swift)：画布与 PNG 共用渲染器 |
| 标注文字回车延迟切回选择 | [paste2-image-text-entry](../paste2-image-text-entry/SKILL.md) |
| 原生界面与设置 | [Views](../../Sources/Paste2/Views)、[Preferences.swift](../../Sources/Paste2/Preferences.swift) |
| 行为测试、截图与冒烟 | [Tests](../../Tests/Paste2CoreTests)、[SelfTest.swift](../../Sources/Paste2/SelfTest.swift)、[PasteSelfTest.swift](../../Sources/Paste2/PasteSelfTest.swift) |
| 构建与迁移运行 | [build-app.sh](../../scripts/build-app.sh)、[test.sh](../../scripts/test.sh) |
| 更新实际安装副本 | [install-app.sh](../../scripts/install-app.sh)、[install-app.swift](../../scripts/install-app.swift)：`make install` |
| 打包给另一台 Mac 安装 | [package-app.sh](../../scripts/package-app.sh)、[安装说明](../../Resources/INSTALL.txt) |
| 验收最终分发包 | [validate-distribution.py](scripts/validate-distribution.py)：校验镜像、迁移副本与隔离冒烟 |

按改动读取所需资料：

- 对比 Pico 等本地项目、迁移可复用实现，或修改钥匙串、诊断、设置变更、Markdown 预览／导出、悬浮预览、签名身份配置：读 [Pico 借鉴与迁移](references/pico-reuse.md)，区分已落地入口与后续候选。
- 修改历史搜索、置顶与命中计数、拼音和 OCR 摘要、回车误粘贴、⌘↑ 恢复、当前应用筛选或时间回溯：读[历史搜索与回溯](references/history-search.md)。
- 修改采集、还原、存储或异步刷新：读 [剪贴板与状态约束](references/clipboard-and-state.md)。
- 面板重开后仍停在收藏夹、残留旧搜索词，或无搜索时丢失选择或滚动位置时，读[面板重开与历史分组](references/clipboard-and-state.md#面板重开与历史分组)。
- 修改分组标签悬浮、置顶或收藏卡片单击即用，或自测报 `reopening from images did not restore history`：读[面板重开与历史分组](references/clipboard-and-state.md#面板重开与历史分组)和[原生交互](references/clipboard-and-state.md#原生交互)。
- 要在自测里点击卡片或标签、验证 `onHover` / `onContinuousHover` 接线、用辅助功能树定位控件，或自测偶发失败需要对照改动前的提交：读 [paste2-native-gesture-verification](../paste2-native-gesture-verification/SKILL.md)。
- 修改卡片右键「编辑…」、面板 ⌘E、保存后定位，或排查编辑后多出一项、丢格式、预览仍显示旧内容时，读 [历史记录原地编辑](references/history-content-editing.md)。
- 修改临时区的期限、快捷键、撤销或合并复制：先读下方「临时区开发与验收」。
- 卡片能拖但不换位置、排序刷新后丢失、置顶/筛选中的重排、收起置顶的默认值，或移动后看不到卡片：读 [历史排序与滚动定位](references/history-ordering.md)。自测通过不等于鼠标拖动已验收。
- 安装脚本报「安装后启动核验失败」，或用户问是否已经重新安装到本机：读 [本机安装与更新](references/local-install.md) 的「启动核验失败但副本已经换上」。先比哈希和运行路径，不要只看脚本退出码。
- 全局纯文本偏好、双击或回车后只复制不粘贴、目标或权限异常，或修改自动粘贴流程：读 [直接粘贴排障与验证](references/direct-paste.md)。
- 修改局域网同步、排查设备发现/丢项/回传，或验证一分钟周期：读 [局域网同步](references/lan-sync.md)。
- 打开本地文件夹、把访达换成 Nimble Commander、调整 `⇧⌘O` 或 iCloud 目录按钮：读 [用 Nimble Commander 打开文件夹](../paste2-nimble-commander/SKILL.md)。
- iCloud 文件夹选择、云同步状态、下载缺项，或局域网与云端同时开启后重复计数/已删内容重现：读 [iCloud Drive 同步](references/icloud-drive-sync.md)。
- 电量检查频率、充电中间隔、阈值、右上角提醒卡片间距或尺寸、系统通知、休眠唤醒或电量设置：读 [电量监控与通知](references/battery-monitoring.md)。卡片上的压制、20/30 分钟、关闭和压制的差别：再读 [电量卡片压制](references/battery-suppress.md)。
- 快捷键截屏卡顿、十字光标出现慢或松开鼠标后编辑器迟迟不出现，先读[截屏延迟排查](references/screenshots-and-annotation.md#截屏延迟排查)。
- 图片标注里回车后延迟切回「选择」、连续放置、取消计时、空白提示或组字回车被吃掉：读 [paste2-image-text-entry](../paste2-image-text-entry/SKILL.md)。
- 系统截图、自定义截图快捷键、图片标注、二次裁剪、移动或删除已有标注、马赛克或纯色遮挡、完成复制、编辑窗口置顶/被遮挡或退出问题：读 [截图与标注](references/screenshots-and-annotation.md)。
- 截图十字光标不清楚、拖动卡顿、底图消失、选区偏移、窗口模式或多屏选区问题：读 [截图选区与光标](references/screenshot-selection-and-cursor.md)。
- 本地构建、运行、界面验收或排查“程序存在但看不到”：读 [构建与验收](references/build-and-validation.md)。
- 重新打开仍看不到新功能、更新 Applications 副本、本机安装，或同时要求本机和另一台 Mac 安装包：读 [本机安装与更新](references/local-install.md)。
- 打包给另一台 Mac、生成 DMG 或检查分发兼容性：读 [跨 Mac 分发](references/distribution.md)；涉及资源定位问题时再读构建参考。预检报空间预算不足、用户明确说强制打包，或要用 `rz` 把 DMG 拉到当前终端时，读该文的「空间预算、强制打包与缓存」和「把安装包交到当前终端」。

## 复用与范围

- 沿用 SwiftUI + AppKit、GRDB 和 KeyboardShortcuts；菜单、卡片和快捷键调用同一个 `AppModel` / controller 入口。不要为了一个新入口再创建监听器、数据库或偏好状态。
- 历史拖放、右键移动与辅助功能动作共用 `AppModel.moveHistoryClip`；排序写入现有 `HistoryStore`。置顶和重排用 `perform(selecting:)` 在刷新后请求定位，复用 `scrollToSelectionToken` 与 `ShelfScrollPosition`；具体排序语义和布局前提见历史排序参考。
- 设置副作用通过 `Preferences.changes` 按功能通知 `AppModel`；无关的外观、声音和粘贴偏好不触发清理或重配同步。隔离测试的 `Preferences(defaults:)` 显式注入 `syncCodeStorage: .memory()` 或可控失败替身；测试重启持久性时共享同一替身，不能因只隔离 UserDefaults 而访问正式钥匙串。
- 局域网功能沿用 `LANSyncService` 的一分钟增量同步，以及 `ClipboardReader.draft` / `preparedPayload` / `write` 的分类与还原。不要另写每分钟读取通用剪贴板的采集流程；那会漏掉已采集的中间记录，并绕开暂停与排除规则。
- iCloud Drive 与 LAN 共用采集队列、payload 校验和 `HistoryStore`，一次采集可入多个同步组；跨通道去重依赖共享收据。当前云同步只导入新历史，不覆盖系统剪贴板，不搬运 SQLite 数据库。
- 电量监控由同一个 `AppModel` 管理，复用服务启停、`Preferences`、面板提示和现有唤醒观察者；保持独立于剪贴板暂停。沿用 `BatteryMonitor` 的单一定时器，不在视图或菜单入口另建轮询。具体告警和测试隔离约束见电量参考。
- 「始终以纯文本粘贴」在 `AppDelegate.use` 合并单次参数与持久偏好，复用原有格式转换；卡片、快捷键、菜单和预览不各自实现一遍。
- 打开本地文件夹只走 [paste2-nimble-commander](../paste2-nimble-commander/SKILL.md)。不要在卡片、菜单或设置里另写访达启动。
- 标注文字的回车只走 [paste2-image-text-entry](../paste2-image-text-entry/SKILL.md)。不要另写工具状态，也不要把回车切回选择推广到其他绘制工具。
- 新截图和历史图片共用标注编辑器；完成复制复用 `AppModel.copyEditedImage` 与串行采集队列。待编辑的原图不提前进入历史或同步；取消、暂停和应用排除语义见截图参考。
- 选区层与标注画布共用 `ScreenshotCursor`；ScreenCaptureKit 在选区层显示前冻结画面，选区结束后从冻结图裁切。应用内改色不修改 macOS 全局指针设置，详细坐标与清理约束见选区参考。
- Maccy 的采集与格式处理适配已在源码中，直接依赖版本由 [Package.swift](../../Package.swift) 和 [Package.resolved](../../Package.resolved) 确定。只在现有逻辑不能满足需求时再研究上游；引入源码时保留提交来源、适配范围与 [第三方许可证](../../THIRD_PARTY_NOTICES.md)。
- Paste 是交互参考，不是可直接复制的开源代码来源。扩展功能保持用户指定范围；已有 iCloud Drive 实现不意味着已接入 CloudKit，也不从参考图推导出 OCR、订阅或 AI 服务等未要求功能。

## 影响实现决策的约束

- 采集、格式还原与跨应用粘贴是三个不同动作。读取和复制历史不依赖辅助功能；直接粘贴未获权限时保留手动 `⌘V` 路径。
- 测试使用独立命名剪贴板和临时数据。复用显式 `--self-test` 模式，演示样本不进入正式历史，不向用户正在使用的应用发送模拟输入。
- 面板唤出前保存外部目标应用，程序坞激活后的当前应用不一定是粘贴目标；贴入前重新验证前台 PID、写入后的 `changeCount` 和任务取消状态。直接粘贴失败的原因要在可见界面中反馈。中文输入法有 marked text 时，不消费选词用的回车、空格和方向键。
- 卡片栏是非激活浮动 `NSPanel`。关闭面板继续后台记录；重新打开应用复用同一实例。设置窗口可按实际需要激活，不把同一激活策略强加给所有窗口。
- 构建成功、签名通过、进程运行、窗口在屏幕上和截图检查是不同证据。底部面板处于 floating 层，不能只用普通窗口 layer 0 判定可见。
- 构建产物不是已安装应用。用户反馈重新打开仍无新功能时，先核对运行路径与二进制，不直接归因于权限或缺少实现；按当前任务及已有授权完成实际副本的更新与验收。

## 临时区开发与验收

- **到期是移出分区，不是删除历史。** `Clip.temporaryUntil` 保存本机绝对期限，从加入时算 24 小时。右键、拖入和面板快捷键共用 `AppModel.setTemporary`；重复加入、复制或粘贴不续期。到期前，普通历史清理保留该记录；到期后恢复原有保留策略，不改变置顶、收藏或收藏夹归属。
- **读路径也必须判断期限。** 临时列表、搜索和导出复用 `HistoryStore.clipsQuery`，在 `temporaryUntil == now` 时即排除记录，不能只依赖下次采集时清理。面板打开时 `AppModel.reload` 按可见结果最近的期限安排刷新；唤醒后重新查询，不在每张卡片里加清理定时器。
- **快捷键只在面板生效。** 默认 `⌘⇧T`，可在设置中修改；沿用 `Preferences.temporaryShortcut` 和 `AppDelegate.handleKey`，避开文本编辑、输入法组字和按键连发，不注册全局热键。只有实际加入才提供 8 秒撤销；撤销和显式续期走 `HistoryStore.changeTemporaryDeadline`，按原期限匹配，旧提示不能移除后来续期的卡片。
- **合并按点击顺序，不按卡片顺序。** `AppModel.copyMergedSelection` 调用 `HistoryStore.mergedTemporaryText`，在同一数据库快照读取原始 payload 并校验全部期限。排除图片和文件，用换行连接完整正文；任一项失效或总量超限，就不写剪贴板，不静默跳项。切换分区清空选择，筛选或到期刷新后剔除不可见项。
- **分层验收。** 修改上述行为时，先通过固定缓存预检，再用原 Swift 测试入口筛选 `--filter 'temporaryShelf|temporaryMerge'`，验证数据库重开、到期边界、续期后旧撤销失效、合并顺序。另用隔离应用和命名剪贴板验收：选中卡片暂存并撤销、逆序勾选两段文本并核对剪贴板原文、保持面板打开跨过到期时间，以及休眠跨过期限后唤醒。未做后两项时，不把数据库测试写成面板或唤醒实测。仅更新本技能无需重建、安装或重启应用。

## 选择适当的验证

改动业务行为时先运行相关现有测试；改变打包或入口时再运行对应应用验收，不因更新本文而重新构建或启动正在使用的应用。

本项目默认只构建 Apple Silicon（arm64），给其他 Mac 安装也相同；仅本次明确指定其他平台时改变。先按 [构建与验收](references/build-and-validation.md) 核对实际架构参数、外接盘落点和现有缓存；旧脚本或示例的 Universal 默认值不能覆盖此约定。

```sh
swift test -j 8
bash scripts/build-app.sh release
```

完整开发冒烟入口是 `bash scripts/test.sh`，默认构建 Debug 并替换 `dist/Paste2.app`；可用 `PASTE2_BUILD_OUTPUT` 和 `PASTE2_ARTIFACTS` 指定独立目录，示例见验收参考。先确认当前产物是否正在运行，复用已有授权完成必要的精确重启，或隔离输出，不为测试终止用户实例。

仅需跨 Mac 安装包时用 `make package`，它在临时输出目录生成 Release 应用并制作 DMG，不替换正在运行的开发副本。用户说刚改了代码时，先按当前改动确认测试证据；包生成后用 [分发验收脚本](scripts/validate-distribution.py) 验证指定的最终 DMG，具体命令见 [跨 Mac 分发](references/distribution.md)。打包命令本身不执行核心测试或应用冒烟。

本机更新使用 `make install`：复用 Release 构建、迁移冒烟、正常退出、备份替换、启动与路径/可见性探针；它会修改 `/Applications/Paste2.app`。`make build`、`make test`、`make package` 不完成这一步。只更新技能时不执行安装或重启。

只读检查现有进程和窗口：

```sh
xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
  --bundle-id local.paste2.app \
  --expect-app "$PWD/dist/Paste2.app"
```

`--expect-app` 按实际副本填写；本机安装后的常用路径是 `/Applications/Paste2.app`。需要检查当前是否显示内容窗口时加 `--require-visible`。脚本不会启动、激活、关闭应用，也不会申请系统权限。用户可能主动收起面板；此时检查失败说明当前未显示，不等于启动失败。

核对具体入口时加 `--require-control`：截图为 `take-screenshot`，通用设置中的开关为 `always-paste-plain-text`、`icloud-sync-enabled`，电量设置中的开关为 `battery-monitoring-enabled`。控件需位于当前已打开的对应界面。探针只读确认控件存在及可操作状态，`enabled` 不表示开关当前已打开；没有辅助功能权限时返回无法确认，不申请权限。详见构建参考。

交付时给出用户需要的实际 `.app` 或 DMG 路径、安装方法、验证结果，以及确实未验证的行为。ad-hoc 签名校验不等于 Apple 公证，Rosetta 运行通过不等于 Intel 实机验收。没有经过系统授权后的跨应用实测，就不要将直接粘贴列为已验证；没有打开截图检查，就不要声称视觉验收通过。局域网回环 TCP 与真实一分钟测试不能代替两台 Mac 的 Bonjour 发现和目标网络验收。
