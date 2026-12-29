# iCloud Drive 同步与双通道去重

用于维护文件夹同步、设置开关、缺失下载恢复，以及 iCloud 与 LAN 同时开启时的重复计数或删除后重现。只更新技能时不启动同步、选择真实云文件夹或上传用户历史。

## 当前产品边界

「设置 → 通用 → iCloud 同步」使用用户选定的 **iCloud Drive 文件夹**，当前没有 CloudKit 容器集成。复用现有 ad-hoc 打包流程；若新需求明确指定 CloudKit，再核对当时的容器、签名与授权条件，不只换开关文案或假设过去的证书状态仍适用。

同步默认关闭；首次开启会让用户选择文件夹，取消选择不打开同步。通常两台 Mac 使用同一 Apple 账户、开启 iCloud Drive，并选择同一个私人文件夹。当前只发送开启该同步范围后采集、且发送端仍保留的内容；不自动回填旧历史或迁移完整数据库。导入只加入历史，不改变当前剪贴板；改名、置顶、收藏、分组、设置和删除操作不跨设备传播。

「同步文件已更新」与 `lastSync` 表示本机文件交换完成，不能表述成 Apple 云端上传确认或另一台 Mac 已接收。真实上传/下载由 iCloud Drive 调度。当前自动化覆盖普通临时文件夹中的交换，不证明真实账户、文件选择权限或跨机传输成功。

## 复用入口

| 环节 | 位置与职责 |
| --- | --- |
| 偏好与文件夹 | [Preferences.swift](../../../Sources/Paste2/Preferences.swift)：`iCloudSyncEnabled`、`iCloudFolderBookmark`、`iCloudSyncScope`、`iCloudDirectory`、`selectICloudDirectory` |
| 设置界面 | [ICloudSyncSettingsView.swift](../../../Sources/Paste2/Views/ICloudSyncSettingsView.swift)：选择文件夹、状态、错误和手动同步 |
| 采集接线 | [AppModel.swift](../../../Sources/Paste2/AppModel.swift)：`configureSync`、`enqueueCapture`、`didCopyHistory`、服务启停与暂停 |
| 同步调度 | [ICloudDriveSyncService.swift](../../../Sources/Paste2Core/ICloudDriveSyncService.swift)：`configure`、`synchronize`、generation、取消和 `onImport` |
| 文件协议 | [ICloudDriveFiles.swift](../../../Sources/Paste2Core/ICloudDriveFiles.swift)：索引、不可变记录、协调读写和下载等待 |
| 共享校验 | [LANSyncProtocol.swift](../../../Sources/Paste2Core/LANSyncProtocol.swift)：`LANSyncRecord.canTransfer`、`LANSyncBatch.validatedDrafts` |
| 存储与去重 | [HistoryStore.swift](../../../Sources/Paste2Core/HistoryStore.swift)：`capture`、`syncBatch`、`importSyncBatch` 和共享收据 |

`iCloudSyncScope` 是本机队列/游标的范围，切换文件夹时更新；两台设备不需要这个值相同。它不同于 LAN 必须一致的同步码。书签也是每台 Mac 各自保存，不把一台机器的本地路径或书签复制成另一台的设置。访问失败通过服务状态提示重新选择，测试不自动改用真实 iCloud 目录。

普通复制、历史主动复制和标注完成都沿用同一采集队列。`HistoryStore.capture` 在一次事务中写入历史与去重后的多个组：LAN 用 `syncGroupID`，云端用 `additionalSyncGroupIDs`；不能为每个通道再次调用完整采集、增加复制次数。仅开启云同步时，`didCopyHistory` 也必须入队，不能仍以 LAN 是否开启作为总开关。导入不写 outbox，防止回传。

## 文件布局与下载顺序

应用只管理所选文件夹下的 `Paste2Sync-v1/<设备 UUID>/`：

- `index.p2index` 保存协议版本、设备身份、递增游标与当前记录序号。
- `<序号>.p2clip` 保存单条原始记录。同一序号不可变，避免每轮重复上传图片。

先写记录，再原子更新索引，最后只清理本设备索引不再引用的旧记录；不得删除其他设备或所选文件夹中的无关内容。索引游标不倒退。即使本机按此顺序写入，iCloud 仍可能先送达索引：接收方遇到缺少或未下载的记录应等待，不能把游标直接推进到索引末尾。已读到的连续前缀可提交，之后继续分页。

索引身份、版本、递增序号、字节数、格式和时间先校验，之后才调用共享 `importSyncBatch`。保留普通文件检查、帧大小限制与路径检查，不跟随同步子目录中的符号链接把读写重定向到别处。限值以源码常量为准，不因文件来自自己的云盘而跳过解析校验。

文件 I/O 在 actor/操作队列中通过 `NSFileCoordinator` 和 `NSFileAccessIntent` 协调，保持原子写入，避免占用 UI 主线程等待下载。取消复用 `CloudFileAccess` 与服务 generation，在协调访问器写入前和异步恢复后检查；成功取得的 security-scoped access 与释放配对。

已遇到两类实现问题：目录已存在时不能再次无条件 `createDirectory(..., withIntermediateDirectories: false)`；同时应确认已有项真的是目录。路径检查比较规范化后的 `.path`，不要仅因 `URL` 的目录标记或尾斜杠差异，把合法路径误报为符号链接。修改这些逻辑保留现有目录、路径重定向和取消测试。

## 共享收据与隐私

`v4-shared-sync-receipts` 新增 `syncReceipts`，以 **来源设备 ID + payload 指纹 + 原始复制时间** 标识一次导入。不同通道的 outbox 序号/组可能不同，单靠分组游标或内容指纹不能防止第二条通道重复增加次数，尤其不能阻止已经删除的记录再次插入。

收据与入库、游标推进同事务提交，且独立于 clip 删除；清理历史时保留收据。后续再次真实复制同样内容会有新的复制时间，应正常到达，不能因指纹相同永久忽略。同步时间使用 `DOUBLE`，不要为了显示格式而舍入收据身份中的时间。后续 schema 修改继续新增迁移，不重写 v4 或擦除现有库。

两种同步共用保密类型过滤、来源排除与格式校验，均不传输 Finder 文件引用；这不等于识别任意普通文本中的密码。暂停记录同时暂停同步，恢复不补采暂停期间的复制。关闭开关停止后续同步，已经写出的云文件仍可能保留；清理云文件须按用户要求的范围处理，并先停止相关实例的同步，避免重新写回。

文件协议本身使用二进制 plist，不继承 LAN 传输的 AES-GCM 保障，不能宣称应用层端到端加密。能访问所选文件夹的人可以读取记录，应在产品说明中建议私人文件夹。不要把本机数据库或全部旧历史直接放入 iCloud。

## 验证与设置页

```sh
swift test -j 8 --filter ICloudDriveSyncTests
```

[ICloudDriveSyncTests.swift](../../../Tests/Paste2CoreTests/ICloudDriveSyncTests.swift) 使用临时数据库和普通临时目录，覆盖格式保留、分页、缺失下载等待、重启去重、来源排除、不安全记录、取消、路径重定向，以及双通道共享收据。涉及共用存储或校验时再运行相关 LAN/迁移回归，按 [构建与验收](build-and-validation.md) 避免重复跑未受影响的检查。

应用接线由 [SelfTest.verifyCloudSyncWiring](../../../Sources/Paste2/SelfTest.swift) 验证：偏好/书签持久化、监听与历史复制入队、暂停/停止、命名剪贴板未改变。`AppModel(networkDiscovery: false, automaticCloudSync: false)` 与 `ICloudDriveSyncService(automatic: false)` 关闭相应自动行为，测试显式等待 `synchronize()?.value`；这些参数不会把真实目录变成安全测试目录，仍须注入唯一临时目录。

检查 `smoke-test.json` 的 `settingsOptions`、`systemClipboardTouched`、`inputEventsSent`，并打开 `settings.png`、`settings-cloud.png`。窗口和测试使用共享 `SettingsView.size`；配置后的详细路径、说明放在 `DisclosureGroup`，避免把纯文本开关挤出默认可见区域，错误仍保持可见。新增云开关后同步核对 Shelf、README 和安装说明，不能继续无条件声称“仅存储在本机”。

真实运行入口的可访问性标识为 `icloud-sync-enabled`，可复用只读 `inspect-app.swift --require-control`；控件存在和可操作不表示用户已经打开同步。也不能把写文件成功、定时常量或 ARM/Rosetta 冒烟当成真实 iCloud 跨机验收。
