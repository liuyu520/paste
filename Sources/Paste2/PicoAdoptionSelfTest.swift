import AppKit
import SwiftUI
import Paste2Core

@MainActor
enum PicoAdoptionSelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        try verifyCredentialMigration()
        try await verifyScopedSettings()
        try await verifyPreview(delegate: delegate, directory: directory)
        let model = delegate.model
        let previousError = model.error
        let previousQuery = model.query
        defer { model.error = previousError; model.query = previousQuery }
        model.error = "PRIVATE_ERROR_FIXTURE"
        model.query = "PRIVATE_SEARCH_FIXTURE"
        let reportDate = Date(timeIntervalSince1970: 1_800_000_000)
        let report = DiagnosticsReport.render(model: model, accessibilityTrusted: false, at: reportDate)
        guard !report.contains("PRIVATE_ERROR_FIXTURE"), !report.contains("PRIVATE_SEARCH_FIXTURE"),
              !report.contains(model.preferences.lanSyncCode), report.contains("accessibility_trusted: false") else {
            throw SelfTest.Failure("diagnostics leaked content or lost permission state")
        }
        let url = directory.appendingPathComponent("diagnostics-fixture.txt")
        try DiagnosticsReport.write(model: model, accessibilityTrusted: false, to: url, at: reportDate)
        // 语义校验：属主可读写、其他人无任何权限。exFAT 等文件系统会把 0o600 归一成 0o700。
        let permissions = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        guard try String(contentsOf: url, encoding: .utf8) == report,
              permissions & 0o077 == 0, permissions & 0o200 != 0 else {
            throw SelfTest.Failure("diagnostics export or file permissions failed")
        }
        print("Pico reuse checks passed: credential migration/failure recovery, scoped preferences, Markdown original copy and private diagnostics")
    }

    private static func verifyCredentialMigration() throws {
        let suite = "local.paste2.credentials-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = String(repeating: "a", count: 32)
        let next = String(repeating: "b", count: 32)
        defaults.set(old, forKey: "lanSyncCode")
        var value: String?
        var failWrite = true
        let storage = SyncCodeStorage(read: { value }, write: {
            if failWrite { throw KeychainStoreError.unexpectedStatus(-1) }
            value = $0
        })
        let preferences = Preferences(defaults: defaults, syncCodeStorage: storage)
        guard preferences.lanSyncCode == old, preferences.syncCodeError != nil,
              defaults.string(forKey: "lanSyncCode") == old else { throw SelfTest.Failure("failed migration lost the legacy code") }
        failWrite = false
        preferences.retrySyncCode()
        guard value == old, preferences.syncCodeError == nil, defaults.object(forKey: "lanSyncCode") == nil else {
            throw SelfTest.Failure("retry did not complete verified migration")
        }
        failWrite = true
        do { try preferences.setLANSyncCode(next); throw SelfTest.Failure("failed save reported success") }
        catch is KeychainStoreError {}
        guard preferences.lanSyncCode == old else { throw SelfTest.Failure("failed save changed active group") }
        failWrite = false
        try preferences.setLANSyncCode(next)
        let reopened = Preferences(defaults: defaults, syncCodeStorage: storage)
        guard reopened.lanSyncCode == next, defaults.object(forKey: "lanSyncCode") == nil else {
            throw SelfTest.Failure("saved keychain code did not survive reopening")
        }
        let unreadable = SyncCodeStorage(read: { throw KeychainStoreError.unexpectedStatus(-1) }, write: { _ in
            throw SelfTest.Failure("read failure must not trigger a write")
        })
        let locked = Preferences(defaults: defaults, syncCodeStorage: unreadable)
        guard locked.lanSyncCode.isEmpty, locked.syncCodeError != nil else { throw SelfTest.Failure("locked Keychain silently rotated group") }
    }

    private static func verifyScopedSettings() async throws {
        let suite = "local.paste2.scoped-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let preferences = Preferences(defaults: defaults, syncCodeStorage: .memory())
        let board = NSPasteboard(name: .init(suite))
        let store = try HistoryStore()
        let model = AppModel(store: store, preferences: preferences, pasteboard: board,
                             networkDiscovery: false, automaticCloudSync: false,
                             batteryMonitor: BatteryMonitor(read: { .noBattery }), notificationEnvironment: .isolated,
                             speechEnvironment: .isolated)
        defer { model.stopServices(); board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data("expired fixture".utf8)])])
        let draft = ClipboardReader.draft(from: payload, date: Date().addingTimeInterval(-90 * 86400))!
        try await store.capture(draft, policy: .init(maxDays: 0))
        await model.reload()
        let refresh = model.refreshToken
        preferences.soundEnabled.toggle()
        preferences.alwaysPastePlainText.toggle()
        preferences.automaticallyRecognizeImages.toggle()
        try await Task.sleep(for: .milliseconds(100))
        guard model.refreshToken == refresh, try await store.stats().count == 1, model.diagnostics.snapshot().isEmpty else {
            throw SelfTest.Failure("unrelated preferences triggered retention or service changes")
        }
        preferences.excludedApps = "fixture.excluded"
        guard model.monitor.excludedApps == ["fixture.excluded"], model.lanSync.excludedApps == ["fixture.excluded"],
              model.iCloudSync.excludedApps == ["fixture.excluded"] else { throw SelfTest.Failure("exclusions were not applied immediately") }
        preferences.maxDays = 7
        for _ in 0..<100 {
            if try await store.stats().count == 0, model.refreshToken > refresh { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard try await store.stats().count == 0, model.clips.isEmpty else { throw SelfTest.Failure("retention change did not prune and refresh") }
    }

    private static func verifyPreview(delegate: AppDelegate, directory: URL) async throws {
        let text = "# Markdown 预览\n\n这是 **重点**，复制时保留原文。\n\n3. 保留序号\n5. 支持中文\n\n```swift\nlet greeting = \"你好\"\n```\n\n> 原始格式不会被改写"
        let inline = MarkdownCard.inline("[外部链接](https://example.invalid)", fontSize: 13, accentColor: .blue)
        guard inline.runs.allSatisfy({ $0.link == nil }) else { throw SelfTest.Failure("Markdown link remained active") }
        let literal = MarkdownCard.inline("`**literal**`", fontSize: 13, accentColor: .blue)
        guard String(literal.characters) == "**literal**" else { throw SelfTest.Failure("inline code lost its original markers") }
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)])])
        let draft = ClipboardReader.draft(from: payload)!
        let id = try await delegate.model.store.capture(draft)
        let clip = try await delegate.model.store.clips().first { $0.id == id }!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 470), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for (name, appearance) in [("markdown-light", NSAppearance.Name.aqua), ("markdown-dark", .darkAqua)] {
            let view = NSHostingView(rootView: PreviewView(model: delegate.model, clip: clip)
                .background(Color(nsColor: .windowBackgroundColor)))
            window.contentView = view; window.appearance = NSAppearance(named: appearance)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            try SelfTest.render(view, to: directory.appendingPathComponent("\(name).png"))
        }
        let raw = NSHostingView(rootView: TextContentPreview(text: text, kind: clip.kind, rendered: .constant(false))
            .padding(20).frame(width: 620, height: 400).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = raw; window.appearance = NSAppearance(named: .aqua)
        raw.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try SelfTest.render(raw, to: directory.appendingPathComponent("markdown-source.png"))
        await delegate.use(clip, plainText: false, copyOnly: true).value
        guard delegate.model.pasteboard.string(forType: .string) == text,
              try await delegate.model.store.payload(for: id) == payload else { throw SelfTest.Failure("Markdown preview altered original copy") }
        try await delegate.model.store.delete(id)
        await delegate.model.reload()
    }
}
