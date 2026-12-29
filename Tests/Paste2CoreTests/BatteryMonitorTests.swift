import Foundation
import IOKit.ps
import Testing
@testable import Paste2Core

@Suite("Mac battery monitoring", .serialized)
@MainActor
struct BatteryMonitorTests {
    private func source(current: Int = 69, maximum: Int = 100, charging: Bool = false,
                        power: String = kIOPSBatteryPowerValue) -> [String: Any] {
        [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSIsPresentKey: true,
         kIOPSCurrentCapacityKey: current, kIOPSMaxCapacityKey: maximum,
         kIOPSIsChargingKey: charging, kIOPSPowerSourceStateKey: power]
    }

    @Test func onlyPresentInternalBatteriesAreMonitored() throws {
        var ups = source(current: 5)
        ups[kIOPSTypeKey] = kIOPSUPSType
        var absent = source(current: 0)
        absent[kIOPSIsPresentKey] = false
        #expect(BatteryReader.reading(from: []) == .noBattery)
        #expect(BatteryReader.reading(from: [ups, absent]) == .noBattery)
        let reading = BatteryReader.reading(from: [ups, absent, source()])
        #expect(try #require(reading.lowBattery).percentage == 69)
    }

    @Test func invalidReadingsNeverBecomeZeroPercentAlerts() {
        for (current, maximum) in [(-1, 100), (50, 0), (101, 100), (1, -1)] {
            #expect(BatteryReader.reading(from: [source(current: current, maximum: maximum)]) == .unavailable)
        }
        for key in [kIOPSCurrentCapacityKey, kIOPSMaxCapacityKey, kIOPSIsChargingKey, kIOPSPowerSourceStateKey] {
            var incomplete = source()
            incomplete.removeValue(forKey: key)
            #expect(BatteryReader.reading(from: [incomplete]) == .unavailable)
        }
        var invalid = source()
        invalid[kIOPSCurrentCapacityKey] = "69"
        #expect(BatteryReader.reading(from: [invalid]) == .unavailable)
        #expect(BatteryReader.reading(from: [source(power: kIOPSOffLineValue)]) == .unavailable)
    }

    @Test func thresholdIsStrictAndUsesTheCapacityRatioWhileChargingToo() throws {
        for (current, maximum, percentage, low) in [(69, 100, 69, true), (70, 100, 70, false),
                                                    (71, 100, 71, false), (0, 100, 0, true),
                                                    (100, 100, 100, false), (3499, 5000, 69, true),
                                                    (3500, 5000, 70, false), (7, 10, 70, false)] {
            let status = try #require(BatteryStatus(currentCapacity: current, maximumCapacity: maximum,
                                                   isCharging: false, isOnACPower: false))
            #expect(status.percentage == percentage)
            #expect(status.isLow == low)
        }
        // 正在充电仍提醒，但间隔固定 30 分钟，不再按 5/10 分钟档。
        let charging = BatteryReader.reading(from: [source(charging: true, power: kIOPSACPowerValue)])
        let chargingBattery = try #require(charging.lowBattery)
        #expect(chargingBattery.percentage == 69)
        #expect(chargingBattery.reminderInterval == BatteryStatus.chargingReminderInterval)
        let chargingStatus = try #require(BatteryStatus(currentCapacity: 40, maximumCapacity: 100,
                                                        isCharging: true, isOnACPower: true))
        #expect(chargingStatus.shouldAlert)
        #expect(chargingStatus.reminderInterval == BatteryStatus.chargingReminderInterval)
        #expect(chargingStatus.alertMessage.contains("正在充电"))
        #expect(!chargingStatus.alertMessage.contains("请及时连接电源"))
        // 已接电源但未在充电（充满或暂停）仍然不提醒。
        let plugged = try #require(BatteryStatus(currentCapacity: 69, maximumCapacity: 100,
                                                 isCharging: false, isOnACPower: true))
        #expect(plugged.isLow && !plugged.shouldAlert)
        #expect(BatteryReader.reading(from: [source(power: kIOPSACPowerValue)]).lowBattery == nil)
    }

    @Test func voiceAlertIsAStricterSubsetOfTheSameReading() throws {
        for (current, maximum, speaks) in [(19, 100, true), (20, 100, false), (0, 100, true),
                                            (69, 100, false), (70, 100, false),
                                            (999, 5000, true), (1000, 5000, false)] {
            let status = try #require(BatteryStatus(currentCapacity: current, maximumCapacity: maximum,
                                                   isCharging: false, isOnACPower: false))
            #expect(status.needsVoiceAlert == speaks)
            #expect((status.voiceAlertMessage != nil) == speaks)
            #expect(status.isLow == (status.percentage < BatteryStatus.alertThreshold))
            if status.isLow {
                let expected = status.percentage > BatteryStatus.relaxedThreshold
                    ? BatteryStatus.relaxedReminderInterval : BatteryStatus.urgentReminderInterval
                #expect(status.reminderInterval == expected)
            }
            if speaks {
                let phrase = try #require(status.voiceAlertMessage)
                #expect(phrase.contains("低于 \(BatteryStatus.voiceAlertThreshold)%"))
                #expect(phrase.contains("\(status.percentage)%"))
                #expect(phrase.contains("请及时连接电源"))
                #expect(status.voiceCue == .speak(phrase))
            } else {
                #expect(status.voiceCue == .silent)
            }
        }
        // 充电中低于 20% 仍朗读，但跟 30 分钟提醒走，不催连接电源。已接电源且未充电则静默。
        let charging = try #require(BatteryStatus(currentCapacity: 19, maximumCapacity: 100, isCharging: true, isOnACPower: true))
        let chargingPhrase = try #require(charging.voiceAlertMessage)
        #expect(charging.needsVoiceAlert)
        #expect(charging.reminderInterval == BatteryStatus.chargingReminderInterval)
        #expect(chargingPhrase.contains("正在充电") && chargingPhrase.contains("低于 20%"))
        #expect(!chargingPhrase.contains("请及时连接电源"))
        #expect(charging.voiceCue == .speak(chargingPhrase))
        let plugged = try #require(BatteryStatus(currentCapacity: 19, maximumCapacity: 100, isCharging: false, isOnACPower: true))
        #expect(plugged.voiceAlertMessage == nil && !plugged.shouldAlert)
        #expect(BatteryReading.noBattery.voiceCue == .silent)
        #expect(BatteryReading.unavailable.voiceCue == .silent)
        let lowOnly = BatteryReading.battery(try #require(BatteryStatus(currentCapacity: 69, maximumCapacity: 100,
                                                                        isCharging: false, isOnACPower: false)))
        #expect(lowOnly.lowBattery != nil && lowOnly.voiceCue == .silent)
        #expect(BatteryReading.battery(charging).lowBattery?.percentage == 19)
        #expect(BatteryReading.battery(charging).voiceCue == .speak(chargingPhrase))
        #expect(BatteryReading.battery(plugged).lowBattery == nil)
    }

    @Test func aboveFiftyPercentRemindsEveryTenMinutesAndWakeCoalesces() {
        var now = Date()
        var reads = 0
        var checks: [BatteryReading] = []
        var samples = 0
        var reading = BatteryReader.reading(from: [source()]) // 69%
        let monitor = BatteryMonitor(read: { reads += 1; return reading }, now: { now })
        monitor.onCheck = { checks.append($0) }
        monitor.onSample = { _ in samples += 1 }
        defer { monitor.stop() }
        monitor.checkIfDue()
        #expect(reads == 0)
        monitor.start(); monitor.start()
        #expect(reads == 1 && checks.count == 1 && samples == 0)
        now += 299
        monitor.checkIfDue()
        #expect(reads == 1)
        now += 1
        monitor.checkIfDue()
        #expect(reads == 2 && checks.count == 1 && samples == 1, "Above 50% is checked at 5 minutes but not reminded")
        now += 300
        monitor.checkIfDue()
        #expect(reads == 3 && checks.count == 2 && samples == 1, "Above 50% reminds on the second check")
        now += 1800
        monitor.checkIfDue(); monitor.checkIfDue()
        #expect(reads == 4 && checks.count == 3, "Wake must coalesce missed reminders into one")
        reading = BatteryReader.reading(from: [source(current: 70)])
        now += 300; monitor.checkIfDue()
        #expect(checks.last?.lowBattery == nil)
        reading = .unavailable
        now += 300; monitor.checkIfDue()
        #expect(monitor.reading == .unavailable && checks.count == 4 && samples == 2)
        monitor.stop()
        now += 300; monitor.checkIfDue()
        #expect(reads == 6 && !monitor.isRunning && monitor.reading == nil)
        reading = .noBattery
        monitor.start()
        #expect(reads == 7 && checks.count == 4 && monitor.reading == .noBattery)
    }

    @Test func stricterBandsRemindImmediatelyAndARiseWaitsForTheSlowerCadence() {
        var now = Date()
        var percentage = 65
        var checks: [Int?] = []
        var samples: [Int] = []
        let monitor = BatteryMonitor(read: {
            .battery(BatteryStatus(currentCapacity: percentage, maximumCapacity: 100,
                                   isCharging: false, isOnACPower: false)!)
        }, now: { now })
        monitor.onCheck = { checks.append($0.lowBattery?.percentage) }
        monitor.onSample = { samples.append($0.lowBattery?.percentage ?? -1) }
        defer { monitor.stop() }
        monitor.start()
        #expect(checks == [65])
        percentage = 50
        now += 300
        monitor.checkIfDue()
        #expect(checks == [65, 50], "50% is not above 50%, so it reminds on the next check")
        percentage = 19
        now += 300
        monitor.checkIfDue()
        #expect(checks == [65, 50, 19])
        #expect(monitor.reading?.voiceCue != .silent)
        percentage = 55
        now += 300
        monitor.checkIfDue()
        #expect(checks == [65, 50, 19] && samples == [55], "Rising above 50% waits for the 10-minute cadence")
        now += 300
        monitor.checkIfDue()
        #expect(checks == [65, 50, 19, 55])
        percentage = 90
        now += 300
        monitor.checkIfDue()
        #expect(checks == [65, 50, 19, 55, nil])
        now += 300
        monitor.checkIfDue()
        #expect(checks.count == 5 && samples == [55, -1])
    }

    @Test func chargingRemindsEveryThirtyMinutesOnTheSameCheck() {
        var now = Date()
        var charging = true
        var onAC = true
        var percentage = 59
        var checks: [Int?] = []
        var samples: [Int] = []
        let monitor = BatteryMonitor(read: {
            .battery(BatteryStatus(currentCapacity: percentage, maximumCapacity: 100,
                                   isCharging: charging, isOnACPower: onAC)!)
        }, now: { now })
        monitor.onCheck = { checks.append($0.lowBattery?.percentage) }
        monitor.onSample = { samples.append($0.lowBattery?.percentage ?? -1) }
        defer { monitor.stop() }
        monitor.start()
        #expect(checks == [59])
        for _ in 0..<5 {
            now += 300
            monitor.checkIfDue()
        }
        #expect(checks == [59] && samples == [59, 59, 59, 59, 59], "Charging skips five 5-minute checks")
        now += 300
        monitor.checkIfDue()
        #expect(checks == [59, 59] && samples.count == 5, "The sixth check is the 30-minute reminder")
        // 拔掉电源、仍高于 50%：按 10 分钟档从上次提醒接着算，不立刻再响。
        charging = false
        onAC = false
        now += 300
        monitor.checkIfDue()
        #expect(checks == [59, 59] && samples == [59, 59, 59, 59, 59, 59])
        now += 300
        monitor.checkIfDue()
        #expect(checks == [59, 59, 59])
        // 再次插上充电：30 分钟内不重复提醒。
        charging = true
        onAC = true
        now += 1500
        monitor.checkIfDue()
        #expect(checks.count == 3 && samples.count == 7)
        now += 300
        monitor.checkIfDue()
        #expect(checks == [59, 59, 59, 59])
        // 掉到 50% 及以下即使还在充电，也要等满 30 分钟，不因为跨档立刻提醒。
        percentage = 40
        now += 300
        monitor.checkIfDue()
        #expect(checks.count == 4 && samples.count == 8, "Charging interval overrides the urgent band")
        // 已接电源但停止充电：立刻清掉提醒。
        charging = false
        onAC = true
        now += 300
        monitor.checkIfDue()
        #expect(checks == [59, 59, 59, 59, nil])
    }

    @Test func manualChecksReuseDeliveryAndRestartTheFiveMinuteInterval() {
        var now = Date()
        var checks = 0
        let monitor = BatteryMonitor(read: { .battery(BatteryStatus(currentCapacity: 47, maximumCapacity: 100,
                                                                    isCharging: false, isOnACPower: false)!) }, now: { now })
        monitor.onCheck = { if $0.lowBattery != nil { checks += 1 } }
        monitor.checkNow()
        #expect(checks == 0, "Manual checks must respect the disabled state")
        monitor.start()
        now += 10
        monitor.checkNow()
        #expect(checks == 2 && monitor.lastCheck == now)
        now += 299
        monitor.checkIfDue()
        #expect(checks == 2)
        now += 1
        monitor.checkIfDue()
        #expect(checks == 3, "At or below 50%, the next five-minute check reminds again")
        monitor.stop()
        monitor.checkNow()
        #expect(checks == 3 && monitor.lastCheck == nil)
    }

    @Test func realRunLoopTimerChecksAgainAndStopsWithoutKeepingMonitorAlive() async throws {
        var reads = 0
        var monitor: BatteryMonitor? = BatteryMonitor(read: { reads += 1; return .noBattery }, checkInterval: 0.04)
        weak let released = monitor
        monitor?.start(); monitor?.start()
        #expect(reads == 1)
        let deadline = Date().addingTimeInterval(2)
        while reads < 3 && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reads >= 3, "Exercise the scheduled timer, not just manual polling")
        monitor?.stop()
        let stoppedReads = reads
        try await Task.sleep(for: .milliseconds(120))
        #expect(reads == stoppedReads)
        monitor?.start()
        monitor = nil
        #expect(released == nil, "The run loop must not retain the monitor")
    }

    @Test func suppressBlocksDeliveryUntilTheDeadlineEvenWhileCharging() {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        var charging = false
        var checks: [Int?] = []
        let store = MemoryBatteryReminderSuppressStore()
        let monitor = BatteryMonitor(read: {
            .battery(BatteryStatus(currentCapacity: 48, maximumCapacity: 100,
                                   isCharging: charging, isOnACPower: charging)!)
        }, now: { now }, suppressStore: store)
        monitor.onCheck = { checks.append($0.lowBattery?.percentage) }
        defer { monitor.stop() }
        monitor.start()
        #expect(checks == [48])
        #expect(monitor.suppress(for: 15) == false)
        #expect(monitor.suppress(for: 20))
        charging = true
        now += 19 * 60
        monitor.checkIfDue()
        #expect(checks == [48], "Charge changes stay quiet inside the window")
        // 采样仍是 5 分钟。19 分钟这次刚查过，到期落在下一次采样，不另开更密的轮询。
        now += 5 * 60
        monitor.checkIfDue()
        #expect(checks == [48, 48], "The next sample after 20 minutes alerts even while charging")
        #expect(store.savedUntil == nil)
    }

    @Test func suppressSurvivesStopAndClearingTheSwitchAllowsTheNextLaunch() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = MemoryBatteryReminderSuppressStore()
        let reading = BatteryReading.battery(BatteryStatus(currentCapacity: 40, maximumCapacity: 100,
                                                           isCharging: false, isOnACPower: false)!)
        let first = BatteryMonitor(read: { reading }, now: { now }, suppressStore: store)
        var checks = 0
        first.onCheck = { if $0.lowBattery != nil { checks += 1 } }
        first.start()
        #expect(first.suppress(for: 30))
        first.stop()
        #expect(store.savedUntil != nil)
        let restarted = BatteryMonitor(read: { reading }, now: { now }, suppressStore: store)
        restarted.onCheck = { if $0.lowBattery != nil { checks += 1 } }
        restarted.start()
        #expect(checks == 1, "Relaunch inside the window does not alert")
        restarted.clearSuppress()
        restarted.stop()
        let afterSwitch = BatteryMonitor(read: { reading }, now: { now }, suppressStore: store)
        afterSwitch.onCheck = { if $0.lowBattery != nil { checks += 1 } }
        afterSwitch.start()
        #expect(checks == 2)
        afterSwitch.stop()
    }
}

private final class MemoryBatteryReminderSuppressStore: BatteryReminderSuppressStoring {
    private(set) var savedUntil: Date?
    func load(now: Date) -> Date? {
        guard let savedUntil, savedUntil > now else { self.savedUntil = nil; return nil }
        return savedUntil
    }
    func save(until: Date) { savedUntil = until }
    func clear() { savedUntil = nil }
}
