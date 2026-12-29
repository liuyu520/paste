import AppKit
import SwiftUI
import Paste2Core

@MainActor
final class ImageEditorWindowController: NSWindowController, NSWindowDelegate {
    let model: ImageEditorModel
    private let appModel: AppModel
    private let presentWindow: (NSWindow) -> Void
    var onClose: (() -> Void)?
    private(set) var saveTask: Task<Void, Never>?
    private var keyMonitor: Any?

    init(model: ImageEditorModel, appModel: AppModel, presentWindow: @escaping (NSWindow) -> Void) {
        self.model = model; self.appModel = appModel; self.presentWindow = presentWindow
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Paste2 · 图片标注"
        window.minSize = NSSize(width: 1060, height: 560)
        // Keep the shared screenshot/history editor above other apps, like the floating previews.
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: ImageEditorView(model: model,
            onComplete: { [weak self] in self?.complete() },
            onCancel: { [weak window] in window?.performClose(nil) },
            onDiscard: { [weak self] in self?.discard() },
            recognizeText: { [weak self] in
                guard let self else { throw CancellationError() }
                let data = try ImageAnnotationRenderer.png(image: self.model.image, annotations: [])
                return try await self.appModel.textRecognizer.recognize(data)
            },
            copyText: { [weak self] text in
                guard let self else { return false }
                return self.appModel.copyExtractedText(text, sourceBundleID: self.model.sourceBundleID,
                    sourceName: self.model.sourceName, recordInHistory: self.model.recordInHistory)
            }))
        window.center()
        installKeyMonitor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(promptingFinish: Bool = false) {
        if promptingFinish { model.promptToFinish() }
        if let window { presentWindow(window) }
    }

    func complete() {
        guard !model.isSaving, model.prepareForExport() else { return }
        model.cancelAutoSelect()
        model.dismissFinishPrompt()
        model.isSaving = true
        model.error = nil
        saveTask = Task { [self] in
            defer { model.isSaving = false }
            do {
                if let item = model.editedItem {
                    if model.hasChanges {
                        let draft = try appModel.editedImageDraft(model.png(), sourceBundleID: model.sourceBundleID,
                                                                 sourceName: model.sourceName)
                        try await appModel.replaceContent(of: item.clip, with: draft, originalTitle: item.originalTitle)
                    }
                } else if !(await appModel.copyEditedImage(try model.png(), sourceBundleID: model.sourceBundleID,
                    sourceName: model.sourceName, recordInHistory: model.recordInHistory)) {
                    model.error = appModel.error; return
                }
                window?.close()
            } catch { model.error = error.localizedDescription }
        }
    }

    func discard() {
        guard !model.isSaving else { return }
        model.confirmDiscard = false
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !model.isSaving else { return false }
        if model.hasChanges { model.confirmDiscard = true; return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        model.cancelAutoSelect()
        model.showsTextRecognition = false
        model.confirmDiscard = false
        model.undoManager.removeAllActions()
        onClose?()
    }

    /// 焦点在按钮上时，Delete 和方向键仍然作用在选中的标注上。文字框自己处理编辑键；组字回车只上屏。
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.handleKey(event) else { return event }
            return nil
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let textView = window?.firstResponder as? NSTextView
        // 与面板快捷键相同：组字时不消费回车。输入框里的回车交给 onSubmit。
        if textView?.hasMarkedText() == true { return false }
        if textView == nil, isPlainReturn(event), model.finishTextEntry(fromTextField: false) { return true }
        if textView != nil || event.modifierFlags.contains(.command) || model.isSaving { return false }
        if event.keyCode == 53 {
            guard model.draft != nil || model.cropRect != nil || model.selectedIndex != nil else { return false }
            model.cancelTransient()
            return true
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            guard model.selectedIndex != nil else { return false }
            model.deleteSelection()
            return true
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: guard model.selectedIndex != nil else { return false }; model.nudgeSelection(dx: -step, dy: 0)
        case 124: guard model.selectedIndex != nil else { return false }; model.nudgeSelection(dx: step, dy: 0)
        case 125: guard model.selectedIndex != nil else { return false }; model.nudgeSelection(dx: 0, dy: step)
        case 126: guard model.selectedIndex != nil else { return false }; model.nudgeSelection(dx: 0, dy: -step)
        default: return false
        }
        return true
    }

    /// 主键盘和数字键盘的回车。大小写锁定、功能键不当成修饰键。
    private func isPlainReturn(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        return flags.isEmpty
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.undoManager }
}
