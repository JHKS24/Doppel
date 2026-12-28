import AndroidRelayCore
import Foundation
import OSLog

enum DoppPriority: String, Codable, Sendable {
    case highest, higher, normal, lower, lowest, excluded

    static let levels: [Self] = [.highest, .higher, .normal, .lower, .lowest]

    var points: Int {
        switch self {
        case .highest: 3
        case .higher: 1
        case .normal, .excluded: 0
        case .lower: -1
        case .lowest: -3
        }
    }
}

enum DoppAppKind: String, CaseIterable, Sendable {
    case clock, leisure, device, mail, ordinary = "none", unknown
}

struct DoppApp: Identifiable, Codable, Equatable, Sendable {
    let package: String
    var profile: String?
    var name: String
    var current: Bool?
    var kind: String?
    var part: String?
    var mail: Bool?
    var choice: DoppPriority?
    var chosenAt: Int64?

    static func isAppPackage(_ package: String) -> Bool {
        !package.isEmpty && package != DoppDecider.chatPackage
    }

    init(_ source: NotificationSource) {
        package = source.packageName
        profile = source.sourceProfileID
        name = source.appName
        current = source.sourceIsCurrentProfile
        kind = source.sourceProfileKind
        part = source.appPart
        if source.mail { mail = true }
    }

    var source: NotificationSource {
        .init(
            packageName: package, appName: name, activeCount: 0, sourceProfileID: profile,
            sourceIsCurrentProfile: current,
            sourceProfileKind: kind, appPart: part, mail: mail == true)
    }

    var id: String { source.id }
    var isMail: Bool { mail == true || part == "mail" }
    var profileLabel: String? {
        if kind == "dual" { return "듀얼 메신저" }
        if kind == "secure" { return "보안 폴더" }
        return current == true || (current == nil && profile == nil) ? nil : "다른 프로필"
    }

    var defaultPriority: DoppPriority {
        if part == "clock" || part == "leisure" || part == "device" { return .excluded }
        return current == true || kind == "dual" || (current == nil && profile == nil) ? .normal : .excluded
    }

    var priority: DoppPriority {
        get { choice ?? defaultPriority }
        set { choose(newValue) }
    }

    var enabled: Bool {
        get { priority != .excluded }
        set { priority = newValue ? .normal : .excluded }
    }

    mutating func choose(_ value: DoppPriority?, at time: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        choice = value
        chosenAt = max(time, min(chosenAt ?? 0, Int64.max - 1) + 1)
    }

    static func ordered(_ a: Self, _ b: Self) -> Bool {
        if a.enabled != b.enabled { return a.enabled }
        let comparison = a.name.localizedStandardCompare(b.name)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        if (a.current == true) != (b.current == true) { return a.current == true }
        return a.id < b.id
    }
}

extension DoppMemory {
    var currentProfile: String? {
        apps.first { $0.current == true && $0.profile != nil }?.profile
    }

    mutating func adoptApps(_ profile: String) {
        for i in apps.indices.reversed()
        where apps[i].profile == nil
            && (apps[i].current == nil || (apps[i].package == "android" && apps[i].current == false))
        {
            let old = apps[i]
            if let j = apps.firstIndex(where: { $0.package == old.package && $0.profile == profile }) {
                if apps[j].choice == nil {
                    apps[j].choice = old.choice
                    apps[j].chosenAt = old.chosenAt
                }
                apps.remove(at: i)
            } else {
                apps[i].profile = profile
                apps[i].current = true
                apps[i].kind = "current"
            }
        }
    }

    @discardableResult mutating func observe(_ source: NotificationSource) -> Int? {
        let change = updateApp(source)
        if change?.newMail == true { dropMailWriters() }
        return change?.index
    }

    mutating func observeApps(_ notices: [AndroidNotificationSnapshot]) {
        var newMail = false
        for notice in notices {
            if updateApp(NotificationSource(notice))?.newMail == true { newMail = true }
        }
        if newMail { dropMailWriters() }
    }

    mutating func updateApp(_ source: NotificationSource) -> (index: Int, newMail: Bool)? {
        guard DoppApp.isAppPackage(source.packageName) else { return nil }
        if let i = appIndexForNotice(source.packageName, source.sourceProfileID, source.sourceIsCurrentProfile) {
            guard apps[i].profile == source.sourceProfileID else { return (i, false) }
            let wasMail = apps[i].isMail
            apps[i].name = source.appName
            if let part = source.appPart { apps[i].part = part }
            if source.mail { apps[i].mail = true }
            if let kind = source.sourceProfileKind { apps[i].kind = kind }
            if let current = source.sourceIsCurrentProfile { apps[i].current = current }
            return (i, !wasMail && apps[i].isMail)
        }
        let app = DoppApp(source)
        apps.append(app)
        return (apps.count - 1, app.isMail)
    }

    mutating func dropMailWriters() {
        let memory = self
        seen.removeAll { s in
            guard let package = s.package, !package.isEmpty,
                memory.appForNotice(package, s.profile, s.isCurrent)?.isMail == true
            else { return false }
            return memory.person(named: s.name) == nil
        }
    }

    mutating func applyPeople(_ draft: [DoppPerson], original: [DoppPerson]) {
        guard draft != original else { return }
        let before = Dictionary(original.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kept = Set(draft.map(\.id))
        people.removeAll { before[$0.id] != nil && !kept.contains($0.id) }
        for person in draft {
            guard let previous = before[person.id] else {
                people.append(person)
                continue
            }
            guard person != previous, let i = people.firstIndex(where: { $0.id == person.id }) else { continue }
            if person.names != previous.names { people[i].names = person.names }
            if person.role != previous.role { people[i].role = person.role }
            if person.priority != previous.priority { people[i].priority = person.priority }
        }
    }

    mutating func refreshApps(_ latest: [DoppApp]) {
        let latest = latest.filter { DoppApp.isAppPackage($0.package) }
        if let profile = latest.first(where: { $0.current == true && $0.profile != nil })?.profile {
            adoptApps(profile)
        }
        for var app in latest {
            if let i = apps.firstIndex(where: { $0.id == app.id }) {
                if let time = apps[i].chosenAt, time > (app.chosenAt ?? 0) { app.choose(apps[i].choice, at: time) }
                apps[i] = app
            } else {
                apps.append(app)
            }
        }
        dropMailWriters()
    }

    mutating func setPriority(_ priority: DoppPriority, for record: DoppSortedNotice, app: Bool) {
        if app {
            guard
                let index = appIndexForNotice(record.package, record.profile, record.isCurrent)
                    ?? observe(record.appSource)
            else { return }
            apps[index].priority = priority
        } else if let person = sender(record.author), let index = people.firstIndex(where: { $0.id == person.id }) {
            people[index].priority = priority
        } else {
            people.append(DoppPerson(names: [record.author], priority: priority))
        }
    }

    @discardableResult mutating func applyParts(_ parts: [String: DoppAppKind]) -> Int {
        var used = 0
        for i in apps.indices {
            guard let kind = parts[apps[i].id], kind != .unknown else { continue }
            apps[i].part = kind == .ordinary ? nil : kind.rawValue
            if kind == .mail { apps[i].mail = true }
            used += 1
        }
        dropMailWriters()
        return used
    }

    mutating func applyChoice(_ action: DoppPhoneContract.Action) -> Bool {
        guard action.kind == .app, let raw = action.priority, let value = DoppPriority(rawValue: raw),
            let at = action.at,
            let index = apps.firstIndex(where: { $0.id == action.id }), at > (apps[index].chosenAt ?? 0)
        else { return false }
        apps[index].choose(value, at: at)
        return true
    }

    func app(_ package: String, _ profile: String?) -> DoppApp? {
        guard DoppApp.isAppPackage(package) else { return nil }
        return apps.first { $0.package == package && $0.profile == profile }
    }

    private func appIndexForNotice(_ package: String, _ profile: String?, _ isCurrent: Bool?) -> Int? {
        guard DoppApp.isAppPackage(package) else { return nil }
        if let known = apps.firstIndex(where: { $0.package == package && $0.profile == profile }) { return known }
        guard profile == nil, isCurrent != false || package == "android", let currentProfile else { return nil }
        return apps.firstIndex { $0.package == package && $0.profile == currentProfile }
    }

    func appForNotice(_ package: String, _ profile: String?, _ isCurrent: Bool?) -> DoppApp? {
        appIndexForNotice(package, profile, isCurrent).map { apps[$0] }
    }

    func allows(_ source: NotificationSource) -> Bool {
        let saved = appForNotice(source.packageName, source.sourceProfileID, source.sourceIsCurrentProfile)
        if let choice = saved?.choice { return choice != .excluded }
        return source.appPart == nil ? (saved ?? DoppApp(source)).enabled : DoppApp(source).enabled
    }

    func sender(_ name: String) -> DoppPerson? {
        person(named: name)
            ?? people.first { person in
                person.names.contains { DoppNames.contains($0, in: name) }
            }
    }

    func weight(package: String, profile: String?, isCurrent: Bool? = nil, sender name: String, speaker: String? = nil)
        -> Int
    {
        let person = sender(speaker ?? name)
        let total = (person?.priority.points ?? 0) + (appForNotice(package, profile, isCurrent)?.priority.points ?? 0)
        return min(3, max(-3, total))
    }
}

extension DoppSortedNotice {
    var speaker: String? { keys?.first { $0.hasPrefix("s:") }.map { String($0.dropFirst(2)) } }

    var author: String { speaker ?? sender }

    func displayWho(in memory: DoppMemory) -> String? {
        guard who != nil || speaker != nil else { return nil }
        return memory.who(author)
    }

    var appSource: NotificationSource {
        .init(
            packageName: package, appName: app, activeCount: 0, sourceProfileID: profile,
            sourceIsCurrentProfile: isCurrent)
    }

    func weight(in memory: DoppMemory) -> Int {
        memory.weight(package: package, profile: profile, isCurrent: isCurrent, sender: sender, speaker: speaker)
    }

    func findsMe(in memory: DoppMemory) -> Bool {
        alerts(in: memory) || (kind == .question && mine == true)
            || ([.plans, .replies].contains(DoppGroup(kind))
                && memory.appForNotice(package, profile, isCurrent)?.priority == .highest)
    }

    func alerts(in memory: DoppMemory) -> Bool {
        calling == true
            || (conversation != false && [.plans, .replies].contains(DoppGroup(kind))
                && memory.sender(author)?.priority == .highest)
    }
}

extension DoppAutoState {
    var currentProfile: String? {
        memory.currentProfile ?? sorted.first { $0.isCurrent == true && $0.profile != nil }?.profile
            ?? entries.first { $0.isCurrent == true && $0.profile != nil }?.profile
    }

    mutating func adoptCurrentProfile(_ profile: String) {
        var adopted = 0
        for i in sorted.indices where sorted[i].profile == nil && sorted[i].isCurrent == nil {
            sorted[i].profile = profile
            sorted[i].isCurrent = true
            adopted += 1
        }
        for i in entries.indices where entries[i].profile == nil && entries[i].isCurrent == nil {
            entries[i].profile = profile
            entries[i].isCurrent = true
        }
        memory.adoptApps(profile)
        for i in memory.corrections.indices.reversed()
        where memory.corrections[i].profile == nil && memory.corrections[i].isCurrent == nil {
            let old = memory.corrections[i]
            let other = memory.corrections.firstIndex {
                $0.package == old.package && $0.profile == profile && $0.sender == old.sender
            }
            memory.corrections[i].profile = profile
            memory.corrections[i].isCurrent = true
            if let other { memory.corrections.remove(at: min(i, other)) }
        }
        for i in memory.seen.indices.reversed()
        where memory.seen[i].package != nil && memory.seen[i].profile == nil && memory.seen[i].isCurrent == nil {
            let old = memory.seen[i]
            if let j = memory.seen.firstIndex(where: {
                $0.package == old.package && $0.profile == profile && $0.name == old.name
            }) {
                let current = memory.seen[j]
                let (earlier, later) = old.last < current.last ? (old, current) : (current, old)
                memory.seen[j].count += old.count
                memory.seen[j].last = later.last
                memory.seen[j].rooms = earlier.rooms.filter { !later.rooms.contains($0) } + later.rooms
                memory.seen.remove(at: i)
            } else {
                memory.seen[i].profile = profile
                memory.seen[i].isCurrent = true
            }
        }
        if adopted > 0 {
            Logger(subsystem: "local.androidrelay", category: "dopp-profile").notice(
                "adopted_sorted_rows=\(adopted, privacy: .public)")
        }
    }

    var visibleEntries: [DoppAutoEntry] {
        entries.filter {
            !$0.undone
                && ($0.reminder != nil && $0.outcome == .added
                    || memory.appForNotice($0.package, $0.profile, $0.isCurrent)?.priority != .excluded)
        }
    }

    var visibleSorted: [DoppSortedNotice] {
        sorted.filter { memory.appForNotice($0.package, $0.profile, $0.isCurrent)?.priority != .excluded }
    }

    func visibleSorted(at now: Date, calendar: Calendar) -> [DoppSortedNotice] {
        visibleSorted.map { record in
            guard let due = record.relatedDue,
                !record.upcoming(due, hasTime: record.relatedHasTime, now: now, calendar: calendar)
            else { return record }
            var current = record
            current.related = nil
            current.relatedDue = nil
            current.relatedHasTime = nil
            return current
        }
    }
}
