import AndroidRelayCore
import Foundation

struct DoppPerson: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var names: [String]
    var role = ""
    var priority: DoppPriority

    init(id: UUID = UUID(), names: [String], role: String = "", priority: DoppPriority = .normal) {
        self.id = id
        self.names = names
        self.role = role
        self.priority = priority
    }

    init(from decoder: Decoder) throws {
        enum Legacy: CodingKey { case important }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        names = try c.decode([String].self, forKey: .names)
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        if let saved = try c.decodeIfPresent(DoppPriority.self, forKey: .priority) {
            priority = saved
        } else {
            let old = try decoder.container(keyedBy: Legacy.self)
            priority = try old.decodeIfPresent(Bool.self, forKey: .important) == true ? .highest : .normal
        }
    }
}

struct DoppSeen: Codable, Equatable, Sendable {
    var package: String?
    var profile: String?
    var isCurrent: Bool?
    var name: String
    var rooms: [String]
    var count: Int
    var last: Date
}

struct DoppCorrespondents {
    private var names = Set<String>()

    init(threads: [AndroidMessageThread] = [], calls: [CallHistoryPayload] = []) {
        for thread in threads
        where thread.fieldsV2?.group != true && thread.participantsResolved != false
            && (thread.newestIncomingAtEpochMilliseconds != nil || thread.unreadCount > 0)
        {
            add(thread.displayName)
            add(thread.address)
        }
        for call in calls where call.direction != .unknown {
            if let name = call.displayName { add(name) }
            add(call.number)
        }
    }

    private mutating func add(_ name: String) {
        let key = Self.key(name)
        if !key.isEmpty { names.insert(key) }
    }

    private static func key(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return DoppNames.number(trimmed) ?? trimmed.lowercased()
    }

    func contains(_ name: String) -> Bool { names.contains(Self.key(name)) }
}

struct DoppMemory: Codable, Equatable, Sendable {
    var mine: [String] = []
    var people: [DoppPerson] = []
    var seen: [DoppSeen] = []
    var apps: [DoppApp] = []
    var corrections: [DoppCorrection] = []
    var country: String?

    init(mine: [String] = [], people: [DoppPerson] = [], seen: [DoppSeen] = []) {
        self.mine = mine
        self.people = people
        self.seen = seen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = try c.decodeIfPresent([String].self, forKey: .mine) ?? []
        people = try c.decodeIfPresent([DoppPerson].self, forKey: .people) ?? []
        corrections = try c.decodeIfPresent([DoppCorrection].self, forKey: .corrections) ?? []
        for i in corrections.indices where NotificationRoute.smsPackages.contains(corrections[i].package.lowercased()) {
            corrections[i].sender = NotificationRoute.messageSender(corrections[i].sender)
        }
        apps = try c.decodeIfPresent([DoppApp].self, forKey: .apps) ?? []
        seen = try c.decodeIfPresent([DoppSeen].self, forKey: .seen) ?? []
        country = try c.decodeIfPresent(String.self, forKey: .country)
    }

    nonisolated static let seenLimit = 200
    nonisolated static let oftenCount = 3

    func person(named name: String) -> DoppPerson? {
        people.first { p in p.names.contains { DoppNames.same($0, name) } }
    }

    func who(_ name: String) -> String {
        guard let p = person(named: name), !p.role.trimmingCharacters(in: .whitespaces).isEmpty else { return name }
        return "\(name) (\(p.role.trimmingCharacters(in: .whitespaces)))"
    }

    func namesOwner(_ text: String) -> Bool {
        mine.contains { name in
            DoppNames.contains(name, in: text)
                || (name.range(of: #"^[가-힣]{3,4}$"#, options: .regularExpression) != nil
                    && DoppNames.contains(String(name.dropFirst()), in: text))
        }
    }

    func people(in text: String, speaker: String?) -> [DoppPerson] {
        people.filter { p in
            p.names.contains { n in DoppNames.contains(n, in: text) || speaker.map { DoppNames.same($0, n) } == true }
        }
    }

    fileprivate func writerIndex(_ name: String, package: String?, profile: String?) -> Int? {
        seen.firstIndex { $0.name == name && $0.package == package && $0.profile == profile }
    }

    mutating func saw(
        _ name: String, room: String, at date: Date, package: String? = nil, profile: String? = nil,
        isCurrent: Bool? = nil
    ) {
        let key = name.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return }
        if let i = writerIndex(key, package: package, profile: profile) {
            seen[i].count += 1
            seen[i].last = max(seen[i].last, date)
            if !seen[i].rooms.contains(room) { seen[i].rooms = Array((seen[i].rooms + [room]).suffix(8)) }
            let moved = seen.remove(at: i)
            seen.insert(moved, at: 0)
        } else {
            seen.insert(
                DoppSeen(
                    package: package, profile: profile, isCurrent: isCurrent, name: key, rooms: [room], count: 1,
                    last: date), at: 0)
        }
        if seen.count > Self.seenLimit { seen.removeLast(seen.count - Self.seenLimit) }
    }

    func often(
        now: Date, records: [DoppSortedNotice] = [], notices: [DoppNotice] = [],
        correspondents: DoppCorrespondents = .init()
    ) -> [DoppSeen] {
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        func eligible(_ package: String, _ profile: String?, _ isCurrent: Bool?) -> Bool {
            guard let source = appForNotice(package, profile, isCurrent) else { return true }
            return source.enabled && source.mail != true && source.part != "mail"
        }
        let classified = Set(records.map(\.source))
        var authors = [(name: String, package: String, profile: String?)]()
        for row in records
        where row.conversation == true && row.kind != .update && !row.kind.silent && row.personalSource
            && eligible(row.package, row.profile, row.isCurrent)
        {
            authors.append((row.author, row.package, row.profile))
        }
        for notice in notices
        where notice.conversation == true && !classified.contains(notice.source)
            && !DoppNames.sameApp(notice.app, sender: notice.title)
            && !DoppNames.assistants.contains(notice.package.lowercased())
            && eligible(notice.package, notice.profile, notice.isCurrent)
        {
            let writer = DoppWhen.dropSpeaker(notice.body).speaker ?? notice.title
            authors.append((writer, notice.package, notice.profile))
        }
        var writers = [DoppSeen]()
        for s in seen where s.last >= cutoff {
            let scoped = s.package?.isEmpty == false
            if let package = s.package, scoped {
                if !eligible(package, s.profile, s.isCurrent) { continue }
                if let source = appForNotice(package, s.profile, s.isCurrent),
                    DoppNames.sameApp(source.name, sender: s.name)
                {
                    continue
                }
            } else if apps.contains(where: { DoppNames.sameApp($0.name, sender: s.name) }) {
                continue
            }
            let chat = authors.contains { author in
                (!scoped
                    || (s.package == author.package
                        && (s.profile == author.profile
                            || (s.isCurrent != false
                                && (s.profile ?? currentProfile) == (author.profile ?? currentProfile)))))
                    && DoppNames.same(author.name, s.name)
            }
            guard chat || (s.isCurrent != false && correspondents.contains(s.name)) else { continue }
            if let i = writers.firstIndex(where: { DoppNames.same($0.name, s.name) }) {
                writers[i].count += s.count
                writers[i].last = max(writers[i].last, s.last)
            } else {
                writers.append(s)
            }
        }
        return writers.filter { s in
            s.count >= Self.oftenCount && person(named: s.name) == nil && !mine.contains { DoppNames.same($0, s.name) }
        }.sorted { $0.count == $1.count ? $0.last > $1.last : $0.count > $1.count }
    }
}

enum DoppNames {
    nonisolated static let assistants: Set<String> = [
        "com.anthropic.claude", "com.openai.chatgpt", "com.google.android.apps.bard", "com.microsoft.copilot",
        "ai.perplexity.app.android", "ai.x.grok", "com.deepseek.chat",
    ]

    nonisolated static func sameApp(_ app: String, sender: String) -> Bool {
        let title = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return !title.isEmpty
            && title.caseInsensitiveCompare(app.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    nonisolated static func addressesReader(_ text: String) -> Bool {
        let opening = text.drop(while: \.isWhitespace)
        return readerTitles.contains { title in
            opening.hasPrefix(title)
                && opening.dropFirst(title.count).drop(while: \.isWhitespace).first.map(letter) != true
        }
    }

    nonisolated static let readerTitles: Set<String> = ["고객님", "회원님", "사용자님", "구매자님", "이용자님", "손님"]
    nonisolated static let suffixes = [
        "씨", "님", "군", "양", "아", "야", "이", "형", "누나", "언니", "오빠", "선배", "후배", "쌤", "샘", "선생",
        "사원", "주임", "대리", "과장", "차장", "부장", "팀장", "실장", "점장", "사장", "원장", "대표", "이사", "매니저",
        "기사", "작가", "교수", "박사",
    ].flatMap { $0 == "님" ? [$0] : [$0, $0 + "님"] }
    nonisolated static let family: Set<String> = [
        "엄마", "아빠", "어머니", "어머님", "아버지", "아버님", "할머니", "할아버지", "누나", "언니", "오빠", "형", "동생", "여보",
    ]

    nonisolated static let relatives = family.subtracting(suffixes)

    nonisolated static func letter(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    nonisolated static let particles = [
        "에게", "한테", "께서", "이랑", "이가", "이는", "이도", "께", "이", "가", "은", "는", "을", "를", "도", "랑", "과", "와", "의",
    ]

    nonisolated static func ends(_ rest: Substring) -> Bool {
        guard let next = rest.first, letter(next) else { return true }
        return particles.contains { p in rest.hasPrefix(p) && rest.dropFirst(p.count).first.map { !letter($0) } ?? true
        }
    }

    nonisolated static func number(_ text: String) -> String? {
        let name = PhoneNumberFormatting.withoutDisplayFormatting(text)
        guard
            name.unicodeScalars.allSatisfy({
                CharacterSet.decimalDigits.contains($0) || "+-() .".unicodeScalars.contains($0)
            })
        else { return nil }
        let digits = name.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return name.hasPrefix("+82") ? DoppDialing.koreanNumber(digits.dropFirst(2)) : digits
    }

    nonisolated static func same(_ a: String, _ b: String) -> Bool {
        let x = a.trimmingCharacters(in: .whitespaces).lowercased()
        let y = b.trimmingCharacters(in: .whitespaces).lowercased()
        if let phone = number(x) { return phone == number(y) }
        guard !x.isEmpty && !y.isEmpty else { return false }
        if x == y { return true }
        let (short, long) = x.count < y.count ? (x, y) : (y, x)
        return long.hasPrefix(short)
            && suffixes.contains(long.dropFirst(short.count).trimmingCharacters(in: .whitespaces))
    }

    nonisolated static func contains(_ name: String, in text: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return false }
        var from = text.startIndex
        while let r = text.range(of: key, options: .caseInsensitive, range: from..<text.endIndex) {
            from = r.upperBound
            if r.lowerBound > text.startIndex, letter(text[text.index(before: r.lowerBound)]) { continue }
            let rest = Substring(text[r.upperBound...])
            if rest.first?.isWhitespace == true {
                let next = rest.drop(while: \.isWhitespace)
                if relatives.contains(where: { next.hasPrefix($0) && ends(next.dropFirst($0.count)) }) { continue }
            }
            if ends(rest) { return true }
            if suffixes.contains(where: { s in rest.hasPrefix(s) && ends(rest.dropFirst(s.count)) }) { return true }
        }
        return false
    }

    nonisolated static func honorifics(_ text: String) -> [String] {
        var found = [String]()
        let pattern = try? NSRegularExpression(pattern: #"[가-힣]{1,6}님"#)
        let ns = text as NSString
        for m in pattern?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let start = m.range.location
            if start > 0, let c = ns.substring(with: NSRange(location: start - 1, length: 1)).first, letter(c) {
                continue
            }
            let word = ns.substring(with: m.range)
            if !readerTitles.contains(word) && !found.contains(word) { found.append(word) }
        }
        for word in family where contains(word, in: text) && !found.contains(word) { found.append(word) }
        return found
    }
}

struct DoppTalkContext: Sendable {
    let speaker: String?
    let group: Bool
    let addressesReader: Bool
    let mine: Bool
    let keys: Set<String>

    init(_ text: String, speaker: String?, sender: String? = nil, memory: DoppMemory) {
        self.speaker = speaker ?? sender.flatMap { memory.person(named: $0) == nil ? nil : $0 }
        group = speaker != nil
        addressesReader = DoppNames.addressesReader(text)
        mine = memory.namesOwner(text) || (sender != nil && !group && !addressesReader)
        let persons = memory.people(in: text, speaker: self.speaker)
        let honored = DoppNames.honorifics(text).filter { word in !memory.mine.contains { DoppNames.same($0, word) } }
        var keys = Set(persons.map { "p:" + $0.id.uuidString })
        keys.formUnion(honored.map { "h:" + $0 })
        if let speaker { keys.insert("s:" + speaker) }
        self.keys = keys
    }
}

extension DoppReminderAnswer {
    func isSomeoneElse(owner: [String], sender: String, writer: String, text: String) -> Bool {
        let name = person.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.range(of: #"^you\b"#, options: .regularExpression) != nil
            || ["", "owner", "reader", "writer", "everybody", "나", "저", "우리", "모두", "본인", "me", "we", "us", "everyone"]
                .contains(name)
        {
            return false
        }
        for alias in owner {
            let key = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.range(of: #"^[가-힣]{2,4}$"#, options: .regularExpression) != nil,
                DoppNames.same(String(key.dropFirst()), name)
            {
                return false
            }
            if key.range(of: #"^[가-힣]{1,3}$"#, options: .regularExpression) != nil,
                name.range(of: #"^[가-힣]"#, options: .regularExpression) != nil,
                DoppNames.same(key, String(name.dropFirst()))
            {
                return false
            }
        }
        for value in [sender, writer] + owner {
            let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if key.isEmpty { continue }
            if key.hasPrefix(name) || name.hasPrefix(key) {
                let rest = (key.count > name.count ? key.dropFirst(name.count) : name.dropFirst(key.count))
                    .trimmingCharacters(in: .whitespaces)
                if !DoppNames.relatives.contains(rest) { return false }
            }
        }
        guard owner.isEmpty else { return true }
        let body = text.replacingOccurrences(
            of: #"^\s*(?:\[[^\]]*\]\s*)?(?:안녕하세요[,.!]?\s+)?"#, with: "", options: .regularExpression
        ).lowercased()
        let opening = "^" + NSRegularExpression.escapedPattern(for: name) + #"(?:아|야|씨|님|쌤)?(?=[\s,!~.])"#
        return body.range(of: opening, options: .regularExpression) == nil
    }
}

extension DoppSortedNotice {
    var personalSource: Bool {
        !DoppNames.assistants.contains(package.lowercased()) && !DoppNames.sameApp(app, sender: sender)
            && !author.isEmpty && !author.hasPrefix("<") && !DoppNames.addressesReader(text ?? line)
    }
}

extension DoppAutoState {
    private func personalWriter(_ row: DoppSortedNotice) -> Bool {
        let source = memory.appForNotice(row.package, row.profile, row.isCurrent)
        guard row.conversation == true, row.personalSource, !row.kind.silent, source?.mail != true,
            source?.part != "mail"
        else { return false }
        var personal = false
        for r in sorted where r.package == row.package && r.profile == row.profile && r.sender == row.sender {
            if row.speaker == nil && r.speaker != nil { return false }
            guard r.author == row.author else { continue }
            if !r.kind.silent && r.personalSource && r.kind != .update { personal = true }
        }
        return personal
    }

    mutating func observeWriter(_ row: DoppSortedNotice) {
        if personalWriter(row) {
            memory.saw(
                row.author, room: row.sender, at: row.date, package: row.package, profile: row.profile,
                isCurrent: row.isCurrent)
        }
    }

    mutating func uncountWriter(_ row: DoppSortedNotice) {
        guard personalWriter(row),
            let i = memory.writerIndex(
                row.author.trimmingCharacters(in: .whitespaces),
                package: row.package, profile: row.profile)
        else { return }
        memory.seen[i].count -= 1
        if memory.seen[i].count == 0 { memory.seen.remove(at: i) }
    }

    mutating func migrateMessages(_ items: [DoppNotice]) {
        let sms = sorted.filter { NotificationRoute.smsPackages.contains($0.package.lowercased()) }
        let titles = Dictionary(grouping: sms) { DoppNames.number($0.author) }
        for i in memory.corrections.indices {
            let old = memory.corrections[i]
            guard let rows = titles[old.sender] else { continue }
            let matches = rows.filter { $0.package == old.package && $0.profile == old.profile }
            let keys = Set(matches.map { DoppCorrection.senderKey($0.author, package: old.package) })
            if keys.count == 1, let key = keys.first { memory.corrections[i].sender = key }
        }
        memory.apps.removeAll { !DoppApp.isAppPackage($0.package) }
        for i in memory.apps.indices where NotificationSource.isWebApp(memory.apps[i].package) {
            memory.apps[i].name = NotificationSource.displayName(memory.apps[i].name, package: memory.apps[i].package)
        }
        for i in sorted.indices where NotificationSource.isWebApp(sorted[i].package) {
            sorted[i].app = NotificationSource.displayName(sorted[i].app, package: sorted[i].package)
            if NotificationSource.isWebApp(sorted[i].sender) { sorted[i].sender = sorted[i].app }
        }
        for row in sorted where memory.appForNotice(row.package, row.profile, row.isCurrent) == nil {
            memory.observe(row.appSource)
        }
        for i in entries.indices where NotificationSource.isWebApp(entries[i].package) {
            entries[i].app = NotificationSource.displayName(entries[i].app, package: entries[i].package)
            if NotificationSource.isWebApp(entries[i].sender) { entries[i].sender = entries[i].app }
        }
        for entry in entries where memory.appForNotice(entry.package, entry.profile, entry.isCurrent) == nil {
            memory.observe(
                .init(
                    packageName: entry.package, appName: entry.app, activeCount: 0,
                    sourceProfileID: entry.profile, sourceIsCurrentProfile: entry.isCurrent))
        }
        if let currentProfile { memory.adoptApps(currentProfile) }
        guard !personalMessages else { return }
        let replies = Dictionary(
            items.compactMap { row in row.conversation.map { (row.source, $0) } },
            uniquingKeysWith: { first, _ in first })
        let chats = Set(
            sorted.compactMap { row -> String? in
                guard row.personalSource else { return nil }
                if let reply = row.conversation ?? replies[row.source] { return reply ? row.package : nil }
                if row.speaker != nil || row.who != nil || memory.person(named: row.sender) != nil
                    || DoppNames.number(row.sender) != nil
                {
                    return row.package
                }
                guard row.kind == .chatter else { return nil }
                return memory.seen.contains {
                    ($0.package == nil || ($0.package == row.package && $0.profile == row.profile))
                        && $0.name == row.sender && $0.rooms.contains(row.sender)
                } ? row.package : nil
            })
        var pending = Set<UUID>()
        for i in sorted.indices {
            var row = sorted[i]
            row.conversation = row.conversation ?? replies[row.source] ?? chats.contains(row.package)
            if let text = row.text,
                row.line.hasSuffix(" 호출") || row.line.hasSuffix(" 일정") || row.line.hasSuffix(" is calling you")
                    || row.line.hasSuffix("'s schedule")
            {
                row.line = text
            }
            if (row.kind == .question || row.calling == true) && (row.conversation != true || !row.personalSource) {
                row.kind = .update
                if let id = row.entry,
                    entries.contains(where: { $0.id == id && $0.outcome == .question && $0.reminder == nil })
                {
                    pending.insert(id)
                    row.entry = nil
                }
            }
            row.calling = nil
            row.call = nil
            row.callText = nil
            row.related = nil
            row.relatedDue = nil
            row.relatedHasTime = nil
            row.mine = nil
            row.schedule = nil
            row.person = nil
            sorted[i] = row
        }
        entries.removeAll { pending.contains($0.id) }
        let writers = sorted.filter(personalWriter)
        memory.seen = memory.seen.filter { seen in
            memory.person(named: seen.name) != nil
                || writers.contains { row in
                    (seen.package == nil || (seen.package == row.package && seen.profile == row.profile))
                        && row.author == seen.name && seen.rooms.contains(row.sender)
                }
        }
        personalMessages = true
    }
}
