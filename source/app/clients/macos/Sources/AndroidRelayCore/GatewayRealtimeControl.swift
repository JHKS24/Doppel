import Foundation

public final class GatewayRealtimeControl: @unchecked Sendable {
    public static let capability = "realtimeScreenControlV1"
    public static let format = "google-c7-control-v1"
    public static let label = "ar-c7-control-v1"
    public static let maximumFrameBytes = 4096
    public static let maximumBufferedBytes: UInt64 = 65_536
    private let lock = NSLock()
    private let router: GatewayRouter
    private let route: String
    private let resource: String
    private let sendFrame: @Sendable (Data) async throws -> Void
    private var pending: Set<String> = []
    private var closed = false
    private var waiting: [(String, CheckedContinuation<Void, Error>)] = []
    private static let maximumPending = 64

    public init(
        router: GatewayRouter, route: String, resource: String,
        sendFrame: @escaping @Sendable (Data) async throws -> Void
    ) {
        self.router = router
        self.route = route
        self.resource = resource
        self.sendFrame = sendFrame
    }

    public func send(_ bytes: Data) async throws {
        guard !bytes.isEmpty, bytes.count <= Self.maximumFrameBytes else { throw V2Error.size }
        let command = try V2JSON.decode(V2GatewayOperation.self, from: bytes)
        try await send(command, encoded: bytes)
    }

    func send(_ command: V2GatewayOperation, encoded bytes: Data) async throws {
        guard !bytes.isEmpty, bytes.count <= Self.maximumFrameBytes else { throw V2Error.size }
        guard command.operation == .screenControl, command.resourceID == resource else { throw GatewayError.wrongRoute }
        try await reserve(command.requestID)
        do {
            guard
                router.onControlCompletion(
                    command.requestID,
                    perform: { [weak self] in
                        guard let self else { return }
                        self.release(command.requestID)
                    })
            else { throw GatewayError.closed }
            try Task.checkCancellation()
            try await sendFrame(bytes)
            try lock.withLock { guard !closed else { throw GatewayError.closed } }
        } catch {
            release(command.requestID)
            throw error
        }
    }

    public func receive(_ bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count <= Self.maximumFrameBytes else { throw V2Error.size }
        let result = try V2JSON.decode(V2GatewayResult.self, from: bytes)
        guard result.resourceID == resource || (!result.ok && result.resourceID == nil) else {
            throw GatewayError.wrongRoute
        }
        let claimed = try lock.withLock {
            guard !closed else { throw GatewayError.closed }
            return pending.contains(result.requestID)
        }
        guard claimed else { return }
        _ = try router.receive(
            V2OpenedRecord(kind: .screenControl, counter: 0, plaintext: bytes, message: result), route: route)
    }

    private func reserve(_ id: String) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if closed {
                    lock.unlock()
                    continuation.resume(throwing: GatewayError.closed)
                } else if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if pending.contains(id) || waiting.contains(where: { $0.0 == id }) {
                    lock.unlock()
                    continuation.resume(throwing: V2Error.replay)
                } else if pending.count < Self.maximumPending {
                    pending.insert(id)
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiting.append((id, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            self.release(id)
        }
    }
    private func release(_ id: String) {
        var cancelled: CheckedContinuation<Void, Error>?
        var admitted: CheckedContinuation<Void, Error>?
        lock.lock()
        if let index = waiting.firstIndex(where: { $0.0 == id }) { cancelled = waiting.remove(at: index).1 }
        if pending.remove(id) != nil, !closed, !waiting.isEmpty {
            let next = waiting.removeFirst()
            pending.insert(next.0)
            admitted = next.1
        }
        lock.unlock()
        cancelled?.resume(throwing: CancellationError())
        admitted?.resume()
    }

    public func close() {
        let (ids, waiters) = lock.withLock {
            closed = true
            let ids = pending
            let waiters = waiting
            pending.removeAll()
            waiting.removeAll()
            return (ids, waiters)
        }
        for (_, waiter) in waiters { waiter.resume(throwing: GatewayError.closed) }
        for id in ids { router.cancelControl(id) }
    }
}
