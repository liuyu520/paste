# 电量监控与通知

用于 Paste2 的 Mac 电量检查、告警、设置和验收。以下参数描述当前实现；用户调整需求时以新要求和源码为准，不把这套阈值或提醒方式推广为其他监控功能的默认策略。

## 复用入口

| 责任 | 现有入口 |
| --- | --- |
| 系统电量与有效性判断 | [BatteryMonitor.swift](../../../Sources/Paste2Core/BatteryMonitor.swift)：`BatteryReader`、`BatteryStatus`、`BatteryReading` |
| 定时检查、启停、到期判断 | 同文件中的 `BatteryMonitor` |
| 通知权限、发送、清除与取消 | [BatteryAlerts.swift](../../../Sources/Paste2/BatteryAlerts.swift)：`BatteryAlerts`、`BatteryNotificationEnvironment` |
| 低于 20% 的中文语音 | [BatterySpeech.swift](../../../Sources/Paste2/BatterySpeech.swift)：`BatterySpeechEnvironment`；文案来自 `BatteryStatus.voiceAlertMessage` |
| 后台可见的原生提醒 | [BatteryReminderController.swift](../../../Sources/Paste2/BatteryReminderController.swift)：单个非激活浮窗，经 `AppModel.onBatteryReminder` 驱动 |
| 生命周期与面板提示 | [AppModel.swift](../../../Sources/Paste2/AppModel.swift)：`startServices`、`stopServices`、`configureBatteryMonitoring`、`notify` |
| 唤醒与前台通知展示 | [Application.swift](../../../Sources/Paste2/Application.swift)：`systemDidWake`、通知中心 delegate、菜单状态 |
| 持久化与设置页 | [Preferences.swift](../../../Sources/Paste2/Preferences.swift)、[BatterySettingsView.swift](../../../Sources/Paste2/Views/BatterySettingsView.swift) |
| 核心测试与应用接线 | [BatteryMonitorTests.swift](../../../Tests/Paste2CoreTests/BatteryMonitorTests.swift)、[BatterySelfTest.swift](../../../Sources/Paste2/BatterySelfTest.swift) |

电量无需新数据库、第三方依赖或另一个 `AppModel`。设置视图观察共享监控对象，菜单从同一对象读取状态；不要各自查询 IOKit 或创建定时器。复用现有生命周期不等于将电量检查挂到剪贴板的高频轮询或暂停状态上。

## 当前行为与边界

- `batteryMonitoringEnabled` 默认开启。启动或重新开启时立即检查，之后由 `BatteryMonitor.interval` 每 300 秒检查；阈值来自 `BatteryStatus.alertThreshold`，严格小于 70% 才告警。
- 提醒频率挂在同一次检查上，不另开定时器。电量高于 `BatteryStatus.relaxedThreshold`（50）时每两个检查周期提醒一次，也就是 600 秒；等于 50% 或更低时每个检查周期都提醒。掉到 50% 及以下，或掉进语音档，下一次检查立即提醒，不等完 10 分钟。升回较高档不额外响，从上次提醒起按新档位计时。
- 正在充电时 `reminderInterval` 固定为 `BatteryStatus.chargingReminderInterval`（1800 秒，六个检查周期），覆盖 5/10 分钟档，也覆盖“掉进更严档立刻提醒”。拔掉电源后按电池档从上次提醒接着算。已接电源但未在充电（`isOnACPower && !isCharging`）仍然不提醒，并走恢复路径立刻清掉旧卡片。
- 语音是同一次提醒的附加动作，不是第二个定时器。`BatteryStatus.voiceAlertThreshold` 为 20，严格小于才朗读；等于 20% 仍显示原有卡片和通知，但不朗读。充电中低于 20% 的朗读跟着 30 分钟提醒走。升回 20% 及以上、但还没到下一档提醒点时，只停掉未说完的语音，不重新弹卡片。
- `BatteryStatus.shouldAlert` 要求低电量，且要么在用电池，要么正在充电。`BatteryReading.lowBattery` 以它为准；卡片、系统通知、语音、设置页图标和菜单栏提示都从同一读数继承这一门控。未接电源的文案是“请及时连接电源”；充电中改为“正在充电”。
- `BatteryReader` 使用 IOKit 的电源快照、列表和描述，只选择存在的内置电池，排除 UPS 和外设。容量按当前值 / 最大值换算百分比，避免假定所有来源的最大容量都是 100。
- `.noBattery` 与 `.unavailable` 分别表示没有内置电池和暂时读不到有效数据；不能用 0% 代替。真正读到的 0% 是有效低电量。无效容量、缺失必需字段和离线电源不触发低电量通知。
- `start()` 幂等，偏好中无关字段变化不重置检查周期或立即重复提醒。`stop()` 取消定时器；回调弱引用监控对象，避免 RunLoop 长期持有已不用的服务。
- 复用 `AppDelegate.systemDidWake` 调用 `checkIfDue()`：只补做已到期的一次检查，合并休眠期间错过的周期，并从本次检查重新安排下一次。不主动唤醒电脑，也不增加第二个唤醒观察者。
- 暂停剪贴板记录不停止电量监控；关闭电量开关或应用退出时通过现有服务停止流程清理监控和告警。
- 「立即检查电量」调用同一个 `BatteryMonitor.checkNow()`，复用读数、`onCheck` 和下一周期安排；关闭监控时不检查，不新建定时器。菜单栏图标和面板中的 `BatteryWarningView` 观察这个共享监控对象，低电量提示不受短暂 toast 消失或覆盖影响。

## 通知不能只依赖面板提示

`AppModel.notify` 的提示在面板收起时不够明显。低电量时同时复用面板提示和 `BatteryAlerts` 的系统通知，设置页与菜单提供可查看的状态。`onCheck` 的正常、无电池和读取失败结果也应传给 `BatteryAlerts.update`，以清除过时通知；不能只转发低电量分支。

后台可见性使用 `BatteryReminderController` 的同一个非激活浮窗，只显示电量，不打开剪贴板内容。它由 `AppModel.updateBatteryAlerts` 分发已有检查结果，无独立定时器。关闭钮只收起这一次。压制的时长、和关闭的差别、重启保留和关开关清除见 [电量卡片压制](battery-suppress.md)。恢复、无有效读数、关闭监控和退出统一传入空告警并收起。窗口不能成为 key/main，不调用激活或抢焦点的窗口入口；测试替换展示/隐藏边界，不实际弹出浮窗。

右上角常驻卡片的交互参考本机 cmux 的 `TimerFinishedBannerPresenter` / `TimerFinishedBannerView`，在 Paste2 原有 controller 中实现，不依赖另一个仓库的运行环境。卡片使用 `.statusBar` 层，按 `NSScreen.main` 的可用区域定位，避免跟随指针换屏；屏幕参数变化只重新定位，不重新提醒或恢复已收起的卡片。电量只有一个当前告警，重复检查复用一个窗口，不照搬多定时器的堆叠队列。

先设置 `isFloatingPanel = true`，再设置 `.statusBar` 层级；本机 macOS 15 上反过来会把层级重置为 `.floating`。验收检查最终 `panel.level` 和实际窗口层，不仅看赋值语句是否存在。

该卡片由 controller 计算高度并定位，需明确设置 hosting view 的 frame 和 `sizingOptions = []`，并让视图最小高度与窗口一致。否则 `NSHostingView` 后续异步调整窗口高度，会让已经定位的上边缘离开预期位置；定位验收应等待布局完成，并覆盖屏幕参数变化。

缩小卡片只改 `BatteryReminderView` 的内边距、行距、图标和 `minimumHeight`，高度仍取 `max(minimumHeight, fittingSize)`。`minimumHeight` 是下限，不要把它抬高来填空白。宽度以 `alertMessage` 保持一行为准；正文换行会把省下的高度加回去。卡片不要再放「每 N 分钟提醒」或「知道了」；分钟数只留在设置页，并继续读同一组间隔常量。

未到提醒点的 `onSample` 只停掉不该继续的语音，不调用 `onBatteryReminder`。否则用户点过关闭之后，充电等待期间每 5 分钟采样都会把卡片重新弹出。压制窗口内的检查也走 `onSample`，不重新弹出。因此卡片文案可以在下一次 `onCheck` 之前保持上一档，这是既有契约，不要为了刷新间隔说明另加一条展示路径。

`inspect-app.swift` 里 360×112 的 status 窗口只是探针夹具，用来和菜单栏小图标区分（内容窗口宽度至少 80），不是卡片的规定尺寸。直接跑未封装的 Debug 二进制时，`NSApp.applicationIconImage` 可能是通用图标；这不说明布局错了。看本次 `battery-reminder-light.png` 的像素尺寸，以及正文是否仍为一行。

- 每次发送前查询系统授权；仅在 `.notDetermined` 时请求权限。拒绝授权后保留应用内提示与设置中的说明，后续周期不反复请求。发送失败显示原因，下一次低电量检查重试。
- 使用固定的低电量通知标识，只清除本功能的待发和已送达通知。恢复到阈值及以上、关闭监控或失去有效读数时清除旧告警，避免通知中心积累旧电量。
- 授权与系统投递都是异步的。保留当前任务取消、generation 校验及前一任务完成后的串行交接，防止关闭后批准权限仍补发旧告警。投递已在进行时，取消后的清理也要等投递结束，不能只在请求取消的瞬间清一次。
- 正式启动将通知中心 delegate 指向共享 `BatteryAlerts`，让应用在前台时也能展示通知。不要仅验证后台发送入口而遗漏此前台接线。
- `BatteryNotificationEnvironment.settings` 同时读取授权、横幅开关和样式；授权成功不代表横幅已开启。`lastSubmittedAt` 只记录提交成功，取消或失败不更新，不把它标为“已显示提醒”。
- 系统通知声音沿用通知中心设置；现有 `soundEnabled` 是“复制成功时播放提示音”的偏好，不能直接当作电量告警开关，也不能当作低于 20% 的语音开关。
- 语音由 `AppModel.updateBatteryAlerts` 同步分发，不放进 `BatteryAlerts` 的异步授权流程。通知权限未决、被拒绝或发送失败时，右上角卡片和语音仍然发生。朗读文案复用 `alertMessage` 的句式，只把阈值换成 20%；充电中同样说明正在充电。已接电源但未在充电时读数不产生 `lowBattery`，语音与卡片一并静默。优先 `zh-CN` 语音；合成器在第一次需要朗读时才创建。
- 关闭监控、退出、恢复到 20% 及以上、无电池或读数无效时调用 `stop()`，打断还没说完的句子。收起右上角卡片只结束这一次卡片，不提前触发下一句，也不取消已经开始的朗读；下一句仍等到下一次低电量检查。立即检查若仍低于 20%，会停掉上一句并朗读新结果。

实际运行看不到提醒时，先交叉核对电量、偏好、运行副本和本应用的系统日志。曾出现 `usernoted` 记录成功发送并准备显示横幅，随后 `NotificationCenter` 记录 `muted by DND suppression: delay` 的情况；前一条日志并不证明横幅实际可见。此时由同一告警入口驱动电量浮窗，保留菜单栏和面板的持续提示，不重复创建定时器或把问题归因于缺少权限。日志中的系统抑制也不能直接等同于用户手动开启专注模式。

## 隔离测试与证据

浮窗回归检查单个窗口复用、右上角定位、负坐标显示器、显示器变化不重复提醒、收起后下次检查再提醒、关闭/恢复后的清理，以及拒绝通知授权时仍有可见提醒路径。检查 `battery-reminder-light.png`、`battery-reminder-dark.png`；正式运行的窗口可见性探针与这些隐藏窗口渲染属于不同证据。卡片层级高于普通 floating 面板，探针需识别 status 层内容窗口，同时按尺寸排除菜单栏图标。

`AppModel` 的正式默认参数会读取真实电池并使用 `.live` 通知和语音环境。所有测试中单独创建的 `AppModel` 都要显式隔离电量、通知和语音，包括与电量无关的截图、OCR、云同步测试；仅设置 `networkDiscovery: false` 或 `automaticCloudSync: false` 不足以隔离通知或语音。

通常注入 `batteryMonitor: BatteryMonitor(read: { .noBattery })`、`notificationEnvironment: .isolated` 和 `speechEnvironment: .isolated`。验证低电量行为时注入可变读数、时间和记录请求的通知环境；验证语音时记录 `speak` / `stop`，不调用 `AVSpeechSynthesizer`。`AppDelegate(testMode: true)` 只负责它自己创建的模型，不会自动隔离其他测试模型。

```sh
swift test -j 8 --filter BatteryMonitorTests
```

核心测试覆盖阈值边界、容量换算、充电中 1800 秒提醒（五个检查周期只采样、第六次才投递）、已接电源但未充电静默、无电池、无效数据、重复启动、300 秒检查、高于 50% 的 600 秒提醒、跨档立即提醒、唤醒合并、停止，以及压制窗口、充电中到期仍提醒、退出保留和关掉监控后清除。另外用缩短周期驱动真实 RunLoop 定时器。不能只断言 `interval == 300` 就认定定时行为已验证。压制按钮改完后还没有重拍右上角卡片截图，旧的 `battery-reminder-*.png` 不能证明新卡片。

应用冒烟复用 `--self-test` 中的 `BatterySelfTest`，验证共享提示入口、偏好持久化、剪贴板暂停独立性、无关偏好变化、通知授权、失败重试、迟到授权和投递取消。等待任务完成并确认进程正常退出；不请求真实通知权限、不发送真实通知、不修改系统剪贴板。构建与迁移冒烟命令沿用 [构建与验收](build-and-validation.md)。

检查本次 `smoke-test.json` 的 `batteryMonitoring`、`batteryRendering`，打开 `settings-battery-light.png`、`settings-battery-dark.png`、`settings-battery-denied.png` 和 `shelf-battery-light.png` / `shelf-battery-dark.png`。确认电量、开关、检查/提交时间、授权说明及持续提示可见；正式设置页位于「电量监控」标签，控件标识为 `battery-monitoring-enabled`、`battery-check-now`，面板提示为 `battery-warning`。只读 AX 探针要求对应页面已打开，找不到隐藏标签页中的控件不能说明功能缺失。

报告时区分模拟时间、缩短周期的真实定时器、真实 IOKit 读数、完整 5 分钟等待以及 macOS 实际横幅。前几项不能替代后两项；真实电量读取成功也不能证明系统通知已获授权或已展示。只有任务要求实机通知验收时才继续相应验证，不为补齐测试记录触发系统权限弹窗。

本机更新仍用 [本机安装与更新](local-install.md) 的流程；首次正式运行可能因电量低于阈值而请求通知权限，隔离冒烟不能预先替用户授予该权限。只更新本技能时不构建、安装或重启应用。
