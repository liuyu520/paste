import SwiftUI
import ServiceManagement
import KeyboardShortcuts
import Paste2Core

struct SettingsView: View {
    static let size = NSSize(width: 550, height: 688)
    @ObservedObject var model: AppModel
    @ObservedObject var preferences: Preferences
    private let isSelfTest: Bool
    @State private var tab = 0
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var accessibilityEnabled = AXIsProcessTrusted()
    @State private var confirmClear = false
    @State private var serviceError: String?
    @State private var showBuildInfo = false

    init(model: AppModel, preferences: Preferences, initialTab: Int = 0, isSelfTest: Bool = false) {
        self.model = model; self.preferences = preferences
        self.isSelfTest = isSelfTest
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 31)).foregroundStyle(Palette.accent.gradient)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Paste2").font(.system(size: 23, weight: .bold, design: .rounded))
                    Text("让每一次复制，都有迹可循。").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(ApplicationBuildInfo.current.label) { showBuildInfo.toggle() }
                    .font(.system(size: 11, design: .monospaced)).buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("查看构建时间和当前运行位置").accessibilityIdentifier("application-build-info")
                    .popover(isPresented: $showBuildInfo) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Paste2 \(ApplicationBuildInfo.current.label)").font(.headline)
                            Text("构建时间：\(ApplicationBuildInfo.current.builtAt)")
                            Text("代码版本：\(ApplicationBuildInfo.current.revision)")
                            Text("运行位置：\(ApplicationBuildInfo.current.location)").textSelection(.enabled)
                            if ApplicationBuildInfo.current.revision.hasSuffix("-dirty") {
                                Text("此构建包含尚未提交的本地修改。").foregroundStyle(.secondary)
                            }
                        }.font(.system(size: 11)).padding(20).frame(width: 380)
                    }
            }.padding(26)
            Picker("设置", selection: $tab) {
                Text("通用").tag(0); Text("隐私与存储").tag(1); Text("局域网同步").tag(2)
                Text("电量监控").tag(3)
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 26).padding(.bottom, 12)
            Form {
                if tab == 0 { general }
                else if tab == 1 { privacy }
                else if tab == 2 { LANSyncSettingsView(preferences: preferences, sync: model.lanSync, feige: model.feigeIngest) }
                else { BatterySettingsView(preferences: preferences, monitor: model.batteryMonitor, alerts: model.batteryAlerts) }
                if let serviceError { Text(serviceError).font(.system(size: 11)).foregroundStyle(.red) }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            Divider()
            HStack {
                Label("本地保存 · 可选 iCloud / 局域网同步", systemImage: "lock.shield").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button("导出诊断…") { exportDiagnostics() }.font(.system(size: 11)).buttonStyle(.link)
                    .accessibilityIdentifier("export-diagnostics")
                Button("开源致谢") { showAcknowledgments() }.font(.system(size: 11)).buttonStyle(.link)
            }.padding(.horizontal, 26).frame(height: 44)
        }
        .frame(width: Self.size.width, height: Self.size.height).background(Color(nsColor: .windowBackgroundColor)).tint(Palette.accent)
        .alert("清空普通历史？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空历史", role: .destructive) { model.clearHistory() }
        } message: { Text("置顶、收藏、收藏夹和未到期的临时区内容会保留。此操作无法撤销。") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityEnabled = AXIsProcessTrusted()
            loginEnabled = SMAppService.mainApp.status == .enabled
        }
    }

    @ViewBuilder private var general: some View {
        Section("通用") {
            Toggle("登录时启动 Paste2", isOn: Binding(get: { loginEnabled }, set: setLogin))
            Toggle("复制成功时播放提示音", isOn: $preferences.soundEnabled)
            Picker("外观", selection: $preferences.appearance) {
                Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
            }
            ICloudSyncSettingsView(preferences: preferences, sync: model.iCloudSync)
        }
        Section {
            Toggle("双击卡片、单击置顶或收藏、按 ⌘数字时自动粘贴", isOn: $preferences.pasteAutomatically)
            Text("「黏贴」按钮和回车始终直接粘贴。只复制请按 ⌘C。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            Toggle("始终以纯文本粘贴", isOn: $preferences.alwaysPastePlainText)
                .accessibilityIdentifier("always-paste-plain-text")
            Text("使用或复制历史内容时移除文字格式；图片和文件保持原样，历史中的原始格式仍会保留。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(accessibilityEnabled ? "辅助功能已授权" : "直接粘贴需要辅助功能权限",
                          systemImage: accessibilityEnabled ? "checkmark.shield" : "hand.raised")
                        .foregroundStyle(accessibilityEnabled ? Color(nsColor: .systemGreen) : Color.primary)
                    Text("未授权时仍可正常记录、搜索和复制，再按 ⌘V 粘贴。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(accessibilityEnabled ? "检查权限" : "开启权限…") {
                    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    accessibilityEnabled = AXIsProcessTrustedWithOptions(options)
                    if !accessibilityEnabled, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }.font(.system(size: 12))
        } header: { Text("使用内容") }
        Section {
            Toggle("悬停后自动居中", isOn: $preferences.hoverCenterEnabled)
            if preferences.hoverCenterEnabled {
                Picker("等待时间", selection: $preferences.hoverDelayMS) {
                    ForEach(Preferences.hoverDelays, id: \.self) { delay in
                        Text(delay == 1000 ? "1 秒" : "\(delay) 毫秒").tag(delay)
                    }
                }.pickerStyle(.segmented)
                Toggle("居中后选框闪烁 2 秒", isOn: $preferences.hoverPulseEnabled)
                Toggle("继续悬停 0.7 秒显示预览", isOn: $preferences.hoverPreviewEnabled)
            }
            Toggle("停在列表两侧时连续滚动", isOn: $preferences.hoverEdgeScrollEnabled)
        } header: {
            Text("历史卡片悬停")
        } footer: {
            Text("按住 ⌥ 暂停自动居中、预览和边缘滚动。")
        }
        Section("键盘快捷键") {
            if isSelfTest {
                // Binding-only recorders render without registering hotkeys or writing real shortcut preferences.
                KeyboardShortcuts.Recorder("打开剪贴板", shortcut: .constant(.init(.v, modifiers: [.command, .shift])))
                KeyboardShortcuts.Recorder("截图到剪贴板", shortcut: .constant(.init(.a, modifiers: [.command, .control])))
            } else {
                KeyboardShortcuts.Recorder("打开剪贴板", name: .toggleShelf)
                    .shortcutValidation { shortcut in
                        shortcut == KeyboardShortcuts.getShortcut(for: .takeScreenshot)
                            ? .disallow(reason: "此快捷键已用于截图到剪贴板，请选择其他组合。") : .allow
                    }
                KeyboardShortcuts.Recorder("截图到剪贴板", name: .takeScreenshot)
                    .shortcutValidation { shortcut in
                        shortcut == KeyboardShortcuts.getShortcut(for: .toggleShelf)
                            ? .disallow(reason: "此快捷键已用于打开剪贴板，请选择其他组合。") : .allow
                    }
            }
            KeyboardShortcuts.Recorder("暂存选中卡片（仅面板）", shortcut: $preferences.temporaryShortcut)
                .shortcutValidation { shortcut in
                    if shortcut == KeyboardShortcuts.getShortcut(for: .takeScreenshot) || shortcut == KeyboardShortcuts.getShortcut(for: .toggleShelf) {
                        return .disallow(reason: "已用于全局快捷键。")
                    }
                    let usesPanelCommand = shortcut.modifiers.contains(.command) &&
                        [.f, .l, .o, .comma, .n, .d, .c, .one, .two, .three, .four, .five, .six, .seven, .eight, .nine].contains(shortcut.key)
                    if usesPanelCommand || shortcut == .editSelectedClip {
                        return .disallow(reason: "此组合已用于面板操作。")
                    }
                    return .allow
                }
            HStack {
                Text("截图后标注，完成后复制 · 空格切换窗口").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button("截图权限…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }.font(.system(size: 11)).buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private var privacy: some View {
        Section("图片文字") {
            Toggle("自动识别本机新复制的图片", isOn: $preferences.automaticallyRecognizeImages)
            Text("识别在本机完成，结果可用于历史搜索。默认关闭；也可在图片右键菜单中选择「提取文字…」。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        Section("历史记录") {
            Picker("最多保留", selection: $preferences.maxItems) {
                ForEach([100, 500, 1000, 5000], id: \.self) { Text("\($0) 条").tag($0) }
            }
            Picker("保留时间", selection: $preferences.maxDays) {
                Text("7 天").tag(7); Text("30 天").tag(30); Text("90 天").tag(90); Text("不按时间清理").tag(0)
            }
            HStack {
                Text("\(model.totalCount) 项 · \(ByteCountFormatter.string(fromByteCount: Int64(model.storedBytes), countStyle: .file))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("清空历史…", role: .destructive) { confirmClear = true }
            }
            Text("置顶和收藏不受自动清理影响。普通历史内容总量限制为 256 MB，单次复制上限 20 MB。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        Section {
            TextEditor(text: $preferences.excludedApps).font(.system(size: 11, design: .monospaced)).frame(height: 95)
            Button("添加应用…") { selectExcludedApp() }
            Text("每行一个应用 Bundle ID。保密、临时和自动生成的剪贴板内容会自动跳过。未标记的密码可能被记录，可暂停记录或排除来源应用。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        } header: { Text("不记录这些应用") }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginEnabled = SMAppService.mainApp.status == .enabled
            serviceError = SMAppService.mainApp.status == .requiresApproval ? "请在系统设置 → 通用 → 登录项中允许 Paste2。" : nil
        } catch { serviceError = error.localizedDescription; loginEnabled = SMAppService.mainApp.status == .enabled }
    }

    private func selectExcludedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            Task { @MainActor in
                var ids = preferences.excludedBundleIDs; ids.insert(id)
                preferences.excludedApps = ids.sorted().joined(separator: "\n")
            }
        }
    }

    private func showAcknowledgments() {
        if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") {
            NSWorkspace.shared.open(url)
        }
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Paste2-Diagnostics.txt"
        panel.message = "仅导出运行状态和最近事件，不包含剪贴板正文、搜索词或同步码，也不会自动上传。"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try DiagnosticsReport.write(model: model, accessibilityTrusted: isSelfTest ? false : AXIsProcessTrusted(), to: url)
                serviceError = nil
                model.notify("诊断报告已保存")
            } catch { serviceError = "诊断报告保存失败，请检查目标文件夹是否可写。" }
        }
    }
}
