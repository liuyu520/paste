# 历史排序与滚动定位

用于历史卡片悬停居中、滚动抖动、能拖但不换位置、刷新后恢复旧顺序、置顶/筛选中的重排，以及移动后卡片留在可视区外。先核对当前源码；下面描述本项目已实现的行为，不把它扩展成所有列表的统一排序规则。

## 按链路定位并复用入口

| 层次 | 现有入口 | 要确认的结果 |
| --- | --- | --- |
| 拖放与插入提示 | [ClipCard.swift](../../../Sources/Paste2/Views/ClipCard.swift)：`HistoryClipDropDelegate` | 左半侧插在目标前，右半侧插在目标后；悬停只更新提示，放下才提交 |
| 状态与动作 | [AppModel.swift](../../../Sources/Paste2/AppModel.swift)：`canMoveHistoryClip`、两种 `moveHistoryClip`、`perform(selecting:)` | 拖放、右键及辅助功能共用动作；保存、刷新后选择并请求定位 |
| 持久化与查询 | [HistoryStore.swift](../../../Sources/Paste2Core/HistoryStore.swift)：`moveHistoryClip`、`clipsQuery`、`historyOrdering` | 事务提交后重新查询仍是新顺序；列表和 Markdown 导出一致 |
| 可见性 | [ShelfView.swift](../../../Sources/Paste2/Views/ShelfView.swift)：`ShelfScrollPosition`、`ShelfCardLayout` | 已选中卡片移动后也能被定位，Home / ⌘← 仍回到最左边 |

原先的 `.onDrag` 只提供记录 ID，上方收藏夹的 `.dropDestination` 只负责建立成员关系，不能据此认定列表已有排序。先区分三种失败：没有放置接收/动作；顺序没有写入或查询忽略了顺序；数据库已正确但滚动仍停在旧位置。不要只修改视图数组后就宣告修复。

## 拖放的数据与时序

- 复用 `HistoryClipDropDelegate.provider(for:)` 的两种表示：`NSString` ID 继续供收藏夹接收；`local.paste2.history-clip` 用于历史重排，并在 `Info.plist` 导出。放置过滤同时接受纯文本，是因为系统只认拖动板上已经有的类型；真正落库仍要求私有类型和 `draggedClipID`。只改成私有类型会破坏原有拖入收藏夹路径。macOS 26 需在可排序卡片上声明 `DragConfiguration(allowMove: true)`，否则预览能出现但松手不换位。拖动松手不再触发置顶卡片的单击粘贴。
- 当前只接受一条本应用记录；验证源、目标仍存在于显示列表，ID 不同，且置顶状态一致。自身、跨置顶组或无关外部文本不触发重排。现有拖动取消/移出路径只撤掉提示，不提交排序。
- 在 `performDrop` 内发起 provider 加载，回调在主线程重新核对源 ID、实际数据及捕获的 `HistoryFilter`，再调用 model。查询或分类切换通过 `scheduleReload` 清理 `draggedClipID`；加入收藏夹沿用 `assign` 并清理该状态，避免异步回调落到新的列表语境。
- 右键「向前移动 / 向后移动」和辅助功能入口沿用 `historyMoveTarget` / `moveHistoryClip`，不要另写排序算法。错误反馈继续经过 `AppModel.perform` / `report`。

## 排序与数据边界

无搜索时历史与图片分类共用本机顺序，收藏、收藏夹按复制时间排序。搜索时先看相关度等排序条件，时间回溯禁用重排，详见[历史搜索与回溯](history-search.md)。置顶组始终在普通组前，两组各自调整顺序；跨组拖放不会自动置顶、取消置顶或收藏。若用户明确要求改变这些语义，再统一修改动作、查询和测试。

- v7 迁移 `v7-history-order` 为 `clips` 增加可空 `historyOrder`，并更新历史排序索引。后续 schema 改动新增迁移，保留已发布迁移的语义。
- 历史顺序为 `historyPinOrder DESC, coalesce(historyOrder, julianday(lastCopied)) DESC, id`。`historyOrder` 的单位是 Julian day，不是 Unix 秒或数组下标；`NULL` 表示沿用实际复制时间。
- `HistoryStore.moveHistoryClip` 在同一事务内读取完整顺序，以目标 ID 为参照移动一项，再复用该组已有的排序值。置顶组复用 `historyPinOrder`；普通组对相同时间/排序值用 `Double.nextDown` 保持严格递减。不要退回依赖时间戳恰好不同的算法。
- 移动只需要 ID 和排序元数据，不读取 payload BLOB。不要根据筛选或 `LIMIT` 后的可见数组覆盖整组顺序：隐藏记录必须保留，其他记录的相对顺序不变；不存在的 ID、自身及已处于目标位置的操作返回无变化。
- 重排不修改 `lastCopied`、`firstCopied`、复制次数、原始 payload、收藏或收藏夹成员关系，也不向同步 outbox 伪造一次复制。普通记录即使被移到最前，仍按原有保留策略清理。
- 新记录按真实复制时间进入普通历史；重复采集在 `updatesOrigin` 且 `countCopy` 为真时清除 `historyOrder`，恢复普通记录的时间排序。置顶顺序仍保留；取消置顶会同时清除该记录的手动排序值。
- `clipsQuery` 在 `LIMIT` 前应用排序，并被完整 Markdown 导出复用。不要只在 UI 中排序，否则搜索、导出和数字快捷键会显示不同顺序。
- 历史分组可以把置顶收起。`Clip.visibleShelfCards` 保留前两张历史置顶、其余命中的置顶和全部普通项；收藏、图片、临时区和导出仍用完整查询。卡片栏、`⌘1`–`⌘9` 和右键移动的相邻目标都走 `AppModel.visibleClips`。方向键的 `moveSelection` 还经过 `matchesSearch`，会跳过保留但未命中的置顶。`AppModel.historyPinsCollapsed` 只记录本次打开期间的状态。`prepareForPresentation()` 在重开时收起置顶，普通刷新保留手动展开状态。旧版持久化的展开偏好已停用。标题行按钮不要插进等宽卡片栏。被收起的选中项改停在仍可见的最后一项置顶。

## 保存正确仍可能看不见

本项目曾出现数据库和选中 ID 都正确，但把已选中的末尾卡片移到最前后，窗口仍滚动在旧位置。`ScrollViewReader` 对懒加载卡片的定位曾不稳定；单次延迟调用或一个更窄的起点锚点偶尔通过，连续往返仍能复现。不要把一次通过当作这类问题已经解决，也不要由此泛化为所有 SwiftUI 列表都需替换滚动实现。

当前复用的顺序是：

1. `perform(selecting:)` 完成存储操作并等待 `reload()`；目标仍在列表时设置选择并递增 `scrollToSelectionToken`。已经选中同一 ID 时也会产生定位请求。
2. `ShelfScrollPosition.Anchor` 合并待处理的索引，在原生布局后通过所在的 `NSScrollView` 设置滚动位置。第一个卡片显示完整左侧留白，其余按中心定位并限制在文档可滚动范围内。
3. 方向选择、置顶、重排和 `scrollToStart()` 使用同一定位路径；没有相关选择变化或新请求时不反复定位，避免覆盖手动滚动。

这套计算依赖当前等宽横向卡片。卡片宽度取 `ClipCard.width`，间距及留白取 `ShelfCardLayout`；修改尺寸时同步维护这些入口。若改成变宽、换行或另一种布局，应重新设计定位和验收，不能继续套用固定索引坐标。

## 悬停居中与防抖

先区分三种动作。普通悬停只移动视口，保持 `selectedID`、回车目标、历史顺序和剪贴板内容不变。拖动经过卡片只显示插入提示。点击、方向键和 Home 仍走各自的选择逻辑。

- **进入与换卡**　`ClipCard.onContinuousHover` 立即更新描边，将记录 ID 和 `NSEvent.mouseLocation` 交给 [AppModel.swift](../../../Sources/Paste2/AppModel.swift) 的 `hoverHistoryCard`。只在历史分组、非时间回溯、筛选已生效且未按鼠标键时计时。复用 `afterHover`，卡片用 `cardHoverDelay`（500ms），标签和回到最左边保留 `hoverActivationDelay`（100ms）。同卡移动不重启计时，换卡取消旧任务，离开或视图消失只通过 `leaveHistoryCard` 取消匹配的 ID，防止迟到的退出事件取消新目标。
- **滚动目标**　到期后检查面板附属弹窗，按 ID 从当前 `visibleClips` 重新取索引。复用 `ShelfCardLayout.centerX(at:)` 和 `reveal`，首尾按可滚动范围截断，偏差小于 1pt 则跳过。当前动画为 180ms 缓出，系统开启减弱动态效果时立即定位。不要为居中改选中项、发起排序或另建滚动坐标。
- **静止连跳**　内容移动也会让别的卡片进入静止指针下。`ShelfScrollPosition.Anchor` 只监听所在滚动区的 `NSClipView` 边界变化，通过 `resetCardHover(interruptAnimation: false)` 取消待触发任务、记录屏幕坐标，保留正在执行的动画。指针从该点移开至少 4pt 才能重新计时。用屏幕坐标判断，卡片局部坐标会随滚动变化。
- **中途回弹**　直接调用 `scroll(to:)` 无法停止已提交的 AppKit 动画。用户点击、滚轮、按键、开始拖动、切换筛选、收起面板或新定位请求要优先。复用 `resetCardHover()`，在零时长 `NSAnimationContext` 中用 `viewport.animator().setBoundsOrigin(viewport.bounds.origin)` 停在当前位置，再执行新操作。动画完成后的状态更新回到主线程。
- **有描边但窗口没动**　多个面板共用模型时，核对 `model.cardScrollView` 是否指向可见面板。隐藏面板的延后布局不能抢走绑定，非当前滚动区的通知也不能取消当前悬停。验收方法见[原生手势自测](../../paste2-native-gesture-verification/SKILL.md#验证悬浮接线)。

## 验证行为与可见性

开发验证先按 [构建与验收](build-and-validation.md) 选择已预检的缓存、产物与测试目录。复用以下用例；只维护技能时不执行应用构建或重启。

| 验证 | 现有覆盖与需要保留的断言 |
| --- | --- |
| `HistoryStoreTests` | 前后移动、重开数据库、v1/v6 迁移、相同时间的连续移动、置顶边界、自身/失效 ID、筛选与 `LIMIT`、新/重复复制、原时间/payload/收藏关系及保留策略 |
| `HistoryExportTests` | 手动排序后，完整导出仍遵循与列表相同的查询顺序 |
| `SelfTest.verifyHistoryReordering` | 真实 `NSItemProvider` 解码、两侧提示、悬停/取消不写库、不匹配数据、分类切换、收藏夹字符串表示、选择及 ⌘1 路由 |
| `dropAndWait` 与 `verifyScrollToStart` | 等待实际刷新和滚动到位；对已选中的末尾卡片连续执行移到最前、移回末尾；验证手动滚动后重复 Home / ⌘← |

需要快速检查存储行为时可从仓库根目录运行 `swift test -j 8 --filter HistoryStoreTests`，再按改动范围验证导出或同步。已通过且源码未变的核心结果可复用；调整应用层后重建并运行实际候选应用的 `--self-test`，不以旧产物的报告替代。

查看本次 `smoke-test.json` 的 `historyReordering`、`historyReorderingRendering`、`scrollToStart`，并打开 `history-reordered.png`、`shelf-light.png`、`shelf-dark.png`：不仅看顺序与编号，还要看移动后的卡片是否完整出现在可视区。只检查 `selectedID` 或数据库顺序不足以证明定位正确。

这些隔离测试不写系统剪贴板、不向工作窗口发送输入；真实 provider 和原生滚动位置验收不等于系统鼠标拖拽实测。交付时区分这两种证据，并按 [本机安装与更新](local-install.md) 说明产物是否已替换实际安装副本。

鼠标拖动要单独说。卡片浮起只说明 `.onDrag` 生成了预览。macOS 26 上若没导出 `local.paste2.history-clip`、没给可排序卡片 `DragConfiguration(allowMove: true)`，松手不会调用换位。置顶卡片的单击粘贴由 `suppressHistoryClick` / `takeHistoryDragClick` 挡住，否则松手会走 `useOnSingleClick` 并把尚未完成的放置清掉。`SelfTest.verifyHistoryReordering` 在这些改动之后通过，只证明 provider 路径；没有在真实面板里用鼠标拖过同一组的两张卡片，就不能回答「彻底修复了」。跨置顶组仍然拒绝，这不是拖放坏了。
