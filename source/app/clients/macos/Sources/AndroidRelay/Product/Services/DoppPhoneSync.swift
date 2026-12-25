import AndroidRelayCore
import Combine
import Foundation

struct DoppPhoneRoute {
    let key: UUID
    var version: Int64? = nil
    let send: @MainActor (DoppPhoneContract.Snapshot) async throws -> DoppPhoneContract.Reply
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
    private var sent: (key: UUID, snapshot: DoppPhoneContract.Snapshot, partial: Bool)?
    private var routeKey: UUID?
    private var companionVersion: Int64?
    private var forced = false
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

    var silent: Bool { settings.enabled && settings.phone && peer == .ready && phoneCanAlert == false }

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

    func snapshot(acked: [String]) -> DoppPhoneContract.Snapshot {
        let enabled = settings.enabled && settings.phone
        let now = agent.clock()
        let (state, alarms) = enabled ? agent.auto.scheduled(agent.reminders.time) : (DoppAutoState(), [:])
        let items = Self.items(state, now: now, calendar: agent.calendar, alarms: alarms, plan: settings.ringPlan)
        let sorted = Self.sorted(
            state, now: now, calendar: agent.calendar, alerts: settings.callNow, open: { alarms[$0] != nil })
        let today = enabled ? Self.today(state, now: now, calendar: agent.calendar) : [:]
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
        return .init(
            revision: revision + 1, enabled: enabled, items: items, acked: acked, sorted: sorted, today: today,
            apps: apps,
            features: DoppPhoneContract.features)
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
        return DoppSortedNotice.preferred(
            state.visibleSorted, memory: state.memory, maximum: DoppPhoneContract.maximumSorted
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
            let ask = e?.canRemind(at: now) == true
            let askTime =
                e?.asksTime == true && r.findsMe(in: state.memory) && [.plans, .replies].contains(DoppGroup(r.kind))
            let meeting = r.relatedDue.flatMap { $0 >= calendar.startOfDay(for: now) ? millis($0) : nil }
            var row = DoppPhoneContract.Sorted(
                id: r.id.uuidString.lowercased(), group: r.kind.silent ? "ads" : DoppGroup(r.kind).rawValue,
                line: phoneText(r.line), app: phoneText(r.app), sender: phoneText(r.sender),
                package: DoppApp.isAppPackage(r.package) ? r.package : "", date: millis(r.date), did: did,
                entry: e?.id.uuidString.lowercased(), ask: ask,
                who: r.displayWho(in: state.memory), important: r.findsMe(in: state.memory) ? true : nil,
                call: notify ? r.call : nil, callText: notify ? r.callText : nil,
                detail: r.spamReason?.title(.korean) ?? r.related,
                meetAt: r.canMeet && (e?.undone ?? true) ? meeting : nil,
                kind: r.kind.rawValue, calling: r.calling == true ? true : nil, vip: facts.weight == 3 ? true : nil,
                mine: r.mine == true ? true : nil,
                due: (ask && e?.hasTime == true ? e?.due : facts.due).map { millis($0) },
                reminded: r.hasReminder(e, open: open) ? true : nil, seen: r.seen == true ? true : nil,
                undone: e?.undone == true ? true : nil, weight: facts.weight,
                appID: state.memory.appForNotice(r.package, r.profile, r.isCurrent)?.id)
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
            let rings = Self.rings(e, due: due, plan: plan, calendar: calendar, first: ring)
            return .init(
                id: e.id.uuidString.lowercased(), title: phoneText(e.title), due: millis(due), hasTime: e.hasTime,
                alarm: millis(ring), app: phoneText(e.app), sender: phoneText(e.sender), from: e.joined,
                package: DoppApp.isAppPackage(e.package) ? e.package : nil, kind: e.kind.rawValue,
                weight: facts.effectiveWeight, date: millis(e.date),
                appID: state.memory.appForNotice(e.package, e.profile, e.isCurrent)?.id,
                rings: rings, travel: e.travel)
        }
        let start = millis(today)
        return Array(
            items.sorted {
                if $0.due < start && $1.due < start { return $0.due > $1.due }
                if ($0.due < start) != ($1.due < start) { return $0.due >= start }
                return $0.due < $1.due
            }.prefix(DoppPhoneContract.maximumItems))
    }

    static func rings(_ e: DoppAutoEntry, due: Date, plan: DoppRingPlan, calendar: Calendar, first: Date? = nil)
        -> [DoppPhoneContract.Ring]
    {
        var rings = DoppRings.times(e, due: due, hasTime: e.hasTime, plan: plan, calendar: calendar)
        if let first {
            let kind =
                rings.first { abs($0.at.timeIntervalSince(first)) < 1 }?.kind
                ?? (first == due || !e.hasTime ? .due : .before)
            rings = [DoppRing(at: first, kind: kind)] + rings.filter { $0.at.timeIntervalSince(first) > 60 }
        }
        return rings.prefix(DoppPhoneContract.maximumRings)
            .map { .init(at: millis($0.at), kind: $0.kind.rawValue) }
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    private func push(depth: Int) async {
        guard !released, depth < 3, let route = route() else { return }
        if settings.enabled && settings.phone {
            guard agent.book != nil else { return }
            guard agent.reminders.authorized else {
                agent.diagnostics.recordDopp(.access)
                return
            }
        }
        let selection = agent.selectionID
        func currentRoute() -> Bool { !released && agent.selectionID == selection && self.route()?.key == route.key }
        let acked = acks
        let next = snapshot(acked: acked)
        let force = forced
        forced = false
        var wire = next
        if !force, acked.isEmpty, let sent, sent.key == route.key {
            let old = sent.snapshot
            if old.enabled == next.enabled, old.items == next.items, old.sorted == next.sorted, old.today == next.today,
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
            sent = nil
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
        if reply.revision > next.revision || reply.full == true {
            defaults.set(Int(max(reply.revision, next.revision)), forKey: Self.revisionKey)
            sent = nil
            await push(depth: depth + 1)
            return
        }
        acks.removeAll { acked.contains($0) }
        sent = (route.key, next, reply.partial == true)
        let actions = Array(reply.actions.prefix(DoppPhoneContract.maximumActions))
        guard !actions.isEmpty else { return }
        var pending = Set<String>()
        for action in actions {
            if pending.contains(action.id) { continue }
            if !applied.contains(action.actionId) {
                let settled = await settle(action)
                guard currentRoute() else { return }
                if !settled {
                    switch action.kind {
                    case .remind, .remindAt: pending.insert(action.id)
                    case .meet: pending.insert(action.actionId)
                    default: break
                    }
                    continue
                }
                applied.append(action.actionId)
            }
            if !acks.contains(action.actionId) { acks.append(action.actionId) }
        }
        await push(depth: depth + 1)
    }

    private func settle(_ action: DoppPhoneContract.Action) async -> Bool {
        if action.kind == .app { return await agent.chooseApp(action) }
        guard let id = UUID(uuidString: action.id) else { return true }
        let at = action.at.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        switch action.kind {
        case .done:
            let done = await agent.doneAuto(id)
            return done || !agent.awaitsReminderChange(id)
        case .undo:
            let undone = await agent.undoAuto(id)
            return undone || !agent.awaitsReminderChange(id)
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
        case .remindAt:
            guard let at else { return true }
            let made = await agent.remindAt(id, at: at, fromPhone: true)
            return made || !agent.awaitsTime(id)
        case .app: break
        }
        return true
    }
}
