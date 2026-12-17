import AndroidRelayCore
import Foundation
import Network

enum RelayADBTunnelError: LocalizedError, Sendable {
    case listenerFailed
    case remoteRejected(String)
    case localConnectionClosed
    case outOfOrder
    case helperOperationRequired

    var errorDescription: String? {
        switch self {
        case .listenerFailed: L10n.render("Mac의 로컬 화면 터널을 열지 못했어요.")
        case .remoteRejected(let message):
            message == "Android local ADB is unavailable"
                ? L10n.render("폰의 ADB 화면 터널에 연결하지 못했어요.")
                : message
        case .localConnectionClosed: L10n.render("화면 터널 연결이 닫혔어요.")
        case .outOfOrder: L10n.render("화면 터널의 데이터 순서가 맞지 않아 연결을 닫았어요.")
        case .helperOperationRequired: nil
        }
    }
}

actor RelayADBTunnel {
    let id = UUID().uuidString.lowercased()
    private let remotePort: UInt16
    private let client: RelayWebSocketClient
    private let streamToken: String?
    private let transportLane: Int
    private let googleControlGeneration: String?
    private let tunnelRoute: RelayTunnelRoute
    private let queue = DispatchQueue(label: "local.androidrelay.direct-screen", qos: .userInitiated)
    private var listener: NWListener?
    private var localConnection: NWConnection?
    private var localOutput: RelayTunnelLocalOutput?
    private var listenerContinuation: CheckedContinuation<NetworkEndpoint, Error>?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var readyTimeout: Task<Void, Never>?
    private var outgoingSequence: UInt64 = 0
    private var incomingSequence: UInt64 = 0
    private var stopped = false
    private(set) var terminalError: RelayADBTunnelError?
    var isAlive: Bool { !stopped }
    private let onStopped: @Sendable (String) async -> Void

    init(
        remotePort: UInt16, client: RelayWebSocketClient, streamToken: String? = nil, transportLane: Int = 1,
        googleControlGeneration: String? = nil,
        tunnelRoute: RelayTunnelRoute = .automatic,
        onStopped: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.remotePort = remotePort
        self.client = client
        self.streamToken = streamToken
        self.transportLane = transportLane
        self.googleControlGeneration = googleControlGeneration
        self.tunnelRoute = tunnelRoute
        self.onStopped = onStopped
    }

    func start() async throws -> NetworkEndpoint {
        guard remotePort != 1, streamToken == nil else { throw RelayADBTunnelError.helperOperationRequired }
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            Task { await self?.listenerChanged(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listenerContinuation = continuation
            listener.start(queue: queue)
        }
    }

    func handle(_ envelope: RelayEnvelope) async {
        guard !stopped else { return }
        do {
            switch envelope.kind {
            case .tunnelStatus:
                let status = try envelope.decodedPayload(as: RelayTunnelStatusPayload.self)
                guard status.tunnelID == id else { return }
                switch status.state {
                case .ready:
                    readyTimeout?.cancel()
                    readyTimeout = nil
                    readyContinuation?.resume()
                    readyContinuation = nil
                case .failed, .closed:
                    let error = RelayADBTunnelError.remoteRejected(
                        status.message ?? L10n.render("폰의 로컬 ADB 화면 경로를 열지 못했어요.")
                    )
                    terminalError = error
                    readyContinuation?.resume(throwing: error)
                    readyContinuation = nil
                    await stop(reason: status.message ?? status.state.rawValue, notifyPeer: false)
                }
            case .tunnelData:
                let value = try envelope.decodedPayload(as: RelayTunnelDataPayload.self)
                guard value.tunnelID == id, value.isValid else { return }
                guard value.sequence == incomingSequence else {
                    await stop(reason: "out of order", notifyPeer: true)
                    return
                }
                incomingSequence += 1
                try writeToLocal(value.data)
            case .tunnelClose:
                let value = try envelope.decodedPayload(as: RelayTunnelClosePayload.self)
                guard value.tunnelID == id else { return }
                await stop(reason: value.reason ?? "remote closed", notifyPeer: false)
            default:
                break
            }
        } catch {
            if error is RelayTunnelLocalOutput.WriteError {
                terminalError = .localConnectionClosed
                await stop(reason: "local ADB write overflow or closed", notifyPeer: true)
            } else {
                await stop(reason: "invalid tunnel frame", notifyPeer: true)
            }
        }
    }

    func stop(reason: String = "screen closed", notifyPeer: Bool = true) async {
        guard !stopped else { return }
        stopped = true
        readyTimeout?.cancel()
        readyTimeout = nil
        listener?.cancel()
        listener = nil
        localOutput?.close()
        localOutput = nil
        localConnection?.cancel()
        localConnection = nil
        listenerContinuation?.resume(throwing: CancellationError())
        listenerContinuation = nil
        readyContinuation?.resume(throwing: CancellationError())
        readyContinuation = nil
        await onStopped(id)
        if notifyPeer {
            _ = try? await client.send(
                kind: .tunnelClose,
                payload: RelayTunnelClosePayload(tunnelID: id, reason: reason),
                requiredGoogleControlGeneration: googleControlGeneration
            )
        }
    }

    func listenerChanged(_ state: NWListener.State) async {
        switch state {
        case .ready:
            guard let port = listener?.port?.rawValue else {
                listenerContinuation?.resume(throwing: RelayADBTunnelError.listenerFailed)
                listenerContinuation = nil
                return
            }
            listenerContinuation?.resume(returning: NetworkEndpoint(host: "127.0.0.1", port: port))
            listenerContinuation = nil
        case .failed:
            listenerContinuation?.resume(throwing: RelayADBTunnelError.listenerFailed)
            listenerContinuation = nil
            terminalError = .listenerFailed
            await stop(reason: "screen tunnel listener failed", notifyPeer: true)
        default:
            break
        }
    }

    func accept(_ connection: NWConnection, alreadyStarted: Bool = false) async {
        guard localConnection == nil, !stopped else {
            connection.cancel()
            return
        }
        localConnection = connection
        localOutput = RelayTunnelLocalOutput(
            send: { data, completion in
                connection.send(content: data, completion: .contentProcessed { completion($0 != nil) })
            },
            onFailure: { [weak self] in
                Task { await self?.localWriteFailed() }
            })
        listener?.cancel()
        listener = nil
        if !alreadyStarted { connection.start(queue: queue) }
        do {
            try await withCheckedThrowingContinuation { continuation in
                readyContinuation = continuation
                readyTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(22)) } catch { return }
                    await self?.stop(reason: "screen tunnel handshake timed out", notifyPeer: true)
                }
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        var request = RelayTunnelOpenPayload(tunnelID: id, port: remotePort, streamToken: streamToken)
                        request.transportLane = transportLane
                        _ = try await client.send(
                            kind: .tunnelOpen, payload: request,
                            requiredGoogleControlGeneration: googleControlGeneration, tunnelRoute: tunnelRoute)
                    } catch {
                        await self.stop(reason: "screen tunnel request failed", notifyPeer: false)
                    }
                }
            }
            receiveNext()
        } catch {
            await stop(reason: error.localizedDescription, notifyPeer: true)
        }
    }

    private func receiveNext() {
        guard let localConnection, !stopped else { return }
        localConnection.receive(
            minimumIncompleteLength: 1,
            maximumLength: RelayTunnelDataPayload.maximumChunkBytes
        ) { [weak self] data, _, isComplete, error in
            Task { await self?.received(data, isComplete: isComplete, error: error) }
        }
    }

    private func writeToLocal(_ data: Data) throws {
        guard let localOutput, !stopped else { throw RelayADBTunnelError.localConnectionClosed }
        try localOutput.write(data)
    }

    private func localWriteFailed() async {
        guard !stopped else { return }
        terminalError = .localConnectionClosed
        await stop(reason: "local ADB write failed", notifyPeer: true)
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?) async {
        if let data, !data.isEmpty {
            let sequence = outgoingSequence
            outgoingSequence += 1
            do {
                _ = try await client.send(
                    kind: .tunnelData,
                    payload: RelayTunnelDataPayload(tunnelID: id, sequence: sequence, data: data),
                    requiredGoogleControlGeneration: googleControlGeneration
                )
            } catch {
                await stop(reason: "relay send failed", notifyPeer: false)
                return
            }
        }
        if isComplete || error != nil {
            await stop(reason: "local ADB closed", notifyPeer: true)
        } else {
            receiveNext()
        }
    }
}
