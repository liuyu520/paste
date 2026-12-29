import Foundation

/// Bounded in-memory events inspired by Pico. The API accepts no clipboard text,
/// arbitrary error descriptions, file names, device names or credentials.
public final class DiagnosticLog: @unchecked Sendable {
    public enum Event: String, Sendable {
        case servicesStarted, servicesStopped, captureSaved, copyWritten, pasteSent, pasteFailed
        case lanImported, cloudImported, retentionChanged, exclusionsChanged, lanSettingsChanged
        case cloudSettingsChanged, batterySettingsChanged, operationFailed, reportExported
    }

    public struct Entry: Sendable {
        public let date: Date
        public let event: Event
        public let code: Int?
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let capacity: Int

    public init(capacity: Int = 400) { self.capacity = max(1, min(capacity, 400)) }

    public func record(_ event: Event, code: Int? = nil, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        entries.append(Entry(date: date, event: event, code: code))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    public func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}
