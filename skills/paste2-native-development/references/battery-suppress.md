# 右上角电量卡片压制

Paste2 红卡上的「压制」和「20 分钟 / 30 分钟」。不是关闭钮，也不是菜单栏或剪贴板面板上一直留着的电量提示。

## 和关闭的差别

| 动作 | 结果 |
|---|---|
| 关闭（`close-battery-reminder`） | 只收起这一张卡片。下次到期检查仍会弹卡片、发通知，低于 20% 时照常朗读 |
| 压制 20 或 30 分钟 | 立刻收起卡片，并清掉这次系统通知和还没说完的语音。窗口内的自动检查都不做这三件事 |
| 其它分钟数 | 无效，卡片保持不动 |

分钟数只写在 `BatteryMonitor.suppressMinutes`。按钮标识是 `suppress-battery-reminder-20` 和 `suppress-battery-reminder-30`。卡片上不要再放「每 N 分钟提醒」或「知道了」。

检查仍是每 5 分钟一次，不为了卡准 20 分钟另开定时器。截止时间若落在两次检查之间，等到下一次检查再提醒。那一次即使正在充电、原本还要等满 30 分钟，也要提醒。

窗口内电量升回 70% 只走原来的恢复清理，不清掉还没到期的压制。已接电源但未在充电，仍然不提醒。

菜单栏图标和剪贴板面板里的电量提示不跟着压制消失。「设置 → 电量监控」的「立即检查」是用户显式动作，压制期间仍然检查并提醒。

## 记住截止时间

- 类：`UserDefaultsBatteryReminderSuppressStore`，由 `AppModel` 在创建正式 `BatteryMonitor` 时注入
- 键：`batteryReminderSuppressedUntil`（Unix 时间）
- 同一份 Paste2 重启后，未到期仍然有效
- `BatteryMonitor.stop()`（退出或停服务）不清除
- 只有关掉 `batteryMonitoringEnabled` 才调用 `clearSuppress()`
- 过期值在读取时丢掉
- 不是新的设置项，不要加偏好开关
- 测试里的 `BatteryMonitor()` 默认用 `InactiveBatteryReminderSuppressStore`，避免读到用户正在生效的压制。要验证保留，就注入同一个存储替身

入口是 `AppModel.suppressBatteryReminder(for:)`：先记下截止时间，再收起卡片、撤掉通知、停掉语音。

## 已验证和未验证

`swift test -j 8 --filter BatteryMonitorTests` 已通过，其中包括压制窗口、充电中到期仍提醒、退出后保留、关掉监控后清除。

改完按钮后没有重跑 `--self-test`，也没有重拍 `battery-reminder-light.png` / `battery-reminder-dark.png`。旧截图里没有「压制」，不能当作这张新卡片的视觉验收。
