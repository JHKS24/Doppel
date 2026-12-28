import AndroidRelayCore
import Combine
import Foundation

struct FileReceiveTransfer: Identifiable {
    enum State: Equatable {
        case preparing, queued, transferring, checking, paused, cancelling, finished, cancelled, failed
    }
    let id: UUID
    let itemID: String
    let name: String
    var totalBytes: Int64
    let destination: URL?
    var state = State.queued
    var completedBytes: Int64 = 0
    var startedAt: Date?
    var updatedAt: Date?
    var savedURL: URL?
    var recoveryIssue: FileTransferIssue?
    var failure: String? { failure(phone: nil) }
    private func failure(phone: String?) -> String? {
        if let recoveryIssue { return recoveryIssue.message(direction, phone: phone) }
        if case .failed(let reason) = status {
            return reason.message(direction, shared: itemID.hasPrefix("shared:"), phone: phone)
        }
        return nil
    }
    var direction = FileTransferDirection.receive
    var deviceID = ""
    var status = FileTransferRowStatus.queued
    var totalKnown = true
    var resumable = false
    var retryable = false
    var waiting = false
    var running = false
    var pace: FileTransferPace?
    var preparedPercent: Int?
    var registration: SavedMediaRegistration?

    var withdrawn: Bool { status == .cancelled && resumable && itemID.hasPrefix("shared:") }
    var asksAgain: Bool { status == .cancelling || status == .checking && direction == .send }
    var progress: Double {
        if status == .completed { return 1 }
        return totalBytes > 0 ? min(1, Double(completedBytes) / Double(totalBytes)) : 0
    }
    var remainingSeconds: Int? {
        if let pace { return pace.remainingSeconds(total: totalKnown ? totalBytes : nil) }
        guard let startedAt, let updatedAt, completedBytes > 0, completedBytes < totalBytes else { return nil }
        let elapsed = updatedAt.timeIntervalSince(startedAt)
        guard elapsed >= 0.5 else { return nil }
        let estimate = elapsed * Double(totalBytes - completedBytes) / Double(completedBytes)
        guard estimate.isFinite, estimate < Double(Int.max) else { return nil }
        return max(1, Int(estimate.rounded(.up)))
    }

    @MainActor var detail: String { detail(phone: nil) }
    @MainActor func detail(phone: String?) -> String {
        if status.needsAttention, let failure = failure(phone: phone) { return failure }
        if withdrawn { return L10n.render("취소했어요. 받으려면 폰에서 다시 보내 주세요.") }
        if status == .preparing, let preparedPercent { return L10n.render("파일 준비 중, \(preparedPercent)%") }
        return FileTransferRowText.detail(
            status, direction: direction, remainingSeconds: remainingSeconds, phone: phone)
    }

    static func state(_ status: FileTransferRowStatus) -> State {
        switch status {
        case .preparing: .preparing
        case .queued: .queued
        case .transferring, .confirming: .transferring
        case .rechecking, .checking: .checking
        case .paused: .paused
        case .cancelling: .cancelling
        case .completed: .finished
        case .cancelled: .cancelled
        case .failed: .failed
        }
    }
}

struct FileTransferJob {
    var direction: FileTransferDirection
    var name: String
    var deviceID: String
    var receipt: FileReceiptKey?
    var revision: String?
    var destination: URL?
    var source: URL?
    var knownTotal: Int64?
    var run: @MainActor (FileTransferAttempt) async throws -> URL?
    var reconcile: (@MainActor (FileTransferAttempt, _ cancel: Bool) async throws -> FileTransferPhase)?
    var again: (@MainActor (_ folder: URL?) -> FileTransferJob?)?
    var enqueueRetry: (@MainActor (FileTransferJob) -> UUID?)?

    init(
        direction: FileTransferDirection, name: String, deviceID: String, receipt: FileReceiptKey? = nil,
        revision: String? = nil, destination: URL? = nil, source: URL? = nil, knownTotal: Int64? = nil,
        reconcile: (@MainActor (FileTransferAttempt, _ cancel: Bool) async throws -> FileTransferPhase)? = nil,
        again: (@MainActor (_ folder: URL?) -> FileTransferJob?)? = nil,
        run: @escaping @MainActor (FileTransferAttempt) async throws -> URL?
    ) {
        self.direction = direction
        self.name = name
        self.deviceID = deviceID
        self.receipt = receipt
        self.revision = revision
        self.destination = destination
        self.source = source
        self.knownTotal = knownTotal
        self.run = run
        self.reconcile = reconcile
        self.again = again
    }
}

@MainActor final class FileTransferAttempt {
    let id: UUID
    fileprivate weak var queue: FileReceiveQueue?
    private(set) var backendID: String?
    private(set) var journaled = false
    private(set) var backendPhase: FileTransferPhase?
    private(set) var moving = false
    var preparedFile: ProductFile?
    private(set) var preparation = UUID().uuidString.lowercased()
    fileprivate private(set) var preparedPercent: Int?
    fileprivate var receiptRevision: String?
    var registration: SavedMediaRegistration?
    var total: Int64? { queue?.total(of: id) }
    var origin: FileTransferOrigin? { queue?.receipt(of: id).map { .init(item: $0.itemID, revision: receiptRevision) } }

    fileprivate init(id: UUID, queue: FileReceiveQueue) {
        self.id = id
        self.queue = queue
    }

    func preparing(_ done: Int64, of size: Int64) {
        let percent = size > 0 ? Int(min(1, max(0, Double(done) / Double(size))) * 100) : nil
        guard percent != preparedPercent else { return }
        preparedPercent = percent
        queue?.refresh()
    }

    func prepared(_ file: ProductFile, listedSize: Int64) {
        preparedFile = file
        preparation = UUID().uuidString.lowercased()
        preparedPercent = nil
        if file.size != listedSize { receiptRevision = nil }
        prepared(total: file.size)
    }

    func prepared(total: Int64) { queue?.prepared(id, total: total, fromStart: false) }
    func preparedFromStart(total: Int64) { queue?.prepared(id, total: total, fromStart: true) }
    func progress(_ confirmed: Int64) {
        moving = true
        queue?.progress(id, confirmed: confirmed)
    }
    func sent(_ confirmed: Int64, of total: Int64) {
        if self.total != total { prepared(total: total) }
        progress(confirmed)
    }
    func started() {
        guard !moving else { return }
        moving = true
        queue?.refresh()
    }
    func observed(id transferID: String, phase: FileTransferPhase) {
        let replacesFailedTransfer = backendPhase == .failed && backendID != transferID
        backendID = transferID
        if [.preparing, .transferring, .paused, .cancelling].contains(phase) { journaled = true }
        if replacesFailedTransfer { moving = false }
        if phase == .transferring { moving = true }
        backendPhase = phase
        queue?.observed(id, transferID: transferID, replacesFailedTransfer: replacesFailedTransfer)
    }
    fileprivate func noteBackend(_ transferID: String) {
        if backendID == nil, !transferID.isEmpty {
            backendID = transferID
            queue?.observed(id, transferID: transferID)
        }
    }
    fileprivate func reset() {
        backendPhase = nil
        moving = false
        registration = nil
        preparedPercent = nil
    }
}

private struct FileTransferStopped: Error { let issue: FileTransferIssue }

@MainActor final class FileReceiveQueue: ObservableObject {
    typealias Progress = @MainActor (Int64) -> Void
    typealias Operation = @MainActor (@escaping Progress) async throws -> URL
    @Published private(set) var transfers: [FileReceiveTransfer] = []
    @Published private(set) var notice: String?
    let receipts: FileReceiptLedger
    private let work: FileTransferWorkQueue
    private var entries: [UUID: Entry] = [:]
    private var waiters: [UUID: [CheckedContinuation<URL?, Never>]] = [:]
    private var subscription: AnyCancellable?
    private var checks: [UUID: Check] = [:]
    private let checkWait: @Sendable (TimeInterval) async throws -> Void
    var reachable: @MainActor (_ deviceID: String) -> Bool = { _ in false } { didSet { followChecks() } }

    private struct Check {
        var asked = 0
        var waiting: Task<Void, Never>?
    }
    private struct Entry {
        let attempt: FileTransferAttempt
        var job: FileTransferJob?
        var direction: FileTransferDirection
        var name: String
        var deviceID: String
        var issue: FileTransferIssue?
        var total: Int64?
        var confirmed: Int64 = 0
        var gate = FileProgressPublicationGate()
        var pace = FileTransferPace()
        var startedAt: Date?
        var updatedAt: Date?
        var savedURL: URL?
        var reconciling = false
    }

    init(
        work: FileTransferWorkQueue = FileTransferWorkQueue(), receipts: FileReceiptLedger = FileReceiptLedger(),
        checkWait: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.work = work
        self.receipts = receipts
        self.checkWait = checkWait
        subscription = work.$rows.sink { [weak self] rows in self?.rebuild(rows) }
    }

    var waitingCount: Int { transfers.filter(\.waiting).count }
    var restorationFailure: FileTransferWorkQueue.RestorationFailure? { work.restorationFailure }
    var active: FileReceiveTransfer? { transfers.first(where: \.running) }
    var isBusy: Bool { transfers.contains { $0.waiting || $0.running } }
    var unresolvedCount: Int { transfers.filter { [.paused, .checking, .cancelling].contains($0.status) }.count }
    var hasHistory: Bool {
        transfers.contains {
            if case .failed = $0.status { return true }
            return [.completed, .cancelled].contains($0.status)
        }
    }

    @discardableResult func enqueue(
        itemID: String, name: String, size: Int64, destination: URL,
        operation: @escaping Operation
    ) -> UUID {
        let job = FileTransferJob(
            direction: .receive, name: name, deviceID: "",
            receipt: FileReceiptKey(deviceID: "", itemID: itemID), destination: destination,
            knownTotal: max(0, size)
        ) { attempt in try await operation { attempt.progress($0) } }
        return enqueue(job) ?? UUID()
    }

    @discardableResult func enqueue(_ job: FileTransferJob) -> UUID? {
        if job.direction == .receive, let item = job.receipt?.itemID, item.hasPrefix("shared:"),
            let row = work.rows.last(where: {
                $0.deviceID == job.deviceID && $0.checkpoint?.stagingURL != nil
                    && $0.transferID == String(item.dropFirst("shared:".count))
                    && ![.failed, .cancelled].contains($0.phase)
            })
        {
            guard row.displayedPhase == .paused, let checkpoint = row.checkpoint else { return row.id }
            let attempt = FileTransferAttempt(id: row.id, queue: self)
            let sameFolder =
                checkpoint.stagingURL?.deletingLastPathComponent().standardizedFileURL
                == job.destination?.standardizedFileURL
            entries[row.id] = Entry(
                attempt: attempt, job: job, direction: .receive, name: job.name, deviceID: job.deviceID,
                total: job.knownTotal, confirmed: sameFolder ? row.confirmedBytes : 0)
            attempt.observed(id: checkpoint.id, phase: .paused)
            if !sameFolder, let total = job.knownTotal { try? work.prepared(row.id, total: total) }
            resume(row.id)
            return row.id
        }
        guard let id = reserve(direction: job.direction, name: job.name, deviceID: job.deviceID) else { return nil }
        resolve(id, job)
        return id
    }

    func recoverDamagedRecords(
        using recover: @escaping @Sendable () async throws -> Int = {
            try await BulkFileTransferWorker.cleanup.recoverDamagedMetadata()
        }
    ) async {
        do {
            let count = try await recover()
            show(count > 0 ? L10n.render("전송 기록을 따로 보관했어요. 임시 파일을 확인한 뒤 새 내려받기를 시작할 수 있어요.") : nil)
        } catch BulkTransferError.remote(.busy) {
            show(L10n.render("진행 중인 전송이 끝난 뒤 다시 눌러 주세요."))
        } catch {
            show(L10n.render("전송 기록을 복구하지 못했어요. 잠시 뒤 다시 시도해 주세요."))
        }
    }

    func reserve(direction: FileTransferDirection, name: String, deviceID: String) -> UUID? {
        guard let id = try? work.reserve(deviceID: deviceID) else { return nil }
        show(nil)
        entries[id] = Entry(
            attempt: FileTransferAttempt(id: id, queue: self), direction: direction, name: name, deviceID: deviceID)
        refresh()
        return id
    }

    func resolve(_ id: UUID, _ job: FileTransferJob) {
        guard var entry = entries[id], entry.job == nil else { return }
        entry.job = job
        entry.name = job.name
        entry.direction = job.direction
        entry.deviceID = job.deviceID
        if let issue = FileNamePolicy.issue(job.name, direction: job.direction) {
            entry.issue = issue
            entries[id] = entry
            work.reject(id, reason: .provider)
            refresh()
            return
        }
        if let total = job.knownTotal {
            entry.total = total
            try? work.prepared(id, total: total)
        }
        entries[id] = entry
        work.resolve(id) { [weak self] _ in
            guard let self else { throw CancellationError() }
            return try await self.perform(id)
        }
        refresh()
    }

    private func show(_ text: String?) {
        if notice != text { notice = text }
    }

    func reject(_ id: UUID, issue: FileTransferIssue, name: String? = nil) {
        guard entries[id] != nil, entries[id]?.job == nil else { return }
        entries[id]?.issue = issue
        if let name { entries[id]?.name = name }
        work.reject(id, reason: .provider)
        refresh()
    }

    func cancel(_ id: UUID) {
        if entries[id] == nil, work.recoverRestored(id, cancel: true) { return }
        guard let transfer = transfers.first(where: { $0.id == id }) else { return }
        switch transfer.status {
        case .preparing, .queued, .transferring, .confirming:
            work.cancel(id)
            guard work.rows.first(where: { $0.id == id })?.phase == .cancelling, let job = entries[id]?.job else {
                return
            }
            if job.reconcile != nil {
                reconcile(id, job: job, pending: .cancelling, cancel: true)
            } else {
                work.reconcile(id) { _ in .cancelled }
                refresh()
            }
        case .paused:
            guard transfer.resumable, let job = entries[id]?.job else { return }
            reconcile(id, job: job, pending: .cancelling, cancel: true)
        default: return
        }
    }

    func cancelAll(direction: FileTransferDirection? = nil) {
        for transfer in transfers
        where transfer.status.canCancel && (direction == nil || transfer.direction == direction) {
            cancel(transfer.id)
        }
    }

    func resumeSharedFile(_ file: String, device: String, into directory: URL? = nil) -> UUID? {
        guard let row = transfers.last(where: { $0.deviceID == device && $0.itemID == "shared:" + file }),
            row.status == .paused, row.resumable
        else { return nil }
        if let directory, row.destination?.standardizedFileURL != directory.standardizedFileURL {
            guard let next = entries[row.id]?.job?.again?(directory) else { return nil }
            entries[row.id]?.job = next
            if let size = next.knownTotal { prepared(row.id, total: size, fromStart: true) }
        }
        resume(row.id)
        return row.id
    }

    func resume(_ id: UUID) {
        if entries[id] == nil, work.recoverRestored(id) { return }
        guard let transfer = transfers.first(where: { $0.id == id }), transfer.status == .paused,
            transfer.resumable, entries[id]?.job != nil
        else { return }
        work.reconcile(id) { [weak self] _ in
            guard let self else { throw CancellationError() }
            _ = try await self.perform(id)
            return .completed
        }
        refresh()
    }

    func recheck(_ id: UUID) {
        if entries[id] == nil, work.recoverRestored(id) { return }
        guard let transfer = transfers.first(where: { $0.id == id }), let job = entries[id]?.job else { return }
        switch transfer.status {
        case .checking where job.direction == .receive:
            work.reconcile(id) { [weak self] _ in
                guard let self else { throw CancellationError() }
                _ = try await self.perform(id, pending: .checking)
                return .completed
            }
            refresh()
        case .checking: reconcile(id, job: job, pending: .checking, cancel: false)
        case .cancelling: reconcile(id, job: job, pending: .cancelling, cancel: true)
        default: return
        }
    }

    static func checkDelay(after asked: Int) -> TimeInterval { min(300, 5 * pow(2, Double(min(asked, 6)))) }

    func followChecks() {
        let open = Dictionary(
            uniqueKeysWithValues: transfers.filter { !$0.status.isOver && reachable($0.deviceID) }.map { ($0.id, $0) })
        for id in Array(checks.keys) where open[id] == nil { checks.removeValue(forKey: id)?.waiting?.cancel() }
        for (id, transfer) in open {
            guard transfer.asksAgain else {
                checks[id]?.waiting?.cancel()
                checks[id]?.waiting = nil
                continue
            }
            guard checks[id]?.waiting == nil else { continue }
            let asked = checks[id]?.asked ?? 0
            let wait = checkWait
            checks[id] = Check(
                asked: asked,
                waiting: Task { [weak self] in
                    do { try await wait(Self.checkDelay(after: asked)) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    checks[id] = Check(asked: asked + 1, waiting: nil)
                    recheck(id)
                })
        }
    }

    @discardableResult func retry(_ id: UUID, into folder: URL? = nil) -> UUID? {
        guard let job = entries[id]?.job, let next = job.again?(folder) else { return nil }
        let queued = (job.enqueueRetry ?? enqueue)(next)
        if queued != nil {
            entries[id]?.job?.again = nil
            refresh()
        }
        return queued
    }

    func clearCompleted() { work.clearCompleted() }

    func savedURL(for itemID: String, deviceID: String) -> URL? {
        receipts.sessionURL(FileReceiptKey(deviceID: deviceID, itemID: itemID))
    }

    func receivedURL(for id: UUID) async throws -> URL {
        if let saved = await result(for: id) { return saved }
        guard let transfer = transfers.first(where: { $0.id == id }) else { throw CocoaError(.fileWriteUnknown) }
        switch transfer.status {
        case .failed(.nameTaken): throw CocoaError(.fileWriteFileExists)
        case .paused, .checking, .cancelling:
            let reason = FileTransferRowText.detail(transfer.status, direction: .receive, remainingSeconds: nil)
            let message = transfer.name + ", " + reason + ". " + L10n.render("전송 목록에서 이 파일을 확인해 주세요.")
            show(message)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: message])
        case .failed(let issue):
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: issue.message(.receive)])
        case .cancelled: throw CocoaError(.userCancelled)
        default: throw CocoaError(.fileWriteUnknown)
        }
    }

    func result(for id: UUID) async -> URL? {
        guard let transfer = transfers.first(where: { $0.id == id }) else { return nil }
        if transfer.status.isSettled { return transfer.status == .completed ? transfer.savedURL : nil }
        return await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    fileprivate func total(of id: UUID) -> Int64? { entries[id]?.total }
    fileprivate func receipt(of id: UUID) -> FileReceiptKey? { entries[id]?.job?.receipt }

    fileprivate func prepared(_ id: UUID, total: Int64, fromStart: Bool) {
        guard var entry = entries[id], total >= 0 else { return }
        let keeps = !fromStart && entry.total == total && entry.confirmed > 0
        try? work.prepared(id, total: total)
        if keeps { try? work.progress(id, confirmed: min(entry.confirmed, total)) } else { entry.confirmed = 0 }
        entry.total = total
        entry.gate = FileProgressPublicationGate()
        entry.pace.reset()
        entries[id] = entry
        refresh()
    }

    fileprivate func progress(_ id: UUID, confirmed bytes: Int64) {
        guard var entry = entries[id], let total = entry.total, bytes >= 0 else { return }
        let bounded = min(total, bytes)
        if bounded < entry.confirmed {
            guard entry.pace.startBytes == nil else { return }
            work.recoveryProgress(id, bytes: bounded, total: total)
        }
        let now = ProcessInfo.processInfo.systemUptime
        entry.pace.record(bounded, at: now)
        let publish = entry.gate.shouldPublish(bytes: bounded, total: total, now: now)
        if bounded > entry.confirmed { try? work.progress(id, confirmed: bounded) }
        entry.confirmed = bounded
        if publish { entry.updatedAt = Date() }
        entries[id] = entry
        if publish { refresh() }
    }

    fileprivate func refresh() { rebuild(work.rows) }

    fileprivate func observed(_ id: UUID, transferID: String, replacesFailedTransfer: Bool = false) {
        guard let entry = entries[id] else { return }
        if replacesFailedTransfer, entry.direction == .send {
            work.retirePausedUpload(matching: id)
            if let total = entry.total { prepared(id, total: total, fromStart: true) }
        }
        work.observed(id, transferID: transferID, phase: .transferring)
    }

    private func perform(_ id: UUID, pending: FileTransferPhase? = nil) async throws -> URL? {
        guard let job = entries[id]?.job, let attempt = entries[id]?.attempt else { throw CancellationError() }
        entries[id]?.issue = nil
        entries[id]?.reconciling = false
        entries[id]?.gate = FileProgressPublicationGate()
        entries[id]?.pace.reset()
        entries[id]?.startedAt = Date()
        entries[id]?.updatedAt = nil
        attempt.reset()
        attempt.receiptRevision = job.revision
        refresh()
        do {
            let url = try await job.run(attempt)
            entries[id]?.savedURL = url
            if let total = entries[id]?.total { entries[id]?.confirmed = total }
            if job.direction == .send { work.retirePausedUpload(matching: id) }
            if let url, job.direction == .receive, let key = job.receipt {
                receipts.recorded(
                    key, revision: attempt.receiptRevision, sha256: attempt.preparedFile?.sha256, url: url)
            }
            return url
        } catch { throw settle(id, error, job: job, pending: error is CancellationError ? nil : pending) }
    }

    private func reconcile(_ id: UUID, job: FileTransferJob, pending: FileTransferPhase, cancel: Bool) {
        guard let attempt = entries[id]?.attempt else { return }
        entries[id]?.reconciling = true
        work.reconcile(id) { [weak self] _ in
            guard let self else { throw CancellationError() }
            defer { self.entries[id]?.reconciling = false }
            guard let reconcile = job.reconcile else { return pending }
            do {
                let phase = try await reconcile(attempt, cancel)
                if phase == .failed { self.entries[id]?.issue = .expired }
                return phase
            } catch { throw self.settle(id, error, job: job, pending: pending) }
        }
        refresh()
    }

    private func settle(_ id: UUID, _ error: Error, job: FileTransferJob, pending: FileTransferPhase? = nil) -> Error {
        let attempt = entries[id]?.attempt
        switch error {
        case BulkTransferError.checking(let transferID), BulkTransferError.cancellationPending(let transferID):
            attempt?.noteBackend(transferID)
        default: break
        }
        switch FileTransferOutcome.resolve(
            error, direction: job.direction, journaled: attempt?.journaled ?? false,
            name: job.name, pending: pending, recorded: attempt?.backendPhase)
        {
        case .unresolved(.paused):
            entries[id]?.issue = FileTransferIssue.classify(error, direction: job.direction, name: job.name)
            return BulkTransferError.paused
        case .unresolved(.cancelling): return BulkTransferError.cancellationPending(attempt?.backendID ?? "")
        case .unresolved: return BulkTransferError.checking(attempt?.backendID ?? "")
        case .cancelled: return CancellationError()
        case .failed(let issue):
            entries[id]?.issue = issue
            if issue == .sourceChanged, job.receipt?.itemID.hasPrefix("shared:") == true {
                entries[id]?.job?.again = nil
            }
            return FileTransferStopped(issue: issue)
        }
    }

    private func rebuild(_ rows: [FileTransferWork]) {
        let live = Set(rows.map(\.id))
        for id in Array(entries.keys) where !live.contains(id) {
            entries[id] = nil
            finishWaiters(id, url: nil)
        }
        transfers = rows.compactMap { row in
            entries[row.id].map { transfer(row, $0) } ?? FileTransferRestoration.row(row)
        }
        for transfer in transfers where transfer.status.isSettled {
            finishWaiters(transfer.id, url: transfer.status == .completed ? transfer.savedURL : nil)
        }
        followChecks()
    }

    private func transfer(_ row: FileTransferWork, _ entry: Entry) -> FileReceiveTransfer {
        let attempt = entry.attempt
        let issue = entry.issue ?? (entry.job == nil ? .provider : Self.issue(row.failure, entry.direction))
        let status = FileTransferRowStatus.current(
            phase: row.displayedPhase, resolved: entry.job != nil,
            reconciling: entry.reconciling, moving: attempt.moving, confirming: attempt.backendPhase == .checking,
            total: entry.total, confirmed: entry.confirmed, issue: issue)
        var transfer = FileReceiveTransfer(
            id: row.id, itemID: entry.job?.receipt?.itemID ?? "", name: entry.name,
            totalBytes: entry.total ?? 0, destination: entry.job?.destination ?? entry.job?.source)
        transfer.status = status
        if status == .paused { transfer.recoveryIssue = entry.issue }
        transfer.state = FileReceiveTransfer.state(status)
        transfer.completedBytes = status == .completed ? (entry.total ?? entry.confirmed) : entry.confirmed
        transfer.startedAt = entry.startedAt
        transfer.updatedAt = entry.updatedAt
        transfer.savedURL = entry.savedURL
        transfer.direction = entry.direction
        transfer.deviceID = entry.deviceID
        transfer.totalKnown = entry.total != nil
        transfer.resumable = attempt.journaled
        transfer.retryable = entry.job?.again != nil && !transfer.withdrawn
        transfer.waiting = row.displayedPhase == .preparing
        transfer.running = row.displayedPhase == .transferring
        transfer.pace = entry.pace
        transfer.preparedPercent = attempt.preparedPercent
        transfer.registration = attempt.registration
        return transfer
    }

    private static func issue(_ failure: FileTransferWork.Failure?, _ direction: FileTransferDirection)
        -> FileTransferIssue?
    {
        switch failure {
        case nil: nil
        case .provider: .provider
        case .sourceChanged: .sourceChanged
        case .storage: direction == .send ? .phoneStorage : .stagingSpace
        case .expired: .expired
        case .permission: .permission
        case .corrupt: .verification
        case .notFound: .notFound
        case .busy: .busy
        case .transport: .other
        }
    }

    private func finishWaiters(_ id: UUID, url: URL?) {
        waiters.removeValue(forKey: id)?.forEach { $0.resume(returning: url) }
    }
}

enum FileTransferOutcome {
    enum Resolution: Equatable { case unresolved(FileTransferPhase), cancelled, failed(FileTransferIssue) }

    static func resolve(
        _ error: Error, direction: FileTransferDirection, journaled: Bool, name: String? = nil,
        pending: FileTransferPhase? = nil, recorded: FileTransferPhase? = nil
    ) -> Resolution {
        if error is CancellationError { return pending.map { .unresolved($0) } ?? .cancelled }
        if case SharingError.commitUncertain = error { return .unresolved(.checking) }
        if case ProductError.remote("cancelled") = error { return .cancelled }
        if let bulk = error as? BulkTransferError {
            switch bulk {
            case .checking: return .unresolved(.checking)
            case .cancellationPending: return .unresolved(.cancelling)
            case .cancelled: return .cancelled
            case .paused, .timedOut:
                if let pending { return .unresolved(pending) }
                return journaled ? .unresolved(.paused) : .failed(.stalled)
            default: break
            }
        }
        let issue = FileTransferIssue.classify(error, direction: direction, name: name)
        if direction == .receive, issue == .macStorage, recorded == .paused { return .unresolved(.paused) }
        if direction == .send, recorded == .paused, issue == .unreadable || issue == .notRegularFile {
            return .unresolved(.paused)
        }
        guard let pending else {
            let resumable = (recorded == .paused || recorded == .preparing) && issue.continues
            return resumable ? .unresolved(.paused) : .failed(issue)
        }
        switch issue {
        case .expired, .verification, .sourceChanged, .macStorage, .phoneStorage, .destination, .nameTaken,
            .phoneFolderMissing:
            return .failed(issue)
        case .notFound where direction == .receive && pending == .checking: return .failed(.notFound)
        case .notFound: return pending == .cancelling ? .cancelled : .failed(.outcomeUnknown)
        default: return .unresolved(pending)
        }
    }

    static func receive(_ error: Error) -> (state: FileReceiveTransfer.State, message: String?) {
        switch resolve(error, direction: .receive, journaled: true) {
        case .unresolved(.cancelling): (.cancelling, nil)
        case .unresolved(.paused): (.paused, nil)
        case .unresolved: (.checking, nil)
        case .cancelled: (.cancelled, nil)
        case .failed(let issue): (.failed, issue.message(.receive))
        }
    }

    static func send(_ error: Error) -> String? {
        switch resolve(error, direction: .send, journaled: true) {
        case .unresolved(.cancelling): L10n.render("취소하는 중이에요.")
        case .unresolved(.paused): L10n.render("전송이 멈췄어요. 연결을 확인해 주세요.")
        case .unresolved: L10n.render("폰에 저장됐는지 확인하는 중이에요.")
        case .cancelled, .failed(.other): nil
        case .failed(let issue): issue.message(.send)
        }
    }
}
