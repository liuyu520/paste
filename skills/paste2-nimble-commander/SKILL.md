---
name: paste2-nimble-commander
description: "在 Paste2 中用 Nimble Commander 打开本地文件夹。用于「打开文件夹」、把访达改为 Nimble Commander、文件或路径所在目录、⇧⌘O、卡片右键、预览、文件菜单、菜单栏，以及 iCloud 同步目录按钮；也用于同 bundle id 的隐藏拖放副本选错应用。不用于系统选文件夹对话框、双击或回车粘贴、内置浏览器。"
---

# 用 Nimble Commander 打开文件夹

Paste2 里凡是打开本地文件夹，都走这一处。不要新增第二条启动路径，也不要在找不到应用时改回访达。源码变化后以当前代码为准。

## 先复用的入口

| 做什么 | 用哪里 |
| --- | --- |
| 判断路径、去重、上限 | [FolderLocations.swift](../../Sources/Paste2Core/FolderLocations.swift)：`FolderLocations.resolve`、`canOffer`、`preferredApplication` |
| 启动应用 | [NimbleCommander.swift](../../Sources/Paste2/NimbleCommander.swift)：`NimbleCommander.open`、`applicationURL` |
| 历史记录 | [AppModel.swift](../../Sources/Paste2/AppModel.swift)：`openInNimbleCommander`。先读原始 payload，不用列表里可能被截断的文本 |
| 快捷键和菜单 | [Application.swift](../../Sources/Paste2/Application.swift)：面板 `⇧⌘O`、文件菜单、菜单栏、`validateMenuItem` |
| 卡片和预览 | [ClipCard.swift](../../Sources/Paste2/Views/ClipCard.swift) 右键；[DetailViews.swift](../../Sources/Paste2/Views/DetailViews.swift) 的 `PreviewView`（悬浮预览共用） |
| iCloud 目录 | [ICloudSyncSettingsView.swift](../../Sources/Paste2/Views/ICloudSyncSettingsView.swift) 对已选目录调用同一解析和启动 |
| 行为测试 | [FolderLocationTests.swift](../../Tests/Paste2CoreTests/FolderLocationTests.swift) |

按钮文案用 `NimbleCommander.actionTitle`（「在 Nimble Commander 中打开」）。新增入口只调用上述函数，不要各自拼 `open` 命令或 `NSWorkspace.open`。

## 打开哪一个目录

- 文件夹打开自身。文件打开它所在的目录。
- 记录里已有文件引用时，只认 `ClipboardReader.fileURLs`，忽略列表文本。原文件已删除时，父目录还在就打开父目录。
- 普通文本和代码必须整段都是路径（`/`、`~` 或 `file:`，可带一层引号）。有一行不存在就整段放弃，不要打开缺失路径的父目录，也不要从一段话里抽出路径。
- 图片、颜色、链接不提供这个入口。没有文件引用、正文只是「PDF」的文件记录也不提供。
- 同一目录只打开一次，按解析符号链接后的路径去重。符号链接目录打开链接本身，不改成目标路径。
- 不同目录超过 `FolderLocations.maximumCount`（8）时整批拒绝，不要只打开前面几个。
- 拒绝 `http` / `https`，以及带非本机 host 的 `file://`。

## 启动哪一个应用

Bundle id 是 `info.filesmanager.Files`。本机可以同时存在正式应用和隐藏的拖放残留，而且 `urlForApplication(withBundleIdentifier:)` 会先返回残留。

1. 优先 `/Applications/Nimble Commander.app`，且其 bundle id 必须匹配。
2. 否则用 `FolderLocations.preferredApplication`：先选可见的 `Nimble Commander.app`，再选其他非点开头的候选；只有隐藏副本时才用它。
3. 都没有时提示 `NimbleCommander.missingAppMessage`。不要调用 `activateFileViewerSelecting`，不要 `open` 目录，不要回退访达。

## 不要改掉的行为

- 双击和回车仍走 `onUse`，只复制或粘贴。
- `⌘O` 仍打开内置浏览器。面板里只有 `⇧⌘O` 打开文件夹；按住 Option 或 Control 时不拦截。
- 「选择文件夹…」和添加排除应用仍用 `NSOpenPanel`。这个技能不替换系统选择对话框。
- 设置里「暂存选中卡片」已禁止占用带 Command 的 `O`。不要把 `⇧⌘O` 让给临时区快捷键。

## 验收

改解析或选应用规则时，在仓库根目录运行：

```sh
xcrun swift test -j 8 --arch arm64 --filter FolderLocation
```

测试使用临时目录，不启动 Nimble Commander，也不写用户剪贴板。测试通过不等于界面已经打开文件夹，也不等于 `/Applications/Paste2.app` 已更新。只有用户要求安装或重启时才走主开发技能里的 `make install`。外接盘构建继续按该技能的预检，不在这里另选缓存。
