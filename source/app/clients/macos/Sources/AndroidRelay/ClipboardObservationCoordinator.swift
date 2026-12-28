import AndroidRelayCore
import Combine
import Foundation

enum ClipboardCapturedContent: Sendable {
    case text(String), image(ClipboardImageRepresentation), protected, empty, unsupported
}

enum ClipboardCaptureAccess: Equatable, Sendable { case legacy, allowed, mayPrompt, denied, unknown }
enum ClipboardCaptureIssue: Error, Equatable, Sendable {
    case accessDenied, permissionRequired, unavailable, expired
}

@MainActor final class ClipboardObservationCoordinator: ObservableObject {
    @Published private(set) var lastDelivery: ClipboardDeliveryResult?
    @Published private(set) var captureFailed = false
    @Published private(set) var captureIssue: ClipboardCaptureIssue?
    @Published private(set) var hasPendingDelivery = false
    @Published private(set) var protectedCopy: ClipboardHistorySource?
    private(set) var historyObservedChangeCount: Int?
    private var savedHistoryCopy: (changeCount: Int, id: String)?
    var appliedHistoryItemID: String? {
        guard lastDelivery == .applied, let savedHistoryCopy,
            savedHistoryCopy.changeCount == observedCount
        else { return nil }
        return savedHistoryCopy.id
    }
    private struct Copy {
        let count: Int
        let at: Date
        let deadline: ContinuousClock.Instant
        let content: ClipboardCapturedContent
        let epoch: Int
        let source: ClipboardHistorySource
        var byteCount: Int64 {
            switch content {
            case .text(let value): Int64(value.utf8.count)
            case .image(let value): Int64(value.data.count)
            case .protected, .empty, .unsupported: 0
            }
        }
    }
    private struct Capture {
        let count: Int
        let epoch: Int
        let at: Date
        let deadline: ContinuousClock.Instant
        let historyGeneration: UUID
        let source: ClipboardHistorySource
        var attempts = 0
        var nextRead: ContinuousClock.Instant
    }
    private var capture: Capture?
    private var lastAccess: ClipboardCaptureAccess?
    private struct CapturePolicy: Equatable {
        let history: Bool
        let send: Bool
    }
    private var capturePolicy: CapturePolicy?
    private let clockNow: () -> ContinuousClock.Instant
    private let sleepUntil: (ContinuousClock.Instant) async throws -> Void
    private let maximumCaptureAttempts = 3
    private let pendingLifetime: Duration
    private var observedCount: Int?
    private var pending: Copy? {
        didSet {
            if hasPendingDelivery != (pending != nil) { hasPendingDelivery = pending != nil }
            expiryTask?.cancel()
            expiryTask = nil
            if let copy = pending {
                let sleepUntil = sleepUntil
                expiryTask = Task { [weak self] in
                    do { try await sleepUntil(copy.deadline) } catch { return }
                    self?.expirePendingIfNeeded()
                }
            }
        }
    }
    private var pendingHistory: [Copy] = []
    private var readTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var nextSend = Date.distantPast
    private var nextSave = Date.distantPast
    private var saveAttempts = 0
    private var sendAttempts = 0
    private var generation = UUID()
    private var historyGeneration = UUID()
    private var receiveGeneration = UUID()
    private var activeEpoch: Int?
    private var acceptingObservations = true
    private(set) var reads = 0
    init(
        pendingLifetime: Duration = .seconds(ClipboardTuning.pendingCopyLifetime),
        clockNow: @escaping () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0, clock: .continuous)
        }
    ) {
        self.pendingLifetime = pendingLifetime
        self.clockNow = clockNow
        self.sleepUntil = sleepUntil
    }
    deinit {
        readTask?.cancel()
        sendTask?.cancel()
        historyTask?.cancel()
        receiveTask?.cancel()
        expiryTask?.cancel()
    }

    func baseline(changeCount: Int) {
        generation = UUID()
        readTask?.cancel()
        readTask = nil
        sendTask?.cancel()
        sendTask = nil
        pending = nil
        lastDelivery = nil
        savedHistoryCopy = nil
        observedCount = changeCount
        historyObservedChangeCount = changeCount
        capture = nil
    }
    func cancelHistorySave() {
        historyGeneration = UUID()
        historyTask?.cancel()
        historyTask = nil
        pendingHistory.removeAll()
        savedHistoryCopy = nil
    }
    func reset(changeCount: Int) {
        generation = UUID()
        receiveGeneration = UUID()
        cancelHistorySave()
        readTask?.cancel()
        readTask = nil
        sendTask?.cancel()
        sendTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        pending = nil
        activeEpoch = nil
        lastDelivery = nil
        capture = nil
        lastAccess = nil
        capturePolicy = nil
        captureIssue = nil
        captureFailed = false
        protectedCopy = nil
        baseline(changeCount: changeCount)
    }
    func quiesce() async {
        acceptingObservations = false
        let tasks = [readTask, sendTask, historyTask, receiveTask, expiryTask].compactMap { $0 }
        reset(changeCount: 0)
        for task in tasks { await task.value }
    }
    func observe(
        changeCount: Int, epoch: Int, historyEnabled: Bool, sendEnabled: Bool,
        history: ClipboardHistoryStore, source: ClipboardHistorySource = .mac,
        access: ClipboardCaptureAccess = .legacy,
        read: @escaping @MainActor () async throws -> ClipboardCapturedContent
    ) {
        guard acceptingObservations else { return }
        if activeEpoch != epoch {
            generation = UUID()
            readTask?.cancel()
            readTask = nil
            sendTask?.cancel()
            sendTask = nil
            pending = nil
            capture = nil
            activeEpoch = epoch
            captureIssue = nil
            captureFailed = false
        }
        let policy = CapturePolicy(history: historyEnabled, send: sendEnabled)
        if let previousPolicy = capturePolicy, previousPolicy != policy {
            generation = UUID()
            readTask?.cancel()
            readTask = nil
            sendTask?.cancel()
            sendTask = nil
            pending = nil
            capture = nil
            captureIssue = nil
            captureFailed = false
        }
        capturePolicy = policy
        if !sendEnabled, pending != nil || sendTask != nil {
            generation = UUID()
            readTask?.cancel()
            readTask = nil
            sendTask?.cancel()
            sendTask = nil
            pending = nil
        }
        if !historyEnabled {
            if !pendingHistory.isEmpty || historyTask != nil { cancelHistorySave() }
            if history.current != nil { history.clearCurrent() }
        }
        guard let previous = observedCount else {
            baseline(changeCount: changeCount)
            return
        }
        let now = clockNow()
        if previous != changeCount {
            observedCount = changeCount
            lastDelivery = nil
            protectedCopy = nil
            captureIssue = nil
            captureFailed = false
            generation = UUID()
            readTask?.cancel()
            readTask = nil
            sendTask?.cancel()
            sendTask = nil
            pending = nil
            capture = Capture(
                count: changeCount, epoch: epoch, at: Date(),
                deadline: now + pendingLifetime, historyGeneration: historyGeneration, source: source, nextRead: now)
        }
        guard historyEnabled || sendEnabled else {
            generation = UUID()
            readTask?.cancel()
            readTask = nil
            sendTask?.cancel()
            sendTask = nil
            pending = nil
            capture = nil
            captureIssue = nil
            captureFailed = false
            lastAccess = access
            return
        }
        let accessChanged = lastAccess != access
        lastAccess = access
        if access == .denied || access == .unknown {
            if previous != changeCount || (capture != nil && history.current != nil) { history.clearCurrent() }
            if readTask != nil || sendTask != nil || pending != nil {
                generation = UUID()
                readTask?.cancel()
                readTask = nil
                sendTask?.cancel()
                sendTask = nil
                pending = nil
            }
            captureIssue = access == .denied ? .accessDenied : .permissionRequired
            captureFailed = false
            return
        }
        guard var attempt = capture, attempt.count == changeCount, attempt.epoch == epoch else {
            if accessChanged {
                captureIssue = nil
                captureFailed = false
            }
            return
        }
        guard now < attempt.deadline else {
            capture = nil
            if accessChanged || captureIssue == nil {
                captureIssue = .expired
                captureFailed = false
            }
            return
        }
        if accessChanged && access == .allowed {
            attempt.attempts = 0
            attempt.nextRead = now
            capture = attempt
        }
        guard readTask == nil else { return }
        if access == .mayPrompt && attempt.attempts > 0 {
            captureIssue = .permissionRequired
            captureFailed = false
            return
        }
        guard attempt.attempts < maximumCaptureAttempts, now >= attempt.nextRead else { return }
        attempt.attempts += 1
        capture = attempt
        reads += 1
        let token = generation
        readTask = Task { [weak self] in
            guard let self else { return }
            defer { if token == generation { readTask = nil } }
            do {
                let content = try await read()
                guard !Task.isCancelled, token == generation else { return }
                guard clockNow() < attempt.deadline else {
                    capture = nil
                    captureIssue = .expired
                    captureFailed = false
                    return
                }
                capture = nil
                captureFailed = false
                captureIssue = nil
                if case .protected = content { protectedCopy = attempt.source }
                switch content {
                case .protected, .empty, .unsupported:
                    historyObservedChangeCount = changeCount
                    history.clearCurrent()
                case .text, .image:
                    let copy = Copy(
                        count: changeCount, at: attempt.at, deadline: attempt.deadline,
                        content: content, epoch: epoch, source: attempt.source)
                    if sendEnabled && attempt.source != .phone {
                        pending = copy
                        nextSend = .distantPast
                        sendAttempts = 0
                    }
                    if historyEnabled && attempt.historyGeneration == historyGeneration {
                        guard copy.byteCount <= history.payloadLimitBytes else {
                            historyObservedChangeCount = changeCount
                            savedHistoryCopy = nil
                            history.clearCurrent()
                            return
                        }
                        if pendingHistory.isEmpty {
                            nextSave = .distantPast
                            saveAttempts = 0
                        }
                        pendingHistory.append(copy)
                        var bytes = pendingHistory.reduce(Int64(0)) { $0 + $1.byteCount }
                        while pendingHistory.count > history.retentionLimit || bytes > history.payloadLimitBytes {
                            bytes -= pendingHistory.removeFirst().byteCount
                        }
                        saveHistory(history)
                    }
                }
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                history.clearCurrent()
                let issue = (error as? ClipboardCaptureIssue) ?? .unavailable
                captureIssue = issue
                captureFailed = issue == .unavailable
                if var retry = capture {
                    retry.nextRead = clockNow() + .seconds(retry.attempts == 1 ? 1 : 2)
                    capture = retry
                }
            }
        }
    }
    func saveHistory(_ history: ClipboardHistoryStore) {
        guard acceptingObservations else { return }
        guard historyTask == nil, Date() >= nextSave, let copy = pendingHistory.first else { return }
        let token = historyGeneration
        historyTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if token == historyGeneration {
                    historyTask = nil
                    saveHistory(history)
                }
            }
            do {
                if history.loadState == .locked || history.loadState == .failed { try await history.reload() }
                guard token == historyGeneration else { return }
                let id = try await history.saveObservedCopy(copy.content, source: copy.source, changeCount: copy.count)
                if token == historyGeneration {
                    saveAttempts = 0
                    historyObservedChangeCount = copy.count
                    savedHistoryCopy = id.map { (copy.count, $0) }
                    if pendingHistory.first?.count == copy.count { pendingHistory.removeFirst() }
                    if observedCount != copy.count, history.current?.item.id == id { history.clearCurrent() }
                    if lastDelivery == .applied, observedCount == copy.count, let id { history.markSentToPhone(id: id) }
                }
            } catch {
                guard token == historyGeneration else { return }
                switch error {
                case ClipboardHistoryStoreError.oversizedText, ClipboardHistoryStoreError.oversizedImage,
                    ClipboardHistoryStoreError.invalidImage, ClipboardHistoryStoreError.historyFull,
                    ClipboardHistoryStoreError.loadIncomplete:
                    historyObservedChangeCount = copy.count
                    if pendingHistory.first?.count == copy.count { pendingHistory.removeFirst() }
                    if observedCount == copy.count {
                        if case .text(let value) = copy.content,
                            (error as? ClipboardHistoryStoreError) != .loadIncomplete,
                            !ClipboardTextPrivacy.requiresOneTime(value)
                        {
                            let id = UUID().uuidString
                            let item = ClipboardHistoryItem(
                                id: id, kind: .text, createdAt: copy.at, isPinned: false,
                                text: value, imagePasteboardType: nil, byteCount: value.utf8.count, source: copy.source,
                                fingerprint: id)
                            history.setCurrent(
                                ClipboardCurrentItem(
                                    item: item, source: copy.source, copiedAt: copy.at,
                                    isOnPhone: copy.source == .phone || lastDelivery == .applied))
                            savedHistoryCopy = (copy.count, id)
                        } else {
                            savedHistoryCopy = nil
                            history.clearCurrent()
                        }
                    }
                default:
                    saveAttempts = min(saveAttempts + 1, 5)
                    nextSave = Date().addingTimeInterval(min(30, 2 * pow(2, Double(saveAttempts - 1))))
                }
            }
        }
    }
    func deliverIfReady(
        enabled: Bool, connected: Bool, epoch: Int,
        send: @escaping @MainActor (ClipboardCapturedContent, Int, Date) async -> ClipboardDeliveryResult,
        applied: @escaping @MainActor () -> Void
    ) {
        guard acceptingObservations else { return }
        expirePendingIfNeeded()
        guard enabled, connected, sendTask == nil, Date() >= nextSend, let copy = pending, copy.epoch == epoch else {
            return
        }
        let token = generation
        sendTask = Task { [weak self] in
            guard let self else { return }
            let result = await send(copy.content, copy.count, copy.at)
            guard !Task.isCancelled, token == generation, pending?.count == copy.count else { return }
            lastDelivery = result
            sendTask = nil
            if result.retryable {
                sendAttempts = min(sendAttempts + 1, 5)
                nextSend = Date().addingTimeInterval(min(30, pow(2, Double(sendAttempts - 1))))
            } else {
                pending = nil
                if result.confirmedApplied, savedHistoryCopy?.changeCount == copy.count { applied() }
            }
        }
    }
    private func expirePendingIfNeeded() {
        guard let copy = pending, clockNow() >= copy.deadline else { return }
        generation = UUID()
        sendTask?.cancel()
        sendTask = nil
        pending = nil
        lastDelivery = .expired
    }
    func receive(_ operation: @escaping @MainActor () async -> Void) {
        guard acceptingObservations else { return }
        guard receiveTask == nil else { return }
        let token = receiveGeneration
        receiveTask = Task { [weak self] in
            await operation()
            guard let self, token == receiveGeneration else { return }
            receiveTask = nil
        }
    }
}
