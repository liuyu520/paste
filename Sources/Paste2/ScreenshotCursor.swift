import AppKit

/// One high-contrast cursor shared by screen selection and the annotation canvas.
@MainActor
enum ScreenshotCursor {
    static let color = NSColor(srgbRed: 1, green: 0.88, blue: 0.04, alpha: 1)
    static let size = NSSize(width: 44, height: 44)
    static let hotSpot = NSPoint(x: 22, y: 22)
    static let yellowCrosshair: NSCursor = {
        let image = NSImage(size: size, flipped: false) { _ in
            let path = NSBezierPath(ovalIn: NSRect(x: 13, y: 13, width: 18, height: 18))
            path.move(to: NSPoint(x: 4, y: 22)); path.line(to: NSPoint(x: 40, y: 22))
            path.move(to: NSPoint(x: 22, y: 4)); path.line(to: NSPoint(x: 22, y: 40))
            path.lineCapStyle = .square
            path.lineJoinStyle = .round
            NSColor.black.withAlphaComponent(0.95).setStroke()
            path.lineWidth = 4.5; path.stroke()
            color.setStroke()
            path.lineWidth = 2; path.stroke()
            return true
        }
        image.isTemplate = false
        return NSCursor(image: image, hotSpot: hotSpot)
    }()
}
