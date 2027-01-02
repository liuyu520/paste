import AppKit
import Combine
import Observation
import Paste2Core

/// Only implicit gestures (card body and ⌘1…9) follow the automatic-paste preference.
enum ClipUse {
    case automatic, copy, paste
}

@MainActor
final class AppModel: ObservableObject {
    let store: HistoryStore
    let preferences: Preferences
    let diagnostics = DiagnosticLog()
    let pasteboard: NSPasteboard
    let monitor: ClipboardMonitor
    let lanSync: LANSyncService
    let feigeIngest: FeigeIngestService
    let iCloudSync: ICloudDriveSyncService
    let batteryMonitor: BatteryMonitor
    let batteryAlerts: BatteryAlerts
    private let batterySpeech: BatterySpeechEnvironment
    private var servicesStarted = false
    @Published var clips: [Clip] = []
    @Published var boards: [Pinboard] = []
    @Published var selectedID: String?
    /// Focusing the search field writes the same text back; only a real change may reload,
    /// otherwise that write discards the history refresh still running after a reopen.
    @Published var query = "" {
        didSet {
            guard oldValue != query else { return }
            if query.isEmpty, !oldValue.isEmpty { lastSearch = location(query: oldValue) }
            scheduleReload(immediate: query.isEmpty)
        }
    }
    @Published var kind: ClipKind? { didSet { scheduleReload(immediate: true) } }
    @Published var mergeSelection: [String] = []
    @Published var collection = AppModel.historyCollection {
        didSet {
            if oldValue != collection { mergeSelection = [] }
            scheduleReload(immediate: true)
        }
    }
    @Published var isPaused = false
    @Published var isTakingScreenshot = false
    @Published var isEditingImage = false
    @Published var isExportingHistory = false
    @Published var toast: String?
    @Published var error: String?
    @Published var preview: Clip?
    @Published var textRecognitionClip: Clip?
    @Published var editor: EditorRequest?
    @Published var totalCount = 0
    @Published var pinnedCount = 0
    @Published var storedBytes = 0
    @Published var focusSearchToken = 0
    @Published var scrollToSelectionToken = 0
    @Published var refreshToken = 0
    /// 展开只在本次打开面板期间有效。收起时把选择移回可见卡片。
    @Published private(set) var historyPinsCollapsed = true {
        didSet { if historyPinsCollapsed { alignSelectionWithShelf() } }
    }
    var draggedClipID: String?
    /// 拖动结束时的单击不是使用卡片。置顶项否则会在松手时粘贴，并把这次排序清掉。
    var suppressHistoryClick = false
    func takeHistoryDragClick() -> Bool {
        if suppressHistoryClick {
            suppressHistoryClick = false
            return false
        }
        return true
    }
    var onUse: ((_ clip: Clip, _ action: ClipUse, _ plainText: Bool) -> Void)?
    /// 加入收藏时同步复制到剪贴板：与「复制」共用写入路径，写入成功后显示 copiedToast，且不关闭面板。
    var onCopyForFavorite: ((_ clip: Clip, _ copiedToast: String) -> Void)?
    var onClose: (() -> Void)?
    var onSettings: (() -> Void)?
    var onBatteryReminder: ((BatteryStatus?) -> Void)?
    var onOpenBrowser: ((String?) -> Void)?
    var onScreenshot: (() -> Void)?
    var onExportHistory: (() -> Void)?
    var onFloatPreview: ((Clip) -> Void)?
    /// 右键、预览、无障碍和 ⌥Delete 共用的确认。未接线时不执行，避免静默删记录或弹出窗口。
    var onConfirm: ((Confirmation, @escaping (Bool) -> Void) -> Void)?
    /// 已打开悬浮窗口的记录。再选「悬浮显示」时直接回到原窗口，不再询问。
    var floatingClipIDs: Set<String> = []
    var onEditImage: ((_ data: Data, _ clip: Clip, _ recordInHistory: Bool, _ replacingOriginal: Bool) -> Void)?
    var onContentEdited: ((Clip) -> Void)?
    private var reloadTask: Task<Void, Never>?
    private var matchingPinIDs: Set<String>?
    private var displayedFilter: HistoryFilter?
    private var pendingUse: (action: ClipUse, plainText: Bool)?
    private struct ShelfLocation {
        let collection: String
        let kind: ClipKind?
        let query: String
        let selection: String?
        let scrollX: CGFloat?
    }
    weak var cardScrollView: NSScrollView?
    private var pendingScrollX: CGFloat?
    private(set) var restoredScroll: (request: Int, x: CGFloat)?
    private var lastSearch: ShelfLocation?
    private var beforeTimeline: ShelfLocation?
    @Published private(set) var aroundID: String?
    @Published var sourceApplication: (name: String, bundleID: String)?
    private var pendingSelectionID: String?
    private var toastTask: Task<Void, Never>?
    private var captureTask: Task<Bool, Never>?
    private var generation = 0
    private var preferencesSubscription: AnyCancellable?
    let imageCache = NSCache<NSString, NSImage>()
    let textRecognizer = ImageTextRecognizer()
    private var recognitionTasks: [String: Task<String, Error>] = [:]
    private var recognitionGeneration = 0
    private let networkDiscovery: Bool

    init(store: HistoryStore, preferences: Preferences, pasteboard: NSPasteboard = .general,
         networkDiscovery: Bool = true, automaticCloudSync: Bool = true,
         batteryMonitor: BatteryMonitor? = nil, notificationEnvironment: BatteryNotificationEnvironment = .live,
         speechEnvironment: BatterySpeechEnvironment = .live) {
        self.store = store; self.preferences = preferences; self.pasteboard = pasteboard
        self.networkDiscovery = networkDiscovery
        monitor = ClipboardMonitor(pasteboard: pasteboard)
        lanSync = LANSyncService(store: store, pasteboard: pasteboard, discovery: networkDiscovery)
        feigeIngest = FeigeIngestService()
        iCloudSync = ICloudDriveSyncService(store: store, automatic: automaticCloudSync)
        self.batteryMonitor = batteryMonitor ?? BatteryMonitor(suppressStore: UserDefaultsBatteryReminderSuppressStore())
        batteryAlerts = BatteryAlerts(environment: notificationEnvironment)
        batterySpeech = speechEnvironment
        self.batteryMonitor.onCheck = { [weak self] reading in
            self?.updateBatteryAlerts(reading)
        }
        // 升回 20% 以上、但还没到下一档的 10 分钟提醒点时，停掉没说完的句子。
        self.batteryMonitor.onSample = { [weak self] reading in
            guard case .silent = reading.voiceCue else { return }
            self?.batterySpeech.stop()
        }
        imageCache.countLimit = 80
        monitor.excludedApps = preferences.excludedBundleIDs
        lanSync.onImport = { [weak self] in self?.diagnostics.record(.lanImported); await self?.reload() }
        iCloudSync.onImport = { [weak self] in self?.diagnostics.record(.cloudImported); await self?.reload() }
        monitor.onChange = { [weak self] in self?.lanSync.observeClipboardChange() }
        monitor.onCapture = { [weak self] draft in
            guard let self else { return }
            self.enqueueCapture(draft, syncGroupID: self.lanSync.group?.id)
        }
        feigeIngest.accept = { [weak self] message in
            guard let self, self.servicesStarted, !self.isPaused else { return false }
            // 排除来源或空正文按已处理回执，避免手机反复重推。保存失败才让对方重试。
            guard let draft = FeigeClipboard.draft(message) else { return true }
            let baseline = self.pasteboard.changeCount
            guard await self.enqueueCapture(draft, syncGroupID: self.lanSync.group?.id).value else { return false }
            guard self.preferences.feigeIngestUpdatesClipboard, self.pasteboard.changeCount == baseline else { return true }
            if ClipboardReader.write(draft.payload, to: self.pasteboard, sourceBundleID: draft.sourceBundleID) {
                self.lanSync.observeClipboardChange()
            }
            return true
        }
        preferencesSubscription = preferences.changes.sink { [weak self] in self?.preferencesChanged($0) }
    }

    func startServices() {
        diagnostics.record(.servicesStarted)
        servicesStarted = true
        monitor.start()
        configureSync()
        configureBatteryMonitoring()
    }

    func stopServices() {
        diagnostics.record(.servicesStopped)
        servicesStarted = false
        temporaryRefreshTask?.cancel()
        temporaryRefreshTask = nil
        monitor.stop()
        lanSync.stop()
        feigeIngest.stop()
        iCloudSync.stop()
        batteryMonitor.stop()
        updateBatteryAlerts(nil)
        recognitionGeneration += 1
        recognitionTasks.values.forEach { $0.cancel() }
        recognitionTasks.removeAll()
    }

    private func configureBatteryMonitoring() {
        guard servicesStarted else { return }
        if preferences.batteryMonitoringEnabled { batteryMonitor.start() }
        else {
            // 关掉监控才清压制。退出只 stop，下次启动未到期仍然安静。
            batteryMonitor.clearSuppress()
            batteryMonitor.stop()
            updateBatteryAlerts(nil)
        }
    }

    /// 20 或 30 分钟内不再弹卡片、发通知或朗读。非法分钟数不动当前卡片。
    func suppressBatteryReminder(for minutes: Int) {
        guard batteryMonitor.suppress(for: minutes) else { return }
        onBatteryReminder?(nil)
        batteryAlerts.update(nil)
        batterySpeech.stop()
    }

    private func updateBatteryAlerts(_ reading: BatteryReading?) {
        let battery = reading?.lowBattery
        if let battery { notify(battery.alertMessage) }
        onBatteryReminder?(battery)
        batteryAlerts.update(reading)
        // 语音附加在同一次检查上。低于 20% 才朗读；恢复、无效读数或关闭监控时停掉未说完的句子。
        if case .speak(let message) = reading?.voiceCue { batterySpeech.speak(message) }
        else { batterySpeech.stop() }
    }

    private func configureSync() {
        configureLANSync()
        configureCloudSync()
        configureFeigeIngest()
    }

    private func configureFeigeIngest() {
        guard servicesStarted else { return }
        if isPaused { feigeIngest.stop(status: "已随记录暂停"); return }
        guard preferences.feigeIngestEnabled else { feigeIngest.stop(status: "未开启"); return }
        do { try feigeIngest.start(code: preferences.lanSyncCode, discover: networkDiscovery) }
        catch { feigeIngest.stop(status: "请先设置同步码") }
    }

    private func configureLANSync() {
        guard servicesStarted else { return }
        lanSync.policy = preferences.policy
        lanSync.excludedApps = preferences.excludedBundleIDs
        lanSync.updatesClipboard = preferences.lanSyncUpdatesClipboard
        let group = preferences.lanSyncEnabled ? try? LANSyncGroup(code: preferences.lanSyncCode) : nil
        lanSync.configure(group: group, paused: isPaused)
    }

    private func configureCloudSync() {
        guard servicesStarted else { return }
        iCloudSync.policy = preferences.policy
        iCloudSync.excludedApps = preferences.excludedBundleIDs
        do {
            let directory = preferences.iCloudSyncEnabled ? try preferences.iCloudDirectory() : nil
            iCloudSync.configure(directory: directory, groupID: preferences.iCloudSyncScope,
                                 enabled: preferences.iCloudSyncEnabled, paused: isPaused)
        } catch { iCloudSync.unavailable("请重新选择 iCloud Drive 文件夹。\(error.localizedDescription)") }
    }

    private func preferencesChanged(_ change: Preferences.Change) {
        switch change {
        case .hover:
            resetCardHover(clearTrail: true)
        case .retention:
            diagnostics.record(.retentionChanged)
            lanSync.policy = preferences.policy
            iCloudSync.policy = preferences.policy
            Task { [weak self] in
                guard let self else { return }
                do { try await store.prune(policy: preferences.policy); await reload() }
                catch { report(error) }
            }
        case .exclusions:
            diagnostics.record(.exclusionsChanged)
            monitor.excludedApps = preferences.excludedBundleIDs
            lanSync.excludedApps = preferences.excludedBundleIDs
            iCloudSync.excludedApps = preferences.excludedBundleIDs
        case .lanSync:
            diagnostics.record(.lanSettingsChanged)
            configureLANSync()
            configureFeigeIngest()
        case .feige:
            diagnostics.record(.lanSettingsChanged)
            configureFeigeIngest()
        case .cloudSync:
            diagnostics.record(.cloudSettingsChanged)
            configureCloudSync()
        case .battery:
            diagnostics.record(.batterySettingsChanged)
            configureBatteryMonitoring()
        }
    }

    /// The own-marker suppresses polling for a selected history card; explicitly queue that user copy for LAN peers.
    func didCopyHistory(_ payload: ClipPayload, sourceBundleID: String, sourceName: String, plainText: Bool) {
        lanSync.observeClipboardChange()
        let groupID = lanSync.group?.id
        guard groupID != nil || iCloudSync.groupID != nil else { return }
        let payload = ClipboardReader.preparedPayload(payload, plainTextOnly: plainText)
        guard let draft = ClipboardReader.draft(from: payload, sourceBundleID: sourceBundleID, sourceName: sourceName,
                                                excludedApps: preferences.excludedBundleIDs) else { return }
        enqueueCapture(draft, syncGroupID: groupID)
    }

    @discardableResult
    private func enqueueCapture(_ draft: CaptureDraft, syncGroupID: String?) -> Task<Bool, Never> {
        let previous = captureTask
        let cloudGroups = iCloudSync.groupID.map { [$0] } ?? []
        let task = Task { [weak self] in
            _ = await previous?.value
            guard let self else { return false }
            do {
                let id = try await store.capture(draft, policy: preferences.policy, syncGroupID: syncGroupID,
                                                 additionalSyncGroupIDs: cloudGroups)
                diagnostics.record(.captureSaved)
                if servicesStarted && draft.kind == .image && preferences.automaticallyRecognizeImages {
                    Task { [weak self] in
                        guard let self, self.servicesStarted, self.preferences.automaticallyRecognizeImages else { return }
                        _ = try? await self.recognizeImageText(id: id)
                    }
                }
                await reload()
                return true
            } catch { report(error); return false }
        }
        captureTask = task
        return task
    }

    func copyEditedImage(_ data: Data, sourceBundleID: String, sourceName: String, recordInHistory: Bool) async -> Bool {
        error = nil
        let draft: CaptureDraft
        do { draft = try editedImageDraft(data, sourceBundleID: sourceBundleID, sourceName: sourceName) }
        catch { report(error); return false }
        guard ClipboardReader.write(draft.payload, to: pasteboard, sourceBundleID: sourceBundleID) else {
            error = "无法写入剪贴板，请重试。"; return false
        }
        lanSync.observeClipboardChange()
        // Honor privacy both when editing began and when the user completes it.
        guard recordInHistory, !isPaused, !preferences.excludedBundleIDs.contains(sourceBundleID) else {
            notify("图片已复制，本次未加入历史或同步")
            return true
        }
        guard await enqueueCapture(draft, syncGroupID: lanSync.group?.id).value else {
            error = "图片已复制，但历史保存失败。\(error ?? "请重试。")"
            return false
        }
        notify("图片已复制并加入历史，按 ⌘V 粘贴")
        return true
    }

    func editedImageDraft(_ data: Data, sourceBundleID: String, sourceName: String) throws -> CaptureDraft {
        guard data.count <= ClipboardReader.maximumBytes else { throw AnnotationError.tooLarge }
        let payload = ClipPayload(entries: [.init([NSPasteboard.PasteboardType.png.rawValue: data])])
        guard let draft = ClipboardReader.draft(from: payload, sourceBundleID: sourceBundleID, sourceName: sourceName,
                                                excludedApps: []), draft.thumbnail != nil else { throw AnnotationError.invalidImage }
        return draft
    }

    @discardableResult
    func editImage(_ clip: Clip, replacingOriginal: Bool = false) -> Task<Void, Never> {
        let recordInHistory = !isPaused && !preferences.excludedBundleIDs.contains(clip.sourceBundleID)
        return Task {
            do {
                guard clip.kind == .image, let payload = try await store.payload(for: clip.id),
                      let data = ClipboardReader.imageData(payload) else {
                    error = "这张图片已不存在，请刷新后重试。"; return
                }
                preview = nil
                onEditImage?(data, clip, recordInHistory, replacingOriginal)
            } catch { report(error) }
        }
    }

    var selected: Clip? { clips.first { $0.id == selectedID } }

    func showImageText(_ clip: Clip) {
        preview = nil
        textRecognitionClip = clip
    }

    func cancelImageText(id: String) { recognitionTasks[id]?.cancel() }

    func recognizeImageText(id: String, force: Bool = false) async throws -> String {
        if let task = recognitionTasks[id] { return try await task.value }
        let generation = recognitionGeneration
        let task = Task { [self] in
            if !force, let text = try await store.recognizedText(for: id) { return text }
            guard let payload = try await store.payload(for: id), let data = ClipboardReader.imageData(payload) else {
                throw NSError(domain: "Paste2.OCR", code: 1, userInfo: [NSLocalizedDescriptionKey: "图片记录已不存在。"])
            }
            let text = try await textRecognizer.recognize(data)
            try Task.checkCancellation()
            guard try await store.saveRecognizedText(text, for: id, matching: payload.fingerprint) else {
                throw NSError(domain: "Paste2.OCR", code: 2, userInfo: [NSLocalizedDescriptionKey: "图片已更改或删除，请重新识别。"])
            }
            await reload()
            return text
        }
        recognitionTasks[id] = task
        defer { if generation == recognitionGeneration { recognitionTasks[id] = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    @discardableResult
    func copyExtractedText(_ text: String, sourceBundleID: String, sourceName: String, recordInHistory: Bool = true) -> Bool {
        copyText(text, sourceBundleID: sourceBundleID, sourceName: sourceName, recordInHistory: recordInHistory,
                 confirmation: "识别文字已复制，按 ⌘V 粘贴")
    }

    func copyCurrentDate() {
        // The displayed date may still be waiting for its first refresh after midnight.
        let text = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        copyText(text, confirmation: "已复制 \(text)，按 ⌘V 粘贴")
    }

    @discardableResult
    private func copyText(_ text: String, sourceBundleID: String = Bundle.main.bundleIdentifier ?? "local.paste2.app",
                          sourceName: String = "Paste2", recordInHistory: Bool = false, confirmation: String) -> Bool {
        error = nil
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let payload = ClipboardReader.textPayload(text)
        guard payload.byteCount <= ClipboardReader.maximumBytes else { error = "文字过长，请分段复制。"; return false }
        guard ClipboardReader.write(payload, to: pasteboard, sourceBundleID: sourceBundleID) else {
            error = "文字复制失败，请重试。"; return false
        }
        if recordInHistory && !isPaused {
            didCopyHistory(payload, sourceBundleID: sourceBundleID, sourceName: sourceName, plainText: true)
        } else {
            lanSync.observeClipboardChange()
        }
        notify(confirmation)
        return true
    }

    static let historyCollection = "history"
    static let imagesCollection = "images"
    static let temporaryCollection = "temporary"
    private var temporaryRefreshTask: Task<Void, Never>?

    var currentBoard: Pinboard? { boards.first { $0.id == collection } }
    var collectionName: String {
        switch collection {
        case Self.historyCollection: return "剪贴板历史"
        case "favorites": return "我的收藏"
        case Self.imagesCollection: return "图片"
        case Self.temporaryCollection: return "临时区"
        default: return currentBoard?.name ?? "剪贴板历史"
        }
    }
    private var isBuiltInCollection: Bool {
        collection == Self.historyCollection || collection == "favorites" || collection == Self.imagesCollection || collection == Self.temporaryCollection
    }

    /// The images group lists every image. Any other type returns to history.
    func selectContentKind(_ next: ClipKind?) {
        if next == .image {
            collection = Self.imagesCollection
            if kind != nil { kind = nil }
            return
        }
        kind = next
        if collection == Self.imagesCollection { collection = Self.historyCollection }
    }

    func reload() async {
        _ = await reload(selecting: nil)
    }

    /// Reports visibility only after this refresh has actually published its results.
    @discardableResult
    private func reload(selecting id: String?) async -> Bool? {
        if let id { pendingSelectionID = id }
        reloadTask?.cancel()
        reloadTask = nil
        generation += 1
        let request = generation
        let filter = historyFilter
        do {
            let result = try await store.shelfClips(filter: filter, keepingHistoryPins: collection == Self.historyCollection)
            let next = result.clips
            let nextBoards = try await store.boards()
            let stats = try await store.stats()
            guard request == generation else { return nil }
            if !isBuiltInCollection && !nextBoards.contains(where: { $0.id == collection }) {
                collection = Self.historyCollection
                return await reload(selecting: id)
            }
            temporaryRefreshTask?.cancel()
            temporaryRefreshTask = nil
            if filter.temporaryOnly, let deadline = next.compactMap(\.temporaryUntil).min() {
                // 仅在显示临时卡片时等到最近的期限，无需后台轮询。
                temporaryRefreshTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                    catch { return }
                    await self?.reload()
                }
            }
            if !mergeSelection.isEmpty {
                let visible = Set(next.map(\.id))
                mergeSelection.removeAll { !visible.contains($0) }
            }
            let searchChanged = displayedFilter != filter && !filter.query.isEmpty
            if hasCardHoverActivity, clips != next || matchingPinIDs != result.matchingPinIDs {
                resetCardHover(clearTrail: true)
            }
            displayedFilter = filter
            matchingPinIDs = result.matchingPinIDs
            clips = next; boards = nextBoards
            totalCount = stats.count; pinnedCount = stats.pinnedCount; storedBytes = stats.bytes
            // A newer capture can supersede the edit's refresh in the same filter.
            let visible = pendingSelectionID.map { id in next.contains { $0.id == id } }
            if let pendingSelectionID, visible == true {
                selectedID = pendingSelectionID
                scrollToSelectionToken += 1
                restoredScroll = pendingScrollX.map { (scrollToSelectionToken, $0) }
            } else {
                // Retained pins are available by click or shortcut, but Return should use a match.
                let matches = next.lazy.filter(matchesSearch)
                if searchChanged || !matches.contains(where: { $0.id == selectedID }) {
                    selectedID = matches.first?.id
                }
            }
            pendingSelectionID = nil
            pendingScrollX = nil
            alignSelectionWithShelf()
            refreshToken += 1
            if let pendingUse {
                self.pendingUse = nil
                useSelected(pendingUse.action, plainText: pendingUse.plainText)
            }
            return visible
        } catch {
            guard request == generation else { return nil }
            pendingSelectionID = nil
            pendingUse = nil
            report(error)
            return nil
        }
    }

    var historyFilter: HistoryFilter {
        var filter = HistoryFilter(query: query, kind: collection == Self.imagesCollection ? .image : kind,
                                   pinnedOnly: collection == "favorites", boardID: isBuiltInCollection ? nil : collection,
                                   temporaryOnly: collection == Self.temporaryCollection)
        filter.aroundID = aroundID
        return filter
    }

    private func location(query: String) -> ShelfLocation {
        let ready = displayedFilter?.query == query
        return ShelfLocation(collection: collection, kind: kind, query: query,
                             selection: ready ? selectedID : nil,
                             scrollX: ready ? cardScrollView?.contentView.bounds.minX : nil)
    }

    private func restore(_ location: ShelfLocation) {
        collection = location.collection
        kind = location.kind
        query = location.query
        pendingSelectionID = location.selection
        pendingScrollX = location.scrollX
    }

    var canRestoreSearch: Bool { query.isEmpty && lastSearch != nil }

    func restoreSearch() {
        guard canRestoreSearch, let lastSearch else { return }
        restore(lastSearch)
        focusSearchToken += 1
    }

    func showTimeline(around clip: Clip) {
        let origin = beforeTimeline ?? location(query: query)
        query = ""
        collection = Self.historyCollection
        kind = nil
        beforeTimeline = origin
        aroundID = clip.id
        pendingSelectionID = clip.id
    }

    func leaveTimeline() {
        guard let beforeTimeline else { return }
        restore(beforeTimeline)
    }

    func searchFor(_ token: String) {
        var tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if token == "#今天" || token == "#昨天" { tokens.removeAll { $0 == "#今天" || $0 == "#昨天" } }
        if token.hasPrefix("@=") { tokens.removeAll { $0.hasPrefix("@") } }
        if !tokens.contains(token) { tokens.append(token) }
        query = tokens.joined(separator: " ")
        focusSearchToken += 1
    }

    func matchesSearch(_ clip: Clip) -> Bool {
        !clip.isHistoryPinned || matchingPinIDs?.contains(clip.id) != false
    }

    var searchSummary: String {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "\(clips.count) 项" }
        guard displayedFilter == historyFilter else { return "搜索中…" }
        let pins = clips.prefix(while: \.isHistoryPinned).count
        let count = clips.count - pins + (matchingPinIDs?.count ?? pins)
        let label = count == 0 ? "没有匹配结果" : "匹配 \(count) 项"
        return matchingPinIDs != nil && pins > 0 ? "\(label) · 置顶 \(pins) 项" : label
    }

    @discardableResult
    func prepareForPresentation() -> Task<Void, Never> {
        resetCardHover(clearTrail: true)
        if let beforeTimeline {
            kind = beforeTimeline.kind
        }
        let returningToHistory = collection != Self.historyCollection
        if !query.isEmpty { query = "" }
        if !historyPinsCollapsed { historyPinsCollapsed = true }
        if returningToHistory { collection = Self.historyCollection }
        // Both changes use the same pending refresh, superseding any debounced search.
        let pendingReload = reloadTask
        return Task {
            if returningToHistory || focusSearchToken == 0 { focusSearchToken += 1 }
            do {
                if try await store.prune(policy: preferences.policy) { await reload() }
            } catch { report(error) }
            await pendingReload?.value
        }
    }

    /// 历史分组收起置顶时，卡片、方向键和数字键共用这份列表。其他分组保持完整结果。
    var visibleClips: [Clip] {
        Clip.visibleShelfCards(clips, collapsingHistoryPins: collapsesHistoryPins, matchingPinIDs: matchingPinIDs ?? [])
    }

    private var collapsesHistoryPins: Bool {
        historyPinsCollapsed && collection == Self.historyCollection && aroundID == nil
    }

    private var collapsiblePinCount: Int {
        clips.prefix(while: \.isHistoryPinned).dropFirst(Clip.collapsedHistoryPinLimit)
            .filter { matchingPinIDs?.contains($0.id) != true }.count
    }

    var canToggleHistoryPins: Bool {
        collection == Self.historyCollection && aroundID == nil && collapsiblePinCount > 0
    }

    var hiddenHistoryPinCount: Int {
        guard collapsesHistoryPins else { return 0 }
        return collapsiblePinCount
    }

    func toggleHistoryPinsCollapsed() {
        guard collection == Self.historyCollection, canToggleHistoryPins || historyPinsCollapsed else { return }
        resetCardHover(clearTrail: true)
        historyPinsCollapsed.toggle()
    }

    /// 被收起的置顶项不再参与选择；停在仍可见的最后一项置顶上。
    private func alignSelectionWithShelf() {
        guard let selectedID else { return }
        let shown = visibleClips
        guard !shown.contains(where: { $0.id == selectedID }) else { return }
        self.selectedID = shown.last(where: \.isHistoryPinned)?.id ?? shown.first?.id
        scrollToSelectionToken += 1
    }

    func moveSelection(_ delta: Int) {
        let shown = visibleClips.filter(matchesSearch)
        guard !shown.isEmpty else { return }
        // Only an explicit navigation key adopts the last hover. Return still uses selectedID.
        let origin = centeredCardID ?? selectedID
        resetCardHover(clearTrail: true)
        guard let index = shown.firstIndex(where: { $0.id == origin })
                ?? shown.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = shown.first?.id
            return
        }
        let next = shown[min(max(index + delta, 0), shown.count - 1)].id
        if origin != selectedID && next == selectedID { scrollToSelectionToken += 1 }
        selectedID = next
    }

    func scrollToStart() {
        resetCardHover(clearTrail: true)
        guard let first = visibleClips.first else { return }
        selectedID = first.id
        // Manual scrolling can leave the first card selected but offscreen.
        scrollToSelectionToken += 1
    }

    func useSelected(_ action: ClipUse, plainText: Bool = false) {
        if displayedFilter != historyFilter {
            pendingUse = (action, plainText)
            if reloadTask != nil { enqueueReload(immediate: true) }
            return
        }
        guard let clip = selected else { return }
        use(clip, action: action, plainText: plainText)
    }

    func use(_ clip: Clip, action: ClipUse, plainText: Bool = false) {
        // A pending search or a delayed single click must not replace this action, even if paste fails.
        cancelPendingUse()
        onUse?(clip, action, plainText)
    }

    func cancelPendingUse() {
        pendingUse = nil
        cancelSingleClickUse()
    }

    static let hoverActivationDelay: Duration = .milliseconds(100)
    private var hoverTask: Task<Void, Never>?
    private var scrollHoverTask: Task<Void, Never>?

    /// Dragging must leave the drop targets in place, even if it starts during the wait.
    private func afterHover(_ delay: Duration, perform action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, NSEvent.pressedMouseButtons == 0 else { return }
            await action()
        }
    }

    func hoverCollection(_ id: String?) {
        hoverTask?.cancel()
        hoverTask = nil
        guard let id, id == Self.historyCollection || id == Self.temporaryCollection,
              id != collection, NSEvent.pressedMouseButtons == 0 else { return }
        hoverTask = afterHover(Self.hoverActivationDelay) { [weak self] in
            guard let self, id != self.collection else { return }
            self.collection = id
        }
    }

    func hoverScrollToStart(_ inside: Bool) {
        scrollHoverTask?.cancel()
        scrollHoverTask = nil
        guard inside, !clips.isEmpty, NSEvent.pressedMouseButtons == 0 else { return }
        scrollHoverTask = afterHover(Self.hoverActivationDelay) { [weak self] in self?.scrollToStart() }
    }

    // MARK: - History card browsing

    static let hoverHighlightDuration: TimeInterval = 2
    // Only the card overlays observe these changes. Moving the pointer must not
    // rebuild ShelfView's entire filtered list on every enter and exit.
    @MainActor @Observable final class HoverFeedback {
        fileprivate(set) var dwell: (id: String, start: Date, duration: TimeInterval)?
        fileprivate(set) var highlight: (id: String, start: Date)?
        fileprivate(set) var previewID: String?
    }
    let hoverFeedback = HoverFeedback()
    private var pointedCardID: String?
    private var centeredCardID: String?
    private var blockedCardPoint: NSPoint?
    private var lastSample: (point: NSPoint, time: TimeInterval)?
    private var dwellTask: Task<Void, Never>?
    private var centerCardTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var edgeTask: Task<Void, Never>?
    private var edgeSpeed: CGFloat = 0
    private var returnTask: Task<Void, Never>?
    @Published private var hoverReturns: [(x: CGFloat, anchor: String?)] = []
    var canReturnFromHover: Bool { !hoverReturns.isEmpty }
    var isMovingCards: Bool { isCentering || isEdgeScrolling }
    private var isCentering = false
    private var isEdgeScrolling = false

    private var hasCardHoverActivity: Bool {
        pointedCardID != nil || centeredCardID != nil || canReturnFromHover || edgeTask != nil || isCentering
    }

    private var canHover: Bool {
        collection == Self.historyCollection && aroundID == nil && displayedFilter == historyFilter
            && NSEvent.pressedMouseButtons == 0 && !NSEvent.modifierFlags.contains(.option)
            && preview == nil && editor == nil && textRecognitionClip == nil && cardScrollView?.window?.attachedSheet == nil
    }

    private func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
        if hoverFeedback.dwell != nil { hoverFeedback.dwell = nil }
    }

    private func cancelPeek() {
        previewTask?.cancel()
        previewTask = nil
        if hoverFeedback.previewID != nil { hoverFeedback.previewID = nil }
    }

    /// Bounds notifications from our own animation must not cancel its completion.
    func resetCardHover(at point: NSPoint = NSEvent.mouseLocation, interruptAnimation: Bool = true,
                        clearTrail: Bool = false) {
        blockedCardPoint = point
        lastSample = nil
        if !interruptAnimation && isMovingCards { return }
        cancelDwell()
        cancelPeek()
        stopEdgeScroll()
        pointedCardID = nil
        centeredCardID = nil
        if clearTrail { clearHoverReturns() }
        centerCardTask?.cancel()
        centerCardTask = nil
        if hoverFeedback.highlight != nil { hoverFeedback.highlight = nil }
        // A direct scroll does not cancel AppKit's in-flight bounds animation (e.g. Home).
        guard isCentering else { return }
        isCentering = false
        guard let viewport = cardScrollView?.contentView else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            viewport.animator().setBoundsOrigin(viewport.bounds.origin)
        }
    }

    func leaveHistoryCard(_ id: String) {
        guard pointedCardID == id else { return }
        pointedCardID = nil
        cancelDwell()
        cancelPeek()
    }

    private func isBlocked(at point: NSPoint) -> Bool {
        guard let blockedCardPoint else { return false }
        return hypot(point.x - blockedCardPoint.x, point.y - blockedCardPoint.y) < 4
    }

    func hoverHistoryCard(_ id: String, at point: NSPoint) {
        guard preferences.hoverCenterEnabled, edgeSpeed == 0, canHover else { return }
        if pointedCardID != id {
            cancelDwell()
            cancelPeek()
            pointedCardID = id
        }
        guard !isCentering else { return }
        if centeredCardID == id {
            schedulePeek(id)
            return
        }
        if isBlocked(at: point) { return }
        blockedCardPoint = nil

        // Measure screen movement, independent of the scrolling document. Small tremors keep the deadline.
        let now = ProcessInfo.processInfo.systemUptime
        if let prior = lastSample {
            let distance = hypot(point.x - prior.point.x, point.y - prior.point.y)
            let elapsed = now - prior.time
            if distance >= 6 || elapsed >= 0.08 { lastSample = (point, now) }
            if distance >= 6 && distance > 750 * elapsed {
                cancelDwell()
                dwellTask = afterHover(.milliseconds(80)) { [weak self] in self?.beginDwell(id) }
                return
            }
        } else {
            lastSample = (point, now)
        }
        if dwellTask == nil { beginDwell(id) }
    }

    private func beginDwell(_ id: String) {
        guard pointedCardID == id, canHover else { return }
        let delay = preferences.hoverDelayMS
        hoverFeedback.dwell = (id, .now, Double(delay) / 1000)
        dwellTask = afterHover(.milliseconds(delay)) { [weak self] in
            guard let self, self.pointedCardID == id else { return }
            self.hoverFeedback.dwell = nil
            guard self.canHover, let scroll = self.cardScrollView,
                  let index = self.visibleClips.firstIndex(where: { $0.id == id }) else {
                self.dwellTask = nil
                return
            }
            // Leaving cancels the dwell, but scrolling the target away from the
            // pointer must still finish the same task's centering and feedback.
            self.centerCardTask?.cancel()
            self.centerCardTask = self.dwellTask
            self.dwellTask = nil
            await self.centerCard(id, index: index, in: scroll)
        }
    }

    private func centerCard(_ id: String, index: Int, in scroll: NSScrollView) async {
        let previous = (scroll.contentView.bounds.minX, centeredCardID)
        centeredCardID = nil
        if hoverFeedback.highlight != nil { hoverFeedback.highlight = nil }
        isCentering = true
        schedulePeek(id) // Count the travel time if the pointer follows the same card.
        var moved = false
        await NSAnimationContext.runAnimationGroup { context in
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            moved = ShelfCardLayout.reveal(index, in: scroll, animated: true)
        }
        guard !Task.isCancelled else { return }
        isCentering = false
        blockedCardPoint = NSEvent.mouseLocation
        if moved {
            hoverReturns.append(previous)
            if hoverReturns.count > 12 { hoverReturns.removeFirst() }
            renewHoverReturns()
        }
        centeredCardID = id
        schedulePeek(id)
        if preferences.hoverPulseEnabled {
            hoverFeedback.highlight = (id, .now)
            do { try await Task.sleep(for: .seconds(Self.hoverHighlightDuration)) } catch { return }
            hoverFeedback.highlight = nil
        }
        centerCardTask = nil
    }

    private func schedulePeek(_ id: String) {
        guard preferences.hoverPreviewEnabled, previewTask == nil, pointedCardID == id else { return }
        previewTask = afterHover(.milliseconds(700)) { [weak self] in
            guard let self, self.canHover, self.pointedCardID == id, self.centeredCardID == id else { return }
            self.hoverFeedback.previewID = id
        }
    }

    private func clearHoverReturns() {
        returnTask?.cancel()
        returnTask = nil
        if !hoverReturns.isEmpty { hoverReturns.removeAll() }
    }

    private func renewHoverReturns() {
        returnTask?.cancel()
        guard canReturnFromHover else { return }
        returnTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.clearHoverReturns()
        }
    }

    func returnFromHover() {
        guard let scroll = cardScrollView, let previous = hoverReturns.popLast() else { return }
        resetCardHover()
        ShelfCardLayout.reveal(0, in: scroll, restoring: previous.x)
        centeredCardID = previous.anchor
        renewHoverReturns()
    }

    func stopEdgeScroll() {
        edgeTask?.cancel()
        edgeTask = nil
        edgeSpeed = 0
        isEdgeScrolling = false
    }

    func hoverCardEdge(at point: NSPoint, in size: NSSize) {
        guard preferences.hoverEdgeScrollEnabled else { return }
        let inset = min(point.x, size.width - point.x)
        // Keep the action row and horizontal scrollbar stationary while targeting them.
        guard canHover, !isCentering, inset < 32, point.y > 48, point.y < size.height - 16 else {
            stopEdgeScroll()
            return
        }
        if edgeTask == nil && isBlocked(at: NSEvent.mouseLocation) { return }
        let speed = (point.x < size.width / 2 ? -1 : 1) * (70 + 380 * (1 - max(0, inset) / 32))
        if edgeTask != nil, speed.sign == edgeSpeed.sign { edgeSpeed = speed; return }
        resetCardHover()
        edgeSpeed = speed
        edgeTask = afterHover(.milliseconds(350)) { [weak self] in
            guard let self, let scroll = self.cardScrollView, self.canHover else { return }
            self.isEdgeScrolling = true
            defer { if !Task.isCancelled { self.isEdgeScrolling = false } }
            while !Task.isCancelled && self.canHover {
                let x = scroll.contentView.bounds.minX + self.edgeSpeed / 30
                guard ShelfCardLayout.reveal(0, in: scroll, restoring: x) else { break }
                do { try await Task.sleep(for: .seconds(1.0 / 30)) } catch { break }
            }
        }
    }

    // MARK: - Card actions

    /// 置顶 and 收藏 clips are used by a single click. The action waits briefly so that a habitual
    /// double click ends on the still-open panel instead of sending its second click to the target app.
    func usesOnSingleClick(_ clip: Clip) -> Bool { clip.isHistoryPinned || clip.isPinned }
    static var singleClickDelay: Duration {
        .milliseconds(Int(min(NSEvent.doubleClickInterval, 0.25) * 1000))
    }
    private var singleClickUse: (id: String, task: Task<Void, Never>)?
    func useOnSingleClick(_ clip: Clip) {
        if let pending = singleClickUse {
            singleClickUse = nil
            pending.task.cancel()
            if pending.id == clip.id { use(clip, action: .automatic); return }
        }
        let task = Task {
            try? await Task.sleep(for: Self.singleClickDelay)
            guard !Task.isCancelled else { return }
            singleClickUse = nil
            use(clip, action: .automatic)
        }
        singleClickUse = (clip.id, task)
    }
    func cancelSingleClickUse() {
        singleClickUse?.task.cancel()
        singleClickUse = nil
    }

    @discardableResult
    func openInBrowser(_ clip: Clip) -> Task<Void, Never> {
        Task {
            do {
                // The list text is an index capped at 100,000 characters; open the original payload.
                guard let payload = try await store.payload(for: clip.id) else {
                    error = "这条记录已不存在，请刷新后重试。"; return
                }
                guard let url = WebAddress.url(from: ClipboardReader.plainText(payload)) else {
                    error = "这条内容不是有效的 HTTP 或 HTTPS 网址。"; return
                }
                preview = nil
                onOpenBrowser?(url.absoluteString)
            } catch { report(error) }
        }
    }

    /// 读原始内容再打开文件夹。双击和回车仍走 `onUse`，这里不复制、不粘贴。
    @discardableResult
    func openInNimbleCommander(_ clip: Clip) -> Task<Void, Never> {
        Task {
            do {
                guard let payload = try await store.payload(for: clip.id) else {
                    error = "这条记录已不存在，请刷新后重试。"; return
                }
                let fileURLs = ClipboardReader.fileURLs(payload)
                let text = fileURLs.isEmpty ? ClipboardReader.plainText(payload) : ""
                let resolution = FolderLocations.resolve(fileURLs: fileURLs, text: text)
                guard case .open(let directories) = resolution else {
                    error = FolderLocations.message(for: resolution); return
                }
                let notice = directories.count == 1 ? "已在 Nimble Commander 中打开" : "已在 Nimble Commander 中打开 \(directories.count) 个文件夹"
                error = nil
                NimbleCommander.open(directories) { [weak self] failure in
                    if let failure { self?.error = failure } else { self?.notify(notice) }
                }
            } catch { report(error) }
        }
    }

    func togglePause() {
        isPaused.toggle()
        monitor.setPaused(isPaused)
        configureSync()
        notify(isPaused ? "已暂停记录与同步，新的复制不会保存" : "已恢复记录")
    }

    func setTemporary(_ id: String, enabled: Bool) {
        draggedClipID = nil
        suppressHistoryClick = false
        perform { [self] in
            let now = Date()
            let changed = try await store.setTemporary(id, enabled: enabled, now: now)
            if changed && enabled {
                notify("已暂存 24 小时", action: .undoTemporary(id: id, deadline: now.addingTimeInterval(86_400)))
            } else {
                notify(enabled ? "未重复加入，原期限不变" : "已移出临时区")
            }
        }
    }

    @discardableResult
    func togglePin(_ clip: Clip) -> Task<Void, Never> {
        let pinning = !clip.isPinned
        return perform { [self] in
            try await store.setPinned(clip.id, pinned: pinning)
            // 加入收藏的同时把内容放回剪贴板；取消收藏不动剪贴板。
            guard pinning else { return }
            notify("已收藏")
            // 面板保留时仍是 key window，此时 ⌘V 会落进搜索框，所以提示不再引导立即粘贴。
            onCopyForFavorite?(clip, "已收藏，并复制到剪贴板")
        }
    }

    @discardableResult
    func toggleHistoryPin(_ clip: Clip) -> Task<Void, Never> {
        perform(selecting: clip.id) { [self] in
            try await store.setHistoryPinned(clip.id, pinned: !clip.isHistoryPinned)
            notify(clip.isHistoryPinned ? "已取消置顶" : "已在历史中置顶")
        }
    }

    @discardableResult
    func assign(_ clipID: String, to board: Pinboard) -> Task<Void, Never> {
        draggedClipID = nil
        suppressHistoryClick = false
        // 拖放只带卡片 ID；复制需要记录上的来源应用信息，从当前列表取回。
        let clip = clips.first { $0.id == clipID }
        return perform { [self] in
            try await store.assign(clipID, to: board.id)
            notify("已加入「\(board.name)」")
            // 加入收藏夹的同时把内容放回剪贴板；复制成功后升级提示，失败时保留「已加入」。
            if let clip { onCopyForFavorite?(clip, "已加入「\(board.name)」，并复制到剪贴板") }
        }
    }

    var canReorderHistory: Bool {
        aroundID == nil && (collection == Self.historyCollection || collection == Self.imagesCollection)
    }

    func canMoveHistoryClip(_ id: String, relativeTo targetID: String) -> Bool {
        guard canReorderHistory, id != targetID,
              let source = clips.first(where: { $0.id == id }),
              let target = clips.first(where: { $0.id == targetID }) else { return false }
        return source.isHistoryPinned == target.isHistoryPinned
    }

    @discardableResult
    func moveHistoryClip(_ id: String, relativeTo targetID: String, after: Bool) -> Task<Void, Never>? {
        guard canMoveHistoryClip(id, relativeTo: targetID) else { return nil }
        return perform(selecting: id) { [self] in
            if try await store.moveHistoryClip(id, relativeTo: targetID, after: after) {
                notify("已调整历史顺序")
            }
        }
    }

    func historyMoveTarget(for id: String, offset: Int) -> String? {
        let shown = visibleClips
        guard let index = shown.firstIndex(where: { $0.id == id }),
              shown.indices.contains(index + offset) else { return nil }
        let target = shown[index + offset].id
        return canMoveHistoryClip(id, relativeTo: target) ? target : nil
    }

    func moveHistoryClip(_ id: String, offset: Int) {
        guard let target = historyMoveTarget(for: id, offset: offset) else { return }
        moveHistoryClip(id, relativeTo: target, after: offset > 0)
    }

    func removeFromCurrentBoard(_ clip: Clip) {
        guard let board = currentBoard else { return }
        perform { [self] in
            try await store.remove(clip.id, from: board.id)
            notify("已从「\(board.name)」移除")
        }
    }

    func delete(_ clip: Clip) {
        perform { [self] in
            try await store.delete(clip.id)
            imageCache.removeObject(forKey: clip.fingerprint as NSString)
            notify("已删除")
        }
    }

    func clearHistory() { perform { [self] in try await store.clearUnpinned(); imageCache.removeAllObjects() } }
    func deleteBoard(_ board: Pinboard) {
        perform { [self] in
            try await store.deleteBoard(board.id)
            if collection == board.id { collection = Self.historyCollection }
            notify("已删除收藏夹「\(board.name)」，内容仍保留")
        }
    }

    /// 先确认再打开置顶窗口。已经悬浮的记录直接回到原窗口。
    func requestFloatPreview(_ clip: Clip) {
        if floatingClipIDs.contains(clip.id) {
            onFloatPreview?(clip)
            return
        }
        ask(.floatPreview(clip)) { [weak self] in self?.onFloatPreview?(clip) }
    }

    func requestDelete(_ clip: Clip) {
        ask(.deleteClip(clip)) { [weak self] in self?.delete(clip) }
    }

    func requestDeleteBoard(_ board: Pinboard) {
        ask(.deleteBoard(board)) { [weak self] in self?.deleteBoard(board) }
    }

    private func ask(_ confirmation: Confirmation, commit: @escaping () -> Void) {
        guard let onConfirm else { return }
        onConfirm(confirmation) { accepted in
            if accepted { commit() }
        }
    }

    enum Confirmation: Equatable {
        case floatPreview(Clip)
        case deleteClip(Clip)
        case deleteBoard(Pinboard)

        var title: String {
            switch self {
            case .floatPreview: return "悬浮显示这条记录？"
            case .deleteClip: return "删除这条记录？"
            case .deleteBoard: return "删除这个收藏夹？"
            }
        }

        var message: String {
            switch self {
            case .floatPreview(let clip):
                return "「\(Self.excerpt(clip.title))」会留在其他窗口前面，可拖动和缩放。关闭该窗口即取消悬浮；同一条记录不会再开一个窗口。"
            case .deleteClip(let clip):
                return "「\(Self.excerpt(clip.title))」会从本机历史中删除，置顶和收藏也一并去掉。此操作无法撤销。"
            case .deleteBoard(let board):
                return "收藏夹「\(board.name)」会被删除。里面的剪贴板记录仍留在历史中。"
            }
        }

        var confirmTitle: String {
            switch self {
            case .floatPreview: return "悬浮显示"
            case .deleteClip: return "删除"
            case .deleteBoard: return "删除收藏夹"
            }
        }

        var isDestructive: Bool {
            if case .floatPreview = self { return false }
            return true
        }

        private static func excerpt(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = trimmed.isEmpty ? "未命名" : trimmed
            guard text.count > 36 else { return text }
            return String(text.prefix(36)) + "…"
        }
    }

    @discardableResult
    func editContent(_ clip: Clip) -> Task<Void, Never> {
        if clip.kind == .image { return editImage(clip, replacingOriginal: true) }
        return Task {
            guard clip.canEditContent else { return }
            do {
                guard let payload = try await store.payload(for: clip.id) else { throw ClipEditError.missing }
                guard editor == nil else { return }
                editor = .content(clip, originalText: ClipboardReader.plainText(payload))
            } catch { report(error) }
        }
    }

    func replaceContent(of clip: Clip, with draft: CaptureDraft, originalTitle: String) async throws {
        let updated = try await store.replaceContent(of: clip, with: draft, originalTitle: originalTitle)
        if preview?.id == updated.id { preview = updated }
        onContentEdited?(updated)
        let visible = await reload(selecting: updated.id)
        let message = visible == false ? "修改已保存，当前列表未显示这条记录" : "修改已保存"
        notify(message, action: visible == true ? nil : .preview(id: updated.id))
    }

    func saveEditor(_ request: EditorRequest, text: String, color: String) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ClipEditError.invalidText }
        switch request {
        case .board(let board):
            let next = Pinboard(id: board?.id ?? UUID().uuidString, name: text, color: color,
                                position: board?.position ?? boards.count)
            try await store.saveBoard(next)
            collection = next.id
        case .rename(let clip): try await store.rename(clip.id, title: text)
        case .note:
            let draft = CaptureDraft(payload: ClipboardReader.textPayload(text), kind: ClipKind.classify(text: text), text: text,
                                     title: Self.noteTitle(text),
                                     sourceBundleID: "local.paste2.app", sourceName: "Paste2")
            let id = try await store.capture(draft, policy: preferences.policy)
            if let board = currentBoard { try await store.assign(id, to: board.id) }
            else { try await store.setPinned(id, pinned: true) }
            selectedID = id
        case .content(let clip, let originalText):
            if request.hasTextChanges(text) {
                guard text.utf8.count <= ClipboardReader.maximumBytes,
                      let draft = ClipboardReader.draft(from: ClipboardReader.textPayload(text)) else { throw ClipEditError.invalidText }
                let originalTitle = clip.sourceBundleID == "local.paste2.app" && clip.title == Self.noteTitle(originalText)
                    ? clip.title : ClipboardReader.textTitle(for: originalText, kind: clip.kind)
                try await replaceContent(of: clip, with: draft, originalTitle: originalTitle)
            }
            editor = nil
            return
        }
        editor = nil
        await reload()
    }

    private static func noteTitle(_ text: String) -> String {
        text.split(separator: "\n").first.map { String($0.prefix(120)) } ?? "新建片段"
    }

    func thumbnail(for clip: Clip) async -> NSImage? {
        if let cached = imageCache.object(forKey: clip.fingerprint as NSString) { return cached }
        do {
            guard let data = try await store.thumbnail(for: clip.id, matching: clip.fingerprint),
                  let image = NSImage(data: data) else { return nil }
            imageCache.setObject(image, forKey: clip.fingerprint as NSString)
            return image
        } catch { report(error); return nil }
    }

    enum ToastAction: Equatable {
        case undoTemporary(id: String, deadline: Date)
        case preview(id: String)

        var title: String {
            switch self {
            case .undoTemporary: return "撤销"
            case .preview: return "查看"
            }
        }
    }

    private(set) var toastAction: ToastAction?

    func toggleMergeSelection(_ id: String) {
        if let index = mergeSelection.firstIndex(of: id) { mergeSelection.remove(at: index) }
        else { mergeSelection.append(id) }
    }

    func copyMergedSelection() {
        let ids = mergeSelection
        Task {
            do {
                let text = try await store.mergedTemporaryText(ids: ids)
                guard collection == Self.temporaryCollection, ids == mergeSelection else { return }
                guard let text else { notify("所选内容已变化、没有文本或超过复制大小限制"); return }
                if copyText(text, confirmation: "已按选择顺序复制 \(ids.count) 条") {
                    mergeSelection = []
                }
            } catch { report(error) }
        }
    }

    @discardableResult
    func performToastAction(_ action: ToastAction) -> Task<Void, Never>? {
        guard toastAction == action else { return nil }
        toastTask?.cancel()
        toastAction = nil
        toast = nil
        switch action {
        case .undoTemporary(let id, let deadline):
            return perform { [self] in
                let changed = try await store.changeTemporaryDeadline(id, matching: deadline, renew: false)
                notify(changed ? "已撤销暂存" : "期限已变化，未移出卡片")
            }
        case .preview(let id):
            return Task {
                do {
                    guard let clip = try await store.clip(for: id) else { throw ClipEditError.missing }
                    guard editor == nil, preview == nil, textRecognitionClip == nil else { return }
                    preview = clip
                } catch { report(error) }
            }
        }
    }

    func renewTemporary(_ id: String, deadline: Date) {
        perform { [self] in
            let changed = try await store.changeTemporaryDeadline(id, matching: deadline, renew: true)
            notify(changed ? "已从现在起再留 24 小时" : "期限已变化，未续期")
        }
    }

    func notify(_ message: String, action: ToastAction? = nil) {
        toastTask?.cancel()
        toastAction = action
        toast = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(action == nil ? 3 : 8))
            if !Task.isCancelled { toastAction = nil; toast = nil }
        }
    }

    func report(_ failure: Error) {
        diagnostics.record(.operationFailed, code: (failure as NSError).code)
        error = failure.localizedDescription
    }

    @discardableResult
    func perform(selecting id: String? = nil, _ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        Task {
            do {
                try await operation()
                await reload(selecting: id)
            }
            catch { report(error) }
        }
    }

    private func scheduleReload(immediate: Bool = false) {
        resetCardHover(clearTrail: true)
        beforeTimeline = nil
        aroundID = nil
        cancelPendingUse()
        pendingScrollX = nil
        draggedClipID = nil
        suppressHistoryClick = false
        pendingSelectionID = nil
        generation += 1 // Immediately invalidate an older in-flight request.
        enqueueReload(immediate: immediate)
    }

    private func enqueueReload(immediate: Bool) {
        reloadTask?.cancel()
        reloadTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            reloadTask = nil
            await reload()
        }
    }
}

enum EditorRequest: Identifiable {
    case board(Pinboard?), rename(Clip), note, content(Clip, originalText: String)
    var id: String {
        switch self {
        case .board(let board): return "board-" + (board?.id ?? "new")
        case .rename(let clip): return "rename-" + clip.id
        case .note: return "note"
        case .content(let clip, _): return "content-" + clip.id
        }
    }
    var title: String {
        switch self {
        case .board(let board): return board == nil ? "新建收藏夹" : "编辑收藏夹"
        case .rename: return "重命名片段"
        case .note: return "新建文本片段"
        case .content: return "编辑内容"
        }
    }
    var initialText: String {
        switch self {
        case .board(let board): return board?.name ?? ""
        case .rename(let clip): return clip.title
        case .note: return ""
        case .content(_, let originalText): return originalText
        }
    }
    var isBoard: Bool { if case .board = self { return true }; return false }
    func hasTextChanges(_ text: String) -> Bool {
        let original = initialText.utf8
        return text.utf8.count != original.count || !text.utf8.elementsEqual(original)
    }
    var isMultiline: Bool {
        switch self {
        case .note, .content: return true
        case .board, .rename: return false
        }
    }
}
