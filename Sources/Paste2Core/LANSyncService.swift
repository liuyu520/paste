import AppKit
import Combine
import Network

@MainActor
public final class LANSyncService: ObservableObject {
    public static let interval: TimeInterval = 60
    @Published public private(set) var status = "未开启"
    @Published public private(set) var peerCount = 0
    @Published public private(set) var lastSync: Date?
    @Published public private(set) var lastError: String?
    public var policy = RetentionPolicy()
    public var excludedApps = ClipboardReader.defaultExcludedApps
    public var updatesClipboard = true
    public var onImport: (() async -> Void)?
    public private(set) var group: LANSyncGroup?
    private let store: HistoryStore
    private let pasteboard: NSPasteboard
    let transport = LANSyncTransport()
    private let discovery: Bool
    private var timer: Timer?
    private var startTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var generation = 0
    private var clipboardChange: Int
    private var localClipboardVersion = 0
    private var clipboardDate = Date()
    private var clipboardDeviceID = ""

    public init(store: HistoryStore, pasteboard: NSPasteboard, discovery: Bool = true) {
        self.store = store; self.pasteboard = pasteboard; self.discovery = discovery
        clipboardChange = pasteboard.changeCount
        transport.onChange = { [weak self] in
            guard let self else { return }
            self.peerCount = self.transport.peers.count
            self.lastError = self.transport.availabilityError
            self.status = self.peerCount == 0 ? "等待同组设备 · 每分钟同步" : "已发现 \(self.peerCount) 台设备 · 每分钟同步"
        }
        transport.onError = { [weak self] error in self?.lastError = error }
    }

    public func configure(group next: LANSyncGroup?, paused: Bool = false) {
        let next = paused ? nil : next
        guard group != next else {
            if next == nil { status = paused ? "已随记录暂停" : "未开启" }
            return
        }
        stop()
        group = next
        status = paused ? "已随记录暂停" : "未开启"
        guard let next else { return }
        status = "正在发现同组设备…"
        let version = generation
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                let deviceID = try await store.syncDeviceID()
                guard version == generation, !Task.isCancelled else { return }
                transport.provideBatch = { [weak self] after, collectionsAfter in
                    guard let self, self.group == next, self.generation == version else { throw LANSyncError.stopped }
                    return try await self.store.syncBatch(groupID: next.id, after: after,
                                                         deviceName: Host.current().localizedName ?? "Mac",
                                                         excludedApps: self.excludedApps, collectionsAfter: collectionsAfter)
                }
                let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.synchronize() }
                }
                timer.tolerance = 1
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
                try transport.start(group: next, deviceID: deviceID, discover: discovery)
            } catch { if version == generation { lastError = error.localizedDescription } }
        }
    }

    /// Called by the existing monitor, including skipped/secret copies. Such a copy must not be overwritten by an older remote one.
    public func observeClipboardChange() {
        guard pasteboard.changeCount != clipboardChange else { return }
        clipboardChange = pasteboard.changeCount
        localClipboardVersion += 1
        clipboardDate = Date()
        clipboardDeviceID = "~"
    }

    public func synchronize() {
        guard let group, syncTask == nil else { return }
        let version = generation
        lastError = transport.availabilityError
        syncTask = Task { [weak self] in
            guard let self else { return }
            defer { if version == generation { syncTask = nil } }
            if transport.needsRestart {
                do {
                    let deviceID = try await store.syncDeviceID()
                    guard version == generation, !Task.isCancelled else { return }
                    try transport.start(group: group, deviceID: deviceID, discover: discovery)
                } catch { if version == generation { lastError = error.localizedDescription } }
                return
            }
            let peers = transport.peers.sorted { $0.key < $1.key }
            // Bound simultaneous payloads, and give all discovered peers a turn.
            await withTaskGroup(of: Void.self) { tasks in
                var iterator = peers.makeIterator()
                for _ in 0..<4 {
                    if let peer = iterator.next() {
                        tasks.addTask { @MainActor in await self.pull(peer.value, deviceID: peer.key, group: group, version: version) }
                    }
                }
                while await tasks.next() != nil {
                    if let peer = iterator.next(), !Task.isCancelled {
                        tasks.addTask { @MainActor in await self.pull(peer.value, deviceID: peer.key, group: group, version: version) }
                    }
                }
            }
        }
    }

    private func pull(_ endpoint: NWEndpoint, deviceID: String, group: LANSyncGroup, version: Int) async {
        do {
            for _ in 0..<16 {
                guard version == generation, !Task.isCancelled else { return }
                let cursor = try await store.syncCursor(groupID: group.id, deviceID: deviceID)
                let collectionsCursor = try await store.collectionSyncCursor(groupID: group.id, deviceID: deviceID)
                guard version == generation, !Task.isCancelled else { return }
                observeClipboardChange()
                let baseline = localClipboardVersion
                let batch = try await transport.pull(from: endpoint, deviceID: deviceID, after: cursor, collectionsAfter: collectionsCursor)
                guard version == generation, !Task.isCancelled else { return }
                try await accept(batch, after: cursor, group: group, clipboardVersion: baseline, collectionsAfter: collectionsCursor)
                guard version == generation else { return }
                lastSync = Date()
                if !batch.hasMore && batch.collections?.hasMore != true { break }
            }
        } catch {
            if version == generation, !Task.isCancelled { lastError = error.localizedDescription }
        }
    }

    func accept(_ batch: LANSyncBatch, after: Int64, group: LANSyncGroup, clipboardVersion: Int? = nil,
                collectionsAfter: Int64? = nil) async throws {
        guard self.group == group else { throw LANSyncError.stopped }
        let version = generation
        let drafts = try batch.validatedDrafts(after: after, excludedApps: excludedApps)
        var collectionDrafts: [CaptureDraft] = []
        if let collections = batch.collections {
            guard let collectionsAfter else { throw LANSyncError.invalidMessage }
            collectionDrafts = try collections.validatedDrafts(after: collectionsAfter, batch: batch, excludedApps: excludedApps)
            if collections.hasMore && collections.cursor == collectionsAfter && batch.cursor == after {
                throw LANSyncError.invalidMessage
            }
        }
        observeClipboardChange()
        let baseline = clipboardVersion ?? localClipboardVersion
        let imported = try await store.importSyncBatch(batch, drafts: drafts, groupID: group.id, after: after, policy: policy,
                                                       collectionsAfter: collectionsAfter, collectionDrafts: collectionDrafts,
                                                       excludedApps: excludedApps)
        guard imported, self.group == group, version == generation else { return }
        observeClipboardChange()
        // Any copy during the database await wins, including content excluded by privacy rules.
        if updatesClipboard, baseline == localClipboardVersion,
           let latest = drafts.max(by: { $0.date < $1.date }),
           latest.date > clipboardDate || (latest.date == clipboardDate && batch.deviceID > clipboardDeviceID) {
            guard ClipboardReader.write(latest.payload, to: pasteboard, sourceBundleID: latest.sourceBundleID) else {
                throw LANSyncError.disconnected
            }
            clipboardChange = pasteboard.changeCount
            clipboardDate = latest.date
            clipboardDeviceID = batch.deviceID
        }
        if !drafts.isEmpty || batch.collections?.records.isEmpty == false { await onImport?() }
    }

    public func stop() {
        generation += 1
        group = nil
        timer?.invalidate(); timer = nil
        startTask?.cancel(); startTask = nil
        syncTask?.cancel(); syncTask = nil
        transport.stop(); transport.provideBatch = nil
        peerCount = 0; lastSync = nil; lastError = nil; status = "未开启"
    }
}
