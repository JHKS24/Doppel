import Foundation

public func withOperationDeadline<Value: Sendable>(
    timeout: Duration,
    onExit: (@Sendable () async -> Void)? = nil,
    operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await OperationDeadline.run(timeout: timeout, onExit: onExit, body: operation)
}

private final class OperationDeadline<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var result: Result<Value, Error>?
    private var operation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    static func run(
        timeout: Duration, onExit: (@Sendable () async -> Void)?,
        body: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let gate = OperationDeadline()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let early = gate.lock.withLock { () -> Result<Value, Error>? in
                    if let result = gate.result { return result }
                    gate.continuation = continuation
                    return nil
                }
                if let early {
                    if let onExit { Task { await onExit() } }
                    continuation.resume(with: early)
                    return
                }
                let operation = Task {
                    let value: Result<Value, Error>
                    do {
                        guard timeout > .zero else { throw V2Error.expired }
                        guard gate.lock.withLock({ gate.result == nil }) else { throw CancellationError() }
                        try Task.checkCancellation()
                        value = .success(try await body())
                    } catch { value = .failure(error) }
                    await onExit?()
                    gate.finish(value)
                }
                let timer = Task {
                    do {
                        try await Task.sleep(for: max(timeout, .zero))
                        gate.finish(.failure(V2Error.expired))
                    } catch {}
                }
                let complete = gate.lock.withLock {
                    gate.operation = operation
                    gate.timer = timer
                    return gate.result != nil
                }
                if complete {
                    operation.cancel()
                    timer.cancel()
                }
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }
    private func finish(_ value: Result<Value, Error>) {
        let detached = lock.withLock {
            () -> (CheckedContinuation<Value, Error>?, Task<Void, Never>?, Task<Void, Never>?)? in
            guard result == nil else { return nil }
            result = value
            let detached = (continuation, operation, timer)
            continuation = nil
            operation = nil
            timer = nil
            return detached
        }
        guard let detached else { return }
        detached.1?.cancel()
        detached.2?.cancel()
        detached.0?.resume(with: value)
    }
}
