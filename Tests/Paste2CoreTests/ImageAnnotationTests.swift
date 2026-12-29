import AppKit
import Testing
@testable import Paste2Core

@Suite("Image annotations")
struct ImageAnnotationTests {
    @Test func defaultStrokeIsFourteenPixelsAndMosaicStaysInRange() {
        #expect(ImageAnnotation.defaultLineWidth == 14)
        #expect(ImageAnnotation.minimumLineWidth == 2 && ImageAnnotation.maximumLineWidth == 16)
        let mark = ImageAnnotation(tool: .rectangle, points: [.zero, CGPoint(x: 12, y: 12)])
        #expect(mark.lineWidth == 14)
        #expect(ImageAnnotationRenderer.redactionBlockSize(14) == 28)
        #expect(ImageAnnotationRenderer.redactionBlockSize(2) == 8)
        #expect(ImageAnnotationRenderer.redactionBlockSize(16) == 32)
    }

    @Test func exportKeepsResolutionOrientationAndTransparency() throws {
        let original = try fixture()
        let exported = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: original, annotations: []))
        #expect(exported.width == 320 && exported.height == 180)
        for point in [(0, 0), (30, 20), (285, 30), (30, 145), (280, 145)] {
            let before = try pixel(original, x: point.0, y: point.1)
            let after = try pixel(exported, x: point.0, y: point.1)
            #expect(abs(before.redComponent - after.redComponent) < 0.01)
            #expect(abs(before.blueComponent - after.blueComponent) < 0.01)
            #expect(abs(before.alphaComponent - after.alphaComponent) < 0.01)
        }
    }

    @Test func strokesUseTopLeftPixelsAndLeaveTheOriginalUntouched() throws {
        let original = try fixture()
        let line = ImageAnnotation(tool: .line, points: [CGPoint(x: 30, y: 45), CGPoint(x: 110, y: 45)], color: .red, lineWidth: 6)
        let result = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: original, annotations: [line]))
        let stroke = try pixel(result, x: 60, y: 45)
        #expect(stroke.redComponent > 0.9 && stroke.greenComponent < 0.3)
        let untouched = try pixel(original, x: 60, y: 45)
        #expect(untouched.greenComponent > 0.9)
        let lower = try pixel(result, x: 60, y: 135)
        #expect(lower.greenComponent > 0.9)
    }

    @Test func reversedShapesHaveOutlinesAndTransparentInteriors() throws {
        let original = try fixture()
        let rectangle = ImageAnnotation(tool: .rectangle, points: [CGPoint(x: 140, y: 110), CGPoint(x: 60, y: 50)], color: .blue, lineWidth: 4)
        let circle = ImageAnnotation(tool: .ellipse, points: [CGPoint(x: 280, y: 130), CGPoint(x: 180, y: 30)], color: .red, lineWidth: 4)
        let result = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: original, annotations: [rectangle, circle]))
        #expect(try pixel(result, x: 60, y: 80).blueComponent > 0.9)
        #expect(try pixel(result, x: 100, y: 80).redComponent > 0.9)
        #expect(try pixel(result, x: 230, y: 30).greenComponent < 0.3)
        #expect(try pixel(result, x: 230, y: 80).greenComponent > 0.9)
    }

    @Test func freehandArrowAndTextAreFlattenedIntoPNG() throws {
        let original = try fixture()
        let marks = [
            ImageAnnotation(tool: .pen, points: [CGPoint(x: 20, y: 60), CGPoint(x: 50, y: 65), CGPoint(x: 80, y: 50)], color: .blue),
            ImageAnnotation(tool: .arrow, points: [CGPoint(x: 100, y: 140), CGPoint(x: 190, y: 140)], color: .red),
            ImageAnnotation(tool: .text, points: [CGPoint(x: 150, y: 45)], color: .black, text: "标注 Test", fontSize: 24)
        ]
        let result = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: original, annotations: marks))
        #expect(try pixel(result, x: 50, y: 65).blueComponent > 0.9)
        #expect(try pixel(result, x: 140, y: 140).greenComponent < 0.3)
        #expect(try pixel(result, x: 177, y: 132).greenComponent < 0.5)
        var textPixels = 0
        let bitmap = NSBitmapImageRep(cgImage: result)
        for y in 45..<75 {
            for x in 150..<260 where bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!.redComponent < 0.3 { textPixels += 1 }
        }
        #expect(textPixels > 30)
    }

    @Test func mosaicAndSolidCoverTheUnderlyingImage() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // CGContext 原点在左下，colorAt 和标注原点在左上。上半红、下半蓝。
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 20, width: 40, height: 20))
        let image = try #require(context.makeImage())
        let line = ImageAnnotation(tool: .line, points: [CGPoint(x: 0, y: 10), CGPoint(x: 40, y: 10)], color: .green, lineWidth: 8)
        let mosaic = ImageAnnotation(tool: .mosaic, points: [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 40)], lineWidth: 10)
        let result = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: image, annotations: [line, mosaic]))
        let top = try pixel(result, x: 6, y: 6)
        let topSameBlock = try pixel(result, x: 30, y: 14)
        #expect(top.redComponent > 0.9 && top.blueComponent < 0.2)
        #expect(abs(top.redComponent - topSameBlock.redComponent) < 0.01)
        #expect(top.greenComponent < 0.2)
        let bottom = try pixel(result, x: 6, y: 30)
        #expect(bottom.blueComponent > 0.9 && bottom.redComponent < 0.2 && bottom.greenComponent < 0.2)

        let solid = ImageAnnotation(tool: .solid, points: [CGPoint(x: 4, y: 4), CGPoint(x: 16, y: 16)], color: .black)
        let covered = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: image, annotations: [solid]))
        let ink = try pixel(covered, x: 10, y: 10)
        let kept = try pixel(covered, x: 30, y: 6)
        #expect(ink.redComponent < 0.15 && ink.greenComponent < 0.15 && ink.blueComponent < 0.15)
        #expect(kept.redComponent > 0.9)
    }

    @Test func invalidImageIsRejected() {
        #expect(throws: AnnotationError.self) { try ImageAnnotationRenderer.image(from: Data("not an image".utf8)) }
    }

    @Test func cropUsesTheSameTopLeftPixelsAsAnnotations() throws {
        let base = try fixture()
        let plain = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: base, annotations: []))
        let crop = CGRect(x: 20, y: 30, width: 80, height: 40)
        let cropped = try ImageEditorGeometry.crop(plain, to: crop)
        #expect(cropped.width == 80 && cropped.height == 40)
        let source = try pixel(plain, x: 20, y: 30)
        let origin = try pixel(cropped, x: 0, y: 0)
        #expect(abs(source.redComponent - origin.redComponent) < 0.01)
        #expect(abs(source.greenComponent - origin.greenComponent) < 0.01)
        #expect(abs(source.blueComponent - origin.blueComponent) < 0.01)

        let line = ImageAnnotation(tool: .line, points: [CGPoint(x: 30, y: 45), CGPoint(x: 110, y: 45)], color: .red, lineWidth: 6)
        let painted = try ImageAnnotationRenderer.image(from: ImageAnnotationRenderer.png(image: base, annotations: [line]))
        let marked = try ImageEditorGeometry.crop(painted, to: crop)
        let stroke = try pixel(marked, x: 40, y: 15)
        #expect(stroke.redComponent > 0.9 && stroke.greenComponent < 0.3)
        #expect(throws: AnnotationError.self) {
            try ImageEditorGeometry.crop(plain, to: CGRect(x: 500, y: 500, width: 10, height: 10))
        }
    }

    @Test func cropDropsOutsideMarksAndKeepsCrossingOnes() {
        let crop = CGRect(x: 10, y: 10, width: 40, height: 40)
        let inside = ImageAnnotation(tool: .line, points: [CGPoint(x: 12, y: 16), CGPoint(x: 28, y: 18)])
        let crossing = ImageAnnotation(tool: .rectangle, points: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 30)])
        let outside = ImageAnnotation(tool: .ellipse, points: [CGPoint(x: 80, y: 80), CGPoint(x: 120, y: 110)])
        let hidden = ImageAnnotation(tool: .text, points: [CGPoint(x: 90, y: 12)], text: "外", fontSize: 18)
        let visible = ImageAnnotation(tool: .text, points: [CGPoint(x: 14, y: 20)], text: "内", fontSize: 18)
        let kept = ImageEditorGeometry.annotations([inside, crossing, outside, hidden, visible], croppedTo: crop)
        #expect(kept.count == 3)
        #expect(kept[0].points == [CGPoint(x: 2, y: 6), CGPoint(x: 18, y: 8)])
        #expect(kept[1].points == [CGPoint(x: -10, y: -10), CGPoint(x: 20, y: 20)])
        #expect(kept[2].text == "内")
        #expect(kept[2].points == [CGPoint(x: 4, y: 10)])
    }

    @Test func hitTestingPrefersTheTopMarkAndIgnoresDistantStrokes() {
        let back = ImageAnnotation(tool: .rectangle, points: [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 40)])
        let front = ImageAnnotation(tool: .rectangle, points: [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 60)])
        let pen = ImageAnnotation(tool: .pen, points: [CGPoint(x: 0, y: 80), CGPoint(x: 30, y: 80), CGPoint(x: 30, y: 100)], lineWidth: 4)
        let marks = [back, front, pen]
        #expect(ImageEditorGeometry.hitIndex(in: marks, at: CGPoint(x: 30, y: 30), tolerance: 2) == 1)
        #expect(ImageEditorGeometry.hitIndex(in: marks, at: CGPoint(x: 5, y: 5), tolerance: 2) == 0)
        #expect(ImageEditorGeometry.hitIndex(in: marks, at: CGPoint(x: 30, y: 90), tolerance: 2) == 2)
        #expect(ImageEditorGeometry.hitIndex(in: marks, at: CGPoint(x: 10, y: 94), tolerance: 2) == nil)
        let box = marks[0]
        #expect(ImageEditorGeometry.handle(of: box, near: CGPoint(x: 40, y: 40), tolerance: 4) == .bottomRight)
        #expect(ImageEditorGeometry.handle(of: box, near: CGPoint(x: 20, y: 20), tolerance: 4) == nil)
    }

    @Test func movingClampsToTheImageAndShiftResizeSnaps() {
        let line = ImageAnnotation(tool: .line, points: [CGPoint(x: 0, y: 10), CGPoint(x: 20, y: 10)])
        let moved = ImageEditorGeometry.moved(line, by: CGPoint(x: -15, y: 5), within: CGSize(width: 100, height: 50))
        #expect(moved.points == [CGPoint(x: 0, y: 15), CGPoint(x: 20, y: 15)])
        let snapped = ImageEditorGeometry.resized(line, handle: .end, to: CGPoint(x: 40, y: 16),
                                                  within: CGSize(width: 100, height: 100), constrain: true)
        #expect(abs(snapped.points[1].y - 10) < 0.01)
        #expect(snapped.points[1].x > 30)
        let corner = ImageEditorGeometry.resized(CGRect(x: 10, y: 20, width: 40, height: 30), handle: .bottomRight,
                                                 to: CGPoint(x: 80, y: 70), constrain: false, within: CGSize(width: 200, height: 200))
        #expect(abs(corner.minX - 10) < 0.01 && abs(corner.minY - 20) < 0.01)
        #expect(abs(corner.maxX - 80) < 0.01 && abs(corner.maxY - 70) < 0.01)
        let square = ImageEditorGeometry.resized(CGRect(x: 10, y: 20, width: 30, height: 10), handle: .bottomRight,
                                                 to: CGPoint(x: 80, y: 40), constrain: true, within: CGSize(width: 200, height: 200))
        #expect(abs(square.width - square.height) < 0.01)
        #expect(square.minX == 10 && square.minY == 20)
        let dragged = ImageEditorGeometry.dragRect(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 20),
                                                   constrain: true, within: CGSize(width: 100, height: 100))
        #expect(abs(dragged.width - dragged.height) < 0.01)
    }

    private func fixture() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 10, y: 10, width: 300, height: 160))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 15, y: 155, width: 30, height: 10))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 270, y: 15, width: 30, height: 10))
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> NSColor {
        try #require(NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }
}
