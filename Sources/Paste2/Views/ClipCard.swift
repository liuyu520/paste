import SwiftUI
import UniformTypeIdentifiers
import Paste2Core

/// The string representation still serves board drops; only our own drags can reorder history.
@MainActor
struct HistoryClipDropDelegate: DropDelegate {
    static let typeIdentifier = "local.paste2.history-clip"
    let model: AppModel
    let targetID: String
    @Binding var dropAfter: Bool?

    /// 自定义类型负责历史重排。同时带上纯文本，是因为系统放置过滤只认已经在拖动板上的类型。
    static var acceptedDropTypes: [UTType] {
        [UTType(typeIdentifier) ?? .data, .utf8PlainText]
    }

    static func provider(for id: String) -> NSItemProvider {
        let data = Data(id.utf8) as NSData
        let provider = NSItemProvider(item: data, typeIdentifier: typeIdentifier)
        provider.registerObject(id as NSString, visibility: .all)
        return provider
    }

    private var canMove: Bool {
        guard let id = model.draggedClipID else { return false }
        return model.canMoveHistoryClip(id, relativeTo: targetID)
    }

    func validateDrop(info: DropInfo) -> Bool {
        canMove && info.hasItemsConforming(to: Self.acceptedDropTypes)
    }

    func dropEntered(info: DropInfo) { updateIndicator(at: info.location) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateIndicator(at: info.location)
        return DropProposal(operation: canMove ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) { dropAfter = nil }

    func updateIndicator(at location: CGPoint) {
        dropAfter = canMove ? location.x >= ClipCard.width / 2 : nil
    }

    func performDrop(info: DropInfo) -> Bool {
        performDrop(providers: info.itemProviders(for: [Self.typeIdentifier]), at: info.location)
    }

    // Also exercised by the isolated app smoke test with real NSItemProviders, without system input.
    func performDrop(providers: [NSItemProvider], at location: CGPoint) -> Bool {
        dropAfter = nil
        guard canMove, let id = model.draggedClipID, providers.count == 1,
              let provider = providers.first, provider.hasItemConformingToTypeIdentifier(Self.typeIdentifier) else { return false }
        let filter = model.historyFilter
        let after = location.x >= ClipCard.width / 2
        provider.loadDataRepresentation(forTypeIdentifier: Self.typeIdentifier) { [weak model] data, error in
            Task { @MainActor in
                guard let model, model.draggedClipID == id else { return }
                model.draggedClipID = nil
                guard error == nil, data == Data(id.utf8), model.historyFilter == filter else { return }
                await model.moveHistoryClip(id, relativeTo: targetID, after: after)?.value
            }
        }
        return true
    }
}

/// macOS 26 默认不允许应用内移动。不声明的话，卡片能被拖起来，但松手不会换位置。
private struct HistoryDragMoveConfiguration: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            if enabled {
                content.dragConfiguration(DragConfiguration(allowMove: true))
            } else {
                content
            }
        } else {
            content
        }
    }
}

/// 置顶 and 收藏 cards are used by one click; other cards keep click-to-select, double-click-to-use.
/// The single-click card carries no double-tap gesture, because SwiftUI would otherwise hold the
/// single tap back until the double-click interval expires.
private struct CardTapGesture: ViewModifier {
    let model: AppModel
    let clip: Clip

    func body(content: Content) -> some View {
        if model.usesOnSingleClick(clip) {
            content.onTapGesture {
                guard model.takeHistoryDragClick() else { return }
                model.selectedID = clip.id
                model.useOnSingleClick(clip)
            }
        } else {
            content.onTapGesture(count: 2) {
                guard model.takeHistoryDragClick() else { return }
                model.selectedID = clip.id
                model.use(clip, action: .automatic)
            }
            .onTapGesture {
                guard model.takeHistoryDragClick() else { return }
                model.selectedID = clip.id
            }
        }
    }
}

struct ClipCard: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let clip: Clip
    let index: Int
    let height: CGFloat
    @State private var thumbnail: NSImage?
    @State private var excerpt: SearchExcerpt?
    @State private var hovered = false
    @State private var dropAfter: Bool?
    static let width: CGFloat = 230
    static let headerHeight: CGFloat = 36
    static let actionInset: CGFloat = 8
    static let pasteWidth: CGFloat = 40
    static let actionGap: CGFloat = 4
    static let quickActionWidth: CGFloat = 24
    private var selected: Bool { model.selectedID == clip.id }
    private var tint: Color { Palette.tint(clip.kind) }
    private var borderColor: Color {
        if selected { return Palette.accent }
        return hovered ? Palette.accent.opacity(0.55) : .primary.opacity(0.08)
    }
    private var historyPinTitle: String {
        clip.isHistoryPinned ? "取消置顶" : model.collection == AppModel.historyCollection ? "置顶" : "在历史中置顶"
    }

    private var draggableCard: some View {
        cardSurface
            .contextMenu { contextMenu }
            .modifier(CardTapGesture(model: model, clip: clip))
            .onDrag {
                model.resetCardHover()
                model.draggedClipID = clip.id
                model.suppressHistoryClick = true
                return HistoryClipDropDelegate.provider(for: clip.id)
            }
            .modifier(HistoryDragMoveConfiguration(enabled: model.canReorderHistory))
            .onDrop(of: HistoryClipDropDelegate.acceptedDropTypes,
                    delegate: HistoryClipDropDelegate(model: model, targetID: clip.id, dropAfter: $dropAfter))
            .overlay(alignment: dropAfter == true ? .trailing : .leading) {
                if dropAfter != nil {
                    Capsule().fill(Palette.accent).frame(width: 3)
                        .padding(.vertical, 4).offset(x: dropAfter == true ? 7 : -7)
                        .allowsHitTesting(false)
                }
            }
    }

    private var interactiveCard: some View {
        draggableCard
            // Sibling controls stay outside the card's click-to-paste and drag gestures.
            .overlay(alignment: .topTrailing) { headerActions }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if !hovered { hovered = true }
                    if point.y < Self.headerHeight && point.x >= Self.width - headerActionsWidth {
                        model.leaveHistoryCard(clip.id)
                    } else {
                        model.hoverHistoryCard(clip.id, at: NSEvent.mouseLocation)
                    }
                case .ended:
                    hovered = false
                    model.leaveHistoryCard(clip.id)
                }
            }
            .onDisappear { model.leaveHistoryCard(clip.id) }
            .background {
                if model.hoverFeedback.previewID == clip.id {
                    HoverPreviewAnchor(content: HoverPreviewContent(clip: clip, thumbnail: thumbnail,
                        match: excerpt.flatMap { $0.field == .source ? nil : highlighted($0) }))
                        .allowsHitTesting(false)
                }
            }
    }

    var body: some View {
        interactiveCard
            .task(id: clip.fingerprint) {
                if clip.kind == .image {
                    let image = await model.thumbnail(for: clip)
                    if !Task.isCancelled { thumbnail = image }
                }
            }
            .task(id: model.refreshToken) {
                excerpt = nil
                guard !model.query.isEmpty, model.matchesSearch(clip) else { return }
                let next = try? await model.store.searchExcerpt(for: clip, query: model.query)
                if !Task.isCancelled { excerpt = next }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(clip.kind.label)，\(clip.title)，来自\(clip.sourceName)")
            .accessibilityValue(clip.isHistoryPinned ? "已在历史中置顶" : "")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction(named: "黏贴", paste)
            .accessibilityAction(named: "复制") { model.use(clip, action: .copy) }
            .accessibilityAction(named: "预览") { model.preview = clip }
            .accessibilityActions { editButton }
            .accessibilityAction(named: "悬浮显示") { model.requestFloatPreview(clip) }
            .accessibilityAction(named: historyPinTitle) { model.toggleHistoryPin(clip) }
            .accessibilityAction(named: "向前移动") { model.moveHistoryClip(clip.id, offset: -1) }
            .accessibilityAction(named: "向后移动") { model.moveHistoryClip(clip.id, offset: 1) }
    }

    private var showsActions: Bool {
        hovered && model.collection == AppModel.historyCollection && model.aroundID == nil
    }

    private var headerActionsWidth: CGFloat {
        let tools = showsActions ? Self.quickActionWidth * (clip.canEditContent ? 5 : 4) + Self.actionGap : 0
        return tools + Self.pasteWidth + Self.actionInset
    }

    private func paste() {
        model.selectedID = clip.id
        model.use(clip, action: .paste)
    }

    private var headerActions: some View {
        HStack(spacing: Self.actionGap) {
            if showsActions { quickActions }
            Button(action: paste) {
                Text("黏贴").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(red: 1, green: 0.54, blue: 0.51)
                                                         : Color(red: 0.77, green: 0.12, blue: 0.11))
                    .frame(width: Self.pasteWidth, height: 26)
                    .background(.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("黏贴到打开面板前的应用（回车）")
            .accessibilityIdentifier("paste-clip-\(clip.id)")
        }
        .padding(.trailing, Self.actionInset).frame(height: Self.headerHeight)
    }

    private var quickActions: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "doc.on.doc", help: "复制", width: Self.quickActionWidth) { model.use(clip, action: .copy) }
            IconButton(symbol: clip.isHistoryPinned ? "pin.fill" : "pin", help: historyPinTitle, width: Self.quickActionWidth) {
                model.toggleHistoryPin(clip)
            }
            IconButton(symbol: clip.isPinned ? "star.fill" : "star", help: clip.isPinned ? "取消收藏" : "收藏并复制",
                       width: Self.quickActionWidth) {
                model.togglePin(clip)
            }
            if clip.canEditContent {
                IconButton(symbol: "pencil", help: "编辑", width: Self.quickActionWidth) { model.editContent(clip) }
            }
            IconButton(symbol: "trash", help: "删除…", width: Self.quickActionWidth) { model.requestDelete(clip) }
        }
    }

    @ViewBuilder private var hoverBorder: some View {
        // Even fully transparent swatches need a visible stroke.
        let swatch = clip.kind == .color ? Palette.hex(clip.text) : nil
        let color = swatch.map { Color(nsColor: NSColor($0).withAlphaComponent(1)) } ?? tint
        let outline = RoundedRectangle(cornerRadius: 12)
        if let dwell = model.hoverFeedback.dwell, dwell.id == clip.id, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let progress = context.date.timeIntervalSince(dwell.start) / dwell.duration
                outline.inset(by: 1).trim(from: 0, to: min(1, max(0, progress)))
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        } else if let highlight = model.hoverFeedback.highlight, highlight.id == clip.id {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                let progress = context.date.timeIntervalSince(highlight.start) / AppModel.hoverHighlightDuration
                let pulse = reduceMotion ? 1 : pow(sin(.pi * 3 * progress), 2)
                outline.strokeBorder(color, lineWidth: 3)
                    .shadow(color: swatch == nil ? .clear : .primary.opacity(0.35), radius: 1)
                    .shadow(color: color.opacity(0.65), radius: 5)
                    .opacity(pulse)
            }
        }
    }

    private var cardSurface: some View {
        cardContent
            .frame(width: Self.width, height: height)
            .background {
                Color(nsColor: .controlBackgroundColor)
                    .overlay {
                        if clip.isHistoryPinned {
                            Palette.accent.opacity(colorScheme == .dark ? 0.22 : 0.10)
                        }
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(borderColor, lineWidth: selected ? 2 : 1))
            .overlay { hoverBorder.allowsHitTesting(false).accessibilityHidden(true) }
            .shadow(color: .black.opacity(selected ? 0.10 : 0.035), radius: selected ? 8 : 3, y: 3)
            .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: clip.kind.symbol).font(.system(size: 12, weight: .semibold)).frame(width: 17)
                Text(clip.kind.label).font(.system(size: 11, weight: .semibold)).fixedSize()
                if !showsActions {
                    Spacer(minLength: 0)
                    if model.collection == AppModel.temporaryCollection && clip.kind != .image && clip.kind != .file {
                        let position = model.mergeSelection.firstIndex(of: clip.id)
                        Button { model.toggleMergeSelection(clip.id) } label: {
                            if let position { Text("\(position + 1)").monospacedDigit() }
                            else { Image(systemName: "circle") }
                        }.buttonStyle(.plain).accessibilityLabel(position == nil ? "选入合并复制" : "从合并复制中移除")
                        .help("按点击顺序合并复制")
                    }
                    if clip.isHistoryPinned {
                        Label("置顶", systemImage: "pin.fill").font(.system(size: 10)).help("已在历史中置顶")
                    }
                    if clip.isPinned { Image(systemName: "star.fill").font(.system(size: 10)).help("已收藏") }
                    if index < 9 { Text("⌘\(index + 1)").font(.system(size: 10, weight: .medium, design: .rounded)).opacity(0.6) }
                }
            }
            .foregroundStyle(tint).lineLimit(1)
            .padding(.leading, 11).padding(.trailing, headerActionsWidth + (showsActions ? 0 : 6))
            .frame(width: Self.width, height: Self.headerHeight, alignment: .leading)
            .background(tint.opacity(0.09))

            preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()

            HStack(spacing: 7) {
                SourceIcon(bundleID: clip.sourceBundleID).frame(width: 15, height: 15)
                if let excerpt, excerpt.field == .source, !model.query.isEmpty {
                    highlighted(excerpt).font(.system(size: 10)).lineLimit(1)
                } else {
                    Text(clip.sourceName).font(.system(size: 10)).lineLimit(1)
                }
                Spacer(minLength: 3)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    if model.aroundID != nil {
                        Text(clip.lastCopied, format: .dateTime.month().day().hour().minute().second())
                            .font(.system(size: 10)).monospacedDigit()
                    } else if model.collection == AppModel.temporaryCollection, let deadline = clip.temporaryUntil {
                        let minutes = max(0, Int(ceil(deadline.timeIntervalSince(context.date) / 60)))
                        if minutes <= 60 {
                            Text("即将移出 · \(minutes) 分钟").foregroundStyle(.orange).font(.system(size: 10)).lineLimit(1)
                        } else {
                            Text("剩余 \(minutes / 60) 小时 \(minutes % 60) 分钟").font(.system(size: 10)).lineLimit(1)
                        }
                    } else {
                        Text(age(at: context.date)).font(.system(size: 10)).lineLimit(1)
                    }
                }
            }
            .foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 35)
            .overlay(alignment: .top) { Rectangle().fill(.primary.opacity(0.055)).frame(height: 0.5) }
        }
    }

    private func highlighted(_ excerpt: SearchExcerpt) -> Text {
        var value = AttributedString(excerpt.text)
        for range in excerpt.highlights {
            guard let match = Range<AttributedString.Index>(range, in: value) else { continue }
            value[match].backgroundColor = Color.yellow.opacity(colorScheme == .dark ? 0.4 : 0.55)
            value[match].foregroundColor = Color.primary
        }
        return Text(value)
    }

    @ViewBuilder private var preview: some View {
        if let excerpt, !model.query.isEmpty, excerpt.field != .source {
            VStack(alignment: .leading, spacing: 6) {
                if excerpt.field == .imageText {
                    HStack {
                        if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit().frame(maxWidth: 48, maxHeight: 30) }
                        Label("图中文字", systemImage: "text.viewfinder").foregroundStyle(tint).font(.caption)
                    }
                } else if excerpt.field != .title && !clip.text.hasPrefix(clip.title) {
                    Text(clip.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                }
                highlighted(excerpt)
                    .font(.system(size: 12, design: clip.kind == .code ? .monospaced : .default))
                    .lineSpacing(3).lineLimit(6)
            }.padding(14)
        } else {
            originalPreview
        }
    }

    @ViewBuilder private var originalPreview: some View {
        switch clip.kind {
        case .image:
            ZStack {
                Color.primary.opacity(0.035)
                if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit().padding(8) }
                else { Image(systemName: "photo").font(.system(size: 35)).foregroundStyle(tint.opacity(0.45)) }
            }
        case .color:
            ZStack(alignment: .bottomLeading) {
                Palette.hex(clip.text) ?? tint
                Text(clip.text.uppercased()).font(.system(size: 23, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 4, y: 1).padding(16)
            }
        case .link:
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "arrow.up.right.square").font(.system(size: 26, weight: .light)).foregroundStyle(tint)
                Text(clip.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                Text(clip.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
            }.padding(15)
        case .file:
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "doc.fill").font(.system(size: 33)).foregroundStyle(tint.gradient)
                VStack(alignment: .leading, spacing: 7) {
                    Text(clip.title).font(.system(size: 13, weight: .medium)).lineLimit(3)
                    Text(clip.text).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(4)
                }
            }.padding(15)
        case .code:
            HStack(alignment: .top, spacing: 9) {
                Text((1...7).map(String.init).joined(separator: "\n")).foregroundStyle(.tertiary)
                Text(String(clip.text.prefix(800))).foregroundStyle(tint).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.system(size: 11, design: .monospaced)).lineSpacing(4).padding(14)
        case .text:
            VStack(alignment: .leading, spacing: 8) {
                Text(clip.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Text(textBody).font(.system(size: 12)).lineSpacing(4).foregroundStyle(.secondary).lineLimit(5)
            }.padding(15)
        }
    }

    private var textBody: String {
        let text = clip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(clip.title) {
            return String(text.dropFirst(clip.title.count).trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
        }
        return String(text.prefix(800))
    }

    private func age(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(clip.lastCopied)))
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前" }
        if seconds < 86400 { return "\(seconds / 3600) 小时前" }
        return "\(seconds / 86400) 天前"
    }

    @ViewBuilder private var editButton: some View {
        if clip.canEditContent {
            Button("编辑…") { model.editContent(clip) }.help("编辑所选记录（⌘E）")
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button("复制") { model.use(clip, action: .copy) }
        Button("复制为纯文本") { model.use(clip, action: .copy, plainText: true) }
        Button("粘贴到之前的应用", action: paste)
        if clip.webURL != nil {
            Button { model.openInBrowser(clip) } label: { Label("在内置浏览器打开", systemImage: "globe") }
        }
        if FolderLocations.canOffer(kind: clip.kind, text: clip.text) {
            Button(NimbleCommander.actionTitle) { model.openInNimbleCommander(clip) }
        }
        Divider()
        Button("预览") { model.preview = clip }
        Button("查看前后复制的内容") { model.showTimeline(around: clip) }
        editButton
        Button("悬浮显示") { model.requestFloatPreview(clip) }
            .help("打开置顶窗口前会先确认；已经悬浮时直接回到该窗口")
        if clip.kind == .image {
            Button("提取文字…") { model.showImageText(clip) }
            Button { model.editImage(clip) } label: { Label("标注图片…", systemImage: "pencil.tip.crop.circle") }
        }
        Button { model.toggleHistoryPin(clip) } label: {
            Label(historyPinTitle, systemImage: clip.isHistoryPinned ? "pin.slash" : "pin")
        }
        if model.canReorderHistory {
            Button("向前移动") { model.moveHistoryClip(clip.id, offset: -1) }
                .disabled(model.historyMoveTarget(for: clip.id, offset: -1) == nil)
            Button("向后移动") { model.moveHistoryClip(clip.id, offset: 1) }
                .disabled(model.historyMoveTarget(for: clip.id, offset: 1) == nil)
        }
        Button(clip.isPinned ? "取消收藏" : "收藏") { model.togglePin(clip) }
        Menu("加入收藏夹") {
            ForEach(model.boards) { board in Button(board.name) { model.assign(clip.id, to: board) } }
            if model.boards.isEmpty { Text("点击顶部 + 新建收藏夹") }
        }
        if model.currentBoard != nil { Button("从当前收藏夹移除") { model.removeFromCurrentBoard(clip) } }
        Button("重命名…") { model.editor = .rename(clip) }
        if let deadline = clip.temporaryUntil, deadline > Date() {
            Button("从现在起再留 24 小时") { model.renewTemporary(clip.id, deadline: deadline) }
            Button("移出临时区") { model.setTemporary(clip.id, enabled: false) }
        } else {
            Button("加入临时区（24 小时）") { model.setTemporary(clip.id, enabled: true) }
        }
        Divider()
        Button("删除", role: .destructive) { model.requestDelete(clip) }
    }
}

struct SourceIcon: View {
    let bundleID: String
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
        } else {
            Image(systemName: "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }
}
