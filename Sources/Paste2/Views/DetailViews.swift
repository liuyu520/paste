import SwiftUI
import Paste2Core

/// A read-only peek uses the card's cached thumbnail and search match. It never
/// opens the original file, fetches a URL or becomes the destination of a paste.
struct HoverPreviewContent: View {
    let clip: Clip
    let thumbnail: NSImage?
    let match: Text?
    var width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(clip.kind == .image ? clip.title : clip.kind.label, systemImage: clip.kind.symbol)
                    .foregroundStyle(Palette.tint(clip.kind))
                Spacer()
                Text(clip.sourceName).foregroundStyle(.secondary)
            }.font(.system(size: 12, weight: .medium)).lineLimit(1)
            Divider()
            contents.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
                           alignment: .topLeading).clipped()
        }
        .padding(16).frame(width: width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.12)))
    }

    @ViewBuilder private var contents: some View {
        if clip.kind == .image, let thumbnail {
            VStack(spacing: 8) {
                PreviewImage(image: thumbnail)
                if let match { match.lineLimit(2).font(.callout) }
            }
        } else if clip.kind == .color, let color = Palette.hex(clip.text) {
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 8).fill(color)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
                HStack {
                    Text(clip.text.uppercased()).bold()
                    Spacer()
                    if let rgb = NSColor(color).usingColorSpace(.sRGB) {
                        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                        Text("RGB " + components.map { String(Int(($0 * 255).rounded())) }.joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                }.font(.system(size: 14, design: .monospaced))
            }
        } else if let match {
            match.font(.system(size: 14, design: clip.kind == .code ? .monospaced : .default)).lineSpacing(4)
        } else {
            let text = String((clip.text.isEmpty ? clip.title : clip.text).prefix(1600))
            if clip.kind == .text {
                let document = MarkdownCardBodyView(text: text, fontSize: 14, accentColor: Palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    document
                    // Preserve the heading of an oversized document and hint at the rest.
                    document.frame(minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                        .mask {
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 24)
                            }
                        }
                }
            } else {
                Text(verbatim: text).font(.system(size: 14, design: clip.kind == .code ? .monospaced : .default))
                    .lineSpacing(4)
            }
        }
    }
}

private struct PreviewImage: View {
    let image: NSImage
    var body: some View {
        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Attach to the actual card, including when its position is clamped at a shelf edge.
struct HoverPreviewAnchor: NSViewRepresentable {
    let content: HoverPreviewContent

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.content = content
        view.needsLayout = true
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.dismiss() }

    final class Anchor: NSView {
        var content: HoverPreviewContent?
        private var panel: NSPanel?

        override func layout() {
            super.layout()
            guard var content, let parent = window, parent.isVisible, parent.attachedSheet == nil,
                  let screen = parent.screen, bounds.width > 0 else { dismiss(); return }
            let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            let y = parent.frame.maxY + 8
            let maxHeight = min(280, available.maxY - y)
            guard maxHeight >= 120 else { dismiss(); return }
            content.width = min(content.width, available.width)
            let host: NSHostingView<HoverPreviewContent>
            if let existing = panel?.contentView as? NSHostingView<HoverPreviewContent> {
                host = existing
                host.rootView = content
            } else {
                host = NSHostingView(rootView: content)
                host.sizingOptions = [.intrinsicContentSize]
            }
            let media = content.clip.kind == .image || content.clip.kind == .color
            let height = media ? maxHeight : min(maxHeight, max(110, ceil(host.intrinsicContentSize.height)))
            let midX = parent.convertToScreen(convert(bounds, to: nil)).midX
            let x = min(max(midX - content.width / 2, available.minX), available.maxX - content.width)
            let frame = NSRect(x: x, y: y, width: content.width, height: height)
            if let panel {
                panel.setFrame(frame, display: true)
                return
            }
            let peek = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
            peek.isOpaque = false
            peek.backgroundColor = .clear
            peek.hasShadow = true
            peek.ignoresMouseEvents = true
            peek.alphaValue = parent.alphaValue
            peek.appearance = parent.effectiveAppearance
            peek.level = parent.level
            peek.contentView = host
            parent.addChildWindow(peek, ordered: .above)
            panel = peek
        }

        func dismiss() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
        }
    }
}

struct PreviewView: View {
    @ObservedObject var model: AppModel
    let clip: Clip
    var isFloating = false
    var staysOnTop = true
    var onToggleTop: (() -> Void)?
    var onClose: (() -> Void)?
    @State private var text = ""
    @State private var image: NSImage?
    @State private var loading = true
    @State private var showingImageText = false
    @State private var rendersMarkdown = true

    var body: some View {
        Group {
            if showingImageText {
                ImageTextView(title: clip.title,
                    recognize: { try await model.recognizeImageText(id: clip.id, force: $0) },
                    onCopy: { model.copyExtractedText($0, sourceBundleID: clip.sourceBundleID, sourceName: clip.sourceName) },
                    onClose: { showingImageText = false })
                    .onDisappear { model.cancelImageText(id: clip.id) }
            } else { previewContents }
        }
    }

    private var previewContents: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(clip.kind.label, systemImage: clip.kind.symbol).foregroundStyle(Palette.tint(clip.kind))
                Spacer()
                Text(clip.sourceName).foregroundStyle(.secondary)
                IconButton(symbol: "xmark", help: "关闭预览") { close() }
            }.font(.system(size: 12, weight: .medium))
            VStack(alignment: .leading, spacing: 6) {
                Text(clip.title).font(.system(size: 21, weight: .semibold)).lineLimit(2)
                Text("复制 \(clip.copyCount) 次 · \(clip.lastCopied.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let image { PreviewImage(image: image) }
                else {
                    TextContentPreview(text: text.isEmpty ? clip.title : text, kind: clip.kind, rendered: $rendersMarkdown)
                }
            }.frame(height: isFloating ? nil : 310)
                .frame(maxHeight: isFloating ? .infinity : nil)
            if isFloating, let error = model.error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if isFloating {
                    Button { onToggleTop?() } label: {
                        Label(staysOnTop ? "保持置顶" : "普通窗口", systemImage: staysOnTop ? "pin.fill" : "pin.slash")
                    }.help("仅调整窗口层级，不改变历史置顶或收藏")
                        .accessibilityIdentifier("floating-preview-on-top")
                } else {
                    Button("悬浮显示") { model.requestFloatPreview(clip) }
                        .accessibilityIdentifier("float-preview")
                }
                Spacer()
                if clip.kind == .image {
                    Button("提取文字…") { showingImageText = true }.disabled(loading)
                    Button("标注图片…") { model.editImage(clip) }.disabled(loading)
                }
                if clip.webURL != nil {
                    Button("在内置浏览器打开") { model.openInBrowser(clip) }
                }
                if FolderLocations.canOffer(kind: clip.kind, text: clip.text) {
                    Button(NimbleCommander.actionTitle) { model.openInNimbleCommander(clip) }
                        .help("文件夹直接打开；文件则打开它所在的文件夹")
                        .accessibilityIdentifier("open-in-nimble-commander")
                }
                Button("完成") { close() }.keyboardShortcut(.cancelAction)
                Button("复制") { model.onUse?(clip, false, true); if !isFloating { close() } }.buttonStyle(.borderedProminent)
            }
        }.padding(26).frame(width: isFloating ? nil : 620)
        .task(id: clip.fingerprint) {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                if let payload = try await model.store.payload(for: clip.id) {
                    guard !Task.isCancelled else { return }
                    if clip.kind == .image, let data = ClipboardReader.imageData(payload) { image = NSImage(data: data) }
                    text = clip.kind == .file ? clip.text : ClipboardReader.plainText(payload)
                }
            } catch { model.report(error) }
        }
    }

    private func close() { if let onClose { onClose() } else { model.preview = nil } }
}

struct EditorView: View {
    @ObservedObject var model: AppModel
    let request: EditorRequest
    @State private var text: String
    @State private var color: String
    @State private var saving = false
    @State private var saveError: String?
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    init(model: AppModel, request: EditorRequest) {
        self.model = model; self.request = request
        _text = State(initialValue: request.initialText)
        if case .board(let board) = request { _color = State(initialValue: board?.color ?? "blue") }
        else { _color = State(initialValue: "blue") }
    }

    private var hasUnsavedText: Bool { request.isMultiline && request.hasTextChanges(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(request.title).font(.system(size: 20, weight: .semibold))
            if request.isMultiline {
                TextEditor(text: $text).font(.system(size: 13, design: .monospaced)).padding(8)
                    .frame(height: 200).background(.background, in: RoundedRectangle(cornerRadius: 8)).focused($focused)
                if case .content = request {
                    Text("修改后的内容将以纯文本保存到原记录。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                TextField(request.isBoard ? "例如：工作、常用命令、灵感" : "片段名称", text: $text)
                    .textFieldStyle(.roundedBorder).focused($focused)
            }
            if request.isBoard {
                HStack(spacing: 12) {
                    Text("颜色").font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(Palette.boardColors, id: \.self) { choice in
                        Button { color = choice } label: {
                            Circle().fill(Palette.color(choice)).frame(width: 22, height: 22)
                                .overlay { if color == choice { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) } }
                        }.buttonStyle(.plain).accessibilityLabel(choice)
                    }
                }
            }
            if let saveError {
                Text(saveError).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") {
                    if hasUnsavedText { confirmDiscard = true }
                    else { model.editor = nil }
                }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard !saving else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await model.saveEditor(request, text: text, color: color) }
                        catch { saveError = error.localizedDescription }
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(request.isMultiline ? KeyboardShortcut(.return, modifiers: .command) : .defaultAction)
                    .help(request.isMultiline ? "保存（⌘Return）" : "保存（Return）")
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(28).frame(width: 430).disabled(saving)
            .interactiveDismissDisabled(saving || hasUnsavedText)
            .alert("放弃这次编辑？", isPresented: $confirmDiscard) {
                Button("继续编辑", role: .cancel) { focused = true }
                Button("放弃修改", role: .destructive) { model.editor = nil }
            }
            .onAppear { focused = true }
    }
}
