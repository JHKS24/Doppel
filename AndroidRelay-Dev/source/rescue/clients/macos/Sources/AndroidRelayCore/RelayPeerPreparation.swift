import Foundation

struct RelayPeerCandidateCounts {
    private enum Kind: String, CaseIterable { case host, srflx, prflx, relay, unknown }
    private enum Transport: String, CaseIterable { case udp, tcp, unknown }
    private var counts: [Kind: Int] = [:]
    private var protocols: [Transport: Int] = [:]
    mutating func record(_ candidate: String) {
        let parts = candidate.split(whereSeparator: { $0.isWhitespace })
        let validShape = parts.count >= 8 && parts[6] == "typ"
        let kind =
            validShape
            ? Kind(rawValue: String(parts[7])) ?? .unknown : .unknown
        let transport =
            validShape
            ? Transport(rawValue: parts[2].lowercased()) ?? .unknown : .unknown
        counts[kind] = min(1_000_000, (counts[kind] ?? 0) + 1)
        protocols[transport] = min(1_000_000, (protocols[transport] ?? 0) + 1)
    }
    func fields(prefix: String) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: Kind.allCases.map {
                (prefix + $0.rawValue + "Count", String(counts[$0] ?? 0))
            }
                + Transport.allCases.map {
                    (prefix + "protocol_" + $0.rawValue + "Count", String(protocols[$0] ?? 0))
                })
    }
}

struct RelayPeerExpiryGate {
    private var expiredEpoch: String?
    func permitsReady(_ epoch: String) -> Bool { expiredEpoch != epoch }
    mutating func claimTimeout(_ epoch: String, alreadyReady: Bool) -> Bool {
        guard !alreadyReady, expiredEpoch != epoch else { return false }
        expiredEpoch = epoch
        return true
    }
    mutating func reset() { expiredEpoch = nil }
}

final class RelayPeerPreparation: @unchecked Sendable {
    static let nativeFailureSeconds: TimeInterval = 15
    static func boundedSeconds(_ requested: TimeInterval) -> TimeInterval {
        requested.isFinite ? min(20, max(0, requested)) : 0
    }
    private struct Entry {
        let id: UUID
        var task: Task<Void, Never>?
        var consumers: [UUID: CheckedContinuation<RelayWebSocketClient.PeerEligibility, Error>]
    }
    private let lock = NSLock()
    private var current: Entry?
    var pendingConsumers: Int { lock.withLock { current?.consumers.count ?? 0 } }

    func run(_ operation: @escaping @Sendable () async throws -> RelayWebSocketClient.PeerEligibility)
        async throws -> RelayWebSocketClient.PeerEligibility
    {
        let consumer = UUID()
        let result: RelayWebSocketClient.PeerEligibility = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<RelayWebSocketClient.PeerEligibility, Error>) in
                lock.withLock {
                    guard !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if current != nil {
                        current?.consumers[consumer] = continuation
                        return
                    }
                    let id = UUID()
                    current = Entry(id: id, task: nil, consumers: [consumer: continuation])
                    current?.task = Task<Void, Never> {
                        let result: Result<RelayWebSocketClient.PeerEligibility, Error>
                        do {
                            try Task.checkCancellation()
                            let value = try await operation()
                            try Task.checkCancellation()
                            result = .success(value)
                        } catch { result = .failure(error) }
                        self.complete(id, result: result)
                    }
                }
            }
        } onCancel: {
            let pending = self.lock.withLock { self.current?.consumers.removeValue(forKey: consumer) }
            pending?.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
        return result
    }

    private func complete(_ id: UUID, result: Result<RelayWebSocketClient.PeerEligibility, Error>) {
        let pending = lock.withLock {
            guard current?.id == id else {
                return [] as [CheckedContinuation<RelayWebSocketClient.PeerEligibility, Error>]
            }
            let pending = Array(current!.consumers.values)
            current = nil
            return pending
        }
        pending.forEach { $0.resume(with: result) }
    }

    func cancel() {
        let old = lock.withLock {
            let old = current
            current = nil
            return old
        }
        old?.task?.cancel()
        old?.consumers.values.forEach { $0.resume(throwing: CancellationError()) }
    }
}
