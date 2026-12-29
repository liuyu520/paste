# 系统截图与图片标注

用于修改截图、标注、完成复制和相关窗口生命周期。选区光标、区域/窗口模式和多屏坐标另见 [截图选区与光标](screenshot-selection-and-cursor.md)。若问题是“重新打开后没有截图入口”，先按 [本机安装与更新](local-install.md) 核对运行副本；不能仅凭源码中已有按钮就声称用户正在运行新版。

## 复用的业务链路

当前流程是截图 → 自动打开标注窗口 →「完成并复制」→ 剪贴板和历史。不需要标注时可以直接完成；取消不提交图片。不要把早期直接使用 `screencapture -c` 的实现当成当前流程。

| 环节 | 入口与职责 |
| --- | --- |
| 快捷键、工具栏、菜单 | `KeyboardShortcuts.Name.takeScreenshot`、`AppModel.onScreenshot` → `AppDelegate.takeScreenshot` |
| 系统边界 | `ScreenshotEnvironment` 注入权限、截图、等待和取消；`SystemScreenshot` 先冻结整屏再按选区裁切 |
| 选区与黄色光标 | `ScreenshotSelectionController` / `ScreenshotSelectionView`、`ScreenshotCursor`；坐标转换和窗口范围复用 `ScreenshotGeometry` / `ScreenshotWindows` |
| 新截图与历史图片 | `AppDelegate.showImageEditor`；历史卡片和预览通过 `AppModel.editImage` 读取完整原始 payload |
| 绘制状态 | `ImageEditorModel` 保留当前图片、标注、草稿、选中项、裁剪框和 `UndoManager`。裁剪会替换图片；是否改过底图看初始 `CGImage` 的身份 |
| 窗口与完成动作 | `ImageEditorWindowController`、`ImageEditorView`、`AnnotationCanvasView` |
| 预览与导出 | `ImageAnnotationRenderer.draw` / `png` 共用绘制逻辑 |
| 写入与入库 | `AppModel.copyEditedImage` → `ClipboardReader.draft` / `write` → `enqueueCapture` → `HistoryStore` |

实现已足够使用 AppKit、Core Graphics、Core Text、ImageIO 和现有 KeyboardShortcuts；扩展功能先检查这些入口。之前查阅过 `nirix/swift-screencapture`、`18jad/snapmark`，没有引入其依赖或复制源码。只有现有能力不能满足明确需求时再研究上游，引用源码时另行核对许可证与来源。

## 截图与快捷键

- 默认 `⌃⌘A`，使用现有 Recorder 持久化；与打开剪贴板的 `⇧⌘V` 双向校验冲突。清除快捷键仍可通过菜单或顶部「截图」按钮操作。设置页隔离测试用绑定式 Recorder，避免改写正式快捷键偏好。
- `takeScreenshot` 先取消待执行粘贴，记住来源应用与采集策略。权限通过后仍走 `hideShelf()`，它还负责取消待执行的单击粘贴。退出应用时用 `cancelScreenshot()` 取消任务和活动选区。
- `model.isTakingScreenshot` 防止同一次取图中重复启动。已有标注窗口时，快捷键、菜单、底部「截图」或再打开另一张历史图片都回到该窗口，不新开一张；底部「完成并复制」高亮。框选有效时「应用裁剪」用标注红铺底、白字；还没框出区域时仍是普通按钮。裁剪还没应用就再次截图或完成时，红按钮再加一圈提示。应用或按 Esc 取消后再回到「完成并复制」。
- 屏幕录制权限与直接粘贴的辅助功能权限独立。真实截图仅在用户触发时申请权限；隔离自动化不切到 `.live`，也不弹系统授权窗口。

## 截屏延迟排查

先核对运行副本，再按卡顿发生的时刻定位。比较同一副本下的隐藏面板快捷键、可见面板和菜单入口，区分首次与连续触发、单屏与多屏。

1. **按键到开始取图**。查 [Application.swift](../../../Sources/Paste2/Application.swift) 的 `KeyboardShortcuts.onKeyDown(for: .takeScreenshot)`。旧实现等松键后又无条件等 180 ms。打开剪贴板的 `.toggleShelf` 仍用 `onKeyUp`。截图快捷键、工具栏和两个菜单共用 `takeScreenshot(fromMenu:)`，菜单 action 传 `true`。在隐藏面板时用快捷键应跳过 `environment.sleep`。仅 `fromMenu || panel.isVisible` 时保留一次退出等待（当前 180 ms），避免把自己的界面截进去。
2. **开始取图到十字光标出现**。查 [ScreenshotEnvironment.swift](../../../Sources/Paste2/ScreenshotEnvironment.swift) 的权限预检、窗口列表、共享内容查询和各屏冻结。耗时的 `preflightAccess()` 在主线程外执行，权限申请和界面操作留在主线程。窗口快照与屏幕冻结可以并行，但都要先于选区显示。多屏顺序、拖动掉帧和底图异常见[冻结与重绘](screenshot-selection-and-cursor.md#冻结与重绘)。
3. **松开鼠标到编辑器显示**。检查 `SystemScreenshot.encode` 是否仍在主线程外裁切、跨屏拼接并调用 `ImageAnnotationRenderer.png`，再查 `showImageEditor` 的解码与窗口呈现。保留 `ClipboardReader.maximumBytes` 和取消检查，未完成的图片不写剪贴板、历史或同步队列。

用 [ScreenshotSelfTest](../../../Sources/Paste2/ScreenshotSelfTest.swift) 注入的等待与取图回调核对分支。隐藏面板直接调用共用入口应取图一次且无等待，菜单触发应等待一次，等待中取消不应取图。仅在真实按键到首帧有计时证据时报告端到端耗时。去掉固定等待不能推算 ScreenCaptureKit 实际耗时。

## 标注、尺寸与窗口生命周期

### 默认置顶与窗口呈现

新截图和历史图片都经 `AppDelegate.showImageEditor` 创建同一个 `ImageEditorWindowController`。默认置顶在 controller 初始化时统一设置，沿用悬浮预览和卡片栏的窗口策略：

```swift
window.level = .floating
window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
window.hidesOnDeactivate = false
```

`.floating` 让编辑器位于普通应用窗口上方；其余配置允许跨桌面/全屏空间显示，并避免失活时隐藏。这不是覆盖所有系统窗口的保证，不因“置顶”直接照搬截图选区层的 `.screenSaver`。仅修改这几项窗口属性即可满足默认置顶时，不另建面板、定时抢焦点、全局监听或持久化开关。

`present()` 继续使用注入的 `presentWindow`，正式路径复用 `WindowPresentation.present` 的激活、恢复最小化、`makeKeyAndOrderFront` 与 `orderFrontRegardless`。这些调用解决唤出时的前置；持续置顶由窗口层级负责，不能用反复激活应用替代。重复截图或编辑请求回到已有 controller，保留未完成标注；完成、取消和关闭仍沿用原有生命周期。

### 标注与导出

当前绘制工具为画笔、直线、箭头、圆圈、矩形、遮挡、文字。遮挡有马赛克和纯色两种，存在同一个标注里：马赛克用 `ImageAnnotationRenderer` 按原图像素分块取样，纯色填充当前颜色。它盖住底图和更早的标注，选择、移动、缩放、删除和撤销都走现有编辑，不另存一张遮住之后的位图。打开标注窗口时默认处于绘制模式并选中矩形；新截图和历史图片共用 `ImageEditorModel`，不要为截图另设默认工具。颜色、线宽和文字字号仍由同一编辑模型管理，默认线宽是 `ImageAnnotation.defaultLineWidth`（14 px，滑杆 2...16）。新增工具沿用标注数据结构，不另建第二套图片状态。

「选择」和「裁剪」是编辑模式，不是新的标注类型。选择模式可以命中已有笔画、形状和文字：拖动移动，拖控制点调整大小，方向键微调，`Delete` 删除。选中后修改颜色、线宽或字号会写回这一处。文字工具回车回到「选择」的入口和不要改掉的行为见 [paste2-image-text-entry](../../paste2-image-text-entry/SKILL.md)，不要在这里再写一套切换规则。裁剪模式拖出保留区域，应用时用 `ImageEditorGeometry` 按原图像素切 `CGImage`，并把仍与区域相交的标注平移到新坐标系；完全落在外面的标注删除。选中框、控制点和裁剪遮罩只画在画布上，不能放进 `ImageAnnotationRenderer`。未应用的裁剪会阻止「完成并复制」，避免静默改变画面。

所有标注点、线宽和字号使用原图像素坐标，原点在左上。`CGImage.cropping(to:)` 也使用这个左上原点，裁剪时不要再翻一次 Y。画布只进行适配窗口的坐标转换；PNG 导出使用原始像素尺寸，保留透明度和规范化后的图片方向。不要把窗口截图、缩略图或 `NSImage.size` 的点尺寸作为最终输出。扩展渲染需同时检查反向拖动、Retina 尺寸、文字方向，以及画布和导出的一致性。

改编辑器时沿用下面这些已经踩过的约束，不要为同一件事再写一套状态：

- 马赛克先把区域画进 RGBA 缓冲。内存第 0 行仍是区域底部，块中心要读 `height - 1 - sampleY`。它只取样底图，从而盖住更早的标注，不会把笔画颜色吸进块里。颗粒用 `redactionBlockSize`：`max(8, lineWidth * 2)`。
- `AnnotationHandle` 的 `switch` 只进入第一个匹配。角点不要再写进后面的边上，否则缩放只会改一个轴。
- 纯色是 `AnnotationTool.solid`，不单独占工具栏按钮。`toolbarTools` 滤掉它，`toolbarTool` 把它算回「遮挡」。
- 移动按外框整体平移并限制在图内，不要逐点钳制，否则形状会被拉开。拖动过程中不记撤销，松手才记一条。
- `ScreenshotSelfTest` 在清空和导出之前，要把移动、删除和裁剪都撤销回原来的标注和图片，否则后面的历史去重会对上另一张图。

一笔标注、一次移动、删除、改样式或裁剪各提交为一次撤销操作；当前笔画和未完成的裁剪框单独保存，清除也可撤销。裁剪的撤销同时恢复图片和标注。复用 `UndoManager`、窗口响应链及撤销/重做入口，文字输入时保留文本控件自己的编辑行为。保存过程中禁用重复完成和关闭，历史入库失败时保留编辑器及错误提示。

关闭按钮、取消按钮和放弃确认应共用 controller 生命周期。已出现过的回归：`confirmDiscard` 仍为真时直接关闭窗口，SwiftUI 提示状态残留，业务报告已通过但应用无法正常退出。当前在 `discard` 与 `windowWillClose` 清除该状态，关闭时移除撤销动作并释放 `AppDelegate.imageEditorController` / 忙状态。验收必须同时看到报告成功和进程正常结束，不能用报告文件代替退出检查。

## 完成复制与隐私

- 完成图片复用 `ClipboardReader.write` 的自有标记，随后显式走原有串行采集队列；监听器再轮询不能重复入库。不要为标注另建数据库、定时器或同步事件存储。
- `copyEditedImage` 无论是否入库都通知 `LANSyncService.observeClipboardChange`，沿用现有剪贴板冲突保护。记录允许时才把当前同步组交给 `enqueueCapture`。
- 同时检查开始编辑时的 `recordInHistory` 与完成时的暂停/应用排除设置。开始时已暂停，即使中途恢复也不补录；完成时暂停或来源被排除，只复制，不保存或同步。
- 新截图保留截图开始时的前台来源，历史图片保留原来源；应用排除不识别画面中其他窗口。普通复制继续由 `ClipboardReader` 过滤保密标记。
- 编辑期间照常监听其他复制。从历史图片的「标注图片…」选择「完成并复制」时，按采集策略记录输出，并按指纹去重。从「编辑…」选择「保存修改」时，更新原记录，见[历史记录原地编辑](history-content-editing.md)。再次编辑以前完成的图片时，以已合成图片为底图，本次标注可以撤销。
- 沿用单次 `ClipboardReader.maximumBytes` 限制，并报告无效图片、超限、写入或存储失败。复制已成功而存储失败时，要明确区分这两个结果。

## 验证与证据

```sh
swift test -j 8 --filter ImageAnnotationTests
# 应用级截图标注回归随现有 --self-test 执行；构建与隔离方法见构建参考。
```

[ImageAnnotationTests](../../../Tests/Paste2CoreTests/ImageAnnotationTests.swift) 检查导出尺寸、方向、透明度、笔画像素、反向图形、文字、原图保留、裁剪的左上像素、裁剪后标注平移、命中顺序、移动边界、缩放，以及马赛克方向和纯色覆盖。[ScreenshotSelfTest](../../../Sources/Paste2/ScreenshotSelfTest.swift) 使用生成图片、隐藏原生窗口、画布事件和命名剪贴板，覆盖进入编辑、重复触发、工具、画布拖动移动、Delete 删除、裁剪后撤销、撤销/重做、完成/取消、历史再编辑、暂停/排除、普通复制不中断和失败恢复。

打开 `image-editor-light.png`、`image-editor-dark.png`、`annotated-image.png` 检查预览与导出；改动入口时再看 `shelf-light.png` 和 `settings.png`。这些证据不等于真实系统选区、全局热键、系统权限授权或外部应用已接收粘贴。实际入口只读检查可使用 `inspect-app.swift --require-control take-screenshot`，也不等于执行过截图。

仅调整窗口层级时，优先运行既有应用 `--self-test`：`WindowPresentationSelfTest` 覆盖激活延迟/被拒绝及恢复最小化，`ScreenshotSelfTest` 覆盖新截图、历史再编辑、重复唤出与完成/取消。它们使用隐藏窗口和替换后的呈现边界，不验证真实跨应用遮挡顺序。深浅色 PNG 只证明内容绘制；`--require-visible` 也不能证明最前。交付时分别说明配置已实现、隔离回归结果，以及是否实际验证过切换应用、桌面和全屏空间后的置顶效果；没有前台实测就明确标为未验证。

选区变化的测试入口、`screenshotCursor` 报告字段和 `yellow-crosshair-*.png` 证据见 [选区参考的隔离验证](screenshot-selection-and-cursor.md#隔离验证与交付)。
