import AppKit
import Paste2Core

struct ScreenshotFrozenDisplay: Sendable {
    let frame: CGRect // Cocoa screen frame.
    let quartzFrame: CGRect
    let image: CGImage
}

/// Owns only the selection UI. SystemScreenshot still captures the requested region/window.
@MainActor
final class ScreenshotSelectionController: NSObject, NSWindowDelegate {
    let screenFrames: [CGRect]
    let isSelfTest: Bool
    let windowTargets: [ScreenshotWindowSnapshot]
    private var screenshots: [ScreenshotFrozenDisplay]
    private var completion: ((ScreenshotSelection?) -> Void)?
    private var screenObserver: NSObjectProtocol?
    private(set) var panels: [ShelfPanel] = []
    private(set) var views: [ScreenshotSelectionView] = []
    private(set) var pointer = CGPoint.zero
    private(set) var isWindowMode = false
    private(set) var selectionRect: CGRect?
    private(set) var hoveredWindow: ScreenshotWindowSnapshot?
    private var anchor: CGPoint?
    private var dragScreen: CGRect?

    init(screenFrames: [CGRect] = NSScreen.screens.map(\.frame),
         windowTargets: [ScreenshotWindowSnapshot] = [], screenshots: [ScreenshotFrozenDisplay] = [],
         isSelfTest: Bool = false) {
        self.screenFrames = screenFrames
        self.isSelfTest = isSelfTest
        self.windowTargets = windowTargets
        self.screenshots = screenshots
        super.init()
    }

    var primaryScreen: CGRect { screenFrames.first ?? .zero }
    var isSelecting: Bool { completion != nil }

    func select() async -> ScreenshotSelection? {
        await withCheckedContinuation { continuation in begin { continuation.resume(returning: $0) } }
    }

    func begin(completion: @escaping (ScreenshotSelection?) -> Void) {
        guard !isSelecting, !screenFrames.isEmpty else { completion(nil); return }
        self.completion = completion
        anchor = nil; dragScreen = nil; selectionRect = nil; hoveredWindow = nil; isWindowMode = false
        pointer = isSelfTest ? CGPoint(x: primaryScreen.midX, y: primaryScreen.midY) : NSEvent.mouseLocation
        for frame in screenFrames {
            let panel = ShelfPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Paste2 · 截图选区"
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.acceptsMouseMovedEvents = true
            panel.animationBehavior = .none
            panel.delegate = self
            let view = ScreenshotSelectionView(controller: self, screenFrame: frame)
            // Keep the immutable full-resolution image out of the cursor/selection redraw loop.
            if let image = screenshots.first(where: { $0.frame == frame })?.image {
                let background = NSImageView(frame: view.bounds)
                background.imageScaling = .scaleAxesIndependently
                background.image = NSImage(cgImage: image, size: frame.size)
                background.wantsLayer = true
                background.addSubview(view)
                panel.contentView = background
            } else {
                panel.contentView = view
            }
            panels.append(panel); views.append(view)
        }
        if !isSelfTest {
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }
            for panel in panels { panel.orderFrontRegardless() }
            let index = screenFrames.firstIndex(where: { $0.contains(pointer) }) ?? 0
            panels[index].makeKeyAndOrderFront(nil)
            panels[index].makeFirstResponder(views[index])
            ScreenshotCursor.yellowCrosshair.set()
        }
    }

    func move(to point: CGPoint, square: Bool = false) {
        guard isSelecting else { return }
        let previousPointer = pointer
        let previousRect = selectionRect
        pointer = point
        if isWindowMode {
            let quartzPoint = CGPoint(x: point.x, y: primaryScreen.maxY - point.y)
            let target = windowTargets.first { $0.role != .chrome && $0.frame.contains(quartzPoint) }
            // The front-to-back snapshot stays fixed for the whole selection.
            if target?.id != hoveredWindow?.id {
                hoveredWindow = target
                selectionRect = target.flatMap { ScreenshotWindows.captureBounds(of: $0.id, among: windowTargets) }
                    .map { ScreenshotGeometry.cocoaRect(from: $0, primaryScreen: primaryScreen) }
            }
        } else if let anchor, let dragScreen {
            selectionRect = ScreenshotGeometry.region(from: anchor, to: point, in: dragScreen, square: square)
        }
        for view in views {
            let frame = view.screenFrame
            let highlightChanged = previousRect != selectionRect
                && (frame.intersects(previousRect ?? .null) || frame.intersects(selectionRect ?? .null))
            if frame.contains(previousPointer) || frame.contains(point) || highlightChanged {
                view.needsDisplay = true
            }
        }
    }

    func mouseDown(at point: CGPoint) {
        guard isSelecting else { return }
        if isWindowMode {
            move(to: point)
            anchor = point
            return
        }
        guard let screen = screenFrames.first(where: { $0.contains(point) }) else { return }
        anchor = point; dragScreen = screen; selectionRect = nil
        move(to: point)
    }

    func mouseUp(at point: CGPoint, square: Bool = false) {
        guard isSelecting, anchor != nil else { return }
        if isWindowMode {
            anchor = nil
            move(to: point)
            if let hoveredWindow { finish(.window(hoveredWindow.id)) }
            return
        }
        move(to: point, square: square)
        anchor = nil; dragScreen = nil
        if let selectionRect { finish(.region(ScreenshotGeometry.quartzRect(from: selectionRect, primaryScreen: primaryScreen))) }
    }

    func toggleMode() {
        guard isSelecting else { return }
        isWindowMode.toggle()
        anchor = nil; dragScreen = nil; selectionRect = nil; hoveredWindow = nil
        move(to: pointer)
        for view in views { view.needsDisplay = true } // The mode hint changes on every display.
    }

    func cancel() { finish(nil) }

    func windowDidResignKey(_ notification: Notification) {
        guard !isSelfTest else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isSelecting, !self.panels.contains(where: \.isKeyWindow) else { return }
            self.cancel()
        }
    }

    private func finish(_ selection: ScreenshotSelection?) {
        guard let completion else { return }
        self.completion = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver); self.screenObserver = nil }
        for panel in panels { panel.delegate = nil; panel.orderOut(nil); panel.close() }
        panels.removeAll(); views.removeAll(); screenshots.removeAll()
        if !isSelfTest { NSCursor.arrow.set() }
        completion(selection)
    }

    nonisolated static func captureWindowTargets() -> [ScreenshotWindowSnapshot] {
        // 在盖上选区之前取窗口。保留从前到后的顺序，并留下对话框、弹窗、菜单这些高层窗口。
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let help = Int(CGWindowLevelForKey(.helpWindow))
        return windows.compactMap { window in
            guard let id = window[kCGWindowNumber as String] as? UInt32,
                  let layer = window[kCGWindowLayer as String] as? Int, (0...help).contains(layer),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.width >= 2, frame.height >= 2 else { return nil }
            let role = ScreenshotWindows.role(layer: layer, frame: frame)
            guard role != .chrome else { return nil }
            let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            return ScreenshotWindowSnapshot(id: id, frame: frame, ownerPID: pid, role: role)
        }
    }
}

@MainActor
final class ScreenshotSelectionView: NSView {
    private weak var controller: ScreenshotSelectionController?
    let screenFrame: CGRect
    private var tracking: NSTrackingArea?
    var previewBackground: NSColor? // Synthetic background in isolated rendering only.
    override var acceptsFirstResponder: Bool { true }

    init(controller: ScreenshotSelectionController, screenFrame: CGRect) {
        self.controller = controller; self.screenFrame = screenFrame
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
        setAccessibilityLabel("截图选区：拖动框选，空格切换窗口，Esc 取消")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: ScreenshotCursor.yellowCrosshair) }
    override func cursorUpdate(with event: NSEvent) { if controller?.isSelfTest == false { ScreenshotCursor.yellowCrosshair.set() } }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        cursorUpdate(with: event)
        controller?.move(to: globalPoint(event), square: event.modifierFlags.contains(.shift))
    }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseDown(with event: NSEvent) {
        cursorUpdate(with: event)
        if controller?.isSelfTest == false { window?.makeFirstResponder(self) }
        controller?.mouseDown(at: globalPoint(event))
    }
    override func mouseUp(with event: NSEvent) { controller?.mouseUp(at: globalPoint(event), square: event.modifierFlags.contains(.shift)) }
    override func rightMouseDown(with event: NSEvent) { controller?.cancel() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { controller?.cancel() }
        else if event.keyCode == 49, !event.isARepeat { controller?.toggleMode() }
        else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { controller?.cancel() }

    private func globalPoint(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let controller else { return }
        // AppKit clears the transparent overlay. Clearing the context here also erases its backdrop.
        if controller.isSelfTest, let previewBackground {
            previewBackground.setFill(); bounds.fill()
        }
        // Keep a tiny alpha in the selected area so mouse events cannot fall through to another app.
        NSColor.black.withAlphaComponent(0.01).setFill(); bounds.fill()
        let shade = NSBezierPath(rect: bounds)
        if let selection = controller.selectionRect {
            let rect = selection.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
            shade.appendRect(rect); shade.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.18).setFill(); shade.fill()
        if let selection = controller.selectionRect {
            let path = NSBezierPath(rect: selection.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY))
            NSColor.black.withAlphaComponent(0.85).setStroke(); path.lineWidth = 4; path.stroke()
            ScreenshotCursor.color.setStroke(); path.lineWidth = 2; path.stroke()
        }
        let hint = controller.isWindowMode ? "点击选择窗口  ·  空格切回区域  ·  Esc 取消" : "拖动选择区域  ·  空格选择窗口  ·  Esc 取消"
        drawLabel(hint, near: CGPoint(x: bounds.midX - 175, y: bounds.maxY - 44), font: .systemFont(ofSize: 13, weight: .medium))
        guard screenFrame.contains(controller.pointer) else { return }
        let point = CGPoint(x: controller.pointer.x - screenFrame.minX, y: controller.pointer.y - screenFrame.minY)
        let label: String
        if let rect = controller.selectionRect { label = "\(Int(rect.width)) × \(Int(rect.height))" }
        else { label = "\(Int(controller.pointer.x).formatted())\n\(Int(controller.primaryScreen.maxY - controller.pointer.y).formatted())" }
        drawLabel(label, near: CGPoint(x: point.x + 27, y: point.y - 46), font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold))
        if controller.isSelfTest {
            ScreenshotCursor.yellowCrosshair.image.draw(in: CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44))
        }
    }

    private func drawLabel(_ label: String, near point: CGPoint, font: NSFont) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ScreenshotCursor.color]
        let text = label as NSString
        let size = text.size(withAttributes: attributes)
        let rect = CGRect(x: min(max(8, point.x), max(8, bounds.width - size.width - 24)),
                          y: min(max(8, point.y), max(8, bounds.height - size.height - 16)),
                          width: size.width + 16, height: size.height + 10)
        NSColor.black.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        text.draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 5), withAttributes: attributes)
    }
}
