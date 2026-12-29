import Foundation
import GRDB

public enum ClipEditError: LocalizedError, Equatable {
    case missing, changed, duplicate, invalidText

    public var errorDescription: String? {
        switch self {
        case .missing: return "这条记录已删除。"
        case .changed: return "这条记录的内容已变化，请重新打开编辑。"
        case .duplicate: return "历史中已有相同内容，请修改后再保存。"
        case .invalidText: return "请输入有内容且不超过 20 MB 的文本。"
        }
    }
}

/// One actor owns the database. Payloads are fetched only when needed, never by the card list.
public actor HistoryStore {
    let database: DatabaseQueue
    private static let favoritesPredicate = "isPinned = 1 OR EXISTS (SELECT 1 FROM clipBoards WHERE clipID = clips.id)"
    private static let historyPosition = "coalesce(historyOrder, julianday(lastCopied))"
    private static let historyOrdering = "historyPinOrder DESC, \(historyPosition) DESC, id"
    private static let unprotectedPredicate = """
        temporaryUntil IS NULL AND historyPinOrder IS NULL AND NOT (\(favoritesPredicate))
        AND NOT EXISTS (SELECT 1 FROM collectionSyncState
                        WHERE key = 'favorite:' || clips.fingerprint AND activeFavorite = 1)
        """

    public init(path: String = ":memory:") throws {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        database = try DatabaseQueue(path: path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "clips") { t in
                t.primaryKey("id", .text)
                t.column("fingerprint", .text).notNull().unique()
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("text", .text).notNull()
                t.column("sourceBundleID", .text).notNull()
                t.column("sourceName", .text).notNull()
                t.column("firstCopied", .datetime).notNull()
                t.column("lastCopied", .datetime).notNull().indexed()
                t.column("copyCount", .integer).notNull()
                t.column("isPinned", .boolean).notNull().defaults(to: false)
                t.column("byteCount", .integer).notNull()
            }
            try db.create(table: "payloads") { t in
                t.primaryKey("clipID", .text).references("clips", onDelete: .cascade)
                t.column("data", .blob).notNull()
                t.column("thumbnail", .blob)
            }
            try db.create(table: "boards") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("color", .text).notNull()
                t.column("position", .integer).notNull()
            }
            try db.create(table: "clipBoards") { t in
                t.column("clipID", .text).notNull().references("clips", onDelete: .cascade)
                t.column("boardID", .text).notNull().references("boards", onDelete: .cascade)
                t.primaryKey(["clipID", "boardID"])
            }
        }
        migrator.registerMigration("v2-history-pins") { db in
            try db.alter(table: "clips") { t in
                t.add(column: "historyPinOrder", .integer)
            }
            try db.execute(sql: "CREATE INDEX clips_history_order ON clips (historyPinOrder DESC, lastCopied DESC, id)")
        }
        migrator.registerMigration("v3-lan-sync") { db in
            try db.execute(sql: """
                CREATE TABLE syncIdentity (id TEXT NOT NULL);
                CREATE TABLE syncOutbox (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    groupID TEXT NOT NULL,
                    clipID TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                    copiedAt DOUBLE NOT NULL,
                    sourceBundleID TEXT NOT NULL,
                    sourceName TEXT NOT NULL,
                    UNIQUE(groupID, clipID)
                );
                CREATE INDEX syncOutboxGroupSequence ON syncOutbox(groupID, sequence);
                CREATE TABLE syncCursors (
                    groupID TEXT NOT NULL, deviceID TEXT NOT NULL, sequence INTEGER NOT NULL,
                    PRIMARY KEY(groupID, deviceID)
                );
                """)
            try db.execute(sql: "INSERT INTO syncIdentity (id) VALUES (?)", arguments: [UUID().uuidString.lowercased()])
        }
        migrator.registerMigration("v4-shared-sync-receipts") { db in
            try db.execute(sql: """
                CREATE TABLE syncReceipts (
                    deviceID TEXT NOT NULL, fingerprint TEXT NOT NULL, copiedAt DOUBLE NOT NULL,
                    PRIMARY KEY(deviceID, fingerprint, copiedAt)
                );
                """)
        }
        migrator.registerMigration("v5-image-text") { db in
            try db.create(table: "imageText") { table in
                table.primaryKey("clipID", .text).references("clips", onDelete: .cascade)
                table.column("text", .text).notNull()
            }
        }
        migrator.registerMigration("v6-lan-collections") { db in
            try db.execute(sql: """
                CREATE TABLE collectionSyncState (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    key TEXT NOT NULL UNIQUE,
                    revision INTEGER NOT NULL,
                    deviceID TEXT NOT NULL,
                    value BLOB NOT NULL,
                    sourceBundleID TEXT NOT NULL,
                    activeFavorite BOOLEAN NOT NULL
                );
                CREATE INDEX collectionSyncRevision ON collectionSyncState(revision);
                CREATE TABLE syncClipOrigins (
                    clipID TEXT PRIMARY KEY NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                    deviceID TEXT NOT NULL,
                    copiedAt DOUBLE NOT NULL
                );
                """)
            // Existing favorites, including empty boards, participate on the first LAN connection.
            for board in try Pinboard.fetchAll(db) {
                try Self.recordCollection(.board(id: board.id, board: board), db: db)
            }
            for clip in try Clip.fetchAll(db, sql: "SELECT * FROM clips WHERE \(Self.favoritesPredicate)") {
                try Self.recordFavorite(clip.id, db: db)
            }
        }
        migrator.registerMigration("v7-history-order") { db in
            try db.alter(table: "clips") { t in
                t.add(column: "historyOrder", .double)
            }
            try db.execute(sql: "DROP INDEX clips_history_order")
            try db.execute(sql: "CREATE INDEX clips_history_order ON clips (\(Self.historyOrdering))")
        }
        migrator.registerMigration("v8-temporary-shelf") { db in
            try db.execute(sql: "ALTER TABLE clips ADD COLUMN temporaryUntil DATETIME")
            try db.execute(sql: "CREATE INDEX clips_temporaryUntil ON clips(temporaryUntil) WHERE temporaryUntil IS NOT NULL")
        }
        migrator.registerMigration("v9-history-search") { db in
            try db.execute(sql: "CREATE INDEX clips_chronological ON clips(lastCopied DESC, id DESC)")
            try db.execute(sql: "CREATE INDEX clips_frequent ON clips(copyCount DESC) WHERE copyCount >= 2")
            try db.execute(sql: "CREATE INDEX clips_by_kind ON clips(kind, lastCopied DESC)")
            try db.execute(sql: "CREATE INDEX clips_by_source ON clips(sourceBundleID, lastCopied DESC)")
        }
        try migrator.migrate(database)
    }

    @discardableResult
    public func capture(_ draft: CaptureDraft, policy: RetentionPolicy = .init(), syncGroupID: String? = nil,
                        additionalSyncGroupIDs: [String] = []) throws -> String {
        try database.write { db in
            let id = try Self.capture(draft, db: db)
            let groups = Set(additionalSyncGroupIDs + (syncGroupID.map { [$0] } ?? []))
            for syncGroupID in groups.sorted() where LANSyncRecord.canTransfer(draft.payload) {
                // Keep only the latest copy of each content item; the sequence still advances on a repeated copy.
                try db.execute(sql: "DELETE FROM syncOutbox WHERE groupID = ? AND clipID = ?", arguments: [syncGroupID, id])
                try db.execute(sql: """
                    INSERT INTO syncOutbox (groupID, clipID, copiedAt, sourceBundleID, sourceName) VALUES (?, ?, ?, ?, ?)
                    """, arguments: [syncGroupID, id, draft.date.timeIntervalSince1970, draft.sourceBundleID, draft.sourceName])
            }
            try Self.prune(db, policy: policy, now: draft.date)
            return id
        }
    }

    static func capture(_ draft: CaptureDraft, db: Database, keepNewer: Bool = false,
                        originDeviceID: String? = nil, countCopy: Bool = true) throws -> String {
        let fingerprint = draft.payload.fingerprint
        let id: String
        var updatesOrigin = true
        if var existing = try Clip.filter(Column("fingerprint") == fingerprint).fetchOne(db) {
            let copiedAt = try Double.fetchOne(db, sql: "SELECT copiedAt FROM syncClipOrigins WHERE clipID = ?", arguments: [existing.id])
            updatesOrigin = !keepNewer || draft.date.timeIntervalSince1970 >= (copiedAt ?? existing.lastCopied.timeIntervalSince1970)
            if updatesOrigin {
                existing.lastCopied = draft.date
                existing.sourceBundleID = draft.sourceBundleID
                existing.sourceName = draft.sourceName
                if countCopy { existing.historyOrder = nil }
            }
            if countCopy { existing.copyCount += 1 }
            try existing.update(db)
            id = existing.id
        } else {
            id = UUID().uuidString
            let clip = Clip(id: id, fingerprint: fingerprint, kind: draft.kind, title: draft.title,
                            text: draft.text, sourceBundleID: draft.sourceBundleID, sourceName: draft.sourceName,
                            firstCopied: draft.date, lastCopied: draft.date, copyCount: 1,
                            isPinned: false, byteCount: draft.payload.byteCount)
            try clip.insert(db)
            try savePayload(draft, for: id, db: db)
        }
        if updatesOrigin {
            let deviceID = try originDeviceID ?? String.fetchOne(db, sql: "SELECT id FROM syncIdentity")!
            try db.execute(sql: "INSERT OR REPLACE INTO syncClipOrigins (clipID, deviceID, copiedAt) VALUES (?, ?, ?)",
                           arguments: [id, deviceID, draft.date.timeIntervalSince1970])
        }
        return id
    }

    private static func savePayload(_ draft: CaptureDraft, for id: String, db: Database) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try db.execute(sql: "INSERT OR REPLACE INTO payloads (clipID, data, thumbnail) VALUES (?, ?, ?)",
                       arguments: [id, try encoder.encode(draft.payload), draft.thumbnail])
    }

    /// Only the content changes. Re-read current metadata so edits can coexist with a rename or move.
    @discardableResult
    public func replaceContent(of original: Clip, with draft: CaptureDraft, originalTitle: String) throws -> Clip {
        try database.write { db in
            guard var clip = try Clip.fetchOne(db, key: original.id) else { throw ClipEditError.missing }
            guard clip.fingerprint == original.fingerprint else { throw ClipEditError.changed }
            let fingerprint = draft.payload.fingerprint
            guard clip.fingerprint != fingerprint else { return clip }
            guard try Clip.filter(Column("fingerprint") == fingerprint).fetchCount(db) == 0 else {
                throw ClipEditError.duplicate
            }

            try Self.recordFavorite(clip.id, db: db, clearing: true)
            // Pending copy events refer to the previous payload through this id.
            try db.execute(sql: "DELETE FROM syncOutbox WHERE clipID = ?", arguments: [clip.id])
            try db.execute(sql: "DELETE FROM syncClipOrigins WHERE clipID = ?", arguments: [clip.id])
            try db.execute(sql: "DELETE FROM imageText WHERE clipID = ?", arguments: [clip.id])
            if clip.title == originalTitle { clip.title = draft.title }
            clip.kind = draft.kind
            clip.text = draft.text
            clip.fingerprint = fingerprint
            clip.byteCount = draft.payload.byteCount
            try clip.update(db)
            try Self.savePayload(draft, for: clip.id, db: db)
            try Self.recordFavorite(clip.id, db: db)
            return clip
        }
    }

    public func syncDeviceID() throws -> String {
        try database.read { db in try String.fetchOne(db, sql: "SELECT id FROM syncIdentity")! }
    }

    public func syncCursor(groupID: String, deviceID: String) throws -> Int64 {
        try database.read { db in
            try Int64.fetchOne(db, sql: "SELECT sequence FROM syncCursors WHERE groupID = ? AND deviceID = ?",
                              arguments: [groupID, deviceID]) ?? 0
        }
    }

    public func syncBatch(groupID: String, after: Int64, deviceName: String,
                          excludedApps: Set<String> = [], collectionsAfter: Int64? = nil) throws -> LANSyncBatch {
        try database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT sequence, clipID, copiedAt, sourceBundleID, sourceName FROM syncOutbox
                WHERE groupID = ? AND sequence > ? ORDER BY sequence LIMIT 101
                """, arguments: [groupID, after])
            var records: [LANSyncRecord] = []
            var bytes = 0
            var cursor = after
            for row in rows.prefix(100) {
                let sequence: Int64 = row["sequence"]
                let sourceID: String = row["sourceBundleID"]
                if !excludedApps.contains(sourceID),
                   let data = try Data.fetchOne(db, sql: "SELECT data FROM payloads WHERE clipID = ?", arguments: [row["clipID"] as String]) {
                    let payload = try PropertyListDecoder().decode(ClipPayload.self, from: data)
                    if !records.isEmpty && bytes + payload.byteCount > ClipboardReader.maximumBytes { break }
                    records.append(LANSyncRecord(sequence: sequence, payload: payload,
                                                 date: Date(timeIntervalSince1970: row["copiedAt"] as Double),
                                                 sourceBundleID: sourceID, sourceName: row["sourceName"]))
                    bytes += payload.byteCount
                }
                cursor = sequence
            }
            let deviceID = try String.fetchOne(db, sql: "SELECT id FROM syncIdentity")!
            var batch = LANSyncBatch(deviceID: deviceID, deviceName: String(deviceName.prefix(100)), records: records,
                                     cursor: cursor, hasMore: rows.last.map { ($0["sequence"] as Int64) > cursor } ?? false)
            if let collectionsAfter {
                batch.collections = try Self.collectionBatch(db, after: collectionsAfter,
                                                            byteBudget: ClipboardReader.maximumBytes - bytes,
                                                            excludedApps: excludedApps)
            }
            return batch
        }
    }

    /// Receipt advancement and history inserts commit together; retries and restarts cannot duplicate a batch.
    /// Imported records never enter the outbox, so two or more peers cannot echo them around the network.
    public func importSyncBatch(_ batch: LANSyncBatch, drafts: [CaptureDraft], groupID: String,
                                after: Int64, policy: RetentionPolicy, collectionsAfter: Int64? = nil,
                                collectionDrafts: [CaptureDraft] = [], excludedApps: Set<String> = []) throws -> Bool {
        try database.write { db in
            let current = try Int64.fetchOne(db, sql: "SELECT sequence FROM syncCursors WHERE groupID = ? AND deviceID = ?",
                                            arguments: [groupID, batch.deviceID]) ?? 0
            guard current == after, batch.cursor >= after else { return false }
            if let collections = batch.collections, let collectionsAfter {
                let currentCollections = try Self.collectionCursor(db, groupID: groupID, deviceID: batch.deviceID)
                guard currentCollections == collectionsAfter, collections.cursor >= collectionsAfter else { return false }
            }
            for draft in drafts {
                // LAN and iCloud can deliver the same copy with different outbox sequences.
                // Keep receipts independent of clips, so a late second transport cannot resurrect a deletion.
                let identity: StatementArguments = [batch.deviceID, draft.payload.fingerprint, draft.date.timeIntervalSince1970]
                let seen = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM syncReceipts WHERE deviceID = ? AND fingerprint = ? AND copiedAt = ?)", arguments: identity) ?? false
                if !seen {
                    try db.execute(sql: "INSERT INTO syncReceipts (deviceID, fingerprint, copiedAt) VALUES (?, ?, ?)", arguments: identity)
                    _ = try Self.capture(draft, db: db, keepNewer: true, originDeviceID: batch.deviceID)
                }
            }
            if let collections = batch.collections, collectionsAfter != nil {
                try Self.importCollections(collections, drafts: collectionDrafts, db: db, excludedApps: excludedApps)
                try db.execute(sql: "INSERT OR REPLACE INTO syncCursors (groupID, deviceID, sequence) VALUES (?, ?, ?)",
                               arguments: [Self.collectionGroup(groupID), batch.deviceID, collections.cursor])
            }
            try db.execute(sql: "INSERT OR REPLACE INTO syncCursors (groupID, deviceID, sequence) VALUES (?, ?, ?)",
                           arguments: [groupID, batch.deviceID, batch.cursor])
            try Self.prune(db, policy: policy, now: Date())
            return true
        }
    }

    @discardableResult
    public func setTemporary(_ id: String, enabled: Bool, now: Date = Date()) throws -> Bool {
        try database.write { db in
            if enabled {
                // 重复拖入、复制或粘贴都不延长本轮期限。
                try db.execute(sql: "UPDATE clips SET temporaryUntil = ? WHERE id = ? AND (temporaryUntil IS NULL OR temporaryUntil <= ?)",
                               arguments: [now.addingTimeInterval(86_400), id, now])
            } else {
                try db.execute(sql: "UPDATE clips SET temporaryUntil = NULL WHERE id = ? AND temporaryUntil IS NOT NULL", arguments: [id])
            }
            return db.changesCount == 1
        }
    }

    /// 只有原期限仍匹配才修改，避免旧提示撤销后来重新加入的记录。
    @discardableResult
    public func changeTemporaryDeadline(_ id: String, matching deadline: Date, renew: Bool, now: Date = Date()) throws -> Bool {
        try database.write { db in
            let next: Date? = renew ? now.addingTimeInterval(86_400) : nil
            try db.execute(sql: "UPDATE clips SET temporaryUntil = ? WHERE id = ? AND temporaryUntil = ? AND temporaryUntil > ?",
                           arguments: [next, id, deadline, now])
            return db.changesCount == 1
        }
    }

    public func clips(filter: HistoryFilter = .init(), limit: Int = 5000, now: Date = Date()) throws -> [Clip] {
        try shelfClips(filter: filter, keepingHistoryPins: false, limit: limit, now: now).clips
    }

    /// Only the history shelf keeps nonmatching pins. Read both lists in one snapshot so a
    /// concurrent pin change cannot duplicate a result or change which card Return will use.
    public func shelfClips(filter: HistoryFilter, keepingHistoryPins: Bool, limit: Int = 5000,
                           now: Date = Date()) throws -> (clips: [Clip], matchingPinIDs: Set<String>?) {
        let limit = max(1, limit)
        return try database.read { db in
            let search = HistorySearch(filter.query, now: now)
            var matches: [Clip] = []
            try Self.forEachClip(in: db, filter: filter, search: search, limit: limit, now: now) { matches.append($0) }
            guard keepingHistoryPins, !filter.pinnedOnly, filter.boardID == nil, !filter.temporaryOnly,
                  filter.query.contains(where: { !$0.isWhitespace }) else { return (matches, nil) }

            var request = Clip.filter(Column("historyPinOrder") != nil)
            if let kind = filter.kind ?? search.kind { request = request.filter(Column("kind") == kind.rawValue) }
            let pins = try request.order(sql: Self.historyOrdering).limit(limit).fetchAll(db)
            let matchingPins = matches.prefix(while: \.isHistoryPinned)
            let ordinary = matches.dropFirst(matchingPins.count).prefix(limit - pins.count)
            return (pins + ordinary, Set(matchingPins.map(\.id)))
        }
    }

    /// Scope the ranking function (and its search text) to this read, including streamed exports.
    static func forEachClip(in db: Database, filter: HistoryFilter, search: HistorySearch,
                            limit: Int? = nil, now: Date, visit: (Clip) throws -> Void) throws {
        let query = clipsQuery(filter: filter, search: search, limit: limit, now: now)
        let function = search.needsRanking ? search.rankFunction : nil
        if let function { db.add(function: function) }
        defer { if let function { db.remove(function: function) } }
        let cursor = try Clip.fetchCursor(db, sql: query.sql, arguments: query.arguments)
        while let clip = try cursor.next() { try visit(clip) }
    }

    private static func clipsQuery(filter: HistoryFilter, search: HistorySearch, limit: Int?, now: Date) -> (sql: String, arguments: StatementArguments) {
        let history = !filter.temporaryOnly && !filter.pinnedOnly && filter.boardID == nil
        if let id = filter.aroundID, history, filter.kind == nil, filter.query.isEmpty {
            // The anchor and both indexed ranges share one snapshot, even across equal timestamps.
            return ("""
                WITH anchor AS (SELECT lastCopied, id FROM clips WHERE id = ?),
                newer AS (SELECT id FROM clips WHERE (lastCopied, id) > (SELECT * FROM anchor)
                          ORDER BY lastCopied, id LIMIT 4),
                older AS (SELECT id FROM clips WHERE (lastCopied, id) < (SELECT * FROM anchor)
                          ORDER BY lastCopied DESC, id DESC LIMIT 4)
                SELECT clips.* FROM clips WHERE id IN
                    (SELECT id FROM newer UNION ALL SELECT id FROM anchor UNION ALL SELECT id FROM older)
                ORDER BY lastCopied DESC, id DESC LIMIT ?
                """, [id, limit ?? 9])
        }
        var sql = " FROM clips WHERE 1=1"
        var arguments = StatementArguments()
        if let kind = filter.kind { sql += " AND kind = ?"; arguments += [kind.rawValue] }
        if filter.temporaryOnly { sql += " AND temporaryUntil > ?"; arguments += [now] }
        if filter.pinnedOnly { sql += " AND (\(Self.favoritesPredicate))" }
        if let boardID = filter.boardID {
            sql += " AND EXISTS (SELECT 1 FROM clipBoards WHERE clipID = clips.id AND boardID = ?)"
            arguments += [boardID]
        }
        if let kind = search.kind { sql += " AND kind = ?"; arguments += [kind.rawValue] }
        if let source = search.sourceBundleID { sql += " AND sourceBundleID = ?"; arguments += [source] }
        if let day = search.day {
            sql += " AND lastCopied >= ? AND lastCopied < ?"
            arguments += [day.start, day.end]
        }
        if search.pinsOnly { sql += " AND historyPinOrder IS NOT NULL" }
        if search.frequent { sql += " AND copyCount >= 2" }
        if search.needsRanking {
            // Compute each score once, after indexed filters, without materializing full clip bodies.
            sql = """
                WITH ranked AS MATERIALIZED (
                    SELECT id AS clipID, paste2_rank(title, text, sourceName, sourceBundleID,
                        (SELECT text FROM imageText WHERE clipID = clips.id)) AS relevance \(sql)
                )
                SELECT clips.* FROM ranked JOIN clips ON clips.id = ranked.clipID WHERE relevance IS NOT NULL
                """
        } else {
            sql = "SELECT clips.*" + sql
        }
        var ordering: [String] = []
        if history { ordering.append("historyPinOrder DESC") }
        if search.needsRanking { ordering.append("relevance") }
        if search.frequent { ordering.append("copyCount DESC") }
        if history { ordering.append("\(historyPosition) DESC") }
        else { ordering.append(filter.temporaryOnly ? "temporaryUntil DESC" : "lastCopied DESC") }
        sql += " ORDER BY " + ordering.joined(separator: ", ") + ", id"
        if let limit { sql += " LIMIT ?"; arguments += [limit] }
        return (sql, arguments)
    }

    public func clip(for id: String) throws -> Clip? {
        try database.read { db in try Clip.fetchOne(db, key: id) }
    }

    public func payload(for id: String) throws -> ClipPayload? {
        try database.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT data FROM payloads WHERE clipID = ?", arguments: [id]) else { return nil }
            return try PropertyListDecoder().decode(ClipPayload.self, from: data)
        }
    }

    /// 在同一数据库快照验证期限并按选择顺序读取原始正文，不使用截断的卡片预览。
    public func mergedTemporaryText(ids: [String], now: Date = Date()) throws -> String? {
        guard ids.count >= 2, Set(ids).count == ids.count else { return nil }
        return try database.read { db in
            var parts: [String] = [], bytes = ids.count - 1
            for id in ids {
                guard let data = try Data.fetchOne(db, sql: "SELECT data FROM payloads JOIN clips ON clips.id = payloads.clipID WHERE clips.id = ? AND temporaryUntil > ? AND kind NOT IN ('file','image')", arguments: [id, now]) else { return nil }
                let text = ClipboardReader.plainText(try PropertyListDecoder().decode(ClipPayload.self, from: data))
                bytes += text.utf8.count
                guard !text.isEmpty, bytes <= ClipboardReader.maximumBytes else { return nil }
                parts.append(text)
            }
            return parts.joined(separator: "\n")
        }
    }

    public func thumbnail(for id: String, matching fingerprint: String? = nil) throws -> Data? {
        try database.read { db in
            try Data.fetchOne(db, sql: """
                SELECT thumbnail FROM payloads JOIN clips ON clips.id = payloads.clipID
                WHERE clipID = ? AND (? IS NULL OR fingerprint = ?)
                """, arguments: [id, fingerprint, fingerprint])
        }
    }

    public func recognizedText(for id: String) throws -> String? {
        try database.read { try String.fetchOne($0, sql: "SELECT text FROM imageText WHERE clipID = ?", arguments: [id]) }
    }

    /// Recognition is a derived, local index; it never replaces or syncs the original image payload.
    @discardableResult
    public func saveRecognizedText(_ text: String, for id: String, matching fingerprint: String? = nil) throws -> Bool {
        try database.write { db in
            guard let stored = try String.fetchOne(db, sql: "SELECT fingerprint FROM clips WHERE id = ? AND kind = 'image'", arguments: [id]),
                  fingerprint == nil || fingerprint == stored else { return false }
            try db.execute(sql: "INSERT OR REPLACE INTO imageText (clipID, text) VALUES (?, ?)", arguments: [id, text])
            return true
        }
    }

    public func setPinned(_ id: String, pinned: Bool) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE clips SET isPinned = ? WHERE id = ?", arguments: [pinned, id])
            try Self.recordFavorite(id, db: db)
        }
    }

    public func setHistoryPinned(_ id: String, pinned: Bool) throws {
        try database.write { db in
            if pinned {
                // A transaction-local sequence keeps pin order stable across copies, restarts and clock changes.
                try db.execute(sql: """
                    UPDATE clips
                    SET historyPinOrder = (SELECT coalesce(max(historyPinOrder), 0) + 1 FROM clips)
                    WHERE id = ? AND historyPinOrder IS NULL
                    """, arguments: [id])
            } else {
                try db.execute(sql: "UPDATE clips SET historyPinOrder = NULL, historyOrder = NULL WHERE id = ?", arguments: [id])
            }
        }
    }

    /// Move relative to a real record, including when the UI shows only a filtered/limited subset.
    /// Preserve pin membership, copy timestamps, favorites and the relative order of every other record.
    @discardableResult
    public func moveHistoryClip(_ id: String, relativeTo targetID: String, after: Bool) throws -> Bool {
        guard id != targetID else { return false }
        return try database.write { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, historyPinOrder, \(Self.historyPosition) AS position
                FROM clips ORDER BY \(Self.historyOrdering)
                """)
            guard let source = rows.first(where: { $0["id"] as String == id }),
                  let target = rows.first(where: { $0["id"] as String == targetID }) else { return false }
            let pinned = (source["historyPinOrder"] as Int64?) != nil
            guard pinned == ((target["historyPinOrder"] as Int64?) != nil) else { return false }
            let group = rows.filter { (($0["historyPinOrder"] as Int64?) != nil) == pinned }
            let originalIDs = group.map { $0["id"] as String }
            var ids = originalIDs.filter { $0 != id }
            guard let targetIndex = ids.firstIndex(of: targetID) else { return false }
            ids.insert(id, at: targetIndex + (after ? 1 : 0))
            guard ids != originalIDs else { return false }

            // Reuse the existing position slots, so new copies still appear first. Equal timestamps
            // get distinct adjacent floating-point values; repeated moves cannot exhaust a midpoint.
            var previous = Double.infinity
            for (index, clipID) in ids.enumerated() {
                if pinned {
                    let position: Int64 = group[index]["historyPinOrder"]
                    try db.execute(sql: "UPDATE clips SET historyPinOrder = ? WHERE id = ? AND historyPinOrder IS NOT ?",
                                   arguments: [position, clipID, position])
                } else {
                    let position = min(group[index]["position"] as Double, previous.nextDown)
                    try db.execute(sql: "UPDATE clips SET historyOrder = ? WHERE id = ? AND historyOrder IS NOT ?",
                                   arguments: [position, clipID, position])
                    previous = position
                }
            }
            return true
        }
    }

    public func rename(_ id: String, title: String) throws {
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !title.isEmpty else { return }
        try database.write { db in
            try db.execute(sql: "UPDATE clips SET title = ? WHERE id = ?", arguments: [title, id])
            try Self.recordFavorite(id, db: db)
        }
    }

    public func delete(_ id: String) throws {
        try database.write { db in
            try Self.recordFavorite(id, db: db, clearing: true)
            _ = try Clip.deleteOne(db, key: id)
        }
    }

    public func clearUnpinned() throws {
        try database.write { db in
            try Self.expireTemporary(in: db, now: Date())
            try db.execute(sql: "DELETE FROM clips WHERE \(Self.unprotectedPredicate)")
        }
        try database.vacuum()
    }

    public func boards() throws -> [Pinboard] {
        try database.read { db in try Pinboard.order(Column("position"), Column("id")).fetchAll(db) }
    }

    public func saveBoard(_ board: Pinboard) throws {
        var board = board
        board.name = String(board.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !board.name.isEmpty else { return }
        let savedBoard = board
        try database.write { db in
            try savedBoard.save(db)
            try Self.recordCollection(.board(id: savedBoard.id, board: savedBoard), db: db)
        }
    }

    public func deleteBoard(_ id: String) throws {
        // Deleting an organizational board never deletes the user's content.
        try database.write { db in
            guard try Pinboard.fetchOne(db, key: id) != nil else { return }
            let members = try String.fetchAll(db, sql: "SELECT clipID FROM clipBoards WHERE boardID = ?", arguments: [id])
            _ = try Pinboard.deleteOne(db, key: id)
            try Self.recordCollection(.board(id: id, board: nil), db: db)
            for clipID in members { try Self.recordFavorite(clipID, db: db) }
        }
    }

    public func assign(_ clipID: String, to boardID: String) throws {
        try database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO clipBoards (clipID, boardID) VALUES (?, ?)", arguments: [clipID, boardID])
            try Self.recordFavorite(clipID, db: db)
        }
    }

    public func remove(_ clipID: String, from boardID: String) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM clipBoards WHERE clipID = ? AND boardID = ?", arguments: [clipID, boardID])
            try Self.recordFavorite(clipID, db: db)
        }
    }

    /// Returns whether expiry or retention changed any rows.
    @discardableResult
    public func prune(policy: RetentionPolicy, now: Date = Date()) throws -> Bool {
        try database.write { db in
            let previousChanges = db.totalChangesCount
            try Self.prune(db, policy: policy, now: now)
            return db.totalChangesCount != previousChanges
        }
    }

    public func stats() throws -> StoreStats {
        try database.read { db in
            let count = try Clip.fetchCount(db)
            let pinned = try Int.fetchOne(db, sql: "SELECT count(*) FROM clips WHERE \(Self.favoritesPredicate)") ?? 0
            let bytes = try Int.fetchOne(db, sql: "SELECT sum(byteCount) FROM clips") ?? 0
            return StoreStats(count: count, pinnedCount: pinned, bytes: bytes)
        }
    }

    private static func expireTemporary(in db: Database, now: Date) throws {
        // 到期仅撤销临时区成员资格，再由已有历史策略决定是否删除原记录。
        try db.execute(sql: "UPDATE clips SET temporaryUntil = NULL WHERE temporaryUntil <= ?", arguments: [now])
    }

    private static func prune(_ db: Database, policy: RetentionPolicy, now: Date) throws {
        try Self.expireTemporary(in: db, now: now)
        let unprotected = Self.unprotectedPredicate
        if policy.maxDays > 0 {
            try db.execute(sql: "DELETE FROM clips WHERE \(unprotected) AND lastCopied < ?",
                           arguments: [now.addingTimeInterval(-Double(policy.maxDays) * 86400)])
        }
        try db.execute(sql: "DELETE FROM clips WHERE id IN (SELECT id FROM clips WHERE \(unprotected) ORDER BY lastCopied DESC, id LIMIT -1 OFFSET ?)",
                       arguments: [max(1, policy.maxItems)])
        var total = try Int.fetchOne(db, sql: "SELECT coalesce(sum(byteCount), 0) FROM clips") ?? 0
        if total > policy.maxBytes {
            let candidates = try Row.fetchAll(db, sql: "SELECT id, byteCount FROM clips WHERE \(unprotected) ORDER BY lastCopied ASC, id")
            for row in candidates where total > policy.maxBytes {
                let id: String = row["id"]
                let size: Int = row["byteCount"]
                try db.execute(sql: "DELETE FROM clips WHERE id = ?", arguments: [id])
                total -= size
            }
        }
    }
}
