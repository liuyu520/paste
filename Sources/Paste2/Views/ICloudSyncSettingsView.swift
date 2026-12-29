import SwiftUI
import Paste2Core

struct ICloudSyncSettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var sync: ICloudDriveSyncService
    @State private var selectionError: String?
    @State private var detailsExpanded: Bool

    init(preferences: Preferences, sync: ICloudDriveSyncService, initiallyExpanded: Bool = false) {
        self.preferences = preferences; self.sync = sync
        _detailsExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        Toggle("iCloud 同步", isOn: Binding(get: { preferences.iCloudSyncEnabled }, set: setEnabled))
            .accessibilityIdentifier("icloud-sync-enabled")
        if preferences.iCloudSyncEnabled || preferences.iCloudFolderBookmark != nil {
            DisclosureGroup(isExpanded: $detailsExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Button("选择文件夹…", action: selectFolder)
                        Spacer()
                        Button(sync.lastError == nil ? "立即同步" : "重试同步") { sync.synchronize() }.disabled(sync.groupID == nil || sync.isSyncing)
                    }.font(.system(size: 11))
                    if let folder = try? preferences.iCloudDirectory() {
                        Text(folder.path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        Button(NimbleCommander.actionTitle) { openInNimbleCommander(folder) }
                            .buttonStyle(.link)
                            .help("用 Nimble Commander 打开当前同步文件夹")
                            .accessibilityIdentifier("open-icloud-folder-in-nimble-commander")
                    }
                    if let date = sync.lastCheck, preferences.iCloudSyncEnabled {
                        Text("上次检查 \(date.formatted(date: .omitted, time: .shortened)) · 上传不代表其他 Mac 已接收")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    if sync.groupID != nil {
                        Text("本机文件 \(sync.uploads.fileCount) · 已上传 \(sync.uploads.uploadedCount) · 待上传 \(sync.uploads.pendingCount) · 待接收 \(sync.pendingReceiveCount)")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                        if sync.uploads.unknownCount > 0 {
                            Text("\(sync.uploads.unknownCount) 个文件的云端状态未确认，请检查 iCloud Drive 是否开启。")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        ForEach(sync.peers) { peer in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack { Text(peer.name); Spacer(); Text(peer.status).foregroundStyle(.secondary) }
                                if let error = peer.error { Text(error).foregroundStyle(.red).lineLimit(3) }
                            }.font(.system(size: 10))
                        }
                    }
                    Text("两台 Mac 选择同一私人 iCloud Drive 文件夹，每分钟同步开启后新增的历史；不覆盖当前剪贴板。暂停记录会同时暂停同步。关闭后已上传的文件仍保留，可在所选文件夹中管理。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(sync.status, systemImage: sync.isSyncing ? "arrow.triangle.2.circlepath.icloud" : "icloud")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error = selectionError ?? sync.lastError {
                Text(error).font(.system(size: 10)).foregroundStyle(.red)
            }
        } else {
            Text("通过 iCloud Drive 文件夹在自己的 Mac 之间同步新历史。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            if let selectionError { Text(selectionError).font(.system(size: 10)).foregroundStyle(.red) }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        selectionError = nil
        if enabled && preferences.iCloudFolderBookmark == nil { selectFolder() }
        else { preferences.iCloudSyncEnabled = enabled }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择 iCloud Drive 同步文件夹"
        panel.message = "两台 Mac 请选择 iCloud Drive 中的同一个文件夹。仅同步开启后的新历史，文件引用和已排除的应用不会上传。"
        panel.prompt = "用于同步"
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey])
                    let cloudRoot = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
                        .resolvingSymlinksInPath().path
                    let selected = url.resolvingSymlinksInPath().path
                    guard values.isUbiquitousItem == true || selected == cloudRoot || selected.hasPrefix(cloudRoot + "/") else {
                        selectionError = "请选择 iCloud Drive 中的文件夹，并在系统设置中开启 iCloud Drive。"
                        return
                    }
                    try preferences.selectICloudDirectory(url)
                    preferences.iCloudSyncEnabled = true
                    selectionError = nil
                } catch { selectionError = error.localizedDescription }
            }
        }
    }

    private func openInNimbleCommander(_ folder: URL) {
        selectionError = nil
        let resolution = FolderLocations.resolve(fileURLs: [folder], text: "")
        guard case .open(let directories) = resolution else {
            selectionError = FolderLocations.message(for: resolution)
            return
        }
        NimbleCommander.open(directories) { failure in
            selectionError = failure
        }
    }
}
