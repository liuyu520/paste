import Foundation

/// The caller removes its legacy preference only after this store returns successfully.
/// Injectable operations keep application tests out of the user's Keychain.
public struct SyncCodeStorage {
    public var read: () throws -> String?
    public var write: (String) throws -> Void

    public init(read: @escaping () throws -> String?, write: @escaping (String) throws -> Void) {
        self.read = read; self.write = write
    }

    public static var keychain: Self {
        let store = KeychainStore()
        return Self(read: { try store.string(for: "lan-sync-code") },
                    write: { try store.set($0, for: "lan-sync-code") })
    }

    public static func memory() -> Self {
        final class Value { var code: String? }
        let value = Value()
        return Self(read: { value.code }, write: { value.code = $0 })
    }

    public func load(legacyCode: String?) throws -> String {
        // A failed read is not a missing item. Never silently rotate the group on failure.
        if let existing = try read() { return try LANSyncGroup(code: existing).code }
        return try save(legacyCode ?? LANSyncGroup.newCode())
    }

    @discardableResult
    public func save(_ code: String) throws -> String {
        let normalized = try LANSyncGroup(code: code).code
        try write(normalized)
        guard try read() == normalized else { throw KeychainStoreError.invalidData }
        return normalized
    }
}
