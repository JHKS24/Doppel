import AndroidRelayCore
import Combine
import Foundation

struct FileTransferWork: Identifiable, Sendable {
    let id: UUID
    let deviceID: String
    var phase: FileTransferPhase = .preparing
    var preparedBytes: Int64?
    var confirmedBytes: Int64 = 0
    var result: URL?
    var transferID: String?
    var checkpoint: FileTransferCheckpoint?
    var failure: Failure?
    var recoveryFailure: FileTransferRecoveryFailure?
    var registration: SavedMediaRegistration?
    var updated = Date()
    var displayedPhase: FileTransferPhase {
        checkpoint?.phase == .completed && checkpoint?.savedURL != nil ? .completed : phase
    }
    enum Failure: String, Sendable {
        case provider, sourceChanged, transport, storage, expired, permission, corrupt, notFound, busy
    }
}

@MainActor final class FileTransferWorkQueue: ObservableObject {
    static let shared = FileTransferWorkQueue()
    typealias Operation = @MainActor (UUID) async throws -> URL?
    @Published private(set) var rows: [FileTransferWork] = []
    private var work: [UUID: FileTransferWork] = [:]
    private var order: [UUID] = []
    private enum Outcome { case saved(URL?), reconciled(FileTransferPhase) }
    private var operations: [UUID: @MainActor (UUID) async throws -> Outcome] = [:]
    private var queuedRecovery = Set<UUID>()
    private var fencedDevices = Set<String>()
    @Published private(set) var restorationFailed = false
    enum RestorationFailure: Equatable { case storage, invalidPairing }
    @Published private(set) var restorationFailure: RestorationFailure?
    private var cleanupAttempts: [UUID: UUID] = [:]
    var restoreOperation: (@MainActor (FileTransferWork, Bool) async throws -> RestoredFileTransferResult)?
    private var active: UUID?
    private var task: Task<Void, Never>?
    private var preparationDeadlines: [UUID: Task<Void, Never>] = [:]
    private let historyLimit: Int
    var hasUnsettledWork: Bool {
        active != nil || !operations.isEmpty || work.values.contains { !terminal($0.phase) }
    }
    init(historyLimit: Int = 100) { self.historyLimit = max(0, historyLimit) }
    func reserve(deviceID: String) throws -> UUID {
        guard !fencedDevices.contains(deviceID) else { throw DeviceStoreAccessError.removed }
        let id = UUID()
        work[id] = FileTransferWork(id: id, deviceID: deviceID)
        order.append(id)
        preparationDeadlines[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.reject(id, reason: .provider)
        }
        publish()
        return id
    }
    func restore(journal: FileTransferJournal, devices: [String: String]) async {
        do {
            let recovered = try await Task.detached {
                let pending = try journal.unresolved(devices: Set(devices.keys))
                let grouped = Dictionary(grouping: pending, by: \.device)
                return devices.flatMap { pairing, device in
                    (grouped[pairing] ?? []).map { (device, $0) }
                }
            }.value
            var existingIDs: [String: [String: UUID]] = [:]
            for row in work.values {
                if let transfer = row.transferID { existingIDs[row.deviceID, default: [:]][transfer] = row.id }
            }
            for (device, checkpoint) in recovered where !fencedDevices.contains(device) {
                if let id = existingIDs[device]?[checkpoint.id], let existing = work[id] {
                    if checkpoint.needsRemoteCleanup, existing.phase == .completed, active != existing.id {
                        work[existing.id]?.checkpoint = checkpoint
                        work[existing.id]?.phase = .checking
                        cleanupAttempts[existing.id] = nil
                    }
                    continue
                }
                let id = UUID()
                var row = FileTransferWork(id: id, deviceID: device)
                row.phase =
                    checkpoint.needsRemoteCleanup
                    ? .checking : [.preparing, .transferring].contains(checkpoint.phase) ? .paused : checkpoint.phase
                if row.phase == .failed, checkpoint.transport == nil { row.recoveryFailure = .unknownTransport }
                row.preparedBytes = checkpoint.size
                row.confirmedBytes = checkpoint.offset
                row.transferID = checkpoint.id
                row.checkpoint = checkpoint
                row.updated = checkpoint.updated
                work[id] = row
                order.append(id)
                existingIDs[device, default: [:]][checkpoint.id] = id
            }
            restorationFailed = false
            restorationFailure = nil
            publish()
        } catch {
            restorationFailed = true
            restorationFailure = .storage
            publish()
        }
    }
    func failRestoration(_ failure: RestorationFailure) {
        restorationFailed = true
        restorationFailure = failure
        publish()
    }
    func reconcileCleanup(device: String, connection: UUID?) {
        for row in rows where row.deviceID == device && row.checkpoint?.needsRemoteCleanup == true {
            guard let connection else {
                cleanupAttempts[row.id] = nil
                continue
            }
            guard cleanupAttempts[row.id] != connection else { continue }
            cleanupAttempts[row.id] = connection
            _ = recoverRestored(row.id)
        }
    }
    @discardableResult func recoverRestored(_ id: UUID, cancel: Bool = false) -> Bool {
        guard let row = work[id], row.checkpoint != nil else { return false }
        guard [.paused, .checking, .cancelling].contains(row.phase) else { return !cancel }
        guard row.checkpoint?.transport != nil else {
            work[id]?.recoveryFailure = .unknownTransport
            publish()
            return true
        }
        guard let restoreOperation else {
            work[id]?.recoveryFailure = .unavailable
            publish()
            return true
        }
        work[id]?.recoveryFailure = nil
        reconcile(id) { [weak self] _ in
            guard let self else { throw CancellationError() }
            var cancelling = cancel || row.phase == .cancelling
            do {
                let result: RestoredFileTransferResult
                do {
                    result = try await restoreOperation(row, cancel)
                } catch is CancellationError
                    where Task.isCancelled && !cancelling && !fencedDevices.contains(row.deviceID)
                {
                    cancelling = true
                    result = try await Task { try await restoreOperation(row, true) }.value
                }
                work[id]?.result = result.url
                work[id]?.registration = result.registration
                if result.phase == .completed { work[id]?.confirmedBytes = row.preparedBytes ?? row.confirmedBytes }
                return result.phase
            } catch let failure as FileTransferRecoveryFailure {
                work[id]?.recoveryFailure = failure
                return cancelling ? .cancelling : row.phase
            } catch ProductError.changedDevice {
                work[id]?.recoveryFailure = .changedDevice
                return row.phase
            } catch {
                switch error {
                case BulkTransferError.checking, BulkTransferError.cancellationPending,
                    BulkTransferError.cancelled,
                    BulkTransferError.sourceChanged, BulkTransferError.invalidAcknowledgement:
                    throw error
                case BulkTransferError.remote(let code)
                where [.expired, .not_found, .source_changed, .corrupt].contains(code): throw error
                default:
                    let sending = row.checkpoint?.stagingURL == nil
                    let issue = FileTransferIssue.classify(error, direction: sending ? .send : .receive)
                    if issue == .macStorage && (sending || work[id]?.confirmedBytes == 0) {
                        work[id]?.recoveryFailure = .refused(issue)
                        return .failed
                    }
                    work[id]?.recoveryFailure = issue == .other || issue == .stalled ? .unavailable : .refused(issue)
                    return cancelling ? .cancelling : row.phase
                }
            }
        }
        return true
    }
    func recoveryProgress(_ id: UUID, bytes: Int64, total: Int64) {
        guard let row = work[id], bytes >= 0, bytes <= total, row.preparedBytes == total else { return }
        work[id]?.confirmedBytes = bytes
        if bytes < row.confirmedBytes || bytes == total || Date().timeIntervalSince(row.updated) >= 0.1 {
            work[id]?.updated = Date()
            publish()
        }
    }
    func resolveSend(_ id: UUID, source: URL, session: QueuedFileTransferSession, folderToken: String? = nil) {
        guard work[id]?.deviceID == session.peer.deviceID else {
            reject(id, reason: .sourceChanged)
            return
        }
        resolve(id) { [weak self] id in
            guard let self else { throw CancellationError() }
            try await session.send(
                source, folderToken: folderToken,
                progress: { update in
                    await self.confirmed(id, update: update)
                }, state: { transferID, phase in await self.observed(id, transferID: transferID, phase: phase) })
            if work[id]?.failure == .corrupt { throw BulkTransferError.invalidAcknowledgement }
            return nil
        }
    }
    private func confirmed(_ id: UUID, update: DirectFileTransferProgressUpdate) {
        guard work[id] != nil else { return }
        do {
            if work[id]?.preparedBytes != update.totalBytes { try prepared(id, total: update.totalBytes) }
            try progress(id, confirmed: update.completedBytes)
        } catch {
            work[id]?.failure = .corrupt
            publish()
        }
    }
    func observed(_ id: UUID, transferID: String, phase: FileTransferPhase) {
        work[id]?.transferID = transferID
        if phase == .checking || phase == .cancelling { work[id]?.phase = phase }
        publish()
    }
    func quiesce(deviceID: String) async {
        fencedDevices.insert(deviceID)
        for id in order where work[id]?.deviceID == deviceID {
            preparationDeadlines.removeValue(forKey: id)?.cancel()
            operations[id] = nil
            queuedRecovery.remove(id)
        }
        if let active, work[active]?.deviceID == deviceID {
            task?.cancel()
            await task?.value
        }
        for id in order where work[id]?.deviceID == deviceID { work[id] = nil }
        order.removeAll { work[$0] == nil }
        publish()
        startNext()
    }
    func resumeAfterPairing(deviceID: String) { fencedDevices.remove(deviceID) }
    func resolve(_ id: UUID, operation: @escaping Operation) {
        guard work[id]?.phase == .preparing else { return }
        preparationDeadlines.removeValue(forKey: id)?.cancel()
        operations[id] = { .saved(try await operation($0)) }
        startNext()
    }
    func reject(_ id: UUID, reason: FileTransferWork.Failure) {
        guard work[id]?.phase == .preparing, active != id else { return }
        preparationDeadlines.removeValue(forKey: id)?.cancel()
        operations[id] = nil
        work[id]?.phase = .failed
        work[id]?.failure = reason
        work[id]?.updated = Date()
        publish()
        startNext()
    }
    func prepared(_ id: UUID, total: Int64) throws {
        guard total >= 0, work[id] != nil else { throw BulkTransferError.sourceChanged }
        work[id]?.preparedBytes = total
        work[id]?.confirmedBytes = 0
        publish()
    }
    func progress(_ id: UUID, confirmed: Int64) throws {
        guard let value = work[id], let total = value.preparedBytes,
            confirmed >= value.confirmedBytes, confirmed <= total
        else { throw BulkTransferError.invalidAcknowledgement }
        work[id]?.confirmedBytes = confirmed
        if Date().timeIntervalSince(value.updated) >= 0.1 || confirmed == total {
            work[id]?.updated = Date()
            publish()
        }
    }
    func reconcile(_ id: UUID, operation: @escaping @MainActor (UUID) async throws -> FileTransferPhase) {
        guard let phase = work[id]?.phase, [.paused, .checking, .cancelling].contains(phase), active != id else {
            return
        }
        queuedRecovery.insert(id)
        work[id]?.phase = .preparing
        operations[id] = { .reconciled(try await operation($0)) }
        publish()
        startNext()
    }
    func cancel(_ id: UUID) {
        guard let value = work[id], !terminal(value.phase) else { return }
        if active == id {
            task?.cancel()
        } else if value.phase == .preparing {
            preparationDeadlines.removeValue(forKey: id)?.cancel()
            operations[id] = nil
            let recovering = queuedRecovery.remove(id) != nil
            work[id]?.phase = recovering ? .cancelling : .cancelled
            work[id]?.updated = Date()
            publish()
            if recovering { _ = recoverRestored(id, cancel: true) }
            startNext()
        }
    }
    func retirePausedUpload(matching id: UUID) {
        guard let current = work[id], let transfer = current.transferID else { return }
        for row in rows
        where row.id != id && row.phase == .paused && row.deviceID == current.deviceID && row.transferID == transfer {
            work[row.id] = nil
        }
    }
    func clearCompleted() {
        for id in order
        where work[id].map({ terminal($0.phase) || ($0.phase == .checking && $0.displayedPhase == .completed) }) == true
        {
            work[id] = nil
            cleanupAttempts[id] = nil
        }
        order.removeAll { work[$0] == nil }
        publish()
    }
    private func terminal(_ phase: FileTransferPhase) -> Bool { [.completed, .cancelled, .failed].contains(phase) }
    private func publish() {
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        var completed = 0
        for id in order.reversed() {
            guard let row = work[id], terminal(row.phase) else { continue }
            completed += 1
            if completed > historyLimit || row.updated < cutoff { work[id] = nil }
        }
        if order.count != work.count { order.removeAll { work[$0] == nil } }
        rows = order.compactMap { work[$0] }
    }
    private func startNext() {
        guard active == nil,
            let id = order.first(where: { work[$0]?.phase == .preparing && !fencedDevices.contains(work[$0]!.deviceID) }
            )
        else { return }
        guard let operation = operations.removeValue(forKey: id) else { return }
        queuedRecovery.remove(id)
        active = id
        work[id]?.phase = .transferring
        publish()
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                active = nil
                task = nil
                publish()
                startNext()
            }
            do {
                switch try await operation(id) {
                case .saved(let url):
                    work[id]?.result = url
                    work[id]?.phase = .completed
                case .reconciled(let phase): work[id]?.phase = phase
                }
            } catch BulkTransferError.checking { work[id]?.phase = .checking } catch BulkTransferError
                .cancellationPending
            { work[id]?.phase = .cancelling } catch BulkTransferError.paused {
                work[id]?.phase = .paused
            } catch BulkTransferError.cancelled { work[id]?.phase = .cancelled } catch is CancellationError {
                work[id]?.phase = .cancelled
            } catch DeviceStoreAccessError.removed {
                work[id]?.phase = .failed
                work[id]?.failure = .sourceChanged
            } catch BulkTransferError.invalidAcknowledgement {
                work[id]?.phase = .failed
                work[id]?.failure = .corrupt
            } catch BulkTransferError.sourceChanged {
                work[id]?.phase = .failed
                work[id]?.failure = .sourceChanged
            } catch BulkTransferError.remote(let code) {
                work[id]?.phase = .failed
                switch code {
                case .space: work[id]?.failure = .storage
                case .expired: work[id]?.failure = .expired
                case .permission: work[id]?.failure = .permission
                case .corrupt: work[id]?.failure = .corrupt
                case .not_found: work[id]?.failure = .notFound
                case .busy: work[id]?.failure = .busy
                case .source_changed: work[id]?.failure = .sourceChanged
                default: work[id]?.failure = .transport
                }
            } catch {
                work[id]?.phase = .failed
                work[id]?.failure = .transport
            }
            work[id]?.updated = Date()
        }
    }
}
