import AppKit
import SwiftUI
import Paste2Core

struct LANSyncSettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var sync: LANSyncService
    @ObservedObject var feige: FeigeIngestService
    @State private var code: String
    @State private var message: String?

    init(preferences: Preferences, sync: LANSyncService, feige: FeigeIngestService) {
        self.preferences = preferences; self.sync = sync; self.feige = feige
        _code = State(initialValue: preferences.lanSyncCode)
    }

    var body: some View {
        Section("自动同步") {
            Toggle("开启局域网剪贴板与收藏夹同步", isOn: $preferences.lanSyncEnabled)
            Toggle("收到较新内容时，更新当前剪贴板", isOn: $preferences.lanSyncUpdatesClipboard)
                .disabled(!preferences.lanSyncEnabled)
            HStack {
                Label(sync.status, systemImage: preferences.lanSyncEnabled ? "network" : "network.slash")
                Spacer()
                if let date = sync.lastSync {
                    Text(date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                }
            }.font(.system(size: 11))
            if let error = sync.lastError { Text(error).font(.system(size: 10)).foregroundStyle(.red) }
            if let error = preferences.syncCodeError {
                Text(error).font(.system(size: 10)).foregroundStyle(.red)
                Button("重试钥匙串") { preferences.retrySyncCode(); code = preferences.lanSyncCode }
            }
            Text("每 1 分钟同步新增历史、收藏和收藏夹。收藏变更不改写当前剪贴板；关闭第二项后，新历史也不改写剪贴板。暂停记录会同时暂停收发。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Section("连接自己的 Mac") {
            Text("两台 Mac 连接同一局域网，填入相同同步码并开启同步。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            TextField("同步码", text: $code).font(.system(size: 11, design: .monospaced))
                .textFieldStyle(.roundedBorder).onSubmit(applyCode)
            HStack {
                Button("复制当前同步码") {
                    let payload = ClipPayload(entries: [.init([
                        NSPasteboard.PasteboardType.string.rawValue: Data(preferences.lanSyncCode.utf8),
                        "org.nspasteboard.ConcealedType": Data("1".utf8)
                    ])])
                    message = ClipboardReader.write(payload, to: .general) ? "同步码已复制，不会记录到历史。" : "复制失败，请重试。"
                }.disabled(preferences.lanSyncCode.isEmpty)
                Spacer()
                Button("生成新码") { code = LANSyncGroup.newCode(); message = "点击「应用同步码」后生效。" }
                Button("应用同步码", action: applyCode).disabled(code == preferences.lanSyncCode)
            }.font(.system(size: 11))
            if let message { Text(message).font(.system(size: 10)).foregroundStyle(.secondary) }
        }
        Section("飞鸽文字") {
            Toggle("接收飞鸽发来的文字和链接", isOn: $preferences.feigeIngestEnabled)
            Toggle("写入当前剪贴板", isOn: $preferences.feigeIngestUpdatesClipboard)
                .disabled(!preferences.feigeIngestEnabled)
            HStack {
                Label(feige.status, systemImage: preferences.feigeIngestEnabled ? "iphone.and.arrow.forward" : "iphone.slash")
                Spacer()
                if let date = feige.lastReceived {
                    Text(date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                }
            }.font(.system(size: 11))
            Text("手机飞鸽收到新文字后立即加密推到这台 Mac，使用上方同步码。整段原文都会保存；只有整条就是链接时才按链接处理。暂停记录时不接收，也不改手机自己的剪贴板。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Section {
            Text("仅同组设备加密传输，无云端。支持文本、富文本、链接、图片及 PDF 内容，单条最多 20 MB；Finder 文件引用不传输。首次连接补齐已有收藏及收藏夹，普通旧历史不补发。两端均需更新以同步收藏。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private func applyCode() {
        do {
            let group = try LANSyncGroup(code: code)
            try preferences.setLANSyncCode(group.code)
            code = group.code
            message = "同步码已保存，设备将在下一个周期同步。"
        } catch { message = error.localizedDescription }
    }
}
