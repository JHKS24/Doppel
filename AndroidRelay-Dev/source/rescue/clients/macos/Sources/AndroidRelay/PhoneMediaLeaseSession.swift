import AndroidRelayCore
import Foundation

@MainActor final class PhoneMediaLeaseSession {
    private let original: PhoneMediaLease
    private let authorized: @MainActor () -> Bool
    private let now: @MainActor () -> TimeInterval
    private let reopen: @MainActor (String) async throws -> PhoneMediaLease
    private let readRange: @MainActor (PhoneMediaLease, Int64, Int) async throws -> Data
    private let release: @MainActor (String) -> Void
    private var current: PhoneMediaLease
    private var lastActivity: TimeInterval
    private var renewal: (id: String, task: Task<PhoneMediaLease, Error>)?
    private var readers: [String: Int] = [:]
    private var retired = Set<String>()
    private var closed = false
    private let renewAfter: TimeInterval = 110

    init(
        lease: PhoneMediaLease, openedAt: TimeInterval, authorized: @escaping @MainActor () -> Bool,
        now: @escaping @MainActor () -> TimeInterval,
        reopen: @escaping @MainActor (String) async throws -> PhoneMediaLease,
        read: @escaping @MainActor (PhoneMediaLease, Int64, Int) async throws -> Data,
        release: @escaping @MainActor (String) -> Void
    ) {
        original = lease
        current = lease
        lastActivity = openedAt
        self.authorized = authorized
        self.now = now
        self.reopen = reopen
        readRange = read
        self.release = release
    }

    private func checkCurrent() throws {
        guard !closed else { throw PhoneMediaError.closed }
        guard authorized() else { throw PhoneMediaError.routeChanged }
        try Task.checkCancellation()
    }

    func read(offset: Int64, count: Int) async throws -> Data {
        do { return try await readOnce(offset: offset, count: count) } catch {
            guard Self.retryable(error) else { throw error }
            try checkCurrent()
            return try await readOnce(offset: offset, count: count)
        }
    }

    private static func retryable(_ error: any Error) -> Bool {
        switch error {
        case PhoneMediaError.busy, GatewayError.timedOut, GatewayError.rejected(.busy),
            ProductError.remote("busy"), ProductError.remote("timeout"), CommandRunnerError.timeout:
            return true
        default: return false
        }
    }

    private func readOnce(offset: Int64, count: Int) async throws -> Data {
        let lease: PhoneMediaLease
        do {
            try checkCurrent()
            lease = try await readyLease()
            try checkCurrent()
        } catch {
            if !(error is CancellationError), !Self.retryable(error) { close() }
            throw error
        }
        let started = now()
        readers[lease.leaseID, default: 0] += 1
        defer {
            readers[lease.leaseID, default: 1] -= 1
            if readers[lease.leaseID] == 0 {
                readers.removeValue(forKey: lease.leaseID)
                if retired.remove(lease.leaseID) != nil { release(lease.leaseID) }
            }
        }
        do {
            let bytes = try await readRange(lease, offset, count)
            try checkCurrent()
            lastActivity = max(lastActivity, started)
            return bytes
        } catch {
            if !(error is CancellationError), !Self.retryable(error) { close() }
            throw error
        }
    }

    private func readyLease() async throws -> PhoneMediaLease {
        if let renewal { return try await renewal.task.value }
        guard now() - lastActivity >= renewAfter else { return current }
        guard retired.isEmpty else { throw PhoneMediaError.busy }
        let id = UUID().uuidString
        let task = Task { [self] in
            let started = now()
            defer { if renewal?.id == id { renewal = nil } }
            do {
                try checkCurrent()
                let next = try await reopen(id)
                try checkCurrent()
                try next.validate()
                guard next.leaseID == id, next.revision == original.revision,
                    next.size == original.size, next.mime == original.mime
                else { throw PhoneMediaError.sourceChanged }
                let old = current
                current = next
                lastActivity = started
                if readers[old.leaseID] == nil { release(old.leaseID) } else { retired.insert(old.leaseID) }
                return next
            } catch {
                release(id)
                throw error
            }
        }
        renewal = (id, task)
        return try await task.value
    }

    func close() {
        guard !closed else { return }
        closed = true
        renewal?.task.cancel()
        var ids = retired.union(readers.keys)
        ids.insert(current.leaseID)
        if let renewal { ids.insert(renewal.id) }
        retired.removeAll()
        ids.forEach(release)
    }
}
