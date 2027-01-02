import SwiftUI
import Paste2Core
import KeyboardShortcuts

enum ShelfCardLayout {
    static let spacing: CGFloat = 14
    static let padding: CGFloat = 26

    @MainActor
    static func centerX(at index: Int) -> CGFloat {
        padding + CGFloat(index) * (ClipCard.width + spacing) + ClipCard.width / 2
    }

    static func travelTime(_ distance: CGFloat) -> TimeInterval {
        min(0.26, 0.12 + Double(abs(distance)) / 6_000)
    }

    @MainActor
    @discardableResult
    static func reveal(_ index: Int, in scroll: NSScrollView, restoring offset: CGFloat? = nil, animated: Bool = false) -> Bool {
        guard let document = scroll.documentView else { return false }
        document.layoutSubtreeIfNeeded()
        let viewport = scroll.contentView.bounds
        let leading = document.bounds.minX
        let center = leading + centerX(at: index)
        let target = offset ?? (index == 0 ? leading : center - viewport.width / 2)
        let x = min(max(leading, target), max(leading, document.bounds.maxX - viewport.width))
        let distance = abs(x - viewport.minX)
        // A near-center hover should give feedback without nudging the shelf.
        guard distance >= (animated ? 12 : 1) else { return false }
        let origin = NSPoint(x: x, y: viewport.minY)
        if animated {
            NSAnimationContext.current.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                ? 0 : travelTime(distance)
            scroll.contentView.animator().setBoundsOrigin(origin)
        } else {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return true
    }
}

/// Resolve fixed-width card positions after native layout. LazyHStack's cached scroll-to-ID
/// anchors can still point at the old slot after moving an already selected card.
private struct ShelfScrollPosition: NSViewRepresentable {
    let model: AppModel
    let selection: Clip?
    let selectedIndex: Int?
    let request: Int

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.model = model
        view.reveal(selection: selection, index: selectedIndex, request: request)
    }

    final class Anchor: NSView {
        weak var model: AppModel?
        private var selection: Clip?
        private var request: Int?
        private var pendingIndex: Int?
        private var pendingX: CGFloat?

        func reveal(selection: Clip?, index: Int?, request: Int) {
            guard self.selection != selection || self.request != request else { return }
            let restore = model?.restoredScroll
            pendingX = self.request != request && restore?.request == request ? restore?.x : nil
            self.selection = selection
            self.request = request
            pendingIndex = index
            DispatchQueue.main.async { [weak self] in self?.scrollToPendingSelection() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            notifications.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            guard window != nil, let scroll = enclosingScrollView else { return }
            notifications.addObserver(self, selector: #selector(viewportChanged),
                                      name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            DispatchQueue.main.async { [weak self] in self?.scrollToPendingSelection() }
        }

        @objc private func viewportChanged(_ notification: Notification) {
            guard model?.cardScrollView === enclosingScrollView else { return }
            model?.resetCardHover(interruptAnimation: false)
        }

        private func scrollToPendingSelection() {
            guard let scroll = enclosingScrollView, scroll.documentView != nil else { return }
            // A hidden shelf can finish layout after the visible one when both share a model.
            if window?.isVisible == true || model?.cardScrollView?.window?.isVisible != true {
                model?.cardScrollView = scroll
            }
            guard let index = pendingIndex else { return }
            if model?.cardScrollView === scroll { model?.resetCardHover() }
            pendingIndex = nil
            ShelfCardLayout.reveal(index, in: scroll, restoring: pendingX)
            pendingX = nil
        }
    }
}

/// 标题行上的今天。只显示日期和星期，沿用 `Date.FormatStyle`，不含时分秒。
/// 刷新间隔与卡片底部的相对时间相同，面板跨过零点后自动换成下一天。
private struct ShelfTodayLabel: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(Self.text(for: context.date))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    static func text(for date: Date) -> String {
        date.formatted(format)
    }

    /// 界面文案是中文，日期不跟随系统语言；`.complete` 自带星期。
    private static let format = Date.FormatStyle(date: .complete, time: .omitted)
        .locale(Locale(identifier: "zh_Hans_CN"))
}

struct ShelfView: View {
    @ObservedObject var model: AppModel
    @FocusState private var searching: Bool
    /// Where the cursor was when the panel last became key. A panel that appears under a resting
    /// cursor is not a hover: the mouse has to move before a tab switches groups.
    @State private var keyMouseLocation: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().opacity(0.5)
            BatteryWarningView(monitor: model.batteryMonitor)
            if let error = model.error {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.system(size: 11)).lineLimit(2)
                    Spacer()
                    IconButton(symbol: "xmark", help: "关闭提示") { model.error = nil }
                }.padding(.horizontal, 24).padding(.top, 8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if model.aroundID != nil {
                    Button(action: model.leaveTimeline) { Label("返回", systemImage: "chevron.left") }
                        .buttonStyle(.plain).foregroundStyle(Palette.accent)
                    Text("前后复制的内容").font(.system(size: 12, weight: .semibold))
                } else {
                    Text(model.collectionName).font(.system(size: 12, weight: .semibold))
                }
                Text(model.searchSummary).font(.system(size: 11)).foregroundStyle(.secondary)
                if model.canToggleHistoryPins { historyPinFoldButton }
                Text("·").font(.system(size: 11)).foregroundStyle(.quaternary)
                Button(action: model.copyCurrentDate) { ShelfTodayLabel() }
                    .buttonStyle(.plain)
                    .help(Self.copyDateHelp)
                    .accessibilityIdentifier("shelf-today")
                if let kind = model.kind, model.collection != AppModel.imagesCollection {
                    Button { model.kind = nil } label: {
                        HStack(spacing: 4) { Text(kind.label); Image(systemName: "xmark").font(.system(size: 8)) }
                    }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(Palette.accent)
                }
                Spacer()
                if model.collection == AppModel.temporaryCollection {
                    Button("合并复制（\(model.mergeSelection.count)）") { model.copyMergedSelection() }
                        .disabled(model.mergeSelection.count < 2).help("点击文本卡片上的圆圈，按选择顺序以换行合并")
                    if !model.mergeSelection.isEmpty { Button("取消选择") { model.mergeSelection = [] } }
                }
                Button { model.onExportHistory?() } label: {
                    Label(model.isExportingHistory ? "正在导出…" : "导出 Markdown…", systemImage: "square.and.arrow.up")
                }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Palette.accent)
                    .disabled(model.isExportingHistory)
                    .help("导出当前收藏夹、搜索和类型筛选的全部结果")
                    .accessibilityIdentifier("export-history-markdown")
                if let toast = model.toast {
                    Label(toast, systemImage: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.accent)
                    if let action = model.toastAction {
                        Button(action.title) { model.performToastAction(action) }.buttonStyle(.link)
                    }
                } else if model.canReturnFromHover {
                    Button(action: model.returnFromHover) {
                        Label("返回刚才位置", systemImage: "arrow.uturn.backward")
                    }.buttonStyle(.plain).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.accent).accessibilityIdentifier("return-from-hover")
                } else {
                    Text(model.canReorderHistory ? "拖到卡片左 / 右侧调整顺序 · 置顶项优先" : "复制过的，随时找回。")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }.padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 2)
            if model.clips.isEmpty { emptyState.frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { cards.frame(maxWidth: .infinity, maxHeight: .infinity) }
            Divider().opacity(0.5)
            footer
        }
        .background(MaterialBackground())
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.2), lineWidth: 1))
        .tint(Palette.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            keyMouseLocation = NSEvent.mouseLocation
        }
        .onChange(of: model.focusSearchToken) { _, _ in searching = true }
        .sheet(item: $model.preview) { clip in PreviewView(model: model, clip: clip) }
        .sheet(item: $model.editor) { request in EditorView(model: model, request: request) }
        .sheet(item: $model.textRecognitionClip) { clip in
            ImageTextView(title: clip.title,
                recognize: { try await model.recognizeImageText(id: clip.id, force: $0) },
                onCopy: { model.copyExtractedText($0, sourceBundleID: clip.sourceBundleID, sourceName: clip.sourceName) },
                onClose: { model.textRecognitionClip = nil })
                .onDisappear { model.cancelImageText(id: clip.id) }
        }
    }

    private static let copyDateHelp = "复制当前日期（年-月-日）"

    /// 跟类型筛选一样放在标题行，不插入卡片栏，避免打乱等宽滚动定位。
    private var historyPinFoldButton: some View {
        let collapsed = model.historyPinsCollapsed
        let hidden = model.hiddenHistoryPinCount
        let limit = Clip.collapsedHistoryPinLimit
        return Button(action: model.toggleHistoryPinsCollapsed) {
            HStack(spacing: 4) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                Text(collapsed ? "置顶已收起 · 还有 \(hidden) 项" : "收起置顶")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.accent)
        .help(collapsed
              ? "展开其余 \(hidden) 项历史置顶。"
              : "收起历史置顶，保留最左边 \(limit) 项和匹配搜索的置顶项。")
        .accessibilityIdentifier("toggle-history-pins")
        .accessibilityLabel(collapsed ? "展开置顶，还有 \(hidden) 项" : "收起置顶")
    }

    private func toolbarButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 32)
                .background(Palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(Palette.accent)
        }.buttonStyle(.plain).fixedSize()
    }

    private var toolbar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 7) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 23)).foregroundStyle(Palette.accent.gradient)
                Text("Paste").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("2").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(Palette.accent)
                    .offset(x: -4, y: -6)
            }.accessibilityElement(children: .combine).accessibilityLabel("Paste2")
            Rectangle().fill(.primary.opacity(0.10)).frame(width: 1, height: 22)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    collectionButton("历史", id: AppModel.historyCollection, symbol: "clock.arrow.circlepath", color: Palette.accent, activatesOnHover: true)
                    collectionButton("图片", id: AppModel.imagesCollection, symbol: "photo", color: Palette.tint(.image))
                    collectionButton("收藏", id: "favorites", symbol: "star", color: .orange)
                    ForEach(model.boards) { board in
                        collectionButton(board.name, id: board.id, symbol: "circle.fill", color: Palette.color(board.color))
                            .contextMenu {
                                Button("编辑收藏夹…") { model.editor = .board(board) }
                                Button("删除收藏夹（保留内容）", role: .destructive) { model.requestDeleteBoard(board) }
                            }
                            .dropDestination(for: String.self) { values, _ in
                                guard let id = values.first, UUID(uuidString: id) != nil else { return false }
                                model.assign(id, to: board); return true
                            }
                    }
                    collectionButton("临时", id: AppModel.temporaryCollection, symbol: "hourglass", color: .teal, activatesOnHover: true)
                        .help("加入后保留 24 小时，到期仅移出临时区")
                        .dropDestination(for: String.self) { values, _ in
                            guard let id = values.first, UUID(uuidString: id) != nil else { return false }
                            model.setTemporary(id, enabled: true); return true
                        }
                    IconButton(symbol: "plus", help: "新建收藏夹") { model.editor = .board(nil) }
                }
            }.frame(minWidth: 130)
            toolbarButton("当前日期", symbol: "calendar", action: model.copyCurrentDate)
                .help(Self.copyDateHelp)
                .accessibilityLabel("复制当前日期")
                .accessibilityIdentifier("copy-current-date")
            IconButton(symbol: "arrow.left.to.line", help: "回到最左边（Home / ⌘←）") { model.scrollToStart() }
                .disabled(model.clips.isEmpty)
                .accessibilityIdentifier("scroll-to-start")
                .onHover { inside in
                    model.hoverScrollToStart(inside && NSEvent.mouseLocation != keyMouseLocation)
                }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索内容、应用…", text: $model.query).textFieldStyle(.plain)
                    .font(.system(size: 12)).focused($searching)
                    .onSubmit { model.useSelected(.paste) }
                if model.canRestoreSearch {
                    Button(action: model.restoreSearch) { KeyCap(text: "⌘ ↑") }
                        .buttonStyle(.plain).help("恢复上次搜索和选择（⌘↑）")
                } else if model.query.isEmpty { KeyCap(text: "⌘ F") }
                else { Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain) }
            }.padding(.horizontal, 11).frame(width: 214, height: 33)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.055)))
            Menu {
                Button("所有类型") { model.selectContentKind(nil) }
                Divider()
                ForEach(ClipKind.allCases, id: \.rawValue) { kind in
                    Button { model.selectContentKind(kind) } label: { Label(kind.label, systemImage: kind.symbol) }
                }
                Divider()
                if let source = model.sourceApplication {
                    Button("来自当前应用 · \(source.name)") { model.searchFor("@=" + source.bundleID) }
                }
                Button("常用 · 复制至少两次") { model.searchFor("#常用") }
                Button("历史置顶") { model.searchFor("#置顶") }
                Button("今天") { model.searchFor("#今天") }
                Button("昨天") { model.searchFor("#昨天") }
                if model.canRestoreSearch { Button("恢复上次搜索   ⌘↑", action: model.restoreSearch) }
            } label: {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.kind == nil ? Color.secondary : Palette.accent)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("筛选内容类型")
            IconButton(symbol: "globe", help: "打开浏览器 / 输入网址（⌘L）") { model.onOpenBrowser?(nil) }
            toolbarButton("截图", symbol: "camera.viewfinder") { model.onScreenshot?() }
                .help(model.isEditingImage
                      ? "回到当前图片的标注窗口，底部会高亮需要完成的操作"
                      : "截图后可画线、画圈和添加文字；快捷键可在设置中修改")
                .accessibilityIdentifier("take-screenshot")
                .disabled(model.isTakingScreenshot)
            IconButton(symbol: "gearshape", help: "设置（⌘,）") { model.onSettings?() }
            IconButton(symbol: "xmark", help: "收起（Esc），继续后台运行；点击程序坞或菜单栏图标可再次打开") { model.onClose?() }
        }.padding(.horizontal, 24).frame(height: 65)
    }

    /// Clicking and hovering share one action; `AppModel.hoverCollection` owns the 100 ms wait.
    private func selectCollection(_ id: String) {
        if id == AppModel.imagesCollection { model.selectContentKind(.image) }
        else { model.collection = id }
    }

    private func collectionButton(_ name: String, id: String, symbol: String, color: Color, activatesOnHover: Bool = false) -> some View {
        let button = Button { selectCollection(id) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: symbol == "circle.fill" ? 7 : 12, weight: .medium)).foregroundStyle(color)
                Text(name).font(.system(size: 12, weight: model.collection == id ? .semibold : .medium)).lineLimit(1)
            }.padding(.horizontal, 12).frame(height: 32)
                .background(model.collection == id ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
        return Group {
            if activatesOnHover {
                button.onHover { inside in
                    model.hoverCollection(inside && NSEvent.mouseLocation != keyMouseLocation ? id : nil)
                }
            } else {
                button
            }
        }
    }

    private var cards: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                LazyHStack(spacing: ShelfCardLayout.spacing) {
                    ForEach(Array(model.visibleClips.enumerated()), id: \.element.id) { index, clip in
                        ClipCard(model: model, clip: clip, index: index,
                                 height: max(0, min(225, geometry.size.height - 24))).id(clip.id)
                    }
                }.padding(.horizontal, ShelfCardLayout.padding).padding(.vertical, 12)
                    .background(ShelfScrollPosition(model: model, selection: model.selected,
                        selectedIndex: model.visibleClips.firstIndex { $0.id == model.selectedID },
                        request: model.scrollToSelectionToken).frame(width: 0, height: 0))
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    model.hoverCardEdge(at: point, in: geometry.size)
                case .ended:
                    model.stopEdgeScroll()
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 11) {
            Image(systemName: emptySymbol)
                .font(.system(size: 34, weight: .ultraLight)).foregroundStyle(Palette.accent.opacity(0.65))
            Text(emptyTitle).font(.system(size: 17, weight: .semibold))
            Text(emptyDescription).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if (model.currentBoard != nil || model.collection == "favorites") && !isNarrowing {
                Button("新建文本片段") { model.editor = .note }.buttonStyle(.bordered)
            } else if isNarrowing {
                Button("清除筛选") {
                    model.query = ""
                    if model.collection != AppModel.imagesCollection { model.kind = nil }
                }.buttonStyle(.borderless)
            }
        }.padding(20)
    }

    private var isNarrowing: Bool {
        !model.query.isEmpty || (model.kind != nil && model.collection != AppModel.imagesCollection)
    }
    private var emptySymbol: String {
        if !model.query.isEmpty { return "magnifyingglass" }
        return model.collection == AppModel.imagesCollection ? "photo" : "square.on.square.dashed"
    }
    private var emptyTitle: String {
        if isNarrowing { return "没有找到匹配的内容" }
        switch model.collection {
        case AppModel.historyCollection: return "下一次复制，会留在这里"
        case AppModel.imagesCollection: return "还没有图片"
        case AppModel.temporaryCollection: return "临时区是空的"
        default: return "把常用的，放在一起"
        }
    }
    private var emptyDescription: String {
        if isNarrowing {
            return model.collection == AppModel.imagesCollection ? "试试其他关键词，或清除搜索。" : "试试其他关键词，或清除类型筛选。"
        }
        switch model.collection {
        case AppModel.historyCollection:
            return "复制文本、链接、图片或文件，再用 \(KeyboardShortcuts.getShortcut(for: .toggleShelf)?.description ?? "菜单栏图标") 随时找回。\n默认保存在本机，可在设置中开启同步。"
        case AppModel.temporaryCollection:
            return "右键卡片选择「加入临时区」，或把卡片拖到上方「临时」。\n24 小时后自动移出，原记录仍按历史保留设置处理。"
        case AppModel.imagesCollection:
            return "复制或截取的图片会集中出现在这里，搜索只在图片中过滤。"
        default:
            return "在历史卡片上右键收藏，或拖到上方的收藏夹。"
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Circle().fill(model.isPaused ? Color.orange : Color.green).frame(width: 5, height: 5)
            Button(model.isPaused ? "已暂停 · 点击继续" : "正在记录") { model.togglePause() }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
            Text("·").foregroundStyle(.quaternary)
            Image(systemName: "lock.shield").font(.system(size: 10)).foregroundStyle(.tertiary)
            Text(model.preferences.iCloudSyncEnabled ? "iCloud 同步已开启" : model.preferences.lanSyncEnabled ? "局域网同步已开启" : "仅存储在本机")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
            Spacer()
            shortcutHint(model.query.isEmpty ? "← →" : "↑ ↓", "选择")
            shortcutHint("↵", "黏贴")
            shortcutHint("⇧ ↵", "纯文本")
            if model.query.isEmpty { shortcutHint("space", "预览") }
            shortcutHint("esc", "收起")
        }.padding(.horizontal, 26).frame(height: 39)
    }
    private func shortcutHint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 4) { KeyCap(text: key); Text(title).font(.system(size: 10)).foregroundStyle(.tertiary) }.padding(.leading, 7)
    }
}
