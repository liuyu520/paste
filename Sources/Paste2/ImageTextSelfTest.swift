import AppKit
import SwiftUI
import Paste2Core

@MainActor
enum ImageTextSelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let data = try Data(contentsOf: directory.appendingPathComponent("annotated-image.png"))
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.png.rawValue: data])])
        guard let draft = ClipboardReader.draft(from: payload, sourceBundleID: "ocr.fixture", sourceName: "OCR Fixture", excludedApps: []) else {
            throw SelfTest.Failure("OCR fixture failed")
        }
        let id = try await model.store.capture(draft)
        let change = model.pasteboard.changeCount
        let text = try await model.recognizeImageText(id: id)
        guard text.contains("重点"), model.pasteboard.changeCount == change else { throw SelfTest.Failure("OCR failed or modified the clipboard") }
        let cached = try await model.recognizeImageText(id: id)
        let found = try await model.store.clips(filter: .init(query: "重点"))
        guard cached == text, found.contains(where: { $0.id == id }), try await model.store.payload(for: id) == payload else {
            throw SelfTest.Failure("OCR cache/search modified the original image")
        }
        let copy: (String) -> Bool = { model.copyExtractedText($0, sourceBundleID: "ocr.fixture", sourceName: "OCR Fixture") }
        var loaded = false
        let view = NSHostingView(rootView: ImageTextView(title: "截图文字识别 · 演示", recognize: { _ in loaded = true; return text },
                                                        onCopy: copy, onClose: {}))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 648, height: 490), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view; window.appearance = NSAppearance(named: .aqua)
        view.layoutSubtreeIfNeeded()
        for _ in 0..<50 {
            if loaded { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard loaded else { throw SelfTest.Failure("OCR view did not load") }
        try await Task.sleep(for: .milliseconds(200))
        try SelfTest.render(view, to: directory.appendingPathComponent("image-text.png"))
        model.error = "previous copy error"
        guard copy(text), model.pasteboard.string(forType: .string) == text, model.error == nil else { throw SelfTest.Failure("OCR copy failed") }
        let build = ApplicationBuildInfo(info: ["CFBundleShortVersionString": "9.2.7", "CFBundleVersion": "14",
            "Paste2BuildRevision": "fixture", "Paste2BuildDate": "2026-01-02T03:04:05Z"], location: "/Fixture/Paste2.app")
        guard build.label == "9.2.7 (14)", build.builtAt != "未标记", build.location == "/Fixture/Paste2.app" else {
            throw SelfTest.Failure("build info did not use bundle metadata")
        }
        try await model.store.delete(id)
        await model.reload()
        try await verifyAutomaticRecognition(data)
        print("OCR checks passed: local Vision, original image, cache, search, copy, automatic capture and build metadata")
    }

    private static func verifyAutomaticRecognition(_ data: Data) async throws {
        let suite = "local.paste2.ocr-self-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let preferences = Preferences(defaults: defaults, syncCodeStorage: .memory())
        guard !preferences.automaticallyRecognizeImages else { throw SelfTest.Failure("automatic OCR must default to off") }
        preferences.automaticallyRecognizeImages = true
        preferences.excludedApps = ""
        guard Preferences(defaults: defaults, syncCodeStorage: .memory()).automaticallyRecognizeImages else { throw SelfTest.Failure("automatic OCR preference did not persist") }
        let store = try HistoryStore()
        let board = NSPasteboard(name: .init(suite))
        let model = AppModel(store: store, preferences: preferences, pasteboard: board,
                             networkDiscovery: false, automaticCloudSync: false,
                             batteryMonitor: BatteryMonitor(read: { .noBattery }), notificationEnvironment: .isolated,
                             speechEnvironment: .isolated)
        defer { model.stopServices(); board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        model.startServices()
        board.clearContents(); board.setData(data, forType: .png)
        let change = board.changeCount
        model.monitor.poll()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let clip = try await store.clips().first, let text = try await store.recognizedText(for: clip.id) {
                guard text.contains("重点"), board.changeCount == change else { throw SelfTest.Failure("automatic OCR changed the clipboard") }
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw SelfTest.Failure("automatic capture did not produce a searchable OCR result")
    }
}
