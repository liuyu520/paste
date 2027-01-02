import AppKit
import ApplicationServices
import Combine
import SwiftUI
import KeyboardShortcuts
import Paste2Core
import UserNotifications

extension KeyboardShortcuts.Shortcut {
    static let editSelectedClip = Self(.e, modifiers: [.command])
}

extension KeyboardShortcuts.Name {
    static let toggleShelf = Self("toggleShelf", initial: .init(.v, modifiers: [.command, .shift]))
    static let takeScreenshot = Self("takeScreenshot", initial: .init(.a, modifiers: [.command, .control]))
}

@main
enum Paste2Application {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        do {
            let delegate = try AppDelegate(testMode: nil)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开 Paste2 数据库"
            alert.informativeText = "原有数据未被覆盖。\n\(error.localizedDescription)"
            alert.runModal()
        }
    }
}

final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let model: AppModel
    let isSelfTest: Bool
    let batteryReminder: BatteryReminderController
    var panel: ShelfPanel!
    var settingsWindow: NSWindow?
    var browserController: BrowserWindowController?
    private(set) var imageEditorController: ImageEditorWindowController?
    private(set) var floatingPreviews: [String: FloatingPreviewController] = [:]
    var exportTask: Task<Void, Never>?
    var chooseHistoryExport: (NSWindow, String, @escaping (URL?) -> Void) -> Void
    var statusItem: NSStatusItem!
    var statusMenu: NSMenu!
    private(set) var targetApplication: NSRunningApplication?
    private(set) weak var targetWindow: NSWindow?
    private var lastExternalApplication: NSRunningApplication?
    var pasteEnvironment: PasteEnvironment
    var screenshotEnvironment: ScreenshotEnvironment
    var presentWindow: (NSWindow) -> Void
    private var shelfEventMonitor: Any?
    private var clickMonitor: Any?
    private(set) var pasteTask: Task<Void, Never>?
    private(set) var screenshotTask: Task<Void, Never>?
    private var pauseItem: NSMenuItem!
    private var countItem: NSMenuItem!
    private var batteryItem: NSMenuItem!
    private var batteryStatusSubscription: AnyCancellable?

    init(testMode: Bool? = nil) throws {
        isSelfTest = testMode ?? CommandLine.arguments.contains("--self-test")
        batteryReminder = BatteryReminderController(present: isSelfTest ? { _ in } : { $0.orderFrontRegardless() })
        pasteEnvironment = isSelfTest ? .isolated : .live
        screenshotEnvironment = isSelfTest ? .isolated : .live
        presentWindow = isSelfTest ? { _ in } : { WindowPresentation.present($0) }
        chooseHistoryExport = isSelfTest ? { _, _, completion in completion(nil) } : { window, title, completion in
            let save = NSSavePanel()
            save.nameFieldStringValue = "Paste2-Export.md"
            save.message = "导出「\(title)」的全部筛选结果。保存完整正文；图片仅保留说明和已有识别文字，文件仅保留引用。"
            save.beginSheetModal(for: window) { result in completion(result == .OK ? save.url : nil) }
        }
        let store: HistoryStore
        let preferences: Preferences
        if isSelfTest {
            store = try HistoryStore()
            let suite = "local.paste2.tests.\(UUID().uuidString)"
            preferences = Preferences(defaults: UserDefaults(suiteName: suite)!, syncCodeStorage: .memory())
        } else {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true).appendingPathComponent("Paste2", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            store = try HistoryStore(path: directory.appendingPathComponent("history.sqlite").path)
            preferences = Preferences()
        }
        model = AppModel(store: store, preferences: preferences,
                         pasteboard: isSelfTest ? NSPasteboard(name: .init("local.paste2.tests.\(UUID().uuidString)")) : .general,
                         networkDiscovery: !isSelfTest, automaticCloudSync: !isSelfTest,
                         batteryMonitor: isSelfTest ? BatteryMonitor(read: { .noBattery }) : BatteryMonitor(),
                         notificationEnvironment: isSelfTest ? .isolated : .live,
                         speechEnvironment: isSelfTest ? .isolated : .live)
        super.init()
        if !isSelfTest {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemDidWake),
                                                              name: NSWorkspace.didWakeNotification, object: nil)
            rememberExternalApplication(NSWorkspace.shared.frontmostApplication)
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceApplicationChanged(_:)),
                                                                  name: name, object: nil)
            }
        }
    }

    @objc private func systemDidWake() {
        model.iCloudSync.synchronize()
        model.lanSync.synchronize()
        model.batteryMonitor.checkIfDue()
        Task { await model.reload() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.preferences.applyAppearance()
        createMainMenu()
        createPanel()
        createStatusItem()
        wireActions()
        model.onBatteryReminder = { [weak self] in self?.batteryReminder.update($0) }
        batteryReminder.onSuppress = { [weak model] minutes in model?.suppressBatteryReminder(for: minutes) }
        if isSelfTest {
            Task { await SelfTest.run(delegate: self) }
            return
        }
        KeyboardShortcuts.onKeyUp(for: .toggleShelf) { [weak self] in self?.toggleShelf() }
        KeyboardShortcuts.onKeyDown(for: .takeScreenshot) { [weak self] in self?.takeScreenshot() }
        UNUserNotificationCenter.current().delegate = model.batteryAlerts
        model.startServices()
        installEventMonitors()
        Task {
            do { try await model.store.prune(policy: model.preferences.policy) } catch { model.report(error) }
            await model.reload()
            // Launch and reopen both expose the main entry point, even on a crowded menu bar.
            if !CommandLine.arguments.contains("--background") { showShelf() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showShelf(); return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        pasteTask?.cancel()
        exportTask?.cancel()
        for controller in Array(floatingPreviews.values) { controller.close() }
        cancelScreenshot()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.stopServices()
        if let shelfEventMonitor { NSEvent.removeMonitor(shelfEventMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    func createPanel() {
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 380),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Paste2 · 剪贴板历史"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ShelfView(model: model))
        panel.setAccessibilityLabel("Paste2 剪贴板历史")
    }

    func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "Paste2MenuBar"
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Paste2 剪贴板")
            button.image?.isTemplate = true
            button.toolTip = "Paste2 · 点击打开剪贴板，右键打开菜单"
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusMenu = NSMenu()
        statusMenu.delegate = self
        countItem = NSMenuItem(title: "Paste2 · 0 条记录", action: nil, keyEquivalent: "")
        statusMenu.addItem(countItem)
        batteryItem = NSMenuItem(title: model.batteryMonitor.status, action: nil, keyEquivalent: "")
        batteryItem.identifier = NSUserInterfaceItemIdentifier("battery-status")
        statusMenu.addItem(batteryItem)
        statusMenu.addItem(.separator())
        let show = addMenuItem("打开剪贴板", action: #selector(showShelfAction))
        if !isSelfTest { show.setShortcut(for: .toggleShelf) }
        let screenshot = addMenuItem("截图到剪贴板…", action: #selector(takeScreenshotAction))
        if !isSelfTest { screenshot.setShortcut(for: .takeScreenshot) }
        pauseItem = addMenuItem("暂停记录", action: #selector(togglePauseAction))
        statusMenu.addItem(.separator())
        addMenuItem("新建文本片段…", action: #selector(newNoteAction))
        addMenuItem("打开浏览器…", action: #selector(showBrowserAction), key: "l")
        addMenuItem(NimbleCommander.actionTitle, action: #selector(openInNimbleCommanderAction))
        addMenuItem("设置…", action: #selector(showSettingsAction), key: ",")
        statusMenu.addItem(.separator())
        addMenuItem("退出 Paste2", action: #selector(quitAction), key: "q")
        observeBatteryStatus(model.batteryMonitor)
    }

    func observeBatteryStatus(_ monitor: BatteryMonitor) {
        batteryStatusSubscription = monitor.objectWillChange.receive(on: RunLoop.main).sink { [weak self, weak monitor] _ in
            guard let monitor else { return }
            self?.updateBatteryStatus(monitor)
        }
        updateBatteryStatus(monitor)
    }

    private func updateBatteryStatus(_ monitor: BatteryMonitor) {
        let battery = monitor.reading?.lowBattery
        batteryItem.title = (battery == nil ? "" : "⚠︎ ") + monitor.status
        let symbol = battery == nil ? "square.stack.3d.up" : "exclamationmark.triangle.fill"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Paste2 · \(monitor.status)")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.toolTip = battery.map { "Paste2 · \($0.alertMessage)" } ?? "Paste2 · 点击打开剪贴板，右键打开菜单"
    }

    @discardableResult private func addMenuItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self; statusMenu.addItem(item); return item
    }

    private func createMainMenu() {
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Paste2", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem(); appItem.submenu = appMenu; menu.addItem(appItem)
        let fileMenu = NSMenu(title: "文件")
        let screenshot = NSMenuItem(title: "截图到剪贴板…", action: #selector(takeScreenshotAction), keyEquivalent: "")
        screenshot.target = self
        if !isSelfTest { screenshot.setShortcut(for: .takeScreenshot) }
        fileMenu.addItem(screenshot)
        let browserItem = NSMenuItem(title: "打开浏览器 / 输入网址…", action: #selector(showBrowserAction), keyEquivalent: "l")
        browserItem.target = self; fileMenu.addItem(browserItem)
        let openFolder = NSMenuItem(title: NimbleCommander.actionTitle, action: #selector(openInNimbleCommanderAction), keyEquivalent: "o")
        openFolder.keyEquivalentModifierMask = [.command, .shift]
        openFolder.target = self
        fileMenu.addItem(openFolder)
        let export = NSMenuItem(title: "导出当前筛选为 Markdown…", action: #selector(exportHistoryAction), keyEquivalent: "")
        export.target = self; fileMenu.addItem(export)
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let file = NSMenuItem(); file.submenu = fileMenu; menu.addItem(file)
        let editMenu = NSMenu(title: "编辑")
        for (title, selector, key) in [("撤销", Selector(("undo:")), "z"), ("剪切", #selector(NSText.cut(_:)), "x"),
                                       ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"),
                                       ("全选", #selector(NSText.selectAll(_:)), "a")] {
            editMenu.addItem(withTitle: title, action: selector, keyEquivalent: key)
        }
        let redo = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.insertItem(redo, at: 1)
        let edit = NSMenuItem(); edit.submenu = editMenu; menu.addItem(edit)
        let browserMenu = NSMenu(title: "浏览器")
        for (title, action, key) in [("后退", #selector(browserBackAction), "["),
                                     ("前进", #selector(browserForwardAction), "]"),
                                     ("刷新", #selector(browserReloadAction), "r"),
                                     ("停止加载", #selector(browserStopAction), "")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self; browserMenu.addItem(item)
        }
        let browser = NSMenuItem(); browser.submenu = browserMenu; menu.addItem(browser)
        NSApp.mainMenu = menu
    }

    private func wireActions() {
        model.onClose = { [weak self] in self?.hideShelf() }
        model.onSettings = { [weak self] in self?.showSettings() }
        model.onUse = { [weak self] clip, action, plain in self?.use(clip, action: action, plainText: plain) }
        model.onCopyForFavorite = { [weak self] clip, toast in
            self?.use(clip, action: .copy, copiedToast: toast)
        }
        model.onOpenBrowser = { [weak self] address in self?.showBrowser(address: address) }
        model.onScreenshot = { [weak self] in self?.takeScreenshot() }
        model.onExportHistory = { [weak self] in self?.exportHistory() }
        model.onFloatPreview = { [weak self] clip in self?.showFloatingPreview(clip) }
        model.onConfirm = { [weak self] confirmation, answer in
            guard let self else { answer(false); return }
            // 自测默认接受，便于直接走业务；用例可临时换成记录并拒绝的回调。
            if self.isSelfTest { answer(true); return }
            self.showConfirmationAlert(confirmation, answer: answer)
        }
        model.onContentEdited = { [weak self] clip in self?.floatingPreviews[clip.id]?.state.clip = clip }
        model.onEditImage = { [weak self] data, clip, record, replacingOriginal in
            self?.showImageEditor(data: data, sourceBundleID: clip.sourceBundleID, sourceName: clip.sourceName,
                                  recordInHistory: record, replacing: replacingOriginal ? clip : nil)
        }
    }

    @objc func statusClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            statusItem.menu = statusMenu
            sender.performClick(nil)
            statusItem.menu = nil
        } else { toggleShelf() }
    }
    @objc func showShelfAction() { showShelf() }
    @objc func takeScreenshotAction() { takeScreenshot(fromMenu: true) }
    @objc func showSettingsAction() { showSettings() }
    @objc func togglePauseAction() { model.togglePause() }
    @objc func newNoteAction() {
        if model.editor == nil { model.editor = .note }
        showShelf()
    }
    @objc func showBrowserAction() { showBrowser() }
    @objc func openInNimbleCommanderAction() {
        guard let clip = model.selected, FolderLocations.canOffer(kind: clip.kind, text: clip.text) else { return }
        model.openInNimbleCommander(clip)
    }
    @objc func exportHistoryAction() { exportHistory() }
    @objc func browserBackAction() { browserController?.model.goBack() }
    @objc func browserForwardAction() { browserController?.model.goForward() }
    @objc func browserReloadAction() { browserController?.model.reload() }
    @objc func browserStopAction() { browserController?.model.stop() }
    @objc func quitAction() { NSApp.terminate(nil) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        pauseItem.title = model.isPaused ? "继续记录" : "暂停记录"
        countItem.title = "Paste2 · \(model.totalCount) 条记录"
        updateBatteryStatus(model.batteryMonitor)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(exportHistoryAction):
            let owner = NSApp.keyWindow ?? panel!
            return !model.isExportingHistory && owner.sheetParent == nil && owner.attachedSheet == nil
        case #selector(openInNimbleCommanderAction):
            return model.selected.map { FolderLocations.canOffer(kind: $0.kind, text: $0.text) } ?? false
        case #selector(takeScreenshotAction): return !model.isTakingScreenshot
        case #selector(browserBackAction): return NSApp.keyWindow === browserController?.window && browserController?.model.canGoBack == true
        case #selector(browserForwardAction): return NSApp.keyWindow === browserController?.window && browserController?.model.canGoForward == true
        case #selector(browserReloadAction): return NSApp.keyWindow === browserController?.window && browserController?.model.url != nil
        case #selector(browserStopAction): return NSApp.keyWindow === browserController?.window && browserController?.model.isLoading == true
        default: return true
        }
    }

    func toggleShelf() { panel.isVisible ? hideShelf() : showShelf() }

    func showShelf() {
        pasteTask?.cancel()
        rememberPasteTarget(front: NSWorkspace.shared.frontmostApplication, window: NSApp.keyWindow)
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        if !panel.isVisible, model.editor == nil {
            model.sourceApplication = targetApplication.flatMap { app in
                guard let name = app.localizedName, let bundleID = app.bundleIdentifier else { return nil }
                return (name, bundleID)
            }
            model.prepareForPresentation()
        }
        panel.setFrame(NSRect(x: frame.minX + 12, y: frame.minY + 12, width: frame.width - 24,
                              height: min(380, frame.height - 30)), display: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func hideShelf() {
        // A click still waiting to paste must not fire into a panel the user has just dismissed.
        model.cancelPendingUse()
        model.resetCardHover(clearTrail: true)
        panel.orderOut(nil)
    }

    func exportHistory() {
        guard !model.isExportingHistory else { return }
        let owner = NSApp.keyWindow ?? panel!
        guard owner.sheetParent == nil, owner.attachedSheet == nil else { return }
        // Freeze the selection before the save sheet; later UI changes do not change the export.
        let filter = model.historyFilter
        let title = model.collectionName + (model.query.isEmpty ? "" : " · 搜索结果")
        model.isExportingHistory = true
        exportTask = nil
        if !owner.isVisible && !isSelfTest { presentWindow(owner) }
        chooseHistoryExport(owner, title) { [weak self] url in
            guard let self else { return }
            guard let url else { model.isExportingHistory = false; return }
            exportTask = Task { [weak self] in
                guard let self else { return }
                defer { model.isExportingHistory = false }
                do {
                    let result = try await model.store.exportMarkdown(filter: filter, title: title, to: url)
                    model.error = nil
                    model.notify("已导出 \(result.count) 条记录")
                } catch is CancellationError {
                } catch { model.report(error) }
            }
        }
    }

    func showFloatingPreview(_ clip: Clip) {
        model.preview = nil
        if let existing = floatingPreviews[clip.id] {
            existing.present()
            model.notify("已回到悬浮窗口")
            return
        }
        let controller = FloatingPreviewController(clip: clip, model: model,
            presentWindow: { [weak self] in self?.presentWindow($0) })
        controller.onClose = { [weak self] in
            guard let self else { return }
            self.floatingPreviews.removeValue(forKey: clip.id)
            self.model.floatingClipIDs.remove(clip.id)
        }
        floatingPreviews[clip.id] = controller
        model.floatingClipIDs.insert(clip.id)
        controller.present()
        model.notify("已悬浮显示")
    }

    /// 与浏览器脚本对话框一样，贴在当前面板或已经打开的预览上，避免再做一套 SwiftUI 弹层。
    private func showConfirmationAlert(_ confirmation: AppModel.Confirmation, answer: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.message
        alert.alertStyle = confirmation.isDestructive ? .warning : .informational
        if confirmation.isDestructive {
            // 删除类默认按钮是取消，回车不会直接删掉记录。
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: confirmation.confirmTitle)
            alert.buttons.last?.hasDestructiveAction = true
        } else {
            alert.addButton(withTitle: confirmation.confirmTitle)
            alert.addButton(withTitle: "取消")
        }
        guard let panel else { answer(false); return }
        let host = panel.attachedSheet ?? panel
        guard host.attachedSheet == nil else { answer(false); return }
        alert.beginSheetModal(for: host) { response in
            let accepted = confirmation.isDestructive
                ? response == .alertSecondButtonReturn
                : response == .alertFirstButtonReturn
            answer(accepted)
        }
    }

    func takeScreenshot(fromMenu: Bool = false) {
        // 一张图还没保存时不再开第二张，回到编辑窗口并高亮底部保存按钮。
        if let imageEditorController { imageEditorController.present(promptingFinish: true); return }
        guard !model.isTakingScreenshot else { return }
        model.isTakingScreenshot = true
        model.error = nil
        pasteTask?.cancel()
        let environment = screenshotEnvironment
        let playSound = model.preferences.soundEnabled
        let source = NSWorkspace.shared.frontmostApplication
        let sourceBundleID = source?.bundleIdentifier ?? ""
        let sourceName = source?.localizedName ?? "系统截图"
        let recordInHistory = !model.isPaused && !model.preferences.excludedBundleIDs.contains(sourceBundleID)
        screenshotTask = Task {
            defer { model.isTakingScreenshot = false }
            do {
                try Task.checkCancellation()
                let allowed = await environment.requestAccess()
                try Task.checkCancellation()
                guard allowed else { throw ScreenshotFailure.permissionDenied }
                let needsDismissal = fromMenu || panel.isVisible
                hideShelf()
                // 后台快捷键没有要收起的 UI，直接冻结，避免错过短暂出现的菜单和气泡。
                if needsDismissal { try await environment.sleep(.milliseconds(180)) }
                try Task.checkCancellation()
                let data = try await environment.capture(playSound)
                try Task.checkCancellation()
                if let data {
                    showImageEditor(data: data, sourceBundleID: sourceBundleID, sourceName: sourceName,
                                    recordInHistory: recordInHistory)
                }
            } catch is CancellationError {} catch {
                model.report(error)
                if !isSelfTest { showShelf() }
            }
        }
    }

    func cancelScreenshot() {
        screenshotTask?.cancel()
        screenshotEnvironment.cancel()
    }

    func showImageEditor(data: Data, sourceBundleID: String, sourceName: String, recordInHistory: Bool, replacing clip: Clip? = nil) {
        if let imageEditorController { imageEditorController.present(promptingFinish: true); return }
        do {
            let editor = try ImageEditorModel(data: data, sourceBundleID: sourceBundleID, sourceName: sourceName,
                                             recordInHistory: recordInHistory, replacing: clip)
            let controller = ImageEditorWindowController(model: editor, appModel: model,
                presentWindow: { [weak self] window in self?.presentWindow(window) })
            controller.onClose = { [weak self] in
                self?.model.isEditingImage = false
                self?.imageEditorController = nil
            }
            imageEditorController = controller
            model.isEditingImage = true
            hideShelf()
            controller.present()
        } catch {
            model.report(error)
            if !isSelfTest { showShelf() }
        }
    }

    func rememberPasteTarget(front: NSRunningApplication?, window: NSWindow?) {
        // A hidden nonactivating panel can still be NSApp.keyWindow. An external
        // foreground app always takes precedence over that stale window reference.
        if let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            rememberExternalApplication(front)
            targetApplication = front
            targetWindow = nil
        } else if window === panel {
            return
        } else if let window {
            targetApplication = nil
            targetWindow = window
        } else {
            // Dock/reopen activation has already made Paste2 frontmost, often
            // without a key window. Keep the app observed before that activation.
            targetApplication = lastExternalApplication.flatMap { $0.isTerminated ? nil : $0 }
            targetWindow = nil
        }
    }

    func rememberExternalApplication(_ application: NSRunningApplication?) {
        guard let application, !application.isTerminated,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              application.activationPolicy == .regular else { return }
        lastExternalApplication = application
    }

    @objc private func workspaceApplicationChanged(_ notification: Notification) {
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            rememberExternalApplication(front)
        } else {
            rememberExternalApplication(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }

    func showBrowser(address: String? = nil) {
        if browserController == nil { browserController = BrowserWindowController(isSelfTest: isSelfTest) }
        guard let browser = browserController else { return }
        hideShelf()
        if let address { browser.model.open(address) }
        if let window = browser.window { presentWindow(window) }
        if address == nil { browser.model.focusAddress() }
    }

    func showSettings() {
        hideShelf()
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Paste2 设置"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model, preferences: model.preferences, isSelfTest: isSelfTest))
            window.center()
            settingsWindow = window
        }
        if let settingsWindow { presentWindow(settingsWindow) }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isSelfTest, notification.object as? NSWindow === panel, panel.attachedSheet == nil else { return }
        hideShelf()
    }

    /// copiedToast 非空表示收藏同步复制：只写入剪贴板，保留面板，成功提示由收藏动作给出。
    @discardableResult
    func use(_ clip: Clip, action: ClipUse, plainText: Bool = false, copiedToast: String? = nil) -> Task<Void, Never> {
        pasteTask?.cancel()
        let wantsPaste = action == .paste || (action == .automatic && model.preferences.pasteAutomatically)
        let plainText = plainText || model.preferences.alwaysPastePlainText
        let target = targetApplication
        let targetWindow = targetWindow
        let environment = pasteEnvironment
        let task = Task {
            do {
                let payload = try await model.store.payload(for: clip.id)
                try Task.checkCancellation()
                guard let payload else { model.error = "这条记录已不存在，请刷新后重试。"; return }
                guard ClipboardReader.write(payload, to: model.pasteboard, plainTextOnly: plainText, sourceBundleID: clip.sourceBundleID) else {
                    model.error = "无法写入系统剪贴板，请重试。"; return
                }
                let writtenChangeCount = model.pasteboard.changeCount
                model.diagnostics.record(.copyWritten)
                model.error = nil
                model.didCopyHistory(payload, sourceBundleID: clip.sourceBundleID, sourceName: clip.sourceName, plainText: plainText)
                if model.preferences.soundEnabled { NSSound(named: "Pop")?.play() }
                guard wantsPaste else {
                    if let copiedToast { model.notify(copiedToast); return }
                    hideShelf()
                    model.notify(plainText ? "已复制为纯文本，按 ⌘V 粘贴" : "已复制到剪贴板，按 ⌘V 粘贴")
                    return
                }
                if let targetWindow {
                    // A browser/settings field belongs to this app: use its responder chain without system input synthesis.
                    guard targetWindow.isVisible else {
                        showPasteFailure("原窗口已关闭，请切回目标应用后按 ⌘V 粘贴。"); return
                    }
                    hideShelf()
                    guard model.pasteboard.changeCount == writtenChangeCount,
                          environment.pasteToWindow(targetWindow) else {
                        showPasteFailure("无法粘贴到原窗口，请选择输入框后按 ⌘V 粘贴。"); return
                    }
                    model.diagnostics.record(.pasteSent)
                    return
                }
                guard let target, !target.isTerminated else {
                    showPasteFailure("未找到之前的应用，请切回目标应用后按 ⌘V 粘贴。"); return
                }
                guard environment.accessibilityTrusted() else {
                    showPasteFailure("直接粘贴需要辅助功能权限。请在 Paste2 设置中开启权限，或切回目标应用后按 ⌘V 粘贴。"); return
                }
                hideShelf()
                let targetPID = target.processIdentifier
                let ownPID = ProcessInfo.processInfo.processIdentifier
                if let frontPID = environment.frontmostPID(), frontPID != targetPID && frontPID != ownPID {
                    showPasteFailure("焦点已切换，本次自动粘贴已取消。请在目标应用中按 ⌘V 粘贴。"); return
                }
                guard environment.frontmostPID() == targetPID || environment.activate(target) else {
                    showPasteFailure("无法恢复目标应用，请切回目标应用后按 ⌘V 粘贴。"); return
                }
                for _ in 0..<20 {
                    try await environment.sleep(.milliseconds(25))
                    try Task.checkCancellation()
                    if environment.frontmostPID() == targetPID { break }
                    if let frontPID = environment.frontmostPID(), frontPID != ownPID {
                        showPasteFailure("焦点已切换，本次自动粘贴已取消。请在目标应用中按 ⌘V 粘贴。"); return
                    }
                }
                guard !target.isTerminated, environment.frontmostPID() == targetPID else {
                    showPasteFailure("目标应用未获得焦点，请切回目标应用后按 ⌘V 粘贴。"); return
                }
                // Let the nonactivating panel release keyboard focus before posting.
                try await environment.sleep(.milliseconds(60))
                try Task.checkCancellation()
                guard model.pasteboard.changeCount == writtenChangeCount else {
                    showPasteFailure("剪贴板已变化，本次自动粘贴已取消。请重新选择内容。", copied: false); return
                }
                guard !target.isTerminated, environment.frontmostPID() == targetPID else {
                    showPasteFailure("焦点已切换，本次自动粘贴已取消。请在目标应用中按 ⌘V 粘贴。"); return
                }
                guard environment.pasteToApplication(targetPID) else {
                    showPasteFailure("无法发送粘贴操作，请在目标应用中按 ⌘V 粘贴。"); return
                }
                model.diagnostics.record(.pasteSent)
            } catch is CancellationError {} catch { model.report(error) }
        }
        pasteTask = task
        return task
    }

    private func showPasteFailure(_ reason: String, copied: Bool = true) {
        model.diagnostics.record(.pasteFailed)
        model.error = (copied ? "已复制。" : "") + reason
        // The previous toast lived in an already-hidden shelf. Show the existing
        // error banner without stealing focus or changing the saved paste target.
        if !isSelfTest { panel.orderFront(nil) }
    }

    private func installEventMonitors() {
        shelfEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, NSApp.keyWindow === self.panel, self.model.preview == nil,
               self.model.editor == nil, self.model.textRecognitionClip == nil {
                // Let arrow keys consume the hover anchor before cancelling pointer work.
                let handled = self.handleKey(event)
                self.model.resetCardHover(clearTrail: true)
                return handled ? nil : event
            }
            return self.filterShelfPointerEvent(event)
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible, self.panel.attachedSheet == nil else { return }
            if !self.panel.frame.contains(NSEvent.mouseLocation) { self.hideShelf() }
        }
    }

    func filterShelfPointerEvent(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel else { return event }
        if event.type == .flagsChanged, !event.modifierFlags.contains(.option) { return event }
        let click = event.type == .leftMouseDown || event.type == .rightMouseDown
        let scroll = model.cardScrollView
        let hitsCards = scroll.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
        let stopOnly = click && hitsCards && model.isMovingCards
        model.resetCardHover(clearTrail: event.type == .scrollWheel || (click && hitsCards))
        // A click on moving content stops the scroll. Do not deliver it to a passing card.
        return stopOnly ? nil : event
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let textView = panel.firstResponder as? NSTextView
        // Never consume Return, Space or navigation while a Chinese input method is composing.
        if textView?.hasMarkedText() == true { return false }
        let shortcut = KeyboardShortcuts.Shortcut(event: event)
        if textView == nil, let temporary = model.preferences.temporaryShortcut,
           shortcut == temporary, let clip = model.selected {
            if !event.isARepeat { model.setTemporary(clip.id, enabled: true) }
            return true
        }
        if shortcut == .editSelectedClip, (textView?.selectedRange().length ?? 0) == 0,
           let clip = model.selected, clip.canEditContent {
            if !event.isARepeat { model.editContent(clip) }
            return true
        }
        if flags.contains(.command) {
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if event.keyCode == 126, model.canRestoreSearch {
                model.restoreSearch()
                return true
            }
            if key == "v", let textView, let text = model.pasteboard.string(forType: .string) {
                let words = text.split(whereSeparator: \.isWhitespace)
                textView.insertText(words.joined(separator: " "), replacementRange: textView.selectedRange())
                return true
            }
            if key == "f" { model.focusSearchToken += 1; return true }
            if key == "l" { showBrowser(); return true }
            if key == "o", flags.contains(.shift), !flags.contains(.option), !flags.contains(.control),
               let clip = model.selected, FolderLocations.canOffer(kind: clip.kind, text: clip.text) {
                if !event.isARepeat { model.openInNimbleCommander(clip) }
                return true
            }
            if key == "o", !flags.contains(.shift), let clip = model.selected, clip.webURL != nil { model.openInBrowser(clip); return true }
            if key == "," { showSettings(); return true }
            if key == "n" { model.editor = flags.contains(.shift) ? .board(nil) : .note; return true }
            if key == "d", let clip = model.selected { model.togglePin(clip); return true }
            if key == "c", (textView?.selectedRange().length ?? 0) == 0 { model.useSelected(.copy); return true }
            if let n = Int(key), (1...9).contains(n), model.visibleClips.count >= n {
                model.use(model.visibleClips[n - 1], action: .automatic, plainText: flags.contains(.shift)); return true
            }
        }
        switch event.keyCode {
        case 53: hideShelf(); return true
        case 36, 76:
            if !event.isARepeat { model.useSelected(.paste, plainText: flags.contains(.shift)) }
            return true
        case 123, 124:
            if textView != nil && !model.query.isEmpty { return false }
            if event.keyCode == 123 && flags.contains(.command) { model.scrollToStart(); return true }
            model.moveSelection(event.keyCode == 123 ? -1 : 1); return true
        case 115:
            if textView != nil && !model.query.isEmpty { return false }
            model.scrollToStart(); return true
        case 125: model.moveSelection(1); return true
        case 126: model.moveSelection(-1); return true
        case 49:
            if model.query.isEmpty { model.preview = model.selected; return true }
        case 51:
            if flags.contains(.option), let clip = model.selected {
                if !event.isARepeat { model.requestDelete(clip) }
                return true
            }
        default: break
        }
        return false
    }
}
