import AppKit

@MainActor
enum WindowPresentation {
    static func present(_ window: NSWindow, activate: @MainActor () -> Void = {
        NSApp.unhideWithoutActivation()
        NSApp.activate()
    }) {
        activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        // Activation is asynchronous and may be declined. As with the screenshot
        // picker, show the requested window even while another app is still active.
        window.orderFrontRegardless()
    }
}
