import Combine
import Foundation

/// Synchronizes new history through a user-selected iCloud Drive folder. It never
/// reads or replaces the system clipboard, and it never opens an iCloud account.
@MainActor
public final class ICloudDriveSyncService: ObservableObject {
    @Published public private(set) var status = "未开启"
    @Published public private(set) var lastSync: Date?
    @Published public private(set) var lastCheck: Date?
    @Published public private(set) var lastUploadConfirmation: Date?
    @Published public private(set) var uploads = CloudUploadSummary()
    @Published public private(set) var peers: [CloudSyncPeerStatus] = []
    public var pendingReceiveCount: Int { peers.reduce(0) { $0 + $1.pendingCount } }
    @Published public private(set) var lastError: String?
    @Published public private(set) var isSyncing = false
    public var policy = RetentionPolicy()
    public var excludedApps = ClipboardReader.defaultExcludedApps
    public var onImport: (() async -> Void)?
    public private(set) var groupID: String?
    private let store: HistoryStore
    private let files: ICloudDriveFiles
    private let automatic: Bool
    private var directory: URL?
    private var generation = 0
    private var timer: Timer?
    private var syncTask: Task<Void, Never>?

    public init(store: HistoryStore, automatic: Bool = true,
                transferState: @escaping @Sendable (URL) throws -> CloudFileTransferState = { try CloudFileTransferState.read($0) }) {
        self.store = store; self.automatic = automatic; files = ICloudDriveFiles(transferState: transferState)
    }

    public func configure(directory next: URL?, groupID nextGroup: String, enabled: Bool, paused: Bool = false) {
        let next = enabled && !paused ? next : nil
        let group = next == nil ? nil : nextGroup
        guard directory != next || groupID != group else {
            if next == nil { status = paused && enabled ? "已随记录暂停" : enabled ? "请选择 iCloud Drive 文件夹" : "未开启" }
            return
        }
        stop()
        directory = next; groupID = group
        status = paused && enabled ? "已随记录暂停" : enabled ? "等待更新同步文件" : "未开启"
        guard next != nil, automatic else { return }
        let timer = Timer(timeInterval: LANSyncService.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.synchronize() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        synchronize()
    }

    public func unavailable(_ message: String) {
        stop(); status = "无法访问同步文件夹"; lastError = message
    }

    @discardableResult
    public func synchronize() -> Task<Void, Never>? {
        if let syncTask { return syncTask }
        guard let directory, let groupID else { return nil }
        let version = generation
        isSyncing = true; lastError = nil; status = "正在更新同步文件…"
        let task = Task { [weak self] in
            guard let self else { return }
            let access = directory.startAccessingSecurityScopedResource()
            defer {
                if access { directory.stopAccessingSecurityScopedResource() }
                if version == generation { syncTask = nil; isSyncing = false }
            }
            do {
                let deviceID = try await store.syncDeviceID()
                try Task.checkCancellation()
                try await files.prepare(root: directory, deviceID: deviceID)
                var cursor: Int64 = 0
                var sequences: [Int64] = []
                while true {
                    try Task.checkCancellation()
                    let batch = try await store.syncBatch(groupID: groupID, after: cursor,
                        deviceName: Host.current().localizedName ?? "Mac", excludedApps: excludedApps)
                    try await files.writeRecords(batch, root: directory)
                    sequences += batch.records.map(\.sequence)
                    guard sequences.count <= 100_000 else { throw LANSyncError.oversized }
                    cursor = batch.cursor
                    if !batch.hasMore { break }
                }
                try await files.writeIndex(CloudHistoryIndex(deviceID: deviceID, deviceName: String((Host.current().localizedName ?? "Mac").prefix(100)),
                                                            cursor: cursor, sequences: sequences), root: directory)
                let listing = try await files.indexes(root: directory, excluding: deviceID)
                var peerReports = listing.unavailable
                var imported = false
                for index in listing.indexes {
                    var peer = CloudSyncPeerStatus(id: index.deviceID, name: index.deviceName, pendingCount: 0, error: nil)
                    do {
                        for _ in 0..<1000 {
                            try Task.checkCancellation()
                            let after = try await store.syncCursor(groupID: groupID, deviceID: index.deviceID)
                            peer.pendingCount = index.sequences.filter { $0 > after }.count
                            guard index.cursor > after else { break }
                            guard let batch = try await files.batch(index, after: after, root: directory) else { break }
                            let drafts = try batch.validatedDrafts(after: after, excludedApps: excludedApps)
                            try Task.checkCancellation()
                            guard version == generation else { throw CancellationError() }
                            let saved = try await store.importSyncBatch(batch, drafts: drafts, groupID: groupID, after: after, policy: policy)
                            imported = imported || (saved && !drafts.isEmpty)
                            if !batch.hasMore { peer.pendingCount = 0; break }
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { peer.error = error.localizedDescription }
                    peerReports.append(peer)
                }
                let uploadReport = try await files.uploadSummary(root: directory, deviceID: deviceID, sequences: sequences)
                guard version == generation, !Task.isCancelled else { return }
                uploads = uploadReport; peers = peerReports
                let errors = peerReports.compactMap(\.error) + uploadReport.errors
                lastCheck = Date()
                lastUploadConfirmation = uploadReport.allUploaded ? lastCheck : nil
                lastError = errors.isEmpty ? nil : errors.prefix(3).joined(separator: "\n")
                if imported { await onImport?() }
                guard version == generation, !Task.isCancelled else { return }
                if !errors.isEmpty { status = "部分项目失败，下次自动重试" }
                else if pendingReceiveCount > 0 { status = "等待下载或接收 \(pendingReceiveCount) 条" }
                else if peers.contains(where: \.waitingForIndex) { status = "等待其他设备的索引下载" }
                else if uploadReport.pendingCount > 0 { status = "等待上传 \(uploadReport.pendingCount) 个文件" }
                else if uploadReport.allUploaded { status = "本机文件已上传到 iCloud"; lastSync = lastCheck }
                else { status = "本机文件已更新，云端状态未确认"; lastSync = lastCheck }
            } catch is CancellationError {} catch {
                if version == generation { lastCheck = Date(); lastError = error.localizedDescription; status = "同步失败，下次自动重试" }
            }
        }
        syncTask = task
        return task
    }

    public func stop() {
        generation += 1
        timer?.invalidate(); timer = nil
        syncTask?.cancel(); syncTask = nil
        directory = nil; groupID = nil
        isSyncing = false; status = "未开启"; lastError = nil
        lastCheck = nil; lastSync = nil; lastUploadConfirmation = nil
        uploads = CloudUploadSummary(); peers = []
    }
}
