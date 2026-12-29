import AppKit
import SwiftUI
import Paste2Core

@MainActor
final class FloatingPreviewState: ObservableObject {
    @Published var staysOnTop = true
    @Published var clip: Clip

    init(clip: Clip) { self.clip = clip }
}

/// One window per clip. Window pinning is presentation state, never a database favorite.
@MainActor
final class FloatingPreviewController: NSWindowController, NSWindowDelegate {
    let state: FloatingPreviewState
    private let presentWindow: (NSWindow) -> Void
    var onClose: (() -> Void)?

    init(clip: Clip, model: AppModel, presentWindow: @escaping (NSWindow) -> Void) {
        self.state = FloatingPreviewState(clip: clip); self.presentWindow = presentWindow
        let window = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        window.title = "Paste2 · \(clip.kind == .image ? "截图贴图" : "悬浮预览")"
        window.minSize = NSSize(width: 620, height: 420)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.tabbingMode = .disallowed
        window.isMovableByWindowBackground = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: FloatingPreviewContents(model: model, state: state,
            onToggleTop: { [weak self] in self?.toggleTop() },
            onClose: { [weak self] in self?.close() }))
        applyLevel()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() { if let window { presentWindow(window) } }

    func toggleTop() {
        state.staysOnTop.toggle()
        applyLevel()
    }

    private func applyLevel() {
        window?.level = state.staysOnTop ? .floating : .normal
        window?.collectionBehavior = state.staysOnTop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenAuxiliary]
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

private struct FloatingPreviewContents: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: FloatingPreviewState
    let onToggleTop: () -> Void
    let onClose: () -> Void

    var body: some View {
        PreviewView(model: model, clip: state.clip, isFloating: true, staysOnTop: state.staysOnTop,
                    onToggleTop: onToggleTop, onClose: onClose)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}
