import Foundation
import Testing
@testable import Paste2Core

@Suite("History search")
struct HistorySearchTests {
    private func draft(_ text: String, title: String, source: String = "Editor",
                       kind: ClipKind = .text, date: Date) -> CaptureDraft {
        CaptureDraft(payload: .init(entries: [.init(["public.utf8-plain-text": Data(text.utf8)])]),
                     kind: kind, text: text, title: title,
                     sourceBundleID: "com.example.tests", sourceName: source, date: date)
    }

    private func ids(_ store: HistoryStore, _ query: String, _ now: Date, limit: Int = 5000) async throws -> [String] {
        try await store.clips(filter: .init(query: query), limit: limit, now: now).map(\.id)
    }

    // 标题都不含 mysql。越新的记录档位越低，用来证明 limit 发生在排序之后。
    @Test func mysqlRanksExactPrefixContainsThenSource() async throws {
        let store = try HistoryStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let exact = try await store.capture(draft("mysql", title: "标题精确", date: now))
        let prefix = try await store.capture(draft("mysql开头", title: "标题前缀", date: now.addingTimeInterval(1)))
        let contains = try await store.capture(draft("安装mysql服务", title: "标题包含", date: now.addingTimeInterval(2)))
        let source = try await store.capture(draft("无关正文", title: "标题来源", source: "mysql", date: now.addingTimeInterval(3)))
        #expect(try await ids(store, "mysql", now) == [exact, prefix, contains, source])
        #expect(try await ids(store, "mysql", now, limit: 2) == [exact, prefix])
    }

    @Test func serverMatchesInitialsSpellingWidthAndCase() async throws {
        let store = try HistoryStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let server = try await store.capture(draft("服务器", title: "主机", date: now))
        _ = try await store.capture(draft("数据库", title: "其他", date: now.addingTimeInterval(1)))
        let queries = ["fwq", "fuwuqi", "FwQ", "\u{FF46}\u{FF57}\u{FF51}", "\u{FF26}\u{FF35}\u{FF37}\u{FF35}\u{FF31}\u{FF29}"]
        for query in queries {
            #expect(try await ids(store, query, now) == [server])
        }
    }

    @Test func tagsSelectSourceKindPinFrequencyAndCalendarDays() async throws {
        let store = try HistoryStore()
        let calendar = Calendar.current
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = calendar.startOfDay(for: now)
        let yesterday = start.addingTimeInterval(-60)
        let older = try #require(calendar.date(byAdding: .day, value: -3, to: start))
        let wechat = try await store.capture(draft("一条地址", title: "来源甲", source: "微信", date: older))
        _ = try await store.capture(draft("微信", title: "来源乙", source: "备忘录", date: older))
        let code = try await store.capture(draft("mysql语句", title: "代码甲", kind: .code, date: older))
        _ = try await store.capture(draft("select 1", title: "代码乙", kind: .code, date: older))
        _ = try await store.capture(draft("mysql笔记", title: "文本甲", date: older))
        let pinned = try await store.capture(draft("保持可见", title: "置顶甲", date: older))
        try await store.setHistoryPinned(pinned, pinned: true)
        let favorite = try await store.capture(draft("置顶", title: "收藏甲", date: older))
        try await store.setPinned(favorite, pinned: true)
        let repeated = draft("重复正文", title: "常用甲", date: older)
        let common = try await store.capture(repeated)
        try await store.capture(repeated)
        _ = try await store.capture(draft("常用", title: "常用乙", date: older))
        let today = try await store.capture(draft("当日记录", title: "日期甲", date: now))
        _ = try await store.capture(draft("今天", title: "日期诱饵", date: older))
        let prior = try await store.capture(draft("前一日", title: "日期乙", date: yesterday))
        _ = try await store.capture(draft("昨天", title: "日期丙", date: older))
        #expect(try await ids(store, "@微信 地址", now) == [wechat])
        #expect(try await ids(store, "@微信 mysql", now).isEmpty)
        #expect(try await ids(store, "#代码 mysql", now) == [code])
        #expect(try await ids(store, "#置顶", now) == [pinned])
        #expect(try await ids(store, "#常用", now) == [common])
        #expect(try await ids(store, "#今天", now) == [today])
        #expect(try await ids(store, "#昨天", now) == [prior])
    }

    @Test func unknownTagIsLiteralText() async throws {
        let store = try HistoryStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hit = try await store.capture(draft("色板 #6476F3", title: "字面", date: now))
        _ = try await store.capture(draft("6476F3", title: "无井号", date: now.addingTimeInterval(1)))
        _ = try await store.capture(draft("纯文本", title: "色块", kind: .color, date: now.addingTimeInterval(2)))
        #expect(try await ids(store, "#6476F3", now) == [hit])
    }

    @Test func currentAppUsesExactIdentityAndEscapedOperatorsRemainLiteral() async throws {
        let store = try HistoryStore()
        let now = Date()
        var other = draft("unrelated", title: "应用", date: now)
        other.sourceBundleID = "com.example.tests.beta"
        try await store.capture(other)
        let id = try await store.capture(draft("@微信 #今天", title: "来源", date: now))
        #expect(try await ids(store, "@=com.example.tests", now) == [id])
        #expect(try await ids(store, "\\@微信 \\#今天", now) == [id])
    }

    @Test func timelineUsesCopyTimeAcrossPinsAndTies() async throws {
        let store = try HistoryStore()
        let now = Date()
        var items: [String] = []
        for n in 0..<13 {
            let date = now.addingTimeInterval(Double(n / 2))
            let id = try await store.capture(draft("clip \(n)", title: "Item", date: date))
            items.append(id)
        }
        try await store.setHistoryPinned(items[0], pinned: true)
        let ordered = try await store.clips().sorted {
            $0.lastCopied == $1.lastCopied ? $0.id > $1.id : $0.lastCopied > $1.lastCopied
        }.map(\.id)
        var filter = HistoryFilter()
        filter.aroundID = ordered[6]
        #expect(try await store.clips(filter: filter).map(\.id) == Array(ordered[2...10]))
        filter.aroundID = ordered[0]
        #expect(try await store.clips(filter: filter).map(\.id) == Array(ordered.prefix(5)))
        try await store.delete(ordered[0])
        #expect(try await store.clips(filter: filter).isEmpty)
    }

    @Test func highlightsLateMatchesTyposAndUpdatedImageText() async throws {
        let store = try HistoryStore()
        let now = Date()
        let body = String(repeating: "abc\n", count: 2500) + "🙂 服务器 MySQL mysql"
        let id = try await store.capture(draft(body, title: "长文本", date: now))
        let clip = try #require(try await store.clip(for: id))
        for term in ["myqsl", "mysqll", "mysxl", "ＦＷＱ", "mysql"] {
            #expect(try await ids(store, term, now) == [id])
            let excerpt = try #require(try await store.searchExcerpt(for: clip, query: term))
            #expect(excerpt.text.count < 180 && excerpt.text.contains("服务器"))
            #expect(!excerpt.highlights.isEmpty)
            if term == "mysql" { #expect(excerpt.highlights.count == 2) }
        }
        let imageID = try await store.capture(draft("image", title: "截图", kind: .image, date: now))
        let image = try #require(try await store.clip(for: imageID))
        try await store.saveRecognizedText("付款凭证", for: imageID)
        #expect(try await ids(store, "#图片 fkpz", now) == [imageID])
        let preview = try #require(try await store.searchExcerpt(for: image, query: "#图片 fkpz"))
        #expect(preview.field == .imageText && preview.text == "付款凭证")
        try await store.saveRecognizedText("收据", for: imageID)
        #expect(try await ids(store, "#图片 fkpz", now).isEmpty)
        #expect(try await store.clip(for: id)?.text == body)
    }
}
