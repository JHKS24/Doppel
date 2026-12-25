import Foundation

public final class RelayCapacitySignal: @unchecked Sendable {
    private let lock = NSLock()
    private var revisions: [Int32: UInt64] = [:]
    private var waiters: [UUID: (Int32, CheckedContinuation<Void, Error>)] = [:]
    private var closed = false
    public init() {}
    public func revision(_ lane: Int32) -> UInt64 { lock.withLock { revisions[lane] ?? 0 } }
    public func signal(_ lane: Int32) {
        let ready = lock.withLock {
            revisions[lane, default: 0] &+= 1
            let ready = waiters.filter { $0.value.0 == lane }
            ready.keys.forEach { waiters[$0] = nil }
            return ready.values.map { $0.1 }
        }
        ready.forEach { $0.resume() }
    }
    private func fail(_ id: UUID, error: Error) {
        lock.withLock { waiters.removeValue(forKey: id) }?.1.resume(throwing: error)
    }
    public func wait(lane: Int32, after revision: UInt64, timeout: TimeInterval = 1) async throws {
        let id = UUID()
        let started = V2MonotonicClock.now()
        let budget = max(0.01, timeout)
        let deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(budget)) } catch { return }
            self?.fail(id, error: CommandRunnerError.timeout)
        }
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if closed {
                    lock.unlock()
                    continuation.resume(throwing: RelayWebSocketError.peerUnavailable)
                } else if revisions[lane, default: 0] != revision {
                    lock.unlock()
                    continuation.resume()
                } else if V2MonotonicClock.now() - started >= budget {
                    lock.unlock()
                    continuation.resume(throwing: CommandRunnerError.timeout)
                } else {
                    waiters[id] = (lane, continuation)
                    lock.unlock()
                }
            }
        } onCancel: {
            self.fail(id, error: CancellationError())
        }
    }
    func waitForChange(lane: Int32, after revision: UInt64) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if closed {
                    lock.unlock()
                    continuation.resume(throwing: RelayWebSocketError.peerUnavailable)
                } else if revisions[lane, default: 0] != revision {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters[id] = (lane, continuation)
                    lock.unlock()
                }
            }
        } onCancel: {
            self.fail(id, error: CancellationError())
        }
    }
    public func close() {
        let pending = lock.withLock {
            closed = true
            let old = waiters
            waiters.removeAll()
            return old
        }
        pending.values.forEach { $0.1.resume(throwing: RelayWebSocketError.peerUnavailable) }
    }
}

public actor RelaySendTurns {
    private var active = false
    private var waiters: [Int32: [(UUID, CheckedContinuation<Void, Error>)]] = [:]
    private var failure: Error?
    public init() {}
    public func acquire(_ lane: Int32) async throws {
        try Task.checkCancellation()
        if let failure { throw failure }
        if !active {
            active = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[lane, default: []].append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(lane, id: id, error: CancellationError()) }
        }
    }
    private func cancel(_ lane: Int32, id: UUID, error: Error) {
        guard let index = waiters[lane]?.firstIndex(where: { $0.0 == id }) else { return }
        waiters[lane]?.remove(at: index).1.resume(throwing: error)
        if waiters[lane]?.isEmpty == true { waiters[lane] = nil }
    }
    public func release(_ lane: Int32) {
        if let next = waiters.keys.min() {
            waiters[next]?.removeFirst().1.resume()
            if waiters[next]?.isEmpty == true { waiters[next] = nil }
        } else {
            active = false
        }
    }
    func close(_ error: Error) {
        failure = error
        let old = waiters
        waiters.removeAll()
        old.values.flatMap { $0 }.forEach { $0.1.resume(throwing: error) }
    }
}

enum RelayTrafficLane: Int32, CaseIterable, Sendable {
    case inputControl, screenAudio, requestsEvents, bulk

    init(_ kind: V2RecordKind) {
        switch kind {
        case .screenData: self = .screenAudio
        case .bulk, .transferControl: self = .bulk
        case .productRequest, .snapshot, .event, .diagnostic: self = .requestsEvents
        default: self = .inputControl
        }
    }

    static func frame(_ bytes: Data) -> Self {
        guard bytes.count >= 8, bytes.starts(with: [65, 82, 86, 50]),
            let kind = V2RecordKind(rawValue: bytes[bytes.startIndex + 7])
        else { return .inputControl }
        return Self(kind)
    }
}

final class RelayLaneWorkers: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity = RelayCapacitySignal()
    private let maximumCount: Int, maximumBytes: Int
    private var queues: [RelayTrafficLane: RelayFIFO<(Int, @Sendable () async -> Void)>] = [:]
    private var bytes: [RelayTrafficLane: Int] = [:]
    private var workers: [RelayTrafficLane: Task<Void, Never>] = [:]
    private var closed = false
    init(maximumCount: Int = 64, maximumBytes: Int = 2 * 1024 * 1024) {
        precondition(maximumCount > 0 && maximumBytes > 0)
        self.maximumCount = maximumCount
        self.maximumBytes = maximumBytes
    }
    func queuedCount(_ lane: RelayTrafficLane) -> Int { lock.withLock { queues[lane]?.count ?? 0 } }
    func enqueue(
        _ lane: RelayTrafficLane, bytes size: Int = 1024,
        _ operation: @escaping @Sendable () async -> Void
    ) async throws {
        guard size >= 0, size <= maximumBytes else { throw V2Error.size }
        while true {
            try Task.checkCancellation()
            let revision = capacity.revision(lane.rawValue)
            let accepted = try lock.withLock {
                if closed { throw RelayWebSocketError.notConnected }
                guard (queues[lane]?.count ?? 0) < maximumCount,
                    bytes[lane, default: 0] <= maximumBytes - size
                else { return false }
                queues[lane, default: .init()].append((size, operation))
                bytes[lane, default: 0] += size
                if workers[lane] == nil {
                    workers[lane] = Task { [weak self] in
                        while !Task.isCancelled, let operation = self?.take(lane) { await operation() }
                    }
                }
                return true
            }
            if accepted { return }
            try await capacity.waitForChange(lane: lane.rawValue, after: revision)
        }
    }
    private func take(_ lane: RelayTrafficLane) -> (@Sendable () async -> Void)? {
        let next = lock.withLock { () -> (@Sendable () async -> Void)? in
            guard !closed, queues[lane]?.isEmpty == false else {
                workers[lane] = nil
                return nil
            }
            let next = queues[lane]!.removeFirst()
            bytes[lane, default: 0] -= next.0
            return next.1
        }
        capacity.signal(lane.rawValue)
        return next
    }
    func close() {
        let old = lock.withLock {
            closed = true
            queues.removeAll()
            bytes.removeAll()
            let old = workers
            workers.removeAll()
            return old
        }
        capacity.close()
        old.values.forEach { $0.cancel() }
    }
}

final class RelayPriorityWriter: Sendable {
    private let turns = RelaySendTurns()
    func write<T: Sendable>(
        _ lane: RelayTrafficLane,
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await turns.acquire(lane.rawValue)
        do {
            try Task.checkCancellation()
            let result = try await operation()
            await turns.release(lane.rawValue)
            return result
        } catch {
            await turns.release(lane.rawValue)
            throw error
        }
    }
    func close(_ error: Error) async { await turns.close(error) }
}

final class RelayDeliveryQueue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var queues: [RelayTrafficLane: RelayFIFO<Value>] = [:]
    private var waiters: [(UUID, CheckedContinuation<Value, Error>)] = []
    private var failure: Error?
    var isFinished: Bool { lock.withLock { failure != nil } }
    func offer(_ value: Value, lane: RelayTrafficLane = .requestsEvents) {
        let waiter = lock.withLock { () -> CheckedContinuation<Value, Error>? in
            guard failure == nil else { return nil }
            if !waiters.isEmpty { return waiters.removeFirst().1 }
            queues[lane, default: .init()].append(value)
            return nil
        }
        waiter?.resume(returning: value)
    }
    func next() async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if let lane = RelayTrafficLane.allCases.first(where: { queues[$0]?.isEmpty == false }),
                    let value = queues[lane]?.removeFirst()
                {
                    lock.unlock()
                    continuation.resume(returning: value)
                } else if let failure {
                    lock.unlock()
                    continuation.resume(throwing: failure)
                } else {
                    waiters.append((id, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            self.cancel(id)
        }
    }
    private func cancel(_ id: UUID) {
        let waiter = lock.withLock { () -> CheckedContinuation<Value, Error>? in
            guard let index = waiters.firstIndex(where: { $0.0 == id }) else { return nil }
            return waiters.remove(at: index).1
        }
        waiter?.resume(throwing: CancellationError())
    }
    func finish(_ error: Error) {
        let old = lock.withLock {
            if failure == nil { failure = error }
            let old = waiters
            waiters.removeAll()
            return old
        }
        old.forEach { $0.1.resume(throwing: error) }
    }
}
