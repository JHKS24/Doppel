import AndroidRelayCore
import Foundation
import Network

@MainActor final class RendererLocalHandoff {
    enum Lane: Int, CaseIterable {
        case video, control, audio
        var operation: V2HelperOperation {
            switch self {
            case .video: .screenStart
            case .control: .screenControl
            case .audio: .audioStart
            }
        }
    }
    private let lanes: [Lane]
    private let queue = DispatchQueue(label: "local.androidrelay.renderer-handoff")
    private var listener: NWListener?
    private var pending: [UUID: NWConnection] = [:]
    private var nonces: [Lane: String] = [:]
    private var assigned: Set<Lane> = []
    private var assignedConnections: [Lane: NWConnection] = [:]
    private var deadline: Task<Void, Never>?
    private var expiresAt: TimeInterval?
    private var stopped = false
    private var ready: CheckedContinuation<UInt16, Error>?
    private let accepted: (NWConnection, Lane) -> Void
    private let failed: () -> Void

    init(
        lanes: [Lane] = [.video, .control], accepted: @escaping (NWConnection, Lane) -> Void,
        failed: @escaping () -> Void
    ) throws {
        guard !lanes.isEmpty, Set(lanes).count == lanes.count else { throw V2Error.invalid }
        self.lanes = lanes
        self.accepted = accepted
        self.failed = failed
        for lane in lanes { nonces[lane] = V2Bytes.hex(try V2KeySchedule.freshNonce()) }
    }

    func start() async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.authenticate(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                if case .ready = state, let port = listener.port?.rawValue {
                    self.ready?.resume(returning: port)
                    self.ready = nil
                } else if case .failed = state {
                    self.stop()
                    self.failed()
                }
            }
        }
        return try await withCheckedThrowingContinuation {
            ready = $0
            listener.start(queue: queue)
        }
    }

    func begin() throws -> Data {
        guard !stopped, expiresAt == nil else { throw V2Error.authentication }
        expiresAt = ProcessInfo.processInfo.systemUptime + 5
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, assigned.count != lanes.count else { return }
            stop()
            failed()
        }
        return try lanes.reduce(into: Data()) { bytes, lane in
            let json = try V2JSON.encode(
                V2HelperHandoff(
                    version: 2, operation: lane.operation,
                    nonce: nonces[lane]!, expiresAfterMs: 5000))
            bytes += Self.framed(json)
        }
    }

    func stop() {
        stopped = true
        deadline?.cancel()
        deadline = nil
        nonces.removeAll()
        listener?.cancel()
        listener = nil
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        assignedConnections.values.forEach { $0.cancel() }
        assignedConnections.removeAll()
        ready?.resume(throwing: V2Error.closed)
        ready = nil
    }

    private func authenticate(_ connection: NWConnection) {
        guard !stopped, pending.count < 4, let expiresAt,
            ProcessInfo.processInfo.systemUptime < expiresAt
        else {
            connection.cancel()
            return
        }
        let id = UUID()
        pending[id] = connection
        connection.start(queue: queue)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { connection.cancel() }
        }
        Task { [weak self] in
            defer { timeout.cancel() }
            var consumed = false
            do {
                let header = try await Self.read(4, from: connection)
                let count = header.reduce(0) { ($0 << 8) | Int($1) }
                guard (1...4096).contains(count) else { throw V2Error.size }
                let request = try V2JSON.decode(
                    V2HelperAuthenticate.self, from: try await Self.read(count, from: connection))
                guard let self else { throw V2Error.closed }
                guard let lane = consume(request) else { throw V2Error.authentication }
                consumed = true
                timeout.cancel()
                let result = try V2JSON.encode(V2HelperResult(ok: true))
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    connection.send(
                        content: Self.framed(result),
                        completion: .contentProcessed { error in
                            if let error { done.resume(throwing: error) } else { done.resume() }
                        })
                }
                guard !stopped else { throw V2Error.closed }
                pending[id] = nil
                assigned.insert(lane)
                assignedConnections[lane] = connection
                accepted(connection, lane)
                if assigned.count == lanes.count {
                    deadline?.cancel()
                    listener?.cancel()
                    listener = nil
                    pending.values.forEach { $0.cancel() }
                    pending.removeAll()
                }
            } catch {
                self?.pending[id] = nil
                connection.cancel()
                if consumed, let self, !stopped {
                    stop()
                    failed()
                }
            }
        }
    }

    func consume(_ request: V2HelperAuthenticate) -> Lane? {
        guard !stopped, let expiresAt, ProcessInfo.processInfo.systemUptime < expiresAt,
            let lane = lanes.first(where: { $0.operation == request.operation }),
            let expected = nonces[lane]
        else { return nil }
        let a = Array(expected.utf8)
        let b = Array(request.nonce.utf8)
        guard a.count == b.count else { return nil }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        guard difference == 0 else { return nil }
        nonces[lane] = nil
        return lane
    }

    private static func read(_ count: Int, from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    done.resume(throwing: error)
                } else if let data, data.count == count {
                    done.resume(returning: data)
                } else {
                    done.resume(throwing: V2Error.closed)
                }
            }
        }
    }
    private static func framed(_ json: Data) -> Data {
        let size = UInt32(json.count)
        return Data([
            UInt8((size >> 24) & 255), UInt8((size >> 16) & 255),
            UInt8((size >> 8) & 255), UInt8(size & 255),
        ]) + json
    }
}
