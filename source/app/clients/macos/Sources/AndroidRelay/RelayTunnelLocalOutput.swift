import Foundation

final class RelayTunnelLocalOutput: @unchecked Sendable {
    enum WriteError: Error { case closed, overflow }
    typealias Completion = @Sendable (_ failed: Bool) -> Void
    typealias Sender = @Sendable (Data, @escaping Completion) -> Void

    private let lock = NSLock()
    private let limit: Int
    private let send: Sender
    private let onFailure: @Sendable () -> Void
    private var pending: [UUID: Int] = [:]
    private var bytes = 0
    private var closed = false
    var bufferedBytes: Int { lock.withLock { bytes } }

    init(
        limit: Int = 2 * 1_024 * 1_024, send: @escaping Sender,
        onFailure: @escaping @Sendable () -> Void
    ) {
        precondition(limit > 0)
        self.limit = limit
        self.send = send
        self.onFailure = onFailure
    }

    func write(_ data: Data) throws {
        let id = UUID()
        try lock.withLock {
            guard !closed else { throw WriteError.closed }
            guard data.count <= limit - bytes else { throw WriteError.overflow }
            pending[id] = data.count
            bytes += data.count
        }
        send(data) { [weak self] failed in self?.completed(id, failed: failed) }
    }

    func close() {
        lock.withLock {
            closed = true
            pending.removeAll()
            bytes = 0
        }
    }

    private func completed(_ id: UUID, failed: Bool) {
        let notify = lock.withLock {
            guard !closed, let count = pending.removeValue(forKey: id) else { return false }
            bytes -= count
            if failed {
                closed = true
                pending.removeAll()
                bytes = 0
            }
            return failed
        }
        if notify { onFailure() }
    }
}
