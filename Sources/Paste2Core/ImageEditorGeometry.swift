import CoreGraphics
import CoreText
import Foundation

/// 选中标注或裁剪框上的控制点。直线和箭头只有两端，其余形状和裁剪框是八个点。
public enum AnnotationHandle: Equatable, Sendable {
    case start, end
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

/// 裁剪、命中和几何变换。坐标与标注一致：原点在图片左上，单位是原图像素。
public enum ImageEditorGeometry {
    /// `CGImage.cropping(to:)` 与截图选区一样使用左上原点。返回的矩形已取整并限制在图内。
    public static func normalizedCrop(_ rect: CGRect, in imageSize: CGSize) -> CGRect? {
        guard imageSize.width >= 1, imageSize.height >= 1 else { return nil }
        let bounds = CGRect(origin: .zero, size: imageSize)
        let rect = rect.standardized.intersection(bounds)
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return nil }
        let integral = CGRect(x: floor(rect.minX), y: floor(rect.minY),
                              width: ceil(rect.maxX) - floor(rect.minX),
                              height: ceil(rect.maxY) - floor(rect.minY)).intersection(bounds)
        guard !integral.isNull, integral.width >= 1, integral.height >= 1 else { return nil }
        return integral
    }

    public static func crop(_ image: CGImage, to topLeftRect: CGRect) throws -> CGImage {
        guard let rect = normalizedCrop(topLeftRect, in: CGSize(width: image.width, height: image.height)),
              let cropped = image.cropping(to: rect), cropped.width >= 1, cropped.height >= 1 else {
            throw AnnotationError.invalidImage
        }
        return cropped
    }

    /// 把标注平移到裁剪后的坐标系。完全落在区域外的标注会去掉；跨过边界的保留，导出时再裁切。
    public static func annotations(_ annotations: [ImageAnnotation], croppedTo rect: CGRect) -> [ImageAnnotation] {
        let rect = rect.standardized
        return annotations.compactMap { annotation in
            if annotation.tool == .text {
                guard let anchor = annotation.points.first, contains(anchor, in: rect) else { return nil }
            } else {
                let pad = annotation.lineWidth / 2
                let box = annotation.bounds.insetBy(dx: -pad, dy: -pad)
                guard intersects(box, rect) else { return nil }
            }
            var copy = annotation
            copy.points = annotation.points.map { CGPoint(x: $0.x - rect.minX, y: $0.y - rect.minY) }
            return copy
        }
    }

    public static func hitIndex(in annotations: [ImageAnnotation], at point: CGPoint, tolerance: CGFloat) -> Int? {
        for index in annotations.indices.reversed() where annotations[index].hit(point, tolerance: tolerance) {
            return index
        }
        return nil
    }

    public static func handle(of annotation: ImageAnnotation, near point: CGPoint, tolerance: CGFloat) -> AnnotationHandle? {
        let candidates: [(AnnotationHandle, CGPoint)]
        switch annotation.tool {
        case .line, .arrow:
            guard let start = annotation.points.first, let end = annotation.points.last, annotation.points.count >= 2 else { return nil }
            candidates = [(.start, start), (.end, end)]
        default:
            candidates = handles(of: annotation.bounds)
        }
        return firstHandle(in: candidates, near: point, tolerance: tolerance)
    }

    public static func handle(of rect: CGRect, near point: CGPoint, tolerance: CGFloat) -> AnnotationHandle? {
        firstHandle(in: handles(of: rect), near: point, tolerance: tolerance)
    }

    public static func handles(of rect: CGRect) -> [(AnnotationHandle, CGPoint)] {
        guard rect.width > 0 || rect.height > 0 else { return [] }
        return [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY))
        ]
    }

    /// 整体平移，并让标注外框留在图内。外框比图片还大时，只允许它继续盖住图片。
    public static func moved(_ annotation: ImageAnnotation, by delta: CGPoint, within size: CGSize) -> ImageAnnotation {
        guard annotation.points.isEmpty == false else { return annotation }
        let box = annotation.bounds
        let dx = clampedTranslation(delta.x, minEdge: box.minX, maxEdge: box.maxX, limit: size.width)
        let dy = clampedTranslation(delta.y, minEdge: box.minY, maxEdge: box.maxY, limit: size.height)
        guard dx != 0 || dy != 0 else { return annotation }
        var copy = annotation
        copy.points = annotation.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    public static func resized(_ annotation: ImageAnnotation, handle: AnnotationHandle, to point: CGPoint,
                               within size: CGSize, constrain: Bool) -> ImageAnnotation {
        switch annotation.tool {
        case .line, .arrow:
            return resizedLine(annotation, handle: handle, to: point, within: size, constrain: constrain)
        case .rectangle, .ellipse, .mosaic, .solid:
            let box = resized(annotation.bounds, handle: handle, to: point, constrain: constrain, within: size)
            var copy = annotation
            copy.points = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY)]
            return copy
        case .pen:
            let old = annotation.bounds
            let box = resized(old, handle: handle, to: point, constrain: constrain, within: size)
            var copy = annotation
            copy.points = scaled(annotation.points, from: old, to: box)
            return copy
        case .text:
            let old = annotation.bounds
            let box = resized(old, handle: handle, to: point, constrain: constrain, within: size)
            var copy = annotation
            if old.height >= 1 {
                copy.fontSize = min(256, max(8, (annotation.fontSize * box.height / old.height).rounded()))
            }
            copy.points = [CGPoint(x: box.minX, y: box.minY)]
            return copy
        }
    }

    public static func dragRect(from start: CGPoint, to end: CGPoint, constrain: Bool, within size: CGSize) -> CGRect {
        let limit = CGRect(origin: .zero, size: size)
        let start = clamped(start, to: limit)
        var end = clamped(end, to: limit)
        if constrain {
            let dx = end.x - start.x, dy = end.y - start.y
            let side = min(abs(dx), abs(dy))
            end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            end = clamped(end, to: limit)
            let dx2 = end.x - start.x, dy2 = end.y - start.y
            let side2 = min(abs(dx2), abs(dy2))
            end = CGPoint(x: start.x + (dx2 < 0 ? -side2 : side2), y: start.y + (dy2 < 0 ? -side2 : side2))
        }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        let cropped = rect.intersection(limit)
        return cropped.isNull ? .zero : cropped
    }

    public static func moved(_ rect: CGRect, by delta: CGPoint, within size: CGSize) -> CGRect {
        let rect = rect.standardized
        let width = min(rect.width, size.width)
        let height = min(rect.height, size.height)
        let x = min(max(0, rect.minX + delta.x), max(0, size.width - width))
        let y = min(max(0, rect.minY + delta.y), max(0, size.height - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    public static func resized(_ bounds: CGRect, handle: AnnotationHandle, to point: CGPoint,
                               constrain: Bool, within size: CGSize) -> CGRect {
        let limit = CGRect(origin: .zero, size: size)
        let point = clamped(point, to: limit)
        var minX = bounds.minX, minY = bounds.minY, maxX = bounds.maxX, maxY = bounds.maxY
        // 每个角点要同时改两个边。Swift 的 switch 只进入第一个匹配，不能把角点再写进后面的边。
        switch handle {
        case .left: minX = point.x
        case .right: maxX = point.x
        case .top: minY = point.y
        case .bottom: maxY = point.y
        case .topLeft: minX = point.x; minY = point.y
        case .topRight: maxX = point.x; minY = point.y
        case .bottomLeft: minX = point.x; maxY = point.y
        case .bottomRight: maxX = point.x; maxY = point.y
        case .start, .end: return bounds
        }
        if constrain, isCorner(handle) {
            let anchor = oppositeCorner(handle, of: bounds)
            let moving = squarePoint(from: anchor, to: point, within: limit)
            minX = min(anchor.x, moving.x); maxX = max(anchor.x, moving.x)
            minY = min(anchor.y, moving.y); maxY = max(anchor.y, moving.y)
        }
        var rect = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
        rect = expandedToMinimum(rect, minimum: 4, handle: handle, within: limit)
        let cropped = rect.intersection(limit)
        guard !cropped.isNull, cropped.width >= 1, cropped.height >= 1 else { return bounds }
        return cropped
    }

    private static func resizedLine(_ annotation: ImageAnnotation, handle: AnnotationHandle, to point: CGPoint,
                                    within size: CGSize, constrain: Bool) -> ImageAnnotation {
        guard annotation.points.count >= 2, handle == .start || handle == .end else { return annotation }
        let limit = CGRect(origin: .zero, size: size)
        let movingStart = handle == .start
        let anchor = movingStart ? annotation.points[annotation.points.count - 1] : annotation.points[0]
        var target = clamped(point, to: limit)
        // 与新建直线相同：Shift 把角度吸到 45° 的整数倍，而不是拉成正方形。
        if constrain { target = clamped(angled(from: anchor, to: target), to: limit) }
        var copy = annotation
        copy.points[movingStart ? 0 : annotation.points.count - 1] = target
        return copy
    }

    private static func scaled(_ points: [CGPoint], from old: CGRect, to new: CGRect) -> [CGPoint] {
        points.map { point in
            let x = old.width >= 1 ? new.minX + (point.x - old.minX) / old.width * new.width : new.midX + (point.x - old.midX)
            let y = old.height >= 1 ? new.minY + (point.y - old.minY) / old.height * new.height : new.midY + (point.y - old.midY)
            return CGPoint(x: x, y: y)
        }
    }

    private static func firstHandle(in handles: [(AnnotationHandle, CGPoint)], near point: CGPoint,
                                    tolerance: CGFloat) -> AnnotationHandle? {
        handles.first { hypot($0.1.x - point.x, $0.1.y - point.y) <= tolerance }?.0
    }

    private static func clampedTranslation(_ delta: CGFloat, minEdge: CGFloat, maxEdge: CGFloat, limit: CGFloat) -> CGFloat {
        guard delta.isFinite, limit.isFinite, limit > 0 else { return 0 }
        let low = -minEdge
        let high = limit - maxEdge
        if low <= high { return min(max(delta, low), high) }
        return min(max(delta, high), low)
    }

    private static func clamped(_ point: CGPoint, to limit: CGRect) -> CGPoint {
        CGPoint(x: min(max(limit.minX, point.x), limit.maxX), y: min(max(limit.minY, point.y), limit.maxY))
    }

    private static func isCorner(_ handle: AnnotationHandle) -> Bool {
        switch handle {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
        default: return false
        }
    }

    private static func oppositeCorner(_ handle: AnnotationHandle, of bounds: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: bounds.maxX, y: bounds.maxY)
        case .topRight: return CGPoint(x: bounds.minX, y: bounds.maxY)
        case .bottomLeft: return CGPoint(x: bounds.maxX, y: bounds.minY)
        default: return CGPoint(x: bounds.minX, y: bounds.minY)
        }
    }

    private static func angled(from anchor: CGPoint, to point: CGPoint) -> CGPoint {
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let length = hypot(dx, dy)
        return CGPoint(x: anchor.x + cos(angle) * length, y: anchor.y + sin(angle) * length)
    }

    /// 角点约束为正方形。拖出图片后按剩余空间缩小，避免一边被截断后不再是正方形。
    private static func squarePoint(from anchor: CGPoint, to point: CGPoint, within limit: CGRect) -> CGPoint {
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        let side = max(abs(dx), abs(dy))
        guard side > 0 else { return anchor }
        var moving = CGPoint(x: anchor.x + (dx < 0 ? -side : side), y: anchor.y + (dy < 0 ? -side : side))
        moving = clamped(moving, to: limit)
        let dx2 = moving.x - anchor.x, dy2 = moving.y - anchor.y
        let side2 = min(abs(dx2), abs(dy2))
        return CGPoint(x: anchor.x + (dx2 < 0 ? -side2 : side2), y: anchor.y + (dy2 < 0 ? -side2 : side2))
    }

    private static func expandedToMinimum(_ rect: CGRect, minimum: CGFloat, handle: AnnotationHandle, within limit: CGRect) -> CGRect {
        var rect = rect
        if rect.width < minimum {
            if handle == .left || handle == .topLeft || handle == .bottomLeft {
                rect.origin.x = rect.maxX - minimum
            }
            rect.size.width = minimum
        }
        if rect.height < minimum {
            if handle == .top || handle == .topLeft || handle == .topRight {
                rect.origin.y = rect.maxY - minimum
            }
            rect.size.height = minimum
        }
        return rect.intersection(limit)
    }

    private static func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }

    private static func intersects(_ a: CGRect, _ b: CGRect) -> Bool {
        a.maxX >= b.minX && b.maxX >= a.minX && a.maxY >= b.minY && b.maxY >= a.minY && a.width >= 0 && b.width >= 0
    }
}

extension ImageAnnotation {
    /// 不含线宽的外框。文字外框按实际排版测量，和导出时的绘制位置一致。
    public var bounds: CGRect {
        guard let first = points.first else { return .zero }
        switch tool {
        case .text:
            return Self.textBounds(text: text, fontSize: fontSize, origin: first)
        case .pen:
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        default:
            let last = points.last ?? first
            return CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                          width: abs(last.x - first.x), height: abs(last.y - first.y))
        }
    }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let pad = max(0, lineWidth / 2) + max(0, tolerance)
        switch tool {
        case .pen:
            return pointsHit(point, pad: pad)
        case .line, .arrow:
            guard pointsHit(point, pad: pad) == false else { return true }
            guard tool == .arrow, let start = points.first, let end = points.last else { return false }
            let length = hypot(end.x - start.x, end.y - start.y)
            let head = min(max(12, lineWidth * 3), length * 0.45)
            return hypot(end.x - point.x, end.y - point.y) <= max(pad, head)
        case .rectangle:
            return contains(point, in: bounds.insetBy(dx: -pad, dy: -pad))
        case .mosaic, .solid:
            return contains(point, in: bounds.insetBy(dx: -tolerance, dy: -tolerance))
        case .ellipse:
            let box = bounds
            let rx = box.width / 2 + pad, ry = box.height / 2 + pad
            guard rx > 0, ry > 0 else { return false }
            let dx = point.x - box.midX, dy = point.y - box.midY
            return (dx * dx) / (rx * rx) + (dy * dy) / (ry * ry) <= 1
        case .text:
            return contains(point, in: bounds.insetBy(dx: -tolerance, dy: -tolerance))
        }
    }

    private func pointsHit(_ point: CGPoint, pad: CGFloat) -> Bool {
        guard let first = points.first else { return false }
        if points.count == 1 { return hypot(first.x - point.x, first.y - point.y) <= pad }
        for index in 1..<points.count where distance(point, points[index - 1], points[index]) <= pad { return true }
        return false
    }

    private func distance(_ point: CGPoint, _ start: CGPoint, _ end: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        if lengthSquared <= 0.000_001 { return hypot(point.x - start.x, point.y - start.y) }
        let t = min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared))
        return hypot(point.x - (start.x + t * dx), point.y - (start.y + t * dy))
    }

    private func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }

    private static func textBounds(text: String, fontSize: CGFloat, origin: CGPoint) -> CGRect {
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)!
        let lines = text.isEmpty ? [""] : text.components(separatedBy: "\n")
        let lineHeight = max(1, CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        let width = lines.reduce(CGFloat(0)) { partial, line in
            let measured = CGFloat(CTLineGetTypographicBounds(
                CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), nil, nil, nil))
            return max(partial, measured)
        }
        return CGRect(x: origin.x, y: origin.y, width: max(width, 1), height: lineHeight * CGFloat(lines.count))
    }
}
