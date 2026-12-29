import Foundation
import GRDB
import Darwin

public struct HistoryExportResult: Sendable {
    public let count: Int
    public let nonTextCount: Int
}

extension HistoryStore {
    /// Stream a single database snapshot, without the card-list limit or search
    /// index truncation. Failure/cancellation leaves the previous destination intact.
    public func exportMarkdown(filter: HistoryFilter, title: String, to destination: URL) throws -> HistoryExportResult {
        try Task.checkCancellation()
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".paste2-export-\(UUID()).tmp")
        let manager = FileManager.default
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: temporary) }
        let file = try FileHandle(forWritingTo: temporary)
        let dateFormatter = ISO8601DateFormatter()
        defer { try? file.close() }
        func append(_ string: String) throws { try file.write(contentsOf: Data(string.utf8)) }
        try append("# \(HistoryMarkdownExport.heading(title))\n\n导出范围：当前收藏夹或历史的筛选结果。正文按原文保存；图片和其他二进制内容不嵌入，文件仅导出引用。\n")
        let result = try database.read { db in
            if let boardID = filter.boardID, try Pinboard.fetchOne(db, key: boardID) == nil {
                throw HistoryExportError.collectionMissing
            }
            let now = Date()
            let search = HistorySearch(filter.query, now: now)
            var count = 0, nonText = 0
            try Self.forEachClip(in: db, filter: filter, search: search, now: now) { clip in
                try Task.checkCancellation()
                guard let data = try Data.fetchOne(db, sql: "SELECT data FROM payloads WHERE clipID = ?", arguments: [clip.id]) else {
                    throw HistoryExportError.payloadMissing
                }
                let payload = try PropertyListDecoder().decode(ClipPayload.self, from: data)
                let text = ClipboardReader.fileURLs(payload).isEmpty
                    ? ClipboardReader.plainText(payload)
                    : ClipboardReader.fileURLs(payload).map(\.absoluteString).joined(separator: "\n")
                count += 1
                try append("\n## \(count). \(HistoryMarkdownExport.heading(clip.title))\n\n")
                try append("类型：\(clip.kind.label) · 来源：\(HistoryMarkdownExport.heading(clip.sourceName)) · 时间：\(dateFormatter.string(from: clip.lastCopied))\n\n")
                if text.isEmpty {
                    nonText += 1
                    try append("此记录没有文本表示，原始二进制内容未导出。\n")
                    if let recognized = try String.fetchOne(db, sql: "SELECT text FROM imageText WHERE clipID = ?", arguments: [clip.id]), !recognized.isEmpty {
                        try append("\n已识别文字：\n\n" + HistoryMarkdownExport.literalBlock(recognized))
                    }
                } else {
                    try append(HistoryMarkdownExport.literalBlock(text))
                }
            }
            return HistoryExportResult(count: count, nonTextCount: nonText)
        }
        try append("\n---\n\n共 \(result.count) 条记录，其中 \(result.nonTextCount) 条无文本表示。\n")
        try file.synchronize()
        try file.close()
        try Task.checkCancellation()
        // The sibling temporary file makes replacement atomic on the target volume.
        guard Darwin.rename(temporary.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return result
    }
}

enum HistoryExportError: LocalizedError {
    case collectionMissing, payloadMissing
    var errorDescription: String? {
        switch self {
        case .collectionMissing: return "收藏夹已不存在，请重新选择导出范围。"
        case .payloadMissing: return "有记录缺少原始内容，导出已取消，目标文件未被替换。"
        }
    }
}

enum HistoryMarkdownExport {
    static func heading(_ text: String) -> String {
        var output = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        for character in ["\\", "`", "*", "_", "[", "]", "<", ">", "#", "|"] {
            output = output.replacingOccurrences(of: character, with: "\\" + character)
        }
        return output
    }

    static func literalBlock(_ text: String) -> String {
        var longest = 0, current = 0
        for character in text {
            if character == "`" { current += 1; longest = max(longest, current) } else { current = 0 }
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return fence + "text\n" + text + (text.hasSuffix("\n") ? "" : "\n") + fence + "\n"
    }
}
