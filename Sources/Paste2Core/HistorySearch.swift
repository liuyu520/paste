import Foundation
import GRDB

public struct SearchExcerpt: Sendable {
    public enum Field: Sendable { case body, title, imageText, source }
    public let field: Field
    public let text: String
    public let highlights: [Range<String.Index>]
}

extension HistoryStore {
    /// Only visible cards need snippets. OCR uses the saved text and never starts recognition.
    public func searchExcerpt(for clip: Clip, query: String) throws -> SearchExcerpt? {
        let search = HistorySearch(query)
        guard search.needsRanking else { return nil }
        var fields: [(SearchExcerpt.Field, String)] = [(.body, clip.text), (.title, clip.title)]
        if clip.kind == .image, let ocr = try recognizedText(for: clip.id) {
            fields.insert((.imageText, ocr), at: 0)
        }
        fields += [(.source, clip.sourceName), (.source, clip.sourceBundleID)]
        for match in [HistorySearch.literal, HistorySearch.approximate] {
            for (field, value) in fields where !value.isEmpty {
                let terms = field == .source ? search.terms + search.sources : search.terms
                guard let hit = terms.lazy.compactMap({ match($0, value) }).first else { continue }
                // Keep the hit in the first lines even after thousands of characters or newlines.
                let prefix = value[..<hit.lowerBound].suffix(20)
                let start = prefix.lastIndex(where: \.isNewline).map { value.index(after: $0) } ?? prefix.startIndex
                let tail = value[hit.lowerBound...].prefix(140)
                let excerpt = (start == value.startIndex ? "" : "…") + String(value[start..<tail.endIndex])
                    + (tail.endIndex == value.endIndex ? "" : "…")
                var highlights: [Range<String.Index>] = []
                for term in terms {
                    var cursor = excerpt.startIndex
                    while let range = excerpt.range(of: term, options: [.caseInsensitive, .widthInsensitive],
                                                    range: cursor..<excerpt.endIndex), !range.isEmpty {
                        highlights.append(range)
                        cursor = range.upperBound
                    }
                }
                if highlights.isEmpty {
                    let offset = value.distance(from: start, to: hit.lowerBound) + (start == value.startIndex ? 0 : 1)
                    let lower = excerpt.index(excerpt.startIndex, offsetBy: offset)
                    let upper = excerpt.index(lower, offsetBy: min(140, value.distance(from: hit.lowerBound, to: hit.upperBound)))
                    highlights.append(lower..<upper)
                }
                return SearchExcerpt(field: field, text: excerpt, highlights: highlights)
            }
        }
        return nil
    }
}

/// The same terms drive SQLite ranking and the excerpts on visible cards.
struct HistorySearch: Sendable {
    var kind: ClipKind?
    var day: DateInterval?
    var pinsOnly = false
    var frequent = false
    var sources: [String] = []
    var sourceBundleID: String?
    var terms: [String] = []

    init(_ query: String, now: Date = Date()) {
        let tokens = query.folding(options: .widthInsensitive, locale: nil).split(whereSeparator: \.isWhitespace).map(String.init)
        let calendar = Calendar.current
        for token in tokens {
            if token.hasPrefix("@="), token.count > 2 {
                sourceBundleID = String(token.dropFirst(2))
            } else if token.hasPrefix("@"), token.count > 1 {
                sources.append(String(token.dropFirst()))
            } else if token == "#今天" || token == "#昨天" {
                if let date = calendar.date(byAdding: .day, value: token == "#今天" ? 0 : -1, to: now) {
                    day = calendar.dateInterval(of: .day, for: date)
                }
            } else if token == "#置顶" {
                pinsOnly = true
            } else if token == "#常用" {
                frequent = true
            } else if let type = ClipKind.allCases.first(where: { token == "#" + $0.label || (day != nil && token == $0.label) }) {
                kind = type
            } else if token.hasPrefix("\\@") || token.hasPrefix("\\#") {
                terms.append(String(token.dropFirst()))
            } else {
                terms.append(token)
            }
        }
    }

    var needsRanking: Bool { !terms.isEmpty || !sources.isEmpty }

    var rankFunction: DatabaseFunction {
        DatabaseFunction("paste2_rank", argumentCount: 5, pure: true) { values in
            let source = [values[2], values[3]].compactMap(String.fromDatabaseValue)
            guard sources.allSatisfy({ term in source.contains { Self.literal(term, in: $0) != nil } }) else { return nil }
            if terms.isEmpty { return 0 }
            let content = [values[0], values[1], values[4]].compactMap(String.fromDatabaseValue)
            var rank = 0
            for term in terms {
                if let score = content.compactMap({ Self.literalRank(term, in: $0) }).min() {
                    rank += score
                } else if source.contains(where: { Self.literal(term, in: $0) != nil }) {
                    rank += 3
                } else if (content + source).contains(where: { Self.approximate(term, in: $0) != nil }) {
                    rank += 4
                } else {
                    return nil
                }
            }
            return rank
        }
    }

    private static func literalRank(_ term: String, in text: String) -> Int? {
        guard let range = literal(term, in: text) else { return nil }
        guard range.lowerBound == text.startIndex else { return 2 }
        return range.upperBound == text.endIndex ? 0 : 1
    }

    static func literal(_ term: String, in text: String) -> Range<String.Index>? {
        text.range(of: term, options: [.caseInsensitive, .widthInsensitive])
    }

    /// Keep punctuation, paths, short fragments and numeric IDs literal. For longer English
    /// words allow one missing, extra, swapped or substituted letter within a whole word.
    static func approximate(_ term: String, in text: String) -> Range<String.Index>? {
        guard !text.isEmpty, (2...32).contains(term.utf8.count),
              term.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        let needle = term.lowercased()
        if !text.utf8.allSatisfy({ $0 < 128 }), let range = Pinyin.range(of: needle, in: text) { return range }
        guard needle.utf8.count >= 5 else { return nil }
        let letters = Array(needle.utf8)
        let bytes = text.utf8
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex { !(65...90).contains($0) && !(97...122).contains($0) } ?? bytes.endIndex
            if abs(bytes.distance(from: start, to: end) - letters.count) <= 1,
               isNear(letters, bytes[start..<end].map { $0 | 32 }),
               let lower = String.Index(start, within: text), let upper = String.Index(end, within: text) {
                return lower..<upper
            }
            if end == bytes.endIndex { break }
            start = bytes.index(after: end)
        }
        return nil
    }

    private static func isNear(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        let i = zip(a, b).prefix(while: { $0 == $1 }).count
        if i == min(a.count, b.count) { return true }
        if a.count > b.count { return a[(i + 1)...] == b[i...] }
        if a.count < b.count { return a[i...] == b[(i + 1)...] }
        if a[(i + 1)...] == b[(i + 1)...] { return true }
        return i + 1 < a.count && a[i] == b[i + 1] && a[i + 1] == b[i] && a[(i + 2)...] == b[(i + 2)...]
    }
}

/// Cache only derived syllables for Han runs. A changed title, body or OCR result naturally
/// uses a different key. No extra copy of the clipboard is written to disk.
private final class Pinyin {
    static let runs = try! NSRegularExpression(pattern: #"\p{Han}{2,}"#)
    static let cache: NSCache<NSString, Pinyin> = {
        let cache = NSCache<NSString, Pinyin>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    let spelling: String
    let initials: String
    let offsets: [Int]

    init(_ text: String) {
        let latin = text.applyingTransform(.mandarinToLatin, reverse: false) ?? ""
        let words = latin.folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: \.isWhitespace)
        spelling = words.joined()
        initials = String(words.compactMap(\.first))
        offsets = words.reduce(into: [0]) { $0.append($0.last! + $1.utf8.count) }
    }

    static func range(of term: String, in text: String) -> Range<String.Index>? {
        var result: Range<String.Index>?
        runs.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            guard let match, let range = Range(match.range, in: text) else { return }
            let run = String(text[range])
            let key = run as NSString
            let index: Pinyin
            if let cached = cache.object(forKey: key) {
                index = cached
            } else {
                index = Pinyin(run)
                cache.setObject(index, forKey: key, cost: run.utf8.count * 8)
            }
            guard let positions = index.positions(for: term), positions.upperBound <= run.count else { return }
            let start = text.index(range.lowerBound, offsetBy: positions.lowerBound)
            result = start..<text.index(start, offsetBy: positions.count)
            stop.pointee = true
        }
        return result
    }

    private func positions(for term: String) -> Range<Int>? {
        if let range = spelling.range(of: term) {
            let start = spelling.utf8.distance(from: spelling.startIndex, to: range.lowerBound)
            if let lower = offsets.firstIndex(of: start), let upper = offsets.firstIndex(of: start + term.utf8.count) {
                return lower..<upper
            }
        }
        guard let range = initials.range(of: term) else { return nil }
        let start = initials.distance(from: initials.startIndex, to: range.lowerBound)
        return start..<(start + term.count)
    }
}
