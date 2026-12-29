import AppKit
import Network
import Testing
@testable import Paste2Core

@Suite("LAN favorites and collections", .serialized)
struct LANCollectionSyncTests {
    private let policy = RetentionPolicy(maxItems: 5000, maxDays: 0)

    private func draft(_ text: String, date: Date = Date(), source: String = "com.example.editor") -> CaptureDraft {
        CaptureDraft(payload: .init(entries: [.init(["public.utf8-plain-text": Data(text.utf8)])]),
                     kind: .text, text: text, title: text, sourceBundleID: source, sourceName: "Editor", date: date)
    }

    @MainActor @discardableResult
    private func transfer(_ source: HistoryStore, to target: HistoryStore, group: String = "lan",
                          excludedApps: Set<String> = [], policy: RetentionPolicy? = nil) async throws -> LANSyncBatch {
        let deviceID = try await source.syncDeviceID()
        let after = try await target.syncCursor(groupID: group, deviceID: deviceID)
        let collectionsAfter = try await target.collectionSyncCursor(groupID: group, deviceID: deviceID)
        let batch = try await source.syncBatch(groupID: group, after: after, deviceName: "Fixture", collectionsAfter: collectionsAfter)
        try await deliver(batch, to: target, group: group, after: after, collectionsAfter: collectionsAfter,
                          excludedApps: excludedApps, policy: policy)
        return batch
    }

    @MainActor
    private func deliver(_ batch: LANSyncBatch, to target: HistoryStore, group: String, after: Int64 = 0,
                         collectionsAfter: Int64 = 0, excludedApps: Set<String> = [], policy: RetentionPolicy? = nil) async throws {
        let drafts = try batch.validatedDrafts(after: after, excludedApps: excludedApps)
        let favorites = try batch.collections?.validatedDrafts(after: collectionsAfter, batch: batch, excludedApps: excludedApps) ?? []
        #expect(try await target.importSyncBatch(batch, drafts: drafts, groupID: group, after: after,
                                                policy: policy ?? self.policy, collectionsAfter: collectionsAfter,
                                                collectionDrafts: favorites, excludedApps: excludedApps))
    }

    @Test @MainActor func firstConnectionBackfillsFavoritesBoardsAndNotesWithoutOldHistory() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let oldDate = Date().addingTimeInterval(-90 * 86400)
        let item = draft("saved before enabling", date: oldDate)
        let id = try await source.capture(item, policy: policy)
        try await source.setPinned(id, pinned: true)
        try await source.rename(id, title: "常用命令")
        let work = Pinboard(name: "工作", color: "purple", position: 2)
        let notes = Pinboard(name: "笔记", color: "orange", position: 1)
        let empty = Pinboard(name: "空收藏夹", position: 3)
        for board in [work, notes, empty] { try await source.saveBoard(board) }
        try await source.assign(id, to: work.id)
        try await source.assign(id, to: notes.id)
        let note = try await source.capture(draft("manually created note", date: oldDate), policy: policy)
        try await source.assign(note, to: work.id)
        try await source.capture(draft("ordinary old history"), policy: policy)
        let localID = try await target.capture(item, policy: policy)
        try await target.setHistoryPinned(localID, pinned: true)

        let batch = try await transfer(source, to: target, policy: .init(maxItems: 1, maxDays: 1, maxBytes: 1))
        #expect(batch.records.isEmpty)
        #expect(try await target.boards() == [notes, work, empty])
        #expect(try await target.stats().count == 2)
        #expect(try await target.clips(filter: .init(pinnedOnly: true)).count == 2)
        #expect(try await target.clips(filter: .init(boardID: work.id)).count == 2)
        let received = try #require(try await target.clips().first { $0.id == localID })
        #expect(received.title == "常用命令" && received.isPinned && received.isHistoryPinned)
        #expect(received.copyCount == 1)
        #expect(try await target.payload(for: localID) == item.payload)
        #expect(try await target.syncBatch(groupID: "lan", after: 0, deviceName: "Target").records.isEmpty)
    }

    @Test @MainActor func editsRemovalsAndBoardDeletionConvergeWithoutDeletingHistory() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let id = try await source.capture(draft("favorite"), policy: policy)
        var board = Pinboard(name: "before")
        try await source.saveBoard(board)
        try await source.setPinned(id, pinned: true)
        try await source.assign(id, to: board.id)
        let initial = try await transfer(source, to: target)
        let received = try #require(try await target.clips().first)
        board.name = "after"; board.color = "purple"; board.position = 8
        try await source.saveBoard(board)
        try await source.rename(id, title: "renamed favorite")
        try await source.setPinned(id, pinned: false)
        let edit = try await transfer(source, to: target)
        #expect(edit.records.isEmpty)
        #expect(try await target.boards() == [board])
        let renamed = try #require(try await target.clips().first)
        #expect(renamed.title == "renamed favorite" && !renamed.isPinned && renamed.copyCount == 1)
        #expect(renamed.lastCopied == received.lastCopied)
        try await source.remove(id, from: board.id)
        try await transfer(source, to: target)
        #expect(try await target.clips(filter: .init(pinnedOnly: true)).isEmpty)
        #expect(try await target.stats().count == 1)
        try await source.assign(id, to: board.id)
        try await transfer(source, to: target)
        try await source.deleteBoard(board.id)
        try await transfer(source, to: target)
        #expect(try await target.boards().isEmpty)
        #expect(try await target.clips(filter: .init(pinnedOnly: true)).isEmpty)
        #expect(try await target.stats().count == 1)
        // An offline peer can relay an older snapshot using a different cursor. Tombstones still win.
        try await deliver(initial, to: target, group: "late-peer")
        #expect(try await target.boards().isEmpty)
        #expect(try await target.clips(filter: .init(pinnedOnly: true)).isEmpty)
    }

    @Test @MainActor func deletingAFavoriteSurvivesRestartAndLateRelays() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste2-collections-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try HistoryStore()
        let targetPath = folder.appendingPathComponent("target.sqlite").path
        let target = try HistoryStore(path: targetPath)
        let id = try await source.capture(draft("do not resurrect"), policy: policy, syncGroupID: "lan")
        try await source.setPinned(id, pinned: true)
        let initial = try await transfer(source, to: target)
        let received = try #require(try await target.clips().first)
        try await target.delete(received.id)
        let reopened = try HistoryStore(path: targetPath)
        try await deliver(initial, to: reopened, group: "late-lan-or-cloud")
        #expect(try await reopened.clips().isEmpty)
        try await transfer(reopened, to: source)
        #expect(try await source.clips(filter: .init(pinnedOnly: true)).isEmpty)
        #expect(try await source.stats().count == 1, "Removing a favorite does not delete another Mac's history")
        let noChange = try await transfer(source, to: reopened)
        #expect(noChange.collections?.records.count == 1, "The deletion can be relayed once")
        #expect(try await reopened.clips().isEmpty)
        let stable = try await transfer(reopened, to: source)
        #expect(stable.collections?.records.isEmpty == true)
        // A new, explicit favorite action can restore the content after a previous deletion.
        try await source.setPinned(id, pinned: true)
        try await transfer(source, to: reopened)
        #expect(try await reopened.clips(filter: .init(pinnedOnly: true)).count == 1)
    }

    @Test @MainActor func concurrentEditsResolveDeterministicallyAndRelayWithoutEndlessEcho() async throws {
        let a = try HistoryStore(), b = try HistoryStore(), c = try HistoryStore()
        let id = try await a.capture(draft("shared"), policy: policy)
        try await a.setPinned(id, pinned: true)
        let board = Pinboard(name: "shared board")
        try await a.saveBoard(board)
        try await a.assign(id, to: board.id)
        try await transfer(a, to: b)
        let bID = try #require(try await b.clips().first?.id)
        try await a.rename(id, title: "A edit")
        try await b.rename(bID, title: "B edit")
        try await transfer(a, to: b)
        try await transfer(b, to: a)
        #expect(try await a.clips().first?.title == "B edit")
        #expect(try await b.clips().first?.title == "B edit")
        try await transfer(b, to: c)
        #expect(try await c.boards() == [board])
        #expect(try await c.clips().first?.title == "B edit")
        try await transfer(c, to: a)
        try await transfer(a, to: b)
        let stable = try await transfer(b, to: c)
        #expect(stable.collections?.records.isEmpty == true)
        #expect(try await a.clips().first?.copyCount == 1)
        #expect(try await c.clips().first?.copyCount == 1)
    }

    @Test @MainActor func equalRevisionsConvergeRegardlessOfArrivalOrder() async throws {
        let a = try HistoryStore(), b = try HistoryStore(), c = try HistoryStore(), d = try HistoryStore()
        for (store, title) in [(a, "A title"), (b, "B title")] {
            let id = try await store.capture(draft("same favorite"), policy: policy)
            try await store.setPinned(id, pinned: true)
            try await store.rename(id, title: title)
        }
        var first = try await a.syncBatch(groupID: "lan", after: 0, deviceName: "A", collectionsAfter: 0)
        var second = try await b.syncBatch(groupID: "lan", after: 0, deviceName: "B", collectionsAfter: 0)
        let revision = max(first.collections!.records[0].revision, second.collections!.records[0].revision)
        first.collections!.records[0].revision = revision
        second.collections!.records[0].revision = revision
        try await deliver(first, to: c, group: "lan")
        try await deliver(second, to: c, group: "lan")
        try await deliver(second, to: d, group: "lan")
        try await deliver(first, to: d, group: "lan")
        let expected = first.deviceID > second.deviceID ? "A title" : "B title"
        #expect(try await c.clips().first?.title == expected)
        #expect(try await d.clips().first?.title == expected)
    }

    @Test @MainActor func favoriteImportsPreserveSubMillisecondCopyOrigins() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let base = Date().timeIntervalSince1970.rounded(.down) - 1
        let newer = Date(timeIntervalSince1970: base + 0.1234)
        let older = Date(timeIntervalSince1970: base + 0.1232)
        try await target.capture(draft("same", date: newer, source: "new.app"), policy: policy)
        let id = try await source.capture(draft("same", date: older, source: "old.app"), policy: policy)
        try await source.setPinned(id, pinned: true)
        try await transfer(source, to: target)
        #expect(try await target.clips().first?.sourceBundleID == "new.app")
        let relayed = try await target.syncBatch(groupID: "lan", after: 0, deviceName: "Target", collectionsAfter: 0)
        #expect(relayed.collections?.records.first?.content?.record.date == newer)
        let targetID = try await target.syncDeviceID()
        #expect(relayed.collections?.records.first?.content?.deviceID == targetID)
    }

    @Test @MainActor func pagingKeepsPendingMembershipsProtectedUntilBoardArrives() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        var board = Pinboard(name: "original")
        try await source.saveBoard(board)
        let old = Date().addingTimeInterval(-90 * 86400)
        for index in 0..<105 {
            let id = try await source.capture(draft("favorite \(index)", date: old), policy: policy)
            try await source.assign(id, to: board.id)
        }
        // The rename moves the board's journal entry after all of its memberships.
        board.name = "renamed after assignment"
        try await source.saveBoard(board)
        let restrictive = RetentionPolicy(maxItems: 1, maxDays: 1, maxBytes: 1)
        let first = try await transfer(source, to: target, policy: restrictive)
        #expect(first.collections?.records.count == 100 && first.collections?.hasMore == true)
        #expect(try await target.boards().isEmpty)
        #expect(try await target.stats().count == 100)
        let second = try await transfer(source, to: target, policy: restrictive)
        #expect(second.collections?.hasMore == false)
        #expect(try await target.boards() == [board])
        #expect(try await target.clips(filter: .init(boardID: board.id)).count == 105)
    }

    @Test @MainActor func favoritePayloadsRespectPrivacyAndSharedTransferBudget() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let privateID = try await source.capture(draft("private", source: "private.app"), policy: policy)
        try await source.setPinned(privateID, pinned: true)
        var file = draft("file")
        file.payload = .init(entries: [.init(["public.file-url": Data("file:///tmp/private.txt".utf8)])])
        let fileID = try await source.capture(file, policy: policy)
        try await source.setPinned(fileID, pinned: true)
        let bytes = String(repeating: "a", count: 11 * 1024 * 1024)
        let large = draft(bytes)
        let largeID = try await source.capture(large, policy: policy, syncGroupID: "lan")
        try await source.setPinned(largeID, pinned: true)
        let first = try await source.syncBatch(groupID: "lan", after: 0, deviceName: "A", excludedApps: ["private.app"], collectionsAfter: 0)
        #expect(first.records.count == 1)
        #expect(first.collections?.records.isEmpty == true && first.collections?.hasMore == true)
        #expect(try LANSyncGroup(code: LANSyncGroup.newCode()).seal(first).count <= LANSyncGroup.maximumFrameBytes)
        try await deliver(first, to: target, group: "lan")
        let next = try await source.syncBatch(groupID: "lan", after: first.cursor, deviceName: "A", excludedApps: ["private.app"],
                                              collectionsAfter: try #require(first.collections?.cursor))
        #expect(next.collections?.records.count == 1)
        try await deliver(next, to: target, group: "lan", after: first.cursor, collectionsAfter: first.collections!.cursor)
        #expect(try await target.stats().count == 1)
        #expect(try await target.clips().first?.copyCount == 1)
        let filtered = try HistoryStore()
        try await transfer(source, to: filtered, excludedApps: ["private.app", "com.example.editor"])
        #expect(try await filtered.clips().isEmpty)
    }

    @Test @MainActor func favoriteFirstThenHistoryAcrossTransportsCountsTheCopyOnce() async throws {
        let source = try HistoryStore(), relay = try HistoryStore(), target = try HistoryStore()
        let id = try await source.capture(draft("same event"), policy: policy, syncGroupID: "cloud")
        try await source.setPinned(id, pinned: true)
        try await transfer(source, to: relay)
        try await transfer(relay, to: target)
        let history = try await source.syncBatch(groupID: "cloud", after: 0, deviceName: "Source")
        try await deliver(history, to: target, group: "cloud")
        #expect(try await target.clips().first?.copyCount == 1)
    }

    @Test @MainActor func boardTombstoneReleasesRetentionEvenBeforeMemberRemovalArrives() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let id = try await source.capture(draft("board-only favorite"), policy: policy)
        let board = Pinboard(name: "removed board")
        try await source.saveBoard(board)
        try await source.assign(id, to: board.id)
        let first = try await transfer(source, to: target)
        try await source.deleteBoard(board.id)
        var deletion = try await source.syncBatch(groupID: "lan", after: 0, deviceName: "A", collectionsAfter: first.collections!.cursor)
        deletion.collections!.records.removeAll {
            if case .favorite = $0.value { return true }
            return false
        }
        try await deliver(deletion, to: target, group: "lan", after: first.cursor, collectionsAfter: first.collections!.cursor)
        #expect(try await target.clips(filter: .init(pinnedOnly: true)).isEmpty)
        #expect(try await target.stats().count == 1)
        let third = try HistoryStore()
        try await transfer(target, to: third)
        #expect(try await third.clips().isEmpty, "A removed board must not relay its old contents as favorites")
        try await deliver(first, to: third, group: "offline-peer")
        #expect(try await third.clips().isEmpty, "Late membership snapshots cannot restore content for a deleted board")
        try await target.prune(policy: .init(maxItems: 1, maxDays: 0, maxBytes: 1))
        #expect(try await target.clips().isEmpty)
    }

    @Test @MainActor func malformedCollectionsRejectTheWholePageBeforeHistoryChanges() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let pasteboard = NSPasteboard(name: .init("paste2.collections.invalid.\(UUID())"))
        let receiver = LANSyncService(store: target, pasteboard: pasteboard, discovery: false)
        defer { receiver.stop(); pasteboard.releaseGlobally() }
        receiver.configure(group: group)
        let id = try await source.capture(draft("valid history"), policy: policy, syncGroupID: group.id)
        try await source.setPinned(id, pinned: true)
        let valid = try await source.syncBatch(groupID: group.id, after: 0, deviceName: "Source", collectionsAfter: 0)
        let changeCount = pasteboard.changeCount
        for mutation in 0..<4 {
            var invalid = valid
            switch mutation {
            case 0: invalid.collections!.records[0].revision = -1
            case 1: invalid.collections!.records[0].content!.record.payload = draft("wrong fingerprint").payload
            case 2: invalid.collections!.records[0].sequence = 0
            default: invalid.collections!.records[0].content!.deviceID = "invalid identity"
            }
            do {
                try await receiver.accept(invalid, after: 0, group: group, collectionsAfter: 0)
                Issue.record("Accepted malformed collection metadata")
            } catch LANSyncError.invalidMessage {} catch { throw error }
            #expect(try await target.stats().count == 0)
            #expect(try await target.syncCursor(groupID: group.id, deviceID: valid.deviceID) == 0)
            #expect(try await target.collectionSyncCursor(groupID: group.id, deviceID: valid.deviceID) == 0)
            #expect(pasteboard.changeCount == changeCount)
        }
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LANSyncError.timedOut
    }

    @Test @MainActor func realTCPImportsFavoritesAndBoardOnlyEditsWithoutTouchingClipboard() async throws {
        let source = try HistoryStore(), target = try HistoryStore()
        let group = try LANSyncGroup(code: LANSyncGroup.newCode())
        let a = NSPasteboard(name: .init("paste2.collections.a.\(UUID())"))
        let b = NSPasteboard(name: .init("paste2.collections.b.\(UUID())"))
        b.setString("keep my current clipboard", forType: .string)
        let sender = LANSyncService(store: source, pasteboard: a, discovery: false)
        let receiver = LANSyncService(store: target, pasteboard: b, discovery: false)
        defer { sender.stop(); receiver.stop(); a.releaseGlobally(); b.releaseGlobally() }
        let id = try await source.capture(draft("old favorite"), policy: policy)
        try await source.setPinned(id, pinned: true)
        var board = Pinboard(name: "board")
        try await source.saveBoard(board)
        try await source.assign(id, to: board.id)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let payloads = [
            ClipPayload(entries: [.init(["public.png": png])]),
            ClipPayload(entries: [.init(["public.utf8-plain-text": Data("rich favorite".utf8),
                                         "public.html": Data("<b>rich favorite</b>".utf8)])])
        ]
        for payload in payloads {
            let content = try #require(ClipboardReader.draft(from: payload))
            let favoriteID = try await source.capture(content, policy: policy)
            try await source.assign(favoriteID, to: board.id)
        }
        var imports = 0
        receiver.onImport = { imports += 1 }
        sender.configure(group: group); receiver.configure(group: group)
        try await waitUntil { sender.transport.port != nil && receiver.transport.port != nil }
        let deviceID = try await source.syncDeviceID()
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try #require(sender.transport.port))
        receiver.transport.peers = [deviceID: endpoint]
        let count = b.changeCount
        receiver.synchronize()
        try await waitUntil { receiver.lastSync != nil }
        let favorites = try await target.clips(filter: .init(boardID: board.id))
        #expect(favorites.count == 3)
        for payload in payloads {
            let clip = try #require(favorites.first { $0.fingerprint == payload.fingerprint })
            #expect(try await target.payload(for: clip.id) == payload)
        }
        #expect(b.changeCount == count && b.string(forType: .string) == "keep my current clipboard")
        #expect(imports == 1)
        let firstSync = receiver.lastSync
        board.name = "renamed without copying"
        try await source.saveBoard(board)
        receiver.synchronize()
        try await waitUntil { receiver.lastSync != firstSync }
        #expect(try await target.boards() == [board])
        #expect(imports == 2 && b.changeCount == count)
        // A legacy request still receives the original, history-only response.
        let legacy = try await receiver.transport.pull(from: endpoint, deviceID: deviceID, after: 0)
        #expect(legacy.collections == nil && legacy.records.isEmpty)
        let pending = try await source.syncBatch(groupID: group.id, after: 0, deviceName: "A", collectionsAfter: 0)
        receiver.configure(group: group, paused: true)
        do {
            try await receiver.accept(pending, after: 0, group: group, collectionsAfter: 0)
            Issue.record("Paused receiver imported favorites")
        } catch LANSyncError.stopped {} catch { throw error }
    }

    @Test func olderMessagesDecodeWithoutCollectionFields() throws {
        struct OldRequest: Codable { var version = 1; var requestID = UUID().uuidString; var after: Int64 = 7 }
        struct OldBatch: Codable {
            var deviceID = UUID().uuidString
            var deviceName = "Old Mac"
            var records: [LANSyncRecord] = []
            var cursor: Int64 = 7
            var hasMore = false
        }
        let encoder = PropertyListEncoder()
        let decoder = PropertyListDecoder()
        let request = try decoder.decode(LANSyncRequest.self, from: encoder.encode(OldRequest()))
        #expect(request.collectionsAfter == nil && request.after == 7)
        let batch = try decoder.decode(LANSyncBatch.self, from: encoder.encode(OldBatch()))
        #expect(batch.collections == nil && batch.cursor == 7)
        let newRequest = LANSyncRequest(after: 7, collectionsAfter: 10)
        #expect(try decoder.decode(OldRequest.self, from: encoder.encode(newRequest)).after == 7)
    }
}
