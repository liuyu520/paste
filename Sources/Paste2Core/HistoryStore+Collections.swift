import Foundation
import GRDB

extension HistoryStore {
    static func collectionGroup(_ groupID: String) -> String { "lan-collections:\(groupID)" }

    static func collectionCursor(_ db: Database, groupID: String, deviceID: String) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT sequence FROM syncCursors WHERE groupID = ? AND deviceID = ?",
                          arguments: [collectionGroup(groupID), deviceID]) ?? 0
    }

    public func collectionSyncCursor(groupID: String, deviceID: String) throws -> Int64 {
        try database.read { try Self.collectionCursor($0, groupID: groupID, deviceID: deviceID) }
    }

    /// Journal metadata in the same transaction as the existing favorite/board actions.
    /// One latest value per identity bounds the journal; removals survive content deletion.
    static func recordCollection(_ value: LANSyncCollectionValue, db: Database, sourceBundleID: String = "") throws {
        if let data = try Data.fetchOne(db, sql: "SELECT value FROM collectionSyncState WHERE key = ?", arguments: [value.key]),
           try PropertyListDecoder().decode(LANSyncCollectionValue.self, from: data) == value { return }
        let previous = try Int64.fetchOne(db, sql: "SELECT coalesce(max(revision), 0) FROM collectionSyncState") ?? 0
        let revision = max(previous + 1, Int64(Date().timeIntervalSince1970 * 1_000_000))
        let deviceID = try String.fetchOne(db, sql: "SELECT id FROM syncIdentity")!
        try saveCollection(LANSyncCollectionRecord(sequence: 0, revision: revision, deviceID: deviceID,
                                                   value: value), db: db, sourceBundleID: sourceBundleID)
    }

    static func recordFavorite(_ clipID: String, db: Database, clearing: Bool = false) throws {
        guard let clip = try Clip.fetchOne(db, key: clipID) else { return }
        let boardIDs = clearing ? [] : try String.fetchAll(db, sql: "SELECT boardID FROM clipBoards WHERE clipID = ? ORDER BY boardID", arguments: [clipID])
        var favorite = LANSyncFavorite(fingerprint: clip.fingerprint, isPinned: !clearing && clip.isPinned,
                                       boardIDs: boardIDs)
        if favorite.isFavorite { favorite.title = String(clip.title.prefix(200)) }
        let value = LANSyncCollectionValue.favorite(favorite)
        let known = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM collectionSyncState WHERE key = ?)", arguments: [value.key]) ?? false
        guard favorite.isFavorite || known else { return }
        try recordCollection(value, db: db, sourceBundleID: clip.sourceBundleID)
    }

    private static func saveCollection(_ record: LANSyncCollectionRecord, db: Database, sourceBundleID: String) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(record.value)
        let active: Bool
        if case .favorite(let favorite) = record.value { active = favorite.isFavorite } else { active = false }
        // INSERT after DELETE allocates a fresh sequence even when the entity already exists.
        try db.execute(sql: "DELETE FROM collectionSyncState WHERE key = ?", arguments: [record.value.key])
        try db.execute(sql: """
            INSERT INTO collectionSyncState (key, revision, deviceID, value, sourceBundleID, activeFavorite)
            VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [record.value.key, record.revision, record.deviceID, data, sourceBundleID, active])
    }

    private static func collectionRecord(_ row: Row) throws -> LANSyncCollectionRecord {
        LANSyncCollectionRecord(sequence: row["sequence"], revision: row["revision"], deviceID: row["deviceID"],
                                value: try PropertyListDecoder().decode(LANSyncCollectionValue.self, from: row["value"]))
    }

    private static func favoriteIsProtected(_ favorite: LANSyncFavorite, db: Database) throws -> Bool {
        if favorite.isPinned { return true }
        for boardID in favorite.boardIDs {
            // Missing metadata means a later page may still contain the board. A tombstone is definitive.
            if let data = try Data.fetchOne(db, sql: "SELECT value FROM collectionSyncState WHERE key = ?", arguments: ["board:\(boardID)"]),
               case .board(_, nil) = try PropertyListDecoder().decode(LANSyncCollectionValue.self, from: data) { continue }
            return true
        }
        return false
    }

    static func collectionBatch(_ db: Database, after: Int64, byteBudget: Int,
                                excludedApps: Set<String>) throws -> LANSyncCollections {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM collectionSyncState WHERE sequence > ? ORDER BY sequence LIMIT 101", arguments: [after])
        var result = LANSyncCollections(records: [], cursor: after, hasMore: false)
        var bytes = 0
        var metadataBytes = 0
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        for row in rows.prefix(100) {
            var record = try collectionRecord(row)
            let metadataSize = try encoder.encode(record).count
            if excludedApps.contains(row["sourceBundleID"] as String) {
                result.cursor = record.sequence
                continue
            }
            if case .favorite(let favorite) = record.value, favorite.isFavorite {
                // The board deletion may have arrived before its member updates (or those updates were excluded).
                guard row["activeFavorite"] as Bool else {
                    result.cursor = record.sequence
                    continue
                }
                guard let clip = try Clip.filter(Column("fingerprint") == favorite.fingerprint).fetchOne(db),
                      !excludedApps.contains(clip.sourceBundleID),
                      let data = try Data.fetchOne(db, sql: "SELECT data FROM payloads WHERE clipID = ?", arguments: [clip.id]) else {
                    result.cursor = record.sequence
                    continue
                }
                let payload = try PropertyListDecoder().decode(ClipPayload.self, from: data)
                guard LANSyncRecord.canTransfer(payload) else {
                    result.cursor = record.sequence
                    continue
                }
                if bytes + payload.byteCount > byteBudget { break }
                let origin = try Row.fetchOne(db, sql: "SELECT deviceID, copiedAt FROM syncClipOrigins WHERE clipID = ?", arguments: [clip.id])
                // Recover the original precision for favorites created before this migration.
                let queued = origin == nil ? try Double.fetchOne(db, sql: "SELECT max(copiedAt) FROM syncOutbox WHERE clipID = ?", arguments: [clip.id]) : nil
                let date = origin.map { Date(timeIntervalSince1970: $0["copiedAt"]) }
                    ?? queued.flatMap { abs($0 - clip.lastCopied.timeIntervalSince1970) < 0.001 ? Date(timeIntervalSince1970: $0) : nil }
                    ?? clip.lastCopied
                let deviceID = try origin?["deviceID"] as String? ?? String.fetchOne(db, sql: "SELECT id FROM syncIdentity")!
                record.content = LANSyncFavoriteContent(deviceID: deviceID,
                    record: LANSyncRecord(sequence: record.sequence, payload: payload, date: date,
                                          sourceBundleID: clip.sourceBundleID, sourceName: clip.sourceName))
                bytes += payload.byteCount
            }
            if metadataBytes + metadataSize > LANSyncCollections.maximumMetadataBytes { break }
            metadataBytes += metadataSize
            result.records.append(record)
            result.cursor = record.sequence
        }
        result.hasMore = rows.last.map { ($0["sequence"] as Int64) > result.cursor } ?? false
        return result
    }

    static func importCollections(_ batch: LANSyncCollections, drafts: [CaptureDraft], db: Database,
                                  excludedApps: Set<String>) throws {
        let draftsByFingerprint = Dictionary(drafts.map { ($0.payload.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
        var changedFavorites = Set<String>()
        var changedBoards = false
        for record in batch.records {
            if let current = try Row.fetchOne(db, sql: "SELECT revision, deviceID FROM collectionSyncState WHERE key = ?", arguments: [record.value.key]) {
                let revision: Int64 = current["revision"]
                let deviceID: String = current["deviceID"]
                guard record.revision > revision || (record.revision == revision && record.deviceID > deviceID) else { continue }
            }
            var sourceBundleID = ""
            switch record.value {
            case .board(let id, let board):
                if let board { try board.save(db) }
                else { _ = try Pinboard.deleteOne(db, key: id) }
                changedBoards = true
            case .favorite(let favorite):
                let existing = try Clip.filter(Column("fingerprint") == favorite.fingerprint).fetchOne(db)
                if let existing, excludedApps.contains(existing.sourceBundleID) { continue }
                sourceBundleID = existing?.sourceBundleID ?? ""
                if favorite.isFavorite {
                    guard let content = record.content, let draft = draftsByFingerprint[favorite.fingerprint] else { continue }
                    sourceBundleID = draft.sourceBundleID
                    if try favoriteIsProtected(favorite, db: db) {
                        _ = try capture(draft, db: db, keepNewer: true, originDeviceID: content.deviceID, countCopy: false)
                    }
                    // A later history delivery through LAN or iCloud is the same copy, not an extra one.
                    try db.execute(sql: "INSERT OR IGNORE INTO syncReceipts (deviceID, fingerprint, copiedAt) VALUES (?, ?, ?)",
                                   arguments: [content.deviceID, favorite.fingerprint, draft.date.timeIntervalSince1970])
                }
                changedFavorites.insert(record.value.key)
            }
            // Relays retain the original revision and author. Equal/stale values never re-enter the journal.
            try saveCollection(record, db: db, sourceBundleID: sourceBundleID)
        }
        // A membership can arrive in an earlier page than its board; materialize it once the board arrives.
        let rows: [Row]
        if changedBoards {
            rows = try Row.fetchAll(db, sql: "SELECT * FROM collectionSyncState WHERE key LIKE 'favorite:%'")
        } else {
            rows = try changedFavorites.sorted().compactMap { try Row.fetchOne(db, sql: "SELECT * FROM collectionSyncState WHERE key = ?", arguments: [$0]) }
        }
        for row in rows {
            guard case .favorite(let favorite) = try collectionRecord(row).value else { continue }
            let protected = try favoriteIsProtected(favorite, db: db)
            try db.execute(sql: "UPDATE collectionSyncState SET activeFavorite = ? WHERE key = ?",
                           arguments: [protected, "favorite:\(favorite.fingerprint)"])
            guard let clip = try Clip.filter(Column("fingerprint") == favorite.fingerprint).fetchOne(db),
                  !excludedApps.contains(clip.sourceBundleID) else { continue }
            try db.execute(sql: "UPDATE clips SET isPinned = ?, title = coalesce(?, title) WHERE id = ?",
                           arguments: [favorite.isPinned, protected ? favorite.title : nil, clip.id])
            try db.execute(sql: "DELETE FROM clipBoards WHERE clipID = ?", arguments: [clip.id])
            for boardID in favorite.boardIDs {
                try db.execute(sql: "INSERT INTO clipBoards (clipID, boardID) SELECT ?, id FROM boards WHERE id = ?",
                               arguments: [clip.id, boardID])
            }
        }
    }
}
