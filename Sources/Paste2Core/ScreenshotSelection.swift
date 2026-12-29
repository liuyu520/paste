import CoreGraphics
import Foundation

/// Region or window chosen by the selection overlay. Live capture crops a frozen display
/// image; it does not ask `screencapture -l` for the window alone, because that omits dialogs,
/// popups and context menus that are separate windows.
public enum ScreenshotSelection: Equatable, Sendable {
    case region(CGRect)
    case window(UInt32)

    public var captureArguments: [String] {
        switch self {
        case .region(let rect):
            let rect = rect.integral
            return ["-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"]
        case .window(let id): return ["-l\(id)"]
        }
    }
}

public enum ScreenshotWindowRole: Equatable, Sendable {
    /// Ordinary app window. Hit-testing can select it.
    case content
    /// Dialog, sheet-sized panel, popover, context menu, tooltip or other floating UI.
    case transient
    /// Menu bar, Dock, desktop and status items. Never part of a capture.
    case chrome
}

public struct ScreenshotWindowSnapshot: Equatable, Sendable {
    public var id: UInt32
    public var frame: CGRect // Quartz global points, origin at the primary screen's top left.
    public var ownerPID: Int32
    public var role: ScreenshotWindowRole

    public init(id: UInt32, frame: CGRect, ownerPID: Int32, role: ScreenshotWindowRole) {
        self.id = id
        self.frame = frame
        self.ownerPID = ownerPID
        self.role = role
    }
}

public enum ScreenshotWindows {
    /// Classify a window-server window so capture can keep dialogs and menus without the Dock.
    public static func role(layer: Int, frame: CGRect) -> ScreenshotWindowRole {
        let normal = Int(CGWindowLevelForKey(.normalWindow))
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        let menu = Int(CGWindowLevelForKey(.mainMenuWindow))
        let status = Int(CGWindowLevelForKey(.statusWindow))
        let help = Int(CGWindowLevelForKey(.helpWindow))
        if layer < normal || layer == dock || layer == menu || layer > help { return .chrome }
        // Status icons live in the menu bar. A taller status-level panel is a real popup.
        if layer == status, frame.minY <= 1, frame.height <= 48 { return .chrome }
        if layer == normal { return .content }
        return .transient
    }

    /// Bounds to crop for a window, including dialogs, popups and menus that were in front of it.
    /// `frontToBack` is the window-server order. Windows behind the target stay out.
    public static func captureBounds(of id: UInt32, among frontToBack: [ScreenshotWindowSnapshot]) -> CGRect? {
        guard let index = frontToBack.firstIndex(where: { $0.id == id }) else { return nil }
        let target = frontToBack[index]
        var rect = target.frame
        var included: Set<UInt32> = [id]
        var changed = true
        while changed {
            changed = false
            for window in frontToBack[..<index] where !included.contains(window.id) {
                guard window.frame.intersects(rect), shouldAttach(window, to: target, within: rect) else { continue }
                rect = rect.union(window.frame)
                included.insert(window.id)
                changed = true
            }
        }
        return rect
    }

    /// Transient UI of any process rides along. A same-app content window rides along only when it
    /// is a smaller dialog or sheet sitting on the target, not a second overlapping document.
    private static func shouldAttach(_ window: ScreenshotWindowSnapshot, to target: ScreenshotWindowSnapshot,
                                    within rect: CGRect) -> Bool {
        switch window.role {
        case .chrome: return false
        case .transient: return true
        case .content:
            // 只带走比目标小、并且大部分落在目标上的同进程窗口（sheet、独立对话框）。
            // 另一扇差不多大的文档窗口即使叠在上面也不并进去。
            guard target.ownerPID != 0, window.ownerPID == target.ownerPID else { return false }
            let area = window.frame.width * window.frame.height
            let targetArea = target.frame.width * target.frame.height
            guard area > 0, area < targetArea * 0.85 else { return false }
            let overlap = window.frame.intersection(rect)
            if overlap.width * overlap.height / area >= 0.6 { return true }
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            return rect.contains(center)
        }
    }
}

public enum ScreenshotGeometry {
    /// NSScreen uses a bottom-left origin; Quartz and screencapture use the primary screen's top left.
    public static func quartzRect(from rect: CGRect, primaryScreen: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func cocoaRect(from rect: CGRect, primaryScreen: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func region(from start: CGPoint, to end: CGPoint, in screen: CGRect, square: Bool = false) -> CGRect? {
        var end = CGPoint(x: min(max(end.x, screen.minX), screen.maxX), y: min(max(end.y, screen.minY), screen.maxY))
        if square {
            let dx = end.x - start.x, dy = end.y - start.y
            let side = min(abs(dx), abs(dy))
            end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y)).intersection(screen)
        guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { return nil }
        return rect.integral
    }

    /// Map a Quartz point rect into a display image. Both origins are top-left, y grows downward.
    public static func pixelRect(from crop: CGRect, display: CGRect, pixels: CGSize) -> CGRect {
        guard display.width > 0, display.height > 0, pixels.width > 0, pixels.height > 0 else { return .null }
        let scaleX = pixels.width / display.width
        let scaleY = pixels.height / display.height
        let raw = CGRect(x: (crop.minX - display.minX) * scaleX, y: (crop.minY - display.minY) * scaleY,
                         width: crop.width * scaleX, height: crop.height * scaleY)
        let enclosed = CGRect(x: floor(raw.minX), y: floor(raw.minY),
                              width: ceil(raw.maxX) - floor(raw.minX), height: ceil(raw.maxY) - floor(raw.minY))
        return enclosed.intersection(CGRect(origin: .zero, size: pixels))
    }
}
