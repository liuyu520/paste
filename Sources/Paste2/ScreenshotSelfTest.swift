import AppKit
import Paste2Core

/// Real controllers, drawing events and clipboard/store actions; no desktop capture or system input.
@MainActor
enum ScreenshotSelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        let model = delegate.model
        let originalEnvironment = delegate.screenshotEnvironment
        let originalPresentation = delegate.presentWindow
        var presented: [ObjectIdentifier] = []
        delegate.presentWindow = { presented.append(ObjectIdentifier($0)) }
        let originalSound = model.preferences.soundEnabled
        let originalExclusions = model.preferences.excludedApps
        let originalIDs = Set(model.clips.map(\.id))
        defer {
            delegate.imageEditorController?.discard()
            delegate.screenshotEnvironment = originalEnvironment
            delegate.presentWindow = originalPresentation
            model.preferences.soundEnabled = originalSound
            model.preferences.excludedApps = originalExclusions
            if model.isPaused { model.togglePause() }
            model.error = nil; model.toast = nil
        }
        model.preferences.excludedApps = ""
        let sentinel = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.string.rawValue: Data("before screenshot".utf8)])])
        ClipboardReader.write(sentinel, to: model.pasteboard)
        model.monitor.poll()
        let initialChangeCount = model.pasteboard.changeCount
        var allowed = false
        var captures = 0
        var cancellations = 0
        var capturedSound = false
        let png = try image()
        try await verifyFrozenDisplays(png, directory: directory)
        var capture: () async throws -> Data? = { png }
        var waits: [Duration] = []
        delegate.screenshotEnvironment = ScreenshotEnvironment(requestAccess: { allowed }, capture: { sound in
            captures += 1; capturedSound = sound
            try require(!delegate.panel.isVisible, "shelf remained visible during screenshot")
            return try await capture()
        }, cancel: { cancellations += 1 }, sleep: { waits.append($0) })
        let menuIndex = delegate.statusMenu.indexOfItem(withTarget: delegate, andAction: #selector(AppDelegate.takeScreenshotAction))
        try require(menuIndex >= 0 && model.onScreenshot != nil, "screenshot entry points are missing")

        delegate.statusMenu.performActionForItem(at: menuIndex)
        await delegate.screenshotTask?.value
        try require(captures == 0 && model.error?.contains("屏幕录制权限") == true && !model.isTakingScreenshot,
                    "denied permission did not prevent capture")

        allowed = true
        capture = { nil }
        delegate.takeScreenshot()
        await delegate.screenshotTask?.value
        try require(waits.isEmpty && captures == 1 && !model.isTakingScreenshot,
                    "background screenshot waited for a hidden shelf")
        capture = { png }
        captures = 0
        model.preferences.soundEnabled = true
        delegate.statusMenu.performActionForItem(at: menuIndex)
        model.onScreenshot?()
        try require(model.isTakingScreenshot && !delegate.validateMenuItem(delegate.statusMenu.item(at: menuIndex)!),
                    "capture did not block repeat requests")
        await delegate.screenshotTask?.value
        try require(waits == [.milliseconds(180)], "menu capture did not allow the menu to close exactly once")
        let editor = try activeEditor(delegate)
        try require(presented.count == 1 && presented.last == editor.window.map(ObjectIdentifier.init),
                    "completed capture did not request editor presentation")
        try require(editor.model.tool == .rectangle, "annotation editor did not open on the rectangle tool")
        try require(editor.model.lineWidth == 14, "annotation editor did not default to a 14 px stroke")
        try require(editor.model.finishPrompt == nil, "first capture highlighted save before a repeat")
        try require(captures == 1 && capturedSound && !model.isTakingScreenshot && model.isEditingImage,
                    "capture did not transition to editing")
        try require(model.pasteboard.changeCount == initialChangeCount && !editor.window!.isVisible,
                    "unfinished screenshot changed the clipboard or self-test showed a window")
        try require(try await model.store.stats().count == originalIDs.count, "unfinished screenshot entered history")
        model.onScreenshot?()
        try require(delegate.imageEditorController === editor && captures == 1, "new capture replaced an unfinished editor")
        try require(presented.count == 2 && presented.last == editor.window.map(ObjectIdentifier.init),
                    "repeat screenshot did not bring back the existing editor")
        try require(editor.model.finishPrompt == .complete, "repeat screenshot did not highlight save")
        try require(delegate.validateMenuItem(delegate.statusMenu.item(at: menuIndex)!),
                    "screenshot menu stayed disabled while an unfinished editor could still accept it")
        delegate.showImageEditor(data: png, sourceBundleID: "", sourceName: "Test", recordInHistory: true)
        try require(delegate.imageEditorController === editor && presented.count == 3 && presented.last == editor.window.map(ObjectIdentifier.init),
                    "repeat image editing bypassed existing editor presentation")
        try require(editor.model.finishPrompt == .complete, "opening another image did not keep the save highlight")

        // Exercise the real NSView mouse route at the fitted image coordinates.
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let canvas = findView(AnnotationCanvasView.self, in: editor.window!.contentView!) else {
            throw SelfTest.Failure("annotation canvas missing")
        }
        editor.model.tool = .line
        for (type, point) in [(NSEvent.EventType.leftMouseDown, CGPoint(x: 95, y: 175)),
                              (.leftMouseDragged, CGPoint(x: 335, y: 175)), (.leftMouseUp, CGPoint(x: 335, y: 175))] {
            let location = canvas.convert(CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / editor.model.size.width,
                                                  y: canvas.imageRect.minY + point.y * canvas.imageRect.height / editor.model.size.height), to: nil)
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                           windowNumber: editor.window!.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        try require(editor.model.annotations.count == 1 && abs(editor.model.annotations[0].points[0].y - 175) < 0.01,
                    "canvas scaling changed annotation coordinates")
        add(.ellipse, from: CGPoint(x: 520, y: 155), to: CGPoint(x: 680, y: 300), to: editor.model, constrain: true)
        let circle = editor.model.annotations.last!
        try require(abs(circle.points[1].x - circle.points[0].x) == abs(circle.points[1].y - circle.points[0].y),
                    "Shift did not constrain the circle")
        editor.model.color = .blue
        add(.rectangle, from: CGPoint(x: 80, y: 240), to: CGPoint(x: 350, y: 345), to: editor.model)
        add(.arrow, from: CGPoint(x: 410, y: 340), to: CGPoint(x: 550, y: 265), to: editor.model)
        editor.model.color = .orange
        editor.model.tool = .pen; editor.model.begin(at: CGPoint(x: 100, y: 395))
        editor.model.update(to: CGPoint(x: 170, y: 375)); editor.model.update(to: CGPoint(x: 230, y: 400)); editor.model.end()
        editor.model.color = .red
        try await verifyTextEntry(in: editor, canvas: canvas, directory: directory)
        let annotations = editor.model.annotations
        try require(NSApp.sendAction(Selector(("undo:")), to: canvas, from: nil), "canvas did not accept the undo action")
        try require(editor.model.annotations.count == 5, "undo did not remove the last mark")
        let redo = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                    windowNumber: editor.window!.windowNumber, context: nil, characters: "Z",
                                    charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!
        canvas.keyDown(with: redo)
        try require(editor.model.annotations == annotations, "redo shortcut did not restore the last mark")

        let sizeBefore = editor.model.size
        editor.model.use(.select)
        drag(canvas, in: editor, from: CGPoint(x: 200, y: 175), to: CGPoint(x: 230, y: 200))
        try require(editor.model.annotations.count == annotations.count, "selecting a mark started a new stroke")
        try require(editor.model.annotations.dropFirst() == annotations.dropFirst(), "moving one mark changed the others")
        try require(abs(editor.model.annotations[0].points[0].x - 125) < 0.01
                    && abs(editor.model.annotations[0].points[0].y - 200) < 0.01, "selection drag did not move the line")
        editor.model.undo()
        try require(editor.model.annotations == annotations, "undo did not put the moved mark back")
        editor.model.beginSelection(at: CGPoint(x: 200, y: 175), tolerance: 8)
        let delete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: editor.window!.windowNumber, context: nil, characters: "",
                                      charactersIgnoringModifiers: "", isARepeat: false, keyCode: 51)!
        canvas.keyDown(with: delete)
        try require(editor.model.annotations.count == annotations.count - 1, "delete did not remove the selected mark")
        editor.model.undo()
        try require(editor.model.annotations == annotations, "undo did not restore the deleted mark")
        editor.model.use(.crop)
        editor.model.beginCrop(at: CGPoint(x: 40, y: 40), tolerance: 6)
        editor.model.updateCrop(to: CGPoint(x: 240, y: 200), constrain: false)
        editor.model.endCrop()
        try require(editor.model.finishPrompt == .applyCrop, "an unfinished crop left the highlight on save")
        try require(editor.model.applyCrop(), "crop was rejected")
        try require(editor.model.finishPrompt == .complete, "applied crop did not move the highlight back to save")
        try require(editor.model.size.width < sizeBefore.width && editor.model.size.height < sizeBefore.height,
                    "crop did not shrink the image")
        editor.model.undo()
        try require(editor.model.size == sizeBefore, "undo did not restore the cropped image")
        try require(editor.model.annotations == annotations, "undo did not restore marks removed by the crop")
        editor.model.dismissFinishPrompt()
        editor.model.use(.crop)
        editor.model.beginCrop(at: CGPoint(x: 8, y: 8), tolerance: 6)
        editor.model.updateCrop(to: CGPoint(x: 90, y: 90), constrain: false)
        editor.model.endCrop()
        try require(editor.model.finishPrompt == nil && editor.model.canApplyCrop, "cropping alone highlighted a button")
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        for (name, appearance) in [("image-editor-crop-light", NSAppearance.Name.aqua), ("image-editor-crop-dark", .darkAqua)] {
            editor.window?.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(150))
            try SelfTest.render(editor.window!.contentView!, to: directory.appendingPathComponent("\(name).png"))
        }
        editor.complete()
        try require(!editor.model.isSaving && editor.model.finishPrompt == .applyCrop
                    && editor.model.error == ImageEditorModel.pendingCropMessage,
                    "finishing with a pending crop did not highlight apply")
        editor.model.cancelTransient()
        try require(editor.model.cropRect == nil && editor.model.finishPrompt == .complete,
                    "cancelling the crop did not point the highlight back at save")
        editor.model.use(.draw, tool: .rectangle)

        editor.model.clear(); try require(editor.model.annotations.isEmpty, "clear did not remove marks")
        editor.model.undo(); try require(editor.model.annotations == annotations, "clear was not undoable")
        editor.model.redo(); editor.model.undo()
        editor.model.use(.draw, tool: .rectangle)
        for (name, appearance) in [("image-editor-light", NSAppearance.Name.aqua), ("image-editor-dark", .darkAqua)] {
            editor.window?.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(200))
            try SelfTest.render(editor.window!.contentView!, to: directory.appendingPathComponent("\(name).png"))
        }
        let annotated = try editor.model.png()
        try annotated.write(to: directory.appendingPathComponent("annotated-image.png"))
        editor.complete(); editor.complete()
        await editor.saveTask?.value
        try require(delegate.imageEditorController == nil && !model.isEditingImage && model.pasteboard.data(forType: .png) == annotated,
                    "completion failed to close the editor or copy rendered pixels")
        model.monitor.poll()
        let first = try await imageClip(model, data: annotated)
        try require(first.copyCount == 1 && first.title.contains("800 × 480"), "save duplicated the image or changed resolution")
        try require(try await model.store.thumbnail(for: first.id) != nil, "edited image has no thumbnail")

        // Existing history/preview routes open the same editor and preserve the original clip.
        model.preview = first
        await model.editImage(first).value
        let historyEditor = try activeEditor(delegate)
        try require(presented.count == 4 && presented.last == historyEditor.window.map(ObjectIdentifier.init),
                    "history image editing bypassed shared window presentation")
        try require(historyEditor.model.tool == .rectangle, "history image editor did not open on the rectangle tool")
        try require(historyEditor.model.lineWidth == 14 && historyEditor.model.finishPrompt == nil,
                    "history editing did not reuse the 14 px default, or highlighted save immediately")
        try require(model.preview == nil, "image preview was not dismissed before editing")
        add(.line, from: CGPoint(x: 60, y: 420), to: CGPoint(x: 300, y: 420), to: historyEditor.model)
        historyEditor.complete(); await historyEditor.saveTask?.value
        let originalPayload = try await model.store.payload(for: first.id)
        try require(originalPayload.flatMap(ClipboardReader.imageData) == annotated, "editing history overwrote the original")

        let beforeEdit = model.pasteboard.changeCount
        let beforeIDs = model.clips.map(\.id)
        let beforeScroll = model.scrollToSelectionToken
        await model.editContent(first).value
        let inPlace = try activeEditor(delegate)
        add(.rectangle, from: CGPoint(x: 20, y: 80), to: CGPoint(x: 90, y: 160), to: inPlace.model)
        let changedPNG = try inPlace.model.png()
        inPlace.complete(); await inPlace.saveTask?.value
        let updatedImage = try await imageClip(model, data: changedPNG)
        try require(updatedImage.id == first.id && updatedImage.copyCount == first.copyCount &&
                    model.clips.map(\.id) == beforeIDs && model.pasteboard.changeCount == beforeEdit,
                    "in-place image editing created a copy, moved the item or wrote to the clipboard")
        try require(model.selectedID == first.id && model.scrollToSelectionToken > beforeScroll,
                    "saving an edit did not reveal the edited card")

        // No marks is a valid finish; repeated screenshots still use normal deduplication.
        model.preferences.soundEnabled = false
        for _ in 0..<2 {
            model.onScreenshot?(); await delegate.screenshotTask?.value
            let current = try activeEditor(delegate)
            current.complete(); await current.saveTask?.value
        }
        let unchanged = try ImageAnnotationRenderer.png(image: ImageAnnotationRenderer.image(from: png), annotations: [])
        try require(try await imageClip(model, data: unchanged).copyCount == 2 && !capturedSound,
                    "unmarked repeat capture did not deduplicate or ignored sound preferences")
        let beforeCancel = model.pasteboard.changeCount
        capture = { nil }
        model.onScreenshot?(); await delegate.screenshotTask?.value
        try require(delegate.imageEditorController == nil && model.pasteboard.changeCount == beforeCancel && model.error == nil,
                    "cancelled capture opened an editor or touched the clipboard")
        capture = { png }
        model.onScreenshot?(); await delegate.screenshotTask?.value
        let cancelled = try activeEditor(delegate)
        add(.line, from: .zero, to: CGPoint(x: 120, y: 70), to: cancelled.model)
        try require(!cancelled.windowShouldClose(cancelled.window!) && cancelled.model.confirmDiscard,
                    "closing discarded unfinished marks without confirmation")
        cancelled.discard()
        try require(model.pasteboard.changeCount == beforeCancel && !model.isEditingImage, "discard changed clipboard content")

        let beforePrivacy = try await model.store.stats().count
        model.togglePause()
        model.onScreenshot?(); await delegate.screenshotTask?.value
        let paused = try activeEditor(delegate)
        model.togglePause()
        add(.line, from: .zero, to: CGPoint(x: 100, y: 70), to: paused.model)
        paused.complete(); await paused.saveTask?.value
        model.monitor.poll()
        try require(try await model.store.stats().count == beforePrivacy, "resuming during editing saved a paused capture")

        model.onScreenshot?(); await delegate.screenshotTask?.value
        let laterPaused = try activeEditor(delegate)
        model.togglePause()
        laterPaused.complete(); await laterPaused.saveTask?.value
        model.togglePause(); model.monitor.poll()
        model.preferences.excludedApps = "com.example.private"
        delegate.showImageEditor(data: png, sourceBundleID: "com.example.private", sourceName: "Private", recordInHistory: true)
        let excluded = try activeEditor(delegate)
        excluded.complete(); await excluded.saveTask?.value
        model.monitor.poll()
        try require(try await model.store.stats().count == beforePrivacy, "paused or excluded edit entered history")
        model.preferences.excludedApps = ""

        // Editing does not suspend ordinary clipboard monitoring.
        model.onScreenshot?(); await delegate.screenshotTask?.value
        let concurrent = try activeEditor(delegate)
        model.pasteboard.clearContents(); model.pasteboard.setString("copy while annotating", forType: .string)
        model.monitor.poll()
        concurrent.complete(); await concurrent.saveTask?.value
        let allClips = try await model.store.clips()
        try require(allClips.contains(where: { $0.text == "copy while annotating" }), "editing stopped ordinary capture")

        capture = { throw ScreenshotFailure.captureFailed }
        model.onScreenshot?(); await delegate.screenshotTask?.value
        try require(model.error?.contains("系统截图失败") == true && !model.isTakingScreenshot, "capture failure left the action busy")
        capture = { Data("invalid image".utf8) }
        model.onScreenshot?(); await delegate.screenshotTask?.value
        try require(delegate.imageEditorController == nil && model.error != nil, "invalid image opened an editor")
        let previousCaptures = captures
        delegate.screenshotEnvironment.sleep = { _ in delegate.cancelScreenshot() }
        delegate.takeScreenshotAction()
        await delegate.screenshotTask?.value
        try require(captures == previousCaptures && cancellations == 1 && !model.isTakingScreenshot, "menu cancellation still launched capture")
        model.onScreenshot?(); delegate.cancelScreenshot(); await delegate.screenshotTask?.value
        try require(captures == previousCaptures && cancellations == 2 && !model.isTakingScreenshot, "cancelled screenshot still launched")

        for clip in try await model.store.clips() where !originalIDs.contains(clip.id) { try await model.store.delete(clip.id) }
        await model.reload()
        print("Screenshot/annotation checks passed: capture, native canvas, tools, move/delete, crop, undo/redo, export, history editing, privacy and cancellation")
    }

    private static func verifyTextEntry(in editor: ImageEditorWindowController, canvas: AnnotationCanvasView,
                                        directory: URL) async throws {
        editor.model.use(.draw, tool: .text)
        editor.model.text = "重点关注这里"
        try require(editor.model.finishTextEntry(fromTextField: true)
                    && editor.model.mode == .draw && editor.model.autoSelectTask != nil,
                    "return after text did not defer selection")
        let pending = editor.model.autoSelectTask
        editor.model.use(.draw, tool: .rectangle)
        try require(pending?.isCancelled == true && !editor.model.finishTextEntry(fromTextField: true)
                    && editor.model.mode == .draw && editor.model.tool == .rectangle,
                    "switching tools did not cancel pending text selection")
        editor.model.use(.draw, tool: .text)
        editor.model.finishTextEntry(fromTextField: true)
        let beforeEdit = editor.model.autoSelectTask
        editor.model.text = " \n "
        try require(editor.model.finishTextEntry(fromTextField: true)
                    && beforeEdit?.isCancelled == true && editor.model.autoSelectTask == nil
                    && editor.model.mode == .draw && editor.model.error == ImageEditorModel.missingTextMessage,
                    "blank text return left the text tool")
        try require(!editor.model.finishTextEntry(fromTextField: false) && editor.model.mode == .draw,
                    "return away from the text field treated blank text as finished")
        let ret = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                    windowNumber: editor.window!.windowNumber, context: nil, characters: "\r",
                                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        editor.model.text = ""
        let content = editor.window!.contentView!
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let field = findView(NSTextField.self, in: content), editor.window!.makeFirstResponder(field),
              let input = field.currentEditor() as? NSTextView else { throw SelfTest.Failure("annotation text field missing") }
        input.insertText("重点关注这里", replacementRange: input.selectedRange())
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await Task.sleep(for: .milliseconds(150))
        guard let firstReturn = editor.model.autoSelectTask else { throw SelfTest.Failure("text field did not submit") }
        editor.window?.makeFirstResponder(canvas)
        let submitted = ContinuousClock.now
        NSApp.sendEvent(ret)
        try require(firstReturn.isCancelled && editor.model.mode == .draw && editor.model.error == nil,
                    "canvas return did not restart the text selection delay")
        let point = CGPoint(x: 420, y: 90)
        drag(canvas, in: editor, from: point, to: point)
        try require(editor.model.mode == .draw && editor.model.annotations.last?.text == "重点关注这里",
                    "text placement was unavailable during the delay")
        try SelfTest.render(content, to: directory.appendingPathComponent("image-editor-text.png"))
        await editor.model.autoSelectTask?.value
        try require(submitted.duration(to: .now) >= .seconds(10) && editor.model.mode == .select
                    && editor.model.tool == .text && editor.model.text == "重点关注这里",
                    "text tool did not return to selection after ten seconds")
        try await Task.sleep(for: .milliseconds(150))
        try SelfTest.render(content, to: directory.appendingPathComponent("image-editor-select.png"))
    }

    private static func verifyFrozenDisplays(_ png: Data, directory: URL) async throws {
        let primary = try ImageAnnotationRenderer.image(from: png)
        let frames = [CGRect(x: 0, y: 0, width: 800, height: 480), CGRect(x: -640, y: 0, width: 640, height: 400)]
        var finished: [Int] = []
        let screens = try await ScreenshotFrozenDisplay.captureAll(frames: frames) { index in
            // Hold the primary until the secondary completes. Bound the wait if capture regresses to serial.
            let deadline = ContinuousClock.now + .seconds(1)
            while index == 0 && finished.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            finished.append(index)
            return primary
        }
        try require(finished == [1, 0] && screens.map(\.frame) == frames && screens[1].quartzFrame.minY == 80,
                    "display capture serialized or changed the primary origin")
        let picker = ScreenshotSelectionController(screenFrames: frames, screenshots: screens, isSelfTest: true)
        picker.begin { _ in }
        defer { picker.cancel() }
        guard let background = picker.panels[0].contentView as? NSImageView else { throw SelfTest.Failure("frozen background missing") }
        let point = CGPoint(x: 250, y: 150)
        try require(background.hitTest(point) === picker.views[0], "frozen image intercepted mouse input")
        picker.mouseDown(at: point)
        picker.move(to: CGPoint(x: 620, y: 340))
        let url = directory.appendingPathComponent("screenshot-frozen.png")
        try SelfTest.render(background, to: url)
        guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)),
              let inside = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB),
              let outside = bitmap.colorAt(x: bitmap.pixelsWide / 8, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB),
              inside.alphaComponent > 0.99, inside.redComponent > 0.95,
              outside.alphaComponent > 0.99, outside.redComponent < inside.redComponent else {
            throw SelfTest.Failure("selection overlay erased the frozen image or lost its shading")
        }
    }

    private static func activeEditor(_ delegate: AppDelegate) throws -> ImageEditorWindowController {
        guard let editor = delegate.imageEditorController else { throw SelfTest.Failure("screenshot did not open an editor") }
        return editor
    }

    private static func findView<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let match = view as? View { return match }
        return view.subviews.lazy.compactMap { findView(type, in: $0) }.first
    }

    private static func drag(_ canvas: AnnotationCanvasView, in editor: ImageEditorWindowController,
                             from start: CGPoint, to end: CGPoint) {
        for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            let location = canvas.convert(CGPoint(x: canvas.imageRect.minX + point.x * canvas.imageRect.width / editor.model.size.width,
                                                  y: canvas.imageRect.minY + point.y * canvas.imageRect.height / editor.model.size.height), to: nil)
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                           windowNumber: editor.window!.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
    }

    private static func add(_ tool: AnnotationTool, from start: CGPoint, to end: CGPoint,
                            to model: ImageEditorModel, constrain: Bool = false) {
        model.use(.draw, tool: tool); model.begin(at: start); model.update(to: end, constrain: constrain); model.end()
    }

    private static func imageClip(_ model: AppModel, data: Data) async throws -> Clip {
        let fingerprint = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.png.rawValue: data])]).fingerprint
        guard let clip = try await model.store.clips().first(where: { $0.fingerprint == fingerprint }) else {
            throw SelfTest.Failure("edited image did not reach the shared capture queue")
        }
        return clip
    }

    private static func image() throws -> Data {
        let image = NSImage(size: NSSize(width: 800, height: 480), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor(srgbRed: 0.93, green: 0.95, blue: 0.98, alpha: 1).setFill()
            NSRect(x: 0, y: 400, width: 800, height: 80).fill()
            ("项目进度 · 演示图片" as NSString).draw(at: NSPoint(x: 40, y: 425), withAttributes: [.font: NSFont.systemFont(ofSize: 25, weight: .semibold), .foregroundColor: NSColor.darkGray])
            for (text, x, y) in [("本周计划", 95.0, 320.0), ("完成截图与标注功能", 95.0, 180.0), ("待确认", 555.0, 245.0)] {
                (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 23), .foregroundColor: NSColor.darkGray])
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw SelfTest.Failure("image fixture failed") }
        return png
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTest.Failure(message) }
    }
}
