import AndroidRelayCore
import Foundation

final class HelperInferenceWorkers: @unchecked Sendable {
    @TaskLocal static var current: Work?
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var suspensions = 0
    private var active = [UUID: Work]()

    final class Work: @unchecked Sendable {
        private let lock = NSLock()
        private let valid: @Sendable () -> Bool
        private let remove: @Sendable () -> Void
        private var revoked = false
        private var finished = false
        private var cancellations = [@Sendable () -> Void]()
        fileprivate init(valid: @escaping @Sendable () -> Bool, remove: @escaping @Sendable () -> Void) {
            self.valid = valid
            self.remove = remove
        }
        var cancelled: Bool { lock.withLock { revoked } || !valid() }
        func check() throws {
            try Task.checkCancellation()
            if cancelled { throw CancellationError() }
        }
        func attach(_ cancel: @escaping @Sendable () -> Void) {
            let stale = cancelled
            let invoke = lock.withLock {
                if stale || revoked { return true }
                if !finished { cancellations.append(cancel) }
                return false
            }
            if invoke { cancel() }
        }
        fileprivate func cancel() {
            let callbacks = lock.withLock {
                revoked = true
                let callbacks = cancellations
                cancellations.removeAll()
                return callbacks
            }
            callbacks.forEach { $0() }
        }
        func finish() {
            lock.withLock {
                finished = true
                cancellations.removeAll()
            }
            remove()
        }
    }

    func register() throws -> Work {
        try lock.withLock {
            guard suspensions == 0 else { throw HelperError.cancelled }
            let id = UUID()
            let epoch = generation
            let work = Work(
                valid: { [weak self] in
                    guard let self else { return false }
                    return self.lock.withLock { self.generation == epoch }
                },
                remove: { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { _ = self.active.removeValue(forKey: id) }
                })
            active[id] = work
            return work
        }
    }
    func beginCredentialChange() {
        let work = lock.withLock {
            suspensions += 1
            generation &+= 1
            return Array(active.values)
        }
        work.forEach { $0.cancel() }
    }
    func endCredentialChange() {
        lock.withLock {
            precondition(suspensions > 0)
            suspensions -= 1
        }
    }
}
