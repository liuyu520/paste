import AppKit
import Combine
import SwiftUI
import WebKit

@MainActor
final class BrowserWindowController: NSWindowController {
    let model: BrowserModel
    private var titleSubscription: AnyCancellable?

    init(isSelfTest: Bool) {
        model = BrowserModel(dataStore: isSelfTest ? .nonPersistent() : .default())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Paste2 · 浏览器"
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: BrowserView(model: model))
        window.center()
        if !isSelfTest { window.setFrameAutosaveName("Paste2Browser") }
        super.init(window: window)
        titleSubscription = model.$title.sink { [weak window] title in window?.title = "\(title) · Paste2" }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
