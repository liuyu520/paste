import AppKit
import Paste2Core

/// 只通过 Nimble Commander 打开文件夹。找不到应用时不回退到访达。
enum NimbleCommander {
    static let bundleIdentifier = "info.filesmanager.Files"
    static let actionTitle = "在 Nimble Commander 中打开"
    static let missingAppMessage = "未找到 Nimble Commander。请先安装后再打开文件夹。"

    @MainActor
    static func open(_ directories: [URL], completion: @escaping @MainActor (String?) -> Void) {
        guard !directories.isEmpty else {
            completion(FolderLocations.missingMessage)
            return
        }
        guard let app = applicationURL() else {
            completion(missingAppMessage)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(directories, withApplicationAt: app, configuration: configuration) { _, error in
            let failure = error.map { "无法用 Nimble Commander 打开文件夹：\($0.localizedDescription)" }
            Task { @MainActor in completion(failure) }
        }
    }

    /// 正式安装优先于 Launch Services 返回的隐藏副本。
    static func applicationURL() -> URL? {
        let standard = URL(fileURLWithPath: "/Applications/Nimble Commander.app")
        if Bundle(url: standard)?.bundleIdentifier == bundleIdentifier { return standard }
        return FolderLocations.preferredApplication(
            among: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleIdentifier))
    }
}
