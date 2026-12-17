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

    func start() async throws -> NetworkEndpoint {
        guard !stopped, listener == nil, LocalADBRoute.isPrivateAddress(upstream.host) else {
            throw ProductError.notConnected
        }
        let parameters = Self.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in Task { await self?.listenerChanged(state) } }
        listener.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection) } }
        armTimeout()
        return try await withCheckedThrowingContinuation {
            continuation = $0
            listener.start(queue: queue)
        }
    }

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.stop()
        }
    }

    func stop() async {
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
        continuation?.resume(throwing: ProductError.notConnected)
        continuation = nil
        await onStopped(id)
    }

    private func listenerChanged(_ state: NWListener.State) async {
        guard !stopped else { return }
        switch state {
        case .ready:
            guard let port = listener?.port?.rawValue else {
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
        guard !stopped, local == nil, let port = NWEndpoint.Port(rawValue: upstream.port) else {
            incoming.cancel()
            return
        }
        local = incoming
        armTimeout()
        listener?.cancel()
        listener = nil
        let outgoing = NWConnection(host: NWEndpoint.Host(upstream.host), port: port, using: Self.parameters())
        remote = outgoing
        outgoing.stateUpdateHandler = { [weak self] state in Task { await self?.remoteChanged(state) } }
        incoming.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { await self?.stop() } }
        }
        incoming.start(queue: queue)
        outgoing.start(queue: queue)
    }

    private func remoteChanged(_ state: NWConnection.State) async {
        guard !stopped else { return }
        switch state {
        case .ready:
            timeout?.cancel()
            timeout = nil
            if let local, let remote {
                pump(from: local, to: remote)
                pump(from: remote, to: local)
            }
        case .failed: await stop()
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
