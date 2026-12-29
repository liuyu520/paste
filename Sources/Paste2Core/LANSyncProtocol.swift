import AppKit
import CryptoKit
import Foundation

public enum LANSyncError: LocalizedError {
    case invalidCode, invalidMessage, oversized, disconnected, timedOut, stopped

    public var errorDescription: String? {
        switch self {
        case .invalidCode: return "同步码应为 32 位十六进制字符；请复制另一台 Mac 的同步码。"
        case .invalidMessage: return "同步数据校验失败，请确认两台 Mac 使用相同版本和同步码。"
        case .oversized: return "同步内容超过单次传输大小限制。"
        case .disconnected: return "同步连接已断开，将在下一个周期重试。"
        case .timedOut: return "同步连接超时，将在下一个周期重试。"
        case .stopped: return "同步已停止。"
        }
    }
}

/// A random shared code authenticates the group; clipboard content never appears in Bonjour records.
public struct LANSyncGroup: Sendable, Equatable {
    public let code: String
    public let id: String
    private let keyData: Data
    static let maximumFrameBytes = ClipboardReader.maximumBytes + 2 * 1024 * 1024

    public init(code: String) throws {
        let normalized = code.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        guard normalized.count == 32, normalized.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw LANSyncError.invalidCode
        }
        self.code = normalized
        keyData = Data(SHA256.hash(data: Data("Paste2 LAN key v1:\(normalized)".utf8)))
        id = SHA256.hash(data: Data("Paste2 LAN group v1:\(normalized)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public static func newCode() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    func seal<T: Encodable>(_ value: T) throws -> Data {
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let plain = try encoder.encode(value)
        guard plain.count <= Self.maximumFrameBytes - 28 else { throw LANSyncError.oversized }
        return try AES.GCM.seal(plain, using: SymmetricKey(data: keyData),
                                authenticating: Data("paste2-sync-v1".utf8)).combined!
    }

    func open<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        guard data.count <= Self.maximumFrameBytes else { throw LANSyncError.oversized }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: keyData),
                                    authenticating: Data("paste2-sync-v1".utf8))
        return try PropertyListDecoder().decode(type, from: plain)
    }
}

public struct LANSyncRecord: Codable, Sendable {
    public var sequence: Int64
    public var payload: ClipPayload
    public var date: Date
    public var sourceBundleID: String
    public var sourceName: String

    public static func canTransfer(_ payload: ClipPayload) -> Bool {
        let allowed = Set(ClipboardReader.supportedTypes.map(\.rawValue))
            .subtracting([NSPasteboard.PasteboardType.fileURL.rawValue])
        return !payload.entries.isEmpty && payload.entries.count <= 1024 && payload.byteCount <= ClipboardReader.maximumBytes &&
            payload.entries.allSatisfy { entry in
                !entry.representations.isEmpty && Set(entry.representations.keys).isSubset(of: allowed) &&
                entry.representations.values.allSatisfy { !$0.isEmpty } &&
                entry.representations["public.url"].map { String(decoding: $0, as: UTF8.self).lowercased().hasPrefix("file:") == false } != false
            }
    }
}

struct LANSyncRequest: Codable {
    var version = 1
    var requestID = UUID().uuidString
    var after: Int64
    var collectionsAfter: Int64? = nil
}

public struct LANSyncBatch: Codable, Sendable {
    public var deviceID: String
    public var deviceName: String
    public var records: [LANSyncRecord]
    public var cursor: Int64
    public var hasMore: Bool
    var collections: LANSyncCollections? = nil
}

struct LANSyncResponse: Codable {
    var version = 1
    var requestID: String
    var batch: LANSyncBatch
}

// Both network and cloud-folder imports share validation, privacy filtering and limits.
extension LANSyncBatch {
    @MainActor
    func validatedDrafts(after: Int64, excludedApps: Set<String>) throws -> [CaptureDraft] {
        guard UUID(uuidString: self.deviceID) != nil, self.deviceName.count <= 100,
              self.records.count <= 100, self.cursor >= after,
              !self.hasMore || self.cursor > after else { throw LANSyncError.invalidMessage }
        var sequence = after
        var bytes = 0
        var drafts: [CaptureDraft] = []
        for record in self.records {
            bytes += record.payload.byteCount
            guard record.sequence > sequence, record.sequence <= self.cursor,
                  bytes <= ClipboardReader.maximumBytes, LANSyncRecord.canTransfer(record.payload),
                  record.sourceBundleID.count <= 1024, record.sourceName.count <= 200,
                  record.date.timeIntervalSince1970.isFinite, record.date.timeIntervalSince1970 > 0,
                  record.date <= Date().addingTimeInterval(300) else { throw LANSyncError.invalidMessage }
            sequence = record.sequence
            if let draft = ClipboardReader.draft(from: record.payload, sourceBundleID: record.sourceBundleID,
                                                 sourceName: record.sourceName, excludedApps: excludedApps, date: record.date) {
                drafts.append(draft)
            }
        }
        return drafts
    }
}
