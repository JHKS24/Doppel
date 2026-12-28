import AndroidRelayCore
import Foundation

enum AutomaticReadExecution {
    static func publish<T>(_ body: () -> T) -> T {
        $maximumRetries.withValue(nil) {
            $prefetch.withValue(false) {
                $purpose.withValue(nil) {
                    $scope.withValue("") { RequestFailureContext.$current.withValue(nil, operation: body) }
                }
            }
        }
    }
    @TaskLocal static var maximumRetries: Int?
    @TaskLocal static var prefetch = false
    @TaskLocal static var scope = ""
    @TaskLocal static var purpose: (@MainActor @Sendable () -> Bool)?
}

@MainActor final class AutomaticReadCoordinator {
    enum Lane: CaseIterable { case product, notifications, catalog, interactive, file, control }
    enum Priority: Int { case screen = 0, prefetch = 1 }
    private struct Key: Hashable {
        let demand: String, scope: String, purposeScope: String
        let transport: ProductConnectionMode
    }
    private final class Job {
        let id = UUID(), key: Key, lane: Lane, started: TimeInterval
        var priority: Priority
        struct Waiter {
            let continuation: CheckedContinuation<any Sendable, Error>
            let purpose: (@MainActor @Sendable () -> Bool)?
            let maximumRetries: Int?
            let priority: Priority
            let operation: @MainActor () async throws -> any Sendable
        }
        var operation: @MainActor () async throws -> any Sendable
        var waiters: [UUID: Waiter] = [:]
        var task: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var attempts = 0
        var startedRunning = false
        init(
            key: Key, lane: Lane, priority: Priority, started: TimeInterval,
            operation: @escaping @MainActor () async throws -> any Sendable
        ) {
            self.key = key
            self.lane = lane
            self.priority = priority
            self.started = started
            self.operation = operation
        }
    }
    private let timeoutInterval: TimeInterval
    private let isReady: @MainActor () -> Bool
    private let recover: @MainActor () async throws -> Void
    private let now: @MainActor () -> TimeInterval
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    private var jobs: [UUID: Job] = [:]
    private var keys: [Key: [UUID]] = [:]
    private var queue: [UUID] = []
    private var active: [Lane: UUID] = [:]
    init(
        isReady: @escaping @MainActor () -> Bool, recover: @escaping @MainActor () async throws -> Void,
        timeoutInterval: TimeInterval = 10,
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.timeoutInterval = timeoutInterval
        self.isReady = isReady
        self.recover = recover
        self.now = now
        self.sleep = sleep
    }
    func waitStarted(for key: String) -> TimeInterval? {
        jobs.values.filter { $0.key.demand == key }.map(\.started).min()
    }
    var isIdle: Bool { jobs.isEmpty && active.isEmpty }
    var waiterCount: Int { jobs.values.reduce(0) { $0 + $1.waiters.count } }
    static func busyDelay(_ attempt: Int) -> TimeInterval { [0.5, 1, 2, 4, 5][min(max(0, attempt), 4)] }
    func ensureReady(force: Bool = false, confirmation: (@MainActor () async throws -> Void)? = nil) async throws {
        try Task.checkCancellation()
        if !force && isReady() { return }
        try await (confirmation ?? recover)()
    }
    func read<T: Sendable>(
        key: String, lane: Lane, priority: Priority = .screen, changed: Bool = false,
        transport: ProductConnectionMode = .local, scope: String = "",
        operation: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        guard isReady() else { throw ProductError.notConnected }
        let key = Key(demand: key, scope: scope, purposeScope: AutomaticReadExecution.scope, transport: transport)
        let waiter = UUID()
        let purpose = AutomaticReadExecution.purpose
        let result = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<any Sendable, Error>) in
                let existing = keys[key]?.compactMap { jobs[$0] } ?? []
                let job: Job
                if let first = existing.first, !changed || !first.startedRunning {
                    job = first
                } else if existing.count > 1 {
                    job = existing[1]
                } else {
                    job = Job(key: key, lane: lane, priority: priority, started: now(), operation: operation)
                    jobs[job.id] = job
                    keys[key, default: []].append(job.id)
                    queue.append(job.id)
                    armTimeout(job)
                }
                if priority.rawValue < job.priority.rawValue { job.priority = priority }
                job.waiters[waiter] = Job.Waiter(
                    continuation: continuation, purpose: purpose, maximumRetries: AutomaticReadExecution.maximumRetries,
                    priority: priority, operation: operation)
                if priority == .screen, let activeID = active[lane], let running = jobs[activeID],
                    running.id != job.id, running.priority == .prefetch
                {
                    running.task?.cancel()
                    finish(running, result: .failure(CancellationError()))
                }
                pump()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(waiter) }
        }
        try Task.checkCancellation()
        guard let value = result as? T else { throw V2Error.invalid }
        return value
    }
    func readinessChanged() { pump() }
    func cancelReads(on transport: ProductConnectionMode) {
        for job in jobs.values where job.key.transport == transport {
            job.task?.cancel()
            if active[job.lane] == job.id { active[job.lane] = nil }
            remove(job)
            job.waiters.values.forEach { $0.continuation.resume(throwing: CancellationError()) }
        }
        pump()
    }
    func reset() {
        let old = jobs.values
        jobs = [:]
        keys = [:]
        queue = []
        active = [:]
        for job in old {
            job.timeout?.cancel()
            job.task?.cancel()
            job.waiters.values.forEach { $0.continuation.resume(throwing: CancellationError()) }
        }
    }
    private func cancel(_ waiter: UUID) {
        guard let job = jobs.values.first(where: { $0.waiters[waiter] != nil }) else { return }
        job.waiters.removeValue(forKey: waiter)?.continuation.resume(throwing: CancellationError())
        if job.waiters.isEmpty {
            job.task?.cancel()
            remove(job)
        }
        pump()
    }
    private func armTimeout(_ job: Job) {
        job.timeout?.cancel()
        job.timeout = Task { [weak self, weak job, timeoutInterval] in
            do { try await Task.sleep(for: .seconds(timeoutInterval)) } catch { return }
            guard let self, let job else { return }
            job.task?.cancel()
            if active[job.lane] == job.id { active[job.lane] = nil }
            finish(job, result: .failure(V2Error.expired))
        }
    }
    private func remove(_ job: Job) {
        if active[job.lane] != job.id { job.timeout?.cancel() }
        jobs.removeValue(forKey: job.id)
        queue.removeAll { $0 == job.id }
        keys[job.key]?.removeAll { $0 == job.id }
        if keys[job.key]?.isEmpty == true { keys.removeValue(forKey: job.key) }
    }
    private func detachObsoleteWaiters(_ job: Job) {
        for (id, waiter) in job.waiters where waiter.purpose?() == false {
            job.waiters.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
        }
        if let waiter = job.waiters.values.min(by: { $0.priority.rawValue < $1.priority.rawValue }) {
            job.priority = waiter.priority
        }
        if job.waiters.isEmpty {
            job.task?.cancel()
            remove(job)
        }
    }
    private func pump() {
        for job in Array(jobs.values) { detachObsoleteWaiters(job) }
        guard !jobs.isEmpty else { return }
        guard isReady() else {
            for id in queue { if let job = jobs[id] { finish(job, result: .failure(ProductError.notConnected)) } }
            return
        }
        for lane in Lane.allCases where active[lane] == nil {
            let candidates = queue.compactMap { jobs[$0] }.filter { $0.lane == lane && keys[$0.key]?.first == $0.id }
            guard let job = candidates.min(by: { $0.priority.rawValue < $1.priority.rawValue }) else { continue }
            guard let waiter = job.waiters.values.min(by: { $0.priority.rawValue < $1.priority.rawValue }) else {
                continue
            }
            job.operation = waiter.operation
            queue.removeAll { $0 == job.id }
            active[lane] = job.id
            if !job.startedRunning {
                armTimeout(job)
                job.startedRunning = true
            }
            job.task = Task {
                var result: Result<any Sendable, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await job.operation())
                    try Task.checkCancellation()
                } catch { result = .failure(error) }
                if active[lane] == job.id { active.removeValue(forKey: lane) }
                guard jobs[job.id] != nil else {
                    job.timeout?.cancel()
                    pump()
                    return
                }
                if case .failure(let error) = result, Self.retryable(error) {
                    for (id, waiter) in job.waiters where waiter.maximumRetries.map({ job.attempts >= $0 }) == true {
                        job.waiters.removeValue(forKey: id)?.continuation.resume(throwing: error)
                    }
                    guard !job.waiters.isEmpty else {
                        remove(job)
                        pump()
                        return
                    }
                    let delay = Self.busyDelay(job.attempts)
                    job.attempts += 1
                    job.task = Task {
                        do {
                            try await sleep(delay)
                            try Task.checkCancellation()
                            guard jobs[job.id] != nil else { return }
                            queue.append(job.id)
                            pump()
                        } catch { finish(job, result: .failure(error)) }
                    }
                    pump()
                } else {
                    finish(job, result: result)
                }
            }
        }
    }
    private func finish(_ job: Job, result: Result<any Sendable, Error>) {
        guard jobs[job.id] != nil else {
            pump()
            return
        }
        detachObsoleteWaiters(job)
        remove(job)
        job.waiters.values.forEach { $0.continuation.resume(with: result) }
        Task {
            await Task.yield()
            pump()
        }
    }
    private static func retryable(_ error: Error) -> Bool {
        switch error {
        case ProductError.remote("busy"), V2Error.busy, ProductError.remote("expired"), V2Error.expired,
            ConnectionEngineError.waiting:
            true
        default: false
        }
    }
    static func lane(for action: String) -> Lane? {
        switch action {
        case "relaySync", "relayPing": .control
        case "smsReceipt", "mmsReceipt", "relayActionReceipt", "callState": .interactive
        case "mmsAttachmentPrepare", "mmsAttachmentRead": .file
        case "apps", "icons", "recent", "photos", "files", "recentThumbnails": .catalog
        case "notifications": .notifications
        case "calls", "threads", "messages", "contacts", "messageContacts", "subscriptions", "messageSubscriptions",
            "mmsLimits", "media", "mediaArtwork",
            "clipboardGet", "clipboardOffer":
            .product
        default: nil
        }
    }
    static func priority(for action: String) -> Priority {
        AutomaticReadExecution.prefetch || ["icons", "recentThumbnails"].contains(action) ? .prefetch : .screen
    }
    static func key(action: String, parameters: [String: String], target: String?, type: Any.Type) -> String {
        var demand = parameters
        for name in ["messagePage", "notificationPage", "catalogPage"] {
            if let encoded = demand[name],
                var object = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any]
            {
                object.removeValue(forKey: "requestID")
                if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
                    demand[name] = String(decoding: data, as: UTF8.self)
                }
            }
        }
        return action + "|" + (target ?? "") + "|" + String(reflecting: type) + "|"
            + demand.keys.sorted().map { "\($0.count):\($0)\(demand[$0]!.count):\(demand[$0]!)" }.joined()
    }
}
