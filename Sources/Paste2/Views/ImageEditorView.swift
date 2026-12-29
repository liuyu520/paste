import SwiftUI
import Paste2Core

struct ImageEditorView: View {
    @ObservedObject var model: ImageEditorModel
    let onComplete: () -> Void
    let onCancel: () -> Void
    let onDiscard: () -> Void
    let recognizeText: () async throws -> String
    let copyText: (String) -> Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                modeButton("选择", symbol: "cursorarrow", selected: model.mode == .select, help: "选择、移动或删除标注") {
                    model.use(.select)
                }
                modeButton("裁剪", symbol: "crop", selected: model.mode == .crop, help: "按原图像素裁掉多余区域") {
                    model.use(.crop)
                }
                Divider().frame(height: 22)
                ForEach(AnnotationTool.toolbarTools, id: \.rawValue) { tool in
                    modeButton(tool.label, symbol: tool.symbol,
                               selected: model.mode == .draw && model.tool.toolbarTool == tool,
                               help: tool == .mosaic ? "用马赛克或纯色盖住敏感内容" : tool.label) {
                        model.use(.draw, tool: tool)
                    }
                }
                Spacer(minLength: 8)
                IconButton(symbol: "arrow.uturn.backward", help: "撤销（⌘Z）") { model.undo() }
                    .disabled(!model.undoManager.canUndo)
                IconButton(symbol: "arrow.uturn.forward", help: "重做（⇧⌘Z）") { model.redo() }
                    .disabled(!model.undoManager.canRedo)
                Button("删除") { model.deleteSelection() }
                    .disabled(model.selectedIndex == nil)
                    .accessibilityIdentifier("delete-annotation")
                Button("清除标注") { model.clear() }.disabled(model.annotations.isEmpty)
            }.padding(.horizontal, 18).padding(.vertical, 12).disabled(model.isSaving)
            Divider()
            HStack(spacing: 10) {
                Text("颜色").font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(AnnotationColor.allCases, id: \.rawValue) { color in
                    Button { model.choose(color: color) } label: {
                        Circle().fill(Color(cgColor: color.cgColor)).frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(.gray.opacity(0.3)))
                            .padding(3)
                            .overlay(Circle().strokeBorder(model.color == color ? Palette.accent : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).help(color.label).accessibilityLabel(color.label)
                        .accessibilityAddTraits(model.color == color ? [.isSelected] : [])
                }
                Divider().frame(height: 22).padding(.horizontal, 4)
                if placingText {
                    TextField("输入文字，再点击图片放置", text: $model.text).textFieldStyle(.roundedBorder)
                        .frame(minWidth: 140, maxWidth: 260)
                        .onSubmit { model.finishTextEntry(fromTextField: true) }
                }
                if placingText || selectedText {
                    Picker("字号", selection: Binding(get: { model.fontSize }, set: { model.choose(fontSize: $0) })) {
                        ForEach([18, 24, 32, 48, 64], id: \.self) { Text("\($0)").tag(CGFloat($0)) }
                    }.frame(width: 98)
                } else if let redaction = redactionStyle {
                    Picker("遮挡", selection: Binding(get: { redaction }, set: { model.chooseRedaction($0) })) {
                        Text("马赛克").tag(AnnotationTool.mosaic)
                        Text("纯色").tag(AnnotationTool.solid)
                    }.pickerStyle(.segmented).frame(width: 150).accessibilityLabel("遮挡方式")
                    if redaction == .mosaic {
                        Text("颗粒").font(.system(size: 11)).foregroundStyle(.secondary)
                        lineWidthSlider.accessibilityLabel("马赛克颗粒")
                        Text("\(Int(ImageAnnotationRenderer.redactionBlockSize(model.lineWidth))) px")
                            .font(.system(size: 11, design: .monospaced)).frame(width: 42)
                    }
                } else {
                    Text("粗细").font(.system(size: 11)).foregroundStyle(.secondary)
                    lineWidthSlider.accessibilityLabel("标注粗细")
                    Text("\(Int(model.lineWidth)) px").font(.system(size: 11, design: .monospaced)).frame(width: 38)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 20).frame(height: 48).disabled(model.isSaving)
            Divider()
            AnnotationCanvas(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12))
                    .foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusText).font(.system(size: 11, design: .monospaced))
                    Text(hint).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isSaving { ProgressView().controlSize(.small) }
                Button("提取文字…") { model.showsTextRecognition = true }
                    .accessibilityIdentifier("recognize-screenshot-text")
                if model.mode == .crop {
                    applyCropButton
                }
                Button("取消") { onCancel() }.keyboardShortcut(.cancelAction)
                Button(model.editedItem == nil ? "完成并复制" : "保存修改") { onComplete() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [.command])
                    .accessibilityIdentifier("complete-annotation")
                    .accessibilityValue(model.finishPrompt == .complete ? "highlighted" : "idle")
                    .help(model.editedItem == nil ? "把标注结果放入剪贴板" : "将修改保存到这条图片记录")
                    .modifier(FinishPromptHighlight(active: model.finishPrompt == .complete, color: Palette.accent))
            }.padding(.horizontal, 20).padding(.vertical, 14).disabled(model.isSaving)
        }
        .background(Color(nsColor: .windowBackgroundColor)).tint(Palette.accent)
        .alert("放弃这次编辑？", isPresented: $model.confirmDiscard) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃编辑", role: .destructive) { onDiscard() }
        } message: { Text("尚未完成的裁剪和标注不会保存，当前剪贴板保持不变。") }
        .sheet(isPresented: $model.showsTextRecognition) {
            ImageTextView(title: "当前截图 · 识别原图文字", recognize: { _ in try await recognizeText() },
                          onCopy: copyText, onClose: { model.showsTextRecognition = false })
        }
    }

    private var redactionStyle: AnnotationTool? {
        if model.mode == .select, let index = model.selectedIndex, model.annotations.indices.contains(index),
           model.annotations[index].tool.isRedaction {
            return model.annotations[index].tool
        }
        if model.mode == .draw, model.tool.isRedaction { return model.tool }
        return nil
    }
    private var placingText: Bool { model.mode == .draw && model.tool == .text }
    private var selectedText: Bool {
        guard model.mode == .select, let index = model.selectedIndex, model.annotations.indices.contains(index) else { return false }
        return model.annotations[index].tool == .text
    }
    private var statusText: String {
        var parts = ["\(model.image.width) × \(model.image.height)", "\(model.annotations.count) 处标注"]
        if let index = model.selectedIndex, model.annotations.indices.contains(index) {
            parts.append("已选中\(model.annotations[index].tool.label)")
        }
        if let crop = model.cropRect, crop.width >= 1, crop.height >= 1 {
            parts.append("裁剪 \(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))")
        }
        return parts.joined(separator: " · ")
    }
    private var hint: String {
        switch model.mode {
        case .select:
            return "点击选中笔画、形状或文字后拖动；拖控制点调整大小。方向键微调，Delete 删除。"
        case .crop:
            return "拖出要保留的区域，可再拖边缘。Shift 约束为正方形；Esc 取消，完成前需要应用裁剪。"
        case .draw:
            if model.tool == .text {
                return "点击图片放置文字，回车 \(ImageEditorModel.autoSelectDelaySeconds) 秒后切回「选择」。选中已有文字可改颜色和字号。"
            }
            if model.tool.isRedaction { return "拖出区域盖住敏感内容。马赛克按原图分块，纯色使用当前颜色；可再移动或删除。" }
            return "拖动画线或形状；按住 Shift 画正圆、正方形或约束角度。画完可再选中、移动或删除。"
        }
    }

    /// 可应用的裁剪用标注红铺底，和蓝色的「完成并复制」分开。还没框出区域时保持普通按钮。
    private var cropAlertColor: Color { Color(cgColor: AnnotationColor.red.cgColor) }

    @ViewBuilder private var applyCropButton: some View {
        let button = Button("应用裁剪") { model.applyCrop() }
            .disabled(!model.canApplyCrop)
            .accessibilityIdentifier("apply-crop")
            .accessibilityValue(model.canApplyCrop ? "alert" : "idle")
            .help(model.finishPrompt == .applyCrop ? "先应用裁剪，才能保存这张截图" : "按原图像素保留框选区域")
        if model.canApplyCrop {
            // 填充画在 SwiftUI 里，不依赖系统按钮底色；离屏截图和真实窗口都能看见。
            button
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(cropAlertColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .modifier(FinishPromptHighlight(active: model.finishPrompt == .applyCrop, color: cropAlertColor))
        } else {
            button
        }
    }

    private var lineWidthSlider: some View {
        Slider(value: Binding(get: { model.lineWidth }, set: { model.choose(lineWidth: $0) }),
               in: ImageAnnotation.minimumLineWidth...ImageAnnotation.maximumLineWidth,
               step: ImageAnnotation.lineWidthStep)
            .frame(width: 110)
    }

    private func modeButton(_ title: String, symbol: String, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(height: 32)
                .background(selected ? Palette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(selected ? Palette.accent : .primary)
        }.buttonStyle(.plain).help(help)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// 底部主按钮外侧的呼吸光圈，用来和普通的强调样式区分开。
private struct FinishPromptHighlight: ViewModifier {
    let active: Bool
    let color: Color
    @State private var pulse = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.white, lineWidth: 2)
                        .padding(-3)
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(color, lineWidth: 3)
                        .padding(-6)
                        .opacity(pulse ? 1 : 0.9)
                }
            }
            .shadow(color: active ? color.opacity(pulse ? 0.9 : 0.55) : .clear, radius: active ? (pulse ? 12 : 7) : 0)
            .onAppear { animate(active) }
            .onChange(of: active) { _, isActive in animate(isActive) }
    }

    private func animate(_ isActive: Bool) {
        pulse = false
        guard isActive else { return }
        withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }
}

private struct AnnotationCanvas: NSViewRepresentable {
    @ObservedObject var model: ImageEditorModel

    func makeNSView(context: Context) -> AnnotationCanvasView { AnnotationCanvasView(model: model) }
    func updateNSView(_ view: AnnotationCanvasView, context: Context) {
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

@MainActor
final class AnnotationCanvasView: NSView {
    let model: ImageEditorModel
    private let accent = NSColor(srgbRed: 0.20, green: 0.43, blue: 0.96, alpha: 1)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { model.undoManager }

    init(model: ImageEditorModel) {
        self.model = model
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("图片标注画布")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    var imageRect: CGRect {
        let available = bounds.insetBy(dx: 24, dy: 24)
        let scale = max(0, min(available.width / model.size.width, available.height / model.size.height))
        let size = CGSize(width: model.size.width * scale, height: model.size.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        let rect = imageRect
        guard let context = NSGraphicsContext.current?.cgContext, rect.width > 0 else { return }
        // A neutral backing makes transparent window edges visible without changing exported pixels.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 2), blur: 8,
                          color: NSColor.black.withAlphaComponent(0.12).cgColor)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(rect)
        context.restoreGState()
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / model.size.width, y: rect.height / model.size.height)
        ImageAnnotationRenderer.draw(image: model.image, annotations: model.visibleAnnotations, in: context)
        context.restoreGState()
        // 选中框和裁剪遮罩只存在于窗口里，不能进入共用渲染器，否则会写进导出的 PNG。
        drawEditorChrome(in: context)
        context.saveGState()
        context.setStrokeColor(NSColor.separatorColor.cgColor)
        context.setLineWidth(1)
        context.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
        context.restoreGState()
    }

    override func resetCursorRects() {
        let cursor: NSCursor = model.mode == .select ? .arrow : ScreenshotCursor.yellowCrosshair
        let rect = model.mode == .draw ? imageRect : imageRect.insetBy(dx: -12, dy: -12)
        addCursorRect(rect, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        let allowed = model.mode == .draw ? imageRect.contains(viewPoint) : imageRect.insetBy(dx: -12, dy: -12).contains(viewPoint)
        guard !model.isSaving, allowed else { return }
        window?.makeFirstResponder(self)
        let point = imagePoint(for: event)
        switch model.mode {
        case .draw: model.begin(at: point)
        case .select: model.beginSelection(at: point, tolerance: imageTolerance)
        case .crop: model.beginCrop(at: point, tolerance: imageTolerance)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = imagePoint(for: event)
        let constrain = event.modifierFlags.contains(.shift)
        switch model.mode {
        case .draw: model.update(to: point, constrain: constrain)
        case .select: model.updateSelection(to: point, constrain: constrain)
        case .crop: model.updateCrop(to: point, constrain: constrain)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = imagePoint(for: event)
        let constrain = event.modifierFlags.contains(.shift)
        switch model.mode {
        case .draw:
            if model.draft?.tool != .pen { model.update(to: point, constrain: constrain) }
            model.end()
        case .select:
            model.updateSelection(to: point, constrain: constrain)
            model.endSelection()
        case .crop:
            model.updateCrop(to: point, constrain: constrain)
            model.endCrop()
        }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            event.modifierFlags.contains(.shift) ? model.redo() : model.undo()
        } else if event.keyCode == 53 { model.cancelTransient() }
        else if event.keyCode == 51 || event.keyCode == 117 { model.deleteSelection() }
        else if let nudge = nudge(for: event) { model.nudgeSelection(dx: nudge.dx, dy: nudge.dy) }
        else { super.keyDown(with: event) }
        needsDisplay = true
    }

    @objc func undo(_ sender: Any?) { model.undo(); needsDisplay = true }
    @objc func redo(_ sender: Any?) { model.redo(); needsDisplay = true }

    private var imageTolerance: CGFloat {
        8 / max(imageRect.width / max(model.size.width, 1), 0.0001)
    }

    private func nudge(for event: NSEvent) -> (dx: CGFloat, dy: CGFloat)? {
        guard !event.modifierFlags.contains(.command) else { return nil }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: return (-step, 0)
        case 124: return (step, 0)
        case 125: return (0, step)
        case 126: return (0, -step)
        default: return nil
        }
    }

    private func imagePoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: (point.x - imageRect.minX) * model.size.width / max(1, imageRect.width),
                       y: (point.y - imageRect.minY) * model.size.height / max(1, imageRect.height))
    }

    private func viewPoint(from imagePoint: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + imagePoint.x * imageRect.width / max(model.size.width, 1),
                y: imageRect.minY + imagePoint.y * imageRect.height / max(model.size.height, 1))
    }

    private func viewRect(from imageRect: CGRect) -> CGRect {
        CGRect(origin: viewPoint(from: imageRect.origin),
               size: CGSize(width: imageRect.width * self.imageRect.width / max(model.size.width, 1),
                            height: imageRect.height * self.imageRect.height / max(model.size.height, 1)))
    }

    private func drawEditorChrome(in context: CGContext) {
        if model.mode == .crop, let crop = model.cropRect, crop.width > 0.5, crop.height > 0.5 {
            let hole = viewRect(from: crop)
            dim(around: hole, in: context)
            stroke(hole, dashed: false, in: context)
            for (_, point) in ImageEditorGeometry.handles(of: crop) { drawKnob(at: viewPoint(from: point), in: context) }
            drawLabel("\(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))", near: hole)
        }
        guard model.mode == .select, let index = model.selectedIndex, model.annotations.indices.contains(index) else { return }
        let annotation = model.annotations[index]
        let pad = annotation.lineWidth / 2 + 4
        stroke(viewRect(from: annotation.bounds.insetBy(dx: -pad, dy: -pad)), dashed: true, in: context)
        let handles: [(AnnotationHandle, CGPoint)]
        switch annotation.tool {
        case .line, .arrow:
            guard let start = annotation.points.first, let end = annotation.points.last else { return }
            handles = [(.start, start), (.end, end)]
        default:
            handles = ImageEditorGeometry.handles(of: annotation.bounds)
        }
        for (_, point) in handles { drawKnob(at: viewPoint(from: point), in: context) }
    }

    private func dim(around hole: CGRect, in context: CGContext) {
        let image = imageRect
        let hole = hole.intersection(image)
        guard !hole.isNull else { return }
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        context.fill(CGRect(x: image.minX, y: image.minY, width: image.width, height: max(0, hole.minY - image.minY)))
        context.fill(CGRect(x: image.minX, y: hole.maxY, width: image.width, height: max(0, image.maxY - hole.maxY)))
        context.fill(CGRect(x: image.minX, y: hole.minY, width: max(0, hole.minX - image.minX), height: hole.height))
        context.fill(CGRect(x: hole.maxX, y: hole.minY, width: max(0, image.maxX - hole.maxX), height: hole.height))
        context.restoreGState()
    }

    private func stroke(_ rect: CGRect, dashed: Bool, in context: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(1.5)
        if dashed { context.setLineDash(phase: 0, lengths: [4, 3]) }
        context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        context.restoreGState()
    }

    private func drawKnob(at center: CGPoint, in context: CGContext) {
        let side: CGFloat = 8
        let rect = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        context.saveGState()
        context.setFillColor(NSColor.white.cgColor)
        context.fill(rect)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(1.5)
        context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        context.restoreGState()
    }

    private func drawLabel(_ text: String, near rect: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let string = NSString(string: text)
        let size = string.size(withAttributes: attributes)
        var origin = CGPoint(x: rect.minX, y: max(imageRect.minY, rect.minY - size.height - 8))
        if origin.y < imageRect.minY + 2 { origin.y = min(rect.maxY + 4, imageRect.maxY - size.height - 4) }
        let background = CGRect(x: origin.x, y: origin.y, width: size.width + 10, height: size.height + 4)
        accent.withAlphaComponent(0.92).setFill()
        background.fill()
        string.draw(at: CGPoint(x: background.minX + 5, y: background.minY + 2), withAttributes: attributes)
    }
}
