# 历史搜索与回溯

排查时先区分数据库命中、历史面板额外保留的置顶、折叠后显示的卡片和键盘选择。四者可能不同。当前实现以源码为准。

## 查不到、顺序不对或高亮位置不对

1. 从 [AppModel.historyFilter](../../../Sources/Paste2/AppModel.swift) 核对当前分组、类型、搜索词和 `aroundID`。菜单用 `searchFor` 写入搜索框。手输 `@微信` 在来源名称和标识中查找，菜单「来自当前应用」用 [AppDelegate.showShelf](../../../Sources/Paste2/Application.swift) 捕获的目标应用生成 `@=完整BundleID`，精确匹配，避免混入同名应用或测试版。
2. 在 [HistorySearch.swift](../../../Sources/Paste2Core/HistorySearch.swift) 统一解析。空白分词，关键词同时满足。类型用 `#代码`、`#图片` 等，`#今天`、`#昨天` 以本机日历的日界为准，起点包含、终点排除。`#置顶` 看 `historyPinOrder`，`#常用` 看 `copyCount >= 2`。保留 `#6476F3` 等未知标签、`%`、`_`、引号的字面含义。用 `\@微信`、`\#今天` 搜索带操作符的原文。
3. [HistoryStore.forEachClip](../../../Sources/Paste2Core/HistoryStore.swift) 同时供列表和 [Markdown 导出](../../../Sources/Paste2Core/HistoryMarkdownExport.swift) 使用。结构化条件绑定参数，相关度函数仅在本次读取内注册，结束时移除。每个词按标题、正文或 OCR 完全匹配、开头匹配、包含、来源、近似匹配依次计分，多词累加。历史和图片先按置顶顺序，再按相关度、复制次数（仅 `#常用`）和原分组顺序排序，最后应用列表上限。普通搜索和导出都只取命中项。排查性能时区分 v9 的日期、类型、来源和常用索引与逐行关键词评分。
4. 大小写、全半角、拼音全拼和首字母共用匹配逻辑。英文单词容错限 5 至 32 个英文字母的一次增删、替换或相邻换位。用 `fwq`、`fuwuqi` 搜「服务器」，检查高亮落在中文原文。拼音转换沿用系统转换和有界内存缓存。
5. [ClipCard](../../../Sources/Paste2/Views/ClipCard.swift) 按 `refreshToken` 异步取 `searchExcerpt`。用长文本末尾、表情旁边、同词重复和更新后的图片文字检查摘要。OCR 只读已保存结果，避免搜索触发识别。高亮仅作用于摘要，复制和粘贴仍从原 payload 还原。

## 置顶、回车和重新打开

| 现象 | 核对入口与期望 |
|---|---|
| 搜索后置顶消失或重复 | 仅历史面板开启 `shelfClips(keepingHistoryPins:)`。同一数据库快照取匹配项与当前类型置顶，保留置顶一次，普通项只取命中结果。检查 `matchingPinIDs`，`nil` 表示未额外保留置顶，空集合表示没有置顶命中。 |
| 收起后搜不到第三张置顶 | [Clip.visibleShelfCards](../../../Sources/Paste2Core/Models.swift) 保留前两张和后续命中的置顶。检查折叠计数、按钮、同次打开期间清空搜索后的展开状态，以及 [ShelfView](../../../Sources/Paste2/Views/ShelfView.swift) 的卡片序号。 |
| 零命中仍有卡片，或回车用了别的内容 | `searchSummary` 分列命中数和置顶数。默认选择和 ↑↓ 走 `matchesSearch`，零命中时选择为空。显式点击和 ⌘1–⌘9 仍可用保留的可见卡片。 |
| 输入后立刻回车粘贴旧结果 | `handleKey` 先让中文输入法处理组字。`useSelected` 比较 `displayedFilter` 和当前筛选，提前执行等待中的查询，保留纯文本或只复制参数。只在最新一轮刷新发布后执行一次。换条件或隐藏面板时检查 `cancelPendingUse`。详见[异步刷新竞争](clipboard-and-state.md#异步刷新竞争)。 |
| 重开有旧词，或 ⌘↑ 丢了位置 | 隐藏面板再次显示时走 [prepareForPresentation](clipboard-and-state.md#面板重开与历史分组)，清空关键词。空框按 ⌘↑ 才通过 `restoreSearch` 恢复本次运行中记住的分组、类型、词和选择。手动滚动到偏离选中卡片的位置，核对 `ShelfLocation.scrollX`、`restoredScroll.request` 和 `ShelfScrollPosition.Anchor` 的实际横向偏移。 |

## 查看前后复制的内容

右键 → `showTimeline(around:)` 保存原列表位置，切换到无类型、无关键词的历史，以 `aroundID` 为锚点。查询按 `(lastCopied, id)` 在同一快照取前后各至多 4 项，时间相同用 ID 稳定区分。重复复制已合并的内容只能定位到最近复制时间。时间线按时间倒序显示，暂停置顶折叠和手动重排。点「返回」走 `leaveTimeline` 恢复原列表。测试首尾不足四项、相同时间、锚点删除和从搜索结果返回。

## 按改动验收

- 先按[构建与验收](build-and-validation.md)核对固定缓存及外接卷，复用原持锁入口。定向测试筛选 `--filter 'HistorySearchTests|HistoryStoreTests|HistoryExportTests|ImageTextRecognitionTests'`，确认 [HistorySearchTests](../../../Tests/Paste2CoreTests/HistorySearchTests.swift) 等实际执行。
- 交互改动运行隔离应用自测。查看 [SelfTest](../../../Sources/Paste2/SelfTest.swift) 的 `verifyHistoryPins`、`verifyShelfReopening`、`verifySearchActions`，核对本次 `smoke-test.json` 的 `search`、`shelfReopening` 和 `searchRendering`。检查 `shelf-search.png`、`shelf-reopened.png`、`search-highlight.png`、`search-empty.png` 和 `search-timeline.png`。
- 进程内按键、模型重开、命名剪贴板和视图渲染各自记录结果。真实全局热键、外部应用切换、跨应用粘贴和大库耗时另据实测报告。仅维护技能时做文档与入口校验即可。
