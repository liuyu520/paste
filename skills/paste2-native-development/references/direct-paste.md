# 直接粘贴排障与验证

用于全局纯文本偏好、自动粘贴行为，以及双击、回车或快捷键使用历史后未贴入目标的排查。以下入口和行为以当前源码为准；不要将某次故障直接归因于权限或手势。

## 先确定失败阶段

| 现象 | 优先检查 |
| --- | --- |
| 只选中卡片，面板未收起，也没有错误提示 | 普通卡片本就如此：双击才使用。置顶或收藏的卡片单击后最多等 `min(双击间隔, 0.25s)` 再使用；超过后仍未收起，查 `AppModel.useOnSingleClick` 是否进入 `model.onUse`，并与回车、右键菜单路径比较 |
| 面板收起，但目标应用没有内容 | 共用粘贴流程中的目标、自动粘贴偏好、权限、焦点等待及事件投递；面板收起本身不证明粘贴成功 |
| 从程序坞打开时失败，快捷键打开正常 | Paste2 激活前的外部应用是否保留；不要只读取唤起后的 `frontmostApplication` |
| 仅内置浏览器或设置输入框失败 | `targetWindow` 与 responder chain，不要默认走外部应用的合成按键路径 |
| 失败后没有任何可见反馈 | 提示是否只写入已经收起的面板中的 toast |

用户已说明“面板收起、没有粘贴”时，先查后续业务链路，不先重写双击手势。必要时补充确认是通过快捷键、菜单栏还是程序坞唤起，以及目标属于 Paste2 自身还是外部应用。

## 复用共用入口

- [ClipCard.swift](../../../Sources/Paste2/Views/ClipCard.swift) 的双击与菜单、置顶和收藏卡片的单击（`AppModel.useOnSingleClick`，稍作等待后调用同一个闭包）、[AppModel.swift](../../../Sources/Paste2/AppModel.swift) 的 `useSelected`、[Application.swift](../../../Sources/Paste2/Application.swift) 的回车和数字快捷键最终调用 `AppModel.onUse` → `AppDelegate.use`。修复应落在这条链路，避免各入口分别实现粘贴。
- `AppDelegate.use` 按 ID 读取原始 payload，调用 `ClipboardReader.write(..., to: model.pasteboard)`，保存写入后的 `changeCount`，再调用 `didCopyHistory`。保留原格式还原、自有标记和局域网同步接线；不要改成从列表截断文本直接写入。
- `AppModel.pasteboard` 与 monitor、LAN sync 共用同一实例。生产初始化传入 `.general`，测试初始化传入命名剪贴板；不要在粘贴 action 内重新硬编码 `.general`。
- [PasteEnvironment.swift](../../../Sources/Paste2/PasteEnvironment.swift) 封装权限、前台 PID、应用激活、外部/内部粘贴和异步等待。新增相关测试时替换这些系统调用，保留真实业务入口。

## 全局纯文本偏好

`Preferences.alwaysPastePlainText` 默认关闭，沿用现有 `@Published` 与 UserDefaults 持久化。「设置 → 通用」的控件标识是 `always-paste-plain-text`。开关变化和重载测试使用独立偏好域，不改用户实际设置。

`AppDelegate.use` 在动作开始时计算 `plainText || preferences.alwaysPastePlainText`，后续写入、通知和 `didCopyHistory` 使用同一结果。该入口覆盖卡片、回车、数字快捷键、菜单和预览，`copyOnly: true` 也生效。关闭全局开关后，`⇧Return` /「复制为纯文本」仍可单次指定；不要用全局 false 覆盖显式 true。

格式转换继续交给 `ClipboardReader.preparedPayload` / `write`，保留文件引用和纯图片；不从列表文本重新拼 payload，不修改旧历史的原始格式，也不新增监听器转换其他应用刚复制的内容。同步开启时，主动复制仍由 `didCopyHistory` 记录此次实际输出并进入现有队列，原记录保留；写入与同步发送不能分别使用不同的纯文本参数。

偏好不改变 `pasteAutomatically`、目标捕获、权限或焦点逻辑。关闭自动粘贴时仍按偏好复制；辅助功能未授权时仍保留手动 `⌘V` 路径。

复用 `PasteSelfTest.verifyPlainTextPreference` 验证默认值、持久化、普通 action 去格式、历史原数据保留、纯图片、显式纯文本，以及关闭后的富文本恢复。`ClipboardTests` 只验证底层格式行为，不能替代应用偏好接线。测试插入/删除临时记录后等待 `model.reload()`，再让后续用例读取列表和计数，避免残留视图状态造成假失败。

## 目标应用和焦点

沿用 `rememberExternalApplication`、`rememberPasteTarget` 与现有 NSWorkspace 通知，不再建立独立的前台应用轮询器。

- 使用 `NSWorkspace.shared.notificationCenter` 观察应用激活/失活。`lastExternalApplication` 忽略 Paste2 自身、已退出应用及非普通应用；通知到达时优先采用实际外部前台应用，避免迟到的失活通知覆盖新目标。
- 外部前台应用优先于 `NSApp.keyWindow`。非激活面板隐藏后仍可能留有旧的 key-window 引用，不能先因 `window === panel` 提前返回而丢失新目标。
- 程序坞激活或重开可能使 Paste2 已在前台且没有 key window。此时使用先前保存且仍存活的外部应用；没有可恢复目标时明确反馈，不猜测一个正在运行的应用。
- 从 Paste2 的浏览器/设置窗口唤起时保存弱引用 `targetWindow`，清空外部目标；在面板内再次唤起时保留该目标，下一次从外部应用唤起时清除旧内部窗口。

外部粘贴先检查目标仍存活和辅助功能权限，再收起面板。目标已经在前台时跳过激活；否则沿用 `NSApp.yieldActivation(to:)` 与 `target.activate(options: [])`。激活返回值不代表焦点已经到位，要有界等待前台 PID，并在发送前复查。

当前代码按 25 ms 轮询，最多 20 次，之后留 60 ms 给面板释放键盘焦点。这些是实现参数，不是故障的通用修复方案；不要靠无限等待或任意加大延迟掩盖错误目标。恢复前、等待中或最终发送前发现焦点转到第三个应用，应取消本次粘贴，不重新抢回焦点。写入后的 `changeCount` 变化、目标退出或任务取消也必须阻止旧任务发送；新使用动作和重新打开面板会取消待执行任务。

`PasteEnvironment.live` 用 `.privateState` 创建 `⌘V` 按下/抬起事件，经 `postToPid` 投递到已校验的目标 PID。保留前台校验，定向投递不能作为向后台工作窗口强行输入的理由。事件创建失败要反馈；投递函数返回不证明目标输入框已接收内容。当前虚拟键码对应标准布局的 V，其他键盘布局需要单独验收。

内部窗口不需要外部输入事件或辅助功能权限。沿用 `pasteToWindow`：校验窗口仍可见，恢复 key window，经 `NSApp.sendAction` 将 `paste:` 交给 responder chain；失败时保留手动粘贴路径。

## 失败反馈与布局

正常“仅复制”或关闭自动粘贴时，按偏好复制并收起面板。请求直接粘贴却失败时，复用 `showPasteFailure` 和 `ShelfView` 的错误条，分别说明缺少权限、目标丢失、激活失败、焦点变化或事件创建失败。不要把全部失败都归结为“在设置中开启直接粘贴”。

写入成功后才提示“已复制”。剪贴板已被新复制覆盖时不再作此保证，应说明本次自动粘贴已取消，并请用户重新选择内容。权限申请仍由用户点击设置入口触发，测试不修改 TCC、不弹出授权请求。

面板已经隐藏时，当前 `showPasteFailure` 用 `panel.orderFront(nil)` 展示已有错误条，不抢 key focus。不要为了显示失败调用会重置查询、重捕获目标并取消任务的 `showShelf()`。

显示错误条会减少卡片区域高度。沿用 `ShelfView.cards` 的 `GeometryReader` 和 `ClipCard.height`，按剩余高度扣除垂直边距并保留正常高度上限。修改提示或布局后同时检查有/无错误截图，确认卡片标题、底部来源和 footer 没有被裁切。

## 隔离回归与证据边界

复用 [PasteSelfTest.swift](../../../Sources/Paste2/PasteSelfTest.swift)，由 `SelfTest.run` 在 `--self-test` 中调用。它使用真实 store/payload 写入命名剪贴板，通过 `PasteSystemFixture` 模拟系统调用；读到外部应用对象只用于目标身份测试，不激活该应用或向它发送输入。

修改相应分支时保留这些行为检查：

| 分支 | 关键断言 |
| --- | --- |
| 目标捕获 | 首次无目标可反馈；旧 panel 引用不覆盖外部前台应用；程序坞激活保留前一应用；内部/外部目标正确切换 |
| 共用 action | 卡片 `onUse` 和回车入口可写入完整 payload 并请求投递到保存的 PID；目标已在前台时不依赖再次激活 |
| 失败分支 | 缺权限、激活失败、焦点超时、事件创建失败均可反馈，且不记录一次成功投递 |
| 竞争与取消 | 第三个应用抢焦点时停止；新剪贴板内容不被覆盖或误贴；取消及后来的仅复制动作阻止旧任务发送 |
| 偏好与内部窗口 | 仅复制、关闭自动粘贴、纯文本模式保留语义；内部窗口通过 responder 分支且不依赖 AX 权限；关闭的窗口不接收粘贴 |

等待 `use(...).value` 或 `pasteTask?.value` 完成后断言；利用可替换的 `sleep` 在等待阶段引入焦点/剪贴板变化，不靠延长测试 sleep 猜测完成时机。

运行方式复用 [构建与验收](build-and-validation.md) 的隔离构建和迁移冒烟。检查 `smoke-test.json` 中的 `pasteActions`、`systemClipboardTouched: false`、`inputEventsSent: false`，并打开 `paste-permission.png` 及正常 light/dark 截图检查。`swift test -j 8` 覆盖核心行为，不会代替应用内的 `PasteSelfTest`。

隔离回归可证明业务分支和取消保护，不能证明物理双击、全局快捷键或真实跨应用事件接收。真实粘贴仅在任务范围和系统权限允许时对专用目标验证；没有这项证据，交付中明确写“真实跨应用粘贴尚未实测”。只更新本技能时检查文档和引用即可，不重建或重启应用。
