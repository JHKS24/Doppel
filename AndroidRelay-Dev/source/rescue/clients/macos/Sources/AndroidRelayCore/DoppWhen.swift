import Foundation

public struct DoppWhen: Equatable, Sendable {
    public var date: Date
    public var hasTime: Bool
    public var guessed: Bool

    public init(date: Date, hasTime: Bool, guessed: Bool) {
        self.date = date
        self.hasTime = hasTime
        self.guessed = guessed
    }

    static func groups(_ pattern: String, _ text: String) -> [[String]] {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return r.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    public static func resolve(
        _ text: String, base: Date, calendar cal: Calendar = .current, changed: Bool = false,
        allowRelative: Bool = false
    ) -> DoppWhen? {
        func pick(_ p: String, _ s: String) -> [String]? { changed ? groups(p, s).last : groups(p, s).first }
        let today = cal.startOfDay(for: base)
        if allowRelative, let m = pick(#"(\d{1,3})\s*(분|시간)\s*(?:뒤|후)"#, text), let n = Double(m[1]) {
            return DoppWhen(date: base.addingTimeInterval(n * (m[2] == "분" ? 60 : 3600)), hasTime: true, guessed: false)
        }
        let day = writtenDay(text, base: base, calendar: cal, changed: changed)
        var hour: Int?
        var minute = 0
        var guessed = false
        var next = false
        let word = [
            "한": 1, "두": 2, "세": 3, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7, "여덟": 8, "아홉": 9, "열": 10, "열한": 11, "열두": 12,
        ]
        let part = #"(오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*"#
        let late = ["오후", "저녁", "밤", "낮", "점심"]
        if let m = pick(part + #"(\d{1,2}):(\d{2})\s*(am|pm)?"#, text), let h = Int(m[2]), let mm = Int(m[3]) {
            hour = h
            minute = mm
            if (late.contains(m[1]) || m[4].lowercased() == "pm") && h < 12 { hour = h + 12 }
            if m[4].lowercased() == "am" && h == 12 { hour = 0 }
        } else if let m = pick(
            part + #"(\d{1,2}|열한|열두|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열)\s*시(?!간)\s*(?:(\d{1,2})\s*분|(반))?"#, text),
            var h = Int(m[2]) ?? word[m[2]]
        {
            minute = Int(m[3]) ?? (m[4].isEmpty ? 0 : 30)
            if late.contains(m[1]) {
                if h < 12 && !(m[1] == "낮" && h == 11) {
                    h += 12
                } else if m[1] == "밤" && h == 12 {
                    h = 0
                    next = true
                }
            } else if m[1].isEmpty && h >= 1 && h <= 11 {
                guessed = true
                if h <= 8 { h += 12 }
            } else if ["오전", "새벽"].contains(m[1]) && h == 12 {
                h = 0
            }
            hour = h
        } else if let m = pick(#"\b(\d{1,2})\s*(am|pm)\b"#, text), let h = Int(m[1]) {
            hour = h % 12 + (m[2].lowercased() == "pm" ? 12 : 0)
        } else if text.contains("자정") {
            hour = 23
            minute = 59
        } else if text.contains("정오") {
            hour = 12
        }
        guard day != nil || hour != nil else { return nil }
        var d = day ?? today
        if next, let after = cal.date(byAdding: .day, value: 1, to: d) { d = after }
        guard let h = hour, h < 24, minute < 60 else {
            return cal.date(bySettingHour: 9, minute: 0, second: 0, of: d).map {
                DoppWhen(date: $0, hasTime: false, guessed: false)
            }
        }
        return cal.date(bySettingHour: h, minute: minute, second: 0, of: d).map {
            DoppWhen(date: $0, hasTime: true, guessed: guessed)
        }
    }

    public static func writtenDay(_ text: String, base: Date, calendar cal: Calendar = .current, changed: Bool = false)
        -> Date?
    {
        func pick(_ p: String, _ s: String) -> [String]? { changed ? groups(p, s).last : groups(p, s).first }
        let today = cal.startOfDay(for: base)
        func on(_ month: Int, _ day: Int, _ year: Int? = nil) -> Date? {
            let y = cal.component(.year, from: base)
            guard let d = cal.date(from: DateComponents(year: year ?? y, month: month, day: day)),
                cal.component(.day, from: d) == day, cal.component(.month, from: d) == month
            else { return nil }
            guard year == nil else { return d }
            let around = [-1, 1].compactMap { cal.date(byAdding: .year, value: $0, to: d) }
                .filter { cal.component(.day, from: $0) == day && cal.component(.month, from: $0) == month }
            return ([d] + around).min { a, b in
                let x = abs(a.timeIntervalSince(today))
                let y = abs(b.timeIntervalSince(today))
                return x == y ? a > b : x < y
            }
        }
        var day: Date?
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let weekdays = Array("월화수목금토일")
        if let m = pick(#"(\d{4})[-./년]\s*(\d{1,2})[-./월]\s*(\d{1,2})"#, text), let y = Int(m[1]), let mo = Int(m[2]),
            let d = Int(m[3])
        {
            day = on(mo, d, y)
        } else if let m = pick(#"(\d{1,2})\s*월\s*(\d{1,2})\s*일"#, text), let mo = Int(m[1]), let d = Int(m[2]) {
            day = on(mo, d)
        } else if let m = pick(#"(?<![\d/])(\d{1,2})/(\d{1,2})(?![\d/])"#, text), let mo = Int(m[1]), let d = Int(m[2])
        {
            day = on(mo, d)
        } else if let m = pick(#"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})\b"#, text),
            let index = months.firstIndex(of: m[1].lowercased()), let d = Int(m[2])
        {
            day = on(index + 1, d)
        } else if text.contains("글피") {
            day = cal.date(byAdding: .day, value: 3, to: today)
        } else if text.contains("모레") {
            day = cal.date(byAdding: .day, value: 2, to: today)
        } else if text.contains("내일") || !groups(#"\btomorrow\b"#, text).isEmpty {
            day = cal.date(byAdding: .day, value: 1, to: today)
        } else if let m = pick(#"(이번\s*주|다음\s*주|담주|다다음\s*주)?\s*([월화수목금토일])요일"#, text),
            let want = m[2].first.flatMap({ weekdays.firstIndex(of: $0) })
        {
            let have = (cal.component(.weekday, from: today) + 5) % 7
            let weeks = m[1].hasPrefix("다다음") ? 2 : m[1].hasPrefix("다음") || m[1] == "담주" ? 1 : 0
            var add = want - have + weeks * 7
            if m[1].isEmpty && add < 0 { add += 7 }
            day = cal.date(byAdding: .day, value: add, to: today)
        } else if let m = pick(#"(?<!\d)(\d{1,2})일(?!\s*(?:간|동안|전|뒤|후))"#, text), let n = Int(m[1]),
            (1...31).contains(n)
        {
            let start = cal.dateComponents([.year, .month], from: base)
            for offset in 0...2 {
                guard let first = cal.date(from: start),
                    let month = cal.date(byAdding: .month, value: offset, to: first)
                else { break }
                var c = cal.dateComponents([.year, .month], from: month)
                c.day = n
                if let d = cal.date(from: c), cal.component(.day, from: d) == n, d >= today {
                    day = d
                    break
                }
            }
        } else if !groups(#"오늘|이따|\btoday\b|\btonight\b"#, text).isEmpty {
            day = today
        }
        return day
    }

    public static func writtenDays(_ text: String, base: Date, calendar: Calendar = .current) -> [Date] {
        var days = [Date]()
        for changed in [false, true] {
            if let d = writtenDay(text, base: base, calendar: calendar, changed: changed), !days.contains(d) {
                days.append(d)
            }
        }
        return days
    }

    public struct Clock: Equatable, Sendable {
        public var hour: Int
        public var minute: Int
        public var explicit: Bool

        public func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
            let h = calendar.component(.hour, from: date)
            let m = calendar.component(.minute, from: date)
            return m == minute && (h == hour || (!explicit && (hour + 12) % 24 == h))
        }
    }

    public static func clocks(_ text: String) -> [Clock] {
        let word = [
            "한": 1, "두": 2, "세": 3, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7, "여덟": 8, "아홉": 9, "열": 10, "열한": 11, "열두": 12,
        ]
        let part = #"(오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*"#
        let late = ["오후", "저녁", "밤", "낮", "점심"]
        let patterns = [
            part + #"(\d{1,2}):(\d{2})\s*(am|pm)?"#,
            part + #"(\d{1,2}|열한|열두|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열)\s*시(?!간)\s*(?:(\d{1,2})\s*분|(반))?"#,
            #"\b(\d{1,2})\s*(am|pm)\b"#,
        ]
        var found = [(Int, Clock)]()
        var taken = [NSRange]()
        for (kind, pattern) in patterns.enumerated() {
            guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for m in r.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard !taken.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) else { continue }
                let g = (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
                var clock: Clock?
                switch kind {
                case 0:
                    if var h = Int(g[2]), let mm = Int(g[3]) {
                        let pm = late.contains(g[1]) || g[4].lowercased() == "pm"
                        if pm && h < 12 { h += 12 }
                        if g[4].lowercased() == "am" && h == 12 { h = 0 }
                        clock = Clock(hour: h, minute: mm, explicit: !g[1].isEmpty || !g[4].isEmpty)
                    }
                case 1:
                    if var h = Int(g[2]) ?? word[g[2]] {
                        if late.contains(g[1]) {
                            if h < 12 && !(g[1] == "낮" && h == 11) { h += 12 } else if g[1] == "밤" && h == 12 { h = 0 }
                        } else if ["오전", "새벽"].contains(g[1]) && h == 12 {
                            h = 0
                        }
                        clock = Clock(
                            hour: h % 24, minute: Int(g[3]) ?? (g[4].isEmpty ? 0 : 30), explicit: !g[1].isEmpty)
                    }
                default:
                    if let h = Int(g[1]) {
                        clock = Clock(hour: h % 12 + (g[2].lowercased() == "pm" ? 12 : 0), minute: 0, explicit: true)
                    }
                }
                if let clock {
                    taken.append(m.range)
                    found.append((m.range.location, clock))
                }
            }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    public static func dropSpeaker(_ text: String) -> (speaker: String?, rest: String) {
        guard let colon = text.firstIndex(of: ":") else { return (nil, text) }
        let name = text[..<colon].trimmingCharacters(in: .whitespaces)
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        let words: Set<String> = ["공지", "안내", "일시", "장소", "시간", "마감", "http", "https"]
        guard (1...12).contains(name.count), !name.contains(where: { $0.isNumber || $0.isNewline }),
            name.filter({ $0 == " " }).count <= 1, !words.contains(name.lowercased()), !rest.isEmpty
        else { return (nil, text) }
        return (name, rest)
    }

    public static func parts(_ text: String) -> [String] {
        var out = [String]()
        for line in text.components(separatedBy: "\n") {
            var cur = ""
            let chars = Array(line)
            for (i, ch) in chars.enumerated() {
                cur.append(ch)
                let end = i + 1 == chars.count || chars[i + 1] == " "
                let digit = i > 0 && chars[i - 1].isNumber
                if ("!?~".contains(ch) || (ch == "." && !digit)) && end {
                    out.append(cur)
                    cur = ""
                } else if ch == "," && end && cur.count > 8 {
                    out.append(cur)
                    cur = ""
                }
            }
            if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
        }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static func datedParts(_ text: String, base: Date, calendar: Calendar = .current) -> [String] {
        let dated = parts(text).filter { resolve($0, base: base, calendar: calendar) != nil }
        return dated.count > 1 ? Array(dated.prefix(4)) : []
    }

    public static func deadlineFocus(_ text: String) -> String {
        guard let cut = text.range(of: "까지") else { return text }
        let head = String(text[..<cut.lowerBound])
        let days = groups(
            #"(?:이번\s*주|다음\s*주|담주|다다음\s*주)?\s*[월화수목금토일]요일|\d{1,2}\s*월\s*\d{1,2}\s*일|\d{1,2}/\d{1,2}|오늘|내일|모레|글피"#, head)
        guard days.count > 1, let last = days.last?.first, let r = head.range(of: last, options: .backwards) else {
            return text
        }
        return String(head[r.lowerBound...])
    }

    public static func isOwnPromise(_ text: String) -> Bool {
        !groups(#"까지만|[을를할쓸갈올낼줄릴울]게요?\b|[을를할쓸갈올낼줄릴울]게$"#, text).isEmpty
    }

    public static func addressesAssistant(_ text: String) -> Bool {
        !groups(#"(?<![a-z])(ai|dopp|assistant|gpt|claude|gemini)(?![a-z])|AI\s*비서|비서는|어시스턴트|인공지능"#, text).isEmpty
    }

    public static func isPromotion(title: String, body: String) -> Bool {
        let words = ["쿠폰", "할인", "세일", "적립", "무료배송"]
        return [title, body].contains { field in
            field.trimmingCharacters(in: .whitespaces).hasPrefix("(광고)") || words.contains(where: field.contains)
        }
    }
}
