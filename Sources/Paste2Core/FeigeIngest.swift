import AppKit
import CryptoKit
import Foundation
import Network

public enum FeigeIngestError: Error {
    case invalid, oversized, stopped, notStored
}

/// 飞鸽手机推送的一条文字。字段名按字母序编码，便于两端用同一份 JSON。
public struct FeigeMessage: Codable, Equatable, Sendable {
    public var id: String
    public var peer: String
    public var text: String
    public var time: Int64
    public var v: Int

    public init(id: String, peer: String, text: String, time: Int64, v: Int = 1) {
        self.id = id; self.peer = peer; self.text = text; self.time = time; self.v = v
    }
}

struct FeigeReply: Codable {
    var ok: Bool
    var stored: Bool
}

/// 与飞鸽 Android 共用的帧：同步码派生 AES-GCM，正文是排序后的 JSON。不是 Mac 之间的局域网同步帧。
public enum FeigeFrame {
    public static let aad = "paste2-feige-v1"
    public static let maximumTextBytes = 60_000
    public static let maximumFrameBytes = 80_000

    public static func normalize(_ code: String) throws -> String { try LANSyncGroup(code: code).code }

    static func key(_ code: String) throws -> SymmetricKey {
        let digest = SHA256.hash(data: Data("Paste2 feige key v1:\(try normalize(code))".utf8))
        return SymmetricKey(data: Data(digest))
    }

    public static func seal<T: Encodable>(_ value: T, code: String, nonce: AES.GCM.Nonce? = nil) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let plain = try encoder.encode(value)
        guard plain.count <= maximumFrameBytes - 28 else { throw FeigeIngestError.oversized }
        let box = try AES.GCM.seal(plain, using: key(code), nonce: nonce ?? AES.GCM.Nonce(), authenticating: Data(aad.utf8))
        guard let combined = box.combined, combined.count <= maximumFrameBytes else { throw FeigeIngestError.oversized }
        return combined
    }

    public static func open<T: Decodable>(_ type: T.Type, code: String, data: Data) throws -> T {
        guard data.count <= maximumFrameBytes else { throw FeigeIngestError.oversized }
        let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: key(code), authenticating: Data(aad.utf8))
        return try JSONDecoder().decode(type, from: plain)
    }

    public static func validate(_ message: FeigeMessage) throws {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard message.v == 1, message.id.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              message.peer.count <= 80, !message.peer.unicodeScalars.contains(where: { $0.value == 0 }),
              message.time > 0, message.time <= now + 300_000,
              let bytes = message.text.data(using: .utf8), (1...maximumTextBytes).contains(bytes.count),
              !message.text.unicodeScalars.contains(where: { $0.value == 0 }),
              !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FeigeIngestError.invalid }
    }
}

/// 整段原文写入剪贴板。只有整条就是一个 http(s) 链接时才附加 public.url，混有说明文字时保留全文。
public enum FeigeClipboard {
    public static let sourceBundleID = "cn.feige.android"

    public static func payload(text: String) -> ClipPayload {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lone = !trimmed.isEmpty && !trimmed.contains(where: \.isWhitespace) &&
            (trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://")) &&
            WebAddress.url(from: trimmed) != nil
        var representations = [NSPasteboard.PasteboardType.string.rawValue: Data((lone ? trimmed : text).utf8)]
        if lone { representations["public.url"] = Data(trimmed.utf8) }
        return ClipPayload(entries: [PasteboardEntry(representations)])
    }

    @MainActor
    public static func draft(_ message: FeigeMessage) -> CaptureDraft? {
        let name = message.peer.isEmpty ? "飞鸽" : "飞鸽 · \(message.peer)"
        return ClipboardReader.draft(from: payload(text: message.text), sourceBundleID: sourceBundleID,
                                     sourceName: String(name.prefix(80)),
                                     date: Date(timeIntervalSince1970: Double(message.time) / 1000))
    }
}

/// 本机监听飞鸽的即时推送。发现名不含同步码；解密失败直接断开，不把正文写入日志。
@MainActor
public final class FeigeIngestService: ObservableObject {
    public static let serviceType = "_feige-paste._tcp"
    @Published public private(set) var status = "未开启"
    @Published public private(set) var lastReceived: Date?
    public var accept: (@MainActor (FeigeMessage) async throws -> Bool)?
    private(set) var port: NWEndpoint.Port?
    private var listener: NWListener?
    private var channels: [UUID: LANSyncChannel] = [:]
    private var code: String?
    private var recent: [String] = []
    private var recentIDs: Set<String> = []

    public init() {}

    public func start(code rawCode: String, discover: Bool) throws {
        let normalized = try FeigeFrame.normalize(rawCode)
        if code == normalized, listener != nil { return }
        stop(status: "正在等待飞鸽")
        code = normalized
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        if !discover { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let listener = try NWListener(using: parameters)
        self.listener = listener
        if discover {
            let host = Host.current().localizedName ?? "Paste2"
            listener.service = NWListener.Service(name: "feige-\(host.prefix(40))", type: Self.serviceType)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.port = listener.port
                    self.status = "等待飞鸽文字"
                case .failed, .waiting:
                    self.status = "局域网监听不可用"
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.channels.count < 4 else { connection.cancel(); return }
                let channel = LANSyncChannel(connection)
                let id = UUID(); self.channels[id] = channel
                let code = self.code
                Task { [weak self] in
                    defer { channel.close(); self?.channels[id] = nil }
                    await self?.receive(channel, code: code)
                }
            }
        }
        listener.start(queue: .main)
        status = "正在等待飞鸽"
    }

    public func stop(status: String = "未开启") {
        code = nil
        listener?.cancel(); listener = nil; port = nil
        for channel in channels.values { channel.close() }
        channels.removeAll()
        self.status = status
    }

    private func receive(_ channel: LANSyncChannel, code: String?) async {
        do {
            try await channel.start()
            guard let code, self.code == code else { throw FeigeIngestError.stopped }
            let data = try await channel.receiveFrame(maximum: FeigeFrame.maximumFrameBytes)
            let message: FeigeMessage
            do { message = try FeigeFrame.open(FeigeMessage.self, code: code, data: data) }
            catch { return }
            do { try FeigeFrame.validate(message) }
            catch {
                try? await channel.sendFrame(FeigeFrame.seal(FeigeReply(ok: false, stored: false), code: code))
                return
            }
            guard self.code == code else { throw FeigeIngestError.stopped }
            if remember(message.id) {
                try await channel.sendFrame(FeigeFrame.seal(FeigeReply(ok: true, stored: false), code: code))
                return
            }
            let stored: Bool
            do { stored = try await accept?(message) ?? false }
            catch { forget(message.id); return }
            guard stored, self.code == code else { forget(message.id); return }
            try await channel.sendFrame(FeigeFrame.seal(FeigeReply(ok: true, stored: true), code: code))
            status = "已接收飞鸽文字"
            lastReceived = Date()
        } catch {}
    }

    private func remember(_ id: String) -> Bool {
        if recentIDs.contains(id) { return true }
        recent.append(id); recentIDs.insert(id)
        if recent.count > 500 { recentIDs.remove(recent.removeFirst()) }
        return false
    }

    private func forget(_ id: String) {
        recentIDs.remove(id)
        recent.removeAll { $0 == id }
    }
}
