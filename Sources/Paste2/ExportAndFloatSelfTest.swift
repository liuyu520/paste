import AppKit
import Paste2Core

@MainActor
enum ExportAndFloatSelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let originalCollection = model.collection, originalQuery = model.query
        let originalKind = model.kind
        let choose = delegate.chooseHistoryExport, present = delegate.presentWindow
        defer {
            delegate.chooseHistoryExport = choose
            delegate.presentWindow = present
            for controller in Array(delegate.floatingPreviews.values) { controller.close() }
            model.collection = originalCollection; model.query = originalQuery; model.kind = originalKind
            model.error = nil
        }
        let board = Pinboard(name: "导出验证")
        try await model.store.saveBoard(board)
        let text = "# 悬浮参考\n\n**保留原文**，可以一边查看一边操作。\n\n3. 第三步\n5. 第五步\n\n```sh\nprintf 'hello'\n```"
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8),
                                                  NSPasteboard.PasteboardType.html.rawValue: Data("<p>悬浮参考</p>".utf8)])])
        let id = try await model.store.capture(ClipboardReader.draft(from: payload)!)
        try await model.store.assign(id, to: board.id)
        model.collection = board.id; model.query = "悬浮参考"; model.kind = nil
        await model.reload()
        guard let clip = model.clips.first, clip.id == id else { throw SelfTest.Failure("export fixture did not load") }
        let clipboardChange = model.pasteboard.changeCount
        let url = directory.appendingPathComponent("history-export-fixture.md")
        var destination: ((URL?) -> Void)?
        delegate.chooseHistoryExport = { _, _, completion in destination = completion }
        let fileMenu = NSApp.mainMenu!.items.compactMap(\.submenu).first {
            $0.indexOfItem(withTarget: delegate, andAction: #selector(AppDelegate.exportHistoryAction)) >= 0
        }!
        fileMenu.performActionForItem(at: fileMenu.indexOfItem(withTarget: delegate, andAction: #selector(AppDelegate.exportHistoryAction)))
        guard model.isExportingHistory, destination != nil else { throw SelfTest.Failure("export menu did not request a destination") }
        // Change the displayed filter while the chooser is pending. The original selection wins.
        model.query = "does not match"
        destination?(url)
        await delegate.exportTask?.value
        guard !model.isExportingHistory, model.error == nil,
              try String(contentsOf: url, encoding: .utf8).contains(text),
              model.pasteboard.changeCount == clipboardChange else { throw SelfTest.Failure("export changed scope or clipboard") }
        delegate.chooseHistoryExport = { _, _, completion in completion(nil) }
        model.onExportHistory?()
        guard !model.isExportingHistory, delegate.exportTask == nil else { throw SelfTest.Failure("cancelled export left a pending job") }
        delegate.chooseHistoryExport = { _, _, completion in
            completion(directory.appendingPathComponent("nonexistent-parent/output.md"))
        }
        model.onExportHistory?()
        await delegate.exportTask?.value
        guard model.error != nil, !model.isExportingHistory else { throw SelfTest.Failure("export failure reported success") }
        model.error = nil
        model.query = ""; model.collection = "history"
        await model.reload()

        var presentations = 0
        delegate.presentWindow = { _ in presentations += 1 }
        let savedConfirm = model.onConfirm
        defer { model.onConfirm = savedConfirm }
        var prompts: [String] = []
        var acceptedFloats = 0
        model.onConfirm = { confirmation, answer in
            prompts.append(confirmation.confirmTitle)
            let accept = confirmation.confirmTitle == "悬浮显示" && acceptedFloats == 0
            if accept { acceptedFloats += 1 }
            answer(accept)
        }
        let countBeforeDelete = model.totalCount
        model.requestDelete(clip)
        model.requestDeleteBoard(board)
        guard prompts == ["删除", "删除收藏夹"], delegate.floatingPreviews[id] == nil,
              model.totalCount == countBeforeDelete,
              model.boards.contains(where: { $0.id == board.id }) else {
            throw SelfTest.Failure("cancelling confirmation removed history or opened a window: \(prompts)")
        }
        model.selectedID = id
        let optionDelete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                                            windowNumber: delegate.panel.windowNumber, context: nil,
                                            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 51)!
        let repeatedDelete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                                              windowNumber: delegate.panel.windowNumber, context: nil,
                                              characters: "", charactersIgnoringModifiers: "", isARepeat: true, keyCode: 51)!
        guard delegate.handleKey(optionDelete), delegate.handleKey(repeatedDelete),
              prompts == ["删除", "删除收藏夹", "删除"], model.totalCount == countBeforeDelete else {
            throw SelfTest.Failure("option-delete did not ask once, or a key repeat asked again: \(prompts)")
        }
        model.requestFloatPreview(clip)
        var controller = delegate.floatingPreviews[id]
        let isReleased = { [weak controller] in controller == nil }
        guard prompts == ["删除", "删除收藏夹", "删除", "悬浮显示"],
              let window = controller?.window, !window.isVisible, window.level == .floating,
              window.styleMask.contains(.resizable), presentations == 1,
              model.toast == "已悬浮显示" else {
            throw SelfTest.Failure("accepting float confirmation did not create one isolated window")
        }
        model.requestFloatPreview(clip)
        guard prompts.count == 4, delegate.floatingPreviews.count == 1, delegate.floatingPreviews[id] === controller,
              presentations == 2, model.toast == "已回到悬浮窗口" else {
            throw SelfTest.Failure("reopening a clip asked again or duplicated its floating window")
        }
        model.onConfirm = savedConfirm
        controller?.toggleTop()
        guard window.level == .normal, controller?.state.staysOnTop == false else { throw SelfTest.Failure("window unpin did not change level") }
        controller?.toggleTop()
        let stored = try await model.store.clips().first { $0.id == id }!
        guard stored.historyPinOrder == clip.historyPinOrder, stored.isPinned == clip.isPinned else {
            throw SelfTest.Failure("window pinning changed history pin or favorite")
        }
        window.setContentSize(NSSize(width: 760, height: 570))
        for (name, appearance) in [("floating-text-light", NSAppearance.Name.aqua), ("floating-text-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            try SelfTest.render(window.contentView!, to: directory.appendingPathComponent("\(name).png"))
        }
        model.onUse?(clip, false, true)
        await delegate.pasteTask?.value
        guard model.pasteboard.string(forType: .string) == text, delegate.floatingPreviews[id] != nil else {
            throw SelfTest.Failure("floating copy changed original text or closed the preview")
        }

        let beforeEdit = model.pasteboard.changeCount
        let beforeCount = model.totalCount
        let editKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                       windowNumber: delegate.panel.windowNumber, context: nil,
                                       characters: "e", charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14)!
        delegate.panel.makeFirstResponder(nil)
        guard let file = model.clips.first(where: { $0.kind == .file }) else { throw SelfTest.Failure("missing file fixture") }
        model.selectedID = file.id
        guard !delegate.handleKey(editKey) else { throw SelfTest.Failure("command-e consumed a file reference") }
        model.selectedID = id
        guard delegate.handleKey(editKey) else { throw SelfTest.Failure("command-e was not handled") }
        for _ in 0..<100 {
            if model.editor != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let request = model.editor, request.initialText == text,
              !request.hasTextChanges(text), request.hasTextChanges(text + "\n") else {
            throw SelfTest.Failure("command-e did not load the original text for change detection")
        }
        try await model.saveEditor(request, text: text, color: "blue")
        guard try await model.store.payload(for: id) == payload else { throw SelfTest.Failure("unchanged edit stripped formatting") }
        model.collection = board.id
        model.query = "悬浮参考"
        await model.reload()
        await model.editContent(clip).value
        guard let edit = model.editor else { throw SelfTest.Failure("editor failed to reopen") }
        let editedText = "git status\n" + String(repeating: "x", count: 100_000) + "\n保留末尾"
        try await model.saveEditor(edit, text: editedText, color: "blue")
        guard let edited = controller?.state.clip, edited.id == id, edited.kind == .code,
              model.editor == nil, model.totalCount == beforeCount, model.pasteboard.changeCount == beforeEdit else {
            throw SelfTest.Failure("saving content changed the count, clipboard or left a stale preview")
        }
        guard model.collection == board.id, model.query == "悬浮参考", model.clips.isEmpty,
              model.toast == "修改已保存，当前列表未显示这条记录" else {
            throw SelfTest.Failure("saving a nonmatching edit changed the filter or hid the result without feedback")
        }
        let viewEdit = AppModel.ToastAction.preview(id: id)
        guard model.toastAction == viewEdit,
              model.performToastAction(.undoTemporary(id: id, deadline: .distantPast)) == nil else {
            throw SelfTest.Failure("a stale toast button consumed the save action")
        }
        await model.performToastAction(viewEdit)?.value
        guard model.preview == edited, model.collection == board.id, model.query == "悬浮参考",
              model.pasteboard.changeCount == beforeEdit else { throw SelfTest.Failure("viewing the saved edit changed scope or clipboard") }
        model.preview = nil
        await model.editContent(edited).value
        guard model.editor?.initialText == editedText else { throw SelfTest.Failure("edit loaded the truncated search index") }
        model.editor = nil
        model.onUse?(edited, false, true)
        await delegate.pasteTask?.value
        guard model.pasteboard.string(forType: .string) == editedText else { throw SelfTest.Failure("copy lost the edited body") }
        model.query = ""
        model.collection = "history"
        await model.reload()

        let image = try await model.store.clips(filter: .init(kind: .image)).first!
        model.onFloatPreview?(image)
        guard let imageWindow = delegate.floatingPreviews[image.id]?.window, delegate.floatingPreviews.count == 2 else {
            throw SelfTest.Failure("independent image preview missing")
        }
        imageWindow.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(350))
        try SelfTest.render(imageWindow.contentView!, to: directory.appendingPathComponent("floating-image.png"))
        controller?.close(); controller = nil
        guard delegate.floatingPreviews[id] == nil, delegate.floatingPreviews.count == 1 else {
            throw SelfTest.Failure("closing preview left its controller registered: count=\(delegate.floatingPreviews.count)")
        }
        // AppKit may hold an autoreleased reference until the event turn ends.
        for _ in 0..<100 {
            if isReleased() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard isReleased() else {
            throw SelfTest.Failure("closed floating controller remained retained after removal")
        }
        delegate.floatingPreviews[image.id]?.close()
        model.onFloatPreview?(clip)
        guard delegate.floatingPreviews[id] != nil else { throw SelfTest.Failure("closed preview could not reopen") }
        delegate.floatingPreviews[id]?.close()
        try await model.store.delete(id)
        try await model.store.deleteBoard(board.id)
        model.collection = originalCollection; model.query = originalQuery; model.kind = originalKind
        await model.reload()
        print("Export/floating checks passed: native export menu, frozen filter, cancellation/failure, named clipboard, window reuse, level, cleanup and rendering")
    }
}
