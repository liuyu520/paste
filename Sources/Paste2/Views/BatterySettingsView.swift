import SwiftUI
import Paste2Core

struct BatterySettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var monitor: BatteryMonitor
    @ObservedObject var alerts: BatteryAlerts

    var body: some View {
        Section("Mac 电量监控") {
            Toggle("开启电量监控", isOn: $preferences.batteryMonitoringEnabled)
                .accessibilityIdentifier("battery-monitoring-enabled")
            VStack(alignment: .leading, spacing: 6) {
                Text("每 \(Int(BatteryMonitor.interval / 60)) 分钟检查一次。低于 \(BatteryStatus.alertThreshold)% 时提醒：高于 \(BatteryStatus.relaxedThreshold)% 每 \(Int(BatteryStatus.relaxedReminderInterval / 60)) 分钟一次，\(BatteryStatus.relaxedThreshold)% 及以下每 \(Int(BatteryStatus.urgentReminderInterval / 60)) 分钟一次。正在充电改为每 \(Int(BatteryStatus.chargingReminderInterval / 60)) 分钟一次；已接电源但未在充电则不提醒。")
                Text("降到 \(BatteryStatus.relaxedThreshold)% 及以下，或进入语音档，会马上提醒。唤醒时只补一次已到期的检查。暂停剪贴板记录不影响电量监控。")
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Section("当前状态") {
            Label(monitor.status, systemImage: monitor.reading?.lowBattery == nil ? "battery.100percent" : "exclamationmark.triangle.fill")
                .foregroundStyle(monitor.reading?.lowBattery == nil ? Color.primary : .orange)
                .accessibilityIdentifier("battery-status")
            VStack(alignment: .leading, spacing: 6) {
                if let date = monitor.lastCheck {
                    LabeledContent("上次检查") { Text(date, style: .time).monospacedDigit() }
                }
                if let date = alerts.lastSubmittedAt {
                    LabeledContent("最近提交通知") { Text(date, style: .time).monospacedDigit() }
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary)
            if let notice = alerts.notice {
                Label(notice, systemImage: "exclamationmark.bubble")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            Button("立即检查电量") { monitor.checkNow() }
                .disabled(!monitor.isRunning || alerts.isSending)
                .accessibilityIdentifier("battery-check-now")
        }
        Section("告警方式") {
            VStack(alignment: .leading, spacing: 6) {
                Text("低电量时在屏幕右上角显示常驻通知卡片，并发送系统通知。菜单栏和剪贴板面板也保留提示。")
                Text("低于 \(BatteryStatus.voiceAlertThreshold)% 时，同一次检查再朗读中文语音；等于 \(BatteryStatus.voiceAlertThreshold)% 不朗读。")
                Text("右上角卡片不抢焦点、不自动消失。关闭只收起这一次；压制 20 或 30 分钟内不再弹卡片、发通知或朗读，重启后未到期仍然有效。关掉本页开关会取消压制。菜单栏和剪贴板面板上的提示会一直留着。")
            }.font(.system(size: 11)).foregroundStyle(.secondary)
            DisclosureGroup("通知设置说明") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("首次告警会请求通知权限，可在系统设置 → 通知 → Paste2 中调整横幅和声音；若没有横幅，请检查专注模式中的允许应用及屏幕共享期间的通知设置。")
                    Text("持续低电量时按当前档位重复提醒，错过的次数不会补发。通知中心只保留最新一条。正在充电时卡片、通知和语音都改为每 \(Int(BatteryStatus.chargingReminderInterval / 60)) 分钟一次。关闭监控或电量恢复后停止未说完的语音，无内置电池的 Mac 不告警。")
                }.font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

struct BatteryWarningView: View {
    @ObservedObject var monitor: BatteryMonitor

    var body: some View {
        if let battery = monitor.reading?.lowBattery {
            Label(battery.alertMessage, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26).padding(.top, 8)
                .accessibilityIdentifier("battery-warning")
        }
    }
}
