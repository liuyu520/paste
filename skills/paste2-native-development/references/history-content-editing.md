# 历史记录原地编辑

用户从历史、收藏夹或临时区编辑同一张卡片时，以本机 `Clip.id` 标识原记录。保存后核对 ID、总条数、复制次数、历史顺序、置顶、收藏夹归属和临时期限。仅核对条数会漏掉删旧建新导致的关联丢失。

## 从入口追到保存

| 操作 | 复用入口与行为 |
| --- | --- |
| 右键「编辑…」、辅助功能动作、面板 ⌘E | 菜单与辅助功能复用 `ClipCard.editButton`，快捷键沿用 `AppDelegate.handleKey`。三者共用 `Clip.canEditContent` 和 `AppModel.editContent`。文件引用保持只读，面板快捷键尊重输入法组字、搜索框选区和已打开的编辑面板。 |
| 编辑文本、代码、链接或颜色 | 用 `HistoryStore.payload(for:)` 和 `ClipboardReader.plainText` 填充现有编辑器。卡片的 `clip.text` 是有长度上限的搜索文本，长片段的尾部须从原始 payload 读取。正文按 UTF-8 比较，原样保存保留富文本格式。实际改动才通过 `textPayload` 和 `draft` 生成纯文本、重新分类并检查大小。 |
| 编辑图片 | 「编辑…」经 `editImage(_:replacingOriginal:)` 打开现有图片编辑器。「保存修改」仅在有改动时生成图片草稿，进入与文本相同的替换事务。「标注图片…」和新截图沿用「完成并复制」的采集及去重规则。见[截图与标注](screenshots-and-annotation.md)。 |

多行编辑中，Return 换行，⌘Return 保存。有未保存修改时，取消或 Esc 让用户选择继续编辑或放弃。写入失败时保留草稿和错误提示。只改卡片标题走现有「重命名…」入口。

## 替换事务与刷新

- 文本和图片均通过 `AppModel.replaceContent` 调用 [HistoryStore.replaceContent(of:with:originalTitle:)](../../../Sources/Paste2Core/HistoryStore.swift)。在同一事务里按 ID 重新读取、核对打开时的内容指纹、检查新指纹是否已被另一条记录占用。记录已删除、正文已被其他操作改动或撞上另一项时返回相应错误，保留数据库现状。
- 在原 ID 下写入 payload、类型、索引文本、指纹、大小和缩略图。当前标题仍等于原自动标题时才更新，保留编辑期间发生的重命名。沿用事务里清理旧 OCR、处理旧同步事件及收藏指纹的逻辑。保存本身不写系统剪贴板，也不调用采集队列。
- 记录身份用 ID，内容版本用指纹。缩略图按指纹缓存，异步 OCR 回写时核对指纹，避免旧图结果覆盖新图。预览与悬浮窗口通过 `AppModel.replaceContent` 的刷新逻辑接收同一 ID 的最新内容。
- 保存后沿用 `reload(selecting:)`。原项仍在结果中时选中并滚动到它。改动后不再匹配筛选时保留当前搜索和分区，通过提示中的「查看」按 ID 打开预览。沿用 `performToastAction` 核对提示是否仍有效，避免旧按钮触发已过期的动作。

## 验收

1. 按项目约定先完成固定缓存预检，再用现有 Swift 测试入口筛选 `--filter editingContent`。[HistoryStoreTests.swift](../../../Tests/Paste2CoreTests/HistoryStoreTests.swift) 覆盖数据库重开后从原收藏夹查到同一 ID、旧正文退出搜索、并发重命名保留，以及拒绝重复、过期和已删除的编辑。
2. 在隔离应用的 `--self-test` 中复用命名剪贴板。[ExportAndFloatSelfTest.swift](../../../Sources/Paste2/ExportAndFloatSelfTest.swift) 检查 ⌘E、原样保存富文本、长正文末尾、筛选后的「查看」及悬浮预览。[ScreenshotSelfTest.swift](../../../Sources/Paste2/ScreenshotSelfTest.swift) 分别覆盖图片的「保存修改」与「完成并复制」。原地保存前后比较原 ID、条数及剪贴板 `changeCount`。
3. 改动编辑器按键或焦点时，在隔离界面实际操作中文组字、Return 换行、⌘Return 保存和 Esc 放弃确认。记录实际执行的用例。语法解析、数据库测试和界面验收分别报告。运行入口见[构建与验收](build-and-validation.md)。
