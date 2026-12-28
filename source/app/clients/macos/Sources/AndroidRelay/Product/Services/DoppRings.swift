import AndroidRelayCore
import AppKit
import Combine
import EventKit
import Foundation

enum DoppRingChoice: String, Codable, CaseIterable, Sendable, Hashable {
    case eveningBefore, threeHours, oneHour, thirtyMinutes, tenMinutes, onTime

    var title: String {
        switch self {
        case .eveningBefore: L10n.render("하루 전 저녁")
        case .threeHours: L10n.render("3시간 전")
        case .oneHour: L10n.render("1시간 전")
        case .thirtyMinutes: L10n.render("30분 전")
        case .tenMinutes: L10n.render("10분 전")
        case .onTime: L10n.render("정각")
        }
    }

    var offset: TimeInterval? {
        switch self {
        case .eveningBefore: nil
        case .threeHours: 3 * 3600
        case .oneHour: 3600
        case .thirtyMinutes: 1800
        case .tenMinutes: 600
        case .onTime: 0
        }
    }

    static let appointmentChoices: [Self] = [.eveningBefore, .oneHour, .thirtyMinutes, .tenMinutes, .onTime]
    static let deadlineChoices: [Self] = [.eveningBefore, .threeHours, .oneHour, .thirtyMinutes, .onTime]
}

struct DoppRingPlan: Equatable, Codable, Sendable {
    var appointment: Set<DoppRingChoice> = [.oneHour, .tenMinutes]
    var deadline: Set<DoppRingChoice> = [.eveningBefore, .oneHour]
}

struct DoppRing: Equatable, Sendable {
    enum Kind: String, Sendable { case before, leaveSoon, leave, due }
    var at: Date
    var kind: Kind

    var rank: Int {
        switch kind {
        case .leave: 3
        case .leaveSoon: 2
        case .due: 1
        case .before: 0
        }
    }
}

enum DoppRings {
    static let merge: TimeInterval = 300
    static let leaveWarning: TimeInterval = 600
    static let travelChoices = [10, 20, 30, 45, 60, 90]
    static let morningHour = 9
    static let eveningHour = 20

    static func appointmentLike(_ kind: DoppKind) -> Bool { kind != .deadline }

    static func times(
        kind: DoppKind, due: Date, hasTime: Bool, exact: Bool, travel: Int?, plan: DoppRingPlan,
        created: Date, calendar: Calendar
    ) -> [DoppRing] {
        func eveningBefore() -> Date? {
            guard let day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: due)) else {
                return nil
            }
            return calendar.date(bySettingHour: eveningHour, minute: 0, second: 0, of: day)
        }
        guard hasTime else {
            guard calendar.startOfDay(for: due) >= calendar.startOfDay(for: created),
                let morning = calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: due)
            else { return [] }
            let current = DoppRing(at: max(morning, created), kind: .due)
            guard kind == .deadline, plan.deadline.contains(.eveningBefore),
                let evening = eveningBefore(), evening > created
            else { return [current] }
            return [DoppRing(at: evening, kind: .before), current]
        }
        let appointment = appointmentLike(kind)
        let chosen = appointment ? plan.appointment : plan.deadline
        let choices: Set<DoppRingChoice> = exact || chosen.isEmpty ? [.onTime] : chosen
        var rings = [DoppRing]()
        for choice in choices.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let offset = choice.offset {
                if choice == .tenMinutes && (travel ?? 0) > 0 { continue }
                rings.append(DoppRing(at: due.addingTimeInterval(-offset), kind: offset == 0 ? .due : .before))
            } else if let evening = eveningBefore() {
                rings.append(DoppRing(at: evening, kind: .before))
            }
        }
        if let travel, travel > 0 {
            let leave = due.addingTimeInterval(-Double(travel) * 60)
            let soon = leave.addingTimeInterval(-leaveWarning)
            rings.removeAll { $0.kind == .before && $0.at > soon }
            rings.append(DoppRing(at: soon, kind: .leaveSoon))
            rings.append(DoppRing(at: leave, kind: .leave))
        }
        rings = rings.filter { $0.at > created }
        if rings.isEmpty && due > created { rings = [DoppRing(at: due, kind: .due)] }
        return merged(rings, within: merge)
    }

    private static func merged(_ rings: [DoppRing], within interval: TimeInterval) -> [DoppRing] {
        var merged = [DoppRing]()
        for ring in rings.sorted(by: { $0.at < $1.at }) {
            if let last = merged.last, ring.at.timeIntervalSince(last.at) <= interval {
                if ring.rank > last.rank { merged[merged.count - 1] = ring }
            } else {
                merged.append(ring)
            }
        }
        return merged
    }

    static func times(_ e: DoppAutoEntry, due: Date, hasTime: Bool, plan: DoppRingPlan, calendar: Calendar)
        -> [DoppRing]
    {
        if let schedule = e.schedule {
            let onTime = schedule.allDayTime ?? due
            var rings = [DoppRing(at: onTime, kind: .due)]
            if schedule.alarm < onTime {
                rings.append(DoppRing(at: schedule.alarm, kind: .before))
            }
            if hasTime, let travel = e.travel, travel > 0 {
                let leave = due.addingTimeInterval(-Double(travel) * 60)
                rings.append(DoppRing(at: leave.addingTimeInterval(-leaveWarning), kind: .leaveSoon))
                rings.append(DoppRing(at: leave, kind: .leave))
            }
            return merged(rings, within: 0)
        }
        return times(
            kind: e.kind, due: due, hasTime: hasTime, exact: e.usesExactTime,
            travel: e.travel, plan: plan, created: e.date, calendar: calendar)
    }

    static func appleAlarm(_ rings: [DoppRing], hasTime: Bool, now: Date) -> DoppRing? {
        rings.first { $0.at >= now && (hasTime || $0.kind == .due) }
    }

    static func additional(
        _ rings: [DoppRing], for e: DoppAutoEntry, due: Date, alarm: Date,
        plan: DoppRingPlan, calendar: Calendar
    ) -> [DoppRing] {
        if e.schedule != nil { return rings.filter { $0.at != alarm } }
        var includeEarlier = false
        if let old = e.previousDue, e.hasTime && old != due && !e.usesExactTime {
            includeEarlier =
                abs(alarm.timeIntervalSince(due)) < 1
                || times(e, due: old, hasTime: true, plan: plan, calendar: calendar).contains {
                    abs($0.at.timeIntervalSince(alarm)) < 1
                }
        }
        return rings.filter {
            let delta = $0.at.timeIntervalSince(alarm)
            guard abs(delta) > 60 else { return false }
            if $0.kind == .leaveSoon || $0.kind == .leave || (!e.hasTime && $0.kind == .before) { return true }
            return !e.usesExactTime && (delta > 0 || includeEarlier)
        }
    }

    static func travelTitle(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return L10n.render("\(minutes)분") }
        if rest == 0 { return L10n.render("\(hours)시간") }
        return L10n.render("\(hours)시간 \(rest)분")
    }

    static func lines(_ ring: DoppRing, due: Date, hasTime: Bool, travel: Int?, calendar: Calendar) -> String {
        let when = DoppAutoWords.when(due, hasTime: hasTime, calendar: calendar)
        switch ring.kind {
        case .leaveSoon, .leave:
            let first = ring.kind == .leave ? L10n.render("지금 출발할 시간이에요") : L10n.render("10분 뒤에 출발하면 맞아요")
            let way = travel.map { L10n.render("가는 데 \(travelTitle($0))") }
            return first + "\n"
                + ([DoppAutoWords.time(due, calendar: calendar), way].compactMap { $0 }.joined(separator: ", "))
        case .before, .due:
            return when
        }
    }
}

@MainActor protocol DoppRingPoster: AnyObject {
    func pendingDoppRings() async -> [String]
    func scheduleDoppRing(id: String, title: String, body: String, at: Date, audible: Bool) async -> Bool
    func removeDoppRings(_ ids: [String])
}

extension RelayUserNotifications: DoppRingPoster {}

struct DoppLaterRing: Equatable, Sendable {
    var title: String
    var body: String
    var at: Date
}

@MainActor final class DoppRingKeeper {
    private let agent: DoppAgent
    private let poster: any DoppRingPoster
    private var watchers = Set<AnyCancellable>()
    private var waiting: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var refused = false
    private var anew = false
    var pause: Duration = .seconds(1)
    private var refreshReminders = false

    init(agent: DoppAgent, poster: any DoppRingPoster) {
        self.agent = agent
        self.poster = poster
    }

    static func id(_ entry: UUID, _ at: Date, due: Date) -> String {
        RelayUserNotifications.doppRingPrefix + entry.uuidString.lowercased()
            + ".\(Int64(at.timeIntervalSince1970)).\(Int64(due.timeIntervalSince1970))"
    }

    static func wanted(
        _ state: DoppAutoState, time: (String) -> DoppReminderTime?, enabled: Bool, plan: DoppRingPlan, now: Date,
        calendar: Calendar
    ) -> [String: DoppLaterRing] {
        var result = [String: DoppLaterRing]()
        for e in state.forAlerts(automatic: enabled, includeScheduled: true).entries
        where e.outcome == .added && !e.undone {
            guard let r = e.reminder, let current = time(r) else { continue }
            var entry = e
            let t = entry.use(current, calendar: calendar)
            if entry.restoredPast { continue }
            let rings = DoppRings.times(entry, due: t.due, hasTime: t.hasTime, plan: plan, calendar: calendar)
            for ring in DoppRings.additional(
                rings, for: entry, due: t.due, alarm: t.alarm ?? t.due, plan: plan, calendar: calendar)
            where ring.at > now {
                let way = e.travel.map { ".\(ring.kind.rawValue).\($0)" } ?? ""
                result[id(e.id, ring.at, due: t.due) + way] = DoppLaterRing(
                    title: e.title,
                    body: DoppRings.lines(ring, due: t.due, hasTime: t.hasTime, travel: e.travel, calendar: calendar),
                    at: ring.at)
            }
        }
        return result
    }

    func start() {
        agent.$book.dropFirst().sink { [weak self] _ in self?.schedule() }.store(in: &watchers)
        let settings = agent.autoSettings
        settings.$enabled.combineLatest(settings.$appointmentRings, settings.$deadlineRings, settings.$macSound)
            .dropFirst()
            .sink { [weak self] _ in self?.schedule() }.store(in: &watchers)
        NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshReminders = true
                self?.schedule()
            }.store(in: &watchers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in if self?.agent.needsRingUpdate == true { self?.schedule() } }.store(in: &watchers)
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.replan() }.store(in: &watchers)
        Timer.publish(every: 600, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.schedule() }.store(in: &watchers)
        schedule()
    }

    func replan() {
        anew = true
        schedule()
    }

    func schedule() {
        waiting?.cancel()
        let pause = self.pause
        waiting = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            self.waiting = nil
            await self.reconcile()
        }
    }

    func reconcile() async {
        let previous = running
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let settings = agent.autoSettings
            guard agent.book != nil || agent.deviceRemoved else { return }
            if agent.needsRingUpdate { await agent.reringAll() }
            let all = Set(await poster.pendingDoppRings())
            let store = agent.reminders
            var refreshed: [String: DoppReminderTime]?
            if refreshReminders {
                refreshReminders = false
                let selection = agent.selectionID
                refreshed = await agent.refreshReminders()
                guard selection == agent.selectionID else { return }
            }
            let wanted =
                store.authorized
                ? Self.wanted(
                    agent.auto,
                    time: { id in
                        if let refreshed { return refreshed[id] }
                        return store.time(id)
                    }, enabled: settings.enabled,
                    plan: settings.ringPlan, now: agent.clock(), calendar: agent.calendar) : [:]
            let suffix = settings.macSound ? ".s" : ".q"
            let keyed = Dictionary(uniqueKeysWithValues: wanted.map { ($0.key + suffix, $0.value) })
            let pending = anew ? [] : all
            let stale = all.subtracting(anew ? [] : Set(keyed.keys))
            anew = false
            var missing = false
            if !stale.isEmpty { poster.removeDoppRings(stale.sorted()) }
            for (key, ring) in keyed.sorted(by: { $0.key < $1.key }) where !pending.contains(key) {
                if !(await poster.scheduleDoppRing(
                    id: key, title: ring.title, body: ring.body, at: ring.at, audible: settings.macSound))
                {
                    missing = true
                }
            }
            if missing && !refused { agent.diagnostics.recordDopp(.alert) }
            refused = missing
        }
        running = task
        await task.value
    }
}
