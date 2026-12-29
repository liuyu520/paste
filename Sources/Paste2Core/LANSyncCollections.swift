import Foundation

/// Collection edits have their own cursor: changing a favorite is not a new clipboard copy.
struct LANSyncFavorite: Codable, Sendable, Equatable {
    var fingerprint: String
    var isPinned: Bool
    var boardIDs: [String]
    var title: String?

    var isFavorite: Bool { isPinned || !boardIDs.isEmpty }
}

enum LANSyncCollectionValue: Codable, Sendable, Equatable {
    case board(id: String, board: Pinboard?)
    case favorite(LANSyncFavorite)

    var key: String {
        switch self {
        case .board(let id, _): return "board:\(id)"
        case .favorite(let favorite): return "favorite:\(favorite.fingerprint)"
        }
    }
}

struct LANSyncFavoriteContent: Codable, Sendable {
    // Preserve the original copy identity when a third Mac relays a favorite.
    var deviceID: String
    var record: LANSyncRecord
}

struct LANSyncCollectionRecord: Codable, Sendable {
    var sequence: Int64
    var revision: Int64
    var deviceID: String
    var value: LANSyncCollectionValue
    var content: LANSyncFavoriteContent?
}

struct LANSyncCollections: Codable, Sendable {
    var records: [LANSyncCollectionRecord]
    var cursor: Int64
    var hasMore: Bool

    static let maximumMetadataBytes = 512 * 1024

    /// Validate the entire page before either history or collection state enters the database.
    @MainActor
    func validatedDrafts(after: Int64, batch: LANSyncBatch, excludedApps: Set<String>) throws -> [CaptureDraft] {
        guard after >= 0, cursor >= after, records.count <= 100 else { throw LANSyncError.invalidMessage }
        var sequence = after
        var keys = Set<String>()
        var metadataBytes = 0
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        for record in records {
            guard record.sequence > sequence, record.sequence <= cursor,
                  record.revision > 0, record.revision < Int64.max / 2,
                  UUID(uuidString: record.deviceID) != nil,
                  keys.insert(record.value.key).inserted else { throw LANSyncError.invalidMessage }
            sequence = record.sequence
            var metadata = record
            metadata.content = nil
            metadataBytes += try encoder.encode(metadata).count
            guard metadataBytes <= Self.maximumMetadataBytes else { throw LANSyncError.oversized }
            switch record.value {
            case .board(let id, let board):
                guard UUID(uuidString: id) != nil, record.content == nil else { throw LANSyncError.invalidMessage }
                if let board {
                    guard board.id == id, !board.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          board.name.count <= 40, board.color.count <= 40,
                          board.position >= 0 else { throw LANSyncError.invalidMessage }
                }
            case .favorite(let favorite):
                guard favorite.fingerprint.count == 64,
                      favorite.fingerprint.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains(String($0))) }),
                      favorite.boardIDs.count <= 1024, Set(favorite.boardIDs).count == favorite.boardIDs.count,
                      favorite.boardIDs.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw LANSyncError.invalidMessage }
                if favorite.isFavorite {
                    guard let title = favorite.title, !title.isEmpty, title.count <= 200,
                          let content = record.content, UUID(uuidString: content.deviceID) != nil,
                          content.record.sequence == record.sequence,
                          content.record.payload.fingerprint == favorite.fingerprint else { throw LANSyncError.invalidMessage }
                } else {
                    guard favorite.title == nil, record.content == nil else { throw LANSyncError.invalidMessage }
                }
            }
        }
        let contents = records.compactMap { $0.content?.record }
        let bytes = contents.reduce(0) { $0 + $1.payload.byteCount } + batch.records.reduce(0) { $0 + $1.payload.byteCount }
        guard bytes <= ClipboardReader.maximumBytes else { throw LANSyncError.oversized }
        let contentBatch = LANSyncBatch(deviceID: batch.deviceID, deviceName: batch.deviceName,
                                       records: contents, cursor: cursor, hasMore: false)
        return try contentBatch.validatedDrafts(after: after, excludedApps: excludedApps)
    }
}
