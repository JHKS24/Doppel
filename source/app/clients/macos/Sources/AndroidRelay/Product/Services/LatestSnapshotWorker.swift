import Foundation

@MainActor final class LatestSnapshotWorker<Input: Sendable, Output: Sendable> {
    private struct Job {
        let input: Input
        let revision: UInt64
    }
    private let compute: @Sendable (Input) async throws -> Output
    private let apply: @MainActor (Output) -> Void
    private var revision: UInt64 = 0
    private var pending: Job?
    private var running: Task<Void, Never>?

    init(
        compute: @escaping @Sendable (Input) async throws -> Output,
        apply: @escaping @MainActor (Output) -> Void
    ) {
        self.compute = compute
        self.apply = apply
    }
    deinit { running?.cancel() }
    func submit(_ input: Input) {
        revision &+= 1
        pending = Job(input: input, revision: revision)
        startIfNeeded()
    }
    func cancel() {
        revision &+= 1
        pending = nil
        running?.cancel()
    }
    private func take() -> Job? {
        defer { pending = nil }
        return pending
    }
    private func startIfNeeded() {
        guard running == nil, pending != nil else { return }
        let compute = compute
        running = Task { [weak self] in
            while !Task.isCancelled, let job = self?.take() {
                do {
                    let output = try await compute(job.input)
                    if !Task.isCancelled, let self, revision == job.revision { apply(output) }
                } catch {
                }
            }
            self?.running = nil
            self?.startIfNeeded()
        }
    }
}
