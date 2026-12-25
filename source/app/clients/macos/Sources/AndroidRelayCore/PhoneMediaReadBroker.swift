import Foundation

actor PhoneMediaReadBroker {
    private struct Work {
        let id: UUID
        let task: Task<Void, Never>
        var consumers: [UUID: CheckedContinuation<Data, Error>]
    }
    private struct Waiting {
        let id: UUID, page: Int64, count: Int
        let continuation: CheckedContinuation<Data, Error>
    }
    private let source: @Sendable (Int64, Int) async throws -> Data
    private var active: [Int64: Work] = [:]
    private var queue: [Waiting] = []
    private var closed = false
    init(source: @escaping @Sendable (Int64, Int) async throws -> Data) { self.source = source }
    var pressure: (active: Int, queued: Int, consumers: Int) {
        (active.count, queue.count, queue.count + active.values.reduce(0, { $0 + $1.consumers.count }))
    }
    func read(page: Int64, count: Int) async throws -> Data {
        let consumer = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !closed else {
                    continuation.resume(throwing: PhoneMediaError.closed)
                    return
                }
                guard queue.count + active.values.reduce(0, { $0 + $1.consumers.count }) < 20 else {
                    continuation.resume(throwing: PhoneMediaError.busy)
                    return
                }
                if active[page]?.consumers.isEmpty == false {
                    active[page]?.consumers[consumer] = continuation
                } else if active.count < 4, active[page] == nil {
                    start(.init(id: consumer, page: page, count: count, continuation: continuation))
                } else {
                    guard queue.count < 16 else {
                        continuation.resume(throwing: PhoneMediaError.busy)
                        return
                    }
                    queue.append(.init(id: consumer, page: page, count: count, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(consumer) }
        }
    }
    private func start(_ waiting: Waiting) {
        let id = UUID()
        let page = waiting.page
        let count = waiting.count
        let source = source
        let task = Task {
            let result: Result<Data, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await source(page, count))
            } catch { result = .failure(error) }
            complete(page: page, id: id, result: result)
        }
        active[page] = .init(id: id, task: task, consumers: [waiting.id: waiting.continuation])
        let sharing = queue.filter { $0.page == page }
        queue.removeAll { $0.page == page }
        sharing.forEach { active[page]?.consumers[$0.id] = $0.continuation }
    }
    private func complete(page: Int64, id: UUID, result: Result<Data, Error>) {
        guard active[page]?.id == id, let old = active.removeValue(forKey: page) else { return }
        old.consumers.values.forEach { $0.resume(with: result) }
        drain()
    }
    private func cancel(_ consumer: UUID) {
        if let index = queue.firstIndex(where: { $0.id == consumer }) {
            queue.remove(at: index).continuation.resume(throwing: CancellationError())
            return
        }
        for page in Array(active.keys) {
            if let continuation = active[page]?.consumers.removeValue(forKey: consumer) {
                continuation.resume(throwing: CancellationError())
                if active[page]?.consumers.isEmpty == true { active[page]?.task.cancel() }
                return
            }
        }
    }
    private func drain() {
        guard !closed else { return }
        while active.count < 4, let index = queue.firstIndex(where: { active[$0.page] == nil }) {
            start(queue.remove(at: index))
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        active.values.forEach { work in
            work.task.cancel()
            work.consumers.values.forEach { $0.resume(throwing: PhoneMediaError.closed) }
        }
        active.removeAll()
        queue.forEach { $0.continuation.resume(throwing: PhoneMediaError.closed) }
        queue.removeAll()
    }
}
