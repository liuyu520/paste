import AppKit
import Combine
import Paste2Core

enum ImageEditorMode: Equatable {
    case draw, select, crop
}

/// 当前编辑还没结束时，底部应该被注意到的动作。
enum ImageEditorFinishPrompt: Equatable {
    /// 再次截图或改开另一张图：先完成并复制。
    case complete
    /// 裁剪还没应用：完成会被拦住，改为提示应用裁剪。
    case applyCrop
}

@MainActor
final class ImageEditorModel: ObservableObject {
    @Published private(set) var image: CGImage
    let sourceBundleID: String
    let sourceName: String
    let recordInHistory: Bool
    let editedItem: (clip: Clip, originalTitle: String)?
    let undoManager = UndoManager()
    /// 新截图和历史图片共用此默认值，打开编辑器即选中矩形。
    @Published var tool: AnnotationTool = .rectangle
    @Published var mode: ImageEditorMode = .draw
    @Published var color: AnnotationColor = .red
    @Published var lineWidth: CGFloat = ImageAnnotation.defaultLineWidth
    @Published var text = "" {
        didSet {
            if text != oldValue { cancelAutoSelect() }
        }
    }
    @Published var fontSize: CGFloat = 32
    @Published private(set) var annotations: [ImageAnnotation] = []
    @Published private(set) var draft: ImageAnnotation?
    @Published var selectedIndex: Int?
    @Published var cropRect: CGRect?
    @Published var isSaving = false
    @Published var error: String?
    @Published var confirmDiscard = false
    @Published var showsTextRecognition = false
    /// 二次截图、改开另一张图，或完成被未应用裁剪拦住时点亮底部对应按钮。
    @Published private(set) var finishPrompt: ImageEditorFinishPrompt?

    private let originalImage: CGImage
    private var interaction: Interaction?
    private(set) var autoSelectTask: Task<Void, Never>?
    static let autoSelectDelaySeconds = 10
    static let pendingCropMessage = "先点「应用裁剪」，或按 Esc 取消裁剪后再完成。"
    static let missingTextMessage = "先输入标注文字，再点击图片放置。"

    init(data: Data, sourceBundleID: String, sourceName: String, recordInHistory: Bool, replacing clip: Clip? = nil) throws {
        guard data.count <= ClipboardReader.maximumBytes else { throw AnnotationError.tooLarge }
        let decoded = try ImageAnnotationRenderer.image(from: data)
        image = decoded
        originalImage = decoded
        self.sourceBundleID = sourceBundleID
        self.sourceName = sourceName
        self.recordInHistory = recordInHistory
        editedItem = clip.map { ($0, ClipboardReader.imageTitle(for: data)) }
        undoManager.groupsByEvent = false
    }

    var size: CGSize { CGSize(width: image.width, height: image.height) }
    var hasPendingCrop: Bool {
        guard let cropRect else { return false }
        return cropRect.width >= 4 && cropRect.height >= 4
    }
    var hasChanges: Bool {
        image !== originalImage || !annotations.isEmpty || draft != nil || hasPendingCrop || interaction != nil
    }
    var visibleAnnotations: [ImageAnnotation] { annotations + (draft.map { [$0] } ?? []) }
    var canApplyCrop: Bool { hasPendingCrop && !isSaving }

    func use(_ mode: ImageEditorMode, tool: AnnotationTool? = nil) {
        guard !isSaving else { return }
        cancelAutoSelect()
        cancelStroke()
        cancelGesture()
        if mode != .crop { cropRect = nil }
        if mode != .select { selectedIndex = nil }
        self.mode = mode
        if let tool { self.tool = tool }
        if mode != .crop, error == Self.pendingCropMessage { error = nil }
        refreshFinishPrompt()
    }

    /// 已有标注窗口时不能再开一张图。点亮当前真正能往下走的底部按钮。
    func promptToFinish() {
        finishPrompt = hasPendingCrop ? .applyCrop : .complete
    }

    func dismissFinishPrompt() {
        finishPrompt = nil
    }

    /// 提示还在时，跟着裁剪状态改指向；没有提示则不主动高亮。
    private func refreshFinishPrompt() {
        guard finishPrompt != nil else { return }
        finishPrompt = hasPendingCrop ? .applyCrop : .complete
    }

    func begin(at point: CGPoint) {
        guard !isSaving, mode == .draw else { return }
        error = nil
        selectedIndex = nil
        let point = bounded(point)
        if tool == .text {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                error = Self.missingTextMessage; return
            }
            commit(EditorSnapshot(image: image, annotations: annotations + [
                ImageAnnotation(tool: .text, points: [point], color: color, lineWidth: lineWidth, text: text, fontSize: fontSize)
            ]), action: "标注")
        } else {
            draft = ImageAnnotation(tool: tool, points: [point], color: color, lineWidth: lineWidth)
        }
    }

    func update(to point: CGPoint, constrain: Bool = false) {
        guard var draft, let start = draft.points.first, !isSaving else { return }
        var end = bounded(point)
        if constrain && draft.tool != .pen {
            let dx = end.x - start.x, dy = end.y - start.y
            if draft.tool.usesClosedBounds {
                let side = min(abs(dx), abs(dy))
                end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            } else {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                let length = hypot(dx, dy)
                end = bounded(CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length))
            }
        }
        if draft.tool == .pen { draft.points.append(end) }
        else { draft.points = [start, end] }
        self.draft = draft
    }

    func end() {
        guard let draft, !isSaving else { return }
        self.draft = nil
        if draft.tool != .pen {
            guard let start = draft.points.first, let end = draft.points.last,
                  hypot(end.x - start.x, end.y - start.y) >= 1 else { return }
            if draft.tool.usesClosedBounds {
                guard abs(end.x - start.x) >= 1 && abs(end.y - start.y) >= 1 else { return }
            }
        }
        commit(EditorSnapshot(image: image, annotations: annotations + [draft]), action: "标注")
    }

    func beginSelection(at point: CGPoint, tolerance: CGFloat) {
        guard !isSaving, mode == .select else { return }
        error = nil
        if let index = selectedIndex, annotations.indices.contains(index),
           let handle = ImageEditorGeometry.handle(of: annotations[index], near: point, tolerance: tolerance) {
            interaction = Interaction(kind: .resize(handle), start: point, snapshot: snapshot)
            return
        }
        if let index = ImageEditorGeometry.hitIndex(in: annotations, at: point, tolerance: tolerance) {
            selectedIndex = index
            adoptStyle(annotations[index])
            let handle = ImageEditorGeometry.handle(of: annotations[index], near: point, tolerance: tolerance)
            interaction = Interaction(kind: handle.map(Interaction.Kind.resize) ?? .move, start: point, snapshot: snapshot)
        } else {
            selectedIndex = nil
            interaction = nil
        }
    }

    func updateSelection(to point: CGPoint, constrain: Bool) {
        guard let interaction, let index = selectedIndex, annotations.indices.contains(index),
              interaction.snapshot.annotations.indices.contains(index) else { return }
        let original = interaction.snapshot.annotations[index]
        var next = interaction.snapshot.annotations
        switch interaction.kind {
        case .move:
            let delta = CGPoint(x: point.x - interaction.start.x, y: point.y - interaction.start.y)
            next[index] = ImageEditorGeometry.moved(original, by: delta, within: size)
        case .resize(let handle):
            next[index] = ImageEditorGeometry.resized(original, handle: handle, to: point, within: size, constrain: constrain)
        case .cropCreate, .cropMove, .cropResize:
            return
        }
        annotations = next
    }

    func endSelection() {
        guard let interaction else { return }
        let action = interaction.action
        let previous = interaction.snapshot
        self.interaction = nil
        normalizeSelection()
        pushUndo(restoring: previous, action: action)
    }

    func beginCrop(at point: CGPoint, tolerance: CGFloat) {
        guard !isSaving, mode == .crop else { return }
        error = nil
        let point = bounded(point)
        if let rect = cropRect {
            if let handle = ImageEditorGeometry.handle(of: rect, near: point, tolerance: tolerance) {
                interaction = Interaction(kind: .cropResize(handle), start: point, snapshot: snapshot, cropStart: rect)
                return
            }
            if contains(point, in: rect.insetBy(dx: -tolerance, dy: -tolerance)) {
                interaction = Interaction(kind: .cropMove, start: point, snapshot: snapshot, cropStart: rect)
                return
            }
        }
        interaction = Interaction(kind: .cropCreate, start: point, snapshot: snapshot)
        cropRect = CGRect(origin: point, size: .zero)
    }

    func updateCrop(to point: CGPoint, constrain: Bool) {
        guard let interaction else { return }
        let point = bounded(point)
        switch interaction.kind {
        case .cropCreate:
            cropRect = ImageEditorGeometry.dragRect(from: interaction.start, to: point, constrain: constrain, within: size)
        case .cropMove:
            guard let startRect = interaction.cropStart else { return }
            let delta = CGPoint(x: point.x - interaction.start.x, y: point.y - interaction.start.y)
            cropRect = ImageEditorGeometry.moved(startRect, by: delta, within: size)
        case .cropResize(let handle):
            guard let startRect = interaction.cropStart else { return }
            cropRect = ImageEditorGeometry.resized(startRect, handle: handle, to: point, constrain: constrain, within: size)
        case .move, .resize:
            return
        }
    }

    func endCrop() {
        let kind = interaction?.kind
        interaction = nil
        switch kind {
        case .cropCreate, .cropMove, .cropResize: break
        default: return
        }
        guard let rect = cropRect?.standardized, rect.width >= 4, rect.height >= 4 else {
            cropRect = nil
            refreshFinishPrompt()
            return
        }
        cropRect = rect
        refreshFinishPrompt()
    }

    @discardableResult
    func applyCrop() -> Bool {
        guard !isSaving else { return false }
        endCrop()
        guard let raw = cropRect else { error = "先在图片上拖出要保留的区域。"; return false }
        guard let rect = ImageEditorGeometry.normalizedCrop(raw, in: size), rect.width >= 4, rect.height >= 4 else {
            error = "裁剪区域太小。"; return false
        }
        let full = CGRect(origin: .zero, size: size)
        if rect.equalTo(full) {
            cropRect = nil
            error = nil
            mode = .draw
            refreshFinishPrompt()
            return true
        }
        do {
            let cropped = try ImageEditorGeometry.crop(image, to: rect)
            let next = ImageEditorGeometry.annotations(annotations, croppedTo: rect)
            commit(EditorSnapshot(image: cropped, annotations: next), action: "裁剪")
            cropRect = nil
            selectedIndex = nil
            mode = .draw
            tool = .rectangle
            error = nil
            refreshFinishPrompt()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// 未确认的裁剪不悄悄丢掉，也不在完成时自动切图。
    func prepareForExport() -> Bool {
        guard !isSaving else { return false }
        end()
        endSelection()
        if hasPendingCrop {
            error = Self.pendingCropMessage
            finishPrompt = .applyCrop
            return false
        }
        return true
    }

    func deleteSelection() {
        guard !isSaving else { return }
        endSelection()
        guard let index = selectedIndex, annotations.indices.contains(index) else { return }
        var next = annotations
        next.remove(at: index)
        selectedIndex = nil
        commit(EditorSnapshot(image: image, annotations: next), action: "删除标注")
    }

    func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        guard !isSaving else { return }
        endSelection()
        guard let index = selectedIndex, annotations.indices.contains(index) else { return }
        let moved = ImageEditorGeometry.moved(annotations[index], by: CGPoint(x: dx, y: dy), within: size)
        guard moved != annotations[index] else { return }
        var next = annotations
        next[index] = moved
        commit(EditorSnapshot(image: image, annotations: next), action: "移动标注")
    }

    func choose(color: AnnotationColor) {
        guard !isSaving else { return }
        self.color = color
        restyle { $0.color = color }
    }

    func choose(lineWidth: CGFloat) {
        guard !isSaving else { return }
        let lineWidth = min(ImageAnnotation.maximumLineWidth, max(ImageAnnotation.minimumLineWidth, lineWidth))
        self.lineWidth = lineWidth
        restyle { item in
            guard item.tool != .text else { return }
            item.lineWidth = lineWidth
        }
    }

    func chooseRedaction(_ tool: AnnotationTool) {
        guard !isSaving, tool.isRedaction else { return }
        self.tool = tool
        restyle { item in
            guard item.tool.isRedaction else { return }
            item.tool = tool
        }
    }

    func choose(fontSize: CGFloat) {
        guard !isSaving else { return }
        self.fontSize = fontSize
        restyle { item in
            guard item.tool == .text else { return }
            item.fontSize = fontSize
        }
    }

    /// 从最后一次有效回车开始计时，期间可连续点击放置同一段文字。
    @discardableResult
    func finishTextEntry(fromTextField: Bool) -> Bool {
        guard !isSaving, mode == .draw, tool == .text else { return false }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            guard fromTextField else { return false }
            error = Self.missingTextMessage
            return true
        }
        error = nil
        cancelAutoSelect()
        autoSelectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.autoSelectDelaySeconds))
            guard !Task.isCancelled, let self, mode == .draw, tool == .text else { return }
            use(.select)
        }
        return true
    }

    func cancelAutoSelect() {
        autoSelectTask?.cancel()
        autoSelectTask = nil
    }

    func cancelStroke() { draft = nil }

    func cancelTransient() {
        guard !isSaving else { return }
        draft = nil
        cancelGesture()
        cropRect = nil
        selectedIndex = nil
        if error == Self.pendingCropMessage || error == "先在图片上拖出要保留的区域。" || error == "裁剪区域太小。" {
            error = nil
        }
        refreshFinishPrompt()
    }

    func clear() {
        guard !isSaving else { return }
        draft = nil
        cancelGesture()
        selectedIndex = nil
        guard !annotations.isEmpty else { return }
        commit(EditorSnapshot(image: image, annotations: []), action: "清除标注")
    }

    func undo() { step { self.undoManager.undo() } }
    func redo() { step { self.undoManager.redo() } }
    func png() throws -> Data { try ImageAnnotationRenderer.png(image: image, annotations: annotations) }

    private struct EditorSnapshot {
        var image: CGImage
        var annotations: [ImageAnnotation]
    }

    private struct Interaction {
        enum Kind {
            case move
            case resize(AnnotationHandle)
            case cropCreate, cropMove
            case cropResize(AnnotationHandle)
        }
        var kind: Kind
        var start: CGPoint
        var snapshot: EditorSnapshot
        var cropStart: CGRect?
        var action: String {
            switch kind {
            case .move: return "移动标注"
            case .resize: return "调整标注"
            case .cropCreate, .cropMove, .cropResize: return "裁剪"
            }
        }
    }

    private var snapshot: EditorSnapshot { EditorSnapshot(image: image, annotations: annotations) }

    private func step(_ action: () -> Void) {
        guard !isSaving else { return }
        draft = nil
        cancelGesture()
        let index = selectedIndex
        action()
        if let index, annotations.indices.contains(index) { selectedIndex = index }
        else { selectedIndex = nil }
    }

    private func commit(_ snapshot: EditorSnapshot, action: String) {
        let previous = self.snapshot
        guard snapshot.annotations != previous.annotations || snapshot.image !== previous.image else { return }
        image = snapshot.image
        annotations = snapshot.annotations
        normalizeSelection()
        pushUndo(restoring: previous, action: action)
    }

    /// 当前画面已经是新状态。撤销记录只负责回到 previous，避免松手时画面闪回一帧。
    private func pushUndo(restoring previous: EditorSnapshot, action: String) {
        guard previous.annotations != annotations || previous.image !== image else { return }
        let grouping = !undoManager.isUndoing && !undoManager.isRedoing
        if grouping { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            let current = EditorSnapshot(image: model.image, annotations: model.annotations)
            model.image = previous.image
            model.annotations = previous.annotations
            model.normalizeSelection()
            model.pushUndo(restoring: current, action: action)
        }
        undoManager.setActionName(action)
        if grouping { undoManager.endUndoGrouping() }
    }

    private func restyle(_ body: (inout ImageAnnotation) -> Void) {
        guard let index = selectedIndex, annotations.indices.contains(index) else { return }
        var item = annotations[index]
        let original = item
        body(&item)
        guard item != original else { return }
        let previous = snapshot
        annotations[index] = item
        pushUndo(restoring: previous, action: "修改标注")
    }

    private func adoptStyle(_ annotation: ImageAnnotation) {
        color = annotation.color
        lineWidth = annotation.lineWidth
        if annotation.tool == .text { fontSize = annotation.fontSize }
    }

    private func cancelGesture() {
        guard let interaction else { return }
        annotations = interaction.snapshot.annotations
        switch interaction.kind {
        case .cropCreate: cropRect = nil
        case .cropMove, .cropResize: cropRect = interaction.cropStart
        case .move, .resize: break
        }
        self.interaction = nil
    }

    private func normalizeSelection() {
        if let selectedIndex, !annotations.indices.contains(selectedIndex) { self.selectedIndex = nil }
    }

    private func bounded(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, point.x), size.width), y: min(max(0, point.y), size.height))
    }

    private func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }
}
