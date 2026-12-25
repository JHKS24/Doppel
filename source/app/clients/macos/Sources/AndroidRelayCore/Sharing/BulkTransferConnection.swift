import Foundation

public enum BulkTransferError: Error, Equatable, Sendable {
    case remote(V2ErrorCode), timedOut, paused, checking(String), cancellationPending(String), cancelled,
        invalidAcknowledgement, sourceChanged
}

public final class BulkTransferRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: (String, BulkTransferInbox)] = [:]
    public init() {}
    public func register(_ id: String, route: String) throws -> BulkTransferInbox {
        try lock.withLock {
            guard routes[id] == nil else { throw V2Error.busy }
            let inbox = BulkTransferInbox()
            routes[id] = (route, inbox)
            return inbox
        }
    }
    public func remove(_ id: String, inbox: BulkTransferInbox) {
        lock.withLock { if routes[id]?.1 === inbox { routes[id] = nil } }
        inbox.fail(BulkTransferError.paused)
    }
    public func close(route: String? = nil) {
        guard route == nil else { return }
        let old = lock.withLock {
            let old = routes
            routes.removeAll()
            return old
        }
        old.values.forEach { $0.1.fail(BulkTransferError.paused) }
    }
    @discardableResult public func receive(_ record: V2OpenedRecord, route: String) throws -> Bool {
        let id: String
        switch record.message {
        case let value as V2TransferStatus: id = value.transferID
        case let value as V2TransferAck: id = value.transferID
        case let value as V2TransferOffer: id = value.transferID
        case let value as V2Failure:
            guard let requestID = value.requestID else { return false }
            id = requestID
        default:
            guard record.kind == .bulk else { return false }
            id = try V2BulkHeader.decodeRecord(record.plaintext).0.transferID
        }
        guard let entry = lock.withLock({ routes[id] }) else {
            return record.kind == .bulk || record.kind == .transferControl
        }
        if let error = record.message as? V2Failure {
            entry.1.fail(BulkTransferError.remote(error.code))
        } else {
            entry.1.offer(record)
        }
        return true
    }
}

public final class BulkTransferInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [V2OpenedRecord] = []
    private var bytes = 0
    private var failure: Error?
    private var waiters: [(UUID, CheckedContinuation<V2OpenedRecord, Error>)] = []
    public init() {}
    public func offer(_ record: V2OpenedRecord) {
        lock.lock()
        guard failure == nil else {
            lock.unlock()
            return
        }
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            lock.unlock()
            waiter.1.resume(returning: record)
            return
        }
        guard records.count < 24, bytes + record.plaintext.count <= 262_144 + 8 * 64 + 16_384 else {
            lock.unlock()
            fail(V2Error.size)
            return
        }
        records.append(record)
        bytes += record.plaintext.count
        lock.unlock()
    }
    public func fail(_ error: Error) {
        lock.lock()
        failure = error
        records.removeAll()
        bytes = 0
        let old = waiters
        waiters.removeAll()
        lock.unlock()
        old.forEach { $0.1.resume(throwing: error) }
    }
    func prepend(_ values: [V2OpenedRecord]) throws {
        guard !values.isEmpty else { return }
        lock.lock()
        if let failure {
            lock.unlock()
            throw failure
        }
        let added = values.reduce(0) { $0 + $1.plaintext.count }
        guard records.count + values.count <= 24, bytes + added <= 262_144 + 8 * 64 + 16_384 else {
            lock.unlock()
            fail(V2Error.size)
            throw V2Error.size
        }
        records.insert(contentsOf: values, at: 0)
        bytes += added
        lock.unlock()
    }
    private func timeout(_ id: UUID, error: Error) {
        lock.lock()
        let old = waiters.firstIndex(where: { $0.0 == id }).map { waiters.remove(at: $0) }
        lock.unlock()
        old?.1.resume(throwing: error)
    }
    public func next(timeout: TimeInterval = 10) async throws -> V2OpenedRecord {
        let id = UUID()
        let deadline = ContinuousClock.now.advanced(by: .seconds(max(0, timeout)))
        let timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.timeout(id, error: BulkTransferError.timedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let failure {
                    lock.unlock()
                    continuation.resume(throwing: failure)
                } else if !records.isEmpty {
                    let value = records.removeFirst()
                    bytes -= value.plaintext.count
                    lock.unlock()
                    continuation.resume(returning: value)
                } else if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if ContinuousClock.now >= deadline {
                    lock.unlock()
                    continuation.resume(throwing: BulkTransferError.timedOut)
                } else {
                    waiters.append((id, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            self.timeout(id, error: CancellationError())
        }
    }
}

public struct BulkTransferConnection: Sendable {
    public let transport: V2Transport
    public let inbox: BulkTransferInbox
    public let send: @Sendable (Data, V2RecordKind) async throws -> Void
    public let close: @Sendable () -> Void
    public init(
        transport: V2Transport, inbox: BulkTransferInbox,
        send: @escaping @Sendable (Data, V2RecordKind) async throws -> Void, close: @escaping @Sendable () -> Void
    ) {
        self.transport = transport
        self.inbox = inbox
        self.send = send
        self.close = close
    }
    public func control<T: V2Wire>(_ value: T) async throws { try await send(V2JSON.encode(value), .transferControl) }
    public func status<T: V2Wire>(_ value: T, excludingBindingID: String? = nil) async throws -> V2TransferStatus {
        do {
            return try await withOperationDeadline(timeout: .seconds(10)) {
                try await statusResponse(value, excludingBindingID: excludingBindingID)
            }
        } catch V2Error.expired { throw BulkTransferError.timedOut }
    }
    private func statusResponse<T: V2Wire>(_ value: T, excludingBindingID: String?) async throws -> V2TransferStatus {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        try await control(value)
        var earlyData: [V2OpenedRecord] = []
        var ignoredReceipts = 0
        while true {
            guard ContinuousClock.now < deadline else { throw BulkTransferError.timedOut }
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let next = try await inbox.next(timeout: Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
            if let result = next.message as? V2TransferStatus {
                let unboundBeforeResume =
                    value is V2TransferResume && result.bindingID == nil
                    && [.offered, .paused].contains(result.state)
                if unboundBeforeResume || (excludingBindingID != nil && result.bindingID == excludingBindingID) {
                    guard ignoredReceipts < 24 else { throw BulkTransferError.invalidAcknowledgement }
                    ignoredReceipts += 1
                    continue
                }
                try inbox.prepend(earlyData)
                return result
            }
            if next.kind == .bulk {
                guard earlyData.count < 8 else { throw V2Error.size }
                earlyData.append(next)
                continue
            }
            if !(next.message is V2TransferAck) { throw V2Error.invalid }
            guard ignoredReceipts < 24 else { throw BulkTransferError.invalidAcknowledgement }
            ignoredReceipts += 1
        }
    }
}
