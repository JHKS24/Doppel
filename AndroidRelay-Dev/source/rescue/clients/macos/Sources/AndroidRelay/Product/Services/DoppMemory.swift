import AndroidRelayCore
import Foundation

struct DoppPerson: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var names: [String]
    var role = ""
    var important = false

    init(id: UUID = UUID(), names: [String], role: String = "", important: Bool = false) {
        self.id = id
        self.names = names
        self.role = role
        self.important = important
    }
}

struct DoppSeen: Codable, Equatable, Sendable {
    var name: String
    var rooms: [String]
    var count: Int
    var last: Date
}

struct DoppMemory: Codable, Equatable, Sendable {
    var mine: [String] = []
    var people: [DoppPerson] = []
    var seen: [DoppSeen] = []

    init(mine: [String] = [], people: [DoppPerson] = [], seen: [DoppSeen] = []) {
        self.mine = mine
        self.people = people
        self.seen = seen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = try c.decodeIfPresent([String].self, forKey: .mine) ?? []
        people = try c.decodeIfPresent([DoppPerson].self, forKey: .people) ?? []
        seen = try c.decodeIfPresent([DoppSeen].self, forKey: .seen) ?? []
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
        mine.contains { DoppNames.contains($0, in: text) }
    }

    func people(in text: String, speaker: String?) -> [DoppPerson] {
        people.filter { p in
            p.names.contains { n in DoppNames.contains(n, in: text) || speaker.map { DoppNames.same($0, n) } == true }
        }
    }

    mutating func saw(_ name: String, room: String, at date: Date) {
        let key = name.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return }
        if let i = seen.firstIndex(where: { $0.name == key }) {
            seen[i].count += 1
            seen[i].last = max(seen[i].last, date)
            if !seen[i].rooms.contains(room) { seen[i].rooms = Array((seen[i].rooms + [room]).suffix(8)) }
            let moved = seen.remove(at: i)
            seen.insert(moved, at: 0)
        } else {
            seen.insert(DoppSeen(name: key, rooms: [room], count: 1, last: date), at: 0)
        }
        if seen.count > Self.seenLimit { seen.removeLast(seen.count - Self.seenLimit) }
    }

    func often(now: Date) -> [DoppSeen] {
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        return seen.filter { s in
            s.last >= cutoff && s.count >= Self.oftenCount && person(named: s.name) == nil
                && !mine.contains { DoppNames.same($0, s.name) }
        }.sorted { $0.count > $1.count }
    }
}

enum DoppNames {
    nonisolated static let suffixes = ["선배님", "박사님", "교수님", "선배", "오빠", "언니", "누나", "씨", "님", "아", "야", "이", "형", "쌤"]
    nonisolated static let family: Set<String> = [
        "엄마", "아빠", "어머니", "아버지", "할머니", "할아버지", "누나", "언니", "오빠", "형", "동생", "여보",
    ]

    nonisolated static func letter(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    nonisolated static let particles = [
        "에게", "한테", "께서", "이랑", "이가", "이는", "이도", "께", "이", "가", "은", "는", "을", "를", "도", "랑", "과", "와", "의",
    ]

    nonisolated static func ends(_ rest: Substring) -> Bool {
        guard let next = rest.first, letter(next) else { return true }
        return particles.contains { p in rest.hasPrefix(p) && rest.dropFirst(p.count).first.map { !letter($0) } ?? true
        }
    }

    nonisolated static func same(_ a: String, _ b: String) -> Bool {
        let x = a.trimmingCharacters(in: .whitespaces).lowercased()
        let y = b.trimmingCharacters(in: .whitespaces).lowercased()
        return !x.isEmpty && (x == y || suffixes.contains { y == x + $0 || x == y + $0 })
    }

    nonisolated static func contains(_ name: String, in text: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return false }
        var from = text.startIndex
        while let r = text.range(of: key, options: .caseInsensitive, range: from..<text.endIndex) {
            from = r.upperBound
            if r.lowerBound > text.startIndex, letter(text[text.index(before: r.lowerBound)]) { continue }
            let rest = Substring(text[r.upperBound...])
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
            if !found.contains(word) { found.append(word) }
        }
        for word in family where contains(word, in: text) && !found.contains(word) { found.append(word) }
        return found
    }
}

struct DoppTalkContext: Sendable {
    let speaker: String?
    let group: Bool
    let mine: Bool
    let keys: Set<String>
    let callee: String?
    let importantPerson: Bool
    var important: Bool { mine || importantPerson }

    init(_ text: String, speaker: String?, memory: DoppMemory) {
        self.speaker = speaker
        group = speaker != nil
        mine = memory.namesOwner(text) || speaker == nil
        let persons = memory.people(in: text, speaker: speaker)
        importantPerson = persons.contains { $0.important }
        let named = memory.people.filter { p in p.names.contains { DoppNames.contains($0, in: text) } }
        let honored = DoppNames.honorifics(text).filter { word in !memory.mine.contains { DoppNames.same($0, word) } }
        callee = named.first?.names.first ?? honored.first
        var keys = Set(persons.map { "p:" + $0.id.uuidString })
        keys.formUnion(honored.map { "h:" + $0 })
        if let speaker { keys.insert("s:" + speaker) }
        self.keys = keys
    }
}

enum DoppTalk {
    nonisolated static let window: TimeInterval = 30 * 60

    nonisolated static func vowelEnd(_ name: String) -> Bool {
        guard let last = name.unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(last) else { return false }
        return (last - 0xAC00) % 28 == 0
    }

    static func schedule(_ name: String, text: String) -> String {
        var line = text.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix(name) {
            let rest = line.dropFirst(name.count)
            if rest.first.map({ !$0.isLetter && !$0.isNumber }) ?? false {
                line = rest.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            } else if let p = DoppNames.particles.first(where: {
                rest.hasPrefix($0) && rest.dropFirst($0.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
            }) {
                line = rest.dropFirst(p.count).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            }
        }
        return L10n.render("\(name) 일정: \(line)")
    }

    static func wantsToSee(_ name: String) -> String {
        vowelEnd(name) ? L10n.render("\(name)가 보자고 하세요") : L10n.render("\(name)이 보자고 하세요")
    }

    static func looksFor(_ name: String) -> String {
        vowelEnd(name) ? L10n.render("\(name)가 찾아요") : L10n.render("\(name)이 찾아요")
    }

    nonisolated static let free = ["시간 비", "시간 되", "시간 괜찮", "가능하시", "자리에 계", "자리에 있", "회의 없", "수업 없"]
    nonisolated static let call = ["보자", "보재", "뵙자", "봅시다", "찾으", "찾아", "오라", "오래", "부르", "면담", "얘기 좀", "이야기 좀"]

    nonisolated static func isFree(_ text: String) -> Bool { free.contains { text.contains($0) } }
    nonisolated static func isCall(_ text: String) -> Bool { call.contains { text.contains($0) } }
}
