import Foundation

struct ApplicationBuildInfo {
    let version: String
    let build: String
    let revision: String
    let builtAt: String
    let location: String

    static let current = Self(info: Bundle.main.infoDictionary ?? [:], location: Bundle.main.bundleURL.path)

    init(info: [String: Any], location: String) {
        version = info["CFBundleShortVersionString"] as? String ?? "开发版"
        build = info["CFBundleVersion"] as? String ?? "—"
        revision = info["Paste2BuildRevision"] as? String ?? "未标记"
        if let value = info["Paste2BuildDate"] as? String, let date = ISO8601DateFormatter().date(from: value) {
            builtAt = date.formatted(date: .numeric, time: .standard)
        } else { builtAt = "未标记" }
        self.location = location
    }

    var label: String { "\(version) (\(build))" }
}
