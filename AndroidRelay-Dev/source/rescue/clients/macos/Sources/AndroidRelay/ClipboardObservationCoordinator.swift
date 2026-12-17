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
    }
    private struct Capture {
        let count: Int
        let epoch: Int
        let at: Date
        let deadline: ContinuousClock.Instant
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
    private var pendingHistory: Copy?
    private var readTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var nextSend = Date.distantPast
    private var nextSave = Date.distantPast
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
        observedCount = changeCount
        historyObservedChangeCount = changeCount
        capture = nil
    }
    func reset(changeCount: Int) {
        generation = UUID()
        historyGeneration = UUID()
        receiveGeneration = UUID()
        readTask?.cancel()
        readTask = nil
        sendTask?.cancel()
        sendTask = nil
        historyTask?.cancel()
        historyTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        pending = nil
        pendingHistory = nil
        activeEpoch = nil
        lastDelivery = nil
        savedHistoryCopy = nil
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
            pendingHistory = nil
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
                deadline: now + pendingLifetime, nextRead: now)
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
            captureIssue = .expired
            captureFailed = false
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
                if case .protected = content { protectedCopy = source }
                switch content {
                case .protected, .empty, .unsupported:
                    pendingHistory = nil
                    historyObservedChangeCount = changeCount
                    history.clearCurrent()
                case .text, .image:
                    let copy = Copy(
                        count: changeCount, at: attempt.at, deadline: attempt.deadline,
                        content: content, epoch: epoch, source: source)
                    if sendEnabled {
                        pending = copy
                        nextSend = .distantPast
                        sendAttempts = 0
                    }
                    if historyEnabled {
                        pendingHistory = copy
                        nextSave = .distantPast
                        saveHistory(history, source: source)
                    }
                }
            } catch {
                guard !Task.isCancelled, token == generation else { return }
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
    func saveHistory(_ history: ClipboardHistoryStore, source: ClipboardHistorySource = .mac) {
        guard acceptingObservations else { return }
        guard historyTask == nil, Date() >= nextSave, let copy = pendingHistory else { return }
        let token = historyGeneration
        historyTask = Task { [weak self] in
            guard let self else { return }
            defer { if token == historyGeneration { historyTask = nil } }
            do {
                if history.loadState == .locked || history.loadState == .failed { try await history.reload() }
                let item: ClipboardHistoryItem?
                switch copy.content {
                case .text(let text):
                    item = try await history.addText(text, source: copy.source, observedChangeCount: copy.count)
                case .image(let image):
                    item = try await history.addImage(
                        image.data, pasteboardType: image.pasteboardType, source: copy.source,
                        observedChangeCount: copy.count)
                case .protected, .empty, .unsupported: item = nil
                }
                if token == historyGeneration {
                    historyObservedChangeCount = copy.count
                    savedHistoryCopy = item.map { (copy.count, $0.id) }
                    if pendingHistory?.count == copy.count { pendingHistory = nil }
                    if lastDelivery == .applied, observedCount == copy.count, let item {
                        history.markSentToPhone(id: item.id)
                    }
                }
            } catch {
                guard token == historyGeneration else { return }
                switch error {
                case ClipboardHistoryStoreError.oversizedText, ClipboardHistoryStoreError.oversizedImage,
                    ClipboardHistoryStoreError.invalidImage, ClipboardHistoryStoreError.historyFull,
                    ClipboardHistoryStoreError.loadIncomplete:
                    historyObservedChangeCount = copy.count
                    if pendingHistory?.count == copy.count { pendingHistory = nil }
                    if observedCount == copy.count {
                        savedHistoryCopy = nil
                        history.clearCurrent()
                    }
                default: nextSave = Date().addingTimeInterval(2)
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
