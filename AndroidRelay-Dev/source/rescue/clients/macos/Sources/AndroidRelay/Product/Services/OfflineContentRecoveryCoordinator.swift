import Foundation

@MainActor final class OfflineContentRecoveryCoordinator {
    let now: () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var wake: (id: UUID, date: Date, task: Task<Void, Never>)?
    private var automaticUpdate: UUID?
    private var catalogSuccesses: [String: Date] = [:]
    private struct Hydration: Equatable {
        let id: UUID
        let device: String
        let epoch: UUID
    }
    private var hydration: Hydration?
    private var hydrationRetry: (device: String, epoch: UUID, date: Date)?
    init(
        now: @escaping () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.now = now
        self.sleep = sleep
    }
    deinit { wake?.task.cancel() }
    var hasScheduledAutomaticUpdate: Bool { automaticUpdate != nil }
    func beginAutomaticUpdate() -> UUID {
        let id = UUID()
        automaticUpdate = id
        return id
    }
    @discardableResult func finishAutomaticUpdate(_ id: UUID) -> Bool {
        guard automaticUpdate == id else { return false }
        automaticUpdate = nil
        return true
    }
    func invalidate() {
        schedule(at: nil, action: {})
        automaticUpdate = nil
        hydration = nil
        hydrationRetry = nil
        catalogSuccesses = [:]
    }
    func catalogIsDue(_ kind: String, userInitiated: Bool) -> Bool {
        userInitiated || now().timeIntervalSince(catalogSuccesses[kind] ?? .distantPast) >= 300
    }
    func catalogSucceeded(_ kind: String) { catalogSuccesses[kind] = now() }
    func automaticUpdateIsDue(key: String, previousKey: String?, retryAfter: Date, catalogUpdatedAt: Date) -> Bool {
        now() >= retryAfter && (key != previousKey || now().timeIntervalSince(catalogUpdatedAt) >= 300)
    }
    func nextAutomaticWake(retryAfter: Date, catalogUpdatedAt: Date, retryPending: Bool) -> Date {
        retryPending ? max(retryAfter, now()) : max(catalogUpdatedAt.addingTimeInterval(300), now())
    }
    func automaticWakeIsDue(
        permitted: Bool, updating: Bool, retryPending: Bool,
        retryAfter: Date, catalogUpdatedAt: Date
    ) -> Bool {
        guard permitted, !updating, !hasScheduledAutomaticUpdate else { return false }
        return now() >= retryAfter && (retryPending || now().timeIntervalSince(catalogUpdatedAt) >= 300)
    }
    func restorationRetry(device: String, epoch: UUID) -> Date? {
        guard hydration?.device != device || hydration?.epoch != epoch,
            let retry = hydrationRetry, retry.device == device, retry.epoch == epoch
        else { return nil }
        return retry.date
    }
    func schedule(at date: Date?, action: @escaping @MainActor () async -> Void) {
        if let date, wake?.date == date { return }
        wake?.task.cancel()
        wake = nil
        guard let date else { return }
        let id = UUID()
        let delay = max(0, date.timeIntervalSince(now()))
        let sleep = sleep
        let task = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard let self, !Task.isCancelled, self.wake?.id == id else { return }
            self.wake = nil
            await action()
        }
        wake = (id, date, task)
    }
    func restore(
        device: String, epoch: UUID, current: @escaping @MainActor () -> Bool,
        load: @escaping @MainActor () async throws -> OfflineContentSnapshot?,
        publish: @escaping @MainActor (OfflineContentSnapshot?) async -> Void,
        failed: @escaping @MainActor () -> Void
    ) async {
        guard current(), !Task.isCancelled else { return }
        if let hydration, hydration.device == device, hydration.epoch == epoch { return }
        if let retry = restorationRetry(device: device, epoch: epoch), now() < retry { return }
        let claim = Hydration(id: UUID(), device: device, epoch: epoch)
        hydration = claim
        defer { if hydration == claim { hydration = nil } }
        do {
            let snapshot = try await load()
            guard hydration == claim, current(), !Task.isCancelled else { return }
            hydrationRetry = nil
            await publish(snapshot)
        } catch {
            guard hydration == claim, current(), !Task.isCancelled else { return }
            hydrationRetry = (device, epoch, now().addingTimeInterval(30))
            failed()
        }
    }
}
