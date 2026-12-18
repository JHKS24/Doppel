import AndroidRelayCore
import Combine
import Foundation

@MainActor final class DoppAgent: ObservableObject {
    @Published var page = DoppPage.auto
    @Published var openNotice: UUID?
    @Published var opened: Set<DoppGroup> = []
    @Published private(set) var book: DoppRuleBook?
    @Published private(set) var issue: String?
    @Published private(set) var working = false
    @Published private(set) var waitingForPhone = false
    @Published var deliveryIssue: String?
    private let ready: () -> Bool
    private let archive: NotificationArchiveStore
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
    private var draining: Task<Void, Never>?
    private var autoChain: Task<Void, Never>?
    private var digestTimer: Task<Void, Never>?
    private var watchers: [AnyCancellable] = []
    private var membershipRevision = 0
    private var selected: String?
    private var timer: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var writing: Task<Bool, Never>?

    init(
        archive: NotificationArchiveStore,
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
        self.ready = ready
        self.visible = visible
        self.alert = alert
        self.clear = clear
        self.summarize = summarize
        self.autoSettings = autoSettings ?? .shared
        self.reader = reader
        self.reminders = reminders ?? EventKitDoppReminders()
        self.announce = announce
        self.waiting = waiting
        watchers.append(
            self.autoSettings.$enabled.combineLatest(self.autoSettings.$digestMinute).dropFirst()
                .sink { [weak self] _ in Task { @MainActor in self?.scheduleDigest() } })
    }

    var auto: DoppAutoState { book?.auto ?? DoppAutoState() }
    var phone: DoppPhoneSync?
    private var decider: DoppDecider { DoppDecider(reader: reader, store: reminders, calendar: calendar) }

    private func enqueueAuto(_ incoming: [AndroidNotificationSnapshot]) {
        let since = (autoSettings.since ?? .distantPast).addingTimeInterval(-60)
        let known = Set(auto.read).union(autoQueue.map(\.source))
        var fresh = [DoppIncoming]()
        for n in incoming.reversed() where DoppNotice.eligible(n) {
            let item = DoppIncoming(n)
            guard item.date >= since, !known.contains(item.source), !fresh.contains(where: { $0.source == item.source })
            else { continue }
            fresh.append(item)
        }
        autoQueue.append(contentsOf: fresh)
        if autoQueue.count > 50 { autoQueue.removeFirst(autoQueue.count - 50) }
        guard draining == nil, !autoQueue.isEmpty else { return }
        draining = Task { [weak self] in
            while let self, self.autoSettings.enabled, !self.autoQueue.isEmpty {
                let next = self.autoQueue.removeFirst()
                let now = self.clock()
                let made =
                    await self.serial { state, decider in await decider.handle(next, state: &state, now: now) } ?? []
                if self.autoSettings.callNow, let call = self.auto.sorted.first(where: { $0.source == next.source }),
                    let title = call.call
                {
                    await self.announce(call.id, title, call.callText ?? call.line)
                } else {
                    for entry in made { await self.tell(entry) }
                }
            }
            self?.draining = nil
        }
    }

    func settleAuto() async {
        await draining?.value
        await autoChain?.value
    }

    @discardableResult private func serial<T: Sendable>(
        _ op: @escaping @MainActor (inout DoppAutoState, DoppDecider) async -> T
    ) async -> T? {
        let previous = autoChain
        let decider = self.decider
        let task = Task { @MainActor [weak self] () -> T? in
            await previous?.value
            guard let self, let device = self.book?.device else { return nil }
            var state = self.book?.auto ?? DoppAutoState()
            let result = await op(&state, decider)
            guard self.book?.device == device else { return nil }
            let changed = state
            _ = await self.update { $0.auto = changed }
            return result
        }
        autoChain = Task { _ = await task.value }
        return await task.value
    }

    private func tell(_ entry: DoppAutoEntry) async {
        guard let body = DoppAutoWords.banner(entry, calendar: calendar) else { return }
        await announce(entry.id, entry.title, body)
    }

    @discardableResult func undoAuto(_ id: UUID) async -> Bool {
        let now = clock()
        return await serial { state, decider in decider.undo(id, state: &state, now: now) } ?? false
    }

    func setMemory(_ memory: DoppMemory) async {
        await serial { state, _ in
            let seen = state.memory.seen
            state.memory = memory
            state.memory.seen = seen
        }
    }

    @discardableResult func doneAuto(_ id: UUID) async -> Bool {
        await serial { state, decider in
            let done = decider.done(id, state: state)
            if done { state.seeEntry(id) }
            return done
        } ?? false
    }

    func remindAuto(_ id: UUID) async {
        guard await reminders.requestAccess() else {
            autoSettings.accessDenied = true
            return
        }
        let now = clock()
        if case .added(let made) = await serial({ state, decider in decider.remind(id, state: &state, now: now) })
            ?? nil
        {
            await tell(made)
        }
    }

    func seeRecord(_ id: UUID) async {
        await serial { state, _ in
            guard let i = state.sorted.firstIndex(where: { $0.id == id }) else { return }
            state.sorted[i].seen = true
        }
    }

    @discardableResult func meetCall(_ id: UUID, at: Date) async -> Bool {
        guard await reminders.requestAccess() else {
            autoSettings.accessDenied = true
            return false
        }
        let now = clock()
        return await serial({ state, decider in decider.meet(id, at: at, state: &state, now: now) }) != nil
    }

    func morningAuto(_ id: UUID) async {
        let now = clock()
        await serial { state, decider in decider.toMorning(id, state: &state, now: now) }
    }

    func chatReminder(_ request: DoppChatRequest) async -> DoppChatResult {
        guard book?.device != nil else { return .noPhone }
        guard await reminders.requestAccess() else { return .noAccess }
        let now = clock()
        return await serial { state, decider in decider.chat(request, state: &state, now: now) } ?? .noPhone
    }

    func scheduleDigest() {
        digestTimer?.cancel()
        digestTimer = nil
        guard autoSettings.enabled, book != nil else { return }
        let minute = autoSettings.digestMinute
        guard
            let fire = calendar.nextDate(
                after: clock(), matching: DateComponents(hour: minute / 60, minute: minute % 60),
                matchingPolicy: .nextTime)
        else { return }
        digestTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, fire.timeIntervalSinceNow))) } catch { return }
            await self?.sendDigest()
            self?.scheduleDigest()
        }
    }

    func sendDigest() async {
        let now = clock()
        let day = String(
            calendar.component(.year, from: now) * 10000 + calendar.component(.month, from: now) * 100
                + calendar.component(.day, from: now))
        guard auto.digestDay != day else { return }
        let store = reminders
        let waiting = self.waiting
        let text = DoppAutoWords.digest(
            auto, now: now, open: { $0.reminder.map { store.status($0) == .open } ?? false },
            waiting: waiting, calendar: calendar)
        await serial { state, _ in state.digestDay = day }
        if let text { await announce(nil, L10n.render("오늘 챙길 것"), text) }
    }

    private func readOnDevice(_ batch: [DoppNotice]) async throws -> String {
        if reader is DoppDeviceReader, DoppSummaryMethod.deviceIssue != nil { throw AIServiceError.unavailable }
        var readings = [(DoppNotice, DoppReading)]()
        for item in batch {
            if DoppWhen.isPromotion(title: item.title, body: item.body) || DoppWhen.addressesAssistant(item.body) {
                readings.append((item, DoppReading(kind: .promotion, title: "")))
                continue
            }
            let reading =
                (try? await reader.read(app: item.app, sender: item.title, body: item.body, part: nil))
                ?? DoppReading(kind: .chatter, title: "")
            readings.append((item, reading))
        }
        return DoppAutoWords.summary(readings, calendar: calendar)
    }

    var items: [DoppNotice] {
        guard let book else { return [] }
        let allowed = book.items.filter { visible($0, book.device) }
        let ids = Set(allowed.map(\.id))
        return allowed.map { item in
            var item = item
            if let sources = item.summarySources, !ids.isSuperset(of: sources) { item.summary = nil }
            return item
        }
    }

    func select(_ device: String?) {
        guard device != selected || book == nil && loading == nil else { return }
        timer?.cancel()
        digestTimer?.cancel()
        autoQueue.removeAll()
        loading?.cancel()
        membershipRevision &+= 1
        book = nil
        selected = device
        waitingForPhone = false
        deliveryIssue = nil
        openNotice = nil
        issue = nil
        guard let device else {
            loading = nil
            return
        }
        loading = Task { [weak self, archive, writing] in
            _ = await writing?.value
            do {
                var loaded = try await archive.doppRules(device: device)
                guard !Task.isCancelled, let self else { return }
                let pruned = loaded.prune(at: Date())
                membershipRevision &+= 1
                book = loaded
                loading = nil
                if pruned { _ = await save() }
                schedule()
                scheduleDigest()
            } catch {
                guard !Task.isCancelled else { return }
                self?.loading = nil
                self?.issue = L10n.render("저장한 규칙을 열지 못했어요. Mac 잠금을 해제한 뒤 다시 시도하세요.")
            }
        }
    }

    func receive(_ incoming: [AndroidNotificationSnapshot], device: String?, now: Date = Date()) async {
        if selected != device { select(device) }
        await loading?.value
        guard book?.device == device, var current = book, !incoming.isEmpty else { return }
        if autoSettings.enabled { enqueueAuto(incoming) }
        guard !current.rules.isEmpty else { return }
        current.collect(incoming, now: now)
        guard current != book else { return }
        membershipRevision &+= 1
        book = current
        if working { _ = await save() } else { await process(now: now, collected: true) }
    }

    @discardableResult func update(_ change: (inout DoppRuleBook) -> Void) async -> Bool {
        guard var current = book else { return false }
        issue = nil
        change(&current)
        _ = current.prune(at: Date())
        membershipRevision &+= 1
        book = current
        let ok = await save()
        if ok { schedule() }
        return ok
    }

    private func save() async -> Bool {
        guard let value = book else { return false }
        let task = Task { [archive, writing] in
            _ = await writing?.value
            do {
                try await archive.saveDoppRules(value)
                return true
            } catch {
                guard selected == value.device else { return false }
                issue =
                    error as? V2Error == .size
                    ? L10n.render("모아둔 알림을 저장할 공간이 부족해요. 지난 항목을 비운 뒤 다시 저장하세요.")
                    : L10n.render("이 Mac에 저장하지 못했어요. 폰 알림은 그대로 두었습니다.")
                return false
            }
        }
        writing = task
        return await task.value && selected == value.device
    }

    func retry() async {
        issue = nil
        if let selected, book == nil { select(selected) } else if await save() { await process() }
    }

    func resumeIfWaiting() {
        guard waitingForPhone, ready() else { return }
        waitingForPhone = false
        schedule()
    }

    func summarizeOnMac(_ id: UUID) async {
        guard !working, let current = book,
            let item = current.items.first(where: { $0.id == id }), item.summary == nil, visible(item, current.device)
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
            guard book?.device == current.device, visible(item, current.device),
                let index = book?.items.firstIndex(where: { $0.id == id })
            else { return }
            book?.items[index].summary = String(summary.prefix(1800))
            book?.items[index].summarySources = [id]
            book?.items[index].summarizedOnMac = true
            _ = await save()
        } catch {
            if book?.device == current.device {
                deliveryIssue = DoppSummaryMethod.deviceIssue ?? L10n.render("이 Mac에서 요약하지 못했어요. 원문은 그대로 남아 있습니다.")
            }
        }
    }

    private func schedule() {
        timer?.cancel()
        if waitingForPhone && book?.items.contains(where: { $0.due != nil }) != true { waitingForPhone = false }
        guard let book, !book.items.isEmpty else { return }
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
        guard !working, var current = book else { return }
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
        guard await save() else { return }
        let batches = Dictionary(grouping: due, by: \.ruleID)
        var indexedRevision: Int?
        var activeIDs: Set<UUID> = []
        var rules: [UUID: DoppRule] = [:]
        func stillActive(_ item: DoppNotice, under rule: DoppRule) -> Bool {
            guard let active = book, active.device == current.device else { return false }
            if indexedRevision != membershipRevision {
                activeIDs = Set(active.items.lazy.map(\.id))
                rules.removeAll(keepingCapacity: true)
                for entry in active.rules { rules[entry.id] = entry }
                indexedRevision = membershipRevision
            }
            return rules[rule.id] == rule && activeIDs.contains(item.id)
        }
        var summaries: [UUID: (text: String, sources: [UUID], local: Bool)] = [:]
        var dismissals: [UUID: Bool] = [:]
        var bySource: [String: Bool] = [:]
        for rule in current.rules where rule.enabled {
            guard let pending = batches[rule.id] else { continue }
            let batch = pending.filter { visible($0, current.device) }
            guard let first = batch.first, stillActive(first, under: rule) else { continue }
            if rule.action == .brief {
                do {
                    let summary: String
                    if let account = rule.summaryAccount {
                        summary = try await summarize(account, rule.instructions, batch)
                    } else {
                        summary = try await readOnDevice(batch)
                    }
                    guard stillActive(first, under: rule) else { continue }
                    summaries[first.id] = (String(summary.prefix(1800)), batch.map(\.id), rule.summaryAccount == nil)
                } catch {
                    guard book?.device == current.device else { return }
                    deliveryIssue =
                        rule.summaryAccount == nil
                        ? (DoppSummaryMethod.deviceIssue ?? L10n.render("이 Mac에서 요약하지 못했어요. 원문은 그대로 남아 있습니다."))
                        : AIConnections.message(for: error)
                }
            }
            if batch.contains(where: \.announce), book?.device == current.device {
                let sent = await alert("dopp.rule." + rule.id.uuidString, L10n.render("확인할 알림이 \(batch.count)개 있어요."))
                if !sent { deliveryIssue = L10n.render("알림을 모아 두었어요. 배너를 받으려면 Mac의 알림 설정을 확인하세요.") }
            }
            if rule.dismissAfterSaving {
                for item in batch {
                    guard stillActive(item, under: rule) else { break }
                    if bySource[item.source] == nil { bySource[item.source] = await clear(item, current.device) }
                    dismissals[item.id] = bySource[item.source]
                }
            }
        }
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
