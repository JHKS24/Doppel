import Foundation

@MainActor final class NotificationIconJobs {
    struct Key: Hashable {
        let generation: UUID
        let owner: String
        let sourceDevice: String
        private(set) var profile: String?
        let package: String
        private(set) var revision: String
        private(set) var isLegacy = false
        init(generation: UUID, owner: String, sourceDevice: String, profile: String?, package: String, revision: String)
        {
            self.generation = generation
            self.owner = owner
            self.sourceDevice = sourceDevice
            self.profile = profile
            self.package = package
            self.revision = revision
        }
        var legacy: Self {
            var value = self
            value.profile = nil
            value.revision = ""
            value.isLegacy = true
            return value
        }
    }
    struct Load {
        let key: Key
        let isCurrent: @MainActor () -> Bool
        let provider: @MainActor () async -> Data?
    }
    private struct Job {
        let id: UUID
        let deadline: ContinuousClock.Instant
        let task: Task<Data?, Never>
    }
    private var epoch = UUID()
    private var active: [Key: Job] = [:]
    private var legacy: [Key: Job] = [:]
    private var pending: [Key: Load] = [:]
    private var cache: [Key: Data] = [:]
    private var failures: [Key: Date] = [:]
    private let budget: Duration
    private let now: () -> ContinuousClock.Instant
    private let date: () -> Date
    private let wait: (Task<Data?, Never>, Duration) async -> Data?
    private let onAvailable: (Key) -> Void
    init(
        budget: Duration = .milliseconds(150), now: @escaping () -> ContinuousClock.Instant = { .now },
        date: @escaping () -> Date = { Date() },
        wait: @escaping (Task<Data?, Never>, Duration) async -> Data? = {
            await NotificationIconBudgetWaiter.value($0, budget: $1)
        },
        onAvailable: @escaping (Key) -> Void = { _ in }
    ) {
        self.budget = budget
        self.now = now
        self.date = date
        self.wait = wait
        self.onAvailable = onAvailable
    }
    func cached(for key: Key) -> Data? { cache[key] }
    func hasWorkOrCached(for key: Key) -> Bool {
        cache[key] != nil || active[key] != nil || legacy[key] != nil || pending[key] != nil
    }
    func value(for load: Load) async -> Data? {
        guard !load.key.isLegacy, load.isCurrent(), !Task.isCancelled else { return nil }
        if let cached = cache[load.key] { return cached }
        guard let job = active[load.key] ?? start(load) else { return nil }
        let remaining = now().duration(to: job.deadline)
        guard remaining > .zero else { return nil }
        let capturedEpoch = epoch
        let value = await wait(job.task, remaining)
        guard capturedEpoch == epoch, load.isCurrent(), !Task.isCancelled else { return nil }
        return value
    }
    func warmLegacy(_ load: Load) {
        guard load.key.isLegacy, load.isCurrent(), cache[load.key] == nil, legacy[load.key] == nil, legacy.count < 4
        else { return }
        _ = launch(load)
    }
    func warmSource(_ load: Load) {
        guard !load.key.isLegacy, load.isCurrent(), cache[load.key] == nil, active[load.key] == nil else { return }
        _ = start(load)
    }
    isolated deinit {
        active.values.forEach { $0.task.cancel() }
        legacy.values.forEach { $0.task.cancel() }
    }
    func invalidate() {
        epoch = UUID()
        active.values.forEach { $0.task.cancel() }
        legacy.values.forEach { $0.task.cancel() }
        active = [:]
        legacy = [:]
        pending = [:]
        cache = [:]
        failures = [:]
    }
    private func start(_ load: Load) -> Job? {
        guard load.isCurrent(), failures[load.key].map({ $0 <= date() }) ?? true else { return nil }
        guard active.count < 4 else {
            if pending.count < 128 || pending[load.key] != nil { pending[load.key] = load }
            return nil
        }
        pending[load.key] = nil
        return launch(load)
    }
    private func launch(_ load: Load) -> Job {
        let capturedEpoch = epoch
        let id = UUID()
        let key = load.key
        let task = Task { [weak self] () -> Data? in
            defer { self?.finish(key: key, epoch: capturedEpoch, job: id) }
            guard !Task.isCancelled, load.isCurrent(), self?.epoch == capturedEpoch,
                (key.isLegacy ? self?.legacy[key]?.id : self?.active[key]?.id) == id
            else { return nil }
            let bytes = await load.provider()
            guard let self, self.epoch == capturedEpoch,
                (key.isLegacy ? self.legacy[key]?.id : self.active[key]?.id) == id
            else { return nil }
            guard !Task.isCancelled, load.isCurrent() else { return nil }
            let valid =
                bytes.map { key.isLegacy ? $0.count <= 262_144 : NotificationCustomizationStore.validPNG($0) } ?? false
            if valid, let bytes {
                if self.cache.count >= 128, self.cache[key] == nil, let old = self.cache.keys.first {
                    self.cache[old] = nil
                }
                self.cache[key] = bytes
                if !key.isLegacy { self.onAvailable(key) }
                return bytes
            }
            if !key.isLegacy {
                if self.failures.count >= 128, self.failures[key] == nil, let old = self.failures.keys.first {
                    self.failures[old] = nil
                }
                self.failures[key] = self.date().addingTimeInterval(30)
            }
            return nil
        }
        let job = Job(id: id, deadline: now() + budget, task: task)
        if key.isLegacy { legacy[key] = job } else { active[key] = job }
        return job
    }
    private func finish(key: Key, epoch capturedEpoch: UUID, job id: UUID) {
        guard epoch == capturedEpoch, (key.isLegacy ? legacy[key]?.id : active[key]?.id) == id else { return }
        if key.isLegacy {
            legacy[key] = nil
        } else {
            active[key] = nil
            pump()
        }
    }
    private func pump() {
        while active.count < 4, let key = pending.keys.first, let next = pending.removeValue(forKey: key) {
            _ = start(next)
        }
    }
}
