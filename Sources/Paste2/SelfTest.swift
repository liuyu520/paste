import AppKit
import SwiftUI
import Paste2Core

/// Explicit, isolated smoke-test mode. No general pasteboard access, hotkeys or input synthesis.
@MainActor
enum SelfTest {
    static func run(delegate: AppDelegate) async {
        do {
            let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PASTE2_ARTIFACTS"] ?? "artifacts", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await seed(delegate.model.store)
            await delegate.model.reload()
            guard delegate.model.clips.count == 6 else { throw Failure("demo records did not load") }
            let first = delegate.model.selectedID
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: delegate.panel.windowNumber, context: nil,
                                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)!
            guard delegate.handleKey(down) else { throw Failure("navigation key was not handled") }
            guard delegate.model.selectedID != first else { throw Failure("keyboard selection failed") }
            delegate.model.moveSelection(-1)

            let pauseIndex = delegate.statusMenu.indexOfItem(withTarget: delegate, andAction: #selector(AppDelegate.togglePauseAction))
            guard pauseIndex >= 0 else { throw Failure("pause menu is missing") }
            delegate.statusMenu.performActionForItem(at: pauseIndex)
            guard delegate.model.isPaused && delegate.model.monitor.isPaused else { throw Failure("pause menu is not wired") }
            delegate.statusMenu.performActionForItem(at: pauseIndex)
            guard !delegate.model.isPaused && !delegate.model.monitor.isPaused else { throw Failure("resume menu is not wired") }
            delegate.model.toast = nil
            guard delegate.statusItem.button?.image != nil,
                  delegate.statusItem.button?.target === delegate,
                  delegate.statusItem.button?.action != nil else { throw Failure("menu bar button is not wired") }
            guard delegate.panel.contentView != nil && delegate.panel.canBecomeKey else { throw Failure("panel missing") }

            try await verifyHistoryReordering(delegate: delegate, directory: directory)
            try await verifyHistoryPins(delegate: delegate, directory: directory)
            try await verifyLANSyncWiring()
            try await verifyCloudSyncWiring(directory: directory)
            try await BatterySelfTest.run(delegate: delegate, directory: directory)
            try await PasteSelfTest.run(delegate: delegate, directory: directory)
            try WindowPresentationSelfTest.run(delegate: delegate)
            try await ScreenshotSelfTest.run(delegate: delegate, directory: directory)
            try await ImageTextSelfTest.run(delegate: delegate, directory: directory)
            try await PicoAdoptionSelfTest.run(delegate: delegate, directory: directory)
            try await ExportAndFloatSelfTest.run(delegate: delegate, directory: directory)
            try ScreenshotSelectionSelfTest.run(directory: directory)
            delegate.model.toast = nil
            try await verifyScrollToStart(delegate: delegate, directory: directory)
            try await verifyHistoryCardHover(delegate: delegate, directory: directory)

            delegate.panel.setContentSize(NSSize(width: 1300, height: 380))
            for (name, appearance) in [("shelf-light", NSAppearance.Name.aqua), ("shelf-dark", .darkAqua)] {
                delegate.panel.appearance = NSAppearance(named: appearance)
                delegate.panel.contentView?.needsLayout = true
                delegate.panel.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(600))
                try render(delegate.panel.contentView!, to: directory.appendingPathComponent("\(name).png"))
            }
            let settings = NSHostingView(rootView: SettingsView(model: delegate.model, preferences: delegate.model.preferences, isSelfTest: true))
            let settingsWindow = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size),
                                          styleMask: [.titled], backing: .buffered, defer: false)
            settingsWindow.contentView = settings
            settingsWindow.appearance = NSAppearance(named: .aqua)
            settings.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            try render(settings, to: directory.appendingPathComponent("settings.png"))
            if let form = cardsScrollView(in: settings), let document = form.documentView {
                let y = max(0, document.bounds.height - form.contentSize.height) * 0.7
                form.contentView.scroll(to: NSPoint(x: 0, y: y))
                form.reflectScrolledClipView(form.contentView)
                try await Task.sleep(for: .milliseconds(200))
                try render(settings, to: directory.appendingPathComponent("settings-hover.png"))
            }
            let syncSettings = NSHostingView(rootView: SettingsView(model: delegate.model, preferences: delegate.model.preferences, initialTab: 2, isSelfTest: true))
            settingsWindow.contentView = syncSettings
            syncSettings.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            try render(syncSettings, to: directory.appendingPathComponent("settings-sync.png"))

            try await verifyShelfReopening(delegate: delegate, directory: directory)
            try await verifySearchActions(delegate: delegate, directory: directory)
            try await verifyHoverAndSingleClick(delegate: delegate)
            try await verifyShelfGestures(delegate: delegate, directory: directory)
            var hoverTracking = "not run; set PASTE2_HOVER_TRACKING=1 to drive it with the window server and the real cursor"
            if ProcessInfo.processInfo.environment["PASTE2_HOVER_TRACKING"] != nil {
                try await verifyHoverTracking(delegate: delegate, directory: directory)
                hoverTracking = "the window server's own enter events under a resting cursor switched from favorites to history and returned the selection to the first card, then centered a history card once without changing selection. In-process clicks returned to the previous offset and distinguished copy, delete confirmation and explicit paste on a hovered pinned card"
            }
            delegate.model.collection = "favorites"
            await delegate.model.reload()
            guard delegate.model.clips.count == 2 else { throw Failure("favorites failed") }
            try await BrowserSelfTest.run(delegate: delegate, directory: directory)
            let report: [String: Any] = ["result": "passed", "records": 6, "menuActions": "pause/resume passed",
                                          "picoReuse": "isolated Keychain migration/failure recovery, scoped settings, private diagnostics export and Markdown original copy passed; no system Keychain access",
                                          "exportAndFloating": "native export action, frozen selection, cancel/failure, shared original copy, hidden resizable windows, pin levels, reuse and release passed; no foreground changes",
                                          "floatingRendering": ["floating-text-light.png", "floating-text-dark.png", "floating-image.png"],
                                          "markdownRendering": ["markdown-light.png", "markdown-dark.png", "markdown-source.png"],
                                          "selection": "passed", "search": "immediate Return, cancellation, matching navigation, restore, app filter, highlighted text and timeline passed", "favorites": "passed",
                                          "searchRendering": ["search-highlight.png", "search-timeline.png", "search-empty.png"],
                                          "shelfReopening": "keeps history pins during search, clears active and pending searches on reopen, preserves type, valid selection and focus",
                                          "copyCurrentDate": "toolbar and title clicks copied the local calendar date to the named pasteboard without changing selection",
                                          "tabHover": "100 ms activation for history/temporary, rejection of images/board/favorites, early exit, current group, and return-to-start activation/cancellation passed at the model level; the held-button drag guard and the resting-cursor-at-presentation guard were not exercised: no button can be held and no window may take focus here; SwiftUI hover wiring is not driven",
                                          "tabHoverTracking": hoverTracking,
                                          "singleClickUse": "pinned/favorite classification, short wait, double click once, dismissal, replacing a pending card, in-process clicks on pinned/ordinary cards and the images tab in a borderless window hosting the shelf views passed; no system input",
                                          "hoverBrowsing": "progress, fast motion, near-center feedback, return stack, arrow handoff, edge scrolling, nonactivating preview, interruption and isolated preferences passed",
                                          "historyCardHover": "500 ms dwell, early exit, changing targets, stationary pointer, monotonic centering, two-second highlight, replacement, manual scroll, Home interruption and unchanged selection passed in the native shelf; simulated hover positions",
                                          "scrollToStart": "toolbar click, selection, repeated return after manual scrolling, Home and command-left passed",
                                          "historyPinActions": "multiple pins, expansion through refresh, collapse on reopen from history and images, selection, shortcuts, new capture and unpin passed",
                                          "historyReordering": "real item-provider drop path, before/after indicator, cancel/invalid payload, selection/scroll after moving an already selected card, command-1, filters and existing board representation passed; no system drag events",
                                          "historyReorderingRendering": ["history-reordered.png"],
                                          "pasteActions": "in-process paste button clicks on pinned and ordinary cards; explicit paste, Return and keypad Enter with automatic paste off, repeat suppression, isolated target capture, permissions, activation, focus/clipboard guards, cancellation and internal targets passed; no system input",
                                          "windowPresentation": "isolated delayed activation, minimized windows and shared editor/browser/settings presentation passed; no foreground application changes",
                                          "screenshotActions": "no delay with a hidden shelf, menu dismissal, concurrent synthetic displays in primary order, frozen backdrop, isolated capture-to-editor, native drawing events, six tools, move/delete, crop, undo/redo, full-resolution PNG, copy/history, repeated edits, privacy and cancellation passed; no screen capture or permission requests",
                                          "settingsOptions": "persistent plain-text copy/paste and original formatting; cloud folder bookmark, shared capture/outbox, history copy, pause and stop passed; no real iCloud access",
                                          "imageText": "local Vision recognition, preserved image, persistent search index, cached result and named clipboard copy passed",
                                          "batteryMonitoring": "isolated battery readings, persistent toggle, lifecycle, clipboard pause independence, persistent shelf/menu warnings, top-right status-level banner placement/display changes/reuse/dismissal/recovery, notification presentation settings, submission status and cancellation, spoken alert only under 20% on the same check passed; no system notifications, speech synthesis, visible test windows or permission requests",
                                          "screenshotCursor": "yellow/dark contrast, centered hotspot, hidden native region/window picker, secondary-display coordinates, Escape and overlay cleanup passed; no desktop capture or global cursor change",
                                          "lanSync": "isolated preferences, monitor capture, history copies, pause/resume, remote board removal refresh and 60-second interval passed; no LAN discovery",
                                          "browser": "hidden WebKit: menu, payload, navigation, redirects, new-window links, reload, failure recovery and isolation passed",
                                          "rendering": ["shelf-light.png", "shelf-dark.png", "shelf-scrolled.png", "shelf-start.png", "shelf-search.png", "shelf-reopened.png", "paste-permission.png", "settings.png", "settings-sync.png", "settings-cloud.png", "settings-cloud-details.png", "image-text.png", "browser-empty.png", "browser-light.png", "browser-dark.png", "browser-page.png", "image-editor-light.png", "image-editor-dark.png", "annotated-image.png", "screenshot-frozen.png", "yellow-crosshair-dark.png", "yellow-crosshair-light.png", "yellow-crosshair-window.png", "yellow-crosshair-region.png"],
                                          "batteryRendering": ["settings-battery-light.png", "settings-battery-dark.png", "settings-battery-denied.png", "shelf-battery-light.png", "shelf-battery-dark.png", "battery-reminder-light.png", "battery-reminder-dark.png"],
                                          "systemClipboardTouched": false, "inputEventsSent": false]
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appendingPathComponent("smoke-test.json"))
            print(String(decoding: data, as: UTF8.self))
            NSApp.terminate(nil)
        } catch {
            fputs("Self-test failed: \(error)\n", stderr)
            exit(1)
        }
    }

    /// History and temporary tab hover selects after `AppModel.hoverActivationDelay`; other groups
    /// do not. The return-to-start icon uses the same wait. Saved cards are used by one click after
    /// a short wait. Gesture wiring is covered by `verifyShelfGestures`.
    private static func verifyHoverAndSingleClick(delegate: AppDelegate) async throws {
        let model = delegate.model
        guard NSEvent.pressedMouseButtons == 0 else { throw Failure("a mouse button is held during the self-test") }
        guard let board = model.boards.first else { throw Failure("hover fixture has no board") }
        model.collection = AppModel.historyCollection
        model.query = ""
        await model.reload()

        let refresh = model.refreshToken
        model.hoverCollection(AppModel.temporaryCollection)
        model.hoverCollection(nil)
        model.hoverCollection(AppModel.historyCollection)
        try await Task.sleep(for: AppModel.hoverActivationDelay + .milliseconds(200))
        guard model.collection == AppModel.historyCollection, model.refreshToken == refresh else {
            throw Failure("a brief hover or hovering the current group switched groups")
        }
        for group in [AppModel.imagesCollection, board.id, "favorites"] {
            model.hoverCollection(group)
            try await Task.sleep(for: AppModel.hoverActivationDelay + .milliseconds(80))
            guard model.collection == AppModel.historyCollection else {
                throw Failure("hovering \(group) selected a group without hover activation")
            }
        }
        for group in [AppModel.temporaryCollection, AppModel.historyCollection] {
            model.hoverCollection(group)
            for _ in 0..<50 where model.collection != group { try await Task.sleep(for: .milliseconds(20)) }
            guard model.collection == group else { throw Failure("hovering \(group) did not select it") }
            await model.reload()
        }

        guard let firstID = model.clips.first?.id, let lastID = model.clips.last?.id, firstID != lastID else {
            throw Failure("scroll hover fixtures missing")
        }
        model.selectedID = lastID
        let scrollToken = model.scrollToSelectionToken
        model.hoverScrollToStart(true)
        model.hoverScrollToStart(false)
        try await Task.sleep(for: AppModel.hoverActivationDelay + .milliseconds(100))
        guard model.scrollToSelectionToken == scrollToken, model.selectedID == lastID else {
            throw Failure("a brief return-to-start hover still scrolled")
        }
        model.hoverScrollToStart(true)
        for _ in 0..<50 where model.scrollToSelectionToken == scrollToken { try await Task.sleep(for: .milliseconds(20)) }
        guard model.scrollToSelectionToken != scrollToken, model.selectedID == firstID else {
            throw Failure("hovering return-to-start did not select the first card")
        }

        guard let pinned = model.clips.first(where: { $0.isHistoryPinned }),
              let ordinary = model.clips.first(where: { !$0.isHistoryPinned && !$0.isPinned }) else {
            throw Failure("single-click fixtures missing")
        }
        guard model.usesOnSingleClick(pinned), !model.usesOnSingleClick(ordinary) else {
            throw Failure("only pinned and favorite cards may be used by a single click")
        }
        var used: [String] = []
        let sharedAction = model.onUse
        defer { model.onUse = sharedAction; model.cancelSingleClickUse() }
        model.onUse = { clip, action, plain in
            guard !plain, action == .automatic else { return }
            used.append(clip.id)
        }
        let wait = AppModel.singleClickDelay + .milliseconds(200)
        model.useOnSingleClick(pinned)
        guard used.isEmpty else { throw Failure("single click pasted without its short wait") }
        try await Task.sleep(for: wait)
        guard used == [pinned.id] else { throw Failure("single click did not use the card") }

        used = []
        model.useOnSingleClick(pinned)
        model.useOnSingleClick(pinned) // double click: once, at once, on the still-open panel
        guard used == [pinned.id] else { throw Failure("double click did not use the card immediately") }
        try await Task.sleep(for: wait)
        guard used == [pinned.id] else { throw Failure("double click used the card twice") }

        used = []
        model.useOnSingleClick(pinned)
        model.cancelSingleClickUse() // the panel was dismissed while the click was still waiting
        try await Task.sleep(for: wait)
        guard used.isEmpty else { throw Failure("a dismissed panel still pasted") }

        model.useOnSingleClick(pinned)
        model.useOnSingleClick(ordinary) // a second card: the first click is withdrawn
        try await Task.sleep(for: wait)
        guard used == [ordinary.id] else { throw Failure("clicking another card did not replace the pending one") }
    }

    /// Drives the shelf views with in-process mouse events: a pinned card is used by one click, an
    /// ordinary card only gets selected, and the group tab still switches on click. Tab hover is
    /// wired with SwiftUI `onHover`, which only the window server's tracking events reach: its logic
    /// is checked at the model level above, and its wiring by the opt-in `verifyHoverTracking`.
    /// Nothing is posted to other applications.
    private static func verifyShelfGestures(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        model.collection = AppModel.historyCollection
        model.query = ""
        model.selectedID = nil
        await model.reload()
        guard let pinnedIndex = model.clips.firstIndex(where: { $0.isHistoryPinned }),
              let ordinaryIndex = model.clips.firstIndex(where: { !$0.isHistoryPinned && !$0.isPinned }) else {
            throw Failure("gesture fixtures missing")
        }
        let pinned = model.clips[pinnedIndex], ordinary = model.clips[ordinaryIndex]
        var used: [String] = []
        let sharedAction = model.onUse
        // The real panel is a non-activating NSPanel: its first click only makes it key, and a key
        // panel would take the user's keystrokes. A borderless window can neither become key nor be
        // seen (1 % alpha) or hit by a real click (ignoresMouseEvents), yet drives the same views.
        let window = shelfWindow(model: model, width: 1300)
        if let frame = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: frame.minX + 12, y: frame.minY + 12))
        }
        // SwiftUI exposes the scroll areas only while an assistive client is active; their frames
        // locate the tab row and the card area.
        let enhancedAttribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let enhanced = (NSApp.accessibilityAttributeValue(enhancedAttribute) as? NSNumber)?.boolValue ?? false
        NSApp.accessibilitySetValue(true, forAttribute: enhancedAttribute)
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            NSApp.accessibilitySetValue(enhanced, forAttribute: enhancedAttribute)
            model.onUse = sharedAction
            model.cancelSingleClickUse()
        }
        model.onUse = { clip, action, plain in
            used.append(!plain && action == .automatic ? clip.id : "unexpected card action")
        }
        try await Task.sleep(for: .milliseconds(600))

        // The tree exposes the scroll areas but not their content or the SwiftUI buttons, so the
        // targets come from the areas' frames: fixed-width cards follow the shelf padding, and the
        // toolbar buttons keep fixed spacing after the measured tab scroll area.
        // The first card is already at the leading limit. It should still support peeking.
        let cursor = NSEvent.mouseLocation
        let key = NSApp.keyWindow
        model.resetCardHover(at: cursor)
        model.hoverHistoryCard(pinned.id, at: NSPoint(x: cursor.x + 20, y: cursor.y))
        try await Task.sleep(for: .milliseconds(900))
        guard model.hoverFeedback.highlight?.id == pinned.id, model.hoverFeedback.previewID == nil, !model.canReturnFromHover else {
            throw Failure("stationary card preview started early or added a return step")
        }
        try await Task.sleep(for: .milliseconds(500))
        guard let peek = window.childWindows?.first, peek.ignoresMouseEvents, !peek.isKeyWindow,
              NSApp.keyWindow === key, peek.frame.minY >= window.frame.maxY,
              let contents = peek.contentView, model.hoverFeedback.previewID == pinned.id, used.isEmpty else {
            throw Failure("nonactivating hover preview was not attached above the shelf (id=\(model.hoverFeedback.previewID ?? "nil"), children=\(window.childWindows?.count ?? 0))")
        }
        print("Hover preview: \(peek.frame), clips: \(model.visibleClips.count)")
        try render(contents, to: directory.appendingPathComponent("shelf-hover-preview.png"))
        model.leaveHistoryCard(pinned.id)
        try await Task.sleep(for: .milliseconds(100))
        guard !peek.isVisible, peek.parent == nil, model.hoverFeedback.previewID == nil else {
            throw Failure("leaving a previewed card left an orphaned window")
        }
        model.resetCardHover()

        let (tabs, cards) = try scrollAreas(in: window)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        let selection = model.selectedID
        for (identifier, point) in [
            ("copy-current-date", copyCurrentDateCenter(in: tabs)),
            ("shelf-today", shelfTodayCenter(in: cards))
        ] {
            let change = model.pasteboard.changeCount
            let before = formatter.string(from: .now)
            click(point, in: window, count: 1)
            guard model.pasteboard.changeCount != change, let text = model.pasteboard.string(forType: .string),
                  text == before || text == formatter.string(from: .now),
                  ClipboardReader.read(model.pasteboard) == nil, model.toast?.contains(text) == true,
                  model.collection == AppModel.historyCollection, model.selectedID == selection, used.isEmpty else {
                throw Failure("date copy failed for \(identifier) at \(point)")
            }
        }
        guard let first = model.clips.first, let last = model.clips.last, first.id != last.id else {
            throw Failure("return-to-start click fixtures missing")
        }
        model.selectedID = last.id
        let clickScrollToken = model.scrollToSelectionToken
        let returnToStart = returnToStartCenter(in: tabs)
        click(returnToStart, in: window, count: 1)
        guard model.selectedID == first.id, model.scrollToSelectionToken != clickScrollToken else {
            throw Failure("clicking return-to-start at \(returnToStart) did not select the first card")
        }
        func cardCenter(_ index: Int) -> NSPoint {
            NSPoint(x: cards.minX + ShelfCardLayout.centerX(at: index), y: cards.midY)
        }
        let imagesTab = imagesTabCenter(in: tabs)
        click(imagesTab, in: window, count: 1)
        guard model.collection == AppModel.imagesCollection else {
            throw Failure("clicking the images tab at \(imagesTab) did not switch: collection=\(model.collection)")
        }
        model.collection = AppModel.historyCollection
        await model.reload()
        try await Task.sleep(for: .milliseconds(200))

        let wait = AppModel.singleClickDelay + .milliseconds(200)
        click(cardCenter(pinnedIndex), in: window, count: 1)
        guard model.selectedID == pinned.id, used.isEmpty else {
            throw Failure("pinned card: the first click selected \(model.selectedID ?? "nothing") and used \(used)")
        }
        try await Task.sleep(for: wait)
        guard used == [pinned.id] else { throw Failure("pinned card: a single click did not use it") }

        used = []
        click(cardCenter(pinnedIndex), in: window, count: 1)
        click(cardCenter(pinnedIndex), in: window, count: 2)
        guard used == [pinned.id] else { throw Failure("pinned card: a double click did not use it once") }
        try await Task.sleep(for: wait)
        guard used == [pinned.id] else { throw Failure("pinned card: a double click used it twice") }

        used = []
        click(cardCenter(ordinaryIndex), in: window, count: 1)
        try await Task.sleep(for: wait)
        guard model.selectedID == ordinary.id, used.isEmpty, window.isVisible else {
            throw Failure("ordinary card: a single click must only select (selected \(model.selectedID ?? "nothing"), used \(used))")
        }

        // Click the real overlay, not the selected card. It must not start the card body's delayed action.
        model.onUse = { clip, action, plain in
            used.append(!plain && action == .paste ? clip.id : "unexpected card action")
        }
        for (index, clip) in [(pinnedIndex, pinned), (ordinaryIndex, ordinary)] {
            used = []
            if clip.id == ordinary.id { model.useOnSingleClick(pinned) }
            let paste = pasteCenter(at: index, in: cards)
            click(paste, in: window, count: 1)
            guard used == [clip.id], model.selectedID == clip.id else {
                throw Failure("paste button at \(paste) did not immediately use the clicked card: \(used)")
            }
            try await Task.sleep(for: wait)
            guard used == [clip.id] else { throw Failure("paste button also triggered a delayed use: \(used)") }
        }
    }

    /// Real hover: an invisible shelf window is laid out away from the cursor, then moved so the
    /// target control crosses under the resting cursor. The window server reports that enter to
    /// SwiftUI; synthetic events cannot produce it. Opt-in through `PASTE2_HOVER_TRACKING=1`: the
    /// window briefly receives real clicks in its area and needs the cursor on screen.
    /// The cursor itself is never moved.
    private static func verifyHoverTracking(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        model.collection = "favorites"
        model.query = ""
        await model.reload()
        guard NSEvent.pressedMouseButtons == 0 else { throw Failure("a mouse button is held during the self-test") }
        let enhancedAttribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let enhanced = (NSApp.accessibilityAttributeValue(enhancedAttribute) as? NSNumber)?.boolValue ?? false
        NSApp.accessibilitySetValue(true, forAttribute: enhancedAttribute)
        let width: CGFloat = 1000
        let window = shelfWindow(model: model, width: width)
        defer {
            window.orderOut(nil)
            NSApp.accessibilitySetValue(enhanced, forAttribute: enhancedAttribute)
            model.hoverCollection(nil)
            model.hoverScrollToStart(false)
        }
        // Lay out off screen first. After SwiftUI has installed its tracking areas, moving this
        // measured window under the cursor produces the same enter event as a real mouse crossing.
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(600))
        let tab = historyTabCenter(in: try scrollAreas(in: window).tabs)
        window.ignoresMouseEvents = false

        func moveOffScreen() {
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        }
        func place(_ point: NSPoint, under cursor: NSPoint) {
            window.setFrameOrigin(NSPoint(x: cursor.x - point.x, y: cursor.y - point.y))
        }
        var historyHoverPassed = false
        for _ in 0..<3 {
            let cursor = NSEvent.mouseLocation
            place(tab, under: cursor)
            try await Task.sleep(for: .milliseconds(400))
            let placed = historyTabCenter(in: try scrollAreas(in: window).tabs)
            let onScreen = NSPoint(x: window.frame.minX + placed.x, y: window.frame.minY + placed.y)
            moveOffScreen()
            if model.collection == AppModel.historyCollection { historyHoverPassed = true; break }
            model.hoverCollection(nil)
            if NSEvent.mouseLocation != cursor { continue } // the cursor moved: try again under it
            // macOS keeps a window's top edge below the menu bar, so a cursor on or near the top of
            // the screen cannot have the target placed under it. That is a placement limit, not a
            // hover failure, and must not be reported as one.
            if abs(onScreen.x - cursor.x) > 1 || abs(onScreen.y - cursor.y) > 1 {
                throw Failure("the history tab could not be placed under the cursor (cursor \(cursor), tab \(onScreen)): the cursor is on the menu bar or within about 40 pt of the top edge; move it lower and rerun")
            }
            throw Failure("a resting cursor at \(cursor) over the history tab (placed at \(onScreen)) did not switch groups (collection=\(model.collection))")
        }
        guard historyHoverPassed else { throw Failure("the cursor kept moving; tab hover tracking could not be checked") }
        await model.reload()
        try await Task.sleep(for: .milliseconds(200))

        guard let first = model.clips.first, let last = model.clips.last, first.id != last.id else {
            throw Failure("hover scroll fixtures are missing")
        }
        model.selectedID = last.id
        let scrollToken = model.scrollToSelectionToken
        let returnToStart = returnToStartCenter(in: try scrollAreas(in: window).tabs)
        var scrollHoverPassed = false
        for _ in 0..<3 {
            let cursor = NSEvent.mouseLocation
            place(returnToStart, under: cursor)
            try await Task.sleep(for: .milliseconds(400))
            let placed = returnToStartCenter(in: try scrollAreas(in: window).tabs)
            let onScreen = NSPoint(x: window.frame.minX + placed.x, y: window.frame.minY + placed.y)
            moveOffScreen()
            if model.selectedID == first.id && model.scrollToSelectionToken > scrollToken { scrollHoverPassed = true; break }
            model.hoverScrollToStart(false)
            if NSEvent.mouseLocation != cursor { continue }
            if abs(onScreen.x - cursor.x) > 1 || abs(onScreen.y - cursor.y) > 1 {
                throw Failure("the return-to-start button could not be placed under the cursor (cursor \(cursor), button \(onScreen)): the cursor is on the menu bar or within about 40 pt of the top edge; move it lower and rerun")
            }
            throw Failure("a resting cursor at \(cursor) over return-to-start (placed at \(onScreen)) did not select the first card (selected=\(String(describing: model.selectedID)), first=\(first.id))")
        }
        guard scrollHoverPassed else { throw Failure("the cursor kept moving; return-to-start hover tracking could not be checked") }

        // Move the window, never the user's cursor. Simulate only the previous pointer position.
        try await Task.sleep(for: .milliseconds(200))
        guard let content = window.contentView, let scroll = cardsScrollView(in: content) else {
            throw Failure("missing hover tracking scroll view")
        }
        let cards = try scrollAreas(in: window).cards
        let center = ShelfCardLayout.centerX(at: 3)
        let cursor = NSEvent.mouseLocation
        model.resetCardHover(at: NSPoint(x: cursor.x - 20, y: cursor.y))
        place(NSPoint(x: cards.minX + center, y: cards.midY), under: cursor)
        try await Task.sleep(for: .milliseconds(250))
        guard abs(scroll.contentView.bounds.minX) < 1 else { throw Failure("card scrolled before hover delay") }
        try render(content, to: directory.appendingPathComponent("shelf-hover-tracking.png"))
        try await Task.sleep(for: .milliseconds(1100))
        moveOffScreen()
        guard abs(scroll.contentView.bounds.midX - center) < 1, model.selectedID == first.id,
              model.hoverFeedback.highlight?.id == model.visibleClips[3].id else {
            throw Failure("tracked hover did not settle on the fourth card: \(scroll.contentView.bounds), cursor moved: \(cursor != NSEvent.mouseLocation), bound scroll: \(model.cardScrollView === scroll)")
        }

        // Click the real back button, then exercise sibling actions on a single-click-to-use card.
        click(NSPoint(x: cards.maxX - 68, y: shelfTodayCenter(in: cards).y), in: window, count: 1)
        try await Task.sleep(for: .milliseconds(120))
        guard abs(scroll.contentView.bounds.minX) < 1, !model.canReturnFromHover, first.isHistoryPinned else {
            throw Failure("return button failed to restore the first pinned card")
        }
        let onUse = model.onUse
        let onConfirm = model.onConfirm
        defer {
            model.onUse = onUse
            model.onConfirm = onConfirm
            model.cancelSingleClickUse()
            model.resetCardHover(clearTrail: true)
        }
        var uses: [(id: String, action: ClipUse)] = []
        var confirmed: AppModel.Confirmation?
        model.onUse = { clip, action, _ in uses.append((clip.id, action)) }
        model.onConfirm = { request, finish in confirmed = request; finish(false) }
        let paste = pasteCenter(at: 0, in: cards)
        let trashX = paste.x - ClipCard.pasteWidth / 2 - ClipCard.actionGap - ClipCard.quickActionWidth / 2
        let copy = NSPoint(x: trashX - 4 * ClipCard.quickActionWidth, y: paste.y)
        place(paste, under: NSEvent.mouseLocation)
        try await Task.sleep(for: .milliseconds(180))
        guard model.hoverFeedback.dwell == nil else { throw Failure("targeting paste started card centering") }
        try render(content, to: directory.appendingPathComponent("shelf-hover-actions.png"))
        click(copy, in: window, count: 1)
        click(NSPoint(x: trashX, y: paste.y), in: window, count: 1)
        guard uses.map(\.action) == [.copy], confirmed == .deleteClip(first) else {
            throw Failure("hover controls overlapped paste: \(uses), confirmation=\(confirmed != nil)")
        }
        click(paste, in: window, count: 1)
        moveOffScreen()
        try await Task.sleep(for: AppModel.singleClickDelay + .milliseconds(150))
        guard uses.map(\.action) == [.copy, .paste], uses.allSatisfy({ $0.id == first.id }), model.selectedID == first.id else {
            throw Failure("pinned quick actions clicked through or missed: \(uses)")
        }
    }

    private static func pasteCenter(at index: Int, in cards: NSRect) -> NSPoint {
        let right = cards.minX + ShelfCardLayout.centerX(at: index) + ClipCard.width / 2
        return NSPoint(x: right - ClipCard.actionInset - ClipCard.pasteWidth / 2,
                       y: cards.maxY - 12 - ClipCard.headerHeight / 2)
    }

    /// A borderless window hosting the shelf: it can neither become key nor be seen (1 % alpha)
    /// nor, by default, be hit by a real click, yet drives the real views.
    private static func shelfWindow(model: AppModel, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: width, height: 380)),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        // Reach the cursor on whatever Space or full-screen app is active, like the real panel.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: ShelfView(model: model))
        return window
    }

    /// Window coordinates of the tab row and the card area. The tree exposes the scroll areas but
    /// not their content, so targets derive from these frames.
    private static func scrollAreas(in window: NSWindow) throws -> (tabs: NSRect, cards: NSRect) {
        let areas = collect(in: window, role: .scrollArea).map { window.convertFromScreen($0.accessibilityFrame()) }
        guard let tabs = areas.min(by: { $0.height < $1.height }), let cards = areas.max(by: { $0.height < $1.height }),
              tabs.height < 60, cards.height > 100 else {
            throw Failure("shelf tab row or card area is missing: \(areas.map { "\(Int($0.width))x\(Int($0.height))" })")
        }
        return (tabs, cards)
    }

    /// SwiftUI buttons are not exposed in the in-process accessibility tree. These positions use
    /// the measured tab scroll area plus the toolbar's fixed spacing: the date button is 91 pt wide
    /// and every toolbar item is 16 pt apart; icon buttons are 28 pt wide.
    private static func copyCurrentDateCenter(in tabs: NSRect) -> NSPoint {
        NSPoint(x: tabs.maxX + 16 + 45.5, y: tabs.midY)
    }

    private static func returnToStartCenter(in tabs: NSRect) -> NSPoint {
        NSPoint(x: tabs.maxX + 16 + 91 + 16 + 14, y: tabs.midY)
    }

    /// The title-row fixture is fixed to Chinese "剪贴板历史 · 6 项" followed by the date. Its
    /// center is near x 200; vertically it sits just above the measured card scroll area.
    private static func shelfTodayCenter(in cards: NSRect) -> NSPoint {
        NSPoint(x: 200, y: cards.maxY + 9)
    }

    /// "历史" is the first tab; "图片" is the second one and remains click-only.
    private static func historyTabCenter(in tabs: NSRect) -> NSPoint {
        NSPoint(x: tabs.minX + 38, y: tabs.midY)
    }

    private static func imagesTabCenter(in tabs: NSRect) -> NSPoint {
        NSPoint(x: tabs.minX + 115, y: tabs.midY)
    }

    private static func collect(in element: NSAccessibilityProtocol, role: NSAccessibility.Role) -> [NSAccessibilityProtocol] {
        var found: [NSAccessibilityProtocol] = []
        func walk(_ node: NSAccessibilityProtocol) {
            if node.accessibilityRole() == role { found.append(node) }
            for child in node.accessibilityChildren() ?? [] { if let next = child as? NSAccessibilityProtocol { walk(next) } }
        }
        walk(element)
        return found
    }

    private static func click(_ point: NSPoint, in window: NSWindow, count: Int) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: timestamp,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: timestamp,
                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 0)!
        window.sendEvent(down)
        window.sendEvent(up)
    }

    private static func verifyShelfReopening(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let history = try await model.store.clips().map(\.id)
        guard let board = model.boards.first else { throw Failure("reopen fixture has no board") }
        for group in [AppModel.imagesCollection, "favorites", board.id, AppModel.temporaryCollection] {
            model.collection = group
            model.query = "swift"
            await model.reload()
            await model.prepareForPresentation().value
            guard model.collection == AppModel.historyCollection, model.query.isEmpty, model.clips.map(\.id) == history else {
                throw Failure("reopening from \(group) did not restore history: collection=\(model.collection) query=\(model.query) kind=\(String(describing: model.kind)) clips=\(model.clips.count)/\(history.count) error=\(model.error ?? "nil")")
            }
        }

        guard let last = history.last, last != history.first else { throw Failure("history selection fixture is missing") }
        model.selectedID = last
        await model.prepareForPresentation().value
        guard model.selectedID == last else { throw Failure("reopening history moved selection to the first card") }

        let pins = model.clips.filter(\.isHistoryPinned).map(\.id)
        guard pins.count == 2, let link = model.clips.first(where: { $0.kind == .link }),
              let content = delegate.panel.contentView else { throw Failure("missing history search fixtures") }
        model.selectedID = pins.first
        model.query = "safari"
        await model.reload()
        guard model.visibleClips.map(\.id) == pins + [link.id], model.selectedID == link.id else {
            throw Failure("history search lost pins or selected a nonmatching pin")
        }
        try await Task.sleep(for: .milliseconds(200))
        try render(content, to: directory.appendingPathComponent("shelf-search.png"))
        await model.prepareForPresentation().value
        guard model.query.isEmpty, model.clips.map(\.id) == history else { throw Failure("history search survived reopening") }
        try await Task.sleep(for: .milliseconds(200))
        try render(content, to: directory.appendingPathComponent("shelf-reopened.png"))

        model.query = "no-such-history-item"
        await model.reload()
        guard model.visibleClips.map(\.id) == pins, model.selected == nil else {
            throw Failure("unmatched history search lost pins or selected an unrelated card")
        }
        model.query = "swift"
        await model.prepareForPresentation().value
        guard model.query.isEmpty, model.clips.map(\.id) == history else { throw Failure("pending search survived reopening") }

        model.query = "swift"
        model.selectContentKind(.code)
        await model.reload()
        guard model.clips.count == 1, model.clips[0].kind == .code, let selectedID = model.selectedID else {
            throw Failure("history search ignored the type filter")
        }
        let refresh = model.refreshToken, focus = model.focusSearchToken, scroll = model.scrollToSelectionToken
        await model.prepareForPresentation().value
        guard model.collection == AppModel.historyCollection, model.query.isEmpty, model.kind == .code,
              model.selectedID == selectedID, model.refreshToken == refresh + 1, model.focusSearchToken == focus,
              model.scrollToSelectionToken == scroll else { throw Failure("reopening reset the current history view") }
        model.selectContentKind(nil)
    }

    private static func verifySearchActions(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        await model.reload()
        guard let link = model.clips.first(where: { $0.kind == .link }),
              let content = delegate.panel.contentView else { throw Failure("missing search test card") }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], characters: String = "") -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: delegate.panel.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            return delegate.handleKey(event)
        }
        func screenshot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(250))
            try render(content, to: directory.appendingPathComponent(name + ".png"))
        }
        let previous = model.onUse
        defer { model.onUse = previous }
        var used: [String] = []
        model.onUse = { clip, action, plain in
            used.append(action == .paste ? clip.id + (plain ? "-plain" : "") : "unexpected use")
        }
        model.selectedID = model.clips.first?.id
        model.query = "safari"
        guard key(36, .shift), used.isEmpty else { throw Failure("Return used an obsolete result") }
        for _ in 0..<100 where used.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        guard used == [link.id + "-plain"], key(126), model.selectedID == link.id,
              model.searchSummary == "匹配 1 项 · 置顶 2 项" else { throw Failure("Return or arrow skipped the match") }
        model.query = "swift"
        guard key(36) else { throw Failure("Return was not handled") }
        delegate.hideShelf()
        await model.reload()
        guard used.count == 1 else { throw Failure("hidden shelf submitted a pending result") }

        model.query = "absent-fixture"
        await model.reload()
        guard key(125), key(36), model.selectedID == nil, used.count == 1,
              model.searchSummary.contains("没有匹配结果") else { throw Failure("no-match search used a pin") }
        try await screenshot("search-empty")
        delegate.panel.setContentSize(NSSize(width: 900, height: 380))
        model.query = ""
        model.searchFor("@com.apple")
        await model.reload()
        model.selectedID = link.id
        try await Task.sleep(for: .milliseconds(200))
        guard let scroll = cardsScrollView(in: content) else { throw Failure("missing search scroll area") }
        scroll.contentView.scroll(to: NSPoint(x: 45, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        guard abs(scroll.contentView.bounds.minX - 45) < 1 else { throw Failure("search did not scroll") }
        await model.prepareForPresentation().value
        model.scrollToStart()
        try await Task.sleep(for: .milliseconds(150))
        guard key(126, .command) else { throw Failure("restore shortcut missing") }
        await model.reload()
        try await Task.sleep(for: .milliseconds(200))
        guard model.query == "@com.apple", model.selectedID == link.id,
              abs(scroll.contentView.bounds.minX - 45) < 1 else { throw Failure("search position was lost") }
        delegate.panel.setContentSize(NSSize(width: 1300, height: 380))
        model.showTimeline(around: link)
        await model.reload()
        guard model.aroundID == link.id, model.selectedID == link.id, !model.canReorderHistory,
              model.clips.map(\.lastCopied) == model.clips.map(\.lastCopied).sorted(by: >) else {
            throw Failure("timeline did not anchor in chronological order")
        }
        try await screenshot("search-timeline")
        model.leaveTimeline()
        await model.reload()
        guard model.aroundID == nil, model.query == "@com.apple", model.selectedID == link.id else {
            throw Failure("timeline did not return to search")
        }
        model.searchFor("@=" + link.sourceBundleID)
        await model.reload()
        guard model.selectedID == link.id, model.clips.filter(model.matchesSearch).count == 1 else {
            throw Failure("current application filter did not replace the previous source")
        }
        let text = String(repeating: "介绍段落\n", count: 2000) + "开发环境的服务器地址\n数据库连接已更新"
        let id = try await model.store.capture(.init(payload: ClipboardReader.textPayload(text), kind: .text,
                                                     text: text, title: "部署笔记", sourceName: "备忘录"))
        model.query = "fwq"
        await model.reload()
        guard model.selectedID == id else { throw Failure("pinyin search did not select the late match") }
        try await screenshot("search-highlight")
        try await model.store.delete(id)
        await model.prepareForPresentation().value
        let field = NSTextView(frame: .zero)
        content.addSubview(field)
        defer { delegate.panel.makeFirstResponder(nil); field.removeFromSuperview() }
        field.string = "a old b"
        field.setSelectedRange(NSRange(location: 2, length: 3))
        model.pasteboard.clearContents()
        model.pasteboard.setString("  微信 \n 地址\t", forType: .string)
        guard delegate.panel.makeFirstResponder(field), key(9, .command, characters: "v"),
              field.string == "a 微信 地址 b" else { throw Failure("search paste did not normalize and replace selection") }
    }

    private static func verifyCloudSyncWiring(directory: URL) async throws {
        let suite = "local.paste2.cloud-self-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let preferences = Preferences(defaults: defaults, syncCodeStorage: .memory())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try HistoryStore()
        let board = NSPasteboard(name: .init(suite))
        let model = AppModel(store: store, preferences: preferences, pasteboard: board,
                             networkDiscovery: false, automaticCloudSync: false,
                             batteryMonitor: BatteryMonitor(read: { .noBattery }), notificationEnvironment: .isolated,
                             speechEnvironment: .isolated)
        defer {
            model.stopServices(); board.releaseGlobally(); defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        guard !preferences.iCloudSyncEnabled, preferences.iCloudFolderBookmark == nil else { throw Failure("cloud must default to off") }
        try preferences.selectICloudDirectory(folder)
        preferences.iCloudSyncEnabled = true
        let restored = Preferences(defaults: defaults, syncCodeStorage: .memory())
        guard restored.iCloudSyncEnabled, restored.iCloudSyncScope == preferences.iCloudSyncScope,
              try restored.iCloudDirectory()?.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath() else {
            throw Failure("cloud preferences did not survive reloading")
        }
        model.startServices()
        guard model.iCloudSync.groupID == preferences.iCloudSyncScope, model.lanSync.group == nil else { throw Failure("cloud did not start independently") }
        board.clearContents(); board.setString("cloud capture fixture", forType: .string)
        model.monitor.poll()
        var count = 0
        for _ in 0..<100 {
            count = try await store.syncBatch(groupID: preferences.iCloudSyncScope, after: 0, deviceName: "Fixture").records.count
            if count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard count == 1 else { throw Failure("monitor capture missed the cloud outbox") }
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data("history copy fixture".utf8)])])
        model.didCopyHistory(payload, sourceBundleID: "fixture", sourceName: "Fixture", plainText: false)
        for _ in 0..<100 {
            count = try await store.syncBatch(groupID: preferences.iCloudSyncScope, after: 0, deviceName: "Fixture").records.count
            if count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard count == 2 else { throw Failure("cloud-only history copy missed the shared queue") }
        let change = board.changeCount
        await model.iCloudSync.synchronize()?.value
        guard model.iCloudSync.lastError == nil, board.changeCount == change else { throw Failure("cloud changed the clipboard or failed to publish") }
        let view = NSHostingView(rootView: SettingsView(model: model, preferences: preferences, isSelfTest: true))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.appearance = NSAppearance(named: .aqua)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try render(view, to: directory.appendingPathComponent("settings-cloud.png"))
        let details = NSHostingView(rootView: Form {
            Section("iCloud 同步状态") {
                ICloudSyncSettingsView(preferences: preferences, sync: model.iCloudSync, initiallyExpanded: true)
            }
        }.formStyle(.grouped).frame(width: 550, height: 540))
        window.contentView = details
        details.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try render(details, to: directory.appendingPathComponent("settings-cloud-details.png"))
        window.close()
        model.togglePause()
        guard model.iCloudSync.groupID == nil else { throw Failure("pause left cloud active") }
        board.clearContents(); board.setString("do not sync paused copy", forType: .string)
        model.monitor.poll()
        model.togglePause()
        model.monitor.poll()
        let batch = try await store.syncBatch(groupID: preferences.iCloudSyncScope, after: 0, deviceName: "Fixture")
        guard batch.records.count == 2 else { throw Failure("paused copy entered cloud history") }
        model.stopServices()
        guard model.iCloudSync.groupID == nil else { throw Failure("stop left cloud active") }
    }

    private static func verifyLANSyncWiring() async throws {
        let suite = "local.paste2.sync-self-test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let secrets = SyncCodeStorage.memory()
        let preferences = Preferences(defaults: defaults, syncCodeStorage: secrets)
        let store = try HistoryStore()
        let board = NSPasteboard(name: .init(suite))
        let model = AppModel(store: store, preferences: preferences, pasteboard: board, networkDiscovery: false,
                             batteryMonitor: BatteryMonitor(read: { .noBattery }), notificationEnvironment: .isolated,
                             speechEnvironment: .isolated)
        defer { model.stopServices(); board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        guard !preferences.lanSyncEnabled, preferences.lanSyncUpdatesClipboard, LANSyncService.interval == 60 else {
            throw Failure("sync defaults are incorrect")
        }
        preferences.lanSyncEnabled = true
        preferences.excludedApps = ""
        model.monitor.excludedApps = []
        model.startServices()
        let group = try LANSyncGroup(code: preferences.lanSyncCode)
        guard model.lanSync.group == group else { throw Failure("sync did not start") }
        board.clearContents(); board.setString("LAN monitor fixture", forType: .string)
        model.monitor.poll()
        for _ in 0..<100 {
            if try await store.syncBatch(groupID: group.id, after: 0, deviceName: "Test").records.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let first = try await store.syncBatch(groupID: group.id, after: 0, deviceName: "Test")
        guard first.records.count == 1 else { throw Failure("capture did not reach sync outbox") }
        model.togglePause()
        guard model.lanSync.group == nil else { throw Failure("pause did not stop sync") }
        board.clearContents(); board.setString("private paused fixture", forType: .string)
        model.monitor.poll()
        model.togglePause(); model.monitor.poll()
        guard try await store.stats().count == 1 else { throw Failure("paused content was replayed") }
        model.didCopyHistory(first.records[0].payload, sourceBundleID: "", sourceName: "Test", plainText: true)
        for _ in 0..<100 {
            if try await store.syncBatch(groupID: group.id, after: first.cursor, deviceName: "Test").records.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard try await store.syncBatch(groupID: group.id, after: first.cursor, deviceName: "Test").records.count == 1 else {
            throw Failure("history card copy did not reach sync outbox")
        }
        let reopened = Preferences(defaults: defaults, syncCodeStorage: secrets)
        guard reopened.lanSyncEnabled && reopened.lanSyncCode == preferences.lanSyncCode else {
            throw Failure("sync preferences did not persist")
        }
        let folder = Pinboard(name: "Remote removal fixture")
        try await store.saveBoard(folder)
        model.collection = folder.id
        await model.reload()
        try await store.deleteBoard(folder.id)
        await model.lanSync.onImport?()
        guard model.collection == "history", model.currentBoard == nil, model.clips.count == 1 else {
            throw Failure("remote board deletion left a stale selected collection")
        }
    }

    private static func verifyHistoryReordering(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let original = model.clips.map(\.id)
        guard let source = original.last, let target = original.first, original.count > 2 else {
            throw Failure("reorder fixtures missing")
        }
        guard let content = delegate.panel.contentView else { throw Failure("reorder view missing") }
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        guard let scroll = cardsScrollView(in: content) else { throw Failure("reorder scroll view missing") }
        model.selectedID = source
        for _ in 0..<50 {
            if scroll.contentView.bounds.minX > 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard scroll.contentView.bounds.minX > 1 else {
            throw Failure("reorder fixture did not scroll to the selected last card")
        }
        var indicator: Bool?
        let drop = HistoryClipDropDelegate(model: model, targetID: target,
            dropAfter: Binding(get: { indicator }, set: { indicator = $0 }))
        let left = CGPoint(x: 10, y: 30)
        let right = CGPoint(x: ClipCard.width - 10, y: 30)
        model.draggedClipID = source
        let provider = HistoryClipDropDelegate.provider(for: source)
        let boardValue = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            provider.loadObject(ofClass: NSString.self) { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value as? String ?? "") }
            }
        }
        guard boardValue == source else { throw Failure("reordering broke the board drag representation") }
        drop.updateIndicator(at: left)
        guard indicator == false else { throw Failure("leading insertion indicator missing") }
        drop.updateIndicator(at: right)
        guard indicator == true, model.clips.map(\.id) == original else { throw Failure("hover reordered history before drop") }
        model.draggedClipID = nil // A cancelled drag must leave storage untouched.
        drop.updateIndicator(at: left)
        guard indicator == nil, try await model.store.clips().map(\.id) == original else { throw Failure("cancel changed history") }
        model.draggedClipID = source
        guard !drop.performDrop(providers: [NSItemProvider(object: source as NSString)], at: left),
              !drop.performDrop(providers: [provider, provider], at: left) else { throw Failure("unrelated/multiple drops accepted") }

        // Decode through SwiftUI's real provider path and wait for both the reload and native scroll.
        func dropAndWait(_ destination: HistoryClipDropDelegate, at point: CGPoint, expected: [String], atStart: Bool) async throws {
            model.draggedClipID = source
            let refresh = model.refreshToken
            guard destination.performDrop(providers: [provider], at: point) else { throw Failure("history drop rejected") }
            func isVisible() -> Bool {
                if atStart { return abs(scroll.contentView.bounds.minX) < 1 }
                guard let document = scroll.documentView else { return false }
                return abs(document.bounds.maxX - scroll.contentView.bounds.maxX) < 1
            }
            for _ in 0..<200 {
                if model.refreshToken != refresh && isVisible() { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard model.clips.map(\.id) == expected, model.selectedID == source,
                  model.draggedClipID == nil, indicator == nil, isVisible() else {
                throw Failure("drop failed to reorder, select or reveal the moved card")
            }
        }
        let moved = [source] + original.dropLast()
        try await dropAndWait(drop, at: left, expected: moved, atStart: true)
        let originalUse = model.onUse
        defer { model.onUse = originalUse }
        var usedID: String?
        model.onUse = { clip, _, _ in usedID = clip.id }
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: delegate.panel.windowNumber, context: nil, characters: "1", charactersIgnoringModifiers: "1",
            isARepeat: false, keyCode: 18)!
        guard delegate.handleKey(key), usedID == source else { throw Failure("command-1 ignored reordered history") }
        try render(content, to: directory.appendingPathComponent("history-reordered.png"))

        let trailingDrop = HistoryClipDropDelegate(model: model, targetID: original[original.count - 2], dropAfter: .constant(nil))
        try await dropAndWait(trailingDrop, at: right, expected: original, atStart: false)
        // Repeat the same already-selected card's round trip to catch stale lazy-layout anchors.
        for _ in 0..<5 {
            try await dropAndWait(drop, at: left, expected: moved, atStart: true)
            try await dropAndWait(trailingDrop, at: right, expected: original, atStart: false)
        }

        model.draggedClipID = source
        guard drop.performDrop(providers: [HistoryClipDropDelegate.provider(for: target)], at: left) else {
            throw Failure("invalid-payload fixture did not start")
        }
        for _ in 0..<200 {
            if model.draggedClipID == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard model.draggedClipID == nil, try await model.store.clips().map(\.id) == original else {
            throw Failure("mismatched drag payload changed history")
        }
        model.draggedClipID = source
        model.query = "changed during drag"
        guard !drop.performDrop(providers: [provider], at: left) else { throw Failure("drop crossed filter change") }
        model.query = ""
        model.collection = "favorites"
        await model.reload()
        guard !model.canReorderHistory else { throw Failure("history drop leaked into favorites") }
        model.collection = "history"
        await model.reload()
        guard model.clips.map(\.id) == original, model.error == nil else { throw Failure("reorder actions reported an error") }
    }

    private static func verifyHistoryPins(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let originalOrder = model.clips.map(\.id)
        guard let code = model.clips.first(where: { $0.kind == .code }),
              let note = model.clips.first(where: { $0.kind == .text }) else { throw Failure("pin fixtures missing") }
        await model.toggleHistoryPin(code).value
        guard model.clips.first?.id == code.id, model.selected?.isHistoryPinned == true else {
            throw Failure("history pin action did not reorder and select the card")
        }
        await model.toggleHistoryPin(note).value
        guard model.clips.prefix(2).map(\.id) == [note.id, code.id], model.pinnedCount == 2 else {
            throw Failure("multiple history pins changed favorites or pin priority")
        }
        guard let link = model.clips.first(where: { $0.kind == .link }) else { throw Failure("pin collapse fixture missing") }
        await model.toggleHistoryPin(link).value
        guard model.clips.prefix(3).map(\.id) == [link.id, note.id, code.id] else {
            throw Failure("third history pin did not stay with the pinned group")
        }
        let storedCount = model.clips.count
        let storedIDs = model.clips.map(\.id)
        let ordinary = storedIDs.dropFirst(3)
        guard model.historyPinsCollapsed, model.canToggleHistoryPins, model.hiddenHistoryPinCount == 1,
              model.visibleClips.map(\.id) == [link.id, note.id] + ordinary,
              model.clips.map(\.id) == storedIDs, model.clips.count == storedCount else {
            throw Failure("history pins do not start collapsed")
        }
        model.query = "swift"
        await model.reload()
        guard model.visibleClips.map(\.id) == [link.id, note.id, code.id], model.selectedID == code.id,
              !model.canToggleHistoryPins else { throw Failure("collapse hid a matching history pin") }
        await model.prepareForPresentation().value
        guard model.historyPinsCollapsed, model.hiddenHistoryPinCount == 1 else {
            throw Failure("clearing search did not restore collapsed pins")
        }
        model.selectedID = code.id
        model.toggleHistoryPinsCollapsed()
        model.toggleHistoryPinsCollapsed()
        guard model.selectedID == note.id else { throw Failure("collapsed selection did not stay on a visible pin") }
        model.moveSelection(1)
        guard model.selectedID == ordinary.first else {
            throw Failure("arrow key entered a collapsed history pin")
        }
        guard model.historyMoveTarget(for: note.id, offset: 1) == nil,
              model.historyMoveTarget(for: link.id, offset: 1) == note.id else {
            throw Failure("collapsed pin move target left the visible pin group")
        }
        let collapseUse = model.onUse
        var collapseUsedID: String?
        model.onUse = { clip, _, _ in collapseUsedID = clip.id }
        let thirdKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: delegate.panel.windowNumber, context: nil, characters: "3", charactersIgnoringModifiers: "3",
            isARepeat: false, keyCode: 20)!
        guard delegate.handleKey(thirdKey), collapseUsedID == ordinary.first else {
            throw Failure("command-3 used a collapsed history pin")
        }
        model.onUse = collapseUse
        model.toggleHistoryPinsCollapsed()
        model.selectedID = code.id
        await model.reload()
        guard !model.historyPinsCollapsed, model.visibleClips.map(\.id) == storedIDs else {
            throw Failure("refreshing the open shelf collapsed the expanded pins")
        }
        guard let content = delegate.panel.contentView else { throw Failure("history pin view missing") }
        try await Task.sleep(for: .milliseconds(200))
        try render(content, to: directory.appendingPathComponent("history-pins-expanded.png"))
        delegate.hideShelf()
        await model.prepareForPresentation().value
        guard model.historyPinsCollapsed, model.selectedID == note.id,
              model.visibleClips.map(\.id) == [link.id, note.id] + ordinary else {
            throw Failure("reopening history did not collapse pins and select a visible card")
        }
        try await Task.sleep(for: .milliseconds(200))
        try render(content, to: directory.appendingPathComponent("history-pins-reopened.png"))
        model.toggleHistoryPinsCollapsed()
        model.collection = AppModel.imagesCollection
        await model.reload()
        await model.prepareForPresentation().value
        guard model.historyPinsCollapsed, model.hiddenHistoryPinCount == 1, model.clips.map(\.id) == storedIDs else {
            throw Failure("reopening from images did not collapse history pins in their original order")
        }
        guard let pinnedLink = model.clips.first(where: { $0.id == link.id }) else {
            throw Failure("pinned link disappeared before restore")
        }
        await model.toggleHistoryPin(pinnedLink).value
        guard model.clips.prefix(2).map(\.id) == [note.id, code.id], !model.canToggleHistoryPins else {
            throw Failure("pin collapse test did not restore the two-pin history")
        }
        let text = "New copy after history pins"
        let draft = CaptureDraft(payload: .init(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)])]),
                                 kind: .text, text: text, title: text)
        let fresh = try await model.store.capture(draft)
        await model.reload()
        guard model.clips.prefix(3).map(\.id) == [note.id, code.id, fresh] else {
            throw Failure("new capture displaced history pins")
        }
        try await model.store.delete(fresh)
        guard let pinnedNote = model.clips.first(where: { $0.id == note.id }),
              let pinnedCode = model.clips.first(where: { $0.id == code.id }) else { throw Failure("pinned cards missing") }
        await model.toggleHistoryPin(pinnedNote).value
        guard model.clips.first?.id == code.id else { throw Failure("unpin did not reveal the remaining pin") }
        await model.toggleHistoryPin(pinnedCode).value
        guard model.clips.map(\.id) == originalOrder else { throw Failure("unpin did not restore copy-time ordering") }
        await model.toggleHistoryPin(code).value
        await model.toggleHistoryPin(note).value

        // Exercise the existing shortcut routing without writing to the system pasteboard.
        let originalUse = model.onUse
        defer { model.onUse = originalUse }
        var usedID: String?
        model.onUse = { clip, _, _ in usedID = clip.id }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                     windowNumber: delegate.panel.windowNumber, context: nil,
                                     characters: "1", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18)!
        guard delegate.handleKey(event), usedID == note.id else { throw Failure("command-1 did not use the first history pin") }
        guard model.error == nil else { throw Failure("pin actions reported an error") }
    }

    private static func cardsScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.frame.height > 150 { return scroll }
        return view.subviews.lazy.compactMap { cardsScrollView(in: $0) }.first
    }

    private static func verifyScrollToStart(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        delegate.panel.setContentSize(NSSize(width: 1000, height: 380))
        delegate.panel.appearance = NSAppearance(named: .aqua)
        guard let content = delegate.panel.contentView, let first = model.clips.first else {
            throw Failure("scroll fixtures missing")
        }
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        guard let scroll = cardsScrollView(in: content) else { throw Failure("cards scroll view missing") }
        model.moveSelection(model.clips.count)
        try await Task.sleep(for: .milliseconds(250))
        guard scroll.contentView.bounds.minX > 1 else { throw Failure("selection did not scroll the cards") }
        try render(content, to: directory.appendingPathComponent("shelf-scrolled.png"))

        // The selected first card must be reachable again after scrolling away without changing selection.
        for keyCode: UInt16? in [nil, 115, 123] {
            if let keyCode {
                scroll.contentView.scroll(to: NSPoint(x: 300, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                guard scroll.contentView.bounds.minX > 1, model.selectedID == first.id else {
                    throw Failure("manual scroll fixture changed selection or failed to move")
                }
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                            modifierFlags: keyCode == 123 ? [.command] : [], timestamp: 0,
                                            windowNumber: delegate.panel.windowNumber, context: nil,
                                            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
                guard delegate.handleKey(event) else { throw Failure("return-to-start shortcut was not handled") }
            } else {
                model.scrollToStart()
            }
            for _ in 0..<50 {
                if abs(scroll.contentView.bounds.minX) < 1 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard model.selectedID == first.id, abs(scroll.contentView.bounds.minX) < 1 else {
                throw Failure("return-to-start did not reveal and select the first card")
            }
        }
        try render(content, to: directory.appendingPathComponent("shelf-start.png"))
    }

    private static func verifyHistoryCardHover(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        guard let content = delegate.panel.contentView, let scroll = cardsScrollView(in: content),
              model.cardScrollView === scroll, model.visibleClips.count >= 5 else {
            throw Failure("history card hover fixture missing")
        }
        let selected = model.selectedID
        let cards = model.visibleClips
        let cursor = NSEvent.mouseLocation
        let moved = NSPoint(x: cursor.x + 20, y: cursor.y)
        let viewport = scroll.contentView
        let center = ShelfCardLayout.centerX(at: 3)
        defer { model.resetCardHover() }

        model.resetCardHover(at: cursor)
        model.hoverHistoryCard(cards[3].id, at: moved)
        model.leaveHistoryCard(cards[3].id)
        try await Task.sleep(for: .milliseconds(550))
        guard abs(viewport.bounds.minX) < 1 else { throw Failure("leaving a card did not cancel hover") }

        model.hoverHistoryCard(cards[2].id, at: moved)
        try await Task.sleep(for: .milliseconds(200))
        model.hoverHistoryCard(cards[3].id, at: moved)
        model.leaveHistoryCard(cards[2].id) // an old exit must not cancel the new target
        try await Task.sleep(for: .milliseconds(350))
        guard abs(viewport.bounds.minX) < 1, model.hoverFeedback.dwell?.id == cards[3].id else {
            throw Failure("history hover lost progress or fired before 500 ms")
        }
        try render(content, to: directory.appendingPathComponent("shelf-hover-progress.png"))
        model.hoverHistoryCard(cards[3].id, at: moved) // movement inside the same card keeps the deadline
        var previousX = viewport.bounds.minX
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(20))
            if viewport.bounds.midX < center - 1, model.hoverFeedback.highlight != nil {
                throw Failure("hover highlight started before the card settled")
            }
            guard viewport.bounds.minX >= previousX, viewport.bounds.midX <= center + 1 else {
                throw Failure("card hover reversed direction or overshot the center")
            }
            previousX = viewport.bounds.minX
        }
        guard abs(viewport.bounds.midX - center) < 1, model.selectedID == selected else {
            throw Failure("history hover did not center the fourth card without selecting it: \(viewport.bounds), expected center \(center)")
        }
        guard let highlight = model.hoverFeedback.highlight, highlight.id == cards[3].id else {
            throw Failure("the centered card did not receive the highlight")
        }
        func waitForHighlightTime(_ seconds: TimeInterval) async throws {
            try await Task.sleep(for: .seconds(max(0, seconds - Date.now.timeIntervalSince(highlight.start))))
        }
        model.hoverHistoryCard(cards[4].id, at: NSEvent.mouseLocation)
        try await waitForHighlightTime(0.33)
        try render(content, to: directory.appendingPathComponent("shelf-hover-centered.png"))
        try await waitForHighlightTime(0.67)
        try render(content, to: directory.appendingPathComponent("shelf-hover-dim.png"))
        try await waitForHighlightTime(1)
        guard abs(viewport.bounds.midX - center) < 1, model.hoverFeedback.previewID == nil else {
            throw Failure("stationary cursor caused another scroll or an unrelated preview")
        }
        // Following the moving card with the pointer must not restart or cut short the pulse.
        model.hoverHistoryCard(cards[3].id, at: moved)
        try await waitForHighlightTime(1.67)
        try render(content, to: directory.appendingPathComponent("shelf-hover-last-pulse.png"))
        try await waitForHighlightTime(1.85)
        guard model.hoverFeedback.highlight?.id == cards[3].id, model.hoverFeedback.highlight?.start == highlight.start,
              model.hoverFeedback.previewID == cards[3].id else {
            throw Failure("following the card changed or cut short its highlight")
        }
        try await waitForHighlightTime(2.15)
        guard model.hoverFeedback.highlight == nil, model.selectedID == selected else {
            throw Failure("hover highlight did not restore the original selection and border")
        }
        try render(content, to: directory.appendingPathComponent("shelf-hover-restored.png"))
        let option = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .option, timestamp: 0,
                                      windowNumber: delegate.panel.windowNumber, context: nil,
                                      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!
        guard delegate.filterShelfPointerEvent(option) != nil, model.hoverFeedback.previewID == nil else {
            throw Failure("Option did not close the hover preview")
        }

        // Replace an active highlight. Its original expiry must not clear the next card.
        model.hoverHistoryCard(cards[2].id, at: moved)
        try await Task.sleep(for: .milliseconds(900))
        guard model.hoverFeedback.highlight?.id == cards[2].id else { throw Failure("second hover was not highlighted") }
        model.hoverHistoryCard(cards[3].id, at: moved)
        try await Task.sleep(for: .seconds(2))
        guard model.hoverFeedback.highlight?.id == cards[3].id, model.selectedID == selected else {
            throw Failure("new hover did not outlive the previous highlight")
        }
        for index in [2, 3, 0] {
            guard model.canReturnFromHover else { throw Failure("missing hover return step") }
            model.returnFromHover()
            try await Task.sleep(for: .milliseconds(50))
            let x = max(0, ShelfCardLayout.centerX(at: index) - viewport.bounds.width / 2)
            guard abs(viewport.bounds.minX - x) < 1, model.selectedID == selected,
                  model.hoverFeedback.highlight == nil, model.hoverFeedback.previewID == nil else {
                throw Failure("return to card \(index) moved selection or left stale feedback: \(viewport.bounds)")
            }
        }
        guard !model.canReturnFromHover else { throw Failure("hover return added extra steps") }

        model.hoverHistoryCard(cards[1].id, at: moved)
        viewport.scroll(to: NSPoint(x: 150, y: 0))
        scroll.reflectScrolledClipView(viewport)
        try await Task.sleep(for: .milliseconds(750))
        guard abs(viewport.bounds.minX - 150) < 1 else { throw Failure("hover overrode manual scrolling") }

        model.hoverHistoryCard(cards[3].id, at: moved)
        for _ in 0..<90 where viewport.bounds.minX <= 150 { try await Task.sleep(for: .milliseconds(10)) }
        guard viewport.bounds.minX > 150 else { throw Failure("pointer movement did not re-arm hover") }
        print("History hover: interrupted at x=\(viewport.bounds.minX), target x=\(center - viewport.bounds.width / 2)")
        model.scrollToStart()
        try await Task.sleep(for: .milliseconds(300))
        guard abs(viewport.bounds.minX) < 1, model.hoverFeedback.highlight == nil else {
            throw Failure("hover animation or highlight overrode Home: \(viewport.bounds)")
        }

        try await verifyHoverOptions(delegate: delegate, scroll: scroll, directory: directory)
    }

    private static func verifyHoverOptions(delegate: AppDelegate, scroll: NSScrollView, directory: URL) async throws {
        let model = delegate.model
        let cards = model.visibleClips
        let viewport = scroll.contentView
        let cursor = NSEvent.mouseLocation
        let moved = NSPoint(x: cursor.x + 20, y: cursor.y)
        let suite = "local.paste2.hover.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = SyncCodeStorage.memory()
        let saved = Preferences(defaults: defaults, syncCodeStorage: memory)
        saved.hoverCenterEnabled = false
        saved.hoverDelayMS = 800
        saved.hoverPulseEnabled = false
        saved.hoverPreviewEnabled = false
        saved.hoverEdgeScrollEnabled = true
        let restored = Preferences(defaults: defaults, syncCodeStorage: memory)
        guard !restored.hoverCenterEnabled, restored.hoverDelayMS == 800, !restored.hoverPulseEnabled,
              !restored.hoverPreviewEnabled, restored.hoverEdgeScrollEnabled else { throw Failure("hover options did not persist") }
        let prefs = model.preferences
        let use = model.onUse
        defer {
            model.onUse = use
            prefs.hoverCenterEnabled = true
            prefs.hoverDelayMS = 500
            prefs.hoverPulseEnabled = true
            prefs.hoverPreviewEnabled = true
            prefs.hoverEdgeScrollEnabled = false
            model.scrollToStart()
        }
        prefs.hoverDelayMS = 300
        model.hoverHistoryCard(cards[3].id, at: moved)
        model.hoverHistoryCard(cards[3].id, at: NSPoint(x: moved.x + 100, y: moved.y))
        guard model.hoverFeedback.dwell == nil else { throw Failure("fast pass left an active progress ring") }
        try await Task.sleep(for: .milliseconds(120))
        guard model.hoverFeedback.dwell?.duration == 0.3 else { throw Failure("settling after a fast pass did not rearm") }
        prefs.hoverCenterEnabled = false
        model.hoverHistoryCard(cards[3].id, at: moved)
        try await Task.sleep(for: .milliseconds(400))
        guard abs(viewport.bounds.minX) < 1, model.hoverFeedback.dwell == nil else { throw Failure("disabled hover still moved") }
        prefs.hoverCenterEnabled = true
        let target = ShelfCardLayout.centerX(at: 3) - viewport.bounds.width / 2
        ShelfCardLayout.reveal(0, in: scroll, restoring: target - 8)
        model.hoverHistoryCard(cards[3].id, at: moved)
        try await Task.sleep(for: .milliseconds(600))
        guard abs(viewport.bounds.minX - target + 8) < 1, model.hoverFeedback.highlight?.id == cards[3].id,
              !model.canReturnFromHover else { throw Failure("near-center hover nudged the card") }
        var used: String?
        model.onUse = { clip, _, _ in used = clip.id }
        model.useSelected(.paste)
        let right = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: delegate.panel.windowNumber, context: nil,
                                     characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
        guard delegate.handleKey(right), used == cards[0].id, model.selectedID == cards[4].id else { throw Failure("Return or arrow handoff used wrong card") }
        model.scrollToStart()
        try await Task.sleep(for: .milliseconds(200))
        prefs.hoverPulseEnabled = false
        prefs.hoverPreviewEnabled = false
        model.hoverHistoryCard(cards[3].id, at: moved)
        try await Task.sleep(for: .milliseconds(1300))
        guard model.hoverFeedback.highlight == nil, model.hoverFeedback.previewID == nil, abs(viewport.bounds.minX - target) < 1 else {
            throw Failure("switches for preview and pulse interfered with centering")
        }
        prefs.hoverEdgeScrollEnabled = true
        model.resetCardHover(at: moved)
        let size = viewport.bounds.size
        model.hoverCardEdge(at: NSPoint(x: 4, y: 30), in: size)
        try await Task.sleep(for: .milliseconds(450))
        guard viewport.bounds.minX == target else { throw Failure("edge scroll moved the action row") }
        model.hoverCardEdge(at: NSPoint(x: 4, y: 80), in: size)
        try await Task.sleep(for: .milliseconds(600))
        guard model.isMovingCards, viewport.bounds.minX < target - 25 else { throw Failure("edge scrolling did not advance") }
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: scroll.convert(NSPoint(x: 50, y: 60), to: nil),
                                      modifierFlags: [], timestamp: 0, windowNumber: delegate.panel.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        guard delegate.filterShelfPointerEvent(click) == nil, !model.isMovingCards,
              delegate.filterShelfPointerEvent(click) != nil else { throw Failure("moving-card click guard failed") }
        let stopped = viewport.bounds.minX
        try await Task.sleep(for: .milliseconds(150))
        guard viewport.bounds.minX == stopped, model.selectedID == cards[0].id else { throw Failure("edge scroll did not stop") }

        var markdown = cards[0]
        markdown.kind = .text
        markdown.text = "# 开发笔记\n\n- **悬停**查看摘要\n- 按住 `Option` 暂停\n\n" + String(repeating: "此处是长文本。", count: 100)
        for (name, card) in cards.map({ ($0.kind.rawValue, $0) }) + [("markdown", markdown)] {
            let thumbnail = card.kind == .image ? await model.thumbnail(for: card) : nil
            let host = NSHostingView(rootView: HoverPreviewContent(clip: card, thumbnail: thumbnail, match: nil))
            host.frame = NSRect(x: 0, y: 0, width: 440, height: 280)
            try render(host, to: directory.appendingPathComponent("hover-preview-\(name).png"))
        }
    }

    static func render(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("bitmap allocation failed") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure("PNG encoding failed") }
        try png.write(to: url)
    }

    static func seed(_ store: HistoryStore) async throws {
        let board = Pinboard(name: "工作", color: "blue", position: 0)
        try await store.saveBoard(board)
        try await store.saveBoard(Pinboard(name: "灵感", color: "purple", position: 1))
        let examples: [(String, String, String)] = [
            ("把想法留住，把时间还给创造。\n\n做一个轻巧、安静的工具。让每一段文字、每一张灵感图片，都能在需要时再次找到。", "备忘录", "com.apple.Notes"),
            ("https://developer.apple.com/design/human-interface-guidelines", "Safari", "com.apple.Safari"),
            ("import SwiftUI\n\nstruct ClipboardView: View {\n    var body: some View {\n        Text(\"Hello, Paste2\")\n            .font(.title)\n    }\n}", "Xcode", "com.apple.dt.Xcode"),
            ("#6476F3", "设计片段", "")
        ]
        for (index, example) in examples.enumerated() {
            let pasteboard = NSPasteboard(name: .init("local.paste2.fixture.\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.setString(example.0, forType: .string)
            guard var draft = ClipboardReader.read(pasteboard, sourceBundleID: example.2, sourceName: example.1) else { throw Failure("text fixture capture failed") }
            draft.date = Date().addingTimeInterval(-Double(index + 1) * 180)
            let id = try await store.capture(draft)
            if index == 0 { try await store.setPinned(id, pinned: true) }
            if index == 2 { try await store.assign(id, to: board.id) }
        }
        let image = NSImage(size: NSSize(width: 800, height: 450), flipped: false) { rect in
            NSGradient(starting: NSColor(red: 0.14, green: 0.21, blue: 0.40, alpha: 1),
                       ending: NSColor(red: 0.50, green: 0.64, blue: 0.85, alpha: 1))!.draw(in: rect, angle: 35)
            NSColor(red: 0.96, green: 0.77, blue: 0.57, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 555, y: 235, width: 96, height: 96)).fill()
            for (offset, shade) in [(0.0, 0.23), (75.0, 0.16)] {
                NSColor(red: shade, green: shade + 0.08, blue: shade + 0.14, alpha: 1).setFill()
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 0, y: 0)); path.line(to: NSPoint(x: 0, y: 130 - offset))
                path.curve(to: NSPoint(x: 800, y: 140 - offset), controlPoint1: NSPoint(x: 250, y: 340 - offset), controlPoint2: NSPoint(x: 520, y: -20))
                path.line(to: NSPoint(x: 800, y: 0)); path.close(); path.fill()
            }
            return true
        }
        let imageBoard = NSPasteboard(name: .init("local.paste2.image.\(UUID().uuidString)"))
        defer { imageBoard.releaseGlobally() }
        imageBoard.setData(image.tiffRepresentation!, forType: .tiff)
        guard var draft = ClipboardReader.read(imageBoard, sourceName: "预览") else { throw Failure("image fixture capture failed") }
        draft.date = Date().addingTimeInterval(-540)
        try await store.capture(draft)
        let fileBoard = NSPasteboard(name: .init("local.paste2.file.\(UUID().uuidString)"))
        defer { fileBoard.releaseGlobally() }
        fileBoard.writeObjects([URL(fileURLWithPath: "/tmp/Paste2-design.sketch") as NSURL])
        guard var fileDraft = ClipboardReader.read(fileBoard, sourceBundleID: "com.apple.finder", sourceName: "Finder") else { throw Failure("file fixture capture failed") }
        fileDraft.date = Date().addingTimeInterval(-1200)
        try await store.capture(fileDraft)
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ value: String) { description = value }
    }
}
