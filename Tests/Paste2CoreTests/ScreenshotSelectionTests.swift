import CoreGraphics
import Foundation
import Testing
@testable import Paste2Core

@Suite("Screenshot selection coordinates")
struct ScreenshotSelectionTests {
    private let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func mainScreenCoordinatesFlipWithoutRetinaScaling() {
        let selected = CGRect(x: 100, y: 200, width: 300, height: 150)
        let capture = ScreenshotGeometry.quartzRect(from: selected, primaryScreen: primary)
        #expect(capture == CGRect(x: 100, y: 550, width: 300, height: 150))
        #expect(ScreenshotSelection.region(capture).captureArguments == ["-R100,550,300,150"])
        #expect(ScreenshotGeometry.cocoaRect(from: capture, primaryScreen: primary) == selected)
    }

    @Test func displaysLeftAboveAndBelowUseThePrimaryOrigin() {
        for (input, expected) in [
            (CGRect(x: -1800, y: 100, width: 400, height: 300), CGRect(x: -1800, y: 500, width: 400, height: 300)),
            (CGRect(x: 50, y: 1100, width: 200, height: 100), CGRect(x: 50, y: -300, width: 200, height: 100)),
            (CGRect(x: 50, y: -600, width: 200, height: 100), CGRect(x: 50, y: 1400, width: 200, height: 100))
        ] {
            #expect(ScreenshotGeometry.quartzRect(from: input, primaryScreen: primary) == expected)
            #expect(ScreenshotGeometry.cocoaRect(from: expected, primaryScreen: primary) == input)
        }
    }

    @Test func draggingInReverseAndPastTheScreenEdgesIsBounded() {
        #expect(ScreenshotGeometry.region(from: CGPoint(x: 800, y: 700), to: CGPoint(x: 100, y: 120), in: primary)
                == CGRect(x: 100, y: 120, width: 700, height: 580))
        #expect(ScreenshotGeometry.region(from: CGPoint(x: 200, y: 300), to: CGPoint(x: -100, y: -100), in: primary)
                == CGRect(x: 0, y: 0, width: 200, height: 300))
        #expect(ScreenshotGeometry.region(from: CGPoint(x: 200, y: 300), to: CGPoint(x: -100, y: -100), in: primary, square: true)
                == CGRect(x: 0, y: 100, width: 200, height: 200))
    }

    @Test func clickWithoutARegionDoesNotCapture() {
        let point = CGPoint(x: 100, y: 200)
        #expect(ScreenshotGeometry.region(from: point, to: point, in: primary) == nil)
        #expect(ScreenshotGeometry.region(from: point, to: CGPoint(x: 100.5, y: 201), in: primary) == nil)
    }

    @Test func captureArgumentsPreserveWindowIDsAndRoundOutward() {
        #expect(ScreenshotSelection.window(917).captureArguments == ["-l917"])
        let rect = CGRect(x: -80.8, y: 90.2, width: 50.2, height: 60.4)
        #expect(ScreenshotSelection.region(rect).captureArguments == ["-R-81,90,51,61"])
    }

    @Test func pixelRectKeepsRetinaScaleAndSecondaryDisplayOrigin() {
        let primary = CGSize(width: 2880, height: 1800)
        #expect(ScreenshotGeometry.pixelRect(from: CGRect(x: 100, y: 550, width: 300, height: 150),
                                             display: CGRect(x: 0, y: 0, width: 1440, height: 900), pixels: primary)
                == CGRect(x: 200, y: 1100, width: 600, height: 300))
        let secondary = CGRect(x: -1800, y: 500, width: 400, height: 300)
        #expect(ScreenshotGeometry.pixelRect(from: CGRect(x: -1700, y: 560, width: 40, height: 20),
                                             display: CGRect(x: -1800, y: 500, width: 1440, height: 900),
                                             pixels: CGSize(width: 2880, height: 1800))
                == CGRect(x: 200, y: 120, width: 80, height: 40))
        #expect(ScreenshotGeometry.pixelRect(from: secondary, display: .zero, pixels: primary).isNull)
    }

    @Test func windowCaptureIncludesDialogsPopupsAndMenusButNotTheDockOrAnotherDocument() {
        let document = ScreenshotWindowSnapshot(id: 1, frame: CGRect(x: 100, y: 100, width: 400, height: 300), ownerPID: 10, role: .content)
        let sheet = ScreenshotWindowSnapshot(id: 2, frame: CGRect(x: 180, y: 160, width: 220, height: 120), ownerPID: 10, role: .content)
        let dialog = ScreenshotWindowSnapshot(id: 3, frame: CGRect(x: 450, y: 40, width: 200, height: 120), ownerPID: 10, role: .transient)
        let menu = ScreenshotWindowSnapshot(id: 4, frame: CGRect(x: 620, y: 20, width: 140, height: 100), ownerPID: 11, role: .transient)
        let sibling = ScreenshotWindowSnapshot(id: 5, frame: CGRect(x: 0, y: 250, width: 150, height: 200), ownerPID: 10, role: .content)
        let dock = ScreenshotWindowSnapshot(id: 6, frame: CGRect(x: 400, y: 360, width: 80, height: 40), ownerPID: 1, role: .chrome)
        let elsewhere = ScreenshotWindowSnapshot(id: 7, frame: CGRect(x: 900, y: 100, width: 80, height: 40), ownerPID: 10, role: .transient)
        // 菜单只压住对话框，对话框只压住文档。从前到后：菜单、对话框、sheet、另一份文档、目标文档。
        let windows = [dock, menu, dialog, sheet, sibling, document, elsewhere]
        let bounds = ScreenshotWindows.captureBounds(of: 1, among: windows)
        #expect(bounds == CGRect(x: 100, y: 20, width: 660, height: 380))
        #expect(ScreenshotWindows.captureBounds(of: 5, among: windows) == sibling.frame)
        #expect(ScreenshotWindows.captureBounds(of: 7, among: windows) == elsewhere.frame)
        #expect(ScreenshotWindows.captureBounds(of: 99, among: windows) == nil)
    }

    @Test func windowRolesSeparateChromeFromDialogsMenusAndTooltips() {
        let big = CGRect(x: 0, y: 40, width: 400, height: 300)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.normalWindow)), frame: big) == .content)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.floatingWindow)), frame: big) == .transient)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.modalPanelWindow)), frame: big) == .transient)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.popUpMenuWindow)), frame: big) == .transient)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.helpWindow)), frame: big) == .transient)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.statusWindow)), frame: big) == .transient)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.dockWindow)), frame: big) == .chrome)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.mainMenuWindow)), frame: big) == .chrome)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.screenSaverWindow)), frame: big) == .chrome)
        let statusItem = CGRect(x: 900, y: 0, width: 40, height: 37)
        #expect(ScreenshotWindows.role(layer: Int(CGWindowLevelForKey(.statusWindow)), frame: statusItem) == .chrome)
    }
}
