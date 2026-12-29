import AppKit
import CryptoKit
import Network
import Testing
@testable import Paste2Core

@Suite("Feige text ingest", .serialized)
struct FeigeIngestTests {
    private let code = "0123456789abcdef0123456789abcdef"

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw FeigeIngestError.stopped
    }

    @MainActor @Test func loneLinkIsClassifiedSeparatelyFromMixedText() throws {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let mixed = FeigeMessage(id: String(repeating: "a", count: 32), peer: "桌面", text: "看这个\nhttps://example.com/a:b?x=1", time: now)
        let mixedDraft = try #require(FeigeClipboard.draft(mixed))
        #expect(mixedDraft.kind == .text)
        #expect(mixedDraft.text.contains("https://example.com/a:b?x=1"))
        #expect(mixedDraft.payload.entries[0].representations["public.url"] == nil)
        #expect(mixedDraft.sourceName == "飞鸽 · 桌面")

        let link = FeigeMessage(id: String(repeating: "b", count: 32), peer: "", text: "  https://example.com/a:b?x=1\n", time: now)
        let linkDraft = try #require(FeigeClipboard.draft(link))
        #expect(linkDraft.kind == .link)
        #expect(linkDraft.payload.entries[0].representations["public.url"] != nil)
        #expect(ClipboardReader.plainText(linkDraft.payload) == "https://example.com/a:b?x=1")

        let file = FeigeMessage(id: String(repeating: "c", count: 32), peer: "", text: "file:///tmp/secret", time: now)
        let fileDraft = try #require(FeigeClipboard.draft(file))
        #expect(fileDraft.kind != .link)
        #expect(fileDraft.payload.entries[0].representations["public.url"] == nil)
    }

    @Test func sealedJavaVectorOpensAndWrongCodeDoesNot() throws {
        let sealed = try #require(Data(hex: javaVector))
        let message = try FeigeFrame.open(FeigeMessage.self, code: code, data: sealed)
        #expect(message.text == "https://example.com/a:b?x=1")
        #expect(message.peer == "desk")
        #expect(message.id == "aabbccddeeff00112233445566778899")
        #expect(message.time == 1_710_000_000_000)
        #expect(throws: (any Error).self) { try FeigeFrame.open(FeigeMessage.self, code: LANSyncGroup.newCode(), data: sealed) }
        #expect(!sealed.contains(Data("example.com".utf8)))
    }

    @MainActor @Test func pushWritesClipboardOnceAndRejectsABadMessage() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("feige-ingest-\(UUID().uuidString)"))
        board.clearContents()
        let service = FeigeIngestService()
        let store = try HistoryStore()
        let accepted = Count()
        service.accept = { message in
            accepted.value += 1
            guard let draft = FeigeClipboard.draft(message) else { return true }
            _ = try await store.capture(draft)
            return ClipboardReader.write(draft.payload, to: board, sourceBundleID: draft.sourceBundleID)
        }
        try service.start(code: " \(code) ", discover: false)
        try await waitUntil { service.port != nil }
        let port = try #require(service.port?.rawValue)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let id = "0123456789abcdef0123456789abcdef"
        let first = try await push(FeigeMessage(id: id, peer: "甲", text: "中文 https://example.com/a", time: now), port: port)
        #expect(first.ok && first.stored)
        #expect(accepted.value == 1)
        #expect(board.string(forType: .string) == "中文 https://example.com/a")
        let again = try await push(FeigeMessage(id: id, peer: "甲", text: "中文 https://example.com/a", time: now), port: port)
        #expect(again.ok && !again.stored)
        #expect(accepted.value == 1)
        let clips = try await store.clips()
        #expect(clips.count == 1)
        #expect(clips[0].kind == .text)

        let huge = FeigeMessage(id: String(repeating: "d", count: 32), peer: "", text: String(repeating: "a", count: 60_001), time: now)
        let rejected = try await push(huge, port: port)
        #expect(!rejected.ok && !rejected.stored)
        #expect(accepted.value == 1)
        service.stop()
    }

    @MainActor private func push(_ message: FeigeMessage, port: UInt16) async throws -> FeigeReply {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let channel = LANSyncChannel(connection)
        try await channel.start()
        defer { channel.close() }
        try await channel.sendFrame(FeigeFrame.seal(message, code: code))
        return try FeigeFrame.open(FeigeReply.self, code: code, data: try await channel.receiveFrame(maximum: 4096))
    }
}

private let javaVector = "0000000000000000000000006ee56eb609a2a5746f5466fbdfb5393016501000db792af603d14c5bef978659b633f171b4e58b98ef75c35670544b2b1c9cf108a68ba1efb1f01e759b8c74c44647c548f84de32ba5681604cb926ef20b8b6f2526b7e57596cf31b478bb04bc8102eb7cc257e87618c839dbf1b4870e2bed1fd988c290a18e344b91efe5c6592405d83e1c4006"

private final class Count: @unchecked Sendable { var value = 0 }

private extension Data {
    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var data = Data(); data.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte); index = next
        }
        self = data
    }
}
