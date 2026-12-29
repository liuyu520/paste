import Combine
import Foundation
import IOKit.ps

public enum BatteryVoiceCue: Equatable, Sendable {
    /// 跟随同一次电量检查朗读，没有单独的语音定时器。
    case speak(String)
    case silent
}

public struct BatteryStatus: Equatable, Sendable {
    public static let alertThreshold = 70
    /// 右上角卡片仍用 70% 阈值；语音只在更低电量时附加，边界与卡片一样是严格小于。
    public static let voiceAlertThreshold = 20
    /// 仍低于 70%、但高于 50% 时放宽提醒。等于 50% 沿用原来的 5 分钟。
    public static let relaxedThreshold = 50
    public static let urgentReminderInterval: TimeInterval = 5 * 60
    /// 两个检查周期，不另开定时器。
    public static let relaxedReminderInterval: TimeInterval = urgentReminderInterval * 2
    /// 充电中仍提醒，但放宽到六个检查周期。不另开定时器。
    public static let chargingReminderInterval: TimeInterval = urgentReminderInterval * 6
    public let percentage: Int
    public let isCharging: Bool
    public let isOnACPower: Bool
    public var isLow: Bool { percentage < Self.alertThreshold }
    /// 电池供电才走 5/10 分钟档。已接电源但未在充电（充满或暂停充电）不提醒。
    public var isOnBatteryPower: Bool { !isCharging && !isOnACPower }
    /// 低于阈值，且要么在用电池，要么正在充电。
    public var shouldAlert: Bool { isLow && (isOnBatteryPower || isCharging) }
    public var needsVoiceAlert: Bool { shouldAlert && percentage < Self.voiceAlertThreshold }
    /// 充电中固定 30 分钟，覆盖电量档位。否则高于 50% 每 10 分钟，50% 及以下每 5 分钟。语音不单独计时。
    public var reminderInterval: TimeInterval {
        if isCharging { return Self.chargingReminderInterval }
        return percentage > Self.relaxedThreshold ? Self.relaxedReminderInterval : Self.urgentReminderInterval
    }
    public var powerDescription: String { isCharging ? "正在充电" : isOnACPower ? "已连接电源" : "电池供电" }
    public var summary: String { "电量 \(percentage)% · \(powerDescription)" }
    public var alertMessage: String { sentence(below: Self.alertThreshold) }
    public var voiceAlertMessage: String? {
        guard needsVoiceAlert else { return nil }
        return sentence(below: Self.voiceAlertThreshold)
    }
    public var voiceCue: BatteryVoiceCue {
        guard let voiceAlertMessage else { return .silent }
        return .speak(voiceAlertMessage)
    }

    private func sentence(below threshold: Int) -> String {
        // 充电中不再催连接电源；未接电源才提示接上。
        let tail = isCharging || isOnACPower ? "\(powerDescription)。" : "请及时连接电源。"
        return "Mac 电量为 \(percentage)%，低于 \(threshold)%。\(tail)"
    }

    public init?(currentCapacity: Int, maximumCapacity: Int, isCharging: Bool, isOnACPower: Bool) {
        guard maximumCapacity > 0, currentCapacity >= 0, currentCapacity <= maximumCapacity else { return nil }
        percentage = Int((Double(currentCapacity) * 100 / Double(maximumCapacity)).rounded(.down))
        self.isCharging = isCharging; self.isOnACPower = isOnACPower
    }
}

public enum BatteryReading: Equatable, Sendable {
    case battery(BatteryStatus)
    case noBattery
    case unavailable

    /// 电池供电或正在充电、且低于阈值。已接电源但未在充电不算待提醒。
    public var lowBattery: BatteryStatus? {
        if case .battery(let battery) = self, battery.shouldAlert { return battery }
        return nil
    }

    public var voiceCue: BatteryVoiceCue {
        if case .battery(let battery) = self { return battery.voiceCue }
        return .silent
    }

    public var summary: String {
        switch self {
        case .battery(let battery): return battery.summary
        case .noBattery: return "此 Mac 未检测到内置电池"
        case .unavailable: return "暂时无法读取电量，下次检查时重试"
        }
    }
}

public enum BatteryReader {
    public static func read() -> BatteryReading {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return .unavailable }
        let descriptions = sources.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        }
        guard descriptions.count == sources.count else { return .unavailable }
        return reading(from: descriptions)
    }

    static func reading(from sources: [[String: Any]]) -> BatteryReading {
        // Ignore UPS devices and peripheral batteries; only the Mac's internal battery counts.
        let batteries = sources.filter {
            $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType && $0[kIOPSIsPresentKey] as? Bool != false
        }
        guard !batteries.isEmpty else { return .noBattery }
        var statuses: [BatteryStatus] = []
        for source in batteries {
            guard let current = source[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = source[kIOPSMaxCapacityKey] as? Int,
                  let charging = source[kIOPSIsChargingKey] as? Bool,
                  let power = source[kIOPSPowerSourceStateKey] as? String,
                  [kIOPSACPowerValue, kIOPSBatteryPowerValue].contains(power),
                  let status = BatteryStatus(currentCapacity: current, maximumCapacity: maximum,
                                             isCharging: charging, isOnACPower: power == kIOPSACPowerValue) else { return .unavailable }
            statuses.append(status)
        }
        return .battery(statuses.min { $0.percentage < $1.percentage }!)
    }
}

@MainActor
public final class BatteryMonitor: ObservableObject {
    /// 检查周期不变。高于 50% 跳过一次，实际 10 分钟提醒一次；充电中跳过五次，实际 30 分钟。
    public static let interval: TimeInterval = BatteryStatus.urgentReminderInterval
    /// 右上角卡片的压制时长。关闭钮不使用这些数字。
    public static let suppressMinutes = [20, 30]
    @Published public private(set) var reading: BatteryReading?
    @Published public private(set) var lastCheck: Date?
    @Published public private(set) var isRunning = false
    /// 该发提醒或该清除旧提醒时调用。两次提醒之间的读取不会进这里。
    public var onCheck: ((BatteryReading) -> Void)?
    /// 读到了新电量、但还没到提醒点。用来停掉已经不该继续的语音，不重新弹卡片。
    public var onSample: ((BatteryReading) -> Void)?
    private let read: () -> BatteryReading
    private let now: () -> Date
    private let checkInterval: TimeInterval
    private var timer: Timer?
    private var lastReminder: Date?
    private var lastRemindedPercentage: Int?
    private var deliveredAlert = false
    /// 此时间之前不弹卡片、不发通知、不朗读。关闭钮不会设置它。
    private var suppressedUntil: Date?
    private var suppressJustExpired = false
    private let suppressStore: any BatteryReminderSuppressStoring

    public convenience init(read: @escaping () -> BatteryReading = BatteryReader.read,
                            now: @escaping () -> Date = Date.init) {
        self.init(read: read, now: now, checkInterval: Self.interval, suppressStore: InactiveBatteryReminderSuppressStore())
    }

    public convenience init(read: @escaping () -> BatteryReading = BatteryReader.read,
                            now: @escaping () -> Date = Date.init,
                            suppressStore: any BatteryReminderSuppressStoring) {
        self.init(read: read, now: now, checkInterval: Self.interval, suppressStore: suppressStore)
    }

    // A shorter interval exercises the real run-loop timer in isolated tests.
    init(read: @escaping () -> BatteryReading, now: @escaping () -> Date = Date.init, checkInterval: TimeInterval,
         suppressStore: any BatteryReminderSuppressStoring = InactiveBatteryReminderSuppressStore()) {
        self.read = read; self.now = now; self.checkInterval = checkInterval
        self.suppressStore = suppressStore
        suppressedUntil = suppressStore.load(now: now())
    }

    deinit { timer?.invalidate() }

    public var status: String { isRunning ? reading?.summary ?? "等待检查电量" : "电量监控已关闭" }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        resetReminderClock()
        let timer = Timer(timeInterval: checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        timer.tolerance = min(1, checkInterval / 10)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        checkIfDue()
    }

    public func stop() {
        timer?.invalidate(); timer = nil
        isRunning = false
        reading = nil
        resetReminderClock()
    }

    /// Also used by the application's existing wake observer. Missed checks are coalesced.
    public func checkIfDue() {
        guard isRunning else { return }
        let date = now()
        if let lastCheck, date >= lastCheck, date.timeIntervalSince(lastCheck) < checkInterval { return }
        poll(manual: false)
    }

    /// 只接受 20 或 30 分钟。窗口内自动检查不投递；「立即检查」仍由用户显式触发。
    @discardableResult
    public func suppress(for minutes: Int) -> Bool {
        guard Self.suppressMinutes.contains(minutes) else { return false }
        let until = now().addingTimeInterval(TimeInterval(minutes) * 60)
        suppressedUntil = until
        suppressStore.save(until: until)
        return true
    }

    /// 关掉电量监控时清掉压制。退出走 `stop()`，不调用这里。
    public func clearSuppress() {
        suppressedUntil = nil
        suppressJustExpired = false
        suppressStore.clear()
    }

    /// A user-requested check uses the same delivery path and restarts the reminder clock.
    public func checkNow() {
        guard isRunning else { return }
        poll(manual: true)
    }

    private func poll(manual: Bool) {
        let date = now()
        let result = read()
        reading = result
        lastCheck = date
        timer?.fireDate = date.addingTimeInterval(checkInterval)
        guard shouldDeliver(result, at: date, manual: manual) else {
            onSample?(result)
            return
        }
        if let battery = result.lowBattery {
            lastReminder = date
            lastRemindedPercentage = battery.percentage
            deliveredAlert = true
        } else {
            lastReminder = nil
            lastRemindedPercentage = nil
            deliveredAlert = false
        }
        onCheck?(result)
    }

    /// 恢复、无电池和读数无效要立刻清掉旧提醒。电池供电掉进 50% 或 20% 也立刻提醒。充电中不因跨档提前。
    private func shouldDeliver(_ result: BatteryReading, at date: Date, manual: Bool) -> Bool {
        if manual { return true }
        if suppressIsActive(at: date) { return false }
        if suppressJustExpired {
            // 到期这次按普通规则立刻投递，不让充电的 30 分钟把 20 分钟再延长。
            suppressJustExpired = false
            return true
        }
        guard let battery = result.lowBattery else { return deliveredAlert }
        guard deliveredAlert, let lastReminder, let previous = lastRemindedPercentage else { return true }
        if enteredStricterBand(from: previous, to: battery) { return true }
        return date.timeIntervalSince(lastReminder) >= battery.reminderInterval
    }

    private func enteredStricterBand(from previous: Int, to battery: BatteryStatus) -> Bool {
        // 充电中一律等满 30 分钟，不把掉档当成更紧急的一次提醒。
        guard !battery.isCharging else { return false }
        let enteredUrgent = previous > BatteryStatus.relaxedThreshold && battery.percentage <= BatteryStatus.relaxedThreshold
        let enteredVoice = previous >= BatteryStatus.voiceAlertThreshold && battery.needsVoiceAlert
        return enteredUrgent || enteredVoice
    }

    /// 未到期返回 true。到期则清掉记录，并让紧接着的这次判断按「该响」处理。
    private func suppressIsActive(at date: Date) -> Bool {
        guard let until = suppressedUntil else { return false }
        guard date < until else {
            suppressedUntil = nil
            suppressStore.clear()
            suppressJustExpired = true
            return false
        }
        return true
    }

    private func resetReminderClock() {
        lastCheck = nil
        lastReminder = nil
        lastRemindedPercentage = nil
        deliveredAlert = false
    }
}

/// 压制截止时间。不是设置页里的新开关。
public protocol BatteryReminderSuppressStoring: AnyObject {
    func load(now: Date) -> Date?
    func save(until: Date)
    func clear()
}

/// 同一份 Paste2 重启后仍然有效。测试默认不使用它，避免读到用户正在生效的压制。
public final class UserDefaultsBatteryReminderSuppressStore: BatteryReminderSuppressStoring {
    public static let defaultsKey = "batteryReminderSuppressedUntil"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load(now: Date) -> Date? {
        let raw = defaults.double(forKey: Self.defaultsKey)
        guard raw > 0 else { return nil }
        let until = Date(timeIntervalSince1970: raw)
        guard until > now else { clear(); return nil }
        return until
    }

    public func save(until: Date) { defaults.set(until.timeIntervalSince1970, forKey: Self.defaultsKey) }

    public func clear() { defaults.removeObject(forKey: Self.defaultsKey) }
}

/// 不落盘。正式应用要改用 `UserDefaultsBatteryReminderSuppressStore`。
final class InactiveBatteryReminderSuppressStore: BatteryReminderSuppressStoring {
    func load(now: Date) -> Date? { nil }
    func save(until: Date) {}
    func clear() {}
}
