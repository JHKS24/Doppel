import AndroidRelayCore
import Foundation

enum DoppKind: String, Codable, CaseIterable, Sendable {
    case appointment, deadline, changed, cancelled, question, update, promotion, chatter
}

struct DoppReading: Equatable, Sendable {
    var kind: DoppKind
    var title: String
}

protocol DoppNoticeReader: Sendable {
    func read(app: String, sender: String, body: String, part: String?) async throws -> DoppReading
}

enum DoppReminderStatus: Equatable, Sendable { case open, completed, missing }

@MainActor protocol DoppReminderStore: AnyObject {
    func requestAccess() async -> Bool
    func add(title: String, notes: String, due: Date, hasTime: Bool, alarm: Date) throws -> String
    func status(_ id: String) -> DoppReminderStatus
    func alarm(_ id: String) -> Date?
    func move(_ id: String, due: Date, hasTime: Bool, alarm: Date) throws
    func setCompleted(_ id: String, _ done: Bool) throws
    func remove(_ id: String) throws
}

struct DoppIncoming: Equatable, Sendable {
    var source: String
    var package: String
    var app: String
    var sender: String
    var body: String
    var date: Date
    var conversation = true

    init(
        source: String, package: String, app: String, sender: String, body: String, date: Date,
        conversation: Bool = true
    ) {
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
            conversation: n.replyAction != nil)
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
    enum Outcome: String, Codable, Sendable { case added, moved, completed, listed, question }
    var id = UUID()
    var source: String
    var package: String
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
}

enum DoppChatResult: Equatable, Sendable {
    case added(DoppAutoEntry), existing(DoppAutoEntry), noAccess, noPhone, notSaved
}

struct DoppAutoState: Codable, Equatable, Sendable {
    var entries: [DoppAutoEntry] = []
    var read: [String] = []
    var readCount = 0
    var promotions = 0
    var digestDay: String?
    var sorted: [DoppSortedNotice] = []
    var memory = DoppMemory()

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
        memory = try c.decodeIfPresent(DoppMemory.self, forKey: .memory) ?? DoppMemory()
    }
}

struct DoppSortedNotice: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var source: String
    var package: String
    var app: String
    var sender: String
    var kind: DoppKind
    var line: String
    var date: Date
    var entry: UUID?
    var who: String?
    var mine: Bool?
    var important: Bool?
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
    var vip: Bool?
    var seen: Bool?

    var canMeet: Bool { calling == true && related != nil && relatedDue != nil }

    var findsMe: Bool { important == true && [.plans, .replies].contains(DoppGroup(kind)) }

    nonisolated static let limit = 300
    nonisolated static let days = 7
    nonisolated static let lineLength = 80

    nonisolated static func line(_ title: String, body: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.isEmpty ? body : trimmed
        let flat = raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(DoppContext.scrub(flat).prefix(lineLength))
    }

    nonisolated static func keep(_ list: [DoppSortedNotice], now: Date) -> [DoppSortedNotice] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return Array(list.filter { $0.date >= cutoff }.prefix(limit))
    }
}

enum DoppGroup: String, CaseIterable, Codable, Sendable {
    case plans, replies, news, chatter, ads

    init(_ kind: DoppKind) {
        switch kind {
        case .appointment, .deadline, .changed, .cancelled: self = .plans
        case .question: self = .replies
        case .update: self = .news
        case .chatter: self = .chatter
        case .promotion: self = .ads
        }
    }

    var title: String {
        switch self {
        case .plans: L10n.render("일정")
        case .replies: L10n.render("답할 것")
        case .news: L10n.render("소식")
        case .chatter: L10n.render("잡담")
        case .ads: L10n.render("광고")
        }
    }

    var folded: Bool { self == .chatter || self == .ads }

    nonisolated static let strength: [DoppKind] = [
        .appointment, .deadline, .changed, .cancelled, .question, .update, .chatter, .promotion,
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

@MainActor struct DoppDecider {
    nonisolated static let chatPackage = "dopp.chat"
    let reader: any DoppNoticeReader
    let store: any DoppReminderStore
    var calendar = Calendar.current

    func handle(_ n: DoppIncoming, state: inout DoppAutoState, now: Date) async -> [DoppAutoEntry] {
        guard !state.read.contains(n.source) else { return [] }
        state.read.append(n.source)
        if state.read.count > 1000 { state.read.removeFirst(state.read.count - 1000) }
        guard !n.isEmpty else { return [] }
        state.readCount += 1
        if DoppWhen.isPromotion(title: n.sender, body: n.body) || DoppWhen.addressesAssistant(n.body) {
            state.promotions += 1
            let kind: DoppKind = DoppWhen.isPromotion(title: n.sender, body: n.body) ? .promotion : .chatter
            record(n, kind: kind, title: "", entry: nil, state: &state, now: now)
            return []
        }
        let (speaker, rest) = DoppWhen.dropSpeaker(n.body)
        var spoken = n
        spoken.body = rest
        let talk = DoppTalkContext(rest, speaker: speaker, memory: state.memory)
        state.memory.saw(speaker ?? n.sender, room: n.sender, at: n.date)
        let dated = DoppWhen.datedParts(rest, base: n.date, calendar: calendar)
        let pieces: [String?] = dated.isEmpty ? [nil] : dated
        var made = [DoppAutoEntry]()
        var promoted = false
        var strongest: (kind: DoppKind, title: String, entry: UUID?, when: DoppWhen?, call: Bool, free: Bool)?
        for piece in pieces {
            let text = piece ?? rest
            var reading =
                (try? await reader.read(app: n.app, sender: n.sender, body: rest, part: piece))
                ?? DoppReading(kind: .chatter, title: "")
            var kind = reading.kind
            var produced: UUID?
            var held: DoppWhen?
            let call = reading.kind != .promotion && DoppTalk.isCall(text)
            let free = reading.kind != .promotion && !call && DoppTalk.isFree(text) && !state.memory.namesOwner(text)
            let timed = DoppWhen.resolve(text, base: n.date, calendar: calendar).flatMap {
                pastDay($0, n.date) ? nil : $0
            }
            if reading.kind == .promotion {
                promoted = true
            } else if free {
                kind = .update
                held = timed
            } else if call && talk.mine && timed == nil {
                kind = .appointment
            } else if !n.conversation && [.appointment, .deadline].contains(reading.kind) && timed == nil
                && DoppWhen.datedParts(text, base: n.date, calendar: calendar).isEmpty
            {
                kind = .update
            } else {
                if call && talk.mine { reading.kind = .appointment }
                if let entry = decide(
                    reading, text: text, spoken, speaker: speaker, notes: n.body, state: &state, now: now)
                {
                    state.entries.insert(entry, at: 0)
                    made.append(entry)
                    kind = entry.kind
                    produced = entry.id
                } else if call && talk.mine {
                    kind = .appointment
                }
            }
            if strongest.map({ DoppGroup.stronger(kind, $0.kind) }) ?? true {
                strongest = (kind, reading.title, produced, held, call, free)
            }
        }
        if let strongest {
            record(
                spoken, kind: strongest.kind, title: strongest.title, entry: strongest.entry ?? made.first?.id,
                state: &state, now: now,
                talk: talk, when: strongest.when, call: strongest.call, free: strongest.free)
        }
        if promoted { state.promotions += 1 }
        if state.entries.count > 300 { state.entries.removeLast(state.entries.count - 300) }
        return made
    }

    func record(
        _ n: DoppIncoming, kind: DoppKind, title: String, entry: UUID?, state: inout DoppAutoState, now: Date,
        talk: DoppTalkContext? = nil, when: DoppWhen? = nil, call: Bool = false, free: Bool = false
    ) {
        var record = DoppSortedNotice(
            source: n.source, package: n.package, app: n.app, sender: n.sender, kind: kind,
            line: DoppSortedNotice.line(title, body: n.body), date: n.date, entry: entry)
        if let talk {
            let person = talk.callee ?? talk.speaker
            record.who = talk.speaker.map { state.memory.who($0) }
            record.mine = talk.mine
            record.important = talk.important
            record.keys = talk.keys.sorted()
            record.text = DoppSortedNotice.line("", body: n.body)
            record.person = person
            if talk.importantPerson { record.vip = true }
            if free {
                let name = person ?? n.sender
                record.schedule = true
                record.line = L10n.render("\(name) 일정")
                record.due = when?.date
                record.hasTime = when?.hasTime
            }
            if call {
                record.calling = true
                if let callee = talk.callee { record.line = L10n.render("\(callee) 호출") }
                Self.relate(&record, among: state.sorted)
            }
            if kind != .chatter && kind != .promotion && ((talk.mine && talk.group) || talk.importantPerson)
                && record.findsMe
            {
                let name = call ? (talk.callee ?? talk.speaker ?? n.sender) : (talk.speaker ?? n.sender)
                record.call = call ? DoppTalk.wantsToSee(name) : DoppTalk.looksFor(name)
                record.callText = record.related ?? record.text
            }
        }
        if let id = entry, let made = state.entries.first(where: { $0.id == id }), !made.title.isEmpty {
            record.line = made.title
        }
        state.sorted = DoppSortedNotice.keep([record] + state.sorted.filter { $0.source != n.source }, now: now)
        if record.schedule == true {
            for i in state.sorted.indices where state.sorted[i].calling == true && state.sorted[i].related == nil {
                Self.relate(&state.sorted[i], among: state.sorted)
                if state.sorted[i].call != nil, let related = state.sorted[i].related {
                    state.sorted[i].callText = related
                }
            }
        }
    }

    nonisolated static func relate(_ call: inout DoppSortedNotice, among records: [DoppSortedNotice]) {
        let keys = Set(call.keys ?? [])
        let found = records.filter { r in
            r.schedule == true && r.package == call.package && r.sender == call.sender
                && abs(r.date.timeIntervalSince(call.date)) <= DoppTalk.window && !keys.isDisjoint(with: r.keys ?? [])
        }
        guard found.count == 1, let r = found.first else { return }
        call.related = DoppTalk.schedule(r.person ?? r.sender, text: r.text ?? r.line)
        call.relatedDue = r.due
        call.relatedHasTime = r.hasTime
    }

    func meet(_ id: UUID, at: Date, state: inout DoppAutoState, now: Date) -> DoppAutoEntry? {
        guard at > now, let i = state.sorted.firstIndex(where: { $0.id == id }), state.sorted[i].calling == true,
            let related = state.sorted[i].related,
            state.sorted[i].entry.flatMap({ e in state.entries.first { $0.id == e && !$0.undone } }) == nil
        else { return nil }
        let r = state.sorted[i]
        let name = r.person ?? r.sender
        var draft = DoppAutoEntry(
            source: r.source, package: r.package, app: r.app, sender: r.sender, title: L10n.render("\(name) 만나기"),
            kind: .appointment, outcome: .added, date: now)
        draft.due = at
        draft.hasTime = true
        draft.guessed = false
        draft.joined = related
        guard
            let made = add(
                draft, body: [related, r.text ?? r.line].joined(separator: "\n"), state: state, now: now, asked: true),
            made.reminder != nil
        else { return nil }
        state.entries.insert(made, at: 0)
        state.sorted[i].entry = made.id
        state.sorted[i].seen = true
        return made
    }

    func decide(
        _ reading: DoppReading, text original: String, _ n: DoppIncoming, speaker: String? = nil, notes: String? = nil,
        state: inout DoppAutoState, now: Date
    ) -> DoppAutoEntry? {
        var kind = reading.kind
        if kind == .deadline && DoppWhen.isOwnPromise(original) { kind = .update }
        let text = kind == .deadline ? DoppWhen.deadlineFocus(original) : original
        let title = Self.title(reading.title, sender: n.sender, body: original, kind: kind, speaker: speaker)
        func entry(_ outcome: DoppAutoEntry.Outcome, _ when: DoppWhen?) -> DoppAutoEntry {
            DoppAutoEntry(
                source: n.source, package: n.package, app: n.app, sender: n.sender, title: title, kind: kind,
                outcome: outcome, due: when?.date, hasTime: when?.hasTime ?? false, guessed: when?.guessed ?? false,
                date: now)
        }
        switch kind {
        case .update, .chatter, .promotion:
            return nil
        case .question:
            let when = DoppWhen.resolve(text, base: n.date, calendar: calendar).flatMap {
                future($0, now) || pastDay($0, n.date) ? $0 : nil
            }
            return entry(.question, when)
        case .cancelled:
            guard let i = match(reading.title, text: text, n, state), let id = state.entries[i].reminder,
                (try? store.setCompleted(id, true)) != nil
            else { return nil }
            var done = entry(.completed, nil)
            done.title = state.entries[i].title
            done.due = state.entries[i].due
            done.hasTime = state.entries[i].hasTime
            done.reminder = id
            done.target = state.entries[i].id
            return done
        case .changed:
            guard let written = DoppWhen.resolve(text, base: n.date, calendar: calendar, changed: true) else {
                return entry(.listed, nil)
            }
            if let i = match(reading.title, text: text, n, state), let id = state.entries[i].reminder {
                let old = state.entries[i]
                var when = written
                if when.hasTime, DoppWhen.writtenDays(text, base: n.date, calendar: calendar).isEmpty,
                    let due = old.due,
                    let kept = calendar.date(
                        bySettingHour: calendar.component(.hour, from: when.date),
                        minute: calendar.component(.minute, from: when.date), second: 0, of: due)
                {
                    when.date = kept
                }
                guard future(when, now) else { return entry(.listed, nil) }
                guard
                    (try? store.move(
                        id, due: when.date, hasTime: when.hasTime,
                        alarm: alarm(when, now, exact: old.package == Self.chatPackage))) != nil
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
            guard future(written, now) else { return entry(.listed, nil) }
            guard written.hasTime else { return entry(.listed, written) }
            return add(entry(.added, written), body: notes ?? original, state: state, now: now)
        case .appointment, .deadline:
            guard let when = DoppWhen.resolve(text, base: n.date, calendar: calendar), future(when, now) else {
                return entry(.listed, nil)
            }
            return add(entry(.added, when), body: notes ?? original, state: state, now: now)
        }
    }

    func add(_ draft: DoppAutoEntry, body: String, state: DoppAutoState, now: Date, asked: Bool = false)
        -> DoppAutoEntry?
    {
        guard let due = draft.due else { return nil }
        if !asked,
            state.entries.contains(where: {
                [.added, .moved].contains($0.outcome) && $0.package == draft.package && $0.sender == draft.sender
                    && $0.due == due && Self.sameMatter($0.title, draft.title)
            })
        {
            return nil
        }
        var made = draft
        let notes = [draft.app, draft.sender, String(DoppContext.scrub(body).prefix(200))].filter { !$0.isEmpty }
            .joined(separator: "\n")
        let when = DoppWhen(date: due, hasTime: draft.hasTime, guessed: draft.guessed)
        guard
            let id = try? store.add(
                title: draft.title, notes: notes, due: due, hasTime: draft.hasTime,
                alarm: alarm(when, now, exact: draft.package == Self.chatPackage))
        else {
            made.outcome = .listed
            return made
        }
        made.reminder = id
        return made
    }

    func existing(_ draft: DoppAutoEntry, state: DoppAutoState, sameSender: Bool) -> DoppAutoEntry? {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.entries.first { e in
            guard e.outcome == .added, !e.undone, e.due == draft.due,
                e.title.trimmingCharacters(in: .whitespacesAndNewlines) == title,
                !sameSender || (e.package == draft.package && e.sender == draft.sender), let r = e.reminder
            else { return false }
            return store.status(r) == .open
        }
    }

    func undo(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), !state.entries[i].undone else { return false }
        let e = state.entries[i]
        do {
            switch e.outcome {
            case .added:
                if let r = e.reminder, store.status(r) != .missing { try store.remove(r) }
            case .moved:
                guard let r = e.reminder, let due = e.previousDue else { return false }
                let hasTime = e.previousHasTime ?? true
                try store.move(
                    r, due: due, hasTime: hasTime,
                    alarm: alarm(
                        DoppWhen(date: due, hasTime: hasTime, guessed: false), now,
                        exact: e.package == Self.chatPackage))
                if let t = state.entries.firstIndex(where: { $0.id == e.target }) {
                    state.entries[t].due = due
                    state.entries[t].hasTime = hasTime
                }
            case .completed:
                guard let r = e.reminder else { return false }
                try store.setCompleted(r, false)
            case .listed, .question:
                break
            }
        } catch { return false }
        state.entries[i].undone = true
        state.seeEntry(id)
        return true
    }

    func done(_ id: UUID, state: DoppAutoState) -> Bool {
        guard let e = state.entries.first(where: { $0.id == id }), e.outcome == .added, !e.undone, let r = e.reminder,
            store.status(r) == .open
        else { return false }
        return (try? store.setCompleted(r, true)) != nil
    }

    func remind(_ id: UUID, state: inout DoppAutoState, now: Date) -> DoppChatResult? {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), state.entries[i].outcome == .question,
            !state.entries[i].undone, let due = state.entries[i].due, due > now
        else { return nil }
        var draft = state.entries[i]
        draft.outcome = .added
        if let there = existing(draft, state: state, sameSender: true) {
            state.entries[i].undone = true
            state.entries[i].target = there.id
            return .existing(there)
        }
        guard let made = add(draft, body: draft.title, state: state, now: now, asked: true), made.reminder != nil else {
            return .notSaved
        }
        state.entries[i] = made
        return .added(made)
    }

    func toMorning(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }),
            Self.canMoveToMorning(state.entries[i], calendar: calendar),
            let r = state.entries[i].reminder, let due = state.entries[i].due
        else { return false }
        let morning = due.addingTimeInterval(-12 * 3600)
        guard morning > now,
            (try? store.move(
                r, due: morning, hasTime: true,
                alarm: alarm(
                    DoppWhen(date: morning, hasTime: true, guessed: false), now,
                    exact: state.entries[i].package == Self.chatPackage))) != nil
        else { return false }
        state.entries[i].due = morning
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
        guard let made = add(draft, body: request.text, state: state, now: now, asked: true), made.reminder != nil
        else {
            return .notSaved
        }
        state.entries.insert(made, at: 0)
        return .added(made)
    }

    nonisolated static func canMoveToMorning(_ e: DoppAutoEntry, calendar: Calendar = .current) -> Bool {
        guard e.guessed, e.hasTime, e.outcome == .added, !e.undone, let due = e.due else { return false }
        return calendar.component(.hour, from: due) >= 13
    }

    nonisolated static func matterWords(_ title: String) -> Set<String> {
        let ignored: Set<String> = ["제출", "올리기", "보내기", "시간", "일정", "예약", "변경", "납부", "약속", "요청", "안내", "확인", "이수"]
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

    func alarm(_ when: DoppWhen, _ now: Date, exact: Bool = false) -> Date {
        guard when.hasTime, !exact else { return when.date }
        return when.date.timeIntervalSince(now) >= 3600 ? when.date.addingTimeInterval(-3600) : when.date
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

    func match(_ proposed: String, text: String, _ n: DoppIncoming, _ state: DoppAutoState) -> Int? {
        let open = state.entries.indices.filter { i in
            let e = state.entries[i]
            guard e.outcome == .added, !e.undone, e.package == n.package, e.sender == n.sender, let r = e.reminder
            else { return false }
            return store.status(r) == .open
        }
        guard !open.isEmpty else { return nil }
        let days = DoppWhen.writtenDays(text, base: n.date, calendar: calendar)
        let clocks = DoppWhen.clocks(text)
        let scored = open.map {
            ($0, score(state.entries[$0], proposed: proposed, text: text, days: days, clocks: clocks))
        }
        let best = scored.map(\.1).max() ?? 0
        let top = scored.filter { $0.1 == best }
        if best >= 2 && top.count == 1 { return top[0].0 }
        if open.count == 1, let only = open.first,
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

    private static let asks = ["알려줘", "알려 줘", "미리 알림", "리마인드", "리마인더", "까먹지", "remind"]
    private static let noise = [
        #"\d{1,3}\s*(?:분|시간)\s*(?:뒤|후)(?:에)?"#,
        #"(?:\d{4}[-./년]\s*)?\d{1,2}\s*월\s*\d{1,2}\s*일(?:에|까지)?"#,
        #"(?<![\d/])\d{1,2}/\d{1,2}(?![\d/])(?:에|까지)?"#,
        #"(?:이번\s*주|다음\s*주|담주|다다음\s*주)?\s*[월화수목금토일]요일(?:에|까지)?"#,
        #"(?:글피|모레|내일|오늘|이따가?)(?:에|까지)?"#,
        #"\b(?:tomorrow|today|tonight)\b"#,
        #"(?:오전|오후|새벽|아침|점심|낮|저녁|밤)"#,
        #"\d{1,2}:\d{2}\s*(?:am|pm)?(?:에|까지)?"#,
        #"(?:\d{1,2}|열한|열두|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열)\s*시(?!간)(?:\s*\d{1,2}\s*분|\s*반)?(?:에|까지)?"#,
        #"\b\d{1,2}\s*(?:am|pm)\b"#,
        #"\b(?:at|on|in|by)\b"#,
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
        var rest = text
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

    static func when(_ date: Date, hasTime: Bool, calendar: Calendar = .current) -> String {
        formatter(
            hasTime ? ("M월 d일 (E) a h:mm", "MMM d (EEE) h:mm a") : ("M월 d일 (E)", "MMM d (EEE)"), calendar: calendar
        )
        .string(from: date)
    }

    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        formatter(("a h:mm", "h:mm a"), calendar: calendar).string(from: date)
    }

    static func guess(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.component(.minute, from: date) == 0 {
            return L10n.render("\(formatter(("a h시", "h a"), calendar: calendar).string(from: date))로 봤어요.")
        }
        return L10n.render("\(time(date, calendar: calendar))으로 봤어요.")
    }

    static func banner(_ e: DoppAutoEntry, calendar: Calendar = .current) -> String? {
        guard let due = e.due else { return nil }
        let stamp = when(due, hasTime: e.hasTime, calendar: calendar)
        switch e.outcome {
        case .added:
            let line = L10n.render("\(stamp), 미리 알림에 넣었어요")
            return e.guessed ? line + "\n" + guess(due, calendar: calendar) : line
        case .moved: return L10n.render("\(stamp), 미리 알림을 옮겼어요")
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
        let people = state.entries.filter { $0.outcome == .question && !$0.undone && waiting($0) }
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
        var ads = 0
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
            case .promotion:
                ads += 1
            }
        }
        var blocks = [String]()
        if !plans.isEmpty { blocks.append(L10n.render("약속과 마감") + "\n" + plans.joined(separator: "\n")) }
        if !questions.isEmpty { blocks.append(L10n.render("답을 기다리는 대화") + "\n" + questions.joined(separator: "\n")) }
        if !news.isEmpty { blocks.append(L10n.render("소식") + "\n" + news.joined(separator: "\n")) }
        if ads > 0 { blocks.append(L10n.render("광고 \(ads)개")) }
        return blocks.joined(separator: "\n\n")
    }
}
