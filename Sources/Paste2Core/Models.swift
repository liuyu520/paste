import Foundation
import CryptoKit
import GRDB

public enum ClipKind: String, Codable, CaseIterable, Sendable {
    case text, link, code, image, file, color

    public var label: String {
        switch self {
        case .text: return "文本"
        case .link: return "链接"
        case .code: return "代码"
        case .image: return "图片"
        case .file: return "文件"
        case .color: return "颜色"
        }
    }

    public var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .image: return "photo"
        case .file: return "doc.on.doc"
        case .color: return "paintpalette"
        }
    }

    public static func classify(text: String) -> ClipKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: "^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$", options: .regularExpression) != nil {
            return .color
        }
        if !trimmed.contains(where: { $0.isWhitespace }), let url = URL(string: trimmed),
           ["https", "http", "ftp", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            return .link
        }
        let patterns = ["(?m)^\\s*(import |from .+ import |func |function |class |struct |const |let |var |def |SELECT |SELECT$|#!/|npm |git |curl |docker |ssh )",
                        "[{};]\\s*\\n", "(?m)^\\s*[\\\"'].+[\\\"']\\s*:"]
        if patterns.contains(where: { trimmed.range(of: $0, options: .regularExpression) != nil }) { return .code }
        return .text
    }
}

/// An entry preserves all safe representations of ONE pasteboard item.
/// Keeping item boundaries is essential for copying several Finder files.
public struct PasteboardEntry: Codable, Sendable, Equatable {
    public var representations: [String: Data]
    public init(_ representations: [String: Data]) { self.representations = representations }
}

public struct ClipPayload: Codable, Sendable, Equatable {
    public var entries: [PasteboardEntry]
    public init(entries: [PasteboardEntry]) { self.entries = entries }

    public var byteCount: Int { entries.reduce(0) { $0 + $1.representations.values.reduce(0) { $0 + $1.count } } }

    /// Type names, lengths and item boundaries avoid ambiguous concatenation hashes.
    public var fingerprint: String {
        var hash = SHA256()
        func feed(_ data: Data) {
            var length = UInt64(data.count).bigEndian
            withUnsafeBytes(of: &length) { hash.update(data: Data($0)) }
            hash.update(data: data)
        }
        for entry in entries {
            feed(Data("item".utf8))
            for key in entry.representations.keys.sorted() {
                feed(Data(key.utf8))
                feed(entry.representations[key]!)
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public struct CaptureDraft: Sendable {
    public var payload: ClipPayload
    public var kind: ClipKind
    public var text: String
    public var title: String
    public var sourceBundleID: String
    public var sourceName: String
    public var thumbnail: Data?
    public var date: Date

    public init(payload: ClipPayload, kind: ClipKind, text: String, title: String,
                sourceBundleID: String = "", sourceName: String = "未知应用", thumbnail: Data? = nil, date: Date = Date()) {
        self.payload = payload; self.kind = kind; self.text = text; self.title = title
        self.sourceBundleID = sourceBundleID; self.sourceName = sourceName
        self.thumbnail = thumbnail; self.date = date
    }
}

public struct Clip: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable, Equatable {
    public static let databaseTableName = "clips"
    public var id: String
    public var fingerprint: String
    public var kind: ClipKind
    public var title: String
    public var text: String
    public var sourceBundleID: String
    public var sourceName: String
    public var firstCopied: Date
    public var lastCopied: Date
    public var copyCount: Int
    /// The existing favorite flag; independent of history ordering.
    public var isPinned: Bool
    public var byteCount: Int
    public var historyPinOrder: Int64? = nil
    /// Local display order in Julian days; copying again restores ordinary recency.
    public var historyOrder: Double? = nil
    /// 本机临时区的到期时间；与复制时间、收藏和置顶无关。
    public var temporaryUntil: Date? = nil

    public var isHistoryPinned: Bool { historyPinOrder != nil }
    /// 历史卡片栏收起置顶后，仍显示的置顶项数量。只裁卡片，不改查询顺序。
    public static let collapsedHistoryPinLimit = 2

    /// 收起时保留前若干个历史置顶、命中搜索的置顶和全部普通项。
    /// 收藏、收藏夹、图片和临时区传入 `false`，调用方决定是否处于历史分组。
    public static func visibleShelfCards(_ clips: [Clip], collapsingHistoryPins: Bool,
                                         matchingPinIDs: Set<String> = []) -> [Clip] {
        guard collapsingHistoryPins else { return clips }
        var remainingPins = collapsedHistoryPinLimit
        return clips.filter { clip in
            guard clip.isHistoryPinned else { return true }
            guard remainingPins > 0 else { return matchingPinIDs.contains(clip.id) }
            remainingPins -= 1
            return true
        }
    }

    public var canEditContent: Bool { kind != .file }
    public var webURL: URL? { [.link, .text].contains(kind) ? WebAddress.url(from: text) : nil }
}

public struct Pinboard: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable, Equatable {
    public static let databaseTableName = "boards"
    public var id: String
    public var name: String
    public var color: String
    public var position: Int

    public init(id: String = UUID().uuidString, name: String, color: String = "blue", position: Int = 0) {
        self.id = id; self.name = name; self.color = color; self.position = position
    }
}

public struct HistoryFilter: Sendable, Equatable {
    public var query: String = ""
    public var kind: ClipKind?
    public var pinnedOnly: Bool = false
    public var boardID: String?
    public var temporaryOnly: Bool
    public var aroundID: String?
    public init(query: String = "", kind: ClipKind? = nil, pinnedOnly: Bool = false, boardID: String? = nil, temporaryOnly: Bool = false) {
        self.temporaryOnly = temporaryOnly
        self.query = query; self.kind = kind; self.pinnedOnly = pinnedOnly; self.boardID = boardID
    }
}

public struct RetentionPolicy: Sendable {
    public var maxItems: Int
    public var maxDays: Int
    public var maxBytes: Int
    public init(maxItems: Int = 1000, maxDays: Int = 30, maxBytes: Int = 256 * 1024 * 1024) {
        self.maxItems = maxItems; self.maxDays = maxDays; self.maxBytes = maxBytes
    }
}

public struct StoreStats: Sendable {
    public let count: Int
    public let pinnedCount: Int
    public let bytes: Int
}
