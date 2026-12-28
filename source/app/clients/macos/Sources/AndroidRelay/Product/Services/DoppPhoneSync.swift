import AndroidRelayCore
import Combine
import Foundation

struct DoppPhoneRoute {
    struct Message {
        let snapshot: DoppPhoneContract.Snapshot
        let version: Int64?

        func payload() throws -> String { try snapshot.payload(forPhone: version) }
    }

    let key: UUID
    var version: Int64? = nil
    let request: @MainActor (Message) async throws -> DoppPhoneContract.Reply

    @MainActor func send(_ snapshot: DoppPhoneContract.Snapshot) async throws -> DoppPhoneContract.Reply {
        try await request(Message(snapshot: snapshot, version: version))
    }
}

@MainActor final class DoppPhoneSync: ObservableObject {
    enum Peer: Equatable { case none, old, ready }

    @Published private(set) var peer = Peer.none
    private let agent: DoppAgent
    private let settings: DoppAutoSettings
    private let defaults: UserDefaults
    private let route: @MainActor () -> DoppPhoneRoute?
    private let connected: @MainActor () -> Bool
    var delay: Duration = .seconds(2)
    var nudgeDelay: Duration = .milliseconds(200)
    private var waiting: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private var acks: [String] = []
    private var sent: (device: String?, snapshot: DoppPhoneContract.Snapshot, partial: Bool)?
    private var routeKey: UUID?
    private var companionVersion: Int64?
    private var forced = false
    private var asksAlerts = false
    private var released = false
    @Published private(set) var phoneCanAlert: Bool?
    private var watchers = Set<AnyCancellable>()
    private static let revisionKey = "dopp.phone.revision"
    private static let appliedKey = "dopp.phone.applied"

    init(
        agent: DoppAgent, settings: DoppAutoSettings, defaults: UserDefaults = .standard,
        route: @escaping @MainActor () -> DoppPhoneRoute?, connected: @escaping @MainActor () -> Bool
    ) {
        self.agent = agent
        self.settings = settings
        self.defaults = defaults
        self.route = route
        self.connected = connected
    }

    var silent: Bool { settings.phone && peer == .ready && phoneCanAlert == false }

    func watch(_ connections: AnyPublisher<Void, Never>) {
        connections.receive(on: RunLoop.main).sink { [weak self] in self?.connectionChanged() }.store(in: &watchers)
        agent.$book.dropFirst().sink { [weak self] _ in self?.schedule() }.store(in: &watchers)
        settings.$enabled.combineLatest(settings.$phone, settings.$callNow).dropFirst().removeDuplicates { $0 == $1 }
            .sink { [weak self] _ in self?.schedule(soon: true) }.store(in: &watchers)
        connectionChanged()
    }

    func connectionChanged() {
        let current = route()
        let next: Peer = current != nil ? .ready : (connected() ? .old : .none)
        if peer != next { peer = next }
        let changed = routeKey != current?.key
        if changed { phoneCanAlert = nil }
        routeKey = current?.key
        guard let current else { return }
        let updated = companionVersion != nil && current.version != nil && companionVersion != current.version
        if let version = current.version { companionVersion = version }
        if changed || updated { nudge() }
    }

    func release() async {
        released = true
        waiting?.cancel()
        waiting = nil
        await chain?.value
        guard let route = route() else { return }
        for _ in 0..<2 {
            let next = DoppPhoneContract.Snapshot(
                revision: revision + 1, enabled: false, items: [], acked: [], sorted: [], today: [:],
                apps: [], features: DoppPhoneContract.features)
            defaults.set(Int(next.revision), forKey: Self.revisionKey)
            do {
                let reply = try await route.send(next)
                guard reply.revision > next.revision else { break }
                defaults.set(Int(reply.revision), forKey: Self.revisionKey)
            } catch {
                agent.diagnostics.recordDopp(.sync, error: error)
                break
            }
        }
        sent = nil
    }

    func nudge() {
        released = false
        forced = true
        schedule(soon: true)
    }

    func askAlerts() {
        asksAlerts = true
        schedule(soon: true)
    }

    func schedule(soon: Bool = false) {
        if forced && !soon && waiting != nil { return }
        waiting?.cancel()
        let pause = soon || forced ? nudgeDelay : delay
        waiting = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            self.waiting = nil
            await self.run()
        }
    }

    func run() async {
        let previous = chain
        let task = Task { [weak self] in
            await previous?.value
            await self?.push(depth: 0)
        }
        chain = task
        await task.value
    }

    var revision: Int64 { Int64(defaults.integer(forKey: Self.revisionKey)) }

    private var applied: [String] {
        get { defaults.stringArray(forKey: Self.appliedKey) ?? [] }
        set { defaults.set(Array(newValue.suffix(500)), forKey: Self.appliedKey) }
    }

    private func scheduled(_ source: DoppAutoState, keeping kept: [DoppPhoneContract.Item]?) -> (
        DoppAutoState, [String: Date]
    ) {
        guard let kept else { return source.scheduled(agent.reminders.time) }
        let entries = Dictionary(
            source.entries.map { ($0.id.uuidString.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var times = [String: DoppReminderTime]()
        for item in kept {
            guard let id = entries[item.id]?.reminder else { continue }
            times[id] = (
                Date(timeIntervalSince1970: Double(item.due) / 1000), item.hasTime,
                Date(timeIntervalSince1970: Double(item.alarm) / 1000)
            )
        }
        return source.scheduled { times[$0] }
    }

    func snapshot(acked: [String], keeping kept: [DoppPhoneContract.Item]? = nil) -> DoppPhoneContract.Snapshot {
        let automatic = settings.enabled && settings.phone
        let now = agent.clock()
        let source = settings.phone ? agent.auto.forAlerts(automatic: settings.enabled) : DoppAutoState()
        let (state, alarms) = scheduled(source, keeping: kept)
        let items =
            kept ?? Self.items(state, now: now, calendar: agent.calendar, alarms: alarms, plan: settings.ringPlan)
        let sorted = Self.sorted(
            state, now: now, calendar: agent.calendar, alerts: settings.callNow, open: { alarms[$0] != nil })
        let today = automatic ? Self.today(state, now: now, calendar: agent.calendar) : [:]
        let referenced = Set(items.compactMap(\.appID) + sorted.compactMap(\.appID))
        let apps = state.memory.apps.filter { DoppApp.isAppPackage($0.package) }.sorted { a, b in
            let first = referenced.contains(a.id)
            let second = referenced.contains(b.id)
            return first == second ? DoppApp.ordered(a, b) : first
        }.prefix(DoppPhoneContract.maximumApps).map {
            DoppPhoneContract.App(
                id: $0.id, package: $0.package, name: $0.name, profile: $0.profileLabel, priority: $0.priority.rawValue,
                chosenAt: $0.chosenAt)
        }
        let departuresOnly = !automatic && !items.isEmpty
        var snapshot = DoppPhoneContract.Snapshot(
            revision: revision + 1, enabled: automatic || departuresOnly, items: items, acked: acked, sorted: sorted,
            today: today, apps: apps,
            features: departuresOnly ? DoppPhoneContract.departureFeatures : DoppPhoneContract.features)
        if kept != nil {
            snapshot.recent = sent?.device == agent.book?.device ? sent?.snapshot.recent : nil
        } else if snapshot.enabled && items.count < DoppPhoneContract.maximumItems {
            let recent = state.recent(at: now).filter { $0.outcome == .added && $0.due != nil }
                .prefix(DoppPhoneContract.maximumItems - items.count)
            if !recent.isEmpty {
                snapshot.recent = recent.compactMap { e in
                    guard let due = e.due, let ending = e.ending else { return nil }
                    let times = DoppRings.times(
                        e, due: due, hasTime: e.hasTime, plan: settings.ringPlan, calendar: agent.calendar)
                    let ring =
                        e.schedule?.alarm ?? ending.alarm ?? DoppRings.appleAlarm(times, hasTime: e.hasTime, now: now)?
                        .at ?? due
                    return Self.item(
                        e, due: due, ring: ring, weight: nil, memory: state.memory, now: now, calendar: agent.calendar,
                        plan: settings.ringPlan)
                }
            }
        }
        return snapshot
    }

    private static func phoneText(_ value: String) -> String {
        guard value.utf16.count > 200 else { return value }
        var units = 0
        return String(
            value.unicodeScalars.prefix {
                units += $0.value > 0xffff ? 2 : 1
                return units <= 200
            })
    }

    static func sorted(
        _ state: DoppAutoState, now: Date, calendar: Calendar = .current, alerts: Bool = true,
        open: (String) -> Bool = { _ in true }
    )
        -> [DoppPhoneContract.Sorted]
    {
        let entries = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let grouped = Dictionary(grouping: state.entries.reversed().filter { !$0.undone }, by: \.source)
        let records = state.visibleSorted(at: now, calendar: calendar).flatMap { record -> [DoppSortedNotice] in
            guard let source = grouped[record.source], !record.kind.silent,
                source.contains(where: { $0.id != record.entry })
            else { return [record] }
            let choices = source.filter { $0.canRemind(at: now, calendar: calendar) || $0.takesTime }
            guard !choices.isEmpty else { return [record] }
            let others = choices.filter { $0.id != record.entry }
            var first = record
            if let id = record.entry, let e = entries[id] { first.line = e.title }
            return [first]
                + others.map { entry in
                    var extra = record
                    extra.id = entry.id
                    extra.entry = entry.id
                    extra.kind = entry.kind
                    extra.line = entry.title
                    extra.call = nil
                    extra.callText = nil
                    extra.calling = nil
                    return extra
                }
        }
        return DoppSortedNotice.preferred(
            records, memory: state.memory, now: now, calendar: calendar, maximum: DoppPhoneContract.maximumSorted
        ).map { r in
            let notify = alerts && r.seen != true && r.alerts(in: state.memory)
            let e = r.entry.flatMap { entries[$0] }
            let facts = r.facts(entry: e, memory: state.memory, open: open)
            let did: String =
                switch e?.undone == true ? nil : e?.outcome {
                case .added?: "added"
                case .moved?: "moved"
                case .completed?: "completed"
                case .listed?: "listed"
                default: ""
                }
            let ask = e?.canRemind(at: now, calendar: calendar) == true
            let askTime =
                e?.asksTime == true && r.findsMe(in: state.memory) && [.plans, .replies].contains(DoppGroup(r.kind))
            var row = DoppPhoneContract.Sorted(
                id: r.id.uuidString.lowercased(), group: r.kind.silent ? "ads" : DoppGroup(r.kind).rawValue,
                line: phoneText(r.line), app: phoneText(r.app), sender: phoneText(r.sender),
                package: DoppApp.isAppPackage(r.package) ? r.package : "", date: millis(r.date), did: did,
                entry: e?.id.uuidString.lowercased(), ask: ask,
                who: r.displayWho(in: state.memory), important: r.findsMe(in: state.memory) ? true : nil,
                call: notify ? r.call : nil, callText: notify ? r.callText : nil,
                detail: r.spamReason?.title(.korean) ?? r.related,
                meetAt: r.canMeet && (e?.undone ?? true) ? r.relatedDue.map { millis($0) } : nil,
                kind: r.kind.rawValue, calling: r.calling == true ? true : nil, vip: facts.weight == 3 ? true : nil,
                mine: r.mine == true ? true : nil,
                due: (ask && e?.hasTime == true ? e?.due : facts.due).map { millis($0) },
                reminded: r.hasReminder(e, open: open) ? true : nil, seen: r.seen == true ? true : nil,
                undone: e?.undone == true ? true : nil, weight: facts.weight,
                appID: state.memory.appForNotice(r.package, r.profile, r.isCurrent)?.id)
            if e?.hasTime == false, let due = facts.due { row.dueDay = day(due, calendar: calendar) }
            row.meetTimed = row.meetAt != nil && r.relatedHasTime == true ? true : nil
            row.askTime = askTime ? true : nil
            row.noTime = !askTime && e?.takesTime == true ? true : nil
            return row
        }
    }

    static func today(_ state: DoppAutoState, now: Date, calendar: Calendar) -> [String: Int] {
        var counts = DoppGroup.counts(state.visibleSorted, since: calendar.startOfDay(for: now))
        let spam = counts[.spam] ?? 0
        counts[.ads, default: 0] += spam
        return Dictionary(
            uniqueKeysWithValues: DoppGroup.allCases.filter { $0 != .spam }.map { ($0.rawValue, counts[$0] ?? 0) })
    }

    static func items(
        _ state: DoppAutoState, now: Date, calendar: Calendar, alarms: [String: Date],
        plan: DoppRingPlan = DoppRingPlan()
    ) -> [DoppPhoneContract.Item] {
        let today = calendar.startOfDay(for: now)
        let records = Dictionary(
            state.visibleSorted.compactMap { r in r.entry.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        let items = state.entries.compactMap { e -> DoppPhoneContract.Item? in
            guard e.outcome == .added, !e.undone, let due = e.due,
                let r = e.reminder, let ring = alarms[r]
            else { return nil }
            let facts = e.facts(record: records[e.id], memory: state.memory, open: { alarms[$0] != nil })
            return item(
                e, due: due, ring: ring, weight: facts.effectiveWeight, memory: state.memory, now: now,
                calendar: calendar, plan: plan)
        }
        let start = millis(today)
        return Array(
            items.sorted {
                if $0.due < start && $1.due < start { return $0.due > $1.due }
                if ($0.due < start) != ($1.due < start) { return $0.due >= start }
                return $0.due < $1.due
            }.prefix(DoppPhoneContract.maximumItems))
    }

    private static func item(
        _ e: DoppAutoEntry, due: Date, ring: Date, weight: Int?, memory: DoppMemory,
        now: Date, calendar: Calendar, plan: DoppRingPlan
    ) -> DoppPhoneContract.Item {
        let rings = Self.rings(e, due: due, plan: plan, calendar: calendar, first: ring, now: now)
        var baseRings: [DoppPhoneContract.Ring]?
        if let minutes = e.travel, minutes > 0 {
            var original = e
            original.travel = nil
            let keep = e.usesExactTime || ring == due || rings.contains { $0.kind == "alarm" }
            baseRings = Self.rings(
                original, due: due, plan: plan, calendar: calendar, first: keep ? ring : nil, now: now)
        }
        var item = DoppPhoneContract.Item(
            id: e.id.uuidString.lowercased(), title: phoneText(e.title), due: millis(due), hasTime: e.hasTime,
            alarm: millis(ring), app: phoneText(e.app), sender: phoneText(e.sender), from: e.joined,
            package: DoppApp.isAppPackage(e.package) ? e.package : nil, kind: e.kind.rawValue,
            weight: weight, date: millis(e.date), appID: memory.appForNotice(e.package, e.profile, e.isCurrent)?.id,
            rings: rings, travel: e.travel, baseRings: baseRings,
            dueDay: e.hasTime ? nil : day(due, calendar: calendar),
            advance: e.advance(for: ring).flatMap { (0...1440).contains($0) ? $0 : nil })
        item.endedAt = e.ending.map { millis($0.at) }
        item.completed = e.ending?.completed
        item.restoredAt = e.restoredAt.map(millis)
        if e.previous != nil {
            let earlier = e.earlier(at: now)
            if !earlier.isEmpty {
                item.previous = earlier.map {
                    .init(
                        due: millis($0.due), hasTime: $0.hasTime, changedAt: millis($0.changedAt),
                        allDayTime: $0.allDayTime.map(millis),
                        dueDay: $0.hasTime ? nil : day($0.due, calendar: calendar))
                }
            }
        }
        return item
    }

    static func rings(
        _ e: DoppAutoEntry, due: Date, plan: DoppRingPlan, calendar: Calendar, first: Date? = nil,
        now: Date = .distantPast
    ) -> [DoppPhoneContract.Ring] {
        if e.restoredPast { return [] }
        let times = DoppRings.times(e, due: due, hasTime: e.hasTime, plan: plan, calendar: calendar)
        if e.schedule != nil { return times.map { .init(at: millis($0.at), kind: $0.kind.rawValue) } }
        let extra =
            first.map { DoppRings.additional(times, for: e, due: due, alarm: $0, plan: plan, calendar: calendar) }
            ?? times
        var rings = extra.map { DoppPhoneContract.Ring(at: millis($0.at), kind: $0.kind.rawValue) }
        if let first {
            let apple = DoppRings.appleAlarm(times, hasTime: e.hasTime, now: min(now, first))
            let kind =
                apple.flatMap { abs($0.at.timeIntervalSince(first)) < 1 ? $0.kind.rawValue : nil }
                ?? (first == due || !e.hasTime ? "due" : "alarm")
            rings.append(.init(at: millis(first), kind: kind))
            rings.sort { $0.at < $1.at }
        }
        return Array(rings.prefix(DoppPhoneContract.maximumRings))
    }

    private static func day(_ date: Date, calendar: Calendar) -> String {
        Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day().format(date)
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    private func push(depth: Int) async {
        guard !released, depth < 3, let route = route() else { return }
        let device = agent.book?.device
        let previous = sent?.device == device ? sent : nil
        var kept: [DoppPhoneContract.Item]?
        var phoneKeeps = false
        if settings.phone {
            guard device != nil else { return }
            if settings.enabled && !agent.reminders.authorized {
                agent.diagnostics.recordDopp(.access)
                kept = previous?.snapshot.items ?? []
                phoneKeeps = previous.map { $0.snapshot.keepsItems == true } ?? true
                guard !phoneKeeps || (companionVersion ?? 0) >= DoppPhoneContract.keepsItemsVersion else { return }
            }
        }
        let selection = agent.selectionID
        func currentRoute() -> Bool { !released && agent.selectionID == selection && self.route()?.key == route.key }
        let acked = acks
        var next = snapshot(acked: acked, keeping: kept)
        if phoneKeeps { next.keepsItems = true }
        let force = forced
        let asks = asksAlerts
        forced = false
        asksAlerts = false
        var wire = next
        if !force, acked.isEmpty, let sent = previous, routeKey == route.key {
            let old = sent.snapshot
            if !asks, old.enabled == next.enabled, old.features == next.features, old.keepsItems == next.keepsItems,
                old.items == next.items, old.recent == next.recent, old.sorted == next.sorted, old.today == next.today,
                old.apps == next.apps
            {
                return
            }
            if sent.partial, old.enabled, next.enabled {
                wire = next.changes(since: old.revision, sorted: old.sorted, apps: old.apps)
            }
        }
        defaults.set(Int(next.revision), forKey: Self.revisionKey)
        let reply: DoppPhoneContract.Reply
        do { reply = try await route.send(wire) } catch {
            agent.diagnostics.recordDopp(.sync, error: error)
            if routeKey == route.key {
                routeKey = nil
                phoneCanAlert = nil
            }
            return
        }
        let current = currentRoute()
        if let apps = wire.apps {
            let ids = Set(apps.map(\.id))
            let parts = (reply.appParts ?? [:]).filter { ids.contains($0.key) }.compactMapValues(
                DoppAppKind.init(rawValue:))
            let apply = current && reply.revision == next.revision && !parts.isEmpty
            let used = apply ? await agent.updateAppParts(parts) : 0
            agent.diagnostics.recordDoppKinds(.init(apps: apps.count, parts: parts, used: used))
        }
        guard current, currentRoute() else { return }
        routeKey = route.key
        if phoneCanAlert != reply.canAlert { phoneCanAlert = reply.canAlert }
        let newer = reply.revision > next.revision
        if newer || reply.full == true {
            defaults.set(Int(max(reply.revision, next.revision)), forKey: Self.revisionKey)
            if newer { sent = nil }
            forced = true
            await push(depth: depth + 1)
            return
        }
        acks.removeAll { acked.contains($0) }
        sent = (device, next, reply.partial == true)
        let actions = Array(reply.actions.prefix(DoppPhoneContract.maximumActions))
        guard !actions.isEmpty else { return }
        guard agent.book != nil else {
            sent = nil
            return
        }
        var pending = Set<String>()
        for action in actions {
            if pending.contains(action.id) { continue }
            if !applied.contains(action.actionId) {
                if kept != nil && action.kind != .app && action.kind != .seen {
                    pending.insert(action.id)
                    continue
                }
                let settled = await settle(action)
                guard currentRoute() else { return }
                if !settled {
                    switch action.kind {
                    case .remind, .remindAt, .schedule, .restore: pending.insert(action.id)
                    case .meet: pending.insert(action.actionId)
                    default: break
                    }
                    continue
                }
                applied.append(action.actionId)
            }
            if !acks.contains(action.actionId) { acks.append(action.actionId) }
        }
        if !pending.isEmpty && acks.isEmpty {
            forced = true
            return
        }
        await push(depth: depth + 1)
    }

    private func settle(_ action: DoppPhoneContract.Action) async -> Bool {
        if action.kind == .app { return await agent.chooseApp(action) }
        guard let id = UUID(uuidString: action.id) else { return true }
        func date(_ value: Int64) -> Date { Date(timeIntervalSince1970: Double(value) / 1000) }
        func previous(_ value: DoppPhoneContract.Previous) -> DoppAutoEntry.Previous {
            .init(
                due: date(value.due), hasTime: value.hasTime, changedAt: date(value.changedAt),
                allDayTime: value.allDayTime.map(date))
        }
        let at = action.at.map(date)
        let pickedAt = action.pickedAt.map(date)
        switch action.kind {
        case .done:
            let done = await agent.doneAuto(id, pickedAt: pickedAt)
            return done || !agent.awaitsReminderChange(id)
        case .undo:
            let undone = await agent.undoAuto(id, pickedAt: pickedAt)
            return undone || !agent.awaitsReminderChange(id)
        case .restore:
            guard let entry = agent.auto.entries.first(where: { $0.id == id }),
                entry.recoverable(at: pickedAt ?? agent.clock())
            else { return true }
            return await agent.restoreAuto(id, pickedAt: pickedAt)
        case .remind: return await agent.remindAuto(id, fromPhone: true)
        case .seen: await agent.seeRecord(id)
        case .meet:
            guard let at else { return true }
            let made = await agent.meetCall(id, at: at, entry: UUID(uuidString: action.actionId), fromPhone: true)
            return made || !agent.awaitsMeeting(id)
        case .travel:
            guard let minutes = action.at else { return true }
            let changed = await agent.setTravel(id, minutes: Int(minutes))
            return changed || !agent.awaitsReminderChange(id)
        case .schedule:
            guard let advance = action.advance, (0...1440).contains(advance) else { return true }
            let changed = await agent.reschedule(
                id, at: at, advance: advance, fromPhone: true,
                pickedAt: pickedAt, prior: action.prior.map(previous),
                previous: action.previous?.prefix(5).map(previous))
            return changed || !agent.awaitsReminderChange(id)
        case .remindAt:
            guard let at else { return true }
            let made = await agent.remindAt(id, at: at, fromPhone: true)
            return made || !agent.awaitsTime(id)
        case .app: break
        }
        return true
    }
}
