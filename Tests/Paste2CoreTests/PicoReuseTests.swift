import Foundation
import Testing
@testable import Paste2Core

@Suite struct MarkdownPreviewTests {
    @Test func plainTextAndArithmeticRemainLiteral() {
        for text in ["中文\n第二行", "2*3*4", "let count = 2 * 3", "#hashtag"] {
            let parsed = MarkdownCard.parse(text)
            #expect(!parsed.isMarkdown)
            #expect(parsed.blocks == [.paragraph(text)])
        }
    }

    @Test func orderedListsPreserveNumbersAcrossBlankLines() {
        let parsed = MarkdownCard.parse("3. 第三项\n\n5. 第五项")
        #expect(parsed.isMarkdown)
        #expect(parsed.blocks == [.ordered(items: [.init(number: 3, text: "第三项"), .init(number: 5, text: "第五项")])])
    }

    @Test func tabsIndentWithoutEatingListContent() {
        #expect(MarkdownCard.parse("\t- item").blocks == [.bullet(items: [.init(indent: 4, text: "item")])])
    }

    @Test func codePreservesWhitespaceAndWindowsLineEndings() {
        #expect(MarkdownCard.parse("```swift\r\nlet a = 1\r\n    a + 2\r\n```").blocks == [.code("let a = 1\n    a + 2")])
        #expect(MarkdownCard.parse("```\n**literal**\n\tindent").blocks == [.code("**literal**\n\tindent")])
    }

    @Test func headingsQuotesAndEmphasisAreRecognized() {
        #expect(MarkdownCard.parse("# 标题\n\n> 引用").blocks == [.heading(level: 1, text: "标题"), .quote("引用")])
        #expect(MarkdownCard.parse("这是 **重点**").isMarkdown)
    }
}

@Suite struct SyncCodeStorageTests {
    private let code = String(repeating: "a", count: 32)

    @Test func migratesAndReusesTheExistingGroup() throws {
        let storage = SyncCodeStorage.memory()
        #expect(try storage.load(legacyCode: code.uppercased()) == code)
        #expect(try storage.load(legacyCode: String(repeating: "b", count: 32)) == code)
    }

    @Test func createsOneStableCodeForANewInstallation() throws {
        let storage = SyncCodeStorage.memory()
        let first = try storage.load(legacyCode: nil)
        #expect(try LANSyncGroup(code: first).code == first)
        #expect(try storage.load(legacyCode: nil) == first)
    }

    @Test func failedReadDoesNotGenerateOrOverwriteACode() {
        var writes = 0
        let storage = SyncCodeStorage(read: { throw KeychainStoreError.unexpectedStatus(-1) }, write: { _ in writes += 1 })
        #expect(throws: KeychainStoreError.self) { try storage.load(legacyCode: code) }
        #expect(writes == 0)
    }

    @Test func failedWriteAndReadbackCannotReportSuccess() {
        let failedWrite = SyncCodeStorage(read: { nil }, write: { _ in throw KeychainStoreError.unexpectedStatus(-1) })
        #expect(throws: KeychainStoreError.self) { try failedWrite.load(legacyCode: code) }
        let failedReadback = SyncCodeStorage(read: { nil }, write: { _ in })
        #expect(throws: KeychainStoreError.self) { try failedReadback.save(code) }
    }

    @Test func invalidLegacyCodeIsPreservedForRecoveryInsteadOfReplaced() {
        var writes = 0
        let storage = SyncCodeStorage(read: { nil }, write: { _ in writes += 1 })
        #expect(throws: LANSyncError.self) { try storage.load(legacyCode: "broken") }
        #expect(writes == 0)
    }
}

@Suite struct DiagnosticLogTests {
    @Test func keepsOnlyRecentEventsInOrder() {
        let log = DiagnosticLog(capacity: 3)
        log.record(.servicesStarted)
        for code in 1...4 { log.record(.operationFailed, code: code) }
        #expect(log.snapshot().map(\.code) == [2, 3, 4])
    }

    @Test func concurrentWritesRemainBounded() {
        let log = DiagnosticLog()
        DispatchQueue.concurrentPerform(iterations: 600) { log.record(.operationFailed, code: $0) }
        #expect(log.snapshot().count == 400)
        #expect(Set(log.snapshot().compactMap(\.code)).count == 400)
    }
}
