import AppKit
import Paste2Core
import ScreenCaptureKit

/// Keep screen access and capture replaceable, like PasteEnvironment.
/// Self-tests never request permission, capture the desktop or touch the general pasteboard.
@MainActor
struct ScreenshotEnvironment {
    var requestAccess: () async -> Bool
    var capture: (_ playSound: Bool) async throws -> Data?
    var cancel: () -> Void
    var sleep: (Duration) async throws -> Void

    static var live: Self {
        let runner = SystemScreenshot()
        return Self(requestAccess: {
                        let allowed = await preflightAccess()
                        return allowed || (!Task.isCancelled && CGRequestScreenCaptureAccess())
                    },
                    capture: { try await runner.capture(playSound: $0) },
                    cancel: { runner.cancel() },
                    sleep: { try await Task.sleep(for: $0) })
    }

    @concurrent
    private static func preflightAccess() async -> Bool { CGPreflightScreenCaptureAccess() }

    static var isolated: Self {
        Self(requestAccess: { false }, capture: { _ in throw CancellationError() }, cancel: {},
             sleep: { _ in try Task.checkCancellation() })
    }
}

extension ScreenshotFrozenDisplay {
    /// ScreenCaptureKit can finish any display first. The picker needs the primary display at index zero.
    @MainActor
    static func captureAll(frames: [CGRect], image: @escaping @MainActor (Int) async throws -> CGImage) async throws -> [Self] {
        guard let primary = frames.first else { throw ScreenshotFailure.captureFailed }
        return try await withThrowingTaskGroup(of: (Int, Self).self) { group in
            for (index, frame) in frames.enumerated() {
                group.addTask {
                    try Task.checkCancellation()
                    let quartz = ScreenshotGeometry.quartzRect(from: frame, primaryScreen: primary)
                    return (index, Self(frame: frame, quartzFrame: quartz, image: try await image(index)))
                }
            }
            var results: [(Int, Self)] = []
            for try await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

@MainActor
private final class SystemScreenshot {
    private var selectionController: ScreenshotSelectionController?

    func capture(playSound: Bool) async throws -> Data? {
        try Task.checkCancellation()
        // Both snapshots must finish before the picker takes focus and dismisses transient windows.
        async let targets = ScreenshotSelectionController.captureWindowTargets()
        let screens = try await Self.freezeDisplays()
        let windows = await targets
        try Task.checkCancellation()
        let selector = ScreenshotSelectionController(screenFrames: screens.map(\.frame), windowTargets: windows, screenshots: screens)
        selectionController = selector
        defer { selectionController = nil }
        guard let selection = await selector.select() else { return nil }
        try Task.checkCancellation()
        let data = try await Self.encode(selection, from: screens, windows: windows)
        try Task.checkCancellation()
        if playSound { Self.playShutter() }
        return data
    }

    func cancel() { selectionController?.cancel() }

    /// Full-display composite, including menus and dialogs. Cursor stays out, matching the old capture.
    private static func freezeDisplays() async throws -> [ScreenshotFrozenDisplay] {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { throw ScreenshotFailure.captureFailed }
        let nsScreens = NSScreen.screens
        return try await ScreenshotFrozenDisplay.captureAll(frames: nsScreens.map(\.frame)) { index in
            let screen = nsScreens[index]
            guard let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenshotFailure.captureFailed
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            if #available(macOS 14.2, *) { filter.includeMenuBar = true }
            let config = SCStreamConfiguration()
            let reported = CGFloat(filter.pointPixelScale)
            let scale = reported > 0 ? reported : screen.backingScaleFactor
            config.width = max(1, Int((screen.frame.width * scale).rounded()))
            config.height = max(1, Int((screen.frame.height * scale).rounded()))
            config.showsCursor = false
            config.capturesAudio = false
            if #available(macOS 14.2, *) { config.includeChildWindows = true }
            do { return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
            catch { throw ScreenshotFailure.captureFailed }
        }
    }

    @concurrent
    private static func encode(_ selection: ScreenshotSelection, from screens: [ScreenshotFrozenDisplay],
                               windows: [ScreenshotWindowSnapshot]) async throws -> Data {
        try Task.checkCancellation()
        let image = try crop(selection, from: screens, windows: windows)
        let data = try ImageAnnotationRenderer.png(image: image, annotations: [])
        guard data.count <= ClipboardReader.maximumBytes else { throw AnnotationError.tooLarge }
        return data
    }

    nonisolated private static func crop(_ selection: ScreenshotSelection, from screens: [ScreenshotFrozenDisplay],
                                         windows: [ScreenshotWindowSnapshot]) throws -> CGImage {
        let quartz: CGRect
        switch selection {
        case .region(let rect):
            quartz = rect.integral
        case .window(let id):
            guard let bounds = ScreenshotWindows.captureBounds(of: id, among: windows) else { throw ScreenshotFailure.captureFailed }
            quartz = bounds.integral
        }
        guard quartz.width >= 2, quartz.height >= 2 else { throw ScreenshotFailure.captureFailed }
        let hits: [(ScreenshotFrozenDisplay, CGRect)] = screens.compactMap { screen in
            let local = quartz.intersection(screen.quartzFrame)
            guard !local.isNull, local.width >= 1, local.height >= 1 else { return nil }
            return (screen, local)
        }
        guard let first = hits.first else { throw ScreenshotFailure.captureFailed }
        if hits.count == 1 { return try crop(first.0, to: first.1) }
        return try stitch(quartz, hits: hits)
    }

    nonisolated private static func crop(_ screen: ScreenshotFrozenDisplay, to quartz: CGRect) throws -> CGImage {
        let pixels = ScreenshotGeometry.pixelRect(from: quartz, display: screen.quartzFrame,
                                                  pixels: CGSize(width: screen.image.width, height: screen.image.height))
        guard pixels.width >= 1, pixels.height >= 1, let image = screen.image.cropping(to: pixels) else {
            throw ScreenshotFailure.captureFailed
        }
        return image
    }

    /// A window plus its menus can cross displays. Context origin stays bottom-left, so the piece
    /// that is higher on screen is placed at a larger y.
    nonisolated private static func stitch(_ quartz: CGRect, hits: [(ScreenshotFrozenDisplay, CGRect)]) throws -> CGImage {
        let scale = hits.map { CGFloat($0.0.image.width) / max($0.0.quartzFrame.width, 1) }.max() ?? 2
        let width = max(1, Int(ceil(quartz.width * scale)))
        let height = max(1, Int(ceil(quartz.height * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ScreenshotFailure.captureFailed
        }
        for (screen, local) in hits {
            let piece = try crop(screen, to: local)
            let dest = CGRect(x: (local.minX - quartz.minX) * scale, y: (quartz.maxY - local.maxY) * scale,
                              width: local.width * scale, height: local.height * scale)
            context.draw(piece, in: dest)
        }
        guard let image = context.makeImage() else { throw ScreenshotFailure.captureFailed }
        return image
    }

    private static func playShutter() {
        let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Grab.aif")
        NSSound(contentsOf: url, byReference: true)?.play()
    }
}

enum ScreenshotFailure: LocalizedError {
    case permissionDenied
    case captureFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "截图需要屏幕录制权限。请在 Paste2 设置中点击「截图权限…」，允许 Paste2 后重试；系统提示时请重新打开应用。"
        case .captureFailed:
            return "系统截图失败，请检查屏幕录制权限后重试。"
        }
    }
}
