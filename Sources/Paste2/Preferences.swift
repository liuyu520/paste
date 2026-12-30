import AppKit
import Combine
import Paste2Core
import KeyboardShortcuts

@MainActor
final class Preferences: ObservableObject {
    // 仅匹配面板本地按键，不能把此组合注册成全局热键。
    @Published var temporaryShortcut: KeyboardShortcuts.Shortcut? {
        didSet { defaults.set(try? JSONEncoder().encode(temporaryShortcut), forKey: "temporaryShortcut") }
    }
    private let defaults: UserDefaults
    private let syncCodeStorage: SyncCodeStorage
    enum Change { case retention, exclusions, lanSync, cloudSync, battery, feige, hover }
    let changes = PassthroughSubject<Change, Never>()
    @Published var maxItems: Int { didSet { defaults.set(maxItems, forKey: "maxItems"); if oldValue != maxItems { changes.send(.retention) } } }
    @Published var maxDays: Int { didSet { defaults.set(maxDays, forKey: "maxDays"); if oldValue != maxDays { changes.send(.retention) } } }
    @Published var pasteAutomatically: Bool { didSet { defaults.set(pasteAutomatically, forKey: "pasteAutomatically") } }
    @Published var alwaysPastePlainText: Bool { didSet { defaults.set(alwaysPastePlainText, forKey: "alwaysPastePlainText") } }
    @Published var automaticallyRecognizeImages: Bool { didSet { defaults.set(automaticallyRecognizeImages, forKey: "automaticallyRecognizeImages") } }
    @Published var soundEnabled: Bool { didSet { defaults.set(soundEnabled, forKey: "soundEnabled") } }
    static let hoverDelays = [300, 500, 800, 1000]
    @Published var hoverCenterEnabled: Bool { didSet { saveHover(hoverCenterEnabled, oldValue, "hoverCenterEnabled") } }
    @Published var hoverDelayMS: Int { didSet { saveHover(hoverDelayMS, oldValue, "hoverDelayMS") } }
    @Published var hoverPulseEnabled: Bool { didSet { saveHover(hoverPulseEnabled, oldValue, "hoverPulseEnabled") } }
    @Published var hoverPreviewEnabled: Bool { didSet { saveHover(hoverPreviewEnabled, oldValue, "hoverPreviewEnabled") } }
    @Published var hoverEdgeScrollEnabled: Bool { didSet { saveHover(hoverEdgeScrollEnabled, oldValue, "hoverEdgeScrollEnabled") } }

    private func saveHover<Value: Equatable>(_ value: Value, _ oldValue: Value, _ key: String) {
        guard value != oldValue else { return }
        defaults.set(value, forKey: key)
        changes.send(.hover)
    }

    @Published var batteryMonitoringEnabled: Bool { didSet { defaults.set(batteryMonitoringEnabled, forKey: "batteryMonitoringEnabled"); if oldValue != batteryMonitoringEnabled { changes.send(.battery) } } }
    @Published var excludedApps: String { didSet { defaults.set(excludedApps, forKey: "excludedApps"); if oldValue != excludedApps { changes.send(.exclusions) } } }
    @Published var appearance: String { didSet { defaults.set(appearance, forKey: "appearance"); applyAppearance() } }
    @Published var lanSyncEnabled: Bool { didSet { defaults.set(lanSyncEnabled, forKey: "lanSyncEnabled"); if oldValue != lanSyncEnabled { changes.send(.lanSync) } } }
    @Published private(set) var lanSyncCode: String
    @Published private(set) var syncCodeError: String?
    @Published var lanSyncUpdatesClipboard: Bool { didSet { defaults.set(lanSyncUpdatesClipboard, forKey: "lanSyncUpdatesClipboard"); if oldValue != lanSyncUpdatesClipboard { changes.send(.lanSync) } } }
    /// 飞鸽接入使用同一条同步码，但是独立开关；不开启 Mac 之间的一分钟同步。
    @Published var feigeIngestEnabled: Bool { didSet { defaults.set(feigeIngestEnabled, forKey: "feigeIngestEnabled"); if oldValue != feigeIngestEnabled { changes.send(.feige) } } }
    @Published var feigeIngestUpdatesClipboard: Bool { didSet { defaults.set(feigeIngestUpdatesClipboard, forKey: "feigeIngestUpdatesClipboard"); if oldValue != feigeIngestUpdatesClipboard { changes.send(.feige) } } }
    @Published var iCloudSyncEnabled: Bool { didSet { defaults.set(iCloudSyncEnabled, forKey: "iCloudSyncEnabled"); if oldValue != iCloudSyncEnabled { changes.send(.cloudSync) } } }
    @Published var iCloudFolderBookmark: Data? { didSet { defaults.set(iCloudFolderBookmark, forKey: "iCloudFolderBookmark"); if oldValue != iCloudFolderBookmark { changes.send(.cloudSync) } } }
    @Published private(set) var iCloudSyncScope: String { didSet { defaults.set(iCloudSyncScope, forKey: "iCloudSyncScope") } }

    init(defaults: UserDefaults = .standard, syncCodeStorage: SyncCodeStorage = .keychain) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "temporaryShortcut") {
            temporaryShortcut = try? JSONDecoder().decode(KeyboardShortcuts.Shortcut?.self, from: data)
        } else {
            temporaryShortcut = .init(.t, modifiers: [.command, .shift])
        }
        self.syncCodeStorage = syncCodeStorage
        defaults.register(defaults: ["maxItems": 1000, "maxDays": 30, "pasteAutomatically": true,
                                     "alwaysPastePlainText": false, "automaticallyRecognizeImages": false, "soundEnabled": false, "batteryMonitoringEnabled": true,
                                     "hoverCenterEnabled": true, "hoverDelayMS": 500, "hoverPulseEnabled": true,
                                     "hoverPreviewEnabled": true, "hoverEdgeScrollEnabled": false,
                                     "appearance": "system", "lanSyncEnabled": false,
                                     "lanSyncUpdatesClipboard": true, "feigeIngestEnabled": false,
                                     "feigeIngestUpdatesClipboard": true, "iCloudSyncEnabled": false,
                                     "excludedApps": ClipboardReader.defaultExcludedApps.sorted().joined(separator: "\n")])
        maxItems = defaults.integer(forKey: "maxItems")
        maxDays = defaults.integer(forKey: "maxDays")
        pasteAutomatically = defaults.bool(forKey: "pasteAutomatically")
        alwaysPastePlainText = defaults.bool(forKey: "alwaysPastePlainText")
        automaticallyRecognizeImages = defaults.bool(forKey: "automaticallyRecognizeImages")
        soundEnabled = defaults.bool(forKey: "soundEnabled")
        hoverCenterEnabled = defaults.bool(forKey: "hoverCenterEnabled")
        let delay = defaults.integer(forKey: "hoverDelayMS")
        hoverDelayMS = Self.hoverDelays.contains(delay) ? delay : 500
        hoverPulseEnabled = defaults.bool(forKey: "hoverPulseEnabled")
        hoverPreviewEnabled = defaults.bool(forKey: "hoverPreviewEnabled")
        hoverEdgeScrollEnabled = defaults.bool(forKey: "hoverEdgeScrollEnabled")
        batteryMonitoringEnabled = defaults.bool(forKey: "batteryMonitoringEnabled")
        excludedApps = defaults.string(forKey: "excludedApps") ?? ""
        appearance = defaults.string(forKey: "appearance") ?? "system"
        lanSyncEnabled = defaults.bool(forKey: "lanSyncEnabled")
        let legacyCode = defaults.string(forKey: "lanSyncCode")
        do {
            lanSyncCode = try syncCodeStorage.load(legacyCode: legacyCode)
            defaults.removeObject(forKey: "lanSyncCode")
        } catch {
            // Keep an existing legacy group usable when Keychain access fails.
            lanSyncCode = legacyCode ?? ""
            syncCodeError = Self.syncCodeFailure
        }
        lanSyncUpdatesClipboard = defaults.bool(forKey: "lanSyncUpdatesClipboard")
        feigeIngestEnabled = defaults.bool(forKey: "feigeIngestEnabled")
        feigeIngestUpdatesClipboard = defaults.bool(forKey: "feigeIngestUpdatesClipboard")
        iCloudSyncEnabled = defaults.bool(forKey: "iCloudSyncEnabled")
        iCloudFolderBookmark = defaults.data(forKey: "iCloudFolderBookmark")
        iCloudSyncScope = defaults.string(forKey: "iCloudSyncScope") ?? "icloud-drive-\(UUID())"
        defaults.set(iCloudSyncScope, forKey: "iCloudSyncScope")
    }

    private static let syncCodeFailure = "无法访问钥匙串或确认同步码已保存。原有同步码不会被自动替换；请解锁钥匙串后重试。"

    func setLANSyncCode(_ code: String) throws {
        do {
            let saved = try syncCodeStorage.save(code)
            defaults.removeObject(forKey: "lanSyncCode")
            lanSyncCode = saved
            syncCodeError = nil
            changes.send(.lanSync)
        } catch {
            syncCodeError = Self.syncCodeFailure
            throw error
        }
    }

    func retrySyncCode() {
        do {
            let code = try syncCodeStorage.load(legacyCode: defaults.string(forKey: "lanSyncCode"))
            defaults.removeObject(forKey: "lanSyncCode")
            lanSyncCode = code
            syncCodeError = nil
            changes.send(.lanSync)
        } catch { syncCodeError = Self.syncCodeFailure }
    }

    var policy: RetentionPolicy { .init(maxItems: maxItems, maxDays: maxDays) }
    func iCloudDirectory() throws -> URL? {
        guard let bookmark = iCloudFolderBookmark else { return nil }
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)
    }

    func selectICloudDirectory(_ url: URL) throws {
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let previous = try? iCloudDirectory()
        if previous?.standardizedFileURL != url.standardizedFileURL { iCloudSyncScope = "icloud-drive-\(UUID())" }
        iCloudFolderBookmark = bookmark
    }
    var excludedBundleIDs: Set<String> {
        Set(excludedApps.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init))
    }
    func applyAppearance() {
        NSApp.appearance = appearance == "dark" ? NSAppearance(named: .darkAqua) : appearance == "light" ? NSAppearance(named: .aqua) : nil
    }
}
