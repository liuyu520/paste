import AppKit
import Network
import Testing
@testable import Paste2Core

@Suite("LAN clipboard sync", .serialized)
struct LANSyncTests {
    private let policy = RetentionPolicy(maxItems: 5000, maxDays: 0)

    private func draft(_ text: String, date: Date = Date(), source: String = "com.example.editor") -> CaptureDraft {
        CaptureDraft(payload: .init(entries: [.init(["public.utf8-plain-text": Data(text.utf8)])]),
                     kind: .text, text: text, title: text, sourceBundleID: source, sourceName: "Editor", date: date)
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LANSyncError.timedOut
    }

    @Test func groupAuthenticationRejectsWrongCodesAndTampering() throws {
        let code = UUID().uuidString
        let a = try LANSyncGroup(code: code)
        let b = try LANSyncGroup(code: " \(code.lowercased())\n")
        #expect(a == b)
        #expect(throws: LANSyncError.self) { try LANSyncGroup(code: "short") }
        let message = "Only the intended Macs can read this 剪贴板内容"
        let sealed = try a.seal([message])
        #expect(sealed.range(of: Data(message.utf8)) == nil)
        #expect(try b.open([String].self, data: sealed) == [message])
        #expect(throws: (any Error).self) { try LANSyncGroup(code: LANSyncGroup.newCode()).open([String].self, data: sealed) }
        var damaged = sealed; damaged[damaged.count / 2] ^= 1
        #expect(throws: (any Error).self) { try b.open([String].self, data: damaged) }
    }

    @Test func outboxIsIncrementalScopedAndRespectsCurrentExclusions() async throws {
        let store = try HistoryStore()
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let other = try LANSyncGroup(code: LANSyncGroup.newCode())
        try await store.capture(draft("before enabling"), policy: policy)
        let first = try await store.capture(draft("one"), policy: policy, syncGroupID: group.id)
        try await store.capture(draft("two"), policy: policy, syncGroupID: group.id)
        try await store.capture(draft("different group"), policy: policy, syncGroupID: other.id)
        try await store.capture(draft("newly excluded", source: "private.app"), policy: policy, syncGroupID: group.id)
        let batch = try await store.syncBatch(groupID: group.id, after: 0, deviceName: "A", excludedApps: ["private.app"])
        #expect(batch.records.map { ClipboardReader.plainText($0.payload) } == ["one", "two"])
        #expect(!batch.hasMore)
        #expect(batch.cursor > batch.records.last!.sequence, "Filtered records still advance the receipt")
        try await store.capture(draft("one"), policy: policy, syncGroupID: group.id)
        let next = try await store.syncBatch(groupID: group.id, after: batch.cursor, deviceName: "A")
        #expect(next.records.count == 1)
        #expect(next.records.first?.payload.fingerprint == draft("one").payload.fingerprint)
        try await store.delete(first)
        #expect(try await store.syncBatch(groupID: group.id, after: batch.cursor, deviceName: "A").records.isEmpty)
    }

    @Test func receiptsAndIdentitySurviveRestartWithoutResurrectionOrEcho() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Paste2Sync-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try HistoryStore(path: directory.appendingPathComponent("source.sqlite").path)
        let receiverPath = directory.appendingPathComponent("receiver.sqlite").path
        let receiver = try HistoryStore(path: receiverPath)
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let item = draft("received once")
        try await source.capture(item, policy: policy, syncGroupID: group.id)
        let batch = try await source.syncBatch(groupID: group.id, after: 0, deviceName: "A")
        #expect(try await receiver.importSyncBatch(batch, drafts: [item], groupID: group.id, after: 0, policy: policy))
        let clip = try #require(try await receiver.clips().first)
        try await receiver.setPinned(clip.id, pinned: true)
        try await receiver.rename(clip.id, title: "My title")
        #expect(try await receiver.importSyncBatch(batch, drafts: [item], groupID: group.id, after: 0, policy: policy) == false)
        let renamed = try #require(try await receiver.clips().first)
        #expect(renamed.title == "My title" && renamed.isPinned && renamed.copyCount == 1)
        #expect(try await receiver.syncBatch(groupID: group.id, after: 0, deviceName: "B").records.isEmpty)
        try await receiver.delete(clip.id)
        let reopened = try HistoryStore(path: receiverPath)
        #expect(try await reopened.syncDeviceID() == receiver.syncDeviceID())
        #expect(try await reopened.syncCursor(groupID: group.id, deviceID: batch.deviceID) == batch.cursor)
        #expect(try await reopened.importSyncBatch(batch, drafts: [item], groupID: group.id, after: 0, policy: policy) == false)
        #expect(try await reopened.clips().isEmpty)
        let reopenedSource = try HistoryStore(path: directory.appendingPathComponent("source.sqlite").path)
        #expect(try await reopenedSource.syncBatch(groupID: group.id, after: 0, deviceName: "A").records.count == 1)
    }

    @Test func pagesPreserveAllDistinctCopiesAndDoNotRegressNewerLocalMetadata() async throws {
        let store = try HistoryStore()
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        for index in 0..<205 { try await store.capture(draft("copy \(index)"), policy: policy, syncGroupID: group.id) }
        var cursor: Int64 = 0
        var texts: [String] = []
        repeat {
            let batch = try await store.syncBatch(groupID: group.id, after: cursor, deviceName: "A")
            #expect(batch.records.count <= 100)
            texts += batch.records.map { ClipboardReader.plainText($0.payload) }
            cursor = batch.cursor
            if !batch.hasMore { break }
        } while true
        #expect(texts == (0..<205).map { "copy \($0)" })
        let newer = draft("same", date: Date().addingTimeInterval(2), source: "new.app")
        let id = try await store.capture(newer, policy: policy)
        try await store.setHistoryPinned(id, pinned: true)
        let remote = LANSyncBatch(deviceID: UUID().uuidString, deviceName: "B", records: [], cursor: 1, hasMore: false)
        #expect(try await store.importSyncBatch(remote, drafts: [draft("same")], groupID: group.id, after: 0, policy: policy))
        let clip = try #require(try await store.clips().first { $0.id == id })
        #expect(abs(clip.lastCopied.timeIntervalSince(newer.date)) < 0.001)
        #expect(clip.sourceBundleID == "new.app" && clip.isHistoryPinned)
    }

    @Test @MainActor func fileReferencesAndUnsafeFormatsNeverLeaveTheDevice() async throws {
        let file = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.fileURL.rawValue: Data("file:///tmp/private.txt".utf8)])])
        let fileURL = ClipPayload(entries: [.init(["public.url": Data("file:///tmp/private.txt".utf8)])])
        let secret = ClipPayload(entries: [.init(["public.utf8-plain-text": Data("secret".utf8),
                                                  "org.nspasteboard.ConcealedType": Data([1])])])
        for payload in [file, fileURL, secret, ClipPayload(entries: []), ClipPayload(entries: [.init(["unknown.type": Data([1])])])] {
            #expect(!LANSyncRecord.canTransfer(payload))
        }
        #expect(ClipboardReader.draft(from: secret) == nil)
        let oversized = ClipPayload(entries: [.init(["public.utf8-plain-text": Data(repeating: 65, count: ClipboardReader.maximumBytes + 1)])])
        #expect(!LANSyncRecord.canTransfer(oversized))
        let store = try HistoryStore()
        var item = draft("file"); item.payload = file
        try await store.capture(item, policy: policy, syncGroupID: "test")
        #expect(try await store.syncBatch(groupID: "test", after: 0, deviceName: "A").records.isEmpty)
    }

    @Test @MainActor func realTCPTransfersRichTextAndImageWithoutRecapture() async throws {
        let a = try HistoryStore(), b = try HistoryStore()
        let boardA = NSPasteboard(name: .init("paste2.sync.a.\(UUID())"))
        let boardB = NSPasteboard(name: .init("paste2.sync.b.\(UUID())"))
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let sender = LANSyncService(store: a, pasteboard: boardA, discovery: false)
        let receiver = LANSyncService(store: b, pasteboard: boardB, discovery: false)
        defer { sender.stop(); receiver.stop(); boardA.releaseGlobally(); boardB.releaseGlobally() }
        sender.configure(group: group); receiver.configure(group: group)
        try await waitUntil { sender.transport.port != nil && receiver.transport.port != nil }
        let item = NSPasteboardItem()
        item.setString("你好，局域网", forType: .string)
        item.setString("<b>你好，局域网</b>", forType: .html)
        boardA.writeObjects([item])
        let rich = try #require(ClipboardReader.read(boardA))
        try await a.capture(rich, policy: policy, syncGroupID: group.id)
        // A valid PNG plus a large TIFF representation forces many TCP reads, preserving all original bytes.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let image = ClipPayload(entries: [.init(["public.png": png, "public.tiff": Data(repeating: 42, count: 400_000)])])
        let imageDraft = try #require(ClipboardReader.draft(from: image))
        try await a.capture(imageDraft, policy: policy, syncGroupID: group.id)
        let id = try await a.syncDeviceID()
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try #require(sender.transport.port))
        let batch = try await receiver.transport.pull(from: endpoint, deviceID: id, after: 0)
        #expect(batch.records.count == 2)
        #expect(batch.records[0].payload == rich.payload && batch.records[1].payload == image)
        try await receiver.accept(batch, after: 0, group: group)
        #expect(try await b.stats().count == 2)
        #expect(boardB.data(forType: .png) == png)
        #expect(boardB.data(forType: .tiff) == Data(repeating: 42, count: 400_000))
        #expect(ClipboardReader.read(boardB) == nil, "Restored contents retain the own-marker")
        try await receiver.accept(batch, after: 0, group: group)
        #expect(try await b.clips().allSatisfy { $0.copyCount == 1 })
        #expect(try await b.syncBatch(groupID: group.id, after: 0, deviceName: "B").records.isEmpty)
        let empty = try await receiver.transport.pull(from: endpoint, deviceID: id, after: batch.cursor)
        #expect(empty.records.isEmpty)
        #expect(LANSyncService.interval == 60)
    }

    @Test @MainActor func newerLocalAndConcealedCopiesWinWhileHistoryStillImports() async throws {
        let a = try HistoryStore(), b = try HistoryStore()
        let board = NSPasteboard(name: .init("paste2.sync.conflict.\(UUID())"))
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let receiver = LANSyncService(store: b, pasteboard: board, discovery: false)
        defer { receiver.stop(); board.releaseGlobally() }
        receiver.configure(group: group)
        try await a.capture(draft("remote"), policy: policy, syncGroupID: group.id)
        let batch = try await a.syncBatch(groupID: group.id, after: 0, deviceName: "A")
        let item = NSPasteboardItem(); item.setString("private local", forType: .string)
        item.setString("1", forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        #expect(board.writeObjects([item]))
        #expect(board.string(forType: .string) == "private local")
        try await receiver.accept(batch, after: 0, group: group)
        #expect(board.string(forType: .string) == "private local")
        #expect(try await b.stats().count == 1)
        receiver.updatesClipboard = false
        try await a.capture(draft("history only"), policy: policy, syncGroupID: group.id)
        let next = try await a.syncBatch(groupID: group.id, after: batch.cursor, deviceName: "A")
        try await receiver.accept(next, after: batch.cursor, group: group)
        #expect(board.string(forType: .string) == "private local")
        #expect(try await b.stats().count == 2)
        receiver.configure(group: group, paused: true)
        #expect(receiver.group == nil && receiver.transport.port == nil)
        do { try await receiver.accept(next, after: batch.cursor, group: group); Issue.record("Paused receiver accepted a batch") }
        catch LANSyncError.stopped {} catch { throw error }
    }

    @Test @MainActor func malformedBatchIsRejectedBeforeAnyHistoryOrClipboardChange() async throws {
        let store = try HistoryStore()
        let board = NSPasteboard(name: .init("paste2.sync.invalid.\(UUID())"))
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let receiver = LANSyncService(store: store, pasteboard: board, discovery: false)
        defer { receiver.stop(); board.releaseGlobally() }
        receiver.configure(group: group)
        let change = board.changeCount
        let item = draft("valid")
        let valid = LANSyncRecord(sequence: 1, payload: item.payload, date: item.date, sourceBundleID: "", sourceName: "A")
        var invalid = valid; invalid.sequence = 2
        invalid.payload = .init(entries: [.init(["unknown": Data([1])])])
        let batch = LANSyncBatch(deviceID: UUID().uuidString, deviceName: "A", records: [valid, invalid], cursor: 2, hasMore: false)
        do { try await receiver.accept(batch, after: 0, group: group); Issue.record("Accepted unsafe batch") }
        catch LANSyncError.invalidMessage {} catch { throw error }
        #expect(try await store.stats().count == 0)
        #expect(try await store.syncCursor(groupID: group.id, deviceID: batch.deviceID) == 0)
        #expect(board.changeCount == change)
    }

    @Test @MainActor func automaticMinuteTickPullsAllCopiesOverRealTCP() async throws {
        let source = try HistoryStore(), destination = try HistoryStore()
        let folder = Pinboard(name: "一分钟同步收藏夹")
        try await source.saveBoard(folder)
        let saved = try await source.capture(draft("favorite before enabling"), policy: policy)
        try await source.assign(saved, to: folder.id)
        let boardA = NSPasteboard(name: .init("paste2.sync.timer.a.\(UUID())"))
        let boardB = NSPasteboard(name: .init("paste2.sync.timer.b.\(UUID())"))
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let sender = LANSyncService(store: source, pasteboard: boardA, discovery: false)
        let receiver = LANSyncService(store: destination, pasteboard: boardB, discovery: false)
        defer { sender.stop(); receiver.stop(); boardA.releaseGlobally(); boardB.releaseGlobally() }
        sender.configure(group: group); receiver.configure(group: group)
        try await waitUntil { sender.transport.port != nil && receiver.transport.port != nil }
        let id = try await source.syncDeviceID()
        // Only replace discovery with an explicit loopback endpoint; exercise the production timer and pull/import path.
        receiver.transport.peers = [id: .hostPort(host: "127.0.0.1", port: try #require(sender.transport.port))]
        let started = Date()
        for value in ["first minute copy", "second minute copy", "last minute copy"] {
            try await source.capture(draft(value), policy: policy, syncGroupID: group.id)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await destination.stats().count == 0, "Captures must wait for the one-minute cycle")
        for _ in 0..<70 {
            if receiver.lastSync != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        #expect(receiver.lastSync != nil)
        #expect(Date().timeIntervalSince(started) >= 59)
        #expect(try await destination.stats().count == 4)
        #expect(try await destination.boards() == [folder])
        #expect(try await destination.clips(filter: .init(boardID: folder.id)).count == 1)
        #expect(boardB.string(forType: .string) == "last minute copy")
        #expect(receiver.lastError == nil)
    }
}
