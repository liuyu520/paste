import AppKit
import Testing
@testable import Paste2Core

@Suite("iCloud Drive history sync", .serialized)
struct ICloudDriveSyncTests {
    @Test @MainActor func corruptPeersDoNotBlockHealthyPeersAndRecoverOnRetry() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try HistoryStore(), destination = try HistoryStore()
        let sender = ICloudDriveSyncService(store: source, automatic: false)
        let receiver = ICloudDriveSyncService(store: destination, automatic: false)
        defer { sender.stop(); receiver.stop() }
        sender.configure(directory: root, groupID: "a", enabled: true)
        receiver.configure(directory: root, groupID: "b", enabled: true)
        try await source.capture(draft("healthy device"), syncGroupID: "a")
        await sender.synchronize()?.value
        let brokenID = "00000000-0000-0000-0000-000000000001"
        let broken = root.appendingPathComponent("Paste2Sync-v1/\(brokenID)")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("invalid index".utf8).write(to: broken.appendingPathComponent("index.p2index"))
        await receiver.synchronize()?.value
        #expect(receiver.lastError != nil)
        #expect(receiver.peers.count == 2 && receiver.peers.contains { $0.id == brokenID && $0.error != nil })
        #expect(try await destination.stats().count == 1)
        let index = CloudHistoryIndex(deviceID: brokenID, deviceName: "Repaired Mac", cursor: 0, sequences: [])
        try PropertyListEncoder().encode(index).write(to: broken.appendingPathComponent("index.p2index"))
        await receiver.synchronize()?.value
        #expect(receiver.lastError == nil && receiver.peers.allSatisfy { $0.error == nil })
        #expect(receiver.lastUploadConfirmation == nil, "Ordinary files must not be reported as uploaded to iCloud")
    }

    @Test @MainActor func uploadConfirmationRequiresSystemMetadataForEveryFile() async throws {
        var summary = CloudUploadSummary()
        summary.include(.init(isCloudFile: true, isUploaded: true))
        #expect(summary.allUploaded)
        summary.include(.init(isCloudFile: true, isUploaded: true, isUploading: true))
        summary.include(.init(isCloudFile: true, isUploaded: nil))
        summary.include(.init(isCloudFile: false))
        summary.include(.init(isCloudFile: true, isUploaded: false, error: "quota exceeded"))
        #expect(!summary.allUploaded && summary.pendingCount == 2 && summary.unknownCount == 2)
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore()
        let service = ICloudDriveSyncService(store: store, automatic: false, transferState: { _ in
            .init(isCloudFile: true, isUploaded: true)
        })
        defer { service.stop() }
        service.configure(directory: root, groupID: "a", enabled: true)
        try await store.capture(draft("metadata fixture"), syncGroupID: "a")
        await service.synchronize()?.value
        #expect(service.uploads.allUploaded && service.lastUploadConfirmation != nil)
        service.stop()
        #expect(service.lastUploadConfirmation == nil && service.peers.isEmpty)
    }

    @Test @MainActor func lanAndCloudShareReceiptsWithoutDoubleCountingOrResurrectingDeletes() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try HistoryStore(), destination = try HistoryStore()
        let sender = ICloudDriveSyncService(store: source, automatic: false)
        let cloud = ICloudDriveSyncService(store: destination, automatic: false)
        defer { sender.stop(); cloud.stop() }
        sender.configure(directory: root, groupID: "cloud-source", enabled: true)
        cloud.configure(directory: root, groupID: "cloud-destination", enabled: true)
        let item = draft("one copy through two transports")
        try await source.capture(item, syncGroupID: "lan", additionalSyncGroupIDs: ["cloud-source"])
        let batch = try await source.syncBatch(groupID: "lan", after: 0, deviceName: "A")
        #expect(try await destination.importSyncBatch(batch, drafts: batch.validatedDrafts(after: 0, excludedApps: []), groupID: "lan", after: 0, policy: .init()))
        await sender.synchronize()?.value
        await cloud.synchronize()?.value
        let first = try #require(try await destination.clips().first)
        #expect(first.copyCount == 1)
        try await destination.delete(first.id)
        // A third route, or choosing the cloud folder again, must not replay the deleted event.
        cloud.configure(directory: root, groupID: "cloud-new-selection", enabled: true)
        await cloud.synchronize()?.value
        #expect(try await destination.stats().count == 0)
        try await source.capture(draft(item.text), syncGroupID: "lan", additionalSyncGroupIDs: ["cloud-source"])
        await sender.synchronize()?.value
        await cloud.synchronize()?.value
        #expect(cloud.lastError == nil)
        #expect(try await destination.stats().count == 1, "A real new copy must still arrive")
    }

    @Test @MainActor func disablingBeforeTheCycleStartsDoesNotCreateCloudFiles() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore()
        let service = ICloudDriveSyncService(store: store, automatic: false)
        service.configure(directory: root, groupID: "scope", enabled: false)
        #expect(service.synchronize() == nil)
        service.configure(directory: root, groupID: "scope", enabled: true)
        try await store.capture(draft("cancel before writing"), syncGroupID: "scope")
        let task = service.synchronize()
        service.configure(directory: root, groupID: "scope", enabled: false)
        await task?.value
        #expect(service.groupID == nil && !service.isSyncing)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Paste2Sync-v1").path))
    }

    @Test @MainActor func aLinkedSyncNamespaceCannotRedirectWrites() async throws {
        let root = try directory(), outside = try directory()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Paste2Sync-v1"), withDestinationURL: outside)
        let store = try HistoryStore()
        let service = ICloudDriveSyncService(store: store, automatic: false)
        defer { service.stop() }
        service.configure(directory: root, groupID: "scope", enabled: true)
        try await store.capture(draft("stay inside selected folder"), syncGroupID: "scope")
        await service.synchronize()?.value
        #expect(service.lastError != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    private func draft(_ text: String, source: String = "fixture.editor") -> CaptureDraft {
        CaptureDraft(payload: .init(entries: [.init(["public.utf8-plain-text": Data(text.utf8)])]),
                     kind: .text, text: text, title: text, sourceBundleID: source, sourceName: "Fixture", date: Date())
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("paste2-cloud-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test @MainActor func twoDevicesPreserveFormatsDeduplicateAndKeepReceiptsAfterRestart() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try HistoryStore()
        let receiverPath = root.appendingPathComponent("receiver.sqlite").path
        let destination = try HistoryStore(path: receiverPath)
        let sender = ICloudDriveSyncService(store: source, automatic: false)
        let receiver = ICloudDriveSyncService(store: destination, automatic: false)
        defer { sender.stop(); receiver.stop() }
        sender.configure(directory: root, groupID: "cloud-a", enabled: true)
        receiver.configure(directory: root, groupID: "cloud-b", enabled: true)
        let rich = ClipPayload(entries: [.init(["public.utf8-plain-text": Data("hello".utf8), "public.html": Data("<b>hello</b>".utf8)])])
        let image = ClipPayload(entries: [.init(["public.png": Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!])])
        for payload in [rich, image] {
            let item = try #require(ClipboardReader.draft(from: payload))
            try await source.capture(item, syncGroupID: "lan", additionalSyncGroupIDs: ["cloud-a", "lan", "cloud-a"])
        }
        #expect(try await source.stats().count == 2)
        #expect(try await source.clips().allSatisfy { $0.copyCount == 1 })
        #expect(try await source.syncBatch(groupID: "lan", after: 0, deviceName: "A").records.count == 2)
        await sender.synchronize()?.value
        #expect(sender.lastError == nil)
        await receiver.synchronize()?.value
        #expect(receiver.lastError == nil)
        let clips = try await destination.clips()
        #expect(clips.count == 2)
        for clip in clips {
            let payload = try await destination.payload(for: clip.id)
            #expect(payload == rich || payload == image)
        }
        await receiver.synchronize()?.value
        #expect(try await destination.clips().allSatisfy { $0.copyCount == 1 })
        #expect(try await destination.syncBatch(groupID: "cloud-b", after: 0, deviceName: "B").records.isEmpty)
        let id = try #require(clips.first?.id)
        try await destination.delete(id)
        receiver.stop()
        let reopened = try HistoryStore(path: receiverPath)
        let restored = ICloudDriveSyncService(store: reopened, automatic: false)
        defer { restored.stop() }
        restored.configure(directory: root, groupID: "cloud-b", enabled: true)
        await restored.synchronize()?.value
        #expect(restored.lastError == nil)
        #expect(try await reopened.stats().count == 1, "Deleted history must not reappear from old cloud records")
    }

    @Test @MainActor func aMissingDownloadDoesNotSkipOlderRecordsAndPaginationCatchesUp() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try HistoryStore(), destination = try HistoryStore()
        let sender = ICloudDriveSyncService(store: source, automatic: false)
        let receiver = ICloudDriveSyncService(store: destination, automatic: false)
        defer { sender.stop(); receiver.stop() }
        sender.configure(directory: root, groupID: "a", enabled: true)
        receiver.configure(directory: root, groupID: "b", enabled: true)
        for index in 0..<205 { try await source.capture(draft("record \(index)"), syncGroupID: "a") }
        await sender.synchronize()?.value
        #expect(sender.lastError == nil)
        let deviceID = try await source.syncDeviceID()
        let first = try #require(try await source.syncBatch(groupID: "a", after: 0, deviceName: "A").records.first)
        let file = root.appendingPathComponent("Paste2Sync-v1/\(deviceID)/\(first.sequence).p2clip")
        let held = root.appendingPathComponent("not-yet-downloaded")
        try FileManager.default.moveItem(at: file, to: held)
        await receiver.synchronize()?.value
        #expect(receiver.lastError == nil && receiver.status.contains("等待"))
        #expect(try await destination.stats().count == 0)
        #expect(try await destination.syncCursor(groupID: "b", deviceID: deviceID) == 0)
        try FileManager.default.moveItem(at: held, to: file)
        await receiver.synchronize()?.value
        #expect(receiver.lastError == nil)
        #expect(try await destination.stats().count == 205)
        receiver.configure(directory: root, groupID: "b", enabled: true, paused: true)
        #expect(receiver.groupID == nil && receiver.synchronize() == nil)
    }

    @Test @MainActor func exclusionsPrunePublishedFilesAndUnsafeRecordsNeverEnterHistory() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try HistoryStore(), destination = try HistoryStore()
        let sender = ICloudDriveSyncService(store: source, automatic: false)
        let receiver = ICloudDriveSyncService(store: destination, automatic: false)
        defer { sender.stop(); receiver.stop() }
        sender.configure(directory: root, groupID: "a", enabled: true)
        receiver.configure(directory: root, groupID: "b", enabled: true)
        try await source.capture(draft("exclude later", source: "private.app"), syncGroupID: "a")
        let filePayload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.fileURL.rawValue: Data("file:///tmp/private.txt".utf8)])])
        var fileDraft = draft("local file"); fileDraft.payload = filePayload
        try await source.capture(fileDraft, additionalSyncGroupIDs: ["a"])
        await sender.synchronize()?.value
        #expect(sender.lastError == nil)
        sender.excludedApps.insert("private.app")
        await sender.synchronize()?.value
        await receiver.synchronize()?.value
        #expect(sender.lastError == nil && receiver.lastError == nil)
        #expect(try await destination.stats().count == 0)
        try await source.capture(draft("tampered record"), syncGroupID: "a")
        await sender.synchronize()?.value
        let deviceID = try await source.syncDeviceID()
        let record = try #require(try await source.syncBatch(groupID: "a", after: 0, deviceName: "A", excludedApps: ["private.app"]).records.first)
        var tampered = record
        tampered.payload = .init(entries: [.init(["org.nspasteboard.ConcealedType": Data([1]), "public.utf8-plain-text": Data("private".utf8)])])
        try PropertyListEncoder().encode(tampered).write(to: root.appendingPathComponent("Paste2Sync-v1/\(deviceID)/\(record.sequence).p2clip"))
        await receiver.synchronize()?.value
        #expect(receiver.lastError != nil)
        #expect(try await destination.stats().count == 0)
    }
}
