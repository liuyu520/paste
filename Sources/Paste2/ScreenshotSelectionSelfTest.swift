import AppKit
import Paste2Core

/// Hidden selection panels and synthetic backgrounds: no desktop capture, pointer movement or cursor replacement.
@MainActor
enum ScreenshotSelectionSelfTest {
    static func run(directory: URL) throws {
        let cursor = ScreenshotCursor.yellowCrosshair
        try require(cursor.hotSpot == NSPoint(x: 22, y: 22) && cursor.image.size == NSSize(width: 44, height: 44),
                    "yellow cursor is not centered on the actual capture point")
        guard let tiff = cursor.image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
            throw SelfTest.Failure("yellow cursor did not render")
        }
        var yellow = 0, dark = 0, clear = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.alphaComponent < 0.05 { clear += 1 }
                else if color.redComponent > 0.9 && color.greenComponent > 0.8 && color.blueComponent < 0.15 { yellow += 1 }
                else if color.redComponent < 0.15 && color.greenComponent < 0.15 && color.blueComponent < 0.15 { dark += 1 }
            }
        }
        try require(yellow > 60 && dark > 60 && clear > 60, "cursor lost its yellow strokes, contrast outline or transparent background")

        let frames = [CGRect(x: 0, y: 0, width: 800, height: 500), CGRect(x: -640, y: 0, width: 640, height: 480)]
        let targets = [ScreenshotWindowSnapshot(id: 917, frame: CGRect(x: 100, y: 100, width: 400, height: 240), ownerPID: 0, role: .content),
                       ScreenshotWindowSnapshot(id: 918, frame: CGRect(x: 80, y: 80, width: 600, height: 360), ownerPID: 0, role: .content)]
        let picker = ScreenshotSelectionController(screenFrames: frames, windowTargets: targets, isSelfTest: true)
        var results: [ScreenshotSelection?] = []
        picker.begin { results.append($0) }
        try require(picker.panels.count == 2 && picker.panels.allSatisfy { !$0.isVisible }, "isolated picker showed a real screen overlay")
        let view = picker.views[0]
        send(.mouseMoved, at: CGPoint(x: 340, y: 240), to: view)
        for (name, color) in [("yellow-crosshair-dark", NSColor(srgbRed: 0.15, green: 0.17, blue: 0.36, alpha: 1)),
                               ("yellow-crosshair-light", NSColor.white)] {
            view.previewBackground = color
            try SelfTest.render(view, to: directory.appendingPathComponent("\(name).png"))
        }
        view.keyDown(with: key(49, character: " ", window: view.window!))
        try require(picker.isWindowMode && picker.hoveredWindow?.id == 917,
                    "Space failed to choose the frontmost window under the cursor")
        try require(picker.selectionRect == CGRect(x: 100, y: 160, width: 400, height: 240), "window highlight used the wrong screen origin")
        try SelfTest.render(view, to: directory.appendingPathComponent("yellow-crosshair-window.png"))
        send(.leftMouseDown, at: CGPoint(x: 340, y: 240), to: view)
        try require(results.isEmpty, "window selection finished before releasing the mouse")
        send(.leftMouseUp, at: CGPoint(x: 340, y: 240), to: view)
        try require(results.count == 1 && results[0] == .window(917) && picker.panels.isEmpty && !picker.isSelecting,
                    "window capture did not clean up its selection panels")
        picker.cancel()
        try require(results.count == 1, "selection completion ran twice")

        picker.begin { results.append($0) }
        try require(!picker.isWindowMode && picker.selectionRect == nil, "reopening retained a stale window or selection")
        let left = picker.views[1]
        left.previewBackground = NSColor(srgbRed: 0.1, green: 0.22, blue: 0.3, alpha: 1)
        send(.leftMouseDown, at: CGPoint(x: -580, y: 410), to: left)
        send(.leftMouseDragged, at: CGPoint(x: -180, y: 110), to: left)
        try SelfTest.render(left, to: directory.appendingPathComponent("yellow-crosshair-region.png"))
        send(.leftMouseUp, at: CGPoint(x: -180, y: 110), to: left)
        try require(results.last! == .region(CGRect(x: -580, y: 90, width: 400, height: 300)),
                    "secondary display drag changed screenshot position or size")
        try require(picker.panels.isEmpty && picker.views.isEmpty, "region selection overlays leaked into capture")

        picker.begin { results.append($0) }
        let cancelled = picker.views[0]
        send(.leftMouseDown, at: CGPoint(x: 100, y: 100), to: cancelled)
        send(.leftMouseUp, at: CGPoint(x: 100, y: 100), to: cancelled)
        try require(picker.isSelecting && results.count == 2, "an empty click incorrectly captured the screen")
        cancelled.keyDown(with: key(53, character: "", window: cancelled.window!))
        try require(results.count == 3 && results[2] == nil && picker.panels.isEmpty,
                    "Escape failed to cancel and clean up the picker")

        let empty = ScreenshotSelectionController(screenFrames: [], isSelfTest: true)
        var emptyFinished = false
        empty.begin { selection in emptyFinished = selection == nil }
        try require(emptyFinished && !empty.isSelecting, "missing displays left capture waiting forever")

        let menu = ScreenshotWindowSnapshot(id: 919, frame: CGRect(x: 430, y: 40, width: 150, height: 90), ownerPID: 7, role: .transient)
        let dialog = ScreenshotWindowSnapshot(id: 920, frame: CGRect(x: 220, y: 80, width: 240, height: 80), ownerPID: 7, role: .transient)
        let document = ScreenshotWindowSnapshot(id: 921, frame: CGRect(x: 100, y: 100, width: 400, height: 240), ownerPID: 7, role: .content)
        let layered = ScreenshotSelectionController(screenFrames: [frames[0]], windowTargets: [menu, dialog, document], isSelfTest: true)
        layered.begin { _ in }
        let layeredView = layered.views[0]
        layeredView.keyDown(with: key(49, character: " ", window: layeredView.window!))
        send(.mouseMoved, at: CGPoint(x: 160, y: 300), to: layeredView)
        let expected = ScreenshotWindows.captureBounds(of: document.id, among: [menu, dialog, document]).map {
            ScreenshotGeometry.cocoaRect(from: $0, primaryScreen: frames[0])
        }
        try require(layered.isWindowMode && layered.hoveredWindow?.id == document.id && layered.selectionRect == expected,
                    "window highlight dropped the dialog or context menu")
        layered.cancel()

        print("Yellow cursor checks passed: contrast, centered hotspot, region/window selection, secondary coordinates, Escape and cleanup")
    }

    private static func send(_ type: NSEvent.EventType, at point: CGPoint, to view: ScreenshotSelectionView) {
        let window = view.window!
        let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point), modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: view.mouseMoved(with: event)
        }
    }

    private static func key(_ code: UInt16, character: String, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTest.Failure(message) }
    }
}
