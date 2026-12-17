import Foundation

@MainActor final class ClipboardImageCopyQueue {
    static let shared = ClipboardImageCopyQueue()
    private struct Pending {
        let ticket: UUID
        let decode: @Sendable () throws -> Data
        let continuation: CheckedContinuation<Data, Error>
    }
    private struct Running {
        let ticket: UUID
        let worker: Task<Data, Error>
        var continuation: CheckedContinuation<Data, Error>?
    }
    private var sequence: UInt64 = 0
    private var committedSequence: UInt64 = 0
    private var requests: [UUID: UInt64] = [:]
    private var running: Running?
    private var pending: Pending?

    func begin() -> UUID {
        sequence &+= 1
        let ticket = UUID()
        requests[ticket] = sequence
        return ticket
    }
    func isCurrent(_ ticket: UUID) -> Bool { requests[ticket].map { $0 >= committedSequence } ?? false }

    func cancel(_ ticket: UUID) {
        requests.removeValue(forKey: ticket)
        if running?.ticket == ticket {
            running?.worker.cancel()
            let continuation = running?.continuation
            running?.continuation = nil
            continuation?.resume(throwing: CancellationError())
        }
        if pending?.ticket == ticket {
            let continuation = pending?.continuation
            pending = nil
            continuation?.resume(throwing: CancellationError())
        }
    }

    func decode(_ ticket: UUID, operation: @escaping @Sendable () throws -> Data) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard isCurrent(ticket), !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let request = Pending(ticket: ticket, decode: operation, continuation: continuation)
                if running == nil {
                    launch(request)
                } else {
                    if let previous = pending {
                        guard let order = requests[ticket], let previousOrder = requests[previous.ticket],
                            order > previousOrder
                        else {
                            requests.removeValue(forKey: ticket)
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        cancel(previous.ticket)
                    }
                    pending = request
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(ticket) }
        }
    }

    private func launch(_ request: Pending) {
        guard isCurrent(request.ticket) else {
            request.continuation.resume(throwing: CancellationError())
            return
        }
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let bytes = try request.decode()
            try Task.checkCancellation()
            return bytes
        }
        running = Running(ticket: request.ticket, worker: worker, continuation: request.continuation)
        Task {
            let result = await worker.result
            finish(request.ticket, result: result)
        }
    }
    private func finish(_ ticket: UUID, result: Result<Data, Error>) {
        guard let completed = running, completed.ticket == ticket else { return }
        running = nil
        if let continuation = completed.continuation {
            if isCurrent(ticket), !completed.worker.isCancelled {
                if case .success = result, let order = requests[ticket] {
                    committedSequence = order
                    for older in requests.filter({ $0.value < order }).map(\.key) { cancel(older) }
                }
                continuation.resume(with: result)
            } else {
                continuation.resume(throwing: CancellationError())
            }
        }
        if let next = pending {
            pending = nil
            launch(next)
        }
    }
}
