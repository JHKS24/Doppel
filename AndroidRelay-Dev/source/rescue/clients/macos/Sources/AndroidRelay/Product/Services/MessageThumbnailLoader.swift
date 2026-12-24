import Foundation

actor MessageThumbnailPermitPool {
    private var active = 0
    private var order: [UUID] = []
    private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
    let capacity: Int
    let pendingLimit: Int
    init(capacity: Int = 2, pendingLimit: Int = 32) {
        self.capacity = capacity
        self.pendingLimit = pendingLimit
    }
    var pendingCount: Int { pending.count }
    func acquire() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if active < capacity {
                active += 1
                return
            }
            guard pending.count < pendingLimit else { throw CocoaError(.coderValueNotFound) }
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                order.append(id)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }
    private func cancel(_ id: UUID) {
        order.removeAll { $0 == id }
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
    func release() {
        while !order.isEmpty {
            let id = order.removeFirst()
            if let next = pending.removeValue(forKey: id) {
                next.resume()
                return
            }
        }
        active -= 1
    }
}

@MainActor final class MessageThumbnailLoader {
    typealias Key = MessageThumbnailPipeline.Key
    private struct Entry {
        let value: MessageDecodedImage
        var access: UInt64
    }
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<MessageDecodedImage, Error>]
    }
    private var cache: [Key: Entry] = [:]
    private var flights: [Key: Flight] = [:]
    let gate = MessageThumbnailPermitPool()
    private var revision: UInt64 = 0
    private let byteLimit: Int
    private let countLimit: Int
    private(set) var cachedBytes = 0
    var cachedCount: Int { cache.count }
    var inFlightCount: Int { flights.count }
    init(byteLimit: Int = MessagePolicy.thumbnailCacheBytes, countLimit: Int = MessagePolicy.thumbnailCacheCount) {
        self.byteLimit = max(0, byteLimit)
        self.countLimit = max(0, countLimit)
    }
    func reset() {
        cache = [:]
        cachedBytes = 0
        cancelPending()
    }
    func cancelPending() {
        let old = flights
        flights = [:]
        for flight in old.values {
            flight.task.cancel()
            for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
    }
    func thumbnail(for key: Key, load: @escaping @MainActor () async throws -> Data) async throws -> MessageDecodedImage
    {
        try Task.checkCancellation()
        revision &+= 1
        if var entry = cache[key] {
            entry.access = revision
            cache[key] = entry
            return entry.value
        }
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if flights[key] != nil {
                    flights[key]?.waiters[waiter] = continuation
                    return
                }
                guard flights.count < 34 else {
                    continuation.resume(throwing: CocoaError(.coderValueNotFound))
                    return
                }
                let id = UUID()
                let task = Task { [weak self, gate] in
                    do {
                        try await gate.acquire()
                        let result: Result<MessageDecodedImage, Error>
                        do {
                            try Task.checkCancellation()
                            let data = try await load()
                            try Task.checkCancellation()
                            let decoded = try await Task.detached(priority: .utility) {
                                try MessageImageDecoder.decode(data, maximumPixels: MessagePolicy.thumbnailPixels)
                            }.value
                            try Task.checkCancellation()
                            result = .success(decoded)
                        } catch { result = .failure(error) }
                        await gate.release()
                        self?.finish(key, id: id, result: result)
                    } catch { self?.finish(key, id: id, result: .failure(error)) }
                }
                flights[key] = Flight(id: id, task: task, waiters: [waiter: continuation])
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(key, waiter: waiter) }
        }
    }
    private func cancel(_ key: Key, waiter: UUID) {
        guard var flight = flights[key] else { return }
        flight.waiters.removeValue(forKey: waiter)?.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flights.removeValue(forKey: key)
            flight.task.cancel()
        } else {
            flights[key] = flight
        }
    }
    private func finish(_ key: Key, id: UUID, result: Result<MessageDecodedImage, Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights.removeValue(forKey: key)
        if case .success(let value) = result, value.cost <= byteLimit, countLimit > 0 {
            while cachedBytes + value.cost > byteLimit || cache.count >= countLimit {
                guard let oldest = cache.min(by: { $0.value.access < $1.value.access })?.key,
                    let entry = cache.removeValue(forKey: oldest)
                else { break }
                cachedBytes -= entry.value.cost
            }
            revision &+= 1
            cache[key] = Entry(value: value, access: revision)
            cachedBytes += value.cost
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }
}
