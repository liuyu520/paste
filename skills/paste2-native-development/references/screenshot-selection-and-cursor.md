# 截图选区与高对比光标

用于 Paste2 的截图十字光标、坐标提示、区域/窗口选择、多屏偏移及选区清理。标注工具、完成复制和隐私策略沿用 [截图与标注](screenshots-and-annotation.md)；实际运行旧副本的问题沿用 [本机安装与更新](local-install.md)。

Paste2 用 ScreenCaptureKit 冻结画面，AppKit 负责选区和自定义 `NSCursor`。若仍看到灰色光标，先确认触发的是 Paste2 的截图入口及当前运行副本。只改标注画布的光标不会影响选区，也无需修改系统指针偏好。按键后迟迟没有选区时先查[截屏延迟](screenshots-and-annotation.md#截屏延迟排查)。

## 代码入口

| 入口 | 复用职责 |
| --- | --- |
| [ScreenshotCursor.swift](../../../Sources/Paste2/ScreenshotCursor.swift) | 黄色十字圆环、深色描边、非模板图像和居中热点 |
| [ScreenshotSelectionController.swift](../../../Sources/Paste2/ScreenshotSelectionController.swift) | `ShelfPanel` 非激活选区面板、鼠标/键盘事件、坐标提示、区域/窗口模式与取消 |
| [ScreenshotSelection.swift](../../../Sources/Paste2Core/ScreenshotSelection.swift) | `ScreenshotGeometry` 转换坐标和约束区域，`ScreenshotWindowSnapshot` 与 `ScreenshotWindows` 确定窗口范围 |
| [ScreenshotEnvironment.swift](../../../Sources/Paste2/ScreenshotEnvironment.swift) | `SystemScreenshot` 冻结各屏、等待选择、裁切或拼接、在内存中编码 PNG |
| [ImageEditorView.swift](../../../Sources/Paste2/Views/ImageEditorView.swift) | 标注画布的 `resetCursorRects` 使用同一 `yellowCrosshair` |

## 光标与交互约束

- 光标由 `NSImage` / `NSBezierPath` 绘制，`isTemplate = false`，避免被当成跟随主题的单色图标。当前黄色和深色描边同时用于深浅背景，单纯将白线换成无描边浅黄色会降低浅色背景对比。
- 热点与视觉中心必须一致。当前图像为 `44 × 44` 点、热点为 `(22, 22)`；调整尺寸时同时检查热点和测试预览中的定位，不能只缩放图像。这些是当前参数，不是未来设计的固定尺寸要求。
- 截图选区通过 cursor rect、tracking area 和 `cursorUpdate` / 鼠标事件应用光标；标注画布共用该光标对象。保持作用域在自己的界面，不为换色增加全局鼠标轮询、事件注入或系统偏好修改。
- 当前交互：拖动框选，`Shift` 约束正方形，空格切换窗口模式，右键/`Esc` 取消。窗口模式在鼠标松开时提交，避免按下后立即撤掉覆盖层，把后续释放事件交给底下的应用。空格长按的重复事件不连续切模式。
- 选中区域保留极低透明度作为命中表面，其他区域变暗；不要移除这层后假设鼠标仍会被选区窗口接收。坐标和尺寸提示应限制在所属显示器内。

## 冻结与重绘

- `SystemScreenshot.capture` 用 `async let` 让 `captureWindowTargets()` 与 `freezeDisplays()` 重叠执行。两者完成后选区层才能成为 key，否则其他应用的右键菜单、气泡和对话框可能提前消失。原图不含光标。若成图含黄色边框，核对冻结时机和裁切数据来源。
- `ScreenshotFrozenDisplay.captureAll` 并发请求各屏图像，按原索引恢复 `NSScreen.screens` 顺序。副屏可能先返回，不能把它当主屏。任一屏取图失败时不要用残缺的屏幕列表继续选区。
- 拖动时检查 `ScreenshotSelectionController.begin` 是否把冻结图交给启用图层的 `NSImageView`，让透明的 `ScreenshotSelectionView` 接收事件和绘制遮罩。不要在每次 `draw` 时重建整屏图片。曾出现光标和边框正常、合成预览底图全黑的情况，原因是选区层手动调用 `cgContext.clear(bounds)` 连底图也清掉了。
- `move(to:square:)` 只刷新新旧指针所在屏和高亮变化涉及的屏。窗口模式直接复用同一份前后排序的快照，目标 ID 变化时才重算高亮范围。切换模式要刷新所有屏的提示。

## 坐标与多屏

Cocoa 屏幕坐标原点在主屏左下，Quartz / 系统取图在主屏左上。矩形转换复用 `ScreenshotGeometry`：`x` 不变，`y = primaryScreen.maxY - rect.maxY`，宽高保持点单位。窗口列表返回的 Quartz bounds 转成高亮框时执行同样的纵向转换。

- 主屏取 `NSScreen.screens` 的第一个元素；`NSScreen.main` 是当前 key window 所在屏幕，不能作为全局坐标原点。
- 左侧、上方或下方副屏可能有负坐标，不能裁成主屏坐标或忽略原点偏移。裁切时用 `ScreenshotGeometry.pixelRect` 按该屏冻结图的实际像素和 Quartz 范围换算，避免重复乘 Retina 倍率。
- 当前区域限制在开始拖动的显示器内，支持反向拖动、边缘裁剪和向外取整；不足最小区域的点击保持选择状态，不取图。不把这一实现描述成已支持跨不同缩放显示器的联合框选。
- 窗口候选在创建覆盖层前读取，保留系统前后次序，防止选中自己的选区面板。普通窗口、浮动面板，以及对话框、弹出菜单、帮助提示这些更高层的窗口都要留下；程序坞、菜单栏和状态栏图标除外。
- 窗口模式提交的仍是窗口 ID。取图时用 `ScreenshotWindows.captureBounds` 把压在它前面的对话框、弹窗、右键菜单和同一应用里较小的 sheet 并进裁切范围。高亮框用的是这个范围，不是窗口原框，也不再用 `screencapture -l` 单窗取图。
- 当前选区期间使用屏幕/窗口元数据快照；显示器配置变化时取消，避免继续使用旧坐标。真实混合 DPI、多屏布局和全屏应用行为需有对应实机证据。

## 结束选区与裁切

`finish` 先清空 completion，随后移除屏幕变化观察者、清除面板 delegate、收起/关闭所属面板并释放引用，最后恢复光标并回调一次。重复取消不能再次恢复 continuation。失去 key 状态后的异步检查须先确认没有其他所属面板成为 key，避免跨选区面板切换焦点时误取消。

用户取消返回 `nil`，不裁切。有效选择从同一批冻结画面裁切，区域用选区矩形，窗口用 `captureBounds`，跨屏窗口按相交区域拼接。冻结或裁切失败要显示错误。`ScreenshotSelection.captureArguments` 仍有参数测试，实际取图不再调用 `screencapture`。选区关闭后重新抓屏会丢失已消失的菜单。

## 隔离验证与交付

```sh
swift test -j 8 --filter ScreenshotSelectionTests
```

[ScreenshotSelectionTests](../../../Tests/Paste2CoreTests/ScreenshotSelectionTests.swift) 检查原点转换、负坐标、反向拖动、边界、正方形、空点击及捕获参数。[ScreenshotSelectionSelfTest](../../../Sources/Paste2/ScreenshotSelectionSelfTest.swift) 已接入 `SelfTest.run`，覆盖颜色/描边/透明背景、中心热点、隐藏面板事件、窗口前后次序、副屏拖动、重复结束和取消清理。

测试使用 `isSelfTest: true`、模拟屏幕/窗口元数据、隐藏面板和生成背景，不显示桌面覆盖层，不调用真实截图、不替换当前系统光标，也不申请权限。预览中画出的是同一光标图像；它证明形状和对比度，不等于真实全局光标事件已验证。

按[构建与验收](build-and-validation.md)运行隔离 `--self-test`，核对本次 `smoke-test.json` 的 `screenshotActions`、`screenshotCursor` 和正常退出状态。[ScreenshotSelfTest.verifyFrozenDisplays](../../../Sources/Paste2/ScreenshotSelfTest.swift) 让模拟副屏先完成，检查主屏顺序、坐标和鼠标命中。打开以下预览：

- `screenshot-frozen.png` 用生成的图片走实际底图与选区合成路径。检查框内底图清晰、框外变暗、光标和尺寸提示可见。只看纯色背景预览会漏掉底图被清除的问题。

- `yellow-crosshair-dark.png`、`yellow-crosshair-light.png`：十字圆环、描边、热点和坐标提示。
- `yellow-crosshair-window.png`、`yellow-crosshair-region.png`：高亮、边界和尺寸提示。

核心测试、隔离 UI 回归与真实多屏取图分开报告，不把历史测试数量作为后续验收标准。需要本机更新时复用 `make install` 并核对 `/Applications/Paste2.app` 的来源哈希；单凭 `take-screenshot` 按钮存在不能证明已安装最新光标版本。只更新本文等技能资料时不重建、安装或重启应用。
