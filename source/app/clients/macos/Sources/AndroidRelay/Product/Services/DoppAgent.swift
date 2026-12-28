import AndroidRelayCore
import Combine
import CryptoKit
import Foundation
import OSLog
import Observation

@MainActor final class DoppAgent: ObservableObject {
    @Published var page = DoppPage.auto
    @Published var openNotice: UUID?
    @Published var opened: Set<DoppGroup> = []
    @Published private(set) var book: DoppRuleBook?
    @Published private(set) var issue: String?
    @Published private(set) var working = false
    @Published private(set) var waitingForPhone = false
    @Published var deliveryIssue: String?
    @Published var excludedApp: DoppApp?
    private let ready: () -> Bool
    private let archive: NotificationArchiveStore
    let diagnostics: ProductDiagnostics
    private let visible: (DoppNotice, String) -> Bool
    private let alert: (String, String) async -> Bool
    private let clear: (DoppNotice, String) async -> Bool
    private let summarize: (UUID, String, [DoppNotice]) async throws -> String
    let autoSettings: DoppAutoSettings
    let reminders: any DoppReminderStore
    private let reader: any DoppNoticeReader
    private let announce: @MainActor (UUID?, String, String) async -> Void
    private let waiting: @MainActor (DoppAutoEntry) -> Bool
    var calendar = Calendar.current
    var clock: () -> Date = { Date() }
    private var autoQueue: [DoppIncoming] = []
    private var missedSources = Set<String>()
    private var missedNews: [(id: UUID, title: String, body: String)] = []
    private var draining: Task<Void, Never>?
    private var autoChain: Task<Void, Never>?
    private var digestTimer: Task<Void, Never>?
    private let initialRingPlan: DoppRingPlan
    private var watchers: [AnyCancellable] = []
    private var membershipRevision = 0
    private(set) var selected: String?
    private(set) var selectionID = UUID()
    private(set) var deviceRemoved = false
    private var undoOnLoad = Set<UUID>()
    private var timer: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var writing: Task<Bool, Never>?
    private var editing: Task<Bool, Never>?
    private var pendingMoves: [UUID: DoppAutoEntry] = [:]

    init(
        archive: NotificationArchiveStore, diagnostics: ProductDiagnostics = .shared,
        ready: @escaping () -> Bool = { true },
        visible: @escaping (DoppNotice, String) -> Bool,
        alert: @escaping (String, String) async -> Bool,
        clear: @escaping (DoppNotice, String) async -> Bool,
        summarize: @escaping (UUID, String, [DoppNotice]) async throws -> String,
        autoSettings: DoppAutoSettings? = nil,
        reader: any DoppNoticeReader = DoppDeviceReader(),
        reminders: (any DoppReminderStore)? = nil,
        announce: @escaping @MainActor (UUID?, String, String) async -> Void = { _, _, _ in },
        waiting: @escaping @MainActor (DoppAutoEntry) -> Bool = { _ in true }
    ) {
        self.archive = archive
        self.diagnostics = diagnostics
        self.ready = ready
        self.visible = visible
        self.alert = alert
        self.clear = clear
        self.summarize = summarize
        self.autoSettings = autoSettings ?? .shared
        initialRingPlan = self.autoSettings.ringPlan
        self.reader = reader
        self.reminders = reminders ?? EventKitDoppReminders()
        self.announce = announce
        self.waiting = waiting
        watchers.append(
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.objectWillChange.send()
                    self?.phone?.schedule()
                })
        watchers.append(
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)
                .sink { [weak self] _ in Task { @MainActor in await self?.timeZoneChanged() } })
        watchers.append(
            self.autoSettings.$enabled.combineLatest(self.autoSettings.$digestMinute, self.autoSettings.$digest)
                .dropFirst()
                .sink { [weak self] enabled, _, _ in
                    if !enabled { self?.stopReading() }
                    Task { @MainActor in self?.scheduleDigest() }
                })
        watchers.append(
            self.autoSettings.$appointmentRings.combineLatest(self.autoSettings.$deadlineRings).dropFirst()
                .removeDuplicates { $0 == $1 }
                .sink { [weak self] _ in Task { @MainActor in await self?.reringAll() } })
        observeReader()
    }

    var auto: DoppAutoState { book?.auto ?? DoppAutoState() }
    var phone: DoppPhoneSync?
    var country: @MainActor () -> String? = { nil }
    var messageThreads: @MainActor () -> [AndroidMessageThread] = { [] }
    private var decider: DoppDecider {
        let made = DoppDecider(reader: reader, store: reminders, calendar: calendar, diagnostics: diagnostics)
        made.plan = autoSettings.ringPlan
        made.messageThreads = messageThreads()
        return made
    }

    var needsRingUpdate: Bool {
        guard book != nil else { return false }
        let state = auto
        return
            ((state.ringPlan ?? initialRingPlan) != autoSettings.ringPlan
            || (state.ringTimeZone ?? calendar.timeZone) != calendar.timeZone) && reminders.authorized
    }

    func reringAll(from calendar: Calendar? = nil) async {
        let now = clock()
        await serial { [self] state, decider in
            var before = calendar ?? decider.calendar
            state.rememberRings(initialRingPlan, in: before.timeZone)
            guard reminders.authorized else { return }
            if let zone = state.ringTimeZone { before.timeZone = zone }
            let oldPlan = state.ringPlan ?? initialRingPlan
            for e in state.entries { _ = decider.rering(e, now: now, from: (e, oldPlan, before)) }
            if decider.failure == nil {
                state.ringPlan = decider.plan
                state.ringTimeZone = decider.calendar.timeZone
            }
        }
        objectWillChange.send()
        phone?.schedule(soon: true)
    }

    func timeZoneChanged(to calendar: Calendar = .current) async {
        let before = self.calendar
        self.calendar = calendar
        scheduleDigest()
        timer?.cancel()
        await finishEditing()
        if var current = book, current.rescheduleUpcoming(after: clock(), calendar: self.calendar) {
            book = current
            _ = await save()
        }
        schedule()
        await reringAll(from: before)
    }

    @discardableResult func setTravel(_ id: UUID, minutes: Int) async -> Bool {
        let now = clock()
        let value = minutes > 0 ? min(minutes, 24 * 60) : nil
        guard
            let changed = await serial({ [self] state, decider in
                guard let i = state.entries.firstIndex(where: { $0.id == id }) else { return false }
                var entry = state.entries[i]
                if entry.travel == value { return true }
                entry.travel = value
                let old = (state.entries[i], decider.plan, decider.calendar)
                guard decider.rering(entry, now: now, from: old) || isElsewhere(entry.reminder) else { return false }
                state.entries[i] = entry
                if let value { state.lastTravel = value }
                return true
            })
        else { return false }
        if changed {
            phone?.schedule(soon: true)
        } else {
            showReminderFailure(.move, reminder: auto.entries.first { $0.id == id }?.reminder)
        }
        return changed
    }

    @discardableResult func refreshReminders() async -> [String: DoppReminderTime] {
        let now = clock()
        let before = book?.auto
        guard before?.entries.isEmpty == false else { return [:] }
        guard
            let (times, failure) = await serial({ state, decider in
                (decider.refresh(&state, now: now), decider.failure)
            })
        else { return [:] }
        if let failure { showReminderFailure(failure) }
        if book?.auto == before {
            objectWillChange.send()
            phone?.schedule()
        }
        return times
    }

    @discardableResult func reschedule(
        _ id: UUID, at: Date? = nil, advance: Int? = nil, fromPhone: Bool = false,
        pickedAt: Date? = nil, prior: DoppAutoEntry.Previous? = nil, previous: [DoppAutoEntry.Previous]? = nil
    ) async -> Bool {
        let now = clock()
        let changed = await serial(requiresSave: true, moving: id) { state, decider in
            decider.reschedule(
                id, at: at, advance: advance, fromPhone: fromPhone, pickedAt: pickedAt, prior: prior,
                previous: previous,
                state: &state, now: now)
        }
        guard changed == true else {
            if changed == nil { diagnostics.recordDopp(.move) }
            showReminderFailure(.move, reminder: auto.entries.first { $0.id == id }?.reminder)
            return false
        }
        if !fromPhone { phone?.schedule(soon: true) }
        return true
    }

    @discardableResult func restoreAuto(_ id: UUID, pickedAt: Date? = nil) async -> Bool {
        let now = clock()
        let result = await serial(requiresSave: true, moving: id) { state, decider in
            (decider.restore(id, state: &state, now: now, pickedAt: pickedAt), decider.failure)
        }
        guard result?.0 == true else {
            if let failure = result?.1 { showReminderFailure(failure) }
            return false
        }
        if pickedAt == nil { phone?.schedule(soon: true) }
        return true
    }

    @discardableResult func remindAt(_ id: UUID, at: Date, fromPhone: Bool = false) async -> Bool {
        guard let device = book?.device, await canAddReminder(fromPhone: fromPhone) else { return false }
        let now = clock()
        guard
            let (made, failure) = await editReminders(
                for: device,
                { state, decider in
                    (decider.remindAt(id, at: at, fromPhone: fromPhone, state: &state, now: now), decider.failure)
                })
        else { return false }
        guard let made else {
            if !fromPhone { showReminderFailure(failure ?? .add) }
            return false
        }
        if book?.device == device, at > now { await tell(made) }
        return true
    }

    private func stopReading() {
        draining?.cancel()
        draining = nil
        autoQueue.removeAll()
        missedSources = []
        missedNews = []
    }

    private func enqueueAuto(
        _ incoming: [AndroidNotificationSnapshot], review: [DoppIncoming], missed: [AndroidNotificationSnapshot]
    ) {
        let since = (autoSettings.since ?? .distantPast).addingTimeInterval(-60)
        let memory = auto.memory
        var known = Set(auto.read).union(autoQueue.map(\.source)).union(review.map(\.source))
        var fresh = [DoppIncoming]()
        func add(_ rows: [AndroidNotificationSnapshot]) {
            for n in rows.reversed() where DoppNotice.eligible(n, memory: memory) {
                let item = DoppIncoming(n)
                guard item.date >= since, known.insert(item.source).inserted else { continue }
                fresh.append(item)
            }
        }
        add(missed)
        missedSources.formUnion(fresh.map(\.source))
        add(incoming)
        autoQueue.append(contentsOf: fresh)
        autoQueue.append(contentsOf: review)
        readNext()
    }

    var readingIssue: String? {
        autoSettings.enabled ? reader.availabilityIssue.map(DoppNoticeFailure.model.message) : nil
    }

    private func observeReader() {
        let issue = withObservationTracking {
            reader.availabilityIssue
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeReader() }
        }
        if issue == nil { readNext() }
    }

    private func readNext() {
        guard draining == nil, autoSettings.enabled, let next = autoQueue.first else { return }
        if reader.availabilityIssue != nil {
            diagnostics.recordDopp(.model)
            return
        }
        draining = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let now = clock()
            let result = await serial { state, decider in
                let made = await decider.handle(next, state: &state, now: now)
                return (made, decider.failure, decider.unsaved)
            }
            guard !Task.isCancelled else { return }
            guard let (made, failure, unsaved) = result else {
                draining = nil
                return
            }
            if let unsaved { showReminderFailure(unsaved) }
            autoQueue.removeAll { $0.source == next.source }
            let missed = missedSources.remove(next.source) != nil
            let news = self.news(next, made: made, failure: failure)
            if missed {
                missedNews += news
            } else {
                for item in news { await announce(item.id, item.title, item.body) }
            }
            if missedSources.isEmpty { await tellMissed() }
            guard !Task.isCancelled else { return }
            draining = nil
            readNext()
        }
    }

    private func news(_ next: DoppIncoming, made: [DoppAutoEntry], failure: DoppNoticeFailure?) -> [(
        id: UUID, title: String, body: String
    )] {
        if auto.memory.appForNotice(next.package, next.profile, next.isCurrent)?.priority == .excluded { return [] }
        if !auto.read.contains(next.source) {
            if let failure {
                deliveryIssue = failure.message(DoppSummaryMethod.deviceIssue ?? L10n.render("알림을 불러오지 못했어요"))
            }
            return []
        }
        if autoSettings.callNow, let call = auto.sorted.first(where: { $0.source == next.source }),
            let title = call.call
        {
            return [(call.id, title, call.callText ?? call.line)]
        }
        return made.compactMap { entry in
            DoppAutoWords.banner(entry, calendar: calendar).map { (entry.id, entry.title, $0) }
        }
    }

    private func tellMissed() async {
        let news = missedNews
        missedNews = []
        if news.count == 1 { await announce(news[0].id, news[0].title, news[0].body) }
        guard news.count > 1 else { return }
        let lines = news.prefix(4).map { $0.title + ", " + $0.body.prefix { $0 != "\n" } }
        await announce(UUID(), L10n.render("그동안 온 알림에서 \(news.count)개를 챙겼어요"), lines.joined(separator: "\n"))
    }

    func settleAuto() async {
        while let draining { await draining.value }
        await autoChain?.value
    }

    private func recoverMoves(_ state: inout DoppAutoState) -> [UUID] {
        guard !pendingMoves.isEmpty else { return [] }
        var recovered = [UUID]()
        for i in state.entries.indices {
            if let pending = pendingMoves[state.entries[i].id] {
                state.entries[i] = pending
                recovered.append(pending.id)
            }
        }
        return recovered
    }

    @discardableResult private func serial<T: Sendable>(
        requiresSave: Bool = false, moving: UUID? = nil, saveEdits: Bool = false,
        _ op: @escaping @MainActor (inout DoppAutoState, DoppDecider) async -> T
    ) async -> T? {
        guard book != nil else { return nil }
        let selection = selectionID
        let previous = autoChain
        let decider = self.decider
        let task = Task { @MainActor [weak self] () -> T? in
            await previous?.value
            guard !Task.isCancelled, let self, self.selectionID == selection else { return nil }
            var state = self.book?.auto ?? DoppAutoState()
            let recovered = self.recoverMoves(&state)
            let result = await op(&state, decider)
            guard self.selectionID == selection else { return nil }
            if (!requiresSave || decider.failure != nil) && self.book?.auto == state { return result }
            let changed = state
            let saved = await self.update(saveFirst: requiresSave) { $0.auto = changed }
            if saved || !requiresSave {
                for id in recovered { self.pendingMoves[id] = nil }
            }
            if !saved && requiresSave && decider.failure == nil, let moving {
                self.pendingMoves[moving] = changed.entries.first { $0.id == moving }
            }
            return self.selectionID == selection && (saved || (!requiresSave && !saveEdits)) ? result : nil
        }
        autoChain = Task {
            await withTaskCancellationHandler {
                _ = await task.value
            } onCancel: {
                task.cancel()
                previous?.cancel()
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func tell(_ entry: DoppAutoEntry) async {
        guard let body = DoppAutoWords.banner(entry, calendar: calendar) else { return }
        await announce(entry.id, entry.title, body)
    }

    func undoFromBanner(_ id: UUID) async -> Bool {
        if book == nil, issue == nil, !deviceRemoved {
            undoOnLoad.insert(id)
            return false
        }
        return await undoAuto(id)
    }

    @discardableResult func undoAuto(_ id: UUID, for device: String? = nil, pickedAt: Date? = nil) async -> Bool {
        let now = pickedAt ?? clock()
        guard
            let (undone, failure) = await editReminders(
                for: device,
                { state, decider in
                    let undone =
                        state.entries.contains { $0.id == id && $0.undone } || decider.undo(id, state: &state, now: now)
                    return (undone, decider.failure)
                })
        else { return false }
        if !undone {
            showReminderFailure(failure ?? .remove, reminder: auto.entries.first { $0.id == id }?.reminder, undo: true)
        }
        return undone
    }

    private func canAddReminder(fromPhone: Bool) async -> Bool {
        if await reminders.accessForDopp(diagnostics) {
            autoSettings.accessDenied = false
            if deliveryIssue == Self.accessFailure { deliveryIssue = nil }
            return true
        }
        autoSettings.accessDenied = true
        if !fromPhone { showReminderFailure(.access) }
        return false
    }

    static var undoFailure: String { L10n.render("미리 알림을 되돌리지 못했어요. 다시 시도해 주세요.") }
    private static var accessFailure: String {
        DoppNoticeFailure.access.message(L10n.render("미리 알림 접근이 꺼져 있어요. 시스템 설정에서 켜 주세요."))
    }

    private func isElsewhere(_ reminder: String?) -> Bool {
        reminder.map { reminders.authorized && reminders.status($0) != .missing && !reminders.owns($0) } == true
    }

    private func showReminderFailure(_ failure: DoppNoticeFailure, reminder: String? = nil, undo: Bool = false) {
        deliveryIssue =
            reminders.authorized
            ? failure.message(
                failure == .move && isElsewhere(reminder)
                    ? L10n.render("Apple 미리 알림의 다른 목록에 있어서 여기서 바꿀 수 없어요.")
                    : undo || failure == .remove ? Self.undoFailure : L10n.render("미리 알림에 저장하지 못했어요. 다시 시도해 주세요."))
            : Self.accessFailure
    }

    func correct(_ row: DoppSortedNotice, _ change: DoppCorrection.Change, collections: ProductCollections) async {
        let now = clock()
        let result = await serial(requiresSave: true) { state, decider in
            var original: DoppIncoming?
            if let n = collections.doppNotice(row.source), !collections.notificationsAreStale,
                collections.permitsNotificationDetail(n.id), DoppNotice.eligible(n, memory: state.memory)
            {
                original = DoppIncoming(n)
            }
            return await decider.correct(row.id, change: change, original: original, state: &state, now: now)
        }
        switch result {
        case .undoFailed: showReminderFailure(.remove)
        case .addFailed: showReminderFailure(.add)
        case .readFailed:
            deliveryIssue = DoppNoticeFailure.reading.message(
                DoppSummaryMethod.deviceIssue ?? L10n.render("알림을 불러오지 못했어요"))
        case .saved, nil: break
        }
    }

    func setPriority(_ priority: DoppPriority, for record: DoppSortedNotice, app: Bool) async {
        let previous = await serial(requiresSave: true) { state, _ in
            let previous =
                state.memory.appForNotice(record.package, record.profile, record.isCurrent) ?? DoppApp(record.appSource)
            state.memory.setPriority(priority, for: record, app: app)
            return previous
        }
        if app && priority == .excluded { excludedApp = previous }
    }

    func cancelExclusion() async {
        guard let previous = excludedApp else { return }
        await serial { state, _ in
            if let i = state.memory.apps.firstIndex(where: { $0.id == previous.id && !$0.enabled }) {
                state.memory.apps[i].choose(previous.choice)
            }
        }
        excludedApp = nil
    }

    func updateAppParts(_ parts: [String: DoppAppKind]) async -> Int {
        await serial { state, _ in state.memory.applyParts(parts) } ?? 0
    }

    @discardableResult func chooseApp(_ action: DoppPhoneContract.Action) async -> Bool {
        let changed = await serial(requiresSave: true) { state, _ in state.memory.applyChoice(action) }
        if changed == true, excludedApp?.id == action.id { excludedApp = nil }
        return changed != nil
    }

    func setMemory(_ memory: DoppMemory, for device: String, original: DoppMemory? = nil) async -> Bool {
        guard book?.device == device else { return false }
        let saved =
            await serial(requiresSave: true) { state, _ in
                if original?.mine != memory.mine { state.memory.mine = memory.mine }
                if let original {
                    state.memory.applyPeople(memory.people, original: original.people)
                } else {
                    state.memory.people = memory.people
                }
                for app in memory.apps where DoppApp.isAppPackage(app.package) {
                    if let i = state.memory.apps.firstIndex(where: { $0.id == app.id }) {
                        if let time = app.chosenAt, time > (state.memory.apps[i].chosenAt ?? 0) {
                            state.memory.apps[i].choose(app.choice, at: time)
                        }
                    } else {
                        state.memory.apps.append(app)
                    }
                }
                return true
            } ?? false
        if let app = excludedApp, auto.memory.app(app.package, app.profile)?.enabled == true { excludedApp = nil }
        return saved
    }

    @discardableResult func doneAuto(_ id: UUID, pickedAt: Date? = nil) async -> Bool {
        let now = pickedAt ?? clock()
        guard
            let (done, failure) = await serial({ state, decider in
                let done = decider.done(id, state: &state, now: now)
                if done { state.seeEntry(id) }
                return (done, decider.failure)
            })
        else { return false }
        if !done { showReminderFailure(failure ?? .complete) }
        return done
    }

    @discardableResult func remindAuto(_ id: UUID, fromPhone: Bool = false) async -> Bool {
        guard let device = book?.device, await canAddReminder(fromPhone: fromPhone) else { return false }
        let now = clock()
        guard
            let (result, failure) = await editReminders(
                for: device,
                { state, decider in
                    (decider.remind(id, fromPhone: fromPhone, state: &state, now: now), decider.failure)
                })
        else { return false }
        switch result {
        case .added(let made)?: if book?.device == device, let due = made.due, due > now { await tell(made) }
        case .notSaved?:
            if !fromPhone { showReminderFailure(failure ?? .add) }
            return false
        default: break
        }
        return true
    }

    func seeRecord(_ id: UUID) async {
        await serial { state, _ in
            if let i = state.sorted.firstIndex(where: { $0.id == id }) {
                state.sorted[i].seen = true
            } else {
                state.seeEntry(id)
            }
        }
    }

    @discardableResult func meetCall(_ id: UUID, at: Date, entry: UUID? = nil, fromPhone: Bool = false) async -> Bool {
        guard let device = book?.device, await canAddReminder(fromPhone: fromPhone) else { return false }
        let now = clock()
        guard
            let (made, failure) = await editReminders(
                for: device,
                { state, decider in
                    (
                        decider.meet(id, at: at, entry: entry, fromPhone: fromPhone, state: &state, now: now),
                        decider.failure
                    )
                })
        else { return false }
        if made == nil && !fromPhone { showReminderFailure(failure ?? .add) }
        return made != nil
    }

    func awaitsTime(_ id: UUID) -> Bool {
        auto.entries.contains {
            $0.id == id && $0.takesTime
                && auto.memory.appForNotice($0.package, $0.profile, $0.isCurrent)?.priority != .excluded
        }
    }

    func awaitsReminderChange(_ id: UUID) -> Bool {
        guard let entry = auto.entries.first(where: { $0.id == id }), entry.outcome == .added, !entry.undone,
            let reminder = entry.reminder
        else { return false }
        return !reminders.authorized || (reminders.owns(reminder) && reminders.status(reminder) == .open)
    }

    func awaitsMeeting(_ id: UUID) -> Bool {
        auto.sorted.contains { r in
            r.id == id && r.calling == true && r.related != nil
                && auto.memory.appForNotice(r.package, r.profile, r.isCurrent)?.priority != .excluded
                && !auto.entries.contains { $0.id == r.entry && !$0.undone }
        }
    }

    func turnAuto(_ id: UUID) async {
        let now = clock()
        guard
            let (turned, failure) = await serial({ state, decider in
                let turned =
                    state.entries.contains { $0.id == id && !$0.guessed }
                    || decider.turnHalf(id, state: &state, now: now)
                return (turned, decider.failure)
            }), !turned
        else { return }
        showReminderFailure(failure ?? .move, reminder: auto.entries.first { $0.id == id }?.reminder)
    }

    private func editReminders<T: Sendable>(
        for device: String?, saveEdits: Bool = false,
        _ change: @escaping @MainActor (inout DoppAutoState, DoppDecider) -> T
    ) async -> T? {
        if let device, selected == device, book == nil { await loading?.value }
        guard let device, device != selected else { return await serial(saveEdits: saveEdits) { change(&$0, $1) } }
        let task = Task { [writing] () -> T? in
            _ = await writing?.value
            var saved: DoppRuleBook
            do { saved = try await archive.doppRules(device: device) } catch {
                diagnostics.recordDopp(.load, error: error)
                return nil
            }
            var state = saved.auto ?? DoppAutoState()
            let result = change(&state, decider)
            if state != saved.auto {
                state.rememberRings(autoSettings.ringPlan, in: calendar.timeZone)
                saved.auto = state
                do { try await archive.saveDoppRules(saved) } catch {
                    diagnostics.recordDopp(.save, error: error)
                    return nil
                }
            }
            return result
        }
        writing = Task { await task.value != nil }
        return await task.value
    }

    func chatReminder(_ request: DoppChatRequest, for device: String? = nil) async -> DoppChatResult {
        guard let device = device ?? selected else {
            diagnostics.recordDopp(.noPhone)
            return .noPhone
        }
        guard await reminders.accessForDopp(diagnostics) else { return .noAccess }
        let now = clock()
        let result = await editReminders(for: device, saveEdits: request.edit != nil) { state, decider in
            decider.chat(request, state: &state, now: now)
        }
        if let result { return result }
        if request.edit != nil {
            diagnostics.recordDopp(.move)
            return .moveFailed
        }
        return .notSaved
    }

    func scheduleDigest() {
        digestTimer?.cancel()
        digestTimer = nil
        guard autoSettings.enabled, autoSettings.digest, book != nil else { return }
        let minute = autoSettings.digestMinute
        let now = clock()
        guard
            let fire = calendar.nextDate(
                after: now, matching: DateComponents(hour: minute / 60, minute: minute % 60),
                matchingPolicy: .nextTime)
        else { return }
        digestTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, fire.timeIntervalSince(now)))) } catch { return }
            await self?.sendDigest()
            self?.scheduleDigest()
        }
    }

    func sendDigest() async {
        let now = clock()
        let day = String(
            calendar.component(.year, from: now) * 10000 + calendar.component(.month, from: now) * 100
                + calendar.component(.day, from: now))
        guard autoSettings.enabled, autoSettings.digest, book?.auto != nil,
            calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
                >= autoSettings.digestMinute
        else { return }
        let store = reminders
        let waiting = self.waiting
        let calendar = self.calendar
        let text =
            await serial { state, _ -> String? in
                guard state.digestDay != day,
                    let summary = DoppAutoWords.digest(
                        state.scheduled(store.time).0, now: now,
                        open: { $0.reminder.map { store.status($0) == .open } ?? false }, waiting: waiting,
                        calendar: calendar)
                else { return nil }
                state.digestDay = day
                return summary
            } ?? nil
        if let text { await announce(nil, L10n.render("오늘 챙길 것"), text) }
    }

    private func readOnDevice(_ batch: [DoppNotice]) async throws -> String {
        var readings = [(DoppNotice, DoppReading, DoppAutoEntry?)]()
        for item in batch {
            if let record = auto.sorted.first(where: { $0.source == item.source }) {
                let entry = record.entry.flatMap { id in auto.entries.first { $0.id == id && !$0.undone } }
                readings.append((item, .init(kind: record.kind, title: entry?.title ?? record.line), entry))
                continue
            }
            if item.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !item.title.isEmpty { readings.append((item, .init(kind: .update, title: item.title), nil)) }
                continue
            }
            let incoming = DoppIncoming(
                source: item.source, package: item.package, app: item.app, sender: item.title, body: item.body,
                date: item.date, conversation: item.conversation == true, profile: item.profile,
                isCurrent: item.isCurrent)
            let (_, parts) = try await DoppScreening(incoming, memory: auto.memory, threads: messageThreads()).read(
                using: reader)
            if let reading = parts.first?.1 { readings.append((item, reading, nil)) }
        }
        return DoppAutoWords.summary(readings, calendar: calendar)
    }

    private func included(_ item: DoppNotice) -> Bool {
        auto.memory.appForNotice(item.package, item.profile, item.isCurrent)?.priority != .excluded
            && !auto.sorted.contains { $0.source == item.source && $0.kind.silent }
    }

    var items: [DoppNotice] {
        guard let book else { return [] }
        let allowed = book.items.filter { included($0) && visible($0, book.device) }
        let ids = Set(allowed.map(\.id))
        return allowed.map { item in
            var item = item
            item.app = NotificationSource.displayName(item.app, package: item.package)
            if let sources = item.summarySources, !ids.isSuperset(of: sources) { item.summary = nil }
            return item
        }
    }

    func select(_ device: String?) {
        guard device != selected || device != nil && book == nil && loading == nil else { return }
        if selected != nil && selected != device {
            openNotice = nil
            undoOnLoad.removeAll()
        }
        deviceRemoved = device == nil
        selectionID = UUID()
        timer?.cancel()
        digestTimer?.cancel()
        stopReading()
        autoChain?.cancel()
        autoChain = nil
        loading?.cancel()
        membershipRevision &+= 1
        book = nil
        selected = device
        excludedApp = nil
        waitingForPhone = false
        deliveryIssue = nil
        issue = nil
        guard let device else {
            loading = nil
            return
        }
        loading = Task { [weak self, archive, writing] in
            _ = await writing?.value
            do {
                var loaded: DoppRuleBook
                var damage: Error?
                do { loaded = try await archive.doppRules(device: device) } catch
                    where error is CryptoKitError || error is V2Error
                {
                    try await archive.setAsideDoppRules(device: device)
                    loaded = DoppRuleBook(device: device)
                    damage = error
                }
                guard !Task.isCancelled, let self else { return }
                if let damage {
                    diagnostics.recordDopp(.load, error: damage)
                    deliveryIssue = DoppNoticeFailure.load.message(L10n.render("Dopp 기록을 읽을 수 없어 따로 보관하고 새로 시작했어요."))
                    if autoSettings.enabled { autoSettings.since = clock() }
                }
                let previous = loaded.auto
                if var state = loaded.auto {
                    for id in recoverMoves(&state) { pendingMoves[id] = nil }
                    let cutoff = DoppSortedNotice.cutoff(clock())
                    for i in state.entries.indices where state.entries[i].undone && state.entries[i].ending == nil {
                        let entry = state.entries[i]
                        if entry.date > cutoff, entry.outcome == .added, entry.target == nil, let id = entry.reminder,
                            reminders.status(id) == .missing
                        {
                            state.entries[i].ending = .init(
                                at: entry.date, completed: false, alarm: entry.schedule?.alarm)
                        }
                    }
                    decider.refresh(&state, now: clock())
                    loaded.auto = state
                }
                if previous?.entries.contains(where: { $0.outcome == .added && !$0.undone }) == true {
                    loaded.auto?.rememberRings(initialRingPlan, in: calendar.timeZone)
                }
                if let profile = previous?.currentProfile { loaded.auto?.adoptCurrentProfile(profile) }
                let pruned = loaded.prune(at: Date())
                let rescheduled = loaded.rescheduleUpcoming(after: clock(), calendar: calendar)
                loaded.auto?.migrateMessages(loaded.items)
                if self.autoSettings.enabled, var state = loaded.auto, !state.undatedPlansReviewed,
                    self.reader.availabilityIssue == nil
                {
                    await self.decider.reviewUndatedPlans(&state, now: self.clock())
                    guard !Task.isCancelled else { return }
                    loaded.auto = state
                }
                membershipRevision &+= 1
                book = loaded
                loading = nil
                let pending = undoOnLoad
                undoOnLoad.removeAll()
                for id in pending where selected == device { await undoAuto(id) }
                guard selected == device else { return }
                if pruned || rescheduled || previous != loaded.auto {
                    if await save(), let previous, !previous.personalMessages {
                        let count = previous.sorted.count
                        Logger(subsystem: "local.androidrelay", category: "dopp-messages").notice(
                            "refreshed_rows=\(count, privacy: .public)")
                    }
                }
                if needsRingUpdate { await reringAll() }
                schedule()
                scheduleDigest()
                await sendDigest()
            } catch {
                guard !Task.isCancelled else { return }
                self?.loading = nil
                self?.undoOnLoad.removeAll()
                self?.diagnostics.recordDopp(.load, error: error)
                self?.issue = DoppNoticeFailure.load.message(
                    error is RelayKeychainError
                        ? L10n.render("저장한 규칙을 열지 못했어요. Mac 잠금을 해제한 뒤 다시 시도하세요.")
                        : L10n.render("저장한 규칙을 열지 못했어요."))
            }
        }
    }

    func receive(
        _ incoming: [AndroidNotificationSnapshot], device: String?, currentProfile: String? = nil,
        inventory: [AndroidNotificationSnapshot]? = nil, missed: [AndroidNotificationSnapshot] = [], now: Date = Date()
    ) async {
        if selected != device { select(device) }
        let selection = selectionID
        await loading?.value
        guard selectionID == selection, let rules = book?.rules else { return }
        let profile =
            currentProfile
            ?? incoming.first { $0.sourceIsCurrentProfile == true && $0.sourceProfileID != nil }?.sourceProfileID
        var review: [DoppIncoming] = []
        let enabled = autoSettings.enabled
        let country = self.country()
        if enabled || (profile != nil && book?.auto != nil) {
            review =
                await serial { state, decider -> [DoppIncoming] in
                    if enabled {
                        state.memory.observeApps(inventory ?? (incoming + missed))
                        if let country, !country.isEmpty { state.memory.country = country }
                    }
                    if let profile { state.adoptCurrentProfile(profile) }
                    guard enabled, let inventory, !state.appNoticesReviewed else { return [] }
                    state.appNoticesReviewed = true
                    let candidates = Set(
                        state.sorted.compactMap { row -> String? in
                            guard row.kind == .update, row.text == nil, row.entry == nil, row.conversation == false,
                                DoppNames.sameApp(row.app, sender: row.sender),
                                !DoppNames.assistants.contains(row.package.lowercased()),
                                state.memory.correction(
                                    package: row.package, profile: row.profile, sender: row.author,
                                    isCurrent: row.isCurrent, threads: decider.messageThreads) == nil,
                                !state.entries.contains(where: { $0.source == row.source })
                            else { return nil }
                            return row.source
                        })
                    let rows = inventory.reversed().compactMap { n -> DoppIncoming? in
                        guard n.replyAction == nil, candidates.contains(DoppNotice.fingerprint(n)),
                            DoppNotice.eligible(n, memory: state.memory)
                        else { return nil }
                        return DoppIncoming(n)
                    }
                    let sources = Set(rows.map(\.source))
                    state.read.removeAll(where: sources.contains)
                    return rows
                } ?? []
        }
        guard selectionID == selection, !incoming.isEmpty || !review.isEmpty || !missed.isEmpty else { return }
        if autoSettings.enabled {
            enqueueAuto(incoming, review: review, missed: missed)
            if !rules.isEmpty {
                let sources = Set(incoming.map(DoppNotice.fingerprint))
                while selectionID == selection, let draining, autoQueue.contains(where: { sources.contains($0.source) })
                {
                    await draining.value
                }
            }
        }
        guard !incoming.isEmpty, !rules.isEmpty else { return }
        await finishEditing()
        guard selectionID == selection, var current = book, !current.rules.isEmpty else { return }
        current.collect(incoming, now: now, onArrival: rules, calendar: calendar, threads: messageThreads())
        guard current != book else { return }
        membershipRevision &+= 1
        book = current
        if working { _ = await save() } else { await process(now: now, collected: true) }
    }

    private func finishEditing() async {
        while let editing { _ = await editing.value }
    }

    @discardableResult func update(saveFirst: Bool = false, _ change: (inout DoppRuleBook) -> Void) async -> Bool {
        let selection = selectionID
        await finishEditing()
        guard selectionID == selection, var current = book else { return false }
        change(&current)
        if current.auto?.entries.isEmpty == false {
            current.auto?.rememberRings(
                book?.auto?.ringPlan ?? initialRingPlan, in: book?.auto?.ringTimeZone ?? calendar.timeZone)
        }
        _ = current.prune(at: Date())
        let staged = saveFirst || current.rules != book?.rules
        if !staged {
            membershipRevision &+= 1
            book = current
        }
        let ok = await save(staged ? current : nil)
        if ok { schedule() }
        return ok
    }

    private func save(_ staged: DoppRuleBook? = nil) async -> Bool {
        let selection = selectionID
        if staged == nil { await finishEditing() }
        guard selectionID == selection, let value = staged ?? book else { return false }
        let task = Task { [archive, writing] in
            defer { if staged != nil { editing = nil } }
            _ = await writing?.value
            do {
                try await archive.saveDoppRules(value)
                if staged != nil, selectionID == selection {
                    membershipRevision &+= 1
                    book = value
                }
                if selected == value.device, issue != nil { issue = nil }
                return true
            } catch {
                guard selected == value.device else { return false }
                diagnostics.recordDopp(.save, error: error)
                issue = DoppNoticeFailure.save.message(
                    error as? V2Error == .size
                        ? L10n.render("모아둔 알림을 저장할 공간이 부족해요. 지난 항목을 비운 뒤 다시 저장하세요.")
                        : L10n.render("이 Mac에 저장하지 못했어요."))
                return false
            }
        }
        writing = task
        if staged != nil { editing = task }
        return await task.value && selectionID == selection
    }

    func retry() async {
        issue = nil
        if let selected, book == nil {
            select(selected)
        } else if !pendingMoves.isEmpty {
            await refreshReminders()
        } else if await save() {
            await process()
        }
    }

    func resumeIfWaiting() {
        guard waitingForPhone, ready() else { return }
        waitingForPhone = false
        schedule()
    }

    func summarizeOnMac(_ id: UUID) async {
        guard !working, let current = book,
            let item = items.first(where: { $0.id == id }), item.summary == nil
        else { return }
        working = true
        defer {
            working = false
            schedule()
        }
        deliveryIssue = nil
        do {
            let summary = try await DoppSummaryMethod.onDevice(
                DoppPrompts.notificationData([item]), instructions: DoppPrompts.digest)
            await finishEditing()
            guard book?.device == current.device, included(item), visible(item, current.device),
                let index = book?.items.firstIndex(where: { $0.id == id })
            else { return }
            book?.items[index].summary = String(summary.prefix(1800))
            book?.items[index].summarySources = [id]
            book?.items[index].summarizedOnMac = true
            _ = await save()
        } catch {
            if book?.device == current.device {
                let message = DoppSummaryMethod.deviceIssue ?? L10n.render("이 Mac에서 요약하지 못했어요. 원문은 그대로 남아 있습니다.")
                deliveryIssue = diagnostics.recordDopp(.summary, error: error)?.message(message) ?? message
            }
        }
    }

    private func schedule() {
        timer?.cancel()
        if waitingForPhone && book?.items.contains(where: { $0.due != nil }) != true { waitingForPhone = false }
        guard issue == nil, let book, !book.items.isEmpty else { return }
        let next = waitingForPhone ? nil : book.items.compactMap(\.due).min()
        let expiry = book.items.map(\.date).min()?.addingTimeInterval(Double(book.keepDays) * 86400)
        guard let fire = [next, expiry].compactMap({ $0 }).min() else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.1, fire.timeIntervalSinceNow))) } catch { return }
            self?.timer = nil
            await self?.process()
        }
    }

    func process(now: Date = Date(), collected: Bool = false) async {
        let selection = selectionID
        await finishEditing()
        guard selectionID == selection, !working, var current = book else { return }
        working = true
        defer {
            working = false
            schedule()
        }
        let pruned = current.prune(at: now)
        let due = current.items.filter { ($0.due ?? .distantFuture) <= now }
        waitingForPhone = !due.isEmpty && !ready()
        if waitingForPhone || due.isEmpty {
            if pruned { book = current }
            if pruned || collected { _ = await save() }
            return
        }
        for i in current.items.indices where (current.items[i].due ?? .distantFuture) <= now {
            current.items[i].due = nil
        }
        book = current
        let batches = Dictionary(grouping: due, by: \.ruleID)
        var indexedRevision: Int?
        var activeIDs: Set<UUID> = []
        var rules: [UUID: DoppRule] = [:]
        func stillActive(_ item: DoppNotice, under rule: DoppRule) -> Bool {
            guard let active = book, active.device == current.device else { return false }
            if indexedRevision != membershipRevision {
                activeIDs = Set(active.items.filter(included).map(\.id))
                rules.removeAll(keepingCapacity: true)
                for entry in active.rules { rules[entry.id] = entry }
                indexedRevision = membershipRevision
            }
            return rules[rule.id]?.hasSameBehavior(as: rule) == true && activeIDs.contains(item.id)
        }
        func restore(_ rows: [DoppNotice]) {
            guard !rows.isEmpty, var latest = book, latest.device == current.device else { return }
            var dates = [UUID: Date]()
            for item in rows { dates[item.id] = item.due }
            for i in latest.items.indices where latest.items[i].due == nil {
                if let date = dates[latest.items[i].id] { latest.items[i].due = date }
            }
            book = latest
        }
        let saved = await save()
        await finishEditing()
        guard saved else {
            restore(
                current.rules.flatMap { rule in
                    (batches[rule.id] ?? []).filter { stillActive($0, under: rule) }
                })
            return
        }
        var summaries: [UUID: (text: String, sources: [UUID], local: Bool)] = [:]
        var dismissals: [UUID: Bool] = [:]
        var bySource: [String: Bool] = [:]
        for rule in current.rules where rule.enabled {
            guard let pending = batches[rule.id] else { continue }
            func active(_ item: DoppNotice) -> Bool { stillActive(item, under: rule) && visible(item, current.device) }
            let batch = pending.filter(active)
            guard let first = batch.first else { continue }
            if rule.action == .brief {
                var summary: String?
                do {
                    if let account = rule.summaryAccount {
                        summary = try await summarize(account, rule.instructions, batch)
                    } else {
                        summary = try await readOnDevice(batch)
                    }
                } catch {
                    guard book?.device == current.device else { return }
                    let message =
                        rule.summaryAccount == nil
                        ? (DoppSummaryMethod.deviceIssue ?? L10n.render("이 Mac에서 요약하지 못했어요. 원문은 그대로 남아 있습니다."))
                        : AIConnections.message(for: error)
                    deliveryIssue =
                        diagnostics.recordDopp(error as? DoppNoticeFailure ?? .summary, error: error)?.message(message)
                        ?? message
                }
                await finishEditing()
                let remaining = batch.filter(active)
                guard remaining.count == batch.count else {
                    restore(remaining)
                    continue
                }
                if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summaries[first.id] = (String(summary.prefix(1800)), batch.map(\.id), rule.summaryAccount == nil)
                }
            }
            if batch.contains(where: \.announce), book?.device == current.device {
                let sent = await alert("dopp.rule." + rule.id.uuidString, L10n.render("확인할 알림이 \(batch.count)개 있어요."))
                if !sent {
                    diagnostics.recordDopp(.alert)
                    deliveryIssue = DoppNoticeFailure.alert.message(
                        L10n.render("알림을 모아 두었어요. 배너를 받으려면 Mac의 알림 설정을 확인하세요."))
                }
            }
            if rule.dismissAfterSaving {
                for item in batch {
                    guard active(item) else { continue }
                    if bySource[item.source] == nil {
                        let cleared = await clear(item, current.device)
                        if !cleared { diagnostics.recordDopp(.dismiss) }
                        bySource[item.source] = cleared
                    }
                    dismissals[item.id] = bySource[item.source]
                    if bySource[item.source] == false, book?.device == current.device {
                        deliveryIssue = DoppNoticeFailure.dismiss.message(L10n.render("알림을 지우지 못했어요"))
                    }
                }
            }
        }
        await finishEditing()
        if !summaries.isEmpty || !dismissals.isEmpty, var latest = book, latest.device == current.device {
            for i in latest.items.indices {
                let id = latest.items[i].id
                if let cleared = dismissals[id] { latest.items[i].cleared = cleared }
                if let summary = summaries[id] {
                    latest.items[i].summary = summary.text
                    latest.items[i].summarySources = summary.sources
                    latest.items[i].summarizedOnMac = summary.local
                }
            }
            book = latest
        }
        if book?.device == current.device, book != current { _ = await save() }
    }
}
