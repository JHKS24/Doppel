import AndroidRelayCore
import Combine
import EventKit
import Foundation

struct DoppPhoneRoute {
    let key: ObjectIdentifier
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
    private var waiting: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private var acks: [String] = []
    private var sent:
        (
            key: ObjectIdentifier, enabled: Bool, items: [DoppPhoneContract.Item], sorted: [DoppPhoneContract.Sorted]?,
            today: [String: Int]?
        )?
    private var routeKey: ObjectIdentifier?
    private var forced = false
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

    func watch(_ connections: AnyPublisher<Void, Never>) {
        connections.receive(on: RunLoop.main).sink { [weak self] in self?.connectionChanged() }.store(in: &watchers)
        agent.$book.dropFirst().sink { [weak self] _ in self?.schedule() }.store(in: &watchers)
        settings.$enabled.combineLatest(settings.$phone, settings.$callNow).dropFirst().removeDuplicates { $0 == $1 }
            .sink { [weak self] _ in self?.schedule(soon: true) }.store(in: &watchers)
        NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.schedule() }.store(in: &watchers)
        connectionChanged()
    }

    func connectionChanged() {
        let current = route()
        let next: Peer = current != nil ? .ready : (connected() ? .old : .none)
        if peer != next { peer = next }
        let key = current?.key
        guard key != routeKey else { return }
        routeKey = key
        if key != nil { schedule(soon: true) }
    }

    func nudge() {
        forced = true
        schedule(soon: true)
    }

    func schedule(soon: Bool = false) {
        waiting?.cancel()
        let pause = soon ? Duration.milliseconds(200) : delay
        waiting = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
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
        let store = agent.reminders
        let now = agent.clock()
        let items =
            enabled
            ? Self.items(
                agent.auto, now: now, calendar: agent.calendar,
                open: { store.status($0) == .open }, alarm: { store.alarm($0) }) : []
        let sorted =
            enabled
            ? Self.sorted(agent.auto, now: now, alerts: settings.callNow, open: { store.status($0) == .open }) : []
        let today = enabled ? Self.today(agent.auto, now: now, calendar: agent.calendar) : [:]
        return .init(revision: revision + 1, enabled: enabled, items: items, acked: acked, sorted: sorted, today: today)
    }

    static func sorted(_ state: DoppAutoState, now: Date, alerts: Bool = true, open: (String) -> Bool = { _ in true })
        -> [DoppPhoneContract.Sorted]
    {
        let entries = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return state.sorted.prefix(DoppPhoneContract.maximumSorted).map { r in
            let e = r.entry.flatMap { entries[$0] }
            let did: String =
                switch e?.outcome {
                case .added?: e?.undone == true ? "" : "added"
                case .moved?: "moved"
                case .completed?: "completed"
                case .listed?: "listed"
                default: ""
                }
            let ask = e.map { $0.outcome == .question && !$0.undone && ($0.due.map { $0 > now } ?? false) } ?? false
            return .init(
                id: r.id.uuidString.lowercased(), group: DoppGroup(r.kind).rawValue, line: r.line, app: r.app,
                sender: r.sender, package: r.package, date: millis(r.date), did: did,
                entry: e?.id.uuidString.lowercased(), ask: ask,
                who: r.who, important: r.findsMe ? true : nil, call: alerts ? r.call : nil,
                callText: alerts ? r.callText : nil,
                detail: r.schedule == true ? r.text : r.related,
                meetAt: r.canMeet && e.map({ $0.undone }) ?? true ? r.relatedDue.map { millis($0) } : nil,
                kind: r.kind.rawValue, calling: r.calling == true ? true : nil, vip: r.vip == true ? true : nil,
                mine: r.mine == true ? true : nil, due: r.facts(entry: e, open: open).due.map { millis($0) },
                reminded: r.hasReminder(e, open: open) ? true : nil, seen: r.seen == true ? true : nil,
                undone: e?.undone == true ? true : nil)
        }
    }

    static func today(_ state: DoppAutoState, now: Date, calendar: Calendar) -> [String: Int] {
        let counts = DoppGroup.counts(state.sorted, since: calendar.startOfDay(for: now))
        return Dictionary(uniqueKeysWithValues: DoppGroup.allCases.map { ($0.rawValue, counts[$0] ?? 0) })
    }

    static func items(
        _ state: DoppAutoState, now: Date, calendar: Calendar, open: (String) -> Bool,
        alarm: (String) -> Date?
    ) -> [DoppPhoneContract.Item] {
        let today = calendar.startOfDay(for: now)
        let kept = state.entries.filter { e in
            guard e.outcome == .added, !e.undone, let due = e.due, let r = e.reminder else { return false }
            return calendar.startOfDay(for: due) >= today && open(r)
        }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        return kept.prefix(DoppPhoneContract.maximumItems).compactMap { e in
            guard let due = e.due, let r = e.reminder else { return nil }
            let ring = alarm(r) ?? due
            return .init(
                id: e.id.uuidString.lowercased(), title: e.title, due: Self.millis(due), hasTime: e.hasTime,
                alarm: Self.millis(ring), app: e.app, sender: e.sender, from: e.joined, package: e.package,
                kind: e.kind.rawValue)
        }
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    private func push(depth: Int) async {
        guard depth < 3, let route = route() else { return }
        let acked = acks
        let next = snapshot(acked: acked)
        let force = forced
        forced = false
        if !force, acked.isEmpty, let sent, sent.key == route.key, sent.enabled == next.enabled,
            sent.items == next.items,
            sent.sorted == next.sorted, sent.today == next.today
        {
            return
        }
        defaults.set(Int(next.revision), forKey: Self.revisionKey)
        guard let reply = try? await route.send(next) else { return }
        if reply.revision > next.revision {
            defaults.set(Int(reply.revision), forKey: Self.revisionKey)
            sent = nil
            await push(depth: depth + 1)
            return
        }
        acks.removeAll { acked.contains($0) }
        sent = (route.key, next.enabled, next.items, next.sorted, next.today)
        let actions = Array(reply.actions.prefix(DoppPhoneContract.maximumActions))
        guard !actions.isEmpty else { return }
        for action in actions {
            if !applied.contains(action.actionId) {
                applied.append(action.actionId)
                if let id = UUID(uuidString: action.id) {
                    switch action.kind {
                    case .done: await agent.doneAuto(id)
                    case .undo: await agent.undoAuto(id)
                    case .remind: await agent.remindAuto(id)
                    case .seen: await agent.seeRecord(id)
                    case .meet:
                        if let at = action.at {
                            await agent.meetCall(id, at: Date(timeIntervalSince1970: Double(at) / 1000))
                        }
                    }
                }
            }
            if !acks.contains(action.actionId) { acks.append(action.actionId) }
        }
        await push(depth: depth + 1)
    }
}
