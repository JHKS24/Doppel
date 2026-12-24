import Combine
import Foundation

@MainActor public final class PermissionRequestInbox: ObservableObject {
    public typealias LocalLease = @MainActor () -> Bool
    public typealias Begin = @MainActor (PermissionRequestCategory, @escaping LocalLease) -> Void
    @Published public private(set) var records: [PermissionRequestRecord] = []
    public var selectionLease: (PermissionRequestOwner) -> LocalLease? = { _ in { true } }
    private struct Entry {
        var record: PermissionRequestRecord
        let deadline: TimeInterval
        let live: LocalLease
    }
    private var entries: [Entry] = []
    private struct SessionKey: Hashable {
        let pairingID: String
        let session: String
    }
    private struct ReplayFence {
        var seen: Set<String> = []
        let live: @Sendable () -> Bool
    }
    private var replay: [SessionKey: ReplayFence] = [:]
    private let supported: (PermissionRequestCategory) -> Bool
    private let granted: (PermissionRequestCategory) -> Bool
    private let begin: Begin
    private let wallNow: () -> Int64
    private let monotonicNow: () -> TimeInterval
    private var observation: Task<Void, Never>?
    private var observationEnabled = false
    private let observationSleep: @MainActor (Duration) async throws -> Void
    public init(
        supported: @escaping (PermissionRequestCategory) -> Bool,
        granted: @escaping (PermissionRequestCategory) -> Bool, begin: @escaping Begin,
        wallNow: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        monotonicNow: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        observationSleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.supported = supported
        self.granted = granted
        self.begin = begin
        self.wallNow = wallNow
        self.monotonicNow = monotonicNow
        self.observationSleep = observationSleep
    }
    deinit { observation?.cancel() }
    public func observeLifetime() {
        observationEnabled = true
        scheduleObservation()
    }
    internal var nextObservationDelay: TimeInterval? {
        entries.compactMap { entry -> TimeInterval? in
            let status = entry.record.snapshot.status
            guard status.isPending || status == .granted else { return nil }
            if status == .granted {
                let remaining = min(
                    5, entry.deadline - monotonicNow(),
                    Double(entry.record.request.expiresAtEpochMilliseconds - wallNow()) / 1000)
                return remaining > 0 ? remaining : nil
            }
            if status == .awaitingOS {
                return (monotonicNow() - entry.deadline) * 1000
                    >= Double(PermissionRequestContract.maximumLifetimeMilliseconds) ? 5 : 1
            }
            return max(
                0,
                min(
                    5, entry.deadline - monotonicNow(),
                    Double(entry.record.request.expiresAtEpochMilliseconds - wallNow()) / 1000))
        }.min()
    }
    private func scheduleObservation() {
        observation?.cancel()
        observation = nil
        guard observationEnabled, let delay = nextObservationDelay else { return }
        let sleep = observationSleep
        observation = Task { [weak self] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.observation = nil
            self.refresh()
        }
    }
    public func receive(
        _ input: PermissionRequestInput, owner: PermissionRequestOwner, admitBefore: Int64? = nil,
        sessionLive: (@Sendable () -> Bool)? = nil,
        authorized: @escaping @Sendable () -> Bool
    ) throws -> PermissionRequestSnapshot {
        try input.validate()
        if let admitBefore, wallNow() >= admitBefore { throw MacControlErrorCode.stale }
        refresh()
        let sessionLive: @Sendable () -> Bool = sessionLive ?? { true }
        guard !owner.pairingID.isEmpty, !owner.route.isEmpty, !owner.deviceID.isEmpty,
            UUID(uuidString: owner.session) != nil, authorized(), sessionLive()
        else { throw MacControlErrorCode.stale }
        if input.operation == .clock {
            guard supported(input.category) else { return .init(input, status: .unsupported) }
            guard let selection = selectionLease(owner), selection() else { throw MacControlErrorCode.stale }
            return .init(input, status: .cancelled, clockEpochMilliseconds: wallNow())
        }
        if let index = entries.firstIndex(where: { $0.record.request.requestID == input.requestID }) {
            let entry = entries[index]
            guard entry.record.owner == owner, entry.record.snapshot.matches(input) else {
                throw MacControlErrorCode.stale
            }
            if input.operation == .cancel,
                entry.record.snapshot.status.isPending || entry.record.snapshot.status == .granted
            {
                set(index, .cancelled)
            }
            return entries[index].record.snapshot
        }
        replay = replay.filter { $0.value.live() }
        let key = SessionKey(pairingID: owner.pairingID, session: owner.session)
        guard replay[key]?.seen.contains(input.requestID) != true else { throw MacControlErrorCode.stale }
        if input.operation != .status {
            if replay[key] == nil {
                guard replay.count < PermissionRequestContract.maximumReplaySessions else {
                    throw MacControlErrorCode.leaseBusy
                }
                replay[key] = ReplayFence(live: sessionLive)
            }
            guard replay[key]!.seen.count < PermissionRequestContract.maximumRequestsPerSession else {
                throw MacControlErrorCode.leaseBusy
            }
            replay[key]!.seen.insert(input.requestID)
        }
        guard input.expiresAtEpochMilliseconds > wallNow() else { return .init(input, status: .expired) }
        guard input.expiresAtEpochMilliseconds - wallNow() <= PermissionRequestContract.maximumLifetimeMilliseconds
        else {
            throw MacControlErrorCode.invalidRequest
        }
        guard input.operation != .status else { return .init(input, status: .cancelled) }
        guard input.operation == .cancel || supported(input.category) else { return .init(input, status: .unsupported) }
        guard let selection = selectionLease(owner), selection() else { throw MacControlErrorCode.stale }
        entries.removeAll { entry in
            let status = entry.record.snapshot.status
            if input.operation == .request, entry.record.owner == owner,
                entry.record.request.category == input.category,
                status == .granted
                    || (status == .awaitingOS
                        && (entry.deadline <= monotonicNow()
                            || entry.record.request.expiresAtEpochMilliseconds <= wallNow()))
            {
                return true
            }
            return !status.isPending && status != .granted
                && (entry.deadline <= monotonicNow() || entry.record.request.expiresAtEpochMilliseconds <= wallNow())
        }
        publish()
        guard entries.count < PermissionRequestContract.maximumRecords,
            (input.operation == .cancel
                || !entries.contains(where: {
                    $0.record.owner == owner && $0.record.request.category == input.category
                        && $0.record.snapshot.status.isPending
                }))
        else {
            if input.operation == .request { replay[key]?.seen.remove(input.requestID) }
            throw MacControlErrorCode.leaseBusy
        }
        let record = PermissionRequestRecord(
            owner: owner, request: input, status: input.operation == .cancel ? .cancelled : .pending)
        entries.append(
            Entry(
                record: record,
                deadline: monotonicNow() + Double(input.expiresAtEpochMilliseconds - wallNow()) / 1000,
                live: { authorized() && selection() }))
        publish()
        return record.snapshot
    }
    public func approve(_ ticket: UUID) {
        refresh()
        guard let index = entries.firstIndex(where: { $0.record.id == ticket }),
            entries[index].record.snapshot.status == .pending
        else { return }
        set(index, .awaitingOS)
        let category = entries[index].record.request.category
        let live: LocalLease = { [weak self] in self?.mayContinue(ticket) == true }
        if granted(category) {
            if live() { set(index, .granted) }
            return
        }
        guard live() else { return }
        begin(category, live)
        refresh()
    }
    public func deny(_ ticket: UUID) { finish(ticket, status: .denied) }
    public func cancel(_ ticket: UUID) { finish(ticket, status: .cancelled) }
    public func completeLocalAttempt(_ ticket: UUID) {
        refresh()
        guard let index = entries.firstIndex(where: { $0.record.id == ticket }),
            entries[index].record.snapshot.status == .awaitingOS
        else { return }
        set(index, .denied)
    }
    private func finish(_ ticket: UUID, status: PermissionRequestStatus) {
        refresh()
        guard let index = entries.firstIndex(where: { $0.record.id == ticket }),
            entries[index].record.snapshot.status.isPending
        else { return }
        set(index, status)
    }
    private func mayContinue(_ ticket: UUID) -> Bool {
        refresh()
        return entries.contains { $0.record.id == ticket && $0.record.snapshot.status == .awaitingOS && $0.live() }
    }
    public func refresh() {
        defer { scheduleObservation() }
        for index in entries.indices {
            let entry = entries[index]
            let status = entry.record.snapshot.status
            guard status.isPending || status == .granted else { continue }
            if !entry.live() {
                set(index, .cancelled)
            } else if status == .pending
                && (monotonicNow() >= entry.deadline || wallNow() >= entry.record.request.expiresAtEpochMilliseconds)
            {
                set(index, .expired)
            } else if status == .awaitingOS && granted(entry.record.request.category) {
                if entry.live() { set(index, .granted) } else { set(index, .cancelled) }
            } else if status == .granted && monotonicNow() < entry.deadline
                && wallNow() < entry.record.request.expiresAtEpochMilliseconds
                && !granted(entry.record.request.category)
            {
                set(index, .denied)
            }
        }
    }
    private func set(_ index: Int, _ status: PermissionRequestStatus) {
        entries[index].record.snapshot = .init(entries[index].record.request, status: status)
        publish()
    }
    private func publish() {
        let next = entries.map(\.record)
        if records != next { records = next }
        scheduleObservation()
    }
}
