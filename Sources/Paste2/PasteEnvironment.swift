import AppKit
import ApplicationServices

/// System boundaries for the shared paste action. Self-tests replace these with
/// deterministic responses and keep all clipboard writes on a named pasteboard.
@MainActor
struct PasteEnvironment {
    var accessibilityTrusted: () -> Bool
    var frontmostPID: () -> pid_t?
    var activate: (NSRunningApplication) -> Bool
    var pasteToApplication: (pid_t) -> Bool
    var pasteToWindow: (NSWindow) -> Bool
    var sleep: (Duration) async throws -> Void

    static var live: Self {
        Self(accessibilityTrusted: { AXIsProcessTrusted() },
             frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
             activate: { target in
                 NSApp.yieldActivation(to: target)
                 return target.activate(options: [])
             },
             pasteToApplication: { pid in
                 guard let source = CGEventSource(stateID: .privateState),
                       let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
                       let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return false }
                 down.flags = [.maskCommand]; up.flags = [.maskCommand]
                 // Address the validated target explicitly, even if focus changes
                 // between the last foreground check and event delivery.
                 down.postToPid(pid); up.postToPid(pid)
                 return true
             },
             pasteToWindow: { window in
                 window.makeKeyAndOrderFront(nil)
                 return NSApp.keyWindow === window && NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
             },
             sleep: { try await Task.sleep(for: $0) })
    }

    static var isolated: Self {
        Self(accessibilityTrusted: { false }, frontmostPID: { nil }, activate: { _ in false },
             pasteToApplication: { _ in false }, pasteToWindow: { _ in false },
             sleep: { try await Task.sleep(for: $0) })
    }
}
