---
name: paste2-native-gesture-verification
description: "在 Paste2 自测里验证面板的原生点击与悬浮手势，全程不移动用户鼠标、不向前台应用发送输入。用于新增或修改分组标签、卡片的 onTapGesture、Button、onHover 后需要证据；排查“自测点不到卡片”“标签悬浮不切换”；用进程内辅助功能树定位 SwiftUI 控件。不用于跨应用粘贴、全局热键和物理鼠标验收。"
---

# 原生点击与悬浮手势的自测

Paste2 的卡片、分组标签和工具栏图标是 SwiftUI 手势。默认自测不能动用户的光标，也不能点真实面板，所以点击用进程内合成事件驱动，悬浮用窗口服务器自己的跟踪事件驱动。下面是 macOS 15.6.1、Swift 6.2.4 上实测得到的结果；系统或 SwiftUI 升级后先复测再沿用。业务规则本身见 [paste2-native-development](../paste2-native-development/SKILL.md) 的剪贴板与状态参考。

## 先记住这几条

| 实测事实 | 对自测的影响 |
| --- | --- |
| 合成的 `leftMouseDown` / `leftMouseUp` 经 `window.sendEvent` 能触发 SwiftUI 的 `onTapGesture` 和 `Button`，窗口不是 key 也可以 | 点击类手势可以在进程内验证 |
| `onTapGesture` 在屏幕外的窗口里不触发，`Button` 仍然触发 | 承载卡片点击检查的窗口必须在屏幕上 |
| 真实面板是非激活 `NSPanel`：收到点击后 `isKeyWindow` 变为 true | 会抢走用户当前应用的键盘焦点，不能拿它做点击检查 |
| 在这类面板上，合成点击触发 `Button` 不可靠（一次探测 3 次均未触发；应用面板首击被吞、之后才生效） | 同上 |
| 无边框 `NSWindow` 调用 `makeKeyAndOrderFront` 后 `isKeyWindow` 仍为 false | 它是安全载体 |
| `alphaValue = 0.01` 不影响手势和按钮 | 窗口实际不可见 |
| `ignoresMouseEvents = true` 时真实点击穿透，合成 `sendEvent` 仍然有效 | 默认检查不干扰用户 |
| SwiftUI 的 `onHover` 不响应合成的 `mouseMoved`，也不响应 `enterExitEvent`（直接调用或 `sendEvent`、trackingNumber 0–3 都试过） | 悬浮接线无法用合成事件验证 |
| 已在屏外完成布局的窗口被移到静止光标下会产生真实的悬浮进入事件，移走会产生离开；复杂 ShelfView 若首次直接出现在光标下，SwiftUI 可能尚未安装跟踪区而不触发 | 悬浮检查先屏外布局测量，再移动同一个窗口，让目标控件“进入”光标 |
| 进程内读取辅助功能树，默认只有 `AXWindow` 和一个空的 `AXGroup`；给应用设置 `AXEnhancedUserInterface` 后才暴露滚动区、搜索框等，但滚动区里的标签和卡片、以及 SwiftUI 工具栏按钮始终不暴露（看到的零尺寸/细条 `AXButton` 是滚动区内部控件） | 控件坐标由滚动区边框加固定布局推导，不能按标签或按钮标识查找 |
| 标签行位置随窗口宽度变化，窄窗口会被内容撑大（曾测名义 600 被撑到 871，标签行 `minX` 从 160 变成 130）；当前悬浮检查用宽 1000 的窗口，尺寸变化只发生在屏外布局阶段 | 每次先量再点，不写死像素 |
| 同一视图上单击与双击手势并存时，单击被推迟到双击判定之后（实测约 355ms，系统双击间隔 0.5s） | 要单击立即生效，就不要在这个视图上挂双击手势 |
| 绑定到 `@Published` 的 `TextField` 获得焦点时会回写相同的值 | `didSet` 里先判断值是否真的变了 |

## 复用现有入口

都在 [SelfTest.swift](../../Sources/Paste2/SelfTest.swift) 里，是 `enum SelfTest` 的私有静态方法，在同文件新增检查时直接调用。

| 入口 | 用途 |
| --- | --- |
| `shelfWindow(model:width:)` | 创建承载 `ShelfView` 的窗口：无边框、不可成为 key、1% 不透明度、点击穿透，`canJoinAllSpaces` 与 `fullScreenAuxiliary` 保证出现在当前 Space |
| `scrollAreas(in:)` | 返回标签行和卡片区在窗口坐标下的矩形，取自辅助功能树里的两个滚动区 |
| `historyTabCenter(in:)` | “历史”标签中心，即 `tabs.minX + 38`；用于真实悬浮接线检查 |
| `imagesTabCenter(in:)` | “图片”标签中心，即 `tabs.minX + 115`（偏移 100–130 多次命中）；它只保留点击检查 |
| `copyCurrentDateCenter(in:)` / `returnToStartCenter(in:)` | SwiftUI 按钮不进进程内辅助功能树；用已测标签滚动区右边距、固定间距和按钮宽度推导中心 |
| `click(_:in:count:)` | 在窗口坐标处投递一次按下和抬起 |
| `collect(in:role:)` | 按角色收集辅助功能节点 |
| `verifyHoverAndSingleClick(delegate:)` | 模型层：`hoverCollection` 只允许历史/临时、拒绝图片/收藏/收藏夹，覆盖 100ms、提前离开和当前分组；`hoverScrollToStart` 的触发与取消；`useOnSingleClick` 的等待、双击、取消、换卡片 |
| `verifyShelfGestures(delegate:)` | 默认自测里的点击检查，报告项 `singleClickUse` |
| `verifyTabHoverTracking(delegate:)` | 需手动开启的悬浮接线检查，报告项 `tabHoverTracking` |

业务入口在 [AppModel.swift](../../Sources/Paste2/AppModel.swift)：`hoverCollection(_:)`、`hoverScrollToStart(_:)`、`usesOnSingleClick(_:)`、`useOnSingleClick(_:)`、`cancelSingleClickUse()`。

## 新增一个点击检查

1. 准备数据：`await model.reload()`。把 `model.onUse` 换成只记录 ID 的闭包，避免点击走到真实粘贴；在 `defer` 里恢复。
2. `let window = shelfWindow(model: model, width: 1300)`，然后临时打开辅助功能树，再 `orderFrontRegardless()`，等约 600ms 让布局完成：

   ```swift
   let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
   let previous = (NSApp.accessibilityAttributeValue(attribute) as? NSNumber)?.boolValue ?? false
   NSApp.accessibilitySetValue(true, forAttribute: attribute)
   defer { NSApp.accessibilitySetValue(previous, forAttribute: attribute) }
   ```

3. `let (tabs, cards) = try scrollAreas(in: window)`，再算目标点。卡片横坐标是 `cards.minX + ShelfCardLayout.padding + index * (ClipCard.width + ShelfCardLayout.spacing) + ClipCard.width / 2`，纵坐标取 `cards.midY`。
4. `click(point, in: window, count: 1)`。同一次检查里对同一个 `Button` 只点一下；连续多次点击的命中情况没有验证过。
5. 用能观察到的结果断言（`model.selectedID`、`model.collection`、记录器），失败信息带上点击坐标和实际状态。
6. `defer` 里依次 `window.orderOut(nil)`、恢复标志和 `onUse`、`model.cancelSingleClickUse()`。

卡片有延迟动作时等待要留余量，例如 `AppModel.singleClickDelay + .milliseconds(200)`。普通卡片同时挂着双击手势，它的单击要等双击间隔过去才生效。

## 验证悬浮接线

默认自测只验证模型层的 100ms 逻辑，因为 `onHover` 只认窗口服务器的跟踪事件。要证明“鼠标停在历史标签上 → 触发切换”和“鼠标停在回到最左边图标上 → 选中首张卡片”这两条接线真的通，对手头的隔离副本这样运行：

```sh
PASTE2_HOVER_TRACKING=1 PASTE2_ARTIFACTS="$validation_dir/artifacts" \
  "$validation_dir/Paste2.app/Contents/MacOS/Paste2" --self-test
```

检查过程：先在屏幕外布局并量出控件位置，再把同一个窗口移动到静止光标下，使“历史”标签跨过光标；移出后再把“回到最左边”按钮对准光标移入。报告里 `tabHoverTracking` 应为 `the window server's own enter events under a resting cursor switched from favorites to history and returned the selection to the first card`。

开启后的代价和前提：

- 这个窗口必须接收真实事件，所以关闭了点击穿透；它所在的区域在每次约半秒内会吞掉用户的真实点击。因此不放进默认的 `scripts/test.sh`。
- 需要光标在屏幕上，并且没有按住鼠标键；按住时检查直接报错。光标在半秒内移动会重试，最多 3 次，仍移动则报错。
- 光标要在菜单栏以下的桌面区域里，并且离屏幕上沿至少约 40pt。标签和工具栏按钮位于窗口顶部，而 macOS 不让窗口顶边越过菜单栏下沿，所以光标在菜单栏上或贴着屏幕顶端时，控件放不到光标下面。这时报的是 `the history tab could not be placed under the cursor` 或 `the return-to-start button could not be placed under the cursor`，属于放置限制而不是悬浮失效：把光标往下挪一点再跑。实测光标在屏幕左沿（x 为 0）时可以正常触发。
- 光标本身不会被移动。全程没有 `CGEvent`、`CGWarpMouseCursorPosition`，也不向其他应用投递事件。

这一项只证明“进入事件 → 100ms 后触发”。下面几种情形没有自动验证，因为它们需要真实的鼠标移动或按键，只能手动确认：

- 光标快速划过历史/临时标签或回到最左边图标时不触发。
- 图片、收藏和收藏夹标签即使停留也不因悬浮切换，仍只响应点击。
- 拖动卡片经过历史/临时标签或回到最左边图标时不触发。
- 历史卡片的系统鼠标拖动换位。合成点击和 `NSItemProvider` 自测都不经过 `.onDrag` 的系统拖放会话；预览出现也不等于松手换了位置。规则和未验证边界见 [历史排序](../paste2-native-development/references/history-ordering.md)。
- 面板打开时鼠标恰好停在控件上且没有移动，不算悬浮。

## 归因既有失败

默认自测里有两处已知的间歇失败，遇到时先判断是不是它们，再怀疑自己的改动：

- 电量检查 `silent system delivery or expired toast hid the persistent battery warning`。它固定等 3.1 秒等 toast 过期，余量只有约 100ms。
- 曾经的 `reopening from images did not restore history`。原因已查明并修复，是搜索框同值回写触发了重载；再次出现而 `query` 为空时，查有没有新的同值写入路径。

要确认一次失败是不是自己引入的，在独立 worktree 里构建改动前的提交来对照，不要用 `git stash`：

```sh
git worktree add --detach "$validation_dir/base" <改动前的提交>
(cd "$validation_dir/base" && bash scripts/build-app.sh debug "$validation_dir/base-out")
PASTE2_ARTIFACTS="$validation_dir/base-out/artifacts" \
  "$validation_dir/base-out/Paste2.app/Contents/MacOS/Paste2" --self-test
git worktree remove --force "$validation_dir/base"
```

对照前先看 `git log` 和 `git status`：本机有外部进程会周期性地把工作区改动自动提交，改动可能已经在分支上了，这时 `stash` 只会带走剩下的部分，容易误判成改动丢失。保留首次失败的日志，写明复跑条件；不靠连续重跑、放宽断言或加长固定等待来代替定位。

## 报告怎么写

- `singleClickUse`：证明真实视图在进程内合成点击下的行为，不等于物理鼠标验收，也不证明内容已被外部应用接收。
- `tabHover`：只说明模型层逻辑，包括历史/临时白名单、其他分组拒绝以及回到最左边的延迟/取消。拖动保护和“面板出现时静止光标”保护没有被触发过，报告里如实写着 `not exercised`。
- `tabHoverTracking`：默认是 `not run`，只有带环境变量运行才是真实进入事件的证据。
- 没有带 `PASTE2_HOVER_TRACKING=1` 跑过，就不要写悬浮接线已验证；上述手动情形没有确认过，就单列出来。
