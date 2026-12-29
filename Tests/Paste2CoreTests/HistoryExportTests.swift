import Foundation
import GRDB
import Testing
@testable import Paste2Core

@Suite("Complete Markdown export")
struct HistoryExportTests {
    private func draft(_ text: String, title: String = "Fixture", kind: ClipKind = .text) -> CaptureDraft {
        .init(payload: .init(entries: [.init(["public.utf8-plain-text": Data(text.utf8)])]),
              kind: kind, text: String(text.prefix(100_000)), title: title)
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("paste2-export-tests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func exportsBeyondTheCardLimitAndKeepsFullPayload() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HistoryStore()
        let long = String(repeating: "字", count: 100_100) + "TAIL_AFTER_SEARCH_INDEX"
        try await store.insertExportFixtures((0..<5001).map { draft("entry-\($0)", title: "Entry \($0)") } + [draft(long)])
        #expect(try await store.clips().count == 5000)
        let output = folder.appendingPathComponent("all.md")
        let result = try await store.exportMarkdown(filter: .init(), title: "全部历史", to: output)
        let text = try String(contentsOf: output, encoding: .utf8)
        #expect(result.count == 5002)
        #expect(text.contains(long))
        #expect(text.contains("entry-0\n"))
        #expect(text.contains("entry-5000\n"))
        #expect(try await store.stats().count == 5002)
    }

    @Test func usesTheSameBoardFavoritesLiteralSearchAndOrdering() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HistoryStore()
        let board = Pinboard(name: "Commands")
        try await store.saveBoard(board)
        let a = try await store.capture(draft("literal %_ match", title: "A"))
        let b = try await store.capture(draft("literal %_ match 2", title: "B"))
        let c = try await store.capture(draft("other", title: "C"))
        try await store.assign(a, to: board.id)
        try await store.assign(b, to: board.id)
        try await store.setHistoryPinned(a, pinned: true)
        try await store.setPinned(c, pinned: true)
        try await store.moveHistoryClip(b, relativeTo: c, after: false)
        #expect(try await store.clips().map(\.id) == [a, b, c])
        for filter in [HistoryFilter(), .init(boardID: board.id), .init(query: "%_", pinnedOnly: true), .init(kind: .image)] {
            let expected = try await store.clips(filter: filter)
            let url = folder.appendingPathComponent("filtered.md")
            let result = try await store.exportMarkdown(filter: filter, title: "结果", to: url)
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(result.count == expected.count)
            for (index, clip) in expected.enumerated() { #expect(text.contains("## \(index + 1). \(clip.title)\n")) }
        }
    }

    @Test func handlesRichTextFencesFileReferencesAndExistingOCR() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HistoryStore()
        let literal = "```swift\nhello\n````\n# literal header"
        try await store.capture(draft(literal, title: "[link](x)\n# title"))
        let rtf = CaptureDraft(payload: .init(entries: [.init(["public.rtf": Data("{\\rtf1\\ansi Rich text fixture}".utf8)])]),
                               kind: .text, text: "truncated index", title: "RTF")
        try await store.capture(rtf)
        let file = CaptureDraft(payload: .init(entries: [.init(["public.file-url": Data("file:///unmounted/folder/a.txt".utf8)])]),
                                kind: .file, text: "short", title: "File")
        try await store.capture(file)
        let image = CaptureDraft(payload: .init(entries: [.init(["public.png": Data([1, 2, 3])])]), kind: .image, text: "", title: "Image")
        let imageID = try await store.capture(image)
        try await store.saveRecognizedText("OCR fixture", for: imageID)
        let url = folder.appendingPathComponent("formats.md")
        let result = try await store.exportMarkdown(filter: .init(), title: "Formats", to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(result.count == 4 && result.nonTextCount == 1)
        #expect(text.contains("`````text\n" + literal + "\n`````"))
        #expect(text.contains("Rich text fixture"))
        #expect(!text.contains("truncated index"))
        #expect(text.contains("file:///unmounted/folder/a.txt"))
        #expect(text.contains("OCR fixture"))
        #expect(text.contains("二进制内容未导出"))
    }

    @Test func corruptPayloadAndMissingBoardLeaveDestinationUntouched() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HistoryStore()
        let id = try await store.capture(draft("broken fixture"))
        try await store.corruptExportFixture(id)
        let url = folder.appendingPathComponent("existing.md")
        try Data("keep previous file".utf8).write(to: url)
        for filter in [HistoryFilter(), .init(boardID: "deleted-board")] {
            await #expect(throws: (any Error).self) { try await store.exportMarkdown(filter: filter, title: "Fail", to: url) }
            #expect(try String(contentsOf: url, encoding: .utf8) == "keep previous file")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["existing.md"])
        }
    }

    @Test func cancellationDoesNotReplaceDestination() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("existing.md")
        try Data("previous".utf8).write(to: url)
        let store = try HistoryStore()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.exportMarkdown(filter: .init(), title: "Canceled", to: url)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try String(contentsOf: url, encoding: .utf8) == "previous")
    }
}

private extension HistoryStore {
    func insertExportFixtures(_ drafts: [CaptureDraft]) throws {
        try database.write { db in
            for draft in drafts { _ = try Self.capture(draft, db: db) }
        }
    }
    func corruptExportFixture(_ id: String) throws {
        try database.write { try $0.execute(sql: "UPDATE payloads SET data = ? WHERE clipID = ?", arguments: [Data([0]), id]) }
    }
}
