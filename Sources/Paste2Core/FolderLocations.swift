import Foundation

/// 把剪贴板里的文件引用或本地路径解析成要在文件管理器中打开的文件夹。
/// 文件夹打开自身；文件打开所在目录。不启动任何应用。
public enum FolderLocations {
    public static let maximumCount = 8

    /// 同一个 bundle id 可能还有隐藏的拖放残留。优先可见的 Nimble Commander，避免打开 `.NimbleCommander-drag-drop-*.app`。
    public static func preferredApplication(among candidates: [URL]) -> URL? {
        let visible = candidates.filter { !$0.lastPathComponent.hasPrefix(".") }
        if let named = visible.first(where: { $0.deletingPathExtension().lastPathComponent == "Nimble Commander" }) {
            return named
        }
        return visible.first ?? candidates.first
    }

    public enum Resolution: Equatable, Sendable {
        case open([URL])
        case missing
        case tooMany(Int)
    }

    public static let missingMessage = "找不到可打开的本地文件夹。"

    public static func message(for resolution: Resolution) -> String? {
        switch resolution {
        case .open: return nil
        case .missing: return missingMessage
        case .tooMany(let count): return "这些路径分散在 \(count) 个文件夹，一次最多打开 \(maximumCount) 个。"
        }
    }

    /// 只决定要不要显示入口。文件引用看列表里的路径；普通文本必须整段都是路径，避免一段话里夹一个路径就出现按钮。
    public static func canOffer(kind: ClipKind, text: String) -> Bool {
        switch kind {
        case .image, .color, .link: return false
        case .file: return pathLines(text).contains(where: isPathShaped)
        case .text, .code: return looksLikePathList(text)
        }
    }

    /// `fileURLs` 非空时只认文件引用，忽略可能被截断的列表文本。
    /// 文件引用在原文件已删除时仍打开还存在的父目录；手写路径不存在则整段放弃，避免误开父目录。
    public static func resolve(fileURLs: [URL], text: String, manager: FileManager = .default) -> Resolution {
        let fromReferences = !fileURLs.isEmpty
        let sources: [URL]
        if fromReferences {
            sources = fileURLs
        } else {
            let lines = pathLines(text)
            guard looksLikePathList(text) else { return .missing }
            let parsed = lines.compactMap { url(from: $0) }
            guard parsed.count == lines.count else { return .missing }
            sources = parsed
        }
        var directories: [URL] = []
        var seen = Set<String>()
        for source in sources {
            guard let directory = directory(for: source, allowMissingItem: fromReferences, manager: manager) else {
                if !fromReferences { return .missing }
                continue
            }
            let identity = directory.resolvingSymlinksInPath().path
            if seen.insert(identity).inserted { directories.append(directory) }
        }
        if directories.isEmpty { return .missing }
        if directories.count > maximumCount { return .tooMany(directories.count) }
        return .open(directories)
    }

    private static func looksLikePathList(_ text: String) -> Bool {
        let lines = pathLines(text)
        guard !lines.isEmpty, lines.count <= 1024 else { return false }
        return lines.allSatisfy(isPathShaped)
    }

    private static func pathLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    private static func isPathShaped(_ line: String) -> Bool {
        let text = stripped(line)
        guard !text.isEmpty, !text.contains("\0") else { return false }
        let lower = text.lowercased()
        if lower.hasPrefix("http:") || lower.hasPrefix("https:") { return false }
        return lower.hasPrefix("file:") || text.hasPrefix("/") || text.hasPrefix("~")
    }

    private static func stripped(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, let first = text.first, first == text.last, first == "\"" || first == "'" {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func url(from line: String) -> URL? {
        let text = stripped(line)
        let lower = text.lowercased()
        if lower.hasPrefix("file:") {
            guard let url = URL(string: text), url.isFileURL else { return nil }
            // 拒绝 file://其他主机/路径，避免把远程地址当成本机目录。
            if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" { return nil }
            return url.standardizedFileURL
        }
        var path = text
        if path.hasPrefix("~") { path = (path as NSString).expandingTildeInPath }
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    private static func directory(for url: URL, allowMissingItem: Bool, manager: FileManager) -> URL? {
        let path = url.standardizedFileURL.path
        var isDirectory = ObjCBool(false)
        if manager.fileExists(atPath: path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { return url.standardizedFileURL }
            return parentDirectory(of: url, manager: manager)
        }
        guard allowMissingItem else { return nil }
        return parentDirectory(of: url, manager: manager)
    }

    private static func parentDirectory(of url: URL, manager: FileManager) -> URL? {
        let parent = url.standardizedFileURL.deletingLastPathComponent().standardizedFileURL
        var isDirectory = ObjCBool(false)
        guard parent.path != url.standardizedFileURL.path,
              manager.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return parent
    }
}
