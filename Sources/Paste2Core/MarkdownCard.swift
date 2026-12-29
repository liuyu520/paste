// Adapted from Pico / floattrans (MIT), commit b7739761367758f431513c6520d2c905b5e5db29.
// See THIRD_PARTY_NOTICES.md for attribution and license.
import Foundation

/// 翻译卡片的轻量 Markdown 渲染。路线：纯本地行级解析＋系统
/// AttributedString 行内样式，零第三方依赖、零网络（Markdown 里的远程
/// 图片一律不加载）。任何解析不确定的内容都按纯文本原样显示——最坏
/// 情况就是「和今天一样」，绝不会更糟。
public enum MarkdownCard {
    public struct ListItem: Equatable {
        public let indent: Int
        public let text: String
    }

    public struct OrderedItem: Equatable {
        public let number: Int
        public let text: String
    }

    public enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(items: [ListItem])
        /// 有序列表保留源文本里的真实序号——引擎/原文写几就是几，
        /// 不按渲染下标重编（否则 2/3/4 条目会被重置成 1）。
        case ordered(items: [OrderedItem])
        case code(String)
        case quote(String)
        case divider
    }

    public struct Document: Equatable {
        /// 是否检测到 Markdown 强特征（标题/围栏/列表/引用/分隔线）。
        /// 没有强特征的文本按纯文本原样渲染，避免 `2*3*4` 这类误判。
        public let isMarkdown: Bool
        public let blocks: [Block]
    }

    private static let cjkRange: ClosedRange<UInt32> = 0x4E00...0x9FFF

    /// 行级解析。规则刻意保守：只有行首的强特征才算 Markdown 结构。
    public static func parse(_ text: String) -> Document {
        var isMarkdown = false
        var blocks: [Block] = []
        var paragraph: [String] = []
        var bullets: [(Int, String)] = []
        var ordered: [OrderedItem] = []
        var quote: [String] = []
        var code: [String]?
        /// 空行延迟处理：列表项之间的空行（引擎输出段落分隔）不断开列表，
        /// 只有空行后接了别的块才真正分段——否则 1/2/3/4 会被拆成四个
        /// 单条列表、每个都从 1 数起（2026-09-20 用户报「全是一」）。
        var pendingBlank = false

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let joined = paragraph.reduce("") { acc, line in
                guard !acc.isEmpty else { return line }
                if let last = acc.last, let scalar = last.unicodeScalars.first, cjkRange.contains(scalar.value) {
                    return acc + line
                }
                return acc + " " + line
            }
            blocks.append(.paragraph(joined))
            paragraph = []
        }
        func flushBullets() {
            guard !bullets.isEmpty else { return }
            blocks.append(.bullet(items: bullets.map { ListItem(indent: $0, text: $1) }))
            bullets = []
        }
        func flushOrdered() {
            guard !ordered.isEmpty else { return }
            blocks.append(.ordered(items: ordered))
            ordered = []
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            blocks.append(.quote(quote.joined(separator: "\n")))
            quote = []
        }
        func flushAll() {
            flushParagraph()
            flushBullets()
            flushOrdered()
            flushQuote()
            pendingBlank = false
        }

        for line in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            if code != nil {
                // 围栏代码块：内容原样保留，直到闭合围栏
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flushAll()
                isMarkdown = true
                code = []
                continue
            }
            if line.isEmpty || line.trimmingCharacters(in: .whitespaces).isEmpty {
                pendingBlank = true
                continue
            }
            if let match = headingMatch(line) {
                flushAll()
                isMarkdown = true
                blocks.append(.heading(level: match.level, text: match.content))
                continue
            }
            if isDivider(line) {
                flushAll()
                isMarkdown = true
                blocks.append(.divider)
                continue
            }
            if let match = bulletMatch(line) {
                if pendingBlank && bullets.isEmpty { flushAll() }
                flushParagraph()
                flushOrdered()
                flushQuote()
                isMarkdown = true
                pendingBlank = false
                bullets.append((match.indent, match.content))
                continue
            }
            if let match = orderedMatch(line) {
                if pendingBlank && ordered.isEmpty { flushAll() }
                flushParagraph()
                flushBullets()
                flushQuote()
                isMarkdown = true
                pendingBlank = false
                ordered.append(match)
                continue
            }
            if line.hasPrefix(">") {
                flushParagraph()
                flushBullets()
                flushOrdered()
                isMarkdown = true
                quote.append(String(line.dropFirst(line.hasPrefix("> ") ? 2 : 1)))
                continue
            }
            flushBullets()
            flushOrdered()
            flushQuote()
            if pendingBlank {
                // 空行后的普通段落行：段落照旧分段
                flushParagraph()
                pendingBlank = false
            }
            paragraph.append(line)
        }
        if let code {
            blocks.append(.code(code.joined(separator: "\n")))
        }
        flushAll()
        // 行内强特征：双星（加粗）/双反引号（行内码）/双波浪（删除线）。
        // 单星算术（2*3*4）不会被误判。
        if !isMarkdown,
            text.contains("**") || text.contains("``") || text.contains("~~") {
            isMarkdown = true
            blocks = [.paragraph(text)]
        }
        if !isMarkdown {
            return Document(isMarkdown: false, blocks: [.paragraph(text)])
        }
        return Document(isMarkdown: true, blocks: blocks)
    }

    // MARK: - 行模式匹配

    private static func headingMatch(_ line: String) -> (level: Int, content: String)? {
        var level = 0
        for char in line {
            if char == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6, level < line.count else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func bulletMatch(_ line: String) -> (indent: Int, content: String)? {
        var indent = 0
        let whitespace = line.prefix { $0 == " " || $0 == "\t" }
        for char in whitespace { indent += char == "\t" ? 4 : 1 }
        let rest = line.dropFirst(whitespace.count)
        guard let marker = rest.first, marker == "-" || marker == "*" || marker == "+" else { return nil }
        let after = rest.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        return (indent, after.trimmingCharacters(in: .whitespaces))
    }

    private static func orderedMatch(_ line: String) -> OrderedItem? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let spaceIndex = trimmed.firstIndex(of: " ") else { return nil }
        let marker = trimmed[trimmed.startIndex..<spaceIndex]
        guard marker.count <= 9, marker.hasSuffix("."),
              let number = Int(marker.dropLast()) else { return nil }
        return OrderedItem(number: number, text: String(trimmed[trimmed.index(after: spaceIndex)...]).trimmingCharacters(in: .whitespaces))
    }

    private static func isDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3 else { return false }
        let distinct = Set(trimmed)
        return distinct.count == 1 && (distinct.contains("-") || distinct.contains("*") || distinct.contains("_"))
    }
}

