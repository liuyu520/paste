import AppKit
import Paste2Core

/// Exercises the real shared action without activating apps or posting system events.
@MainActor
enum PasteSelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let originalEnvironment = delegate.pasteEnvironment
        let originalSound = model.preferences.soundEnabled
        let originalAutomatic = model.preferences.pasteAutomatically
        let originalPlainText = model.preferences.alwaysPastePlainText
        let originalSelection = model.selectedID
        defer {
            delegate.pasteEnvironment = originalEnvironment
            model.preferences.soundEnabled = originalSound
            model.preferences.pasteAutomatically = originalAutomatic
            model.preferences.alwaysPastePlainText = originalPlainText
            model.selectedID = originalSelection
            model.error = nil
            model.toast = nil
        }
        model.preferences.soundEnabled = false
        model.preferences.pasteAutomatically = true
        model.preferences.alwaysPastePlainText = false
        model.toast = nil
        guard let clip = model.clips.first(where: { $0.kind == .text }),
              let payload = try await model.store.payload(for: clip.id),
              let external = NSWorkspace.shared.runningApplications.first(where: {
                  $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.activationPolicy == .regular && !$0.isTerminated
              }) else { throw SelfTest.Failure("paste fixtures missing") }
        let fixture = PasteSystemFixture(targetPID: external.processIdentifier)
        delegate.pasteEnvironment = fixture.environment
        model.selectedID = clip.id

        // A first launch may have no recoverable target: copy and explain why.
        await delegate.use(clip, action: .paste).value
        try require(model.error?.contains("未找到之前的应用") == true && fixture.posts.isEmpty,
                    "missing target silently succeeded")
        try require(model.pasteboard.string(forType: .string) == ClipboardReader.plainText(payload),
                    "fallback failed to copy the original payload")

        delegate.rememberPasteTarget(front: external, window: delegate.panel)
        try require(delegate.targetApplication == external && delegate.targetWindow == nil,
                    "stale shelf key window discarded the external target")
        delegate.rememberExternalApplication(NSRunningApplication.current)
        delegate.rememberPasteTarget(front: NSRunningApplication.current, window: nil)
        try require(delegate.targetApplication == external, "Dock activation lost the previous app")

        // The button and menu are explicit paste requests, not automatic card gestures.
        model.preferences.pasteAutomatically = false
        fixture.trusted = false
        model.use(clip, action: .paste)
        await delegate.pasteTask?.value
        try require(model.error?.contains("辅助功能权限") == true && fixture.posts.isEmpty && fixture.activations == 0,
                    "missing accessibility permission was not reported before activation")
        delegate.panel.setContentSize(NSSize(width: 1300, height: 380))
        delegate.panel.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(200))
        try SelfTest.render(delegate.panel.contentView!, to: directory.appendingPathComponent("paste-permission.png"))

        fixture.trusted = true
        fixture.frontPID = ProcessInfo.processInfo.processIdentifier
        model.use(clip, action: .paste)
        await delegate.pasteTask?.value
        try require(model.error == nil && fixture.activations == 1 && fixture.posts == [external.processIdentifier],
                    "shared card action did not restore and paste to the saved app")

        // A pinned or favorite card reaches the same action from a single click, after its short wait.
        // The click keeps the nonactivating panel key, so the saved app still has to be restored.
        model.preferences.pasteAutomatically = true
        fixture.posts = []
        fixture.activations = 0
        fixture.frontPID = ProcessInfo.processInfo.processIdentifier
        model.toast = nil
        model.useOnSingleClick(clip)
        try require(fixture.posts.isEmpty, "single click pasted before its short wait")
        for _ in 0..<50 where fixture.posts.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        await delegate.pasteTask?.value
        try require(model.error == nil && fixture.activations == 1 && fixture.posts == [external.processIdentifier],
                    "single click did not paste through the shared card action")

        fixture.posts = []
        fixture.activations = 0
        fixture.activationSucceeds = false
        // Explicit Return and keypad Enter still paste once when automatic gestures only copy.
        model.preferences.pasteAutomatically = false
        for code: UInt16 in [36, 76] {
            fixture.posts = []
            let characters = code == 36 ? "\r" : "\u{3}"
            for repeated in [false, true] {
                let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 76 ? .numericPad : [],
                                            timestamp: 0, windowNumber: delegate.panel.windowNumber, context: nil,
                                            characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: repeated, keyCode: code)!
                try require(delegate.handleKey(enter), "Return was not routed")
                await delegate.pasteTask?.value
                try require(fixture.posts == [external.processIdentifier] && fixture.activations == 0 &&
                            model.pasteboard.string(forType: .string) == ClipboardReader.plainText(payload),
                            "Return posted the wrong card or repeated (key: \(code), repeat: \(repeated))")
            }
        }
        model.preferences.pasteAutomatically = true

        fixture.posts = []
        fixture.frontPID = external.processIdentifier + 1
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && fixture.activations == 0 && model.error?.contains("焦点已切换") == true,
                    "paste stole focus back after the user selected a different app")

        fixture.frontPID = ProcessInfo.processInfo.processIdentifier
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && model.error?.contains("无法恢复目标应用") == true,
                    "activation failure was silent")

        fixture.activationSucceeds = true
        fixture.activateImmediately = false
        fixture.sleeps = 0
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && fixture.sleeps == 20 && model.error?.contains("未获得焦点") == true,
                    "activation wait was unbounded or pasted before focus arrived")

        fixture.sleeps = 0
        fixture.onSleep = { _ in fixture.frontPID = external.processIdentifier + 1 }
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && fixture.sleeps == 1 && model.error?.contains("焦点已切换") == true,
                    "activation wait continued after focus changed to a third app")

        fixture.frontPID = external.processIdentifier
        fixture.onSleep = { duration in
            if duration == .milliseconds(60) { fixture.frontPID = ProcessInfo.processInfo.processIdentifier }
        }
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && model.error?.contains("焦点已切换") == true,
                    "focus change during settling still posted a paste")

        fixture.frontPID = external.processIdentifier
        fixture.onSleep = { duration in
            if duration == .milliseconds(60) {
                model.pasteboard.clearContents()
                model.pasteboard.setString("newer isolated copy", forType: .string)
            }
        }
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && model.error?.contains("剪贴板已变化") == true &&
                    model.pasteboard.string(forType: .string) == "newer isolated copy",
                    "newer clipboard content was pasted or overwritten")

        fixture.onSleep = { _ in delegate.pasteTask?.cancel() }
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && model.error == nil, "cancelled paste still posted input")

        // A newer card action cancels a pending paste; copy-only must never synthesize input.
        fixture.onSleep = { _ in
            fixture.onSleep = nil
            model.useSelected(.copy)
        }
        await delegate.use(clip, action: .paste).value
        await delegate.pasteTask?.value
        try require(fixture.posts.isEmpty && model.pasteboard.string(forType: .string) == ClipboardReader.plainText(payload),
                    "a newer copy did not cancel the pending paste")

        model.preferences.pasteAutomatically = false
        await delegate.use(clip, action: .automatic, plainText: true).value
        try require(fixture.posts.isEmpty && model.error == nil && model.pasteboard.data(forType: .rtf) == nil,
                    "automatic-paste preference or plain-text mode was ignored")
        model.preferences.pasteAutomatically = true

        fixture.sendSucceeds = false
        await delegate.use(clip, action: .paste).value
        try require(fixture.posts.isEmpty && model.error?.contains("无法发送粘贴操作") == true,
                    "event creation failure was silent")

        // Internal browser/settings targets use the responder chain and require no AX permission.
        let window = PasteWindowFixture(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        delegate.rememberPasteTarget(front: NSRunningApplication.current, window: window)
        delegate.rememberPasteTarget(front: NSRunningApplication.current, window: delegate.panel)
        try require(delegate.targetWindow === window && delegate.targetApplication == nil,
                    "reopening the shelf lost its internal target")
        fixture.trusted = false
        await delegate.use(clip, action: .paste).value
        try require(fixture.windowPastes == 1 && fixture.posts.isEmpty && model.error == nil,
                    "internal target incorrectly depended on accessibility permission")
        window.simulatedVisibility = false
        await delegate.use(clip, action: .paste).value
        try require(fixture.windowPastes == 1 && model.error?.contains("原窗口已关闭") == true,
                    "closed internal target received a paste")
        delegate.rememberPasteTarget(front: external, window: delegate.panel)
        try require(delegate.targetApplication == external && delegate.targetWindow == nil,
                    "external target did not replace an old internal window")
        try await verifyPlainTextPreference(delegate: delegate)
        try await verifyFavoriteCopy(delegate: delegate)
        print("Paste checks passed: target capture, shared actions, permissions, activation, focus, clipboard conflicts, cancellation, internal targets and favorite copy")
    }

    /// 收藏 / 加入收藏夹与「复制」共用写入路径，但不关闭面板、不合成输入；取消收藏不动剪贴板。
    private static func verifyFavoriteCopy(delegate: AppDelegate) async throws {
        let model = delegate.model
        let text = "Favorite copy \(UUID())"
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)])])
        guard let draft = ClipboardReader.draft(from: payload, sourceBundleID: "favorite.fixture", sourceName: "Fixture", excludedApps: []) else {
            throw SelfTest.Failure("favorite copy fixture failed")
        }
        let id = try await model.store.capture(draft)
        guard let clip = try await model.store.clips().first(where: { $0.id == id }) else { throw SelfTest.Failure("favorite fixture missing") }
        // 拖放加入收藏夹只带 ID，AppModel.assign 从当前列表取回记录；先回到无筛选的历史列表。
        let originalCollection = model.collection, originalQuery = model.query, originalKind = model.kind
        model.query = ""; model.kind = nil; model.collection = "history"
        await model.reload()
        defer { model.collection = originalCollection; model.query = originalQuery; model.kind = originalKind }

        // ⌘D 与右键「收藏」走同一个 togglePin；用真实按键事件走完按键 → 收藏 → 复制的链路。
        model.selectedID = clip.id
        model.pasteboard.clearContents()
        model.pasteboard.setString("before favorite", forType: .string)
        let favoriteKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                           windowNumber: delegate.panel.windowNumber, context: nil,
                                           characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
        guard delegate.handleKey(favoriteKey) else { throw SelfTest.Failure("command-d was not handled") }
        // handleKey 不返回任务；提示在写入剪贴板之后才更新，等它出现即复制已完成。
        for _ in 0..<100 {
            if model.toast == "已收藏，并复制到剪贴板" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await model.reload()
        guard let pinned = try await model.store.clips().first(where: { $0.id == id }) else { throw SelfTest.Failure("pinned fixture missing") }
        try require(pinned.isPinned, "favorite did not pin the record")
        try require(model.pasteboard.string(forType: .string) == text && model.error == nil,
                    "favorite did not copy the record to the clipboard")
        try require(model.toast == "已收藏，并复制到剪贴板", "favorite copy was not reported")

        model.pasteboard.clearContents()
        model.pasteboard.setString("keep me", forType: .string)
        await model.togglePin(pinned).value
        await delegate.pasteTask?.value
        guard let unpinned = try await model.store.clips().first(where: { $0.id == id }) else { throw SelfTest.Failure("unpinned fixture missing") }
        try require(!unpinned.isPinned, "unfavorite did not unpin the record")
        try require(model.pasteboard.string(forType: .string) == "keep me", "unfavorite overwrote the clipboard")

        let board = Pinboard(name: "收藏复制验证")
        try await model.store.saveBoard(board)
        model.pasteboard.clearContents()
        model.pasteboard.setString("before board", forType: .string)
        await model.assign(id, to: board).value
        await delegate.pasteTask?.value
        try require(model.toast == "已加入「收藏复制验证」，并复制到剪贴板" && model.error == nil,
                    "adding to a board was not reported")
        try require(model.pasteboard.string(forType: .string) == text, "adding to a board did not copy the record to the clipboard")
        try await model.store.delete(id)
        try await model.store.deleteBoard(board.id)
        await model.reload()
    }

    private static func verifyPlainTextPreference(delegate: AppDelegate) async throws {
        let domain = "local.paste2.plain-text-self-test.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = Preferences(defaults: defaults, syncCodeStorage: .memory())
        try require(!preferences.alwaysPastePlainText, "plain-text default changed existing behavior")
        preferences.alwaysPastePlainText = true
        try require(Preferences(defaults: defaults, syncCodeStorage: .memory()).alwaysPastePlainText, "plain-text preference did not persist")
        preferences.alwaysPastePlainText = false
        try require(!Preferences(defaults: defaults, syncCodeStorage: .memory()).alwaysPastePlainText, "plain-text preference could not be disabled")

        let model = delegate.model
        let text = "Plain text preference \(UUID())"
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
        let rtf = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8),
                                                  NSPasteboard.PasteboardType.rtf.rawValue: rtf])])
        guard let draft = ClipboardReader.draft(from: payload, sourceBundleID: "plain-text.fixture", sourceName: "Fixture", excludedApps: []) else {
            throw SelfTest.Failure("rich-text preference fixture failed")
        }
        let id = try await model.store.capture(draft)
        guard let clip = try await model.store.clips().first(where: { $0.id == id }) else { throw SelfTest.Failure("rich-text fixture missing") }
        model.preferences.alwaysPastePlainText = false
        await delegate.use(clip, action: .copy).value
        try require(model.pasteboard.data(forType: .rtf) == rtf, "normal copy lost original formatting")
        model.preferences.alwaysPastePlainText = true
        model.use(clip, action: .copy)
        await delegate.pasteTask?.value
        try require(model.pasteboard.string(forType: .string) == text && model.pasteboard.data(forType: .rtf) == nil,
                    "shared copy action ignored the always-plain-text preference")
        let stored = try await model.store.payload(for: id)
        try require(stored?.fingerprint == payload.fingerprint, "plain-text preference modified stored original data")
        if let image = model.clips.first(where: { $0.kind == .image }), let original = try await model.store.payload(for: image.id) {
            await delegate.use(image, action: .copy).value
            for (type, data) in original.entries[0].representations {
                try require(model.pasteboard.data(forType: .init(type)) == data, "plain-text preference damaged image data")
            }
        }
        model.preferences.alwaysPastePlainText = false
        await delegate.use(clip, action: .copy, plainText: true).value
        try require(model.pasteboard.data(forType: .rtf) == nil, "explicit plain-text action stopped working")
        await delegate.use(clip, action: .copy).value
        try require(model.pasteboard.data(forType: .rtf) == rtf, "disabling plain-text mode failed to restore formatting")
        try await model.store.delete(id)
        await model.reload()
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTest.Failure(message) }
    }
}

@MainActor
private final class PasteSystemFixture {
    var trusted = true
    var frontPID: pid_t?
    var activations = 0
    var posts: [pid_t] = []
    var windowPastes = 0
    var sleeps = 0
    var activationSucceeds = true
    var activateImmediately = true
    var sendSucceeds = true
    var onSleep: ((Duration) -> Void)?

    init(targetPID: pid_t) { frontPID = targetPID }

    var environment: PasteEnvironment {
        PasteEnvironment(accessibilityTrusted: { self.trusted }, frontmostPID: { self.frontPID },
                         activate: { target in
                             self.activations += 1
                             if self.activationSucceeds && self.activateImmediately { self.frontPID = target.processIdentifier }
                             return self.activationSucceeds
                         },
                         pasteToApplication: { pid in
                             guard self.sendSucceeds else { return false }
                             self.posts.append(pid); return true
                         },
                         pasteToWindow: { _ in self.windowPastes += 1; return true },
                         sleep: { duration in self.sleeps += 1; self.onSleep?(duration) })
    }
}

private final class PasteWindowFixture: NSWindow {
    var simulatedVisibility = true
    override var isVisible: Bool { simulatedVisibility }
}
