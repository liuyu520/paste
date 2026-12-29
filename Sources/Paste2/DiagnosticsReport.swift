import AppKit
import Paste2Core

@MainActor
enum DiagnosticsReport {
    /// Explicit allowlist: no payload, title, query, sync code, peer name,
    /// cloud folder, application exclusion list or arbitrary error text.
    static func render(model: AppModel, accessibilityTrusted: Bool,
                       build: ApplicationBuildInfo = .current, at date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let location = build.location.hasPrefix(home + "/") ? "~" + build.location.dropFirst(home.count) : build.location
        let lines = [
            "Paste2 诊断报告",
            "本机生成，未自动上传；不包含剪贴板正文、搜索词、同步码或原始错误信息。",
            "generated_at: \(formatter.string(from: date))",
            "version: \(build.label)", "revision: \(build.revision)", "built_at: \(build.builtAt)",
            "app_location: \(location)", "macos: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "accessibility_trusted: \(accessibilityTrusted)",
            "paused: \(model.isPaused)", "automatic_paste: \(model.preferences.pasteAutomatically)",
            "history_count: \(model.totalCount)", "payload_bytes: \(model.storedBytes)",
            "has_operation_error: \(model.error != nil)",
            "sync_code_storage_error: \(model.preferences.syncCodeError != nil)",
            "lan_enabled: \(model.preferences.lanSyncEnabled)", "lan_peers: \(model.lanSync.peerCount)",
            "lan_last_sync: \(model.lanSync.lastSync.map(formatter.string) ?? "none")",
            "lan_has_error: \(model.lanSync.lastError != nil)",
            "feige_ingest: \(model.preferences.feigeIngestEnabled)",
            "feige_updates_clipboard: \(model.preferences.feigeIngestUpdatesClipboard)",
            "cloud_enabled: \(model.preferences.iCloudSyncEnabled)",
            "cloud_pending_receive: \(model.iCloudSync.pendingReceiveCount)",
            "cloud_pending_upload: \(model.iCloudSync.uploads.pendingCount)",
            "cloud_has_error: \(model.iCloudSync.lastError != nil)",
            "[recent_events]"
        ]
        let events = model.diagnostics.snapshot().map { entry in
            "\(formatter.string(from: entry.date)) \(entry.event.rawValue)" + (entry.code.map { " code=\($0)" } ?? "")
        }
        return (lines + events).joined(separator: "\n") + "\n"
    }

    static func write(model: AppModel, accessibilityTrusted: Bool, to url: URL, at date: Date = Date()) throws {
        let data = Data(render(model: model, accessibilityTrusted: accessibilityTrusted, at: date).utf8)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        model.diagnostics.record(.reportExported)
    }
}
