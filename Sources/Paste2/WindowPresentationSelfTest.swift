import AppKit

@MainActor
enum WindowPresentationSelfTest {
    static func run(delegate: AppDelegate) throws {
        // Simulate delayed/declined activation without showing windows or moving
        // focus away from the user's application.
        for applicationIsActive in [false, true] {
            for miniaturized in [false, true] {
                let window = PresentationWindow()
                window.applicationIsActive = applicationIsActive
                window.simulatedMiniaturized = miniaturized
                WindowPresentation.present(window, activate: { window.activationRequested = true })
                guard window.activationRequested, window.requestedKey, window.orderedFront, !window.isMiniaturized else {
                    throw SelfTest.Failure("requested window remained behind another app or miniaturized")
                }
                guard !window.isVisible else { throw SelfTest.Failure("presentation test showed a real window") }
                window.close()
            }
        }

        let originalPresentation = delegate.presentWindow
        var presented: [ObjectIdentifier] = []
        delegate.presentWindow = { presented.append(ObjectIdentifier($0)) }
        defer {
            delegate.presentWindow = originalPresentation
            delegate.settingsWindow?.close()
        }
        let index = delegate.statusMenu.indexOfItem(withTarget: delegate, andAction: #selector(AppDelegate.showSettingsAction))
        guard index >= 0 else { throw SelfTest.Failure("settings menu is missing") }
        delegate.statusMenu.performActionForItem(at: index)
        delegate.model.onSettings?()
        guard let settings = delegate.settingsWindow, presented.count == 2,
              presented.allSatisfy({ $0 == ObjectIdentifier(settings) }), !settings.isVisible else {
            throw SelfTest.Failure("settings entry points did not share isolated window presentation")
        }
        print("Window presentation checks passed: background activation, minimized windows and settings reuse")
    }
}

/// Only the window-server boundary is replaced; the shared presentation code runs unchanged.
@MainActor
private final class PresentationWindow: NSWindow {
    var applicationIsActive = false
    var activationRequested = false
    var simulatedMiniaturized = false
    var requestedKey = false
    var orderedFront = false

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }

    override var isMiniaturized: Bool { simulatedMiniaturized }
    override func deminiaturize(_ sender: Any?) { simulatedMiniaturized = false }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        requestedKey = activationRequested && !simulatedMiniaturized
        orderedFront = applicationIsActive && !simulatedMiniaturized
    }
    override func orderFrontRegardless() { orderedFront = !simulatedMiniaturized }
}
