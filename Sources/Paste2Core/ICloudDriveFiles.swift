import Foundation

struct CloudHistoryIndex: Codable, Equatable, Sendable {
    var version = 1
    var deviceID: String
    var deviceName: String
    var cursor: Int64
    var sequences: [Int64]

    func validate() throws {
        guard version == 1, UUID(uuidString: deviceID) != nil, deviceName.count <= 100,
              cursor >= 0, sequences.count <= 100_000 else { throw LANSyncError.invalidMessage }
        var previous: Int64 = 0
        for sequence in sequences {
            guard sequence > previous, sequence <= cursor else { throw LANSyncError.invalidMessage }
            previous = sequence
        }
    }
}

/// Each device owns its index and immutable records. A late index or an unfinished
/// iCloud download never advances the receiver past a missing record.
actor ICloudDriveFiles {
    private let transferState: @Sendable (URL) throws -> CloudFileTransferState
    init(transferState: @escaping @Sendable (URL) throws -> CloudFileTransferState = { try CloudFileTransferState.read($0) }) {
        self.transferState = transferState
    }
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Paste2.iCloudDriveFiles"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private func namespace(_ root: URL) throws -> URL {
        let folder = root.resolvingSymlinksInPath().appendingPathComponent("Paste2Sync-v1", isDirectory: true)
        try Self.checkPath(folder)
        return folder
    }

    private static func checkPath(_ url: URL) throws {
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw CocoaError(.fileReadInvalidFileName)
        }
    }

    private func access<T>(_ url: URL, writing: Bool, _ body: @escaping (URL) throws -> T) async throws -> T {
        try Task.checkCancellation()
        try Self.checkPath(url)
        let operation = CloudFileAccess()
        let intent = writing ? NSFileAccessIntent.writingIntent(with: url, options: [])
            : NSFileAccessIntent.readingIntent(with: url, options: [])
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                operation.coordinator.coordinate(with: [intent], queue: queue) { error in
                    if let error { continuation.resume(throwing: error); return }
                    do {
                        try operation.checkCancellation()
                        try Self.checkPath(intent.url)
                        continuation.resume(returning: try body(intent.url))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { operation.cancel() }
    }

    func prepare(root: URL, deviceID: String) async throws {
        guard UUID(uuidString: deviceID) != nil else { throw LANSyncError.invalidMessage }
        let folder = try namespace(root)
        try await access(folder, writing: true) { url in
            try Self.createDirectoryIfNeeded(url)
        }
        try await access(folder.appendingPathComponent(deviceID, isDirectory: true), writing: true) { url in
            try Self.createDirectoryIfNeeded(url)
        }
    }

    private static func createDirectoryIfNeeded(_ url: URL) throws {
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) {
            guard directory.boolValue else { throw CocoaError(.fileWriteFileExists) }
        } else { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
    }

    func writeRecords(_ batch: LANSyncBatch, root: URL) async throws {
        let folder = try namespace(root).appendingPathComponent(batch.deviceID, isDirectory: true)
        for record in batch.records {
            try Task.checkCancellation()
            let url = folder.appendingPathComponent("\(record.sequence).p2clip")
            try Self.checkPath(url)
            // A sequence is immutable; avoid re-uploading unchanged image data every minute.
            if FileManager.default.fileExists(atPath: url.path) { continue }
            let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
            let data = try encoder.encode(record)
            guard data.count <= LANSyncGroup.maximumFrameBytes else { throw LANSyncError.oversized }
            try await access(url, writing: true) { try data.write(to: $0, options: .atomic) }
        }
    }

    func writeIndex(_ index: CloudHistoryIndex, root: URL) async throws {
        try index.validate()
        let folder = try namespace(root).appendingPathComponent(index.deviceID, isDirectory: true)
        let url = folder.appendingPathComponent("index.p2index")
        let current = try await readIndex(url)
        var index = index
        index.cursor = max(index.cursor, current?.cursor ?? 0)
        if index != current {
            let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
            let data = try encoder.encode(index)
            try await access(url, writing: true) { try data.write(to: $0, options: .atomic) }
        }
        // Pruning only removes this device's files after its replacement index is committed.
        let retained = Set(index.sequences.map { "\($0).p2clip" })
        let obsolete = try await access(folder, writing: false) { url in
            try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "p2clip" && !retained.contains($0.lastPathComponent) }
        }
        for url in obsolete {
            try await access(url, writing: true) { try FileManager.default.removeItem(at: $0) }
        }
    }

    func indexes(root: URL, excluding deviceID: String) async throws -> (indexes: [CloudHistoryIndex], unavailable: [CloudSyncPeerStatus]) {
        let folder = try namespace(root)
        let directories = try await access(folder, writing: false) { url in
            try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
                .filter { UUID(uuidString: $0.lastPathComponent) != nil && $0.lastPathComponent != deviceID }
        }
        var indexes: [CloudHistoryIndex] = []
        var unavailable: [CloudSyncPeerStatus] = []
        for directory in directories.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let id = directory.lastPathComponent
            do {
                if let index = try await readIndex(directory.appendingPathComponent("index.p2index")) {
                    guard index.deviceID == id else { throw LANSyncError.invalidMessage }
                    indexes.append(index)
                } else { unavailable.append(.init(id: id, name: "设备 \(id.prefix(8))", pendingCount: 0, error: nil, waitingForIndex: true)) }
            } catch is CancellationError { throw CancellationError() }
            catch { unavailable.append(.init(id: id, name: "设备 \(id.prefix(8))", pendingCount: 0, error: error.localizedDescription)) }
        }
        return (indexes, unavailable)
    }

    func uploadSummary(root: URL, deviceID: String, sequences: [Int64]) throws -> CloudUploadSummary {
        let folder = try namespace(root).appendingPathComponent(deviceID, isDirectory: true)
        let urls = [folder.appendingPathComponent("index.p2index")] + sequences.map { folder.appendingPathComponent("\($0).p2clip") }
        var result = CloudUploadSummary()
        for url in urls {
            try Task.checkCancellation()
            do { try Self.checkPath(url); result.include(try transferState(url)) }
            catch is CancellationError { throw CancellationError() }
            catch { result.include(.init(isCloudFile: false, error: error.localizedDescription)) }
        }
        return result
    }

    private func readIndex(_ url: URL) async throws -> CloudHistoryIndex? {
        guard let data = try await read(url, maximum: 2 * 1024 * 1024) else { return nil }
        let index = try PropertyListDecoder().decode(CloudHistoryIndex.self, from: data)
        try index.validate()
        return index
    }

    func batch(_ index: CloudHistoryIndex, after: Int64, root: URL) async throws -> LANSyncBatch? {
        try index.validate()
        let folder = try namespace(root).appendingPathComponent(index.deviceID, isDirectory: true)
        var records: [LANSyncRecord] = []
        var bytes = 0
        for sequence in index.sequences where sequence > after {
            if records.count == 100 { break }
            let url = folder.appendingPathComponent("\(sequence).p2clip")
            guard let data = try await read(url, maximum: LANSyncGroup.maximumFrameBytes) else {
                if records.isEmpty { return nil }
                return LANSyncBatch(deviceID: index.deviceID, deviceName: index.deviceName, records: records,
                                    cursor: records.last!.sequence, hasMore: true)
            }
            let record = try PropertyListDecoder().decode(LANSyncRecord.self, from: data)
            guard record.sequence == sequence, LANSyncRecord.canTransfer(record.payload) else { throw LANSyncError.invalidMessage }
            if !records.isEmpty && bytes + record.payload.byteCount > ClipboardReader.maximumBytes { break }
            records.append(record); bytes += record.payload.byteCount
        }
        let last = records.last?.sequence ?? after
        let more = index.sequences.contains { $0 > last }
        return LANSyncBatch(deviceID: index.deviceID, deviceName: index.deviceName, records: records,
                            cursor: more ? last : index.cursor, hasMore: more)
    }

    private func read(_ url: URL, maximum: Int) async throws -> Data? {
        try Task.checkCancellation()
        try Self.checkPath(url)
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .isRegularFileKey, .fileSizeKey]
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: keys) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        if let error = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]).ubiquitousItemDownloadingError { throw error }
        if values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            return nil
        }
        guard values.isRegularFile == true, let size = values.fileSize, size <= maximum else { throw LANSyncError.oversized }
        return try await access(url, writing: false) { url in
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= maximum else { throw LANSyncError.oversized }
            return try Data(contentsOf: url)
        }
    }
}

// One coordinator performs one asynchronous request; only cancel() crosses
// threads. Guard cancellation before its accessor starts touching the file.
private final class CloudFileAccess: @unchecked Sendable {
    let coordinator = NSFileCoordinator()
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        coordinator.cancel()
    }

    func checkCancellation() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
    }
}
