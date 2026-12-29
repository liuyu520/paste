import AppKit
import Testing
@testable import Paste2Core

@Suite("Local image text recognition", .serialized)
struct ImageTextRecognitionTests {
    @MainActor private func image() throws -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 450,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1200, height: 450).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black]
        NSAttributedString(string: "截图文字识别", attributes: attributes).draw(at: NSPoint(x: 40, y: 310))
        NSAttributedString(string: "PASTE2 OCR 2026", attributes: attributes).draw(at: NSPoint(x: 40, y: 180))
        NSAttributedString(string: "let value = 42", attributes: attributes).draw(at: NSPoint(x: 40, y: 50))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test @MainActor func recognizesChineseEnglishAndCodeUsingVision() async throws {
        let text = try await ImageTextRecognizer().recognize(image())
        #expect(text.contains("OCR") && text.contains("2026") && text.contains("42"))
        #expect(text.contains("截图"))
    }

    @Test @MainActor func recognitionIndexIsSearchablePersistentAndNeverReplacesTheImage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("paste2-ocr-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.sqlite").path
        let store = try HistoryStore(path: file)
        let payload = ClipPayload(entries: [.init(["public.png": try image()])])
        let draft = try #require(ClipboardReader.draft(from: payload))
        let id = try await store.capture(draft)
        #expect(try await store.recognizedText(for: id) == nil)
        #expect(try await store.saveRecognizedText("图中文字 Zebra55 100% under_score", for: id))
        #expect(try await store.clips(filter: .init(query: "zebra55 图中")).map(\.id) == [id])
        #expect(try await store.clips(filter: .init(query: "100% under_score")).map(\.id) == [id])
        #expect(try await store.clips(filter: .init(query: "missing%")).isEmpty)
        #expect(try await store.payload(for: id) == payload)
        #expect(try await store.clips().first?.copyCount == 1)
        let restored = try HistoryStore(path: file)
        #expect(try await restored.recognizedText(for: id)?.contains("Zebra55") == true)
        #expect(try await restored.saveRecognizedText("", for: id))
        #expect(try await restored.recognizedText(for: id) == "", "An empty successful result must be cached")
        try await restored.delete(id)
        #expect(try await restored.recognizedText(for: id) == nil)
        #expect(try await restored.saveRecognizedText("late OCR result", for: id) == false)
        #expect(try await restored.stats().count == 0)
    }

    @Test func invalidImagesAndCancelledWorkFailWithoutResults() async throws {
        let recognizer = ImageTextRecognizer()
        await #expect(throws: (any Error).self) { try await recognizer.recognize(Data("not an image".utf8)) }
        let task = Task { try await recognizer.recognize(Data()) }
        task.cancel()
        do { _ = try await task.value; Issue.record("Cancelled recognition succeeded") }
        catch is CancellationError {} catch { throw error }
    }
}
