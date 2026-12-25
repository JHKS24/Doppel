import Foundation
import Network

public enum RelayWebSocketCloseReason: Int64, Sendable, CaseIterable {
    case transportFailed = 1, transportCancelled, openingDeadline, receiveFailed,
        missingMetadata, peerClosed, localClose, protocolRejected, sendFailed
}

struct RelayWebSocketCloseDiagnostic: Sendable, Equatable {
    enum State: String, Sendable { case setup, waiting, preparing, ready, failed, cancelled, unknown }
    struct Receive: Sendable, Equatable {
        let context: Bool
        let complete: Bool
        let final: Bool
        let bytes: Int
        let closeCode: UInt16?
    }
    let state: State
    let reachedReady: Bool
    let receive: Receive?
    var fields: [String: String] {
        var result = ["socketState": state.rawValue, "socketReachedReady": String(reachedReady)]
        if let receive {
            result.merge([
                "receiveContext": String(receive.context), "receiveComplete": String(receive.complete),
                "receiveFinal": String(receive.final), "receiveBytes": String(receive.bytes),
            ]) { _, value in value }
            if let code = receive.closeCode { result["webSocketCloseCode"] = String(code) }
        }
        return result
    }
}

protocol RelayWebSocketTransport: AnyObject, Sendable {
    var isReady: Bool { get }
    var isClosed: Bool { get }
    var closeReason: RelayWebSocketCloseReason? { get }
    var closeDiagnostic: RelayWebSocketCloseDiagnostic? { get }
    func observeReady(_ observer: @escaping @Sendable (TimeInterval) -> Void)
    func start()
    func send(_ data: Data, text: Bool) async throws
    func close()
}
extension RelayWebSocketTransport {
    func observeReady(_ observer: @escaping @Sendable (TimeInterval) -> Void) {}
    var closeReason: RelayWebSocketCloseReason? { nil }
    var closeDiagnostic: RelayWebSocketCloseDiagnostic? { nil }
    func send(_ data: Data) async throws { try await send(data, text: false) }
}

final class RelayWebSocketConnection: RelayWebSocketTransport, @unchecked Sendable {
    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var created = 0
    nonisolated(unsafe) private static var invalidated = 0
    static var counts: (created: Int, invalidated: Int, active: Int) {
        counterLock.withLock { (created, invalidated, created - invalidated) }
    }
    private let traffic = ApplicationTrafficSource(route: .webSocket, basis: .webSocketPayload)
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "local.androidrelay.websocket")
    private let inbox: RelayInboundQueue
    private let allowsRelayControls: Bool
    private let maximumFrameBytes: Int
    private var stopped = false
    private var started = false
    private var ready = false
    private var readyObserver: (@Sendable (TimeInterval) -> Void)?
    private var firstCloseReason: RelayWebSocketCloseReason?
    var closeReason: RelayWebSocketCloseReason? { lock.withLock { firstCloseReason } }
    private var socketState: RelayWebSocketCloseDiagnostic.State = .setup
    private var firstCloseDiagnostic: RelayWebSocketCloseDiagnostic?
    var closeDiagnostic: RelayWebSocketCloseDiagnostic? { lock.withLock { firstCloseDiagnostic } }
    private var deadline: DispatchWorkItem?
    let connection: NWConnection

    init(url: URL, authorizationToken: String, inbox: RelayInboundQueue, allowsRelayControls: Bool = false) throws {
        let scheme = url.scheme?.lowercased()
        guard scheme == "ws" || scheme == "wss", url.host != nil else { throw RelayWebSocketError.invalidEnvelope }
        self.inbox = inbox
        self.allowsRelayControls = allowsRelayControls
        maximumFrameBytes = (allowsRelayControls ? 1 : 2) * 1_024 * 1_024
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.maximumMessageSize = maximumFrameBytes
        websocket.setAdditionalHeaders([("Authorization", "Bearer " + authorizationToken)])
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: scheme == "wss" ? NWProtocolTLS.Options() : nil, tcp: tcp)
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        connection = NWConnection(to: .url(url), using: parameters)
        Self.counterLock.withLock { Self.created += 1 }
    }
    func start() {
        guard
            lock.withLock({
                if started || stopped { return false }
                started = true
                return true
            })
        else { return }
        connection.stateUpdateHandler = { [weak self] state in
            self?.updated(state)
        }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, !self.lock.withLock({ self.ready }) else { return }
            self.close(reason: .openingDeadline)
        }
        lock.withLock { deadline = timeout }
        queue.asyncAfter(deadline: .now() + 12, execute: timeout)
        connection.start(queue: queue)
        receive()
    }
    func observeReady(_ observer: @escaping @Sendable (TimeInterval) -> Void) {
        lock.withLock { readyObserver = observer }
    }
    func updated(_ state: NWConnection.State) {
        var observer: (@Sendable (TimeInterval) -> Void)?
        lock.withLock {
            switch state {
            case .setup: socketState = .setup
            case .waiting: socketState = .waiting
            case .preparing: socketState = .preparing
            case .ready:
                if !ready && !stopped {
                    observer = readyObserver
                    readyObserver = nil
                }
                socketState = .ready
                ready = true
                deadline?.cancel()
                deadline = nil
            case .failed: socketState = .failed
            case .cancelled: socketState = .cancelled
            @unknown default: socketState = .unknown
            }
        }
        observer?(V2MonotonicClock.now())
        switch state {
        case .failed: close(reason: .transportFailed)
        case .cancelled: close(reason: .transportCancelled)
        default: break
        }
    }
    func send(_ data: Data, text: Bool = false) async throws {
        guard !lock.withLock({ stopped }) else { throw RelayWebSocketError.notConnected }
        let written = RelayCapacitySignal()
        let metadata = NWProtocolWebSocket.Metadata(opcode: text ? .text : .binary)
        connection.send(
            content: data,
            contentContext: NWConnection.ContentContext(identifier: "relay-binary", metadata: [metadata]),
            isComplete: true,
            completion: .contentProcessed { error in
                if error != nil {
                    self.close(reason: .sendFailed)
                    written.close()
                } else {
                    self.traffic.sent(data.count)
                    written.signal(0)
                }
            })
        do { try await written.waitForChange(lane: 0, after: 0) } catch RelayWebSocketError.peerUnavailable {
            throw RelayWebSocketError.notConnected
        }
    }
    var isReady: Bool { lock.withLock { ready && !stopped } }
    var isClosed: Bool { lock.withLock { stopped } }
    private static func closeCode(_ code: NWProtocolWebSocket.CloseCode) -> UInt16? {
        switch code {
        case .protocolCode(let value): return value.rawValue
        case .applicationCode(let value), .privateCode(let value): return value
        @unknown default: return nil
        }
    }
    private func receive() {
        guard !lock.withLock({ stopped }) else { return }
        connection.receiveMessage { [weak self] data, context, complete, error in
            self?.received(data, context: context, complete: complete, error: error)
        }
    }
    func received(_ data: Data?, context: NWConnection.ContentContext?, complete: Bool, error: NWError?) {
        guard !lock.withLock({ stopped }) else { return }
        let metadata =
            context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
        let observation = RelayWebSocketCloseDiagnostic.Receive(
            context: context != nil, complete: complete,
            final: context?.isFinal ?? false, bytes: min(data?.count ?? -1, maximumFrameBytes + 1),
            closeCode: metadata?.opcode == .close ? metadata.flatMap { Self.closeCode($0.closeCode) } : nil)
        guard error == nil else {
            close(reason: .receiveFailed, receive: observation)
            return
        }
        guard let metadata else {
            close(reason: .missingMetadata, receive: observation)
            return
        }
        switch metadata.opcode {
        case .binary:
            guard let data, data.count <= maximumFrameBytes else {
                inbox.finish(.frameTooLarge)
                close(reason: .protocolRejected)
                return
            }
            traffic.received(data.count)
            inbox.offer(.webSocket(data))
        case .text:
            guard allowsRelayControls, let data, data.count <= 1024 else {
                inbox.finish(.plaintextRejected)
                close(reason: .protocolRejected)
                return
            }
            traffic.received(data.count)
            inbox.offer(.relayControl(data))
        case .close:
            close(reason: .peerClosed, receive: observation)
            return
        case .ping, .pong: break
        default:
            inbox.finish(.invalidEnvelope)
            close(reason: .protocolRejected)
            return
        }
        receive()
    }
    func close() { close(reason: .localClose) }
    func close(reason: RelayWebSocketCloseReason, receive: RelayWebSocketCloseDiagnostic.Receive? = nil) {
        guard
            lock.withLock({
                if stopped { return false }
                stopped = true
                firstCloseReason = reason
                readyObserver = nil
                firstCloseDiagnostic = .init(state: socketState, reachedReady: ready, receive: receive)
                deadline?.cancel()
                deadline = nil
                return true
            })
        else { return }
        traffic.retire()
        connection.stateUpdateHandler = nil
        connection.cancel()
        inbox.finish(.notConnected)
        Self.counterLock.withLock { Self.invalidated += 1 }
    }
    deinit { close() }
}

final class RelayWebSocketResourceReferences: @unchecked Sendable {
    weak var session: RelayWebSocketConnection?
    weak var task: NWConnection?
    init(_ session: RelayWebSocketConnection?) {
        self.session = session
        task = session?.connection
    }
    var released: Bool { session == nil && task == nil }
}
