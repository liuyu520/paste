import AppKit
import SwiftUI
import Paste2Core
import UserNotifications

@MainActor
private final class BatterySpeechRecord {
    var spoken: [String] = []
    var stops = 0
}

@MainActor
enum BatterySelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        let suite = "local.paste2.battery-self-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let preferences = Preferences(defaults: defaults, syncCodeStorage: .memory())
        let board = NSPasteboard(name: .init(suite))
        var now = Date()
        let low = BatteryStatus(currentCapacity: 69, maximumCapacity: 100, isCharging: false, isOnACPower: false)!
        var reading = BatteryReading.battery(low)
        let monitor = BatteryMonitor(read: { reading }, now: { now })
        var requests: [UNNotificationRequest] = []
        var removed: [String] = []
        var authorization = UNAuthorizationStatus.authorized
        var permissionRequests = 0
        let environment = BatteryNotificationEnvironment(settings: { .init(authorization: authorization) }, requestAuthorization: {
            permissionRequests += 1; return false
        }, deliver: { requests.append($0) }, remove: { removed.append($0) })
        let speech = BatterySpeechRecord()
        let model = AppModel(store: try HistoryStore(), preferences: preferences, pasteboard: board,
                             networkDiscovery: false, automaticCloudSync: false,
                             batteryMonitor: monitor, notificationEnvironment: environment,
                             speechEnvironment: .init(speak: { speech.spoken.append($0) }, stop: { speech.stops += 1 }))
        var presented: [ObjectIdentifier] = []
        var reminderVisible = false
        var reminderScreen = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let screenChanges = NotificationCenter()
        let reminder = BatteryReminderController(present: { panel in
            presented.append(ObjectIdentifier(panel)); reminderVisible = true
        }, hide: { _ in reminderVisible = false }, visibleFrame: { reminderScreen }, notificationCenter: screenChanges)
        model.onBatteryReminder = { reminder.update($0) }
        delegate.observeBatteryStatus(monitor)
        defer {
            model.stopServices(); board.releaseGlobally(); defaults.removePersistentDomain(forName: suite)
            reminder.panel?.close()
            delegate.observeBatteryStatus(delegate.model.batteryMonitor)
        }
        let change = board.changeCount
        guard preferences.batteryMonitoringEnabled else { throw SelfTest.Failure("battery monitoring must default to on") }
        model.startServices(); model.startServices()
        await model.batteryAlerts.task?.value
        guard requests.count == 1, requests[0].content.body.contains("69%"), requests[0].content.title.contains("70%"),
              requests[0].trigger == nil, model.toast == low.alertMessage else { throw SelfTest.Failure("initial battery alert was not wired") }
        guard delegate.model.onBatteryReminder != nil, reminderVisible, presented.count == 1,
              let panel = reminder.panel, !panel.canBecomeKey, !panel.canBecomeMain,
              panel.styleMask.contains(.nonactivatingPanel), panel.level == .statusBar, !panel.isVisible,
              !panel.isMovable, panel.worksWhenModal, panel.collectionBehavior.contains(.ignoresCycle),
              panel.contentView?.acceptsFirstMouse(for: nil) == true else {
            throw SelfTest.Failure("battery reminder was not wired or could steal focus")
        }
        guard panel.frame.maxX == reminderScreen.maxX - 16, panel.frame.maxY == reminderScreen.maxY - 16,
              reminderScreen.contains(panel.frame) else { throw SelfTest.Failure("battery banner was not anchored to the top-right work area") }
        reminderScreen = NSRect(x: -1920, y: 100, width: 1920, height: 1040)
        screenChanges.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await waitUntil { panel.frame.maxX == reminderScreen.maxX - 16 && panel.frame.maxY == reminderScreen.maxY - 16 }
        guard presented.count == 1, reminderScreen.contains(panel.frame) else {
            throw SelfTest.Failure("display changes created a duplicate or offscreen battery banner")
        }
        try await verifyPersistentWarning(model: model, delegate: delegate, directory: directory)
        for (name, appearance) in [("battery-reminder-light", NSAppearance.Name.aqua), ("battery-reminder-dark", .darkAqua)] {
            panel.appearance = NSAppearance(named: appearance)
            panel.contentView!.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            try SelfTest.render(panel.contentView!, to: directory.appendingPathComponent("\(name).png"))
        }
        reminder.dismiss()
        guard !reminderVisible else { throw SelfTest.Failure("battery reminder could not be dismissed") }
        reminderScreen = NSRect(x: 0, y: 80, width: 1440, height: 820)
        screenChanges.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await waitUntil { panel.frame.maxY == reminderScreen.maxY - 16 }
        guard !reminderVisible, presented.count == 1 else { throw SelfTest.Failure("screen changes reopened a dismissed battery banner") }

        model.togglePause()
        now += 300; monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard monitor.isRunning, requests.count == 1, !reminderVisible, presented.count == 1 else {
            throw SelfTest.Failure("battery above 50% reminded again after one five-minute check")
        }
        now += 300; monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard monitor.isRunning, requests.count == 2, reminderVisible, presented.count == 2,
              presented.allSatisfy({ $0 == ObjectIdentifier(panel) }),
              requests.allSatisfy({ $0.identifier == BatteryAlerts.identifier }) else {
            throw SelfTest.Failure("clipboard pause stopped battery checks or notifications accumulated under new identifiers")
        }
        model.togglePause()
        preferences.maxDays = 7
        try await Task.sleep(for: .milliseconds(40))
        guard requests.count == 2, presented.count == 2 else { throw SelfTest.Failure("unrelated preferences repeated the battery alert") }
        for (name, appearance) in [("settings-battery-light", NSAppearance.Name.aqua), ("settings-battery-dark", .darkAqua)] {
            try await render(model: model, name: name, appearance: appearance, directory: directory)
        }

        authorization = .denied
        now += 600; monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard requests.count == 2, reminderVisible, permissionRequests == 0, model.batteryAlerts.notice != nil, model.toast == low.alertMessage else {
            throw SelfTest.Failure("denied notifications lost the in-app warning or asked for permission again")
        }
        try await render(model: model, name: "settings-battery-denied", appearance: .aqua, directory: directory)
        authorization = .notDetermined
        now += 600; monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard permissionRequests == 1, requests.count == 2 else { throw SelfTest.Failure("initial notification authorization was skipped") }
        reading = .battery(BatteryStatus(currentCapacity: 70, maximumCapacity: 100, isCharging: true, isOnACPower: true)!)
        now += 300; monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard requests.count == 2, !reminderVisible, removed.last == BatteryAlerts.identifier, model.batteryAlerts.notice == nil else {
            throw SelfTest.Failure("battery recovery did not clear the alert")
        }
        try await waitUntil { delegate.statusItem.button?.toolTip?.contains(low.alertMessage) == false }
        guard delegate.statusMenu.items.first(where: { $0.identifier?.rawValue == "battery-status" })?.title.contains("⚠︎") == false else {
            throw SelfTest.Failure("battery recovery left the menu warning visible")
        }

        reading = .battery(low)
        monitor.checkNow()
        await model.batteryAlerts.task?.value
        guard reminderVisible else { throw SelfTest.Failure("manual battery check did not use the reminder path") }
        let sentBeforeDisabling = requests.count
        preferences.batteryMonitoringEnabled = false
        try await waitUntil { !monitor.isRunning }
        guard !Preferences(defaults: defaults, syncCodeStorage: .memory()).batteryMonitoringEnabled else { throw SelfTest.Failure("battery preference did not persist") }
        now += 300; monitor.checkIfDue()
        guard requests.count == sentBeforeDisabling, !reminderVisible else { throw SelfTest.Failure("disabled battery monitoring kept alerting") }
        reading = .noBattery
        preferences.batteryMonitoringEnabled = true
        try await waitUntil { monitor.isRunning }
        await model.batteryAlerts.task?.value
        guard monitor.reading == .noBattery, requests.count == sentBeforeDisabling, !reminderVisible else {
            throw SelfTest.Failure("desktop Mac generated a battery alert")
        }
        reading = .battery(low)
        monitor.checkNow()
        await model.batteryAlerts.task?.value
        authorization = .authorized
        try await verifyVoiceReminder(model: model, monitor: monitor, setReading: { reading = $0 }, advance: { now += $0 },
                                      speech: speech, isVisible: { reminderVisible }, dismiss: { reminder.dismiss() },
                                      requests: { requests.count })
        model.stopServices()
        guard !monitor.isRunning, !reminderVisible, board.changeCount == change else {
            throw SelfTest.Failure("battery service did not stop or touched the clipboard")
        }

        delegate.menuNeedsUpdate(delegate.statusMenu)
        guard delegate.statusMenu.items.contains(where: { $0.identifier?.rawValue == "battery-status" && !$0.title.isEmpty }) else {
            throw SelfTest.Failure("battery status menu is missing")
        }
        try await verifyPendingAuthorizationCancellation(low: low)
        try await verifyPendingDeliveryCancellation(low: low)
        try await verifyNotificationRetry(low: low)
        try await verifyNotificationPresentationSettings(low: low)
    }

    private static func verifyVoiceReminder(model: AppModel, monitor: BatteryMonitor, setReading: (BatteryReading) -> Void,
                                            advance: (TimeInterval) -> Void, speech: BatterySpeechRecord, isVisible: () -> Bool,
                                            dismiss: () -> Void, requests: () -> Int) async throws {
        // 不能用 inout 改读数和时间：监控闭包会同时读取这两个变量。
        let baseline = requests()
        guard speech.spoken.isEmpty else { throw SelfTest.Failure("battery above 20% used voice") }
        let stopsBefore = speech.stops
        guard let critical = BatteryStatus(currentCapacity: 19, maximumCapacity: 100, isCharging: false, isOnACPower: false),
              let phrase = critical.voiceAlertMessage else { throw SelfTest.Failure("19% voice phrase was missing") }
        setReading(.battery(critical))
        advance(300)
        monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard speech.spoken == [phrase], phrase.contains("低于 20%"), phrase.contains("请及时连接电源"),
              critical.alertMessage.contains("低于 70%"), model.toast == critical.alertMessage,
              speech.stops == stopsBefore, isVisible(), requests() == baseline + 1 else {
            throw SelfTest.Failure("battery under 20% did not speak on the existing check (spoken=\(speech.spoken.count) stops=\(speech.stops - stopsBefore) visible=\(isVisible()) requests=\(requests() - baseline) toast=\(model.toast ?? "nil"))")
        }
        dismiss()
        guard !isVisible(), speech.spoken.count == 1, speech.stops == stopsBefore else {
            throw SelfTest.Failure("dismissing the banner changed the recorded phrase")
        }
        advance(300)
        monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard speech.spoken.count == 2, speech.spoken[1] == phrase, isVisible() else {
            throw SelfTest.Failure("the next low-battery check did not speak again")
        }
        guard let boundary = BatteryStatus(currentCapacity: 20, maximumCapacity: 100, isCharging: false, isOnACPower: false) else {
            throw SelfTest.Failure("20% status was missing")
        }
        setReading(.battery(boundary))
        advance(300)
        monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard speech.spoken.count == 2, speech.stops == stopsBefore + 1, isVisible(), requests() == baseline + 3 else {
            throw SelfTest.Failure("20% spoke or dropped the existing banner alert")
        }
        // 正在充电仍提醒，间隔改为 30 分钟；文案改为正在充电，不再催接电源。手动检查会马上响一次。
        guard let charging = BatteryStatus(currentCapacity: 8, maximumCapacity: 100, isCharging: true, isOnACPower: true),
              charging.shouldAlert, charging.reminderInterval == BatteryStatus.chargingReminderInterval,
              let chargingPhrase = charging.voiceAlertMessage,
              chargingPhrase.contains("正在充电"), chargingPhrase.contains("低于 20%"),
              !chargingPhrase.contains("请及时连接电源") else {
            throw SelfTest.Failure("charging status should alert every 30 minutes")
        }
        setReading(.battery(charging))
        monitor.checkNow()
        await model.batteryAlerts.task?.value
        guard speech.spoken.count == 3, speech.spoken[2] == chargingPhrase, isVisible(),
              speech.stops == stopsBefore + 1, requests() == baseline + 4 else {
            throw SelfTest.Failure("charging below 20% did not reuse the reminder path (spoken=\(speech.spoken.count) visible=\(isVisible()))")
        }
        advance(300)
        monitor.checkIfDue()
        await model.batteryAlerts.task?.value
        guard speech.spoken.count == 3, requests() == baseline + 4 else {
            throw SelfTest.Failure("charging reminded again before 30 minutes")
        }
        // 已接电源但未在充电：立刻清掉卡片和语音。
        guard let plugged = BatteryStatus(currentCapacity: 8, maximumCapacity: 100, isCharging: false, isOnACPower: true),
              !plugged.shouldAlert, plugged.voiceAlertMessage == nil else {
            throw SelfTest.Failure("plugged-in but not charging should stay silent")
        }
        setReading(.battery(plugged))
        monitor.checkNow()
        await model.batteryAlerts.task?.value
        guard speech.spoken.count == 3, speech.stops == stopsBefore + 2, !isVisible(), requests() == baseline + 4 else {
            throw SelfTest.Failure("stopping the charge while plugged in kept the banner or voice")
        }
        setReading(.noBattery)
        monitor.checkNow()
        await model.batteryAlerts.task?.value
        guard speech.spoken.count == 3, speech.stops == stopsBefore + 3, !isVisible() else {
            throw SelfTest.Failure("losing the battery did not stop the voice alert")
        }
    }

    private static func verifyPersistentWarning(model: AppModel, delegate: AppDelegate, directory: URL) async throws {
        // Successful API delivery can still be silenced by Focus. Neither toast lifetime
        // nor the visibility of the shelf may control the persistent warning.
        let low = model.batteryMonitor.reading!.lowBattery!
        let warning = NSHostingView(rootView: BatteryWarningView(monitor: model.batteryMonitor))
        model.notify("复制完成")
        try await Task.sleep(for: .milliseconds(3100))
        warning.layoutSubtreeIfNeeded()
        guard model.toast == nil, warning.fittingSize.height > 0,
              model.batteryAlerts.lastSubmittedAt != nil, !model.batteryAlerts.isSending,
              delegate.statusItem.button?.toolTip?.contains(low.alertMessage) == true,
              delegate.statusMenu.items.first(where: { $0.identifier?.rawValue == "battery-status" })?.title.contains("⚠︎") == true else {
            throw SelfTest.Failure("silent system delivery or expired toast hid the persistent battery warning")
        }
        try await SelfTest.seed(model.store)
        await model.reload()
        for (name, appearance) in [("shelf-battery-light", NSAppearance.Name.aqua), ("shelf-battery-dark", .darkAqua)] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 380),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = NSHostingView(rootView: ShelfView(model: model))
            window.contentView = view; window.appearance = NSAppearance(named: appearance)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            guard !window.isVisible else { throw SelfTest.Failure("battery rendering activated a test window") }
            try SelfTest.render(view, to: directory.appendingPathComponent("\(name).png"))
        }
    }

    private static func verifyPendingAuthorizationCancellation(low: BatteryStatus) async throws {
        var permission: CheckedContinuation<Bool, Never>?
        var delivered = 0
        let alerts = BatteryAlerts(environment: .init(settings: { .init(authorization: .notDetermined) }, requestAuthorization: {
            await withCheckedContinuation { permission = $0 }
        }, deliver: { _ in delivered += 1 }, remove: { _ in }))
        alerts.update(.battery(low))
        try await waitUntil { permission != nil }
        alerts.update(nil)
        permission?.resume(returning: true)
        await alerts.task?.value
        guard delivered == 0, alerts.lastSubmittedAt == nil, !alerts.isSending else {
            throw SelfTest.Failure("late permission approval posted an obsolete battery alert")
        }
    }

    private static func verifyPendingDeliveryCancellation(low: BatteryStatus) async throws {
        var delivery: CheckedContinuation<Void, Never>?
        var visible = false
        let alerts = BatteryAlerts(environment: .init(settings: { .init(authorization: .authorized) }, requestAuthorization: { false }, deliver: { _ in
            await withCheckedContinuation { delivery = $0 }
            visible = true
        }, remove: { _ in visible = false }))
        alerts.update(.battery(low))
        try await waitUntil { delivery != nil }
        alerts.update(nil)
        delivery?.resume()
        await alerts.task?.value
        guard !visible, alerts.lastSubmittedAt == nil, !alerts.isSending else {
            throw SelfTest.Failure("cancelled in-flight delivery left a stale battery notification")
        }
    }

    private static func verifyNotificationRetry(low: BatteryStatus) async throws {
        var attempts = 0
        var authorization = UNAuthorizationStatus.notDetermined
        let alerts = BatteryAlerts(environment: .init(settings: { .init(authorization: authorization) }, requestAuthorization: {
            authorization = .authorized; return true
        }, deliver: { _ in
            attempts += 1
            if attempts == 1 { throw SelfTest.Failure("simulated delivery failure") }
        }, remove: { _ in }))
        alerts.update(.battery(low)); await alerts.task?.value
        guard alerts.notice != nil, alerts.lastSubmittedAt == nil else { throw SelfTest.Failure("notification failure was hidden") }
        alerts.update(.battery(low)); await alerts.task?.value
        guard attempts == 2, alerts.notice == nil, alerts.lastSubmittedAt != nil else {
            throw SelfTest.Failure("notification did not retry at the next check")
        }
    }

    private static func verifyNotificationPresentationSettings(low: BatteryStatus) async throws {
        var settings = BatteryNotificationSettings(authorization: .authorized, alerts: .disabled, style: .none)
        var delivered = 0
        let alerts = BatteryAlerts(environment: .init(settings: { settings }, requestAuthorization: { false },
                                                     deliver: { _ in delivered += 1 }, remove: { _ in }))
        alerts.update(.battery(low)); await alerts.task?.value
        guard delivered == 1, alerts.lastSubmittedAt != nil, alerts.notice?.contains("横幅") == true else {
            throw SelfTest.Failure("authorized but invisible notifications were reported without an explanation")
        }
        settings = .init(authorization: .authorized)
        alerts.update(.battery(low)); await alerts.task?.value
        guard delivered == 2, alerts.notice == nil else { throw SelfTest.Failure("changed notification settings were not reread") }
        settings.authorization = .provisional
        alerts.update(.battery(low)); await alerts.task?.value
        guard delivered == 3, alerts.notice?.contains("静默") == true else { throw SelfTest.Failure("provisional delivery was treated as a visible alert") }
        alerts.update(nil); await alerts.task?.value
        guard alerts.notice == nil, !alerts.isSending else { throw SelfTest.Failure("recovery left a stale delivery warning") }
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw SelfTest.Failure("battery state did not update")
    }

    private static func render(model: AppModel, name: String, appearance: NSAppearance.Name, directory: URL) async throws {
        let view = NSHostingView(rootView: SettingsView(model: model, preferences: model.preferences, initialTab: 3, isSelfTest: true))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view; window.appearance = NSAppearance(named: appearance)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try SelfTest.render(view, to: directory.appendingPathComponent("\(name).png"))
    }
}
