---
name: paste2-image-text-entry
description: "开发或排查 Paste2 截图和历史图片标注的文字工具。用于回车 10 秒后切回「选择」、连续放置、改字或换工具后被抢回选择、空白提示、中文组字和 ⌘↩ 冲突。不用于面板搜索、卡片粘贴或 OCR。"
---

# 标注文字回车后延迟切回「选择」

新截图和历史图片共用 [ImageEditorModel](../../Sources/Paste2/ImageEditorModel.swift)。从最后一次有效回车起保留文字工具 10 秒，期间可反复点击画布放置同一段文字。到期调用 `use(.select)`，保留文字内容。判断工具栏高亮看 `mode == .select`，此时 `tool` 仍可为 `.text`。

## 复用提交与计时入口

- [ImageEditorView](../../Sources/Paste2/Views/ImageEditorView.swift) 的 `TextField.onSubmit` 直接调用 `finishTextEntry(fromTextField: true)`。底部提示和计时共用 `autoSelectDelaySeconds`。
- [ImageEditorWindowController](../../Sources/Paste2/ImageEditorWindowController.swift) 的 `handleKey` 在焦点离开字段编辑器时用 `isPlainReturn` 识别主键盘和小键盘回车，调用同一方法并传 `false`。字段编辑键交给输入框，`hasMarkedText()` 时放行组字，⌘↩ 走完成复制或保存。
- `finishTextEntry` 只在绘制模式下接受文字工具的提交，保存期间忽略回车。纯空白在输入框显示 `missingTextMessage`，在画布不消费回车。其他绘制工具和裁剪沿用各自行为。
- 有效回车先调用 `cancelAutoSelect()`，再启动唯一的 `autoSelectTask`。等待结束后检查任务取消状态和当前模式、工具。只检查工具会漏掉用户切走又切回文字的情况。
- 文本实际改变、手动调用 `use`、开始保存和窗口关闭都取消待执行任务。改字后需重新回车。点击放置走 `begin(at:)`，不启动或重置计时，也不自动选中新标注。

## 验收与排障

修改应用行为时按[构建与验收](../paste2-native-development/references/build-and-validation.md)运行隔离应用的 `--self-test`。复用 [ScreenshotSelfTest.verifyTextEntry](../../Sources/Paste2/ScreenshotSelfTest.swift)，单跑 `ImageAnnotationTests` 只覆盖核心层。

1. 检查手动换工具、继续改字会取消旧任务，空白回车只在输入框提示。
2. 隐藏测试窗口中，直接用 `NSApp.sendEvent` 给输入框发回车可能没有触发提交。让 `NSTextField` 成为第一响应者，通过 `currentEditor()` 的 `insertText` 和 `doCommand(by: #selector(NSResponder.insertNewline(_:)))` 触发原生提交，确认产生待执行任务。
3. 将焦点移到画布，再用 `NSApp.sendEvent` 发送普通回车。确认前一任务已取消、仍能点击放置文字。用 `ContinuousClock` 从本次回车计时，等待新任务完成，核对至少经过 10 秒并进入选择模式。
4. 对照 `image-editor-text.png` 和 `image-editor-select.png`，检查工具栏高亮、输入框、底部提示和已放置的文字。隔离窗口自测和真实输入法手测分别报告。

仅维护技能时核对源码入口、引用和格式，无需构建或启动应用。
