import AppKit

let destination = URL(fileURLWithPath: "artifacts/AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels), flipped: false) { rect in
            let p = CGFloat(pixels)
            let inset = p * 0.055
            let background = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: p * 0.20, yRadius: p * 0.20)
            NSGradient(starting: NSColor(red: 0.30, green: 0.53, blue: 1, alpha: 1),
                       ending: NSColor(red: 0.16, green: 0.30, blue: 0.88, alpha: 1))!.draw(in: background, angle: -60)
            let back = NSBezierPath(roundedRect: NSRect(x: p * 0.24, y: p * 0.32, width: p * 0.44, height: p * 0.47), xRadius: p * 0.055, yRadius: p * 0.055)
            NSColor.white.withAlphaComponent(0.38).setFill(); back.fill()
            let front = NSBezierPath(roundedRect: NSRect(x: p * 0.33, y: p * 0.21, width: p * 0.44, height: p * 0.48), xRadius: p * 0.055, yRadius: p * 0.055)
            NSColor.white.setFill(); front.fill()
            NSColor(red: 0.26, green: 0.43, blue: 0.95, alpha: 1).setFill()
            for (offset, width) in [(0.0, 0.26), (0.10, 0.20), (0.20, 0.23)] {
                NSBezierPath(roundedRect: NSRect(x: p * 0.42, y: p * (0.55 - offset), width: p * width, height: p * 0.04), xRadius: p * 0.02, yRadius: p * 0.02).fill()
            }
            return true
        }
        var rect = NSRect(origin: .zero, size: image.size)
        let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
        let bitmap = NSBitmapImageRep(cgImage: cg)
        let png = bitmap.representation(using: .png, properties: [:])!
        try png.write(to: destination.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
