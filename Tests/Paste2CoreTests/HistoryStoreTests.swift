import Foundation
import GRDB
import Testing
@testable import Paste2Core

@Suite("History persistence")
struct HistoryStoreTests {
    private let unlimited = RetentionPolicy(maxItems: 5000, maxDays: 0)

    private func imageDraft(_ title: String, date: Date = Date()) -> CaptureDraft {
        CaptureDraft(payload: .init(entries: [.init(["public.png": Data(title.utf8)])]),
                     kind: .image, text: "", title: title, sourceBundleID: "com.example.preview",
                     sourceName: "Preview", date: date)
    }

    private func draft(_ text: String, date: Date = Date()) -> CaptureDraft {
        CaptureDraft(payload: .init(entries: [.init(["public.utf8-plain-text": Data(text.utf8)])]),
                     kind: .text, text: text, title: text, sourceBundleID: "com.example.editor", sourceName: "Editor", date: date)
    }

    @Test func temporaryShelfSurvivesRestartAndExpiresWithoutDeletingFavorites() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let database = path.appendingPathComponent("history.sqlite").path
        let store = try HistoryStore(path: database)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try await store.capture(draft("临时内容", date: start))
        try await store.setTemporary(id, enabled: true, now: start)
        try await store.capture(draft("临时内容", date: start.addingTimeInterval(60)))
        let reopened = try HistoryStore(path: database)
        let filter = HistoryFilter(temporaryOnly: true)
        let before = start.addingTimeInterval(86_399)
        let end = start.addingTimeInterval(86_400)
        try await reopened.setTemporary(id, enabled: true, now: before)
        let tiny = RetentionPolicy(maxItems: 1, maxDays: 1, maxBytes: 1)
        #expect(try await !reopened.prune(policy: tiny, now: before))
        #expect(try await reopened.clips(filter: filter, now: before).map(\.id) == [id])
        try await reopened.setPinned(id, pinned: true)
        #expect(try await reopened.clips(filter: filter, now: end).isEmpty)
        #expect(try await reopened.prune(policy: tiny, now: end))
        #expect(try await reopened.clips(filter: .init(pinnedOnly: true)).map(\.id) == [id])
        #expect(try await reopened.payload(for: id) != nil)
        try await reopened.setTemporary(id, enabled: true, now: end)
        #expect(try await reopened.clips(filter: filter, now: end).map(\.id) == [id])
        let secondDeadline = end.addingTimeInterval(86_400)
        let later = end.addingTimeInterval(300)
        #expect(try await reopened.changeTemporaryDeadline(id, matching: secondDeadline, renew: true, now: later))
        #expect(try await !reopened.changeTemporaryDeadline(id, matching: secondDeadline, renew: false, now: later))
        #expect(try await reopened.changeTemporaryDeadline(id, matching: later.addingTimeInterval(86_400), renew: false, now: later))
        #expect(try await reopened.clips(filter: filter, now: end).isEmpty)
    }

    @Test func temporaryMergeKeepsSelectionOrderAndRejectsExpiredParts() async throws {
        let store = try HistoryStore()
        let a = try await store.capture(draft("第一行\n第二行"))
        let b = try await store.capture(draft("链接"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.setTemporary(a, enabled: true, now: now)
        try await store.setTemporary(b, enabled: true, now: now.addingTimeInterval(1))
        #expect(try await store.mergedTemporaryText(ids: [b, a], now: now.addingTimeInterval(2)) == "链接\n第一行\n第二行")
        #expect(try await store.mergedTemporaryText(ids: [b, a], now: now.addingTimeInterval(86_400)) == nil)
    }

    @Test func deduplicationKeepsPinsAndUpdatesRecency() async throws {
        let store = try HistoryStore()
        let first = try await store.capture(draft("reusable"))
        try await store.setPinned(first, pinned: true)
        try await store.rename(first, title: "我的命令")
        let repeated = try await store.capture(draft("reusable", date: Date().addingTimeInterval(10)))
        let clips = try await store.clips()
        #expect(first == repeated)
        #expect(clips.count == 1)
        #expect(clips[0].copyCount == 2)
        #expect(clips[0].isPinned)
        #expect(clips[0].title == "我的命令")
    }

    @Test @MainActor func editingContentKeepsTheSameHistoryAndBoardItemAcrossRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("history.sqlite").path
        let store = try HistoryStore(path: path)
        let item = draft("旧正文")
        let id = try await store.capture(item, syncGroupID: "lan")
        try await store.capture(item, syncGroupID: "lan")
        let board = Pinboard(name: "常用命令")
        try await store.saveBoard(board)
        try await store.assign(id, to: board.id)
        try await store.setPinned(id, pinned: true)
        try await store.setHistoryPinned(id, pinned: true)
        try await store.setTemporary(id, enabled: true)
        let original = try #require(try await store.clips().first)
        try await store.rename(id, title: "自定义标题")
        let replacement = try #require(ClipboardReader.draft(from: ClipboardReader.textPayload("git status\n")))
        try await store.replaceContent(of: original, with: replacement, originalTitle: item.title)

        let reopened = try HistoryStore(path: path)
        let results = try await reopened.clips(filter: .init(query: "git", kind: .code, boardID: board.id))
        var expected = original
        expected.kind = .code
        expected.text = replacement.text
        expected.title = "自定义标题"
        expected.byteCount = replacement.payload.byteCount
        expected.fingerprint = replacement.payload.fingerprint
        #expect(results == [expected])
        #expect(try await reopened.stats().count == 1)
        #expect(try await reopened.payload(for: id) == replacement.payload)
        #expect(try await reopened.clips(filter: .init(query: "旧正文")).isEmpty)
        let batch = try await reopened.syncBatch(groupID: "lan", after: 0, deviceName: "Test", collectionsAfter: 0)
        #expect(batch.records.isEmpty)
        let favorites = batch.collections?.records.compactMap { record -> LANSyncFavorite? in
            if case .favorite(let value) = record.value { return value }
            return nil
        } ?? []
        #expect(favorites.first { $0.fingerprint == original.fingerprint }?.isFavorite == false)
        #expect(favorites.first { $0.fingerprint == expected.fingerprint }?.boardIDs == [board.id])
        #expect(try await reopened.capture(replacement) == id)
        #expect(try await reopened.clips().first?.copyCount == original.copyCount + 1)
    }

    @Test func editingContentRejectsDuplicatesStaleEditsAndDeletedItems() async throws {
        let store = try HistoryStore()
        let first = draft("first"), second = draft("second"), changed = draft("changed")
        let id = try await store.capture(first)
        let original = try #require(try await store.clips().first)
        let secondID = try await store.capture(second)
        await #expect(throws: ClipEditError.duplicate) {
            try await store.replaceContent(of: original, with: second, originalTitle: first.title)
        }
        #expect(try await store.payload(for: id) == first.payload)
        #expect(try await store.payload(for: secondID) == second.payload)
        let updated = try await store.replaceContent(of: original, with: changed, originalTitle: first.title)
        #expect(updated.title == changed.title)
        await #expect(throws: ClipEditError.changed) {
            try await store.replaceContent(of: original, with: first, originalTitle: first.title)
        }
        try await store.delete(id)
        await #expect(throws: ClipEditError.missing) {
            try await store.replaceContent(of: updated, with: first, originalTitle: changed.title)
        }
        #expect(try await store.clips().map(\.id) == [secondID])
    }

    @Test func fileDatabaseRestoresPayloadAndBoards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Paste2Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("history.sqlite").path
        let first = try HistoryStore(path: path)
        let original = draft("persist across restart")
        let id = try await first.capture(original)
        let board = Pinboard(name: "服务器命令")
        try await first.saveBoard(board)
        try await first.assign(id, to: board.id)
        try await first.setHistoryPinned(id, pinned: true)
        let newer = try await first.capture(draft("second history pin", date: original.date.addingTimeInterval(1)))
        try await first.setHistoryPinned(newer, pinned: true)
        try await first.capture(draft(original.text, date: original.date.addingTimeInterval(2)))
        let reopened = try HistoryStore(path: path)
        let payload = try await reopened.payload(for: id)
        let clips = try await reopened.clips(filter: .init(boardID: board.id))
        #expect(payload == original.payload)
        #expect(clips.map(\.id) == [id])
        let boards = try await reopened.boards()
        #expect(boards.first?.name == board.name)
        let history = try await reopened.clips()
        #expect(history.map(\.id) == [newer, id])
        #expect(history.allSatisfy { $0.isHistoryPinned })
    }

    @Test func historyPinsStayAheadOfNewAndRepeatedCopies() async throws {
        let store = try HistoryStore()
        let now = Date()
        let a = try await store.capture(draft("first pin", date: now), policy: unlimited)
        let b = try await store.capture(draft("second pin", date: now.addingTimeInterval(1)), policy: unlimited)
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setHistoryPinned(b, pinned: true)
        let c = try await store.capture(draft("new copy", date: now.addingTimeInterval(2)), policy: unlimited)
        let d = try await store.capture(draft("newest copy", date: now.addingTimeInterval(3)), policy: unlimited)
        let initial = try await store.clips()
        #expect(initial.map(\.id) == [b, a, d, c])

        try await store.rename(a, title: "renamed pin")
        let repeated = try await store.capture(draft("first pin", date: now.addingTimeInterval(4)), policy: unlimited)
        try await store.capture(draft("new copy", date: now.addingTimeInterval(5)), policy: unlimited)
        // Setting an existing pin or a deleted ID must not reshuffle the pinned group.
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setHistoryPinned("missing", pinned: true)
        let updated = try await store.clips()
        #expect(repeated == a)
        #expect(updated.map(\.id) == [b, a, c, d])
        #expect(updated[1].title == "renamed pin")
        #expect(updated[1].copyCount == 2)
        #expect(updated.prefix(2).map(\.historyPinOrder) == initial.prefix(2).map(\.historyPinOrder))
    }

    @Test func unpinRepinAndDeleteUseTheExistingHistoryOrder() async throws {
        let store = try HistoryStore()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let a = try await store.capture(draft("a", date: now), policy: unlimited)
        let b = try await store.capture(draft("b", date: now.addingTimeInterval(1)), policy: unlimited)
        let c = try await store.capture(draft("c", date: now.addingTimeInterval(2)), policy: unlimited)
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setHistoryPinned(b, pinned: true)
        try await store.setHistoryPinned(b, pinned: false)
        let unpinned = try await store.clips()
        #expect(unpinned.map(\.id) == [a, c, b])
        #expect(unpinned.last?.lastCopied == now.addingTimeInterval(1))
        try await store.setHistoryPinned(b, pinned: true)
        let repinned = try await store.clips()
        #expect(repinned.map(\.id) == [b, a, c])
        try await store.delete(b)
        let afterDelete = try await store.clips()
        #expect(afterDelete.map(\.id) == [a, c])
        let payload = try await store.payload(for: b)
        #expect(payload == nil)
        try await store.setHistoryPinned(a, pinned: false)
        let ordinary = try await store.clips()
        #expect(ordinary.map(\.id) == [c, a])
        #expect(ordinary.allSatisfy { !$0.isHistoryPinned })
    }

    @Test func historyMovesPersistWithoutChangingContentCopyTimesOrFavorites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Paste2Order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("history.sqlite").path
        let store = try HistoryStore(path: path)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let a = try await store.capture(draft("a", date: now), policy: unlimited)
        let b = try await store.capture(draft("b", date: now.addingTimeInterval(1)), policy: unlimited)
        let c = try await store.capture(draft("c", date: now.addingTimeInterval(2)), policy: unlimited)
        let board = Pinboard(name: "saved")
        try await store.saveBoard(board)
        for id in [a, b, c] { try await store.assign(id, to: board.id) }
        try await store.setPinned(a, pinned: true)
        let original = try await store.clips()

        #expect(try await store.moveHistoryClip(a, relativeTo: c, after: false))
        #expect(try await store.clips().map(\.id) == [a, c, b])
        #expect(try await store.moveHistoryClip(c, relativeTo: b, after: true))
        let reopened = try HistoryStore(path: path)
        let reordered = try await reopened.clips()
        #expect(reordered.map(\.id) == [a, b, c])
        for clip in reordered {
            var normalized = clip
            normalized.historyOrder = nil
            #expect(normalized == original.first { $0.id == clip.id })
            let originalPayload = try await store.payload(for: clip.id)
            #expect(try await reopened.payload(for: clip.id) == originalPayload)
        }
        #expect(try await reopened.clips(filter: .init(boardID: board.id)).map(\.id) == [c, b, a])
        #expect(try await reopened.clips(filter: .init(pinnedOnly: true)).map(\.id) == [c, b, a])
        #expect(try await reopened.stats().pinnedCount == 3)
    }

    @Test func newAndRepeatedCopiesKeepRecencyAfterManualMoves() async throws {
        let store = try HistoryStore()
        let now = Date()
        let a = try await store.capture(draft("a", date: now), policy: unlimited)
        let b = try await store.capture(draft("b", date: now.addingTimeInterval(1)), policy: unlimited)
        let c = try await store.capture(draft("c", date: now.addingTimeInterval(2)), policy: unlimited)
        try await store.moveHistoryClip(a, relativeTo: c, after: false)
        let fresh = try await store.capture(draft("fresh", date: now.addingTimeInterval(3)), policy: unlimited)
        #expect(try await store.clips().map(\.id) == [fresh, a, c, b])
        let repeated = try await store.capture(draft("b", date: now.addingTimeInterval(4)), policy: unlimited)
        let clips = try await store.clips()
        #expect(repeated == b)
        #expect(clips.map(\.id) == [b, fresh, a, c])
        #expect(clips.first?.copyCount == 2)
        #expect(clips.first?.historyOrder == nil)
    }

    @Test func historyMovesPreservePinPriorityAndUseExistingPinSlots() async throws {
        let store = try HistoryStore()
        let now = Date()
        let a = try await store.capture(draft("a", date: now), policy: unlimited)
        let b = try await store.capture(draft("b", date: now.addingTimeInterval(1)), policy: unlimited)
        let c = try await store.capture(draft("c", date: now.addingTimeInterval(2)), policy: unlimited)
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setHistoryPinned(b, pinned: true)
        let pinSlots = try await store.clips().prefix(2).map(\.historyPinOrder)
        #expect(try await store.moveHistoryClip(a, relativeTo: b, after: false))
        #expect(try await store.clips().map(\.id) == [a, b, c])
        #expect(try await store.clips().prefix(2).map(\.historyPinOrder) == pinSlots)
        #expect(try await store.moveHistoryClip(c, relativeTo: a, after: false) == false)
        #expect(try await store.moveHistoryClip(a, relativeTo: c, after: true) == false)
        try await store.capture(draft("b", date: now.addingTimeInterval(3)), policy: unlimited)
        try await store.setHistoryPinned(b, pinned: true)
        #expect(try await store.clips().map(\.id) == [a, b, c])
        try await store.setHistoryPinned(a, pinned: false)
        #expect(try await store.clips().map(\.id) == [b, c, a])
        #expect(try await store.stats().pinnedCount == 0)
    }

    @Test func filteredMovesPreserveHiddenRowsAndApplyBeforeLimit() async throws {
        let store = try HistoryStore()
        let now = Date()
        let a = try await store.capture(draft("match old", date: now), policy: unlimited)
        let hidden = try await store.capture(imageDraft("hidden", date: now.addingTimeInterval(1)), policy: unlimited)
        let b = try await store.capture(draft("match middle", date: now.addingTimeInterval(2)), policy: unlimited)
        let c = try await store.capture(draft("match new", date: now.addingTimeInterval(3)), policy: unlimited)
        let image = try await store.capture(imageDraft("new image", date: now.addingTimeInterval(4)), policy: unlimited)
        try await store.moveHistoryClip(a, relativeTo: c, after: false)
        #expect(try await store.clips(filter: .init(query: "match", kind: .text), limit: 2).map(\.id) == [a, c])
        #expect(try await store.clips().map(\.id) == [image, a, c, b, hidden])
        try await store.moveHistoryClip(hidden, relativeTo: image, after: false)
        #expect(try await store.clips(filter: .init(kind: .image)).map(\.id) == [hidden, image])
        #expect(try await store.clips().map(\.id) == [hidden, image, a, c, b])
        #expect(try await store.clips(limit: 1).first?.id == hidden)
    }

    @Test func repeatedMovesHandleEqualTimestampsAndMissingTargets() async throws {
        let store = try HistoryStore()
        let now = Date()
        for value in 0..<5 { try await store.capture(draft("same time \(value)", date: now), policy: unlimited) }
        var expected = try await store.clips().map(\.id)
        for _ in 0..<80 {
            let last = expected.removeLast()
            try await store.moveHistoryClip(last, relativeTo: expected[0], after: false)
            expected.insert(last, at: 0)
            #expect(try await store.clips().map(\.id) == expected)
        }
        let snapshot = try await store.clips()
        #expect(try await store.moveHistoryClip(expected[0], relativeTo: expected[1], after: false) == false)
        #expect(try await store.moveHistoryClip(expected[0], relativeTo: expected[0], after: true) == false)
        #expect(try await store.moveHistoryClip("missing", relativeTo: expected[0], after: true) == false)
        let deleted = expected.removeLast()
        try await store.delete(deleted)
        #expect(try await store.moveHistoryClip(expected[0], relativeTo: deleted, after: true) == false)
        #expect(try await store.clips() == snapshot.filter { $0.id != deleted })
    }

    @Test func movingOrdinaryHistoryDoesNotProtectItFromRetention() async throws {
        let store = try HistoryStore()
        let now = Date()
        let old = try await store.capture(draft("old", date: now.addingTimeInterval(-100 * 86400)), policy: unlimited)
        let fresh = try await store.capture(draft("fresh", date: now), policy: unlimited)
        try await store.moveHistoryClip(old, relativeTo: fresh, after: false)
        try await store.prune(policy: .init(maxDays: 30), now: now)
        #expect(try await store.clips().map(\.id) == [fresh])
        try await store.clearUnpinned()
        #expect(try await store.clips().isEmpty)
    }

    @Test func orderingMigrationPreservesPreviouslyPinnedHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Paste2V6-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("history.sqlite").path
        let store = try HistoryStore(path: path)
        let a = try await store.capture(draft("old pin"))
        let b = try await store.capture(draft("recent"))
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setPinned(b, pinned: true)
        let original = try await store.clips()
        // Remove only the new migration to recreate the shipped v6 database, including its pins.
        let legacy = try DatabaseQueue(path: path)
        try await legacy.write { db in
            try db.execute(sql: """
                DROP INDEX clips_temporaryUntil;
                ALTER TABLE clips DROP COLUMN temporaryUntil;
                DELETE FROM grdb_migrations WHERE identifier = 'v8-temporary-shelf';
                DROP INDEX clips_history_order;
                ALTER TABLE clips DROP COLUMN historyOrder;
                CREATE INDEX clips_history_order ON clips (historyPinOrder DESC, lastCopied DESC, id);
                DELETE FROM grdb_migrations WHERE identifier = 'v7-history-order';
                """)
        }
        try legacy.close()
        let migrated = try HistoryStore(path: path)
        #expect(try await migrated.clips() == original)
        #expect(try await migrated.payload(for: a) == draft("old pin").payload)
        try await migrated.setHistoryPinned(b, pinned: true)
        try await migrated.moveHistoryClip(a, relativeTo: b, after: false)
        #expect(try await migrated.clips().map(\.id) == [a, b])
    }

    @Test func historyPinsRespectFiltersAndRemainIndependentOfFavorites() async throws {
        let store = try HistoryStore()
        let now = Date()
        let a = try await store.capture(draft("shared old", date: now), policy: unlimited)
        let b = try await store.capture(draft("shared recent", date: now.addingTimeInterval(1)), policy: unlimited)
        var linkDraft = draft("https://example.com", date: now.addingTimeInterval(2))
        linkDraft.kind = .link
        let link = try await store.capture(linkDraft, policy: unlimited)
        let board = Pinboard(name: "mixed pins")
        try await store.saveBoard(board)
        try await store.setPinned(a, pinned: true)
        try await store.assign(a, to: board.id)
        try await store.assign(b, to: board.id)
        try await store.setHistoryPinned(link, pinned: true)
        try await store.setHistoryPinned(a, pinned: true)

        let limited = try await store.clips(limit: 1)
        #expect(limited.map(\.id) == [a])
        let searched = try await store.clips(filter: .init(query: "shared"))
        #expect(searched.map(\.id) == [a, b])
        let typed = try await store.clips(filter: .init(kind: .text))
        #expect(typed.map(\.id) == [a, b])
        let noMatch = try await store.clips(filter: .init(query: "missing"))
        #expect(noMatch.isEmpty)
        let shelf = try await store.shelfClips(filter: .init(query: "shared"), keepingHistoryPins: true)
        #expect(shelf.clips.map(\.id) == [a, link, b])
        #expect(shelf.matchingPinIDs == [a])
        let narrowed = try await store.shelfClips(filter: .init(query: "shared recent", kind: .text), keepingHistoryPins: true)
        #expect(narrowed.clips.map(\.id) == [a, b])
        #expect(narrowed.matchingPinIDs == [])
        let pinsOnly = try await store.shelfClips(filter: .init(query: "missing"), keepingHistoryPins: true)
        #expect(pinsOnly.clips.map(\.id) == [a, link])
        let bounded = try await store.shelfClips(filter: .init(query: "recent"), keepingHistoryPins: true, limit: 1)
        #expect(bounded.clips.map(\.id) == [a])
        let favorites = try await store.clips(filter: .init(pinnedOnly: true))
        let inBoard = try await store.clips(filter: .init(boardID: board.id))
        #expect(favorites.map(\.id) == [b, a])
        #expect(inBoard.map(\.id) == [b, a])
        let stats = try await store.stats()
        #expect(stats.pinnedCount == 2)

        try await store.setPinned(a, pinned: false)
        try await store.remove(a, from: board.id)
        let history = try await store.clips()
        #expect(history.first?.id == a)
        #expect(history.first?.isHistoryPinned == true)
        let remainingFavorites = try await store.clips(filter: .init(pinnedOnly: true))
        #expect(remainingFavorites.map(\.id) == [b])
    }

    @Test func imageFilterListsOnlyImagesAndKeepsPinsFirst() async throws {
        let store = try HistoryStore()
        let now = Date()
        _ = try await store.capture(draft("a note", date: now), policy: unlimited)
        let older = try await store.capture(imageDraft("older shot", date: now.addingTimeInterval(1)), policy: unlimited)
        let newer = try await store.capture(imageDraft("newer shot", date: now.addingTimeInterval(2)), policy: unlimited)
        try await store.setHistoryPinned(older, pinned: true)
        let images = try await store.clips(filter: .init(kind: .image))
        #expect(images.map(\.id) == [older, newer])
        #expect(images.allSatisfy { $0.kind == .image })
        let searched = try await store.clips(filter: .init(query: "newer", kind: .image))
        #expect(searched.map(\.id) == [newer])
        let missed = try await store.clips(filter: .init(query: "note", kind: .image))
        #expect(missed.isEmpty)
    }

    @Test(arguments: [
        RetentionPolicy(maxItems: 1, maxDays: 0),
        RetentionPolicy(maxItems: 5000, maxDays: 1),
        RetentionPolicy(maxItems: 5000, maxDays: 0, maxBytes: 1)
    ])
    func retentionProtectsHistoryPins(policy: RetentionPolicy) async throws {
        let store = try HistoryStore()
        let now = Date()
        let old = now.addingTimeInterval(-100 * 86400)
        let pinned = try await store.capture(draft("history pin", date: old), policy: unlimited)
        try await store.setHistoryPinned(pinned, pinned: true)
        let expired = try await store.capture(draft("ordinary old", date: old.addingTimeInterval(1)), policy: unlimited)
        try await store.capture(draft("ordinary recent", date: now), policy: unlimited)
        try await store.prune(policy: policy, now: now)
        let protected = try await store.clips()
        #expect(protected.first?.id == pinned)
        #expect(!protected.contains { $0.id == expired })
        try await store.setHistoryPinned(pinned, pinned: false)
        try await store.prune(policy: policy, now: now)
        let unprotected = try await store.clips()
        #expect(!unprotected.contains { $0.id == pinned })
    }

    @Test func clearingHistoryPreservesPinsWithoutAddingFavorites() async throws {
        let store = try HistoryStore()
        let a = try await store.capture(draft("pinned a"))
        let b = try await store.capture(draft("pinned b"))
        let c = try await store.capture(draft("ordinary"))
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setHistoryPinned(b, pinned: true)
        try await store.clearUnpinned()
        let preserved = try await store.clips()
        #expect(preserved.map(\.id) == [b, a])
        #expect(preserved.allSatisfy { !$0.isPinned })
        let payload = try await store.payload(for: c)
        #expect(payload == nil)
        try await store.setHistoryPinned(a, pinned: false)
        try await store.clearUnpinned()
        let remaining = try await store.clips()
        #expect(remaining.map(\.id) == [b])
    }

    @Test func migrationPreservesExistingHistoryAndFavorites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Paste2Migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("history.sqlite").path
        let original = draft("legacy payload")
        let boardID = UUID().uuidString
        let payloadData = try PropertyListEncoder().encode(original.payload)
        // A v1 schema fixture ensures the new migration upgrades real pre-feature records.
        let legacy = try DatabaseQueue(path: path)
        try await legacy.write { db in
            try db.execute(sql: """
                CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
                INSERT INTO grdb_migrations VALUES ('v1');
                CREATE TABLE clips (
                    id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
                    title TEXT NOT NULL, text TEXT NOT NULL, sourceBundleID TEXT NOT NULL,
                    sourceName TEXT NOT NULL, firstCopied DATETIME NOT NULL, lastCopied DATETIME NOT NULL,
                    copyCount INTEGER NOT NULL, isPinned BOOLEAN NOT NULL DEFAULT 0, byteCount INTEGER NOT NULL
                );
                CREATE INDEX clips_on_lastCopied ON clips (lastCopied);
                CREATE TABLE payloads (
                    clipID TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE,
                    data BLOB NOT NULL, thumbnail BLOB
                );
                CREATE TABLE boards (id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL, position INTEGER NOT NULL);
                CREATE TABLE clipBoards (
                    clipID TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                    boardID TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
                    PRIMARY KEY (clipID, boardID)
                );
                """)
            try db.execute(sql: "INSERT INTO clips VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                           arguments: ["legacy", original.payload.fingerprint, original.kind.rawValue,
                                       "custom title", original.text, original.sourceBundleID, original.sourceName,
                                       original.date, original.date, 3, true, original.payload.byteCount])
            try db.execute(sql: "INSERT INTO payloads (clipID, data) VALUES (?, ?)", arguments: ["legacy", payloadData])
            try db.execute(sql: "INSERT INTO boards VALUES (?, 'saved board', 'blue', 0)", arguments: [boardID])
            try db.execute(sql: "INSERT INTO clipBoards VALUES ('legacy', ?)", arguments: [boardID])
        }
        try legacy.close()
        let store = try HistoryStore(path: path)
        let migrated = try await store.clips(filter: .init(boardID: boardID))
        #expect(migrated.count == 1)
        #expect(migrated.first?.title == "custom title")
        #expect(migrated.first?.copyCount == 3)
        #expect(migrated.first?.isPinned == true)
        #expect(migrated.first?.isHistoryPinned == false)
        let payload = try await store.payload(for: "legacy")
        #expect(payload == original.payload)
        let sync = try await store.syncBatch(groupID: "lan", after: 0, deviceName: "Migrated", collectionsAfter: 0)
        #expect(sync.records.isEmpty)
        #expect(sync.collections?.records.count == 2)
        #expect(sync.collections?.records.compactMap(\.content).first?.record.payload == original.payload)
        try await store.setHistoryPinned("legacy", pinned: true)
        let newer = try await store.capture(draft("new after migration", date: original.date.addingTimeInterval(1)))
        let history = try await store.clips()
        #expect(history.map(\.id) == ["legacy", newer])
    }

    @Test func retentionProtectsFavoritesAndAllBoardMemberships() async throws {
        let store = try HistoryStore()
        let now = Date()
        let old = now.addingTimeInterval(-100 * 86400)
        let pinned = try await store.capture(draft("favorite", date: old), policy: unlimited)
        try await store.setPinned(pinned, pinned: true)
        let board = Pinboard(name: "重要")
        try await store.saveBoard(board)
        let inBoard = try await store.capture(draft("in board", date: old), policy: unlimited)
        try await store.assign(inBoard, to: board.id)
        let expired = try await store.capture(draft("expired", date: old), policy: unlimited)
        for index in 0..<5 {
            try await store.capture(draft("recent \(index)", date: now.addingTimeInterval(Double(index))), policy: unlimited)
        }
        #expect(try await store.prune(policy: .init(maxItems: 2, maxDays: 30), now: now))
        let remaining = try await store.clips()
        #expect(remaining.count == 4)
        #expect(remaining.contains { $0.id == pinned })
        #expect(remaining.contains { $0.id == inBoard })
        let removed = try await store.payload(for: expired)
        #expect(removed == nil)
    }

    @Test func searchTreatsSQLAndWildcardCharactersLiterally() async throws {
        let store = try HistoryStore()
        for text in ["服务器 100% 正常", "under_score", "Swift development", "x' OR 1=1"] {
            try await store.capture(draft(text))
        }
        let percent = try await store.clips(filter: .init(query: "%"))
        let underscore = try await store.clips(filter: .init(query: "_"))
        let sql = try await store.clips(filter: .init(query: "x' OR 1=1"))
        let tokens = try await store.clips(filter: .init(query: "SWIFT editor"))
        let chinese = try await store.clips(filter: .init(query: "服务器 正常"))
        #expect(percent.count == 1)
        #expect(underscore.count == 1)
        #expect(sql.count == 1)
        #expect(tokens.count == 1)
        #expect(chinese.count == 1)
    }

    @Test func deletingBoardKeepsContentAndClearingHistoryKeepsPins() async throws {
        let store = try HistoryStore()
        let a = try await store.capture(draft("a"))
        let b = try await store.capture(draft("b"))
        let c = try await store.capture(draft("c"))
        try await store.setPinned(a, pinned: true)
        let board = Pinboard(name: "board")
        try await store.saveBoard(board); try await store.assign(b, to: board.id)
        try await store.clearUnpinned()
        let remaining = try await store.clips()
        #expect(Set(remaining.map(\.id)) == Set([a, b]))
        let payload = try await store.payload(for: c)
        #expect(payload == nil)
        try await store.deleteBoard(board.id)
        let afterDelete = try await store.clips()
        #expect(afterDelete.count == 2)
        try await store.clearUnpinned()
        let afterClear = try await store.clips()
        #expect(afterClear.map(\.id) == [a])
    }

    @Test func collapsedHistoryShelfKeepsTheFirstTwoPinsAndEveryOrdinaryCard() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func clip(_ id: String, pin: Int64? = nil, favorite: Bool = false) -> Clip {
            Clip(id: id, fingerprint: id, kind: .text, title: id, text: id, sourceBundleID: "test", sourceName: "Test",
                 firstCopied: now, lastCopied: now, copyCount: 1, isPinned: favorite, byteCount: 1, historyPinOrder: pin)
        }
        let clips = [clip("pin-3", pin: 3), clip("pin-2", pin: 2), clip("pin-1", pin: 1),
                     clip("favorite", favorite: true), clip("ordinary")]
        #expect(Clip.visibleShelfCards(clips, collapsingHistoryPins: false).map(\.id) == clips.map(\.id))
        #expect(Clip.visibleShelfCards(clips, collapsingHistoryPins: true).map(\.id) == ["pin-3", "pin-2", "favorite", "ordinary"])
        #expect(Clip.visibleShelfCards([clip("only", pin: 1), clip("next")], collapsingHistoryPins: true).map(\.id) == ["only", "next"])
    }

    @Test func storageBudgetEvictsOldestUnpinnedContent() async throws {
        let store = try HistoryStore()
        let now = Date()
        for index in 0..<5 {
            try await store.capture(draft(String(repeating: String(index), count: 20), date: now.addingTimeInterval(Double(index))), policy: unlimited)
        }
        try await store.prune(policy: .init(maxItems: 100, maxDays: 0, maxBytes: 45))
        let remaining = try await store.clips()
        #expect(remaining.count == 2)
        #expect(remaining.first?.text == String(repeating: "4", count: 20))
    }
}
