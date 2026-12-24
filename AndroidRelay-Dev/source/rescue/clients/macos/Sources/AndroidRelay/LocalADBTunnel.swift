import AndroidRelayCore
import Foundation
import Network

protocol LocalADBBridging: Sendable {
    var id: UUID { get }
    var isAlive: Bool { get async }
    func start() async throws -> NetworkEndpoint
    func stop() async
}

actor LocalADBTunnel: LocalADBBridging {
    let id = UUID()
    private let upstream: NetworkEndpoint
    private let onStopped: @Sendable (UUID) async -> Void
    private let queue = DispatchQueue(label: "local.androidrelay.lan-adb", qos: .userInitiated)
    private var listener: NWListener?
    private var local: NWConnection?
    private var remote: NWConnection?
    private var continuation: CheckedContinuation<NetworkEndpoint, Error>?
    private var timeout: Task<Void, Never>?
    private var stopped = false
    var isAlive: Bool { !stopped }

    init(upstream: NetworkEndpoint, onStopped: @escaping @Sendable (UUID) async -> Void) {
        self.upstream = upstream
        self.onStopped = onStopped
    }

    enum Failure: Error { case unreachable }

    func start() async throws -> NetworkEndpoint {
        guard !stopped, remote == nil, LocalADBRoute.isPrivateAddress(upstream.host),
            let port = NWEndpoint.Port(rawValue: upstream.port)
        else { throw ProductError.notConnected }
        try Task.checkCancellation()
        let outgoing = NWConnection(host: NWEndpoint.Host(upstream.host), port: port, using: Self.parameters())
        remote = outgoing
        outgoing.stateUpdateHandler = { [weak self] state in Task { await self?.remoteChanged(state) } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                continuation = $0
                armTimeout()
                outgoing.start(queue: queue)
            }
        } onCancel: {
            Task { await self.stop() }
        }
    }

    private func listen() throws {
        let parameters = Self.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in Task { await self?.listenerChanged(state) } }
        listener.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection) } }
        listener.start(queue: queue)
    }

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.expired()
        }
    }

    private func expired() async {
        guard !Task.isCancelled else { return }
        await finish(listener == nil ? Failure.unreachable : ProductError.notConnected)
    }

    func stop() async { await finish(ProductError.notConnected) }

    private func finish(_ error: Error) async {
        guard !stopped else { return }
        stopped = true
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        local?.cancel()
        local = nil
        remote?.cancel()
        remote = nil
        continuation?.resume(throwing: error)
        continuation = nil
        await onStopped(id)
    }

    private func listenerChanged(_ state: NWListener.State) async {
        guard !stopped, let listener else { return }
        switch state {
        case .ready:
            guard let port = listener.port?.rawValue else {
                await stop()
                return
            }
            armTimeout()
            continuation?.resume(returning: NetworkEndpoint(host: "127.0.0.1", port: port))
            continuation = nil
        case .failed: await stop()
        default: break
        }
    }

    private func accept(_ incoming: NWConnection) {
        guard !stopped, local == nil, let remote else {
            incoming.cancel()
            return
        }
        local = incoming
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        incoming.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { await self?.stop() } }
        }
        incoming.start(queue: queue)
        pump(from: incoming, to: remote)
        pump(from: remote, to: incoming)
    }

    private func remoteChanged(_ state: NWConnection.State) async {
        guard !stopped else { return }
        switch state {
        case .ready:
            guard listener == nil, local == nil else { return }
            do { try listen() } catch { await finish(error) }
        case .failed, .waiting(.posix(.EHOSTDOWN)), .waiting(.posix(.EHOSTUNREACH)),
            .waiting(.posix(.ENETUNREACH)), .waiting(.posix(.ETIMEDOUT)), .waiting(.posix(.ECONNREFUSED)):
            await finish(Failure.unreachable)
        default: break
        }
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        guard !stopped else { return }
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            Task { await self?.forward(data, complete: complete, failed: error != nil, from: source, to: destination) }
        }
    }

    private func forward(
        _ data: Data?, complete: Bool, failed: Bool,
        from source: NWConnection, to destination: NWConnection
    ) async {
        guard !stopped else { return }
        guard !failed, let data, !data.isEmpty else {
            await stop()
            return
        }
        destination.send(
            content: data,
            completion: .contentProcessed { [weak self] error in
                Task {
                    guard let self else { return }
                    if error != nil || complete {
                        await self.stop()
                    } else {
                        await self.pump(from: source, to: destination)
                    }
                }
            })
    }

    private static func parameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.serviceClass = .responsiveData
        (parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
        return parameters
    }
}
