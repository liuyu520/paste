import Foundation
import Network

/// Feige's discovery / reliable transfer separation, using macOS Bonjour and framed TCP.
/// Each pull has a fresh challenge; an old encrypted response cannot be replayed into a new session.
@MainActor
final class LANSyncTransport {
    static let serviceType = "_paste2-sync._tcp"
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?
    var provideBatch: ((Int64, Int64?) async throws -> LANSyncBatch)?
    var peers: [String: NWEndpoint] = [:]
    private(set) var port: NWEndpoint.Port?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var channels: [UUID: LANSyncChannel] = [:]
    private var group: LANSyncGroup?

    var availabilityError: String? {
        if let listener {
            switch listener.state {
            case .failed(let error), .waiting(let error): return "局域网监听不可用：\(error.localizedDescription)"
            default: break
            }
        }
        if let browser {
            switch browser.state {
            case .failed(let error), .waiting(let error):
                return "无法发现设备，请检查系统设置中的本地网络权限：\(error.localizedDescription)"
            default: break
            }
        }
        return nil
    }

    var needsRestart: Bool {
        guard let listener else { return true }
        if case .failed = listener.state { return true }
        if let browser, case .failed = browser.state { return true }
        return false
    }

    func start(group: LANSyncGroup, deviceID: String, discover: Bool = true) throws {
        stop()
        self.group = group
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        if !discover { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let prefix = "p2-\(group.id.prefix(12))-"
        if discover { listener.service = NWListener.Service(name: prefix + deviceID, type: Self.serviceType) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready: self.port = listener.port; self.onChange?()
                case .failed(let error), .waiting(let error): self.onError?("局域网监听不可用：\(error.localizedDescription)")
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.group == group, self.channels.count < 8 else { connection.cancel(); return }
                let channel = LANSyncChannel(connection)
                let id = UUID(); self.channels[id] = channel
                Task { [weak self] in
                    defer { channel.close(); self?.channels[id] = nil }
                    do {
                        try await channel.start()
                        let data = try await channel.receiveFrame(maximum: 4096)
                        let request = try group.open(LANSyncRequest.self, data: data)
                        guard request.version == 1, request.after >= 0, request.collectionsAfter.map({ $0 >= 0 }) != false,
                              UUID(uuidString: request.requestID) != nil,
                              self?.group == group, let provider = self?.provideBatch else { throw LANSyncError.invalidMessage }
                        let batch = try await provider(request.after, request.collectionsAfter)
                        guard self?.group == group else { throw LANSyncError.stopped }
                        try await channel.sendFrame(group.seal(LANSyncResponse(requestID: request.requestID, batch: batch)))
                    } catch {
                        // Invalid/unauthenticated clients are closed silently; do not expose clipboard or keys in logs.
                    }
                }
            }
        }
        listener.start(queue: .main)
        guard discover else { return }
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                var peers: [String: NWEndpoint] = [:]
                for result in results {
                    guard case .service(let name, _, _, _) = result.endpoint, name.hasPrefix(prefix) else { continue }
                    let id = String(name.dropFirst(prefix.count))
                    guard UUID(uuidString: id) != nil, id != deviceID, peers.count < 32 else { continue }
                    peers[id] = result.endpoint
                }
                self.peers = peers; self.onChange?()
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready: self.onChange?()
                case .failed(let error), .waiting(let error):
                    self.onError?("无法发现设备，请检查系统设置中的本地网络权限：\(error.localizedDescription)")
                default: break
                }
            }
        }
        browser.start(queue: .main)
    }

    func pull(from endpoint: NWEndpoint, deviceID: String, after: Int64, collectionsAfter: Int64? = nil) async throws -> LANSyncBatch {
        guard let group else { throw LANSyncError.stopped }
        let channel = LANSyncChannel(NWConnection(to: endpoint, using: .tcp))
        let id = UUID(); channels[id] = channel
        defer { channel.close(); channels[id] = nil }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await channel.start()
            let request = LANSyncRequest(after: after, collectionsAfter: collectionsAfter)
            try await channel.sendFrame(group.seal(request))
            let response = try group.open(LANSyncResponse.self, data: await channel.receiveFrame(maximum: LANSyncGroup.maximumFrameBytes))
            guard self.group == group, response.version == 1, response.requestID == request.requestID,
                  response.batch.deviceID == deviceID else { throw LANSyncError.invalidMessage }
            return response.batch
        } onCancel: {
            Task { @MainActor in channel.close() }
        }
    }

    func stop() {
        group = nil
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        for channel in channels.values { channel.close() }
        channels.removeAll(); peers.removeAll(); port = nil
    }
}

/// Bounded framing handles arbitrary TCP fragmentation, EOF, cancellation and stalled peers.
@MainActor
final class LANSyncChannel {
    private let connection: NWConnection
    private var waiter: CheckedContinuation<Void, Error>?
    private var reader: CheckedContinuation<Data, Error>?
    private var timeout: Task<Void, Never>?
    private var ended = false

    init(_ connection: NWConnection) { self.connection = connection }

    func start() async throws {
        guard !ended else { throw LANSyncError.stopped }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)); self?.close(LANSyncError.timedOut) } catch {}
        }
        try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            connection.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let waiter = self.waiter; self.waiter = nil; waiter?.resume()
                    case .failed(let error): self.close(error)
                    case .cancelled: self.close(LANSyncError.disconnected)
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
        }
    }

    func sendFrame(_ data: Data) async throws {
        guard !ended else { throw LANSyncError.disconnected }
        guard data.count <= LANSyncGroup.maximumFrameBytes else { throw LANSyncError.oversized }
        var length = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(data)
        try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let error { self.close(error) }
                    else { let waiter = self.waiter; self.waiter = nil; waiter?.resume() }
                }
            })
        }
    }

    func receiveFrame(maximum: Int) async throws -> Data {
        let header = try await receiveExactly(4)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= maximum else { throw LANSyncError.oversized }
        return try await receiveExactly(Int(length))
    }

    private func receiveExactly(_ count: Int) async throws -> Data {
        guard !ended else { throw LANSyncError.disconnected }
        return try await withCheckedThrowingContinuation { continuation in
            reader = continuation
            receiveRemaining(count, buffer: Data())
        }
    }

    private func receiveRemaining(_ count: Int, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: min(count - buffer.count, 64 * 1024)) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.ended else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if buffer.count == count {
                    let reader = self.reader; self.reader = nil; reader?.resume(returning: buffer)
                } else if let error { self.close(error) }
                else if complete { self.close(LANSyncError.disconnected) }
                else { self.receiveRemaining(count, buffer: buffer) }
            }
        }
    }

    func close(_ error: Error = LANSyncError.disconnected) {
        guard !ended else { return }
        ended = true
        timeout?.cancel(); timeout = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        let waiter = waiter; self.waiter = nil; waiter?.resume(throwing: error)
        let reader = reader; self.reader = nil; reader?.resume(throwing: error)
    }
}
