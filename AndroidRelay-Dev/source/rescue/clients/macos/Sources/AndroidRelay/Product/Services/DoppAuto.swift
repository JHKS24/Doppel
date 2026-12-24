import AndroidRelayCore
import Foundation

enum DoppKind: String, Codable, CaseIterable, Sendable {
    case appointment, deadline, changed, cancelled, question, update, promotion, chatter, spam

    var silent: Bool { self == .promotion || self == .spam }
}

enum DoppSpamReason: String, Codable, Sendable {
    case gambling, loans, investment, jobs, prize, family, notice, overseas, manual

    var title: String { title(L10n.language) }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .gambling: L10n.render("도박 권유", language: language)
        case .loans: L10n.render("대출 권유", language: language)
        case .investment: L10n.render("투자 권유", language: language)
        case .jobs: L10n.render("알바 권유", language: language)
        case .prize: L10n.render("가짜 당첨", language: language)
        case .family: L10n.render("가족 사칭", language: language)
        case .notice: L10n.render("가짜 안내", language: language)
        case .overseas: L10n.render("모르는 해외 번호", language: language)
        case .manual: L10n.render("직접 옮김", language: language)
        }
    }
}

struct DoppReading: Equatable, Sendable {
    var kind: DoppKind
    var title: String
}

struct DoppReminderAnswer: Sendable {
    let person: String
    let remind: Bool
}

protocol DoppNoticeReader: Sendable {
    func wanted(owner: String, group: Bool, writer: String, body: String) async throws -> Bool
    func reminder(owner: String, app: String, writer: String, body: String) async throws -> DoppReminderAnswer
    func verdict(app: String, sender: String, body: String, source: DoppSender) async throws -> DoppVerdict?
    func read(app: String, sender: String, body: String, part: String?) async throws -> DoppReading
}

enum DoppReminderStatus: Equatable, Sendable { case open, completed, missing, unavailable }
typealias DoppReminderTime = (due: Date, hasTime: Bool, alarm: Date?)

@MainActor protocol DoppReminderStore: AnyObject {
    func requestAccess() async throws -> Bool
    func add(title: String, notes: String, due: Date, hasTime: Bool, alarm: Date) throws -> String
    func status(_ id: String) -> DoppReminderStatus
    var authorized: Bool { get }
    func time(_ id: String) -> DoppReminderTime?
    func move(_ id: String, due: Date, hasTime: Bool, alarm: Date) throws
    func setCompleted(_ id: String, _ done: Bool) throws
    func remove(_ id: String) throws
    func owns(_ id: String) -> Bool
}

extension DoppReminderStore {
    func owns(_ id: String) -> Bool { true }

    func accessForDopp(_ diagnostics: ProductDiagnostics) async -> Bool {
        do {
            if try await requestAccess() { return true }
            diagnostics.recordDopp(.access)
        } catch {
            diagnostics.recordDopp(.access, error: error)
        }
        return false
    }
}

struct DoppIncoming: Equatable, Sendable {
    var source: String
    var package: String
    var profile: String?
    var isCurrent: Bool?
    var app: String
    var sender: String
    var body: String
    var date: Date
    var conversation = true

    init(
        source: String, package: String, app: String, sender: String, body: String, date: Date,
        conversation: Bool = true,
        profile: String? = nil, isCurrent: Bool? = nil
    ) {
        self.profile = profile
        self.isCurrent = isCurrent
        self.conversation = conversation
        self.source = source
        self.package = package
        self.app = app
        self.sender = sender
        self.body = body
        self.date = date
    }

    init(_ n: AndroidNotificationSnapshot) {
        self.init(
            source: DoppNotice.fingerprint(n), package: n.packageName, app: n.appName,
            sender: String(n.title.prefix(128)),
            body: String(n.body.prefix(1200)),
            date: Date(timeIntervalSince1970: Double(n.postedAtEpochMilliseconds) / 1000),
            conversation: n.replyAction != nil, profile: n.sourceProfileID, isCurrent: n.sourceIsCurrentProfile)
    }

    var automated: Bool {
        DoppNames.assistants.contains(package.lowercased()) || (conversation && DoppNames.sameApp(app, sender: sender))
    }

    var alreadyScheduled: Bool {
        let name = app.lowercased().filter { $0.isLetter || $0.isNumber }
        return [
            "com.android.calendar", "com.google.android.calendar", "com.samsung.android.calendar",
            "com.samsung.android.app.reminder", "com.google.android.apps.tasks", "com.microsoft.todos", "com.todoist",
        ].contains(package)
            || ["캘린더", "달력", "미리알림", "리마인더", "할일", "calendar", "reminder"].contains(where: name.contains)
            || ["todo", "tasks"].contains(where: { name.hasPrefix($0) || name.hasSuffix($0) })
    }

    var isEmpty: Bool {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = app.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty { return true }
        return !name.isEmpty && body == name && (title.isEmpty || title == name)
    }
}

struct DoppAutoEntry: Codable, Equatable, Identifiable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case added, moved, completed, listed, question

        var undoTitle: LocalizedContent {
            switch self {
            case .added: "미리 알림 삭제"
            case .moved: "원래 시각으로"
            case .completed: "완료 취소"
            case .listed, .question: "목록에서 지우기"
            }
        }
    }
    var id = UUID()
    var source: String
    var package: String
    var profile: String?
    var isCurrent: Bool?
    var app: String
    var sender: String
    var title: String
    var kind: DoppKind
    var outcome: Outcome
    var due: Date?
    var hasTime = false
    var guessed = false
    var reminder: String?
    var target: UUID?
    var previousDue: Date?
    var previousHasTime: Bool?
    var undone = false
    var date: Date
    var joined: String?
    var speaker: String?
    var travel: Int?
    var exact: Bool?

    var asksTime: Bool { outcome == .listed && !undone && due == nil && reminder == nil }

    var takesTime: Bool { outcome == .listed && !undone && reminder == nil }

    func canRemind(at now: Date, fromPhone: Bool = false) -> Bool {
        outcome == .question && !undone && due.map { fromPhone || $0 > now } == true
    }
}

enum DoppChatResult: Equatable, Sendable {
    case added(DoppAutoEntry), existing(DoppAutoEntry), noAccess, noPhone, notSaved
}

struct DoppAutoState: Codable, Equatable, Sendable {
    func scheduled(_ read: (String) -> DoppReminderTime?) -> (Self, [String: Date]) {
        var state = self
        var alarms = [String: Date]()
        for i in entries.indices where entries[i].outcome == .added && !entries[i].undone {
            guard let id = entries[i].reminder, let time = read(id) else { continue }
            if entries[i].due != time.due { state.entries[i].guessed = false }
            state.entries[i].due = time.due
            state.entries[i].hasTime = time.hasTime
            alarms[id] = time.alarm ?? time.due
        }
        return (state, alarms)
    }

    var entries: [DoppAutoEntry] = []
    var read: [String] = []
    var readCount = 0
    var promotions = 0
    var digestDay: String?
    var sorted: [DoppSortedNotice] = []
    var personalMessages = true
    var appNoticesReviewed = true
    var undatedPlansReviewed = true
    var memory = DoppMemory()
    var lastTravel: Int?
    var ringPlan: DoppRingPlan?

    mutating func seeEntry(_ id: UUID) {
        for i in sorted.indices where sorted[i].entry == id { sorted[i].seen = true }
    }
}

extension DoppAutoState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([DoppAutoEntry].self, forKey: .entries) ?? []
        read = try c.decodeIfPresent([String].self, forKey: .read) ?? []
        readCount = try c.decodeIfPresent(Int.self, forKey: .readCount) ?? 0
        promotions = try c.decodeIfPresent(Int.self, forKey: .promotions) ?? 0
        digestDay = try c.decodeIfPresent(String.self, forKey: .digestDay)
        sorted = try c.decodeIfPresent([DoppSortedNotice].self, forKey: .sorted) ?? []
        personalMessages = try c.decodeIfPresent(Bool.self, forKey: .personalMessages) ?? false
        appNoticesReviewed = try c.decodeIfPresent(Bool.self, forKey: .appNoticesReviewed) ?? false
        undatedPlansReviewed = try c.decodeIfPresent(Bool.self, forKey: .undatedPlansReviewed) ?? false
        memory = try c.decodeIfPresent(DoppMemory.self, forKey: .memory) ?? DoppMemory()
        lastTravel = try c.decodeIfPresent(Int.self, forKey: .lastTravel)
        ringPlan = try c.decodeIfPresent(DoppRingPlan.self, forKey: .ringPlan)
    }
}

struct DoppSortedNotice: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var source: String
    var package: String
    var profile: String?
    var isCurrent: Bool?
    var app: String
    var sender: String
    var kind: DoppKind
    var line: String
    var date: Date
    var entry: UUID?
    var who: String?
    var mine: Bool?
    var due: Date?
    var hasTime: Bool?
    var guessed: Bool?
    var keys: [String]?
    var call: String?
    var callText: String?
    var text: String?
    var person: String?
    var schedule: Bool?
    var calling: Bool?
    var related: String?
    var relatedDue: Date?
    var relatedHasTime: Bool?
    var spamReason: DoppSpamReason?
    var seen: Bool?
    var conversation: Bool?

    var canMeet: Bool { calling == true && related != nil && relatedDue != nil }

    nonisolated static let limit = 300
    nonisolated static let days = 7
    nonisolated static let lineLength = 80

    nonisolated static func line(_ body: String) -> String {
        let flat = body.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(DoppContext.scrub(flat).prefix(lineLength))
    }

    static func keep(_ list: [DoppSortedNotice], now: Date, memory: DoppMemory = .init()) -> [DoppSortedNotice] {
        let since = cutoff(now)
        return preferred(list.filter { $0.date >= since }, memory: memory)
    }

    static func cutoff(_ now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    static func preferred(_ list: [DoppSortedNotice], memory: DoppMemory, maximum: Int? = nil) -> [DoppSortedNotice] {
        let count = maximum ?? limit
        guard list.count > count else { return list }
        var priority = [Int]()
        var ordinary = [Int]()
        var quiet = [Int]()
        for (i, row) in list.enumerated() {
            if row.kind == .question || row.findsMe(in: memory) {
                priority.append(i)
            } else if row.kind.silent || row.kind == .chatter {
                quiet.append(i)
            } else {
                ordinary.append(i)
            }
        }
        let slots = maximum ?? max(limit, priority.count)
        return (priority + ordinary + quiet).prefix(slots).sorted().map { list[$0] }
    }
}

enum DoppGroup: String, CaseIterable, Codable, Sendable {
    case plans, replies, news, chatter, ads, spam

    init(_ kind: DoppKind) {
        switch kind {
        case .appointment, .deadline, .changed, .cancelled: self = .plans
        case .question: self = .replies
        case .update: self = .news
        case .chatter: self = .chatter
        case .promotion: self = .ads
        case .spam: self = .spam
        }
    }

    var title: String {
        switch self {
        case .plans: L10n.render("일정")
        case .replies: L10n.render("답할 것")
        case .news: L10n.render("소식")
        case .chatter: L10n.render("잡담")
        case .ads: L10n.render("광고")
        case .spam: L10n.render("스팸")
        }
    }

    var folded: Bool { self == .chatter || self == .ads || self == .spam }

    nonisolated static let strength: [DoppKind] = [
        .appointment, .deadline, .changed, .cancelled, .question, .update, .chatter, .promotion, .spam,
    ]

    nonisolated static func stronger(_ a: DoppKind, _ b: DoppKind) -> Bool {
        (strength.firstIndex(of: a) ?? strength.count) < (strength.firstIndex(of: b) ?? strength.count)
    }

    nonisolated static func counts(_ list: [DoppSortedNotice], since: Date) -> [DoppGroup: Int] {
        var counts = [DoppGroup: Int]()
        for record in list where record.date >= since { counts[DoppGroup(record.kind), default: 0] += 1 }
        return counts
    }
}

@MainActor final class DoppDecider {
    nonisolated static let chatPackage = "dopp.chat"
    let reader: any DoppNoticeReader
    let store: any DoppReminderStore
    let calendar: Calendar
    let diagnostics: ProductDiagnostics
    var plan = DoppRingPlan()
    private(set) var failure: DoppNoticeFailure?

    init(
        reader: any DoppNoticeReader, store: any DoppReminderStore, calendar: Calendar = .current,
        diagnostics: ProductDiagnostics = .shared
    ) {
        self.reader = reader
        self.store = store
        self.calendar = calendar
        self.diagnostics = diagnostics
    }

    private func failed(_ code: DoppNoticeFailure, _ error: Error? = nil) {
        failure = diagnostics.recordDopp(code, error: error)
    }

    private func write<T>(_ operation: DoppNoticeFailure, _ action: () throws -> T) -> T? {
        do { return try action() } catch {
            failed(store.authorized ? operation : .access, error)
            return nil
        }
    }

    func handle(_ n: DoppIncoming, state: inout DoppAutoState, now: Date, restoring: Bool = false) async
        -> [DoppAutoEntry]
    {
        guard state.memory.appForNotice(n.package, n.profile, n.isCurrent)?.priority != .excluded,
            !state.read.contains(n.source)
        else { return [] }
        let screening = DoppScreening(n, memory: state.memory)
        let (speaker, rest) = screening.message
        let check: DoppScreening.Decision
        let readings: [(String, DoppReading)]
        do {
            (check, readings) = try await screening.read(using: reader, calendar: calendar, restoring: restoring)
        } catch {
            failed(error as? DoppNoticeFailure ?? .reading, error)
            return []
        }
        guard !Task.isCancelled else { return [] }
        state.read.append(n.source)
        if state.read.count > 1000 { state.read.removeFirst(state.read.count - 1000) }
        guard !n.isEmpty else { return [] }
        if !restoring && !state.sorted.contains(where: { $0.source == n.source }) { state.readCount += 1 }
        if readings.isEmpty {
            let kind: DoppKind
            var reason: DoppSpamReason?
            switch check {
            case .ad:
                kind = .promotion
                state.promotions += 1
            case .spam(let why):
                kind = .spam
                reason = why
            case .real: kind = n.automated ? .update : .chatter
            }
            record(n, kind: kind, entry: nil, state: &state, now: now, reason: reason, speaker: speaker)
            return []
        }
        var spoken = n
        spoken.body = rest
        let talk = DoppTalkContext(
            rest, speaker: speaker, sender: n.conversation ? n.sender : nil, memory: state.memory)
        let owner = state.memory.mine.joined(separator: ",")
        let writer = speaker ?? n.sender
        let personal = n.conversation && !talk.addressesReader
        if n.automated {
            record(spoken, kind: .update, entry: nil, state: &state, now: now, speaker: speaker)
            return []
        }
        if personal && talk.mine
            && readings.contains(where: { [.question, .appointment, .deadline].contains($0.1.kind) }),
            DoppWhen.clocks(rest).isEmpty
        {
            do {
                if try await reader.wanted(owner: owner, group: talk.group, writer: writer, body: rest) {
                    guard !Task.isCancelled else { return [] }
                    record(spoken, kind: .question, entry: nil, state: &state, now: now, talk: talk, calling: true)
                    return []
                }
            } catch { failed(.callQuestion, error) }
        }
        var made = [DoppAutoEntry]()
        var strongest: (kind: DoppKind, entry: UUID?, schedule: DoppAutoEntry?, person: String?)?
        for (text, reading) in readings {
            guard !Task.isCancelled else { return made }
            var kind = reading.kind
            var produced: DoppAutoEntry?
            var schedule: DoppAutoEntry?
            var person: String?
            if (!personal && kind == .question) || (n.alreadyScheduled && DoppGroup(kind) == .plans) {
                kind = .update
            } else if let draft = decide(reading, text: text, spoken, speaker: speaker, state: &state, now: now) {
                let undated = draft.outcome == .listed && draft.due == nil
                if draft.outcome == .added
                    && state.entries.contains(where: {
                        [.added, .moved].contains($0.outcome) && $0.package == draft.package
                            && $0.profile == draft.profile && $0.sender == draft.sender && $0.due == draft.due
                            && Self.sameMatter($0.title, draft.title)
                    })
                {
                    produced = nil
                } else if draft.outcome == .added
                    || (undated && n.conversation
                        && DoppWhen.writtenDays(text, base: n.date, calendar: calendar).isEmpty)
                    || (undated && DoppWhen.needsTime(text, base: n.date, calendar: calendar))
                {
                    let advice = await reminderAdvice(
                        app: n.app, sender: n.sender, writer: writer, text: text, memory: state.memory)
                    guard !Task.isCancelled else { return made }
                    if !advice.remind {
                        kind = .update
                        if let other = advice.other, personal && draft.hasTime {
                            schedule = draft
                            person = other
                        }
                    } else {
                        produced = undated ? draft : add(draft, body: n.body, now: now)
                    }
                } else if !n.conversation && undated && [.appointment, .deadline].contains(kind) {
                    kind = .update
                } else {
                    produced = draft
                }
            }
            if let entry = produced {
                state.entries.insert(entry, at: 0)
                made.append(entry)
                kind = entry.kind
            }
            if strongest.map({ DoppGroup.stronger(kind, $0.kind) }) ?? true {
                strongest = (kind, produced?.id, schedule, person)
            }
        }
        if let strongest {
            record(
                spoken, kind: strongest.kind, entry: strongest.entry ?? made.first?.id, state: &state, now: now,
                talk: talk, schedule: strongest.schedule, person: strongest.person)
        }
        if state.entries.count > 300 {
            let linked = Set(state.sorted.compactMap(\.entry))
            var past = 0
            state.entries.removeAll { entry in
                if entry.outcome == .question && linked.contains(entry.id) { return false }
                if entry.outcome == .added, !entry.undone, let due = entry.due,
                    future(.init(date: due, hasTime: entry.hasTime, guessed: entry.guessed), now)
                {
                    return false
                }
                if past >= 300, entry.outcome == .added, !entry.undone, let id = entry.reminder,
                    let time = store.time(id),
                    future(.init(date: time.due, hasTime: time.hasTime, guessed: false), now)
                {
                    return false
                }
                past += 1
                return past > 300
            }
        }
        return made
    }

    private func reminderAdvice(app: String, sender: String, writer: String, text: String, memory: DoppMemory) async
        -> (remind: Bool, other: String?)
    {
        let answer: DoppReminderAnswer
        do {
            answer = try await reader.reminder(
                owner: memory.mine.joined(separator: ","), app: app, writer: writer, body: text)
        } catch {
            failed(.reminderQuestion, error)
            return (true, nil)
        }
        if answer.isSomeoneElse(owner: memory.mine, sender: sender, writer: writer, text: text) {
            return (false, answer.person.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (answer.remind, nil)
    }

    func reviewUndatedPlans(_ state: inout DoppAutoState, now: Date) async {
        guard !state.undatedPlansReviewed else { return }
        let cutoff = DoppSortedNotice.cutoff(now)
        for i in state.sorted.indices {
            let row = state.sorted[i]
            guard row.date >= cutoff, row.conversation == true, DoppGroup(row.kind) == .plans,
                let id = row.entry, let e = state.entries.first(where: { $0.id == id }),
                e.outcome == .listed, !e.undone, e.due == nil, e.reminder == nil,
                state.memory.appForNotice(row.package, row.profile, row.isCurrent)?.enabled != false
            else { continue }
            let text = row.text ?? row.line
            guard DoppWhen.writtenDays(text, base: row.date, calendar: calendar).isEmpty else { continue }
            let advice = await reminderAdvice(
                app: row.app, sender: row.sender, writer: row.author, text: text, memory: state.memory)
            guard !Task.isCancelled else { return }
            if !advice.remind {
                state.sorted[i].kind = .update
                state.sorted[i].entry = nil
                state.entries.removeAll { $0.id == id }
            }
        }
        state.undatedPlansReviewed = true
    }

    private func record(
        _ n: DoppIncoming, kind: DoppKind, entry: UUID?, state: inout DoppAutoState, now: Date,
        reason: DoppSpamReason? = nil, speaker: String? = nil, talk: DoppTalkContext? = nil, calling: Bool = false,
        schedule: DoppAutoEntry? = nil, person: String? = nil
    ) {
        let line = DoppSortedNotice.line(n.body)
        var record = DoppSortedNotice(
            source: n.source, package: n.package, profile: n.profile, isCurrent: n.isCurrent, app: n.app,
            sender: n.sender,
            kind: kind, line: line, date: n.date, entry: entry, conversation: n.conversation)
        record.spamReason = reason
        if let speaker { record.keys = ["s:" + speaker] }
        if let talk {
            record.who = talk.speaker
            record.mine = n.conversation && talk.mine && !talk.addressesReader
            record.keys = talk.keys.sorted()
            record.text = line
            if let schedule {
                record.schedule = true
                record.person = person
                record.due = schedule.due
                record.hasTime = schedule.hasTime
            }
            if calling {
                record.calling = true
                Self.relate(&record, among: state.sorted, memory: state.memory)
            }
            if record.alerts(in: state.memory) {
                record.call = calling ? L10n.render("나를 찾는 메시지") : record.author
                record.callText = calling ? "\(record.author): \(line)" : line
            }
        }
        state.sorted = DoppSortedNotice.keep(
            [record] + state.sorted.filter { $0.source != n.source }, now: now, memory: state.memory)
        state.observeWriter(record)
        if record.schedule == true { relateCalls(&state) }
    }

    private func relateCalls(_ state: inout DoppAutoState) {
        let schedules = state.sorted.filter { $0.schedule == true }
        for i in state.sorted.indices where state.sorted[i].calling == true {
            Self.relate(&state.sorted[i], among: schedules, memory: state.memory)
        }
    }

    static func relate(_ call: inout DoppSortedNotice, among records: [DoppSortedNotice], memory: DoppMemory) {
        let found = records.filter { r in
            guard r.schedule == true, let person = r.person, r.package == call.package, r.profile == call.profile,
                r.sender == call.sender, abs(r.date.timeIntervalSince(call.date)) <= 30 * 60
            else { return false }
            if DoppNames.contains(person, in: call.text ?? call.line) || DoppNames.same(person, call.author) {
                return true
            }
            guard let known = memory.person(named: person) else { return false }
            return call.keys?.contains("p:" + known.id.uuidString) == true
        }
        let match = found.count == 1 ? found.first : nil
        call.related = match?.text ?? match?.line
        call.relatedDue = match?.due
        call.relatedHasTime = match?.hasTime
    }

    enum CorrectionResult: Sendable { case saved, undoFailed, readFailed }

    func correct(
        _ id: UUID, change: DoppCorrection.Change, original: DoppIncoming?, state: inout DoppAutoState,
        now: Date
    ) async -> CorrectionResult {
        guard let index = state.sorted.firstIndex(where: { $0.id == id }) else { return .readFailed }
        let row = state.sorted[index]
        switch change {
        case .spam, .ad:
            for entry in state.entries where entry.source == row.source && !entry.undone {
                switch entry.outcome {
                case .added:
                    if let reminder = entry.reminder {
                        switch store.status(reminder) {
                        case .open: break
                        case .missing, .completed: continue
                        case .unavailable:
                            failed(.access)
                            return .undoFailed
                        }
                    }
                case .question, .listed: break
                case .completed, .moved: continue
                }
                guard undo(entry.id, state: &state, now: now) else { return .undoFailed }
            }
            let spam = change == .spam
            state.sorted[index] = DoppSortedNotice(
                id: id, source: row.source, package: row.package, profile: row.profile,
                isCurrent: row.isCurrent, app: row.app, sender: row.sender, kind: spam ? .spam : .promotion,
                line: row.text ?? row.line,
                date: row.date, who: row.who, keys: row.speaker.map { ["s:" + $0] }, spamReason: spam ? .manual : nil,
                conversation: row.conversation)
            if row.schedule == true { relateCalls(&state) }
            state.observeWriter(state.sorted[index])
        case .notSpam, .notAd:
            if let saved = state.entries.first(where: {
                $0.source == row.source && (!$0.undone || $0.outcome == .completed || $0.outcome == .moved)
            }) {
                state.sorted[index].kind = saved.kind
                state.sorted[index].entry = saved.id
                state.sorted[index].spamReason = nil
            } else if let original, min(row.date, original.date) >= DoppSortedNotice.cutoff(now) {
                var next = state
                next.sorted.remove(at: index)
                next.read.removeAll { $0 == row.source }
                next.entries.removeAll { $0.source == row.source && $0.undone }
                _ = await handle(original, state: &next, now: now, restoring: true)
                guard next.sorted.first?.source == row.source else { return .readFailed }
                var restored = next.sorted.removeFirst()
                restored.id = id
                restored.call = nil
                restored.callText = nil
                next.sorted.insert(restored, at: min(index, next.sorted.count))
                state = next
            } else {
                state.sorted[index].kind = .update
                state.sorted[index].spamReason = nil
            }
        }
        state.memory.correct(row, change: change)
        return .saved
    }

    func meet(_ id: UUID, at: Date, entry: UUID? = nil, fromPhone: Bool = false, state: inout DoppAutoState, now: Date)
        -> DoppAutoEntry?
    {
        guard fromPhone || at > now, let i = state.sorted.firstIndex(where: { $0.id == id }),
            state.sorted[i].calling == true,
            state.memory.appForNotice(state.sorted[i].package, state.sorted[i].profile, state.sorted[i].isCurrent)?
                .priority != .excluded,
            let related = state.sorted[i].related,
            state.sorted[i].entry.flatMap({ e in state.entries.first { $0.id == e && !$0.undone } }) == nil
        else { return nil }
        let r = state.sorted[i]
        var draft = DoppAutoEntry(
            source: r.source, package: r.package, profile: r.profile, isCurrent: r.isCurrent, app: r.app,
            sender: r.sender, title: r.text ?? r.line,
            kind: .appointment, outcome: .added, date: now, speaker: r.speaker)
        if let entry { draft.id = entry }
        draft.due = at
        draft.hasTime = true
        draft.guessed = false
        draft.joined = related
        guard let made = add(draft, body: [related, r.text ?? r.line].joined(separator: "\n"), now: now),
            made.reminder != nil
        else { return nil }
        state.entries.insert(made, at: 0)
        state.sorted[i].entry = made.id
        state.sorted[i].seen = true
        return made
    }

    func decide(
        _ reading: DoppReading, text original: String, _ n: DoppIncoming, speaker: String? = nil,
        state: inout DoppAutoState, now: Date
    ) -> DoppAutoEntry? {
        var kind = reading.kind
        if kind == .deadline && DoppWhen.isOwnPromise(original) { kind = .update }
        let text = kind == .deadline ? DoppWhen.deadlineFocus(original) : original
        let title = Self.title(reading.title, sender: n.sender, body: original, kind: kind, speaker: speaker)
        func entry(_ outcome: DoppAutoEntry.Outcome, _ when: DoppWhen?) -> DoppAutoEntry {
            DoppAutoEntry(
                source: n.source, package: n.package, profile: n.profile, isCurrent: n.isCurrent, app: n.app,
                sender: n.sender, title: title, kind: kind,
                outcome: outcome, due: when?.date, hasTime: when?.hasTime ?? false, guessed: when?.guessed ?? false,
                date: now, speaker: speaker)
        }
        switch kind {
        case .update, .chatter, .promotion, .spam:
            return nil
        case .question:
            let when = DoppWhen.resolve(text, base: n.date, calendar: calendar).flatMap {
                future($0, now) || pastDay($0, n.date) ? $0 : nil
            }
            return entry(.question, when)
        case .cancelled:
            guard let i = match(reading.title, text: text, n, state, speaker: speaker),
                let id = state.entries[i].reminder,
                write(.complete, { try store.setCompleted(id, true) }) != nil
            else { return nil }
            var done = entry(.completed, nil)
            done.title = state.entries[i].title
            done.due = state.entries[i].due
            done.hasTime = state.entries[i].hasTime
            done.reminder = id
            done.target = state.entries[i].id
            return done
        case .changed:
            let target = match(reading.title, text: text, n, state, speaker: speaker)
            guard
                let when = DoppWhen.resolve(
                    text, base: n.date, calendar: calendar, changed: true,
                    keeping: target.flatMap { state.entries[$0].due })
            else { return entry(.listed, nil) }
            guard future(when, now) else { return entry(.listed, nil) }
            if let i = target, let id = state.entries[i].reminder {
                let old = state.entries[i]
                guard
                    write(
                        .move,
                        {
                            try store.move(id, due: when.date, hasTime: when.hasTime, alarm: alarm(old, when, now))
                        }) != nil
                else { return nil }
                state.entries[i].due = when.date
                state.entries[i].hasTime = when.hasTime
                state.entries[i].guessed = when.guessed
                var moved = entry(.moved, when)
                moved.title = old.title
                moved.reminder = id
                moved.target = old.id
                moved.previousDue = old.due
                moved.previousHasTime = old.hasTime
                return moved
            }
            guard when.hasTime else { return entry(.listed, when) }
            return entry(.added, when)
        case .appointment, .deadline:
            guard let when = DoppWhen.resolve(text, base: n.date, calendar: calendar), future(when, now) else {
                return entry(.listed, nil)
            }
            return entry(.added, when)
        }
    }

    func add(_ draft: DoppAutoEntry, body: String, now: Date) -> DoppAutoEntry? {
        guard let due = draft.due else { return nil }
        var made = draft
        let notes = [draft.app, draft.sender, String(DoppContext.scrub(body).prefix(200))].filter { !$0.isEmpty }
            .joined(separator: "\n")
        let when = DoppWhen(date: due, hasTime: draft.hasTime, guessed: draft.guessed)
        guard
            let id = write(
                .add,
                {
                    try store.add(
                        title: draft.title, notes: notes, due: due, hasTime: draft.hasTime,
                        alarm: alarm(draft, when, now))
                })
        else {
            made.outcome = .listed
            return made
        }
        made.reminder = id
        return made
    }

    func existing(_ draft: DoppAutoEntry, state: DoppAutoState, sameSender: Bool) -> DoppAutoEntry? {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let due = draft.due else { return nil }
        for var e in state.entries where e.outcome == .added && !e.undone {
            guard e.title.trimmingCharacters(in: .whitespacesAndNewlines) == title,
                !sameSender || (e.package == draft.package && e.profile == draft.profile && e.sender == draft.sender),
                let r = e.reminder, let time = store.time(r), time.hasTime == draft.hasTime,
                calendar.isDate(time.due, equalTo: due, toGranularity: draft.hasTime ? .minute : .day)
            else { continue }
            if e.due != time.due { e.guessed = false }
            e.due = time.due
            e.hasTime = time.hasTime
            return e
        }
        return nil
    }

    func undo(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), !state.entries[i].undone else { return false }
        let e = state.entries[i]
        switch e.outcome {
        case .added:
            if let r = e.reminder, store.status(r) != .missing {
                guard write(.remove, { try store.remove(r) }) != nil else { return false }
            }
        case .moved:
            guard let r = e.reminder, let due = e.previousDue else { return false }
            let hasTime = e.previousHasTime ?? true
            guard
                write(
                    .move,
                    {
                        try store.move(
                            r, due: due, hasTime: hasTime,
                            alarm: alarm(
                                state.entries.first { $0.id == e.target } ?? e,
                                DoppWhen(date: due, hasTime: hasTime, guessed: false), now))
                    }) != nil
            else { return false }
            if let t = state.entries.firstIndex(where: { $0.id == e.target }) {
                state.entries[t].due = due
                state.entries[t].hasTime = hasTime
            }
        case .completed:
            guard let r = e.reminder, write(.complete, { try store.setCompleted(r, false) }) != nil else {
                return false
            }
        case .listed, .question:
            break
        }
        state.entries[i].undone = true
        state.seeEntry(id)
        return true
    }

    func done(_ id: UUID, state: DoppAutoState) -> Bool {
        guard let e = state.entries.first(where: { $0.id == id }), e.outcome == .added, !e.undone, let r = e.reminder
        else { return false }
        let status = store.status(r)
        if status == .unavailable { failed(.access) }
        guard status == .open else { return status != .unavailable }
        return write(.complete) { try store.setCompleted(r, true) } != nil
    }

    func remind(_ id: UUID, fromPhone: Bool = false, state: inout DoppAutoState, now: Date) -> DoppChatResult? {
        guard let i = state.entries.firstIndex(where: { $0.id == id }),
            state.entries[i].canRemind(at: now, fromPhone: fromPhone),
            state.memory.appForNotice(state.entries[i].package, state.entries[i].profile, state.entries[i].isCurrent)?
                .priority != .excluded
        else { return nil }
        var draft = state.entries[i]
        draft.outcome = .added
        if let there = existing(draft, state: state, sameSender: true) {
            state.entries[i].undone = true
            state.entries[i].target = there.id
            return .existing(there)
        }
        guard let made = add(draft, body: draft.title, now: now), made.reminder != nil else {
            return .notSaved
        }
        state.entries[i] = made
        state.seeEntry(id)
        return .added(made)
    }

    func turnHalf(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), let r = state.entries[i].reminder,
            let turned = Self.otherHalf(state.entries[i], now: now, calendar: calendar)
        else { return false }
        guard
            write(
                .move,
                {
                    try store.move(
                        r, due: turned, hasTime: true,
                        alarm: alarm(state.entries[i], DoppWhen(date: turned, hasTime: true, guessed: false), now))
                }) != nil
        else { return false }
        state.entries[i].due = turned
        state.entries[i].guessed = false
        return true
    }

    func chat(_ request: DoppChatRequest, state: inout DoppAutoState, now: Date) -> DoppChatResult {
        let draft = DoppAutoEntry(
            source: "chat." + UUID().uuidString, package: Self.chatPackage, app: "Dopp", sender: "",
            title: request.title, kind: .deadline, outcome: .added, due: request.when.date,
            hasTime: request.when.hasTime,
            guessed: request.when.guessed, date: now)
        if let there = existing(draft, state: state, sameSender: false) { return .existing(there) }
        guard let made = add(draft, body: request.text, now: now), made.reminder != nil else {
            return .notSaved
        }
        state.entries.insert(made, at: 0)
        return .added(made)
    }

    nonisolated static func otherHalf(_ e: DoppAutoEntry, now: Date, calendar: Calendar = .current) -> Date? {
        guard e.guessed, e.hasTime, e.outcome == .added, !e.undone, let due = e.due else { return nil }
        let turned = calendar.date(
            bySettingHour: (calendar.component(.hour, from: due) + 12) % 24,
            minute: calendar.component(.minute, from: due), second: 0, of: due)
        return turned.flatMap { $0 > now ? $0 : nil }
    }

    nonisolated static func matterWords(_ title: String) -> Set<String> {
        let ignored: Set<String> = [
            "제출", "올리기", "보내기", "시간", "일정", "예약", "변경", "납부", "약속", "요청", "안내", "확인", "이수",
            "with", "the", "for", "to", "at", "in", "on", "an", "a", "and", "of", "by",
        ]
        var words = Set<String>()
        for raw in title.split(whereSeparator: \.isWhitespace) {
            var word = String(raw).trimmingCharacters(in: .punctuationCharacters).lowercased()
            if word.count > 1, let last = word.last, "을를이가은는과와의에".contains(last) { word.removeLast() }
            if !word.isEmpty && !ignored.contains(word) { words.insert(word) }
        }
        return words
    }

    nonisolated static func sameMatter(_ a: String, _ b: String) -> Bool {
        let left = matterWords(a)
        let right = matterWords(b)
        if left.isEmpty || right.isEmpty {
            return a.trimmingCharacters(in: .whitespaces) == b.trimmingCharacters(in: .whitespaces)
        }
        return !left.isDisjoint(with: right)
    }

    nonisolated static func title(
        _ proposed: String, sender: String, body: String, kind: DoppKind? = nil,
        speaker: String? = nil
    ) -> String {
        let clean = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = clean.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?~"))
        let sentence = bare.last.map { "요다자고까줘".contains($0) } == true
        let onlySender =
            !sender.isEmpty && (plain(bare) == plain(sender) || speaker.map { plain(bare) == plain($0) } == true)
        if !sender.isEmpty, sentence || onlySender || bare.isEmpty {
            switch kind {
            case .appointment, .changed: return String(L10n.render("\(sender) 약속").prefix(40))
            case .deadline: return String(L10n.render("\(sender) 요청").prefix(40))
            default: break
            }
        }
        if !clean.isEmpty && clean.count <= 40 { return clean }
        let flat = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let joined = sender.isEmpty ? flat : sender + ": " + flat
        return String(joined.prefix(40))
    }

    func pastDay(_ when: DoppWhen, _ base: Date) -> Bool {
        calendar.startOfDay(for: when.date) < calendar.startOfDay(for: base)
    }

    func future(_ when: DoppWhen, _ now: Date) -> Bool {
        when.hasTime ? when.date > now : calendar.startOfDay(for: when.date) >= calendar.startOfDay(for: now)
    }

    func alarm(_ e: DoppAutoEntry, _ when: DoppWhen, _ now: Date) -> Date {
        DoppRings.times(e, due: when.date, hasTime: when.hasTime, plan: plan, calendar: calendar).first {
            $0.at >= now
        }?.at ?? when.date
    }

    func rering(_ e: DoppAutoEntry, now: Date, from old: (plan: DoppRingPlan, calendar: Calendar)? = nil) -> Bool {
        guard e.outcome == .added, !e.undone, let r = e.reminder,
            store.owns(r), let time = store.time(r)
        else { return false }
        if let old, !changes(e, time, from: old) { return false }
        let next = alarm(e, DoppWhen(date: time.due, hasTime: time.hasTime, guessed: false), now)
        if let current = time.alarm, abs(current.timeIntervalSince(next)) < 1 { return true }
        return write(.move) { try store.move(r, due: time.due, hasTime: time.hasTime, alarm: next) } != nil
    }

    private func changes(
        _ e: DoppAutoEntry, _ time: DoppReminderTime, from old: (plan: DoppRingPlan, calendar: Calendar)
    ) -> Bool {
        func rings(_ due: Date, _ plan: DoppRingPlan, _ calendar: Calendar) -> [Date] {
            DoppRings.times(e, due: due, hasTime: time.hasTime, plan: plan, calendar: calendar).map(\.at)
        }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time.due)
        let before =
            rings(time.due, old.plan, old.calendar)
            + (old.calendar.date(from: parts).map { rings($0, old.plan, old.calendar) } ?? [])
        guard let alarm = time.alarm, before.contains(where: { abs($0.timeIntervalSince(alarm)) < 60 }) else {
            return false
        }
        return old.calendar.timeZone != calendar.timeZone
            || rings(time.due, plan, calendar) != rings(time.due, old.plan, calendar)
    }

    func remindAt(_ id: UUID, at: Date, fromPhone: Bool = false, state: inout DoppAutoState, now: Date)
        -> DoppAutoEntry?
    {
        guard fromPhone || at > now, let i = state.entries.firstIndex(where: { $0.id == id }),
            state.entries[i].takesTime,
            state.memory.appForNotice(state.entries[i].package, state.entries[i].profile, state.entries[i].isCurrent)?
                .priority != .excluded
        else { return nil }
        var draft = state.entries[i]
        draft.outcome = .added
        draft.due = at
        draft.hasTime = true
        draft.guessed = false
        draft.exact = true
        guard let made = add(draft, body: draft.title, now: now), made.reminder != nil else { return nil }
        state.entries[i] = made
        state.seeEntry(id)
        return made
    }

    nonisolated static func plain(_ title: String) -> String {
        var value = title.lowercased()
        for word in ["시간", "일정", "예약", "변경", "취소", "연기"] { value = value.replacingOccurrences(of: word, with: "") }
        return String(value.filter { $0.isLetter || $0.isNumber })
    }

    func score(_ e: DoppAutoEntry, proposed: String, text: String, days: [Date], clocks: [DoppWhen.Clock]) -> Int {
        var points = 0
        let mine = Self.plain(e.title)
        if !mine.isEmpty && mine == Self.plain(proposed) { points += 4 }
        let words = e.title.split(whereSeparator: \.isWhitespace).map(String.init)
        if !words.isEmpty && words.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) { points += 2 }
        if clocks.count >= 2, e.hasTime, let due = e.due, clocks[0].matches(due, calendar: calendar) { points += 2 }
        if let due = e.due, days.contains(where: { calendar.isDate($0, inSameDayAs: due) }) { points += 1 }
        return points
    }

    func match(_ proposed: String, text: String, _ n: DoppIncoming, _ state: DoppAutoState, speaker: String?) -> Int? {
        let open = state.entries.indices.filter { i in
            let e = state.entries[i]
            guard e.outcome == .added, !e.undone, e.package == n.package, e.profile == n.profile, e.sender == n.sender,
                let r = e.reminder
            else { return false }
            return store.status(r) == .open && store.owns(r)
        }
        guard !open.isEmpty else { return nil }
        let replaced = DoppWhen.replacedDays(text, base: n.date, calendar: calendar)
        let days = replaced.isEmpty ? DoppWhen.writtenDays(text, base: n.date, calendar: calendar) : replaced
        let clocks = DoppWhen.clocks(text)
        let scored = open.map {
            ($0, score(state.entries[$0], proposed: proposed, text: text, days: days, clocks: clocks))
        }
        let best = scored.map(\.1).max() ?? 0
        let top = scored.filter { $0.1 == best }
        if best >= 2 && top.count == 1 { return top[0].0 }
        if speaker == nil, open.count == 1, let only = open.first,
            days.isEmpty
                || days.contains(where: { day in
                    state.entries[only].due.map { calendar.isDate($0, inSameDayAs: day) } == true
                })
        {
            return only
        }
        return nil
    }
}

struct DoppChatRequest: Equatable, Sendable {
    var text: String
    var title: String
    var when: DoppWhen

    static let addition = #"(?:넣어|추가해|등록해|만들어|설정해)\s*줘(?:요)?(?=[\s.!?~]*$)"#
    private static let asks = ["알려줘", "알려 줘", "미리 알림", "리마인드", "리마인더", "까먹지", "remind"]
    private static let noise = [
        DoppWhen.relativePattern, addition,
        #"(?:미리\s*알림|리마인더|리마인드)(?:\s*(?:으로|로|에|을|를|좀|해\s*줘|해줘|해|넣어\s*줘|넣어줘|설정해\s*줘|설정))*"#,
        #"(?:잊지|까먹지)\s*(?:않게|말게|말라고|안\s*하게)"#,
        #"(?:좀\s*)?알려\s*줘(?:요)?"#,
        #"\bremind\s+me(?:\s+to)?\b|\bplease\b"#,
    ]

    static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> DoppChatRequest? {
        let lower = text.lowercased()
        guard asks.contains(where: { lower.contains($0) }),
            let when = DoppWhen.resolve(text, base: now, calendar: calendar, allowRelative: true),
            when.hasTime ? when.date > now : calendar.startOfDay(for: when.date) >= calendar.startOfDay(for: now)
        else { return nil }
        var rest = DoppWhen.withoutSchedule(text, base: now, calendar: calendar)
        for pattern in noise {
            rest = rest.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        rest = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?~"))
        rest = rest.replacingOccurrences(of: #"\s*있다고$"#, with: "", options: .regularExpression)
        rest = rest.replacingOccurrences(of: #"(?:으)?라고$"#, with: "기", options: .regularExpression)
        rest = rest.replacingOccurrences(of: #"다고$"#, with: "다", options: .regularExpression)
        let title = rest.isEmpty ? L10n.render("미리 알림") : String(rest.prefix(40))
        return DoppChatRequest(text: text, title: title, when: when)
    }
}

enum DoppAutoWords {
    private static func formatter(_ format: (String, String), calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        let korean = L10n.language == .korean
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: korean ? "ko_KR" : "en_US")
        f.dateFormat = korean ? format.0 : format.1
        return f
    }

    static func when(_ date: Date, hasTime: Bool, calendar: Calendar = .current, device: Locale = .current) -> String {
        let day = formatter(("M월 d일 (E)", "EEE, MMM d"), calendar: calendar).string(from: date)
        return hasTime
            ? day + (L10n.language == .korean ? " " : ", ") + time(date, calendar: calendar, device: device) : day
    }

    private static func wholeDay(_ device: Locale) -> Bool {
        [.zeroToTwentyThree, .oneToTwentyFour].contains(device.hourCycle)
    }

    static func time(_ date: Date, calendar: Calendar = .current, device: Locale = .current) -> String {
        formatter(wholeDay(device) ? ("HH:mm", "HH:mm") : ("a h:mm", "h:mm a"), calendar: calendar).string(from: date)
    }

    static func guess(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.component(.minute, from: date) == 0, !wholeDay(.current) {
            return L10n.render("\(formatter(("a h시", "h a"), calendar: calendar).string(from: date))로 봤어요.")
        }
        return L10n.render("\(time(date, calendar: calendar))으로 봤어요.")
    }

    static func banner(_ e: DoppAutoEntry, calendar: Calendar = .current) -> String? {
        guard let due = e.due else { return nil }
        let stamp = when(due, hasTime: e.hasTime, calendar: calendar)
        switch e.outcome {
        case .added:
            let line = L10n.render("\(stamp), 미리 알림에 추가했어요")
            return e.guessed ? line + "\n" + guess(due, calendar: calendar) : line
        case .moved: return L10n.render("\(stamp), 미리 알림 시각을 바꿨어요")
        case .completed: return L10n.render("미리 알림을 완료로 표시했어요")
        case .listed, .question: return nil
        }
    }

    @MainActor static func digest(
        _ state: DoppAutoState, now: Date, open: (DoppAutoEntry) -> Bool, waiting: (DoppAutoEntry) -> Bool,
        calendar: Calendar = .current
    ) -> String? {
        let today = state.entries.filter { e in
            e.outcome == .added && !e.undone && e.due.map { calendar.isDate($0, inSameDayAs: now) } == true && open(e)
        }.sorted { ($0.due ?? now) < ($1.due ?? now) }
        let people = state.entries.filter {
            state.memory.appForNotice($0.package, $0.profile, $0.isCurrent)?.priority != .excluded
                && $0.outcome == .question && !$0.undone && waiting($0)
        }
        var lines = today.map { e in e.hasTime ? time(e.due ?? now, calendar: calendar) + " " + e.title : e.title }
        if !people.isEmpty {
            var names = [String]()
            for e in people where !names.contains(e.sender) { names.append(e.sender) }
            lines.append(L10n.render("답을 기다리는 대화: \(names.prefix(4).joined(separator: ", "))"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func summary(_ readings: [(DoppNotice, DoppReading)], calendar: Calendar = .current) -> String {
        var plans = [String]()
        var questions = [String]()
        var news = [String]()
        for (item, reading) in readings {
            let name = DoppDecider.title(reading.title, sender: item.title, body: item.body)
            switch reading.kind {
            case .appointment, .deadline, .changed, .cancelled:
                let when = DoppWhen.resolve(
                    reading.kind == .deadline ? DoppWhen.deadlineFocus(item.body) : item.body, base: item.date,
                    calendar: calendar, changed: reading.kind == .changed)
                let mark =
                    reading.kind == .changed ? L10n.render("바뀜") : reading.kind == .cancelled ? L10n.render("취소") : nil
                plans.append(
                    "- "
                        + ([name, when.map { Self.when($0.date, hasTime: $0.hasTime, calendar: calendar) }, mark]
                            .compactMap { $0 }.joined(separator: ", ")))
            case .question:
                questions.append("- " + (item.title.isEmpty ? item.app : item.title) + ": " + name)
            case .update, .chatter:
                news.append("- " + item.app + ": " + name)
            case .promotion, .spam:
                break
            }
        }
        var blocks = [String]()
        if !plans.isEmpty { blocks.append(L10n.render("약속과 마감") + "\n" + plans.joined(separator: "\n")) }
        if !questions.isEmpty { blocks.append(L10n.render("답을 기다리는 대화") + "\n" + questions.joined(separator: "\n")) }
        if !news.isEmpty { blocks.append(L10n.render("소식") + "\n" + news.joined(separator: "\n")) }
        return blocks.joined(separator: "\n\n")
    }
}
