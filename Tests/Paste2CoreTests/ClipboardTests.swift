import AppKit
import Testing
@testable import Paste2Core

@Suite("Native clipboard", .serialized)
struct ClipboardTests {
    @MainActor private func withBoard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let board = NSPasteboard(name: .init("local.paste2.unit.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        try body(board)
    }

    @Test @MainActor func richTextRoundTripAndPlainText() throws {
        try withBoard { board in
            let item = NSPasteboardItem()
            item.setString("你好，Swift", forType: .string)
            item.setString("<b>你好，Swift</b>", forType: .html)
            board.writeObjects([item])
            let draft = try #require(ClipboardReader.read(board))
            #expect(draft.text == "你好，Swift")
            #expect(ClipboardReader.write(draft.payload, to: board))
            #expect(board.string(forType: .html) == "<b>你好，Swift</b>")
            #expect(ClipboardReader.read(board) == nil, "Our own restore must never be captured again")
            #expect(ClipboardReader.write(draft.payload, to: board, plainTextOnly: true))
            #expect(board.string(forType: .string) == "你好，Swift")
            #expect(board.data(forType: .html) == nil)
        }
    }

    @Test @MainActor func multipleFilesSurviveBothPasteModes() throws {
        try withBoard { board in
            let urls = [URL(fileURLWithPath: "/tmp/第一个文件.txt"), URL(fileURLWithPath: "/tmp/another file.pdf")]
            board.writeObjects(urls.map { $0 as NSURL })
            let draft = try #require(ClipboardReader.read(board))
            #expect(draft.kind == .file)
            #expect(draft.payload.entries.count == 2)
            for plain in [false, true] {
                #expect(ClipboardReader.write(draft.payload, to: board, plainTextOnly: plain))
                let restored = board.readObjects(forClasses: [NSURL.self]) as? [URL]
                #expect(restored == urls)
            }
        }
    }

    @Test @MainActor func confidentialAndTransientContentIsSkipped() throws {
        withBoard { board in
            // macOS 15 cannot publish the legacy "Pasteboard generator type" UTI.
            // Keep the legacy read filter, but exercise only types the OS can actually write.
            for marker in ClipboardReader.ignoredTypes where !marker.contains(" ") {
                board.clearContents()
                let publicItem = NSPasteboardItem(); publicItem.setString("visible", forType: .string)
                let secretItem = NSPasteboardItem(); secretItem.setString("secret", forType: .string)
                secretItem.setString("1", forType: .init(marker))
                board.writeObjects([publicItem, secretItem])
                #expect(ClipboardReader.read(board) == nil, "Any confidential member must suppress the whole copy")
            }
        }
    }

    @Test @MainActor func excludedAppsAndWhitespaceAreSkipped() {
        withBoard { board in
            board.setString("password", forType: .string)
            #expect(ClipboardReader.read(board, sourceBundleID: "com.apple.Passwords") == nil)
            #expect(ClipboardReader.read(board, sourceBundleID: "com.example.private", excludedApps: ["com.example.private"]) == nil)
            board.clearContents(); board.setString(" \n\t", forType: .string)
            #expect(ClipboardReader.read(board) == nil)
        }
    }

    @Test @MainActor func alternateFormatsDoNotDuplicatePastes() throws {
        try withBoard { board in
            let text = NSPasteboardItem(); text.setString("hello", forType: .string)
            let html = NSPasteboardItem(); html.setString("<b>hello</b>", forType: .html)
            board.writeObjects([text, html])
            let draft = try #require(ClipboardReader.read(board))
            #expect(draft.payload.entries.count == 1)
            #expect(draft.payload.entries[0].representations.count == 2)
        }
    }

    @Test @MainActor func monitorHonorsPauseAndDoesNotReplayPausedCopy() {
        withBoard { board in
            let monitor = ClipboardMonitor(pasteboard: board)
            monitor.excludedApps = []
            var captured: [String] = []
            monitor.onCapture = { captured.append($0.text) }
            board.clearContents(); board.setString("first", forType: .string)
            monitor.poll(); monitor.poll()
            #expect(captured == ["first"])
            monitor.setPaused(true)
            board.clearContents(); board.setString("private", forType: .string)
            monitor.setPaused(false); monitor.poll()
            #expect(captured == ["first"])
            board.clearContents(); board.setString("after", forType: .string)
            monitor.poll()
            #expect(captured == ["first", "after"])
        }
    }

    @Test func kindDetectionAndFingerprintAreStable() {
        #expect(ClipKind.classify(text: "https://example.com/a") == .link)
        #expect(ClipKind.classify(text: "#A2b3C4") == .color)
        #expect(ClipKind.classify(text: "import SwiftUI\nstruct Test {}") == .code)
        #expect(ClipKind.classify(text: "今天的工作笔记") == .text)
        let a = ClipPayload(entries: [.init(["a": Data([1]), "b": Data([2])])])
        let b = ClipPayload(entries: [.init(["b": Data([2]), "a": Data([1])])])
        let c = ClipPayload(entries: [.init(["a": Data([1])]), .init(["b": Data([2])])])
        #expect(a.fingerprint == b.fingerprint)
        #expect(a.fingerprint != c.fingerprint)
    }

    @Test @MainActor func oversizeCopyIsRejectedAtomically() {
        withBoard { board in
            let item = NSPasteboardItem()
            item.setData(Data(repeating: 65, count: ClipboardReader.maximumBytes + 1), forType: .string)
            board.writeObjects([item])
            #expect(ClipboardReader.read(board) == nil)
        }
    }
}
