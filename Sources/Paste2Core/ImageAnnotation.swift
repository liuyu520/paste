import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

public enum AnnotationTool: String, CaseIterable, Sendable {
    case pen, line, arrow, ellipse, rectangle, mosaic, solid, text

    /// 纯色遮挡和马赛克共用工具栏上的「遮挡」，避免多占一个按钮。
    public static var toolbarTools: [AnnotationTool] { allCases.filter { $0 != .solid } }

    public var label: String {
        switch self {
        case .pen: return "画笔"
        case .line: return "直线"
        case .arrow: return "箭头"
        case .ellipse: return "圆圈"
        case .rectangle: return "矩形"
        case .mosaic: return "遮挡"
        case .solid: return "纯色"
        case .text: return "文字"
        }
    }

    public var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .ellipse: return "circle"
        case .rectangle: return "rectangle"
        case .mosaic: return "square.grid.3x3.fill"
        case .solid: return "square.fill"
        case .text: return "textformat"
        }
    }

    /// 工具栏高亮用。纯色仍然算在「遮挡」上。
    public var toolbarTool: AnnotationTool { self == .solid ? .mosaic : self }

    public var isRedaction: Bool { self == .mosaic || self == .solid }

    public var usesClosedBounds: Bool {
        switch self {
        case .rectangle, .ellipse, .mosaic, .solid: return true
        default: return false
        }
    }
}

public enum AnnotationColor: String, CaseIterable, Sendable {
    case red, orange, green, blue, white, black

    public var label: String {
        switch self {
        case .red: return "红色"
        case .orange: return "橙色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .white: return "白色"
        case .black: return "黑色"
        }
    }

    public var cgColor: CGColor {
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch self {
        case .red: rgb = (0.95, 0.18, 0.22)
        case .orange: rgb = (1, 0.62, 0.08)
        case .green: rgb = (0.08, 0.67, 0.36)
        case .blue: rgb = (0.15, 0.43, 0.98)
        case .white: rgb = (1, 1, 1)
        case .black: rgb = (0.08, 0.08, 0.10)
        }
        return CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }
}

/// Points and widths use original image pixels, with the origin at the top left.
public struct ImageAnnotation: Equatable, Sendable {
    /// 画笔、直线、箭头、圆圈、矩形和遮挡共用这一套粗细。滑杆仍是 2...16，14 留有一档加粗空间。
    public static let minimumLineWidth: CGFloat = 2
    public static let maximumLineWidth: CGFloat = 16
    public static let lineWidthStep: CGFloat = 2
    public static let defaultLineWidth: CGFloat = 14

    public var tool: AnnotationTool
    public var points: [CGPoint]
    public var color: AnnotationColor
    public var lineWidth: CGFloat
    public var text: String
    public var fontSize: CGFloat

    public init(tool: AnnotationTool, points: [CGPoint], color: AnnotationColor = .red,
                lineWidth: CGFloat = ImageAnnotation.defaultLineWidth, text: String = "", fontSize: CGFloat = 32) {
        self.tool = tool; self.points = points; self.color = color
        self.lineWidth = lineWidth; self.text = text; self.fontSize = fontSize
    }
}

public enum ImageAnnotationRenderer {
    public static func image(from data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 32_768, height <= 32_768,
              width * height <= 64_000_000 else { throw AnnotationError.invalidImage }
        // Normalize image orientation, retaining the full pixel resolution (including Retina screenshots).
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ] as CFDictionary) else { throw AnnotationError.invalidImage }
        return image
    }

    public static func png(image: CGImage, annotations: [ImageAnnotation]) throws -> Data {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw AnnotationError.exportFailed
        }
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        draw(image: image, annotations: annotations, in: context)
        let data = NSMutableData()
        guard let result = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw AnnotationError.exportFailed
        }
        CGImageDestinationAddImage(destination, result, nil)
        guard CGImageDestinationFinalize(destination) else { throw AnnotationError.exportFailed }
        return data as Data
    }

    /// Both the editor canvas and PNG export use this renderer in top-left image coordinates.
    public static func draw(image: CGImage, annotations: [ImageAnnotation], in context: CGContext) {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.saveGState()
        context.clip(to: rect)
        context.saveGState()
        context.translateBy(x: 0, y: rect.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
        for annotation in annotations { draw(annotation, image: image, in: context) }
        context.restoreGState()
    }

    /// 马赛克颗粒。粗细 2...16 对应大约 8...32 原图像素，保证小字会被盖住。
    public static func redactionBlockSize(_ lineWidth: CGFloat) -> CGFloat {
        max(8, (lineWidth * 2).rounded())
    }

    private static func draw(_ annotation: ImageAnnotation, image: CGImage, in context: CGContext) {
        guard let start = annotation.points.first, let end = annotation.points.last else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(annotation.color.cgColor)
        context.setFillColor(annotation.color.cgColor)
        context.setLineWidth(annotation.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
        switch annotation.tool {
        case .pen:
            if annotation.points.count == 1 {
                let radius = annotation.lineWidth / 2
                context.fillEllipse(in: CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2))
            } else {
                context.addLines(between: annotation.points)
                context.strokePath()
            }
        case .line, .arrow:
            context.move(to: start); context.addLine(to: end); context.strokePath()
            let length = hypot(end.x - start.x, end.y - start.y)
            if annotation.tool == .arrow, length > 0 {
                let size = min(max(12, annotation.lineWidth * 3), length * 0.45)
                let dx = (end.x - start.x) / length, dy = (end.y - start.y) / length
                context.move(to: CGPoint(x: end.x - dx * size - dy * size * 0.55, y: end.y - dy * size + dx * size * 0.55))
                context.addLine(to: end)
                context.addLine(to: CGPoint(x: end.x - dx * size + dy * size * 0.55, y: end.y - dy * size - dx * size * 0.55))
                context.strokePath()
            }
        case .ellipse: context.strokeEllipse(in: bounds)
        case .rectangle: context.stroke(bounds)
        case .mosaic: drawMosaic(bounds, block: redactionBlockSize(annotation.lineWidth), image: image, in: context)
        case .solid: context.fill(bounds)
        case .text:
            let font = CTFontCreateUIFontForLanguage(.system, annotation.fontSize, nil)!
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): annotation.color.cgColor
            ]
            let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
            for (index, text) in annotation.text.components(separatedBy: "\n").enumerated() {
                context.saveGState()
                context.translateBy(x: start.x, y: start.y + CTFontGetAscent(font) + CGFloat(index) * lineHeight)
                context.scaleBy(x: 1, y: -1)
                context.textMatrix = .identity
                context.textPosition = .zero
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
                context.restoreGState()
            }
        }
    }

    /// 按原图分块取样后再铺满。盖住更早的标注，但不把那些笔画混进马赛克里。
    private static func drawMosaic(_ bounds: CGRect, block: CGFloat, image: CGImage, in context: CGContext) {
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let shape = bounds.standardized.intersection(imageBounds)
        guard !shape.isNull, shape.width >= 1, shape.height >= 1 else { return }
        let pixelRect = CGRect(x: floor(shape.minX), y: floor(shape.minY),
                               width: ceil(shape.maxX) - floor(shape.minX),
                               height: ceil(shape.maxY) - floor(shape.minY)).intersection(imageBounds)
        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1,
              let region = image.cropping(to: pixelRect) else { return }
        let width = Int(pixelRect.width), height = Int(pixelRect.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let buffer = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // 先把区域画正，但位图内存第 0 行仍是底部，读取时再翻回标注的左上原点。
        buffer.translateBy(x: 0, y: CGFloat(height))
        buffer.scaleBy(x: 1, y: -1)
        buffer.interpolationQuality = .none
        buffer.draw(region, in: CGRect(x: 0, y: 0, width: width, height: height))

        let block = max(1, Int(block.rounded()))
        var y = 0
        while y < height {
            let rowHeight = min(block, height - y)
            let sampleY = height - 1 - min(height - 1, y + rowHeight / 2)
            var x = 0
            while x < width {
                let colWidth = min(block, width - x)
                let sampleX = min(width - 1, x + colWidth / 2)
                let offset = (sampleY * width + sampleX) * 4
                context.setFillColor(CGColor(srgbRed: CGFloat(pixels[offset]) / 255,
                                             green: CGFloat(pixels[offset + 1]) / 255,
                                             blue: CGFloat(pixels[offset + 2]) / 255,
                                             alpha: CGFloat(pixels[offset + 3]) / 255))
                let tile = CGRect(x: pixelRect.minX + CGFloat(x), y: pixelRect.minY + CGFloat(y),
                                  width: CGFloat(colWidth), height: CGFloat(rowHeight)).intersection(shape)
                if !tile.isNull, tile.width > 0, tile.height > 0 { context.fill(tile) }
                x += block
            }
            y += block
        }
    }
}

public enum AnnotationError: LocalizedError {
    case invalidImage, exportFailed, tooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidImage: return "无法编辑这张图片，图片格式无效或尺寸过大。"
        case .exportFailed: return "无法生成标注图片，请重试。"
        case .tooLarge: return "图片超过 20 MB，请缩小截图区域后重试。"
        }
    }
}
