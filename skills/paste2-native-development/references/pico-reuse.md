# Pico 借鉴与迁移

用于评估相邻原生项目中适合 Paste2 的实现，以及维护已适配的钥匙串、诊断、设置变更和 Markdown 预览。已有源码是行为依据；下方候选不是自动执行的待办清单。

## 确认范围与来源

- 用户要求“看看哪些可以借鉴”时给出源码依据、Paste2 接入点、收益和限制；用户要求实现或继续已经约定的落地范围时，再完成对应修改和验证。仅更新技能不构建、安装或重启应用。
- Pico 默认可在项目根目录的相邻 `../pico` 查找；本次参考路径为 `/Volumes/T9/work/git/pico`，参考提交为 `b7739761367758f431513c6520d2c905b5e5db29`。路径和提交是追溯信息，不是构建依赖。重新借鉴时核对实际源码、工作区修改和许可证；维护已迁移代码不要求 Pico 仍存在。
- 先比较两边现有实现，区分直接适配的小模块、只借鉴思路的机制，以及本项目已经具备的能力。保留 `ClipboardReader`、`ClipboardMonitor`、`AppModel`、`HistoryStore`、GRDB 和 KeyboardShortcuts；避免引入第二套采集、存储或热键系统。
- 引入源码时更新 [THIRD_PARTY_NOTICES.md](../../../THIRD_PARTY_NOTICES.md)，记录项目、提交、适配范围和原许可。Pico 的本地 LICENSE 为 MIT、版权标注 krisir；不能因用户拥有本地副本就省略归属信息。

## 已落地入口与约束

### 同步码钥匙串

入口：[SyncCodeStorage.swift](../../../Sources/Paste2Core/SyncCodeStorage.swift)、[KeychainStore.swift](../../../Sources/Paste2Core/KeychainStore.swift)、[Preferences.swift](../../../Sources/Paste2/Preferences.swift)、[LANSyncSettingsView.swift](../../../Sources/Paste2/Views/LANSyncSettingsView.swift)。

- `KeychainStore` 适配 Pico 的通用密码操作；`SyncCodeStorage` 注入读写函数，复用 `LANSyncGroup` 规范化与校验。同步码仍属于同一个 LAN 服务，不修改加密协议或另建配置源。
- `load(legacyCode:)` 优先读取已有钥匙串项；确认缺项才迁移旧码或为新安装生成码。读取抛错不等于缺项，不能据此生成新码。
- 保存需写入并回读一致，成功后 `Preferences` 才删除旧 `lanSyncCode` 偏好、更新当前码并通知同步服务。失败保留旧偏好和当前配置，显示错误与重试入口。
- 钥匙串项不自动参与 iCloud 钥匙串同步。Pico 原设置层曾以 `try?` 忽略写入错误后清空旧密钥；不要把该迁移方式复制到本项目。
- 隔离测试显式传入 `.memory()` 或可控失败替身；多个 `Preferences` 实例模拟重启时共享同一存储替身。独立 UserDefaults 域不能隔离默认的系统钥匙串。
- 复制同步码继续保留 Concealed 标记；详情见 [LAN 同步](lan-sync.md)。

### 有界诊断与主动导出

入口：[DiagnosticLog.swift](../../../Sources/Paste2Core/DiagnosticLog.swift)、[DiagnosticsReport.swift](../../../Sources/Paste2/DiagnosticsReport.swift)、设置页底部 `export-diagnostics` 按钮。

- 当前实现仅保留最多 400 条内存事件，由用户选择路径导出；未迁移 Pico 的调试文件日志，也没有自动上传。
- 日志 API 使用固定事件枚举、时间和可选数值错误码，不接受任意正文。报告使用字段白名单，复用 `ApplicationBuildInfo` 与现有同步状态。
- 不把 payload、标题、搜索词、同步码、设备名、云文件夹、应用排除列表或原始错误描述加入报告。`localizedDescription` 可供现有界面反馈，不应顺手写入日志。
- 导出沿用原子写入和 `0600` 权限；保存失败不显示成功。`pasteSent` 只表示事件已投递，不证明外部应用已经接收。

### 按功能处理设置变更

入口：`Preferences.changes` → [AppModel.preferencesChanged](../../../Sources/Paste2/AppModel.swift)。

| 变更 | 当前副作用 |
| --- | --- |
| `retention` | 更新两种同步的清理策略，调用原有 `HistoryStore.prune` 与 `reload` |
| `exclusions` | 立即更新监听器与两种同步的排除规则 |
| `lanSync` / `cloudSync` | 调用对应服务的配置入口 |
| `battery` | 调用现有电量监控配置入口 |

保持通知发生在属性更新后。无关的声音、外观和粘贴偏好不触发清库、列表重查或重配同步；不要重新监听整个 `objectWillChange` 执行全部副作用。继续沿用启停、暂停、串行采集队列和查询 generation 机制。

### Markdown 原生预览

入口：[MarkdownCard.swift](../../../Sources/Paste2Core/MarkdownCard.swift) 负责解析，[MarkdownPreview.swift](../../../Sources/Paste2/Views/MarkdownPreview.swift) 负责显示，[PreviewView](../../../Sources/Paste2/Views/DetailViews.swift) 接入原文／预览切换。

- 支持保守的块级解析和系统行内样式，不承诺完整 Markdown 语法。保留列表原序号、代码块空白、CRLF 归一化及制表符缩进处理；普通文本和算术表达式不应误判为排版标记。
- 不加载远程图片；链接当前仅显示样式，剥除可点击属性。没有迁移 Pico 针对翻译结果的破损 `**` 修复启发式，避免改写代码中的字面量。
- 仅改变显示。整条复制仍走 `AppModel.onUse` → `AppDelegate.use` → `ClipboardReader.write`，保留原 payload、纯文本偏好和同步语义。
- 当前文件类型及超过 200,000 UTF-8 字节的文本回退原文显示，不截断复制内容。扩展语法或调整阈值时检查响应性和原文保真。

### 签名配置、Markdown 导出与悬浮预览

- [build-app.sh](../../../scripts/build-app.sh) 支持 `CODESIGN_IDENTITY`，未设置时仍使用 `-`。证书名称需唯一精确匹配，也支持 SHA-1；缺失、空值或歧义在编译前失败，真实签名失败也不回退。`make install` / `make package` 沿用此环境变量，不创建证书或修改信任。辅助功能恢复沿用设置激活时检查和实际粘贴前检查；不能将可配置签名说成已证明升级后授权保留。
- [HistoryMarkdownExport.swift](../../../Sources/Paste2Core/HistoryMarkdownExport.swift) 复用 `HistoryStore.clipsQuery`，从同一数据库读事务逐条取原始 payload 并写入目标目录下的临时文件，完成后原子替换。主列表仍有 5000 条上限，导出无此上限；正文不取被截断的搜索索引。取消、查询失败、缺项或解码失败保留已有目标文件，不退回导出当前屏幕列表。
- 导出入口为卡片栏 `export-history-markdown` 与文件菜单。`AppDelegate.exportHistory` 在打开保存面板前固定 `historyFilter`；之后修改搜索框不改变本次选择。文本用足够长的代码围栏保真，图片仅导出说明和已有 OCR，文件仅导出引用，不读文件本体。导出不是数据库备份，不覆盖所有二进制格式。
- [FloatingPreviewController.swift](../../../Sources/Paste2/FloatingPreviewController.swift) 按 clip ID 复用窗口，复用现有 `PreviewView`、Markdown、图片、OCR、标注和复制入口。右键、预览按钮和无障碍动作都走 `AppModel.requestFloatPreview`：尚未悬浮时经同一个 `onConfirm` 确认，已经悬浮则直接回到原窗口。删除卡片（含 `⌥Delete`）和删除收藏夹复用这个确认，不另做弹层；自测可替换 `onConfirm`。窗口可拖动、缩放、关闭及切换 `.floating` / `.normal`；关闭后从 `AppDelegate.floatingPreviews` 释放，再打开重新创建。窗口置顶不写入收藏或历史置顶；复制后悬浮窗口保留，存储中的原始记录已删除时沿用复制失败反馈。

## 后续候选：按用户任务选择

下表列的是此次比较后的候选；实施前重新检查源码，避免把后来已实现的能力再做一遍。Pico 路径均相对其仓库根目录。

| 候选 | Pico 来源 | Paste2 接法及边界 |
| --- | --- | --- |
| 刷新合并与分页 | `TranslationHistory.swift` 的增量列表更新 | 先测现有采集后 `reload` 的查询次数与耗时。可以合并显示刷新，但每条采集仍完整入库；保留去重、置顶、收藏夹筛选和 generation。不能直接照搬 `insert(at: 0)`。 |
| 检查更新与发行说明 | `UpdateChecker.swift`、`AutoUpdate.swift` | 可适配数字版本比较、请求注入和回退；先确定 Paste2 的实际发布源。安装复用现有校验、备份与回滚，不复制 Pico 删除旧包后换装的流程，也不把 `Authority` 文本相等当作证书身份校验。 |
| OCR 结果／文本翻译 | `Models.swift`、`LLMTranslation.swift` | 将用户主动触发的文本操作接在现有 OCR／预览之后，复制结果沿用现有入口。Pico 最低版本为 macOS 15，Paste2 为 14，本地翻译需要兼容分支；不因此默认把历史批量发送给外部服务。 |
| 可选备份与恢复 | `TranslationHistory.swift` 的快照与保留策略 | 继续由 GRDB store 管理一致性快照；同时设计删除／过期处理和恢复后的同步身份、游标、收据。Paste2 清空普通历史保留置顶和收藏，不能套用 Pico 的全部删除。 |

不要为了复用而一次性抽出通用框架。先把确定的小模块接入现有职责；多个项目确实需要共同维护时，再评估共享 Swift Package。

## 验证与交付

- 核心回归在 [PicoReuseTests.swift](../../../Tests/Paste2CoreTests/PicoReuseTests.swift)：`MarkdownPreviewTests`、`SyncCodeStorageTests`、`DiagnosticLogTests`。快速验证可运行 `swift test -j 8 --filter 'MarkdownPreviewTests|SyncCodeStorageTests|DiagnosticLogTests'`；涉及采集或同步时补对应领域测试。
- 应用回归在 [PicoAdoptionSelfTest.swift](../../../Sources/Paste2/PicoAdoptionSelfTest.swift)，已接入 `--self-test`。覆盖旧码迁移、写入失败和重试、读失败不换组、无关设置不清理、原文复制、诊断字段与文件权限。报告字段为 `picoReuse`、`markdownRendering`。
- 导出用 [HistoryExportTests.swift](../../../Tests/Paste2CoreTests/HistoryExportTests.swift) 验证超过 5000 条、完整正文、筛选顺序、格式和失败保留文件；应用用 [ExportAndFloatSelfTest.swift](../../../Sources/Paste2/ExportAndFloatSelfTest.swift) 验证真实菜单 action、固定筛选、取消／失败、隐藏浮窗复用与释放。检查 `exportAndFloating`、`floatingRendering` 和三张 `floating-*.png`。`python3 scripts/test-signing-config.py` 只用命令替身验证证书选择与编译前拒绝，不访问真实钥匙串，也不证明实际证书可签名。
- 按 [构建与验收](build-and-validation.md) 使用隔离应用和偏好。外接盘构建前按共用 mac-disk-space 技能检查实际输出与空间，复用现有挂载入口；不要将历史可用量、固定任务目录或曾通过的测试数量当作本次证据。
- 打开 `markdown-light.png`、`markdown-dark.png`、`markdown-source.png`、`settings.png` 和 `settings-sync.png` 检查内容与入口。隐藏预览测试应提供与实际窗口一致的背景；透明 PNG 可能让文字无法判断，不能仅凭文件存在或冒烟通过宣布视觉验收通过。
- 钥匙串替身测试不证明系统钥匙串的真实访问／升级授权；隐藏窗口和命名剪贴板测试不证明跨应用粘贴。区分构建、签名、迁移冒烟、截图检查与实际安装，不把 Debug 测试包当成已更新的 Applications 副本。
- 仅编辑技能时检查元数据、链接和源码对应关系即可，不运行上面的应用测试命令。
