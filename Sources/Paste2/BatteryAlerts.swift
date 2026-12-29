import Combine
import Paste2Core
import UserNotifications

struct BatteryNotificationSettings {
    var authorization: UNAuthorizationStatus
    var alerts: UNNotificationSetting = .enabled
    var style: UNAlertStyle = .banner

    var presentationNotice: String? {
        if alerts != .enabled || style == .none {
            return "系统通知已授权，但横幅或提醒未开启。请在系统设置 → 通知 → Paste2 中选择横幅或提醒。"
        }
        if authorization == .provisional {
            return "系统通知当前为静默投递。请在系统设置 → 通知 → Paste2 中允许横幅或提醒。"
        }
        return nil
    }
}

/// System calls are replaceable, as in PasteEnvironment; self-tests never request permission or post notifications.
struct BatteryNotificationEnvironment {
    var settings: () async -> BatteryNotificationSettings
    var requestAuthorization: () async throws -> Bool
    var deliver: (UNNotificationRequest) async throws -> Void
    var remove: (String) -> Void

    static let live = Self(
        settings: {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return BatteryNotificationSettings(authorization: settings.authorizationStatus,
                                               alerts: settings.alertSetting, style: settings.alertStyle)
        },
        requestAuthorization: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
        deliver: { try await UNUserNotificationCenter.current().add($0) },
        remove: {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [$0])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [$0])
        }
    )
    static let isolated = Self(settings: { .init(authorization: .denied) }, requestAuthorization: { false }, deliver: { _ in }, remove: { _ in })
}

@MainActor
final class BatteryAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let identifier = "local.paste2.battery.low"
    @Published private(set) var notice: String?
    @Published private(set) var lastSubmittedAt: Date?
    @Published private(set) var isSending = false
    private let environment: BatteryNotificationEnvironment
    private(set) var task: Task<Void, Never>?
    private var generation = 0

    init(environment: BatteryNotificationEnvironment) { self.environment = environment }

    func update(_ reading: BatteryReading?) {
        generation += 1
        let version = generation
        let previous = task
        previous?.cancel()
        notice = nil
        let battery = reading?.lowBattery
        isSending = battery != nil
        if battery == nil { environment.remove(Self.identifier) }
        task = Task { [weak self] in
            // Serialize delivery with cancellation so a stale permission response cannot post an old alert.
            await previous?.value
            guard let self, !Task.isCancelled, version == generation else { return }
            defer {
                if Task.isCancelled { environment.remove(Self.identifier) }
                if version == generation { task = nil; isSending = false }
            }
            guard let battery else { return }
            do {
                var settings = await environment.settings()
                try Task.checkCancellation()
                let allowed: Bool
                switch settings.authorization {
                case .authorized, .provisional, .ephemeral: allowed = true
                case .notDetermined:
                    allowed = try await environment.requestAuthorization()
                    try Task.checkCancellation()
                    if allowed { settings = await environment.settings() }
                default: allowed = false
                }
                try Task.checkCancellation()
                guard allowed else {
                    notice = "系统通知未开启，请在系统设置 → 通知 → Paste2 中允许通知。电量告警仍显示在应用内。"
                    return
                }
                notice = settings.presentationNotice
                let content = UNMutableNotificationContent()
                content.title = "Mac 电量低于 \(BatteryStatus.alertThreshold)%"
                content.body = battery.alertMessage
                content.sound = .default
                environment.remove(Self.identifier)
                try await environment.deliver(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
                try Task.checkCancellation()
                lastSubmittedAt = Date()
            } catch is CancellationError {
                // Cleanup also runs after a cancelled in-flight system delivery completes.
            } catch {
                guard !Task.isCancelled, version == generation else { return }
                notice = "系统通知发送失败：\(error.localizedDescription)。将在下次低电量检查时重试。"
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
