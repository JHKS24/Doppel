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
        allowRelative: Bool = false, keeping: Date? = nil
    ) -> DoppWhen? {
        func pick(_ p: String, _ s: String) -> [String]? { changed ? groups(p, s).last : groups(p, s).first }
        if allowRelative, let m = pick(relativePattern, text) {
            let duration = m[0].replacingOccurrences(
                of: #"\band\s+a\s+half\b"#, with: "30 minutes", options: [.regularExpression, .caseInsensitive])
            let minutes = groups(#"(\d+|\#(hourNames)|half\s+an|an?)\s*(시간|분|h|m)"#, duration).reduce(
                duration.contains("반") ? 30.0 : 0.0
            ) { total, part in
                let count =
                    Double(part[1]) ?? hourNumbers[part[1]].map(Double.init)
                    ?? (part[1].lowercased().hasPrefix("half") ? 0.5 : 1)
                return total + count * (["시간", "h"].contains(part[2].lowercased()) ? 60 : 1)
            }
            return DoppWhen(date: base.addingTimeInterval(minutes * 60), hasTime: true, guessed: false)
        }
        let day: Date?
        switch written(text, base: base, calendar: cal, changed: changed, keeping: keeping) {
        case .unread: return nil
        case .on(let date): day = date
        case .none: day = nil
        }
        let times = readClocks(text)
        let clocks = times.spans.map(\.clock).filter { !$0.passedOver }
        guard let clock = changed ? clocks.last : clocks.first else {
            guard let day, !times.unread else { return nil }
            return cal.date(bySettingHour: 9, minute: 0, second: 0, of: day).map {
                DoppWhen(date: $0, hasTime: false, guessed: false)
            }
        }
        func at(_ day: Date) -> Date? { cal.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: day) }
        let date = day ?? cal.startOfDay(for: keeping ?? base)
        guard var when = at(date) else { return nil }
        let isTomorrow: Bool
        if clock.nextDay {
            let isTonight = when > base && cal.isDate(when, inSameDayAs: base)
            let keepsNight = day == nil && keeping.map { cal.component(.hour, from: $0) <= 4 } == true
            isTomorrow = !isTonight && !keepsNight
        } else {
            isTomorrow = day == nil && keeping == nil && clock.explicit && base.timeIntervalSince(when) >= 12 * 3600
        }
        if isTomorrow, let after = cal.date(byAdding: .day, value: 1, to: date).flatMap(at) { when = after }
        return DoppWhen(date: when, hasTime: true, guessed: clock.guessed)
    }

    private static func isPassedOver(_ clock: NSRange, in text: NSString) -> Bool {
        text.substring(from: NSMaxRange(clock)).range(
            of:
                #"^\s*(?:(?:에|까지|은|는|이|가)?\s*(?:말고|아니고|아니라)|대신\s*(?:오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*(?:\d{1,2}|\#(hourNames))\s*(?:시|:))"#,
            options: .regularExpression) != nil
            || text.substring(to: clock.location).range(
                of: #"\b(?:instead\s+of|rather\s+than|not)\s+(?:at\s+)?$"#,
                options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func matches<Form>(_ patterns: [(Form, NSRegularExpression)], in text: String) -> [(
        range: NSRange, form: Form, fields: [String]
    )] {
        var matches = [(range: NSRange, form: Form, fields: [String])]()
        for (form, regex) in patterns {
            for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if matches.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) { continue }
                let fields = (0..<m.numberOfRanges).map {
                    Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? ""
                }
                matches.append((m.range, form, fields))
            }
        }
        return matches.sorted { $0.range.location < $1.range.location }
    }

    private static func compiled<Form>(_ patterns: [(Form, String)]) -> [(Form, NSRegularExpression)] {
        patterns.map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: [.caseInsensitive])) }
    }

    private enum Written { case none, unread, on(Date) }

    private struct DayWord {
        var range: NSRange
        var parts = [NSRange]()
        var replaced: Date?
        var date: Date?
        var weekday: Int?
        var week: Int?
        var weekend = false
        var aside = false

        func week(for weekday: Int) -> Int? { weekend && weekday < 5 ? nil : week }
    }

    private enum DayForm {
        case greeting, away, yearMonthDay, numbers, monthDay, dottedDay, slashDay, englishMonthDay, englishDayMonth,
            dayOfOtherMonth, englishDayOfOtherMonth,
            englishOtherMonthDay, offset, weekday, englishWeekday, shortWeekday, markedWeekday, weekend, englishWeekend,
            week, shortWeek, englishWeek,
            weekAfterNext, dayOfMonth, ordinal, today, past, dayName, period
    }

    private static let monthNames = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
    ]
    private static let weekdayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    private static let dayForms: [(DayForm, NSRegularExpression)] = {
        let month =
            #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|(?-i:May|MAY)|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"#
        let weekday = #"(?:mon|tues|wednes|thurs|fri|satur|sun)day"#
        let count = #"(?:an?|one|two|three|four|five|six|seven|eight|nine|ten|a\s+few|a\s+couple\s+of|\d{1,3})"#
        let ordinal = #"(\d{1,2})(?:st|nd|rd|th)\b"#
        let thing =
            #"(?!\s*(?:floor|street|st\b|ave|road|place|time|grade|gate|row|anniversary|birthday|edition|round|quarter|half))"#
        let which = #"(이번|요번|다다음|다음|담|지난|저번)"#
        let koreanDay = #"([월화수목금토일])(?:요일|욜)"#
        let afterWeek = #"(?=\s|[,.!?~)]|$|에|의|는|은|가|를|까지|부터|로|쯤|중|내|도|면|[월화수목금토일](?:요일|욜))"#
        let holiday = #"크리스마스(?:\s*이브)?|추석|(?:황금\s*)?연휴|명절|(?:공)?휴일|평일|주중|생일|생신|기념일|당일|익일|연말(?:연시)?|연초|월말|월초|말일"#
        let nextClock = #"\s+(?:오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*\d{1,2}\s*(?:시(?!간)|:\d{2})"#
        let shaped = #"(?<![가-힣])(?:[가-힣]{1,5}날|[가-힣]{2}절|[가-힣]{2,4}데이)(?=에|은|는|이|의|까지|부터|로|[\s,.)!?~]|$)"#
        let englishHoliday =
            #"christmas|xmas|easter|thanksgiving|new\s+year(?:'?s)?|birthday|anniversary|(?:public\s+|bank\s+)?holidays?|weekdays?"#
        return compiled([
            (
                .greeting,
                #"(?:좋은|즐거운|행복한|따뜻한|따듯한|편안한|멋진|풍성한|메리|해피)\s*(?:주말|한\s*주|하루|휴일|\#(holiday)|설날|성탄절)\s*(?=되|보내|맞이|지내|이?\s*되|[!.~]|$)"#
            ),
            (.greeting, #"주말\s*(?:동안\s*)?(?:잘|즐겁게|행복하게|편안히|편하게|편히|푹)\s*(?:보내|쉬|쉴|지내)"#),
            (
                .greeting,
                #"\b(?:good|great|nice|lovely|happy|merry|wonderful|fantastic|relaxing|fun|safe|enjoy(?:\s+(?:the|your))?)\s+(?:rest\s+of\s+(?:the|your)\s+)?(?:long\s+)?(?:week(?:end)?|day|evening|\#(weekday)|\#(englishHoliday))(?=\s*(?:[!.,?~:)]|$|everyone|all\b|guys|team|folks|and\b|to\b))"#
            ),
            (.away, #"\b\#(count)\s+weeks?\s+(?:from|on|after)\s+(?:today|tomorrow|now|\#(weekday))\b"#),
            (
                .away,
                #"\b(?:in|within)\s+\#(count)\s+(?:days?|weeks?|fortnights?|months?|years?)\b|\b\#(count)\s+(?:days?|weeks?|months?|years?)\s+(?:from\s+(?:now|today)|later|ago|after|before)\b"#
            ),
            (
                .away,
                #"(?:(?<!\d)\d{1,3}\s*(?:일|주일?|개월|달|년)|하루|이틀|사흘|나흘|닷새|엿새|열흘|보름|(?:일|이|삼)주일?|한\s*달|두\s*달|몇\s*(?:일|주|달)|며칠)\s*(?:(?:뒤|후|전(?!까지))(?!풀이|기|식|화|시|체|자|문|달|송|략|망|공|원|산|력|세|남|북)|있다가)"#
            ),
            (.away, #"(?<!\d)\d{1,3}\s*일\s*(?:간|동안|차|째|이내|내에)"#),
            (
                .away,
                #"(?:(?:\d{1,2}\s*월|(?:다음|담|이번)\s*달)\s*)?(?:첫째|둘째|셋째|넷째|다섯째|마지막|첫|[1-5]째)\s*주(?:\s*\#(koreanDay))?|\b(?:first|second|third|fourth|last|1st|2nd|3rd|4th)\s+\#(weekday)\s+(?:of|in)\b|\bD\s?-\s?\d{1,3}\b"#
            ),
            (.yearMonthDay, #"(?<!\d)(\d{4})[-./년]\s*(\d{1,2})[-./월]\s*(\d{1,2})(?!\d)일?"#),
            (.numbers, #"(?<![\d./-])(\d{1,2})([./-])\s?(\d{1,2})[./-]\s?(20\d\d|\d{2})(?!\d|:|\s*시)"#),
            (.monthDay, #"(?:(내년|올해|작년)\s*)?(\d{1,2})\s*월\s*(\d{1,2})\s*일"#),
            (.dottedDay, #"(?<![\d.])(\d{1,2})\.\s*(\d{1,2})\.?\s*(?=\([월화수목금토일](?:요일)?\))"#),
            (
                .dottedDay,
                #"(?<![\da-z.])(?<!(?:오전|오후|새벽|아침|점심|낮|저녁|밤)\s?)(1[0-2]|0?[1-9])\.\s?([12]\d|3[01]|0[1-9]|[1-9](?=\.))\.?(?=\s*(?:까지|부터|에(?!서))|\#(nextClock))"#
            ),
            (.period, #"(?<![\d.-])\d{1,2}[.-]\s?\d{1,2}\.?\s+(?=(?:오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*\d{1,2}\s*(?:시|:\d))"#),
            (.slashDay, #"(?<![\d/])(?!24/7)(\d{1,2})/(\d{1,2})(?![\d/])"#),
            (.englishMonthDay, #"\b\#(month)\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?!:\d)(?:,?\s*(20\d\d)\b)?"#),
            (
                .englishDayMonth,
                #"\b(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?\#(month)\b\.?(?:,?\s*(20\d\d)\b)?"#
            ),
            (.dayOfOtherMonth, #"(다음\s*달|담\s*달|내달|이번\s*달|이달)\s*(\d{1,2})\s*일"#),
            (.englishDayOfOtherMonth, #"\b(?:the\s+)?\#(ordinal)\s+(?:of\s+)?(next|this)\s+month\b"#),
            (.englishOtherMonthDay, #"\b(next|this)\s+month\s*,?\s*(?:on\s+)?(?:the\s+)?\#(ordinal)"#),
            (
                .offset,
                #"글피|(?:내일|낼)\s*모레|모레|내일|명일|(?<![가-힣])낼(?=\s|[,.!?~]|$)|\b(?:the\s+)?day\s+after\s+tomorrow\b|\btomorrow\b|\btmrw?\b"#
            ),
            (.weekday, #"(?:\#(which)\s*주\s*|(?<![가-힣])(지난|저번|다다음|다음|담)\s*|(금주|차주|내주)\s*)?\#(koreanDay)"#),
            (
                .englishWeekday,
                #"\b(?:(this|next|last|past|coming)\s+(?:coming\s+)?)?(mon|tue|wed|thu|fri|sat|sun)(?:s|nes|rs|ur)?days?\b"#
            ),
            (
                .shortWeekday,
                #"\b(?:(this|next|last)\s+)?((?-i:Mon|Tue|Wed|Thu|Fri|Sat|Sun|MON|TUE|WED|THU|FRI|SAT|SUN))(?:(?-i:s|r|rs))?\b\.?(?=\s*(?:,|at\b|\d|morning|afternoon|evening|night|noon|[.)!?]|$))"#
            ),
            (
                .shortWeekday,
                #"(?<!\b(?:the|we|i|he|she|they|you|who)\s)\b(?:(this|next|last)\s+)?(mon|tue|wed|thu|fri|sat|sun)(?:s|rs?)?\b\.?(?=\s+(?:(?:at|from|by)\s+(?:\d|noon)|\d{1,2}(?:[:.]?\d{2})?\s*(?:[ap]m|[ap]\.m)\b|(?:morning|afternoon|evening|night|noon)\b))"#
            ),
            (.markedWeekday, #"\(\s*([월화수목금토일])\s*\)(?=\s*(?:오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*\d{1,2}\s*(?:시|:))"#),
            (.weekend, #"(?:\#(which)\s*)?주말"#),
            (.englishWeekend, #"\b(?:(this|next|last|coming)\s+)?(?:long\s+)?weekend\b"#),
            (.week, #"\#(which)\s*주\#(afterWeek)"#),
            (.shortWeek, #"(?<![가-힣])(금주|차주|내주)(?=\s*(?:중|에\s|의\s))"#),
            (.weekAfterNext, #"\b(?:the\s+)?week\s+after\s+next\b"#),
            (.englishWeek, #"\b(this|next|last|following|coming)\s+week\b"#),
            (.dayOfMonth, #"(?<!\d)(\d{1,2})일(?!\s*(?:간|동안|(?:전|뒤|후)(?!풀이|기|식|화|시|체|자|문|달|송|략|망|공|원|산|력|세|남|북)))"#),
            (.ordinal, #"\b(?:(?:on|by)\s+)?the\s+\#(ordinal)\#(thing)"#),
            (.ordinal, #"\b(?:on|by)\s+\#(ordinal)\#(thing)"#),
            (.today, #"오늘|이따|(?<![가-힣])금일|\btoday\b|\btonight\b"#),
            (
                .period,
                #"(?<![가-힣])(?:[월화수목금토일]{2,6}|[월화수목금토])(?=\s+(?:오전|오후|새벽|아침|점심|낮|저녁|밤)?\s*\d{1,2}\s*(?:시|:\d))|다음번?에|다음번|나중에|언제(?!나)|언젠가|조만간|\bnext\s+time\b"#
            ),
            (.past, #"어제|어젯밤|그저께|그제|엊그제|지난\s*달|\byesterday\b|\blast\s+(?:night|month|year)\b"#),
            (
                .dayName,
                #"\#(holiday)|\#(shaped)|\b(?:\#(englishHoliday))\b(?:\s+(?:day|eve)\b)?|\b(?-i:[A-Z][a-z']+\s+(?:Day|Eve))\b"#
            ),
            (
                .period,
                #"(?:다음|담|이번)\s*달|(?<![가-힣])(?:내달|이달|내년)|\b(?:next|this)\s+month\b|\bnext\s+year\b|\bend\s+of\s+(?:the\s+|this\s+|next\s+)?(?:week|month|year)\b|\bsome\s?day\b|\b(?:another|the\s+(?:next|following|other|same))\s+day\b"#
            ),
        ])
    }()

    private static func weekOffset(_ word: String) -> Int {
        switch word.lowercased() {
        case "다다음": 2
        case "다음", "담", "차주", "내주", "next", "following": 1
        case "지난", "저번", "last", "past": -1
        default: 0
        }
    }

    private static func dayWords(_ text: String, base: Date, calendar cal: Calendar) -> [DayWord] {
        let today = cal.startOfDay(for: base)
        let whole = text as NSString
        func after(_ days: Int) -> Date? { cal.date(byAdding: .day, value: days, to: today) }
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
        func inMonth(_ offset: Int, _ day: Int) -> Date? {
            guard (1...31).contains(day), let first = cal.date(from: cal.dateComponents([.year, .month], from: base)),
                let month = cal.date(byAdding: .month, value: offset, to: first)
            else { return nil }
            var c = cal.dateComponents([.year, .month], from: month)
            c.day = day
            return cal.date(from: c).flatMap { cal.component(.day, from: $0) == day ? $0 : nil }
        }
        let have = (cal.component(.weekday, from: today) + 5) % 7
        func upcoming(_ weekday: Int) -> Date? { after((weekday - have + 7) % 7) }
        func inWeek(_ weekday: Int, _ week: Int) -> Date? { week < 0 ? nil : after(weekday - have + week * 7) }
        func monthIndex(_ name: String) -> Int {
            (monthNames.firstIndex(of: String(name.lowercased().prefix(3))) ?? -1) + 1
        }

        var words = [DayWord]()
        for (range, form, m) in matches(dayForms, in: text) {
            var word = DayWord(range: range)
            func number(_ i: Int) -> Int { Int(m[i]) ?? 0 }
            func stands() -> Bool {
                let rest = whole.substring(from: NSMaxRange(range))
                return rest.range(
                    of:
                        #"^\s*(?:에|로|으로|까지|부터|은|는|오전|오후|새벽|아침|점심|저녁|밤|낮|정오|자정|\d|[,.!?~)]|$|at\b|on\b|by\b|morning|afternoon|evening|night|instead)"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
            }
            switch form {
            case .greeting: continue
            case .away, .period: break
            case .yearMonthDay: word.date = on(number(2), number(3), number(1))
            case .numbers:
                let first = number(1)
                let second = number(3)
                let third = number(4)
                let year = cal.component(.year, from: base)
                let near = (year - 1...year + 1).map { $0 % 100 }
                if third < 100, near.contains(first), second <= 12 {
                    word.date = on(second, third, 2000 + first)
                } else if third >= 2000 || near.contains(third) {
                    let dayFirst = first > 12 || (second <= 12 && m[2] != "/")
                    word.date = on(
                        dayFirst ? second : first, dayFirst ? first : second, third < 100 ? 2000 + third : third)
                }
            case .monthDay:
                let year = ["내년": 1, "올해": 0, "작년": -1][m[1]].map { cal.component(.year, from: base) + $0 }
                word.date = on(number(2), number(3), year)
            case .dottedDay: word.date = on(number(1), number(2))
            case .slashDay: word.date = number(1) > 12 ? on(number(2), number(1)) : on(number(1), number(2))
            case .englishMonthDay: word.date = on(monthIndex(m[1]), number(2), Int(m[3]))
            case .englishDayMonth: word.date = on(monthIndex(m[2]), number(1), Int(m[3]))
            case .dayOfOtherMonth: word.date = inMonth(m[1].hasPrefix("이") ? 0 : 1, number(2))
            case .englishDayOfOtherMonth: word.date = inMonth(m[2].lowercased() == "next" ? 1 : 0, number(1))
            case .englishOtherMonthDay: word.date = inMonth(m[1].lowercased() == "next" ? 1 : 0, number(2))
            case .offset:
                let name = m[0].lowercased()
                word.date = after(name == "글피" ? 3 : name.hasSuffix("모레") || name.contains("after") ? 2 : 1)
            case .weekday:
                let weekday = m[4].first.flatMap { Array("월화수목금토일").firstIndex(of: $0) } ?? 0
                let which = m[1] + m[2] + m[3]
                if which.isEmpty { word.weekday = weekday } else { word.date = inWeek(weekday, weekOffset(which)) }
                word.aside = weekOffset(which) < 0
            case .englishWeekday, .shortWeekday:
                let weekday = weekdayNames.firstIndex(of: m[2].lowercased()) ?? 0
                let week = weekOffset(m[1])
                if m[1].isEmpty {
                    word.weekday = weekday
                } else {
                    word.date = week == 0 ? upcoming(weekday) : inWeek(weekday, week)
                }
                word.aside = week < 0
            case .markedWeekday: word.weekday = Array("월화수목금토일").firstIndex(of: Character(m[1]))
            case .weekend, .englishWeekend, .week, .shortWeek, .englishWeek:
                word.week = weekOffset(m[1])
                word.weekend = form == .weekend || form == .englishWeekend
                word.aside = weekOffset(m[1]) < 0 || (word.weekend && !stands())
            case .weekAfterNext: word.week = 2
            case .dayOfMonth, .ordinal:
                word.date = (0...2).lazy.compactMap { inMonth($0, number(1)) }.first { $0 >= today }
            case .today: word.date = today
            case .past: word.aside = true
            case .dayName: word.aside = !stands()
            }
            words.append(word)
        }

        var joined = [DayWord]()
        func between(_ a: DayWord, _ b: DayWord) -> String {
            whole.substring(
                with: NSRange(location: NSMaxRange(a.range), length: max(0, b.range.location - NSMaxRange(a.range))))
        }
        func together(_ gap: String, _ most: Int) -> Bool {
            gap.count <= most && !gap.contains { ".!?\n".contains($0) }
        }
        for var word in words {
            if let last = joined.last {
                let gap = between(last, word)
                if let weekday = word.weekday, let week = last.week(for: weekday), together(gap, 16) {
                    word.date = inWeek(weekday, week)
                    word.weekday = nil
                    word.aside = week < 0
                    if !gap.allSatisfy(\.isWhitespace) { word.parts = [last.range, word.range] }
                    word.range = NSUnionRange(last.range, word.range)
                    joined.removeLast()
                } else if let weekday = last.weekday, let week = word.week(for: weekday),
                    gap.range(of: #"^[\s,]*(?:of\s+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
                {
                    word.date = inWeek(weekday, week)
                    word.week = nil
                    word.aside = week < 0
                    word.range = NSUnionRange(last.range, word.range)
                    joined.removeLast()
                } else if gap.range(of: #"^[\s,()]*$"#, options: .regularExpression) != nil,
                    let date = last.date ?? word.date, let weekday = last.weekday ?? word.weekday,
                    (cal.component(.weekday, from: date) + 5) % 7 == weekday
                {
                    word.date = date
                    word.weekday = nil
                    word.range = NSUnionRange(last.range, word.range)
                    joined.removeLast()
                }
            }
            joined.append(word)
        }
        for i in joined.indices {
            if let weekday = joined[i].weekday { joined[i].date = upcoming(weekday) }
            let rest = whole.substring(from: NSMaxRange(joined[i].range))
            let head = whole.substring(to: joined[i].range.location)
            let gap = i + 1 < joined.count ? between(joined[i], joined[i + 1]) : ""
            if rest.range(of: #"^\s*(?:은|는|이|가)?\s*(?:말고|아니고|아니라|대신)"#, options: .regularExpression) != nil
                || gap.range(of: #"^[^.!?\n]{0,16}(?:말고|아니고|아니라)\s*$"#, options: .regularExpression) != nil
                || head.range(
                    of: #"\b(?:instead\s+of|rather\s+than|not)\s+(?:on\s+)?$"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
            {
                joined[i].replaced = joined[i].date
                joined[i].date = nil
                joined[i].aside = true
            }
        }
        return joined
    }

    private static func written(_ text: String, base: Date, calendar: Calendar, changed: Bool, keeping: Date? = nil)
        -> Written
    {
        let words = dayWords(text, base: base, calendar: calendar)
        if words.isEmpty { return .none }
        if changed {
            if let last = words.last(where: { !$0.aside }) { return last.date.map(Written.on) ?? .unread }
            return keeping == nil ? .unread : .none
        }
        return words.lazy.compactMap(\.date).first.map(Written.on) ?? .unread
    }

    public static func writtenDay(_ text: String, base: Date, calendar: Calendar = .current, changed: Bool = false)
        -> Date?
    {
        if case .on(let date) = written(text, base: base, calendar: calendar, changed: changed) { return date }
        return nil
    }

    public static func writtenDays(_ text: String, base: Date, calendar: Calendar = .current) -> [Date] {
        dayWords(text, base: base, calendar: calendar).compactMap(\.date)
    }

    public static func replacedDays(_ text: String, base: Date, calendar: Calendar = .current) -> [Date] {
        dayWords(text, base: base, calendar: calendar).compactMap(\.replaced)
    }

    public static func withoutSchedule(_ text: String, base: Date, calendar: Calendar = .current) -> String {
        let rest = NSMutableString(string: text)
        for span in readClocks(text).spans.reversed() {
            let bare = rest.substring(with: span.range).lowercased().hasPrefix("at ")
            rest.replaceCharacters(in: span.range, with: bare ? "at \u{1}" : "\u{1}")
        }
        for word in dayWords(rest as String, base: base, calendar: calendar).reversed() where word.date != nil {
            for part in (word.parts.isEmpty ? [word.range] : word.parts).reversed() {
                rest.replaceCharacters(in: part, with: "\u{1}")
            }
        }
        let period = #"\b(?:(?:in\s+the|this)\s+)?(?:morning|afternoon|evening|night)\b"#
        let time = #"(?i)(?:\#(period)\s+)?(?:\b(?:at|on|by)\s*)?\x01(?:가|에|까지|부터)?(?:\s+(?:at\s+)?\#(period))?"#
        return (rest as String).replacingOccurrences(of: time, with: " ", options: .regularExpression)
    }

    public static func needsTime(_ text: String, base: Date, calendar: Calendar = .current) -> Bool {
        let times = readClocks(text)
        if times.unread { return true }
        if case .unread = written(text, base: base, calendar: calendar, changed: false) { return !times.spans.isEmpty }
        return false
    }

    public struct Clock: Equatable, Sendable {
        public var hour: Int
        public var minute: Int
        public var explicit: Bool
        fileprivate var guessed = false
        fileprivate var nextDay = false
        fileprivate var passedOver = false

        public func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
            let h = calendar.component(.hour, from: date)
            let m = calendar.component(.minute, from: date)
            return m == minute && (h == hour || (!explicit && (hour + 12) % 24 == h))
        }
    }

    private static let meridiem = #"(am|pm|a\.m\.?|p\.m\.?)(?![a-z0-9_])"#

    public static let meridiemHourPattern = #"(?<![a-z0-9_:.])(\d{1,2})(?:\.?([0-5]\d))?\s*"# + meridiem

    private static let hourNumbers = [
        "한": 1, "두": 2, "세": 3, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7, "여덟": 8, "아홉": 9, "열": 10, "열한": 11, "열두": 12,
    ]
    private static let hourNames = "열한|열두|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열"

    public static let digitClockPattern = #"(?<!\d)(\d{1,2})(?::| : )(\d{2})(?!\d)"#

    public static let koreanHourPattern =
        #"(?<!\d)(?!한시(?:적|름|바삐|라도)|열시미|24\s*시[ \t]*+(?!까지|에|부터|전|후|이전|이후|마감|종료|입니다|이에요|[^ \t가-힣]|$))"#
        + #"(\d{1,2}|\#(hourNames))"#
        + #"(?:(?<=\d|(?:^|[^가-힣]|오전|오후|새벽|아침|점심|낮|저녁|밤|에|내일|오늘|요일)(?:\#(hourNames)))시(?!간|험|즌|리즈)"#
        + #"|\s*시(?=$|[^가-힣]|에|엔|부터|까지|쯤|경|께|반|정각|정도|이|인데|인가|인지|니까|였|랑|로|은|는|도|가|면|만|입니다|예요|전|후|넘|즈음|야|요|래|라|다|마다|보다))"#
        + #"(?:\s*(\d{1,2})\s*분|\s*(반))?"#

    public static let bareHourPattern =
        #"\bat\s+([01]?\d|2[0-3])(?=\s*(?:$|[.?!,](?!\d)|(?:today|tomorrow|tmrw?|tonight|at\s+night|on|this|next|in\s+the|o'?clock|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b))"#

    public static let relativePattern: String = {
        let minutes = #"\d{1,3}\s*(?:minutes?|mins?)"#
        let english =
            #"(?:(?:\d{1,3}|half\s+an|an?)\s*(?:hours?|hrs?)(?:\s+(?:(?:and\s+)?\#(minutes)|and\s+a\s+half))?|\#(minutes))"#
        return
            #"(?<!\d)(?:(?:\d{1,3}|(?<![가-힣])(?:\#(hourNames)))\s*시간\s*(?:\d{1,3}\s*분|반)?|\d{1,3}\s*분)\s*(?:쯤|정도)?\s*(?:뒤|후|있다가|이따가?)에?|\b(?:in\s+\#(english)|\#(english)\s+later)\b"#
    }()

    private enum ClockForm { case digits, hour, meridiem, named, bare }

    private static let clockForms: [(ClockForm, NSRegularExpression)] = {
        let boundary = #"(?:(?<![가-힣])|(?<=오늘|내일|모레|이따|금일|요일|\d일))"#
        let part = #"(?:(?:\#(boundary))(오전|오후|새벽|아침|점심|낮|저녁|밤)에?)?\s*"#
        return compiled([
            (.digits, part + digitClockPattern + #"(?:\s*\#(meridiem))?"#),
            (.hour, part + koreanHourPattern),
            (.meridiem, meridiemHourPattern),
            (
                .named,
                #"\#(boundary)(?:자정|정오)(?=$|[^가-힣]|에|엔|까지|부터|쯤|경|께|무렵|즈음|전|후|이|가|은|는|을|를|도|으로|로|넘)|\bmidnight\b|\bnoon\b"#
            ),
            (.bare, bareHourPattern),
        ])
    }()

    private static func englishHalf(_ range: NSRange, in text: NSString) -> String? {
        let half = "(morning|afternoon|evening|night|tonight)"
        let before = text.substring(to: range.location)
        let after = text.substring(from: NSMaxRange(range))
        let found =
            groups(#"\b\#(half)\b[\s,]*(?:(?:at|around|about|by|from|until|till)\s*)?$"#, before).last
            ?? groups(
                #"^\s*(?:o'?clock)?\s*(?:(?:in\s+the|at|this|on|today|tomorrow|tmrw?|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\s+)*\#(half)\b"#,
                after
            ).first
        return found?[1].lowercased()
    }

    private static func startsTheDay(after clock: NSRange, in text: NSString) -> Bool {
        text.substring(from: NSMaxRange(clock)).range(
            of: #"^\s*(?:까지|에|엔|쯤)?\s*(?:등교|등원|출근|기상|일어나|조식)"#, options: .regularExpression) != nil
    }

    public static func clocks(_ text: String) -> [Clock] { readClocks(text).spans.map(\.clock) }

    public static func rangeEnd(_ text: String, start: Date, calendar cal: Calendar = .current) -> Date? {
        let spans = readClocks(text).spans
        guard let first = spans.firstIndex(where: { $0.clock.matches(start, calendar: cal) }), first + 1 < spans.count
        else { return nil }
        let from = NSMaxRange(spans[first].range)
        let end = spans[first + 1]
        let gap = (text as NSString).substring(with: NSRange(location: from, length: max(0, end.range.location - from)))
        guard
            gap.range(of: #"^\s*(?:부터|에서|[~〜～–-]|to|until|till)\s*$"#, options: [.regularExpression, .caseInsensitive])
                != nil
        else { return nil }
        let hours = end.clock.explicit ? [end.clock.hour] : [end.clock.hour % 12, end.clock.hour % 12 + 12]
        let day = cal.startOfDay(for: start)
        let ends = [0, 1].flatMap { offset in
            hours.compactMap { hour in
                cal.date(byAdding: .day, value: offset, to: day).flatMap {
                    cal.date(bySettingHour: hour, minute: end.clock.minute, second: 0, of: $0)
                }
            }
        }
        return ends.first { $0 > start }
    }

    private static func readClocks(_ text: String) -> (spans: [(range: NSRange, clock: Clock)], unread: Bool) {
        let late = ["오후", "저녁", "밤", "낮", "점심", "afternoon", "evening", "night", "tonight"]
        let early = ["오전", "새벽", "morning"]
        let night = ["밤", "night", "tonight"]
        let found = matches(clockForms, in: text)
        let wholeDay = found.contains {
            $0.form == .digits && ($0.fields[2].hasPrefix("0") || (Int($0.fields[2]) ?? 0) > 12)
        }
        var spans = found.compactMap { range, form, g -> (range: NSRange, clock: Clock)? in
            if form == .named {
                let noon = ["정오", "noon"].contains(g[0].lowercased())
                return (range, Clock(hour: noon ? 12 : 23, minute: noon ? 0 : 59, explicit: true))
            }
            if form == .meridiem {
                guard let h = Int(g[1]), (1...12).contains(h) else { return nil }
                let hour = h % 12 + (g[3].lowercased().hasPrefix("p") ? 12 : 0)
                return (
                    range,
                    Clock(
                        hour: hour, minute: Int(g[2]) ?? 0, explicit: true,
                        nextDay: hour <= 4 && night.contains(englishHalf(range, in: text as NSString) ?? ""))
                )
            }
            let suffix = form == .digits ? g[4].lowercased().replacingOccurrences(of: ".", with: "") : ""
            let digits = form == .bare ? g[1] : g[2]
            let named = form == .bare ? "" : g[1]
            let half = named.isEmpty ? englishHalf(range, in: text as NSString) ?? "" : named
            let period = suffix.isEmpty ? half : named
            guard var hour = Int(digits) ?? hourNumbers[digits], hour <= (period == "오전" || suffix == "am" ? 12 : 24)
            else { return nil }
            let minute = form == .bare ? 0 : Int(g[3]) ?? (g[4].isEmpty ? 0 : 30)
            guard minute < 60 else { return nil }
            if hour == 24 {
                return (
                    range,
                    Clock(
                        hour: minute == 0 ? 23 : 0, minute: minute == 0 ? 59 : minute, explicit: true,
                        nextDay: minute > 0)
                )
            }
            let exact = hour == 0 || hour > 12 || (form == .digits && wholeDay)
            let guessed = period.isEmpty && suffix.isEmpty && !exact && (1...11).contains(hour)
            let next = night.contains(half) && suffix != "pm" && (hour == 12 || hour <= 4)
            if next || (hour == 12 && (suffix == "am" || early.contains(period))) {
                hour %= 12
            } else if (late.contains(period) || suffix == "pm") && hour < 12
                && !(["낮", "점심"].contains(period) && hour == 11)
            {
                hour += 12
            } else if guessed && hour <= 8 && !(hour >= 5 && startsTheDay(after: range, in: text as NSString)) {
                hour += 12
            }
            return (
                range,
                Clock(
                    hour: hour, minute: minute, explicit: !period.isEmpty || !suffix.isEmpty || exact, guessed: guessed,
                    nextDay: next)
            )
        }
        for i in spans.indices { spans[i].clock.passedOver = isPassedOver(spans[i].range, in: text as NSString) }
        let invalid = found.contains { $0.form != .digits || !$0.fields[1].isEmpty || !$0.fields[4].isEmpty }
        let incomplete =
            spans.isEmpty && text.contains(":")
            && text.range(of: #"(?<!\d)(?!1\s*:\s*1(?!\d))[0-2]?\d\s*:\s*\d"#, options: .regularExpression) != nil
        return (spans, spans.isEmpty ? invalid || incomplete : spans.allSatisfy(\.clock.passedOver))
    }

    public static func dropSpeaker(_ text: String) -> (speaker: String?, rest: String) {
        guard let colon = text.firstIndex(of: ":") else { return (nil, text) }
        let name = text[..<colon].trimmingCharacters(in: .whitespaces)
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        let words: Set<String> = [
            "<제목", "공지", "안내", "일시", "장소", "시간", "마감", "http", "https",
            "re", "fwd", "fw", "reminder", "notice", "note", "subject", "due", "date", "time", "location", "alert",
            "update",
        ]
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
                if end, ch == "~" || ch == ",", continuesWhen(cur, String(chars[(i + 1)...])) { continue }
                if ch == ".", end, !digit {
                    let word = cur.dropLast().split { !$0.isLetter && $0 != "." }.last?.lowercased() ?? ""
                    let next = String(
                        chars[(i + 1)...].drop(while: \.isWhitespace).prefix { $0.isLetter || $0.isNumber }
                    ).lowercased()
                    if ["mr", "mrs", "dr"].contains(word) { continue }
                    if monthNames.contains(word) || word == "sept", next.first?.isNumber == true { continue }
                    if weekdayNames.contains(word) || ["tues", "thur", "thurs"].contains(word),
                        next.first?.isNumber == true
                            || ["at", "morning", "afternoon", "evening", "night", "noon"].contains(next)
                    {
                        continue
                    }
                    if word == "a.m" || word == "p.m", !["and", "then", "but"].contains(next),
                        chars[(i + 1)...].first(where: { !$0.isWhitespace })?.isLowercase == true
                            || weekdayNames.contains(String(next.prefix(3)))
                            || monthNames.contains(String(next.prefix(3)))
                    {
                        continue
                    }
                }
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

    private static func continuesWhen(_ head: String, _ rest: String) -> Bool {
        let month = "(?:\(monthNames.joined(separator: "|")))"
        let pattern: (head: String, rest: String)
        switch head.last {
        case "~": pattern = (#"(?:\d|시|분|반|일|\))\s*~$"#, #"^\s*(?:\d|오전|오후|새벽|아침|점심|낮|저녁|밤)"#)
        case ",":
            pattern = (
                #"\b(?:mon|tue|wed|thu|fri|sat|sun)(?:s|nes|rs?|ur)?(?:day)?\.?,$"#,
                #"^\s*(?:\#(month)[a-z]*\.?\s+\d|\d{1,2}(?:st|nd|rd|th)?\s+(?:of\s+)?\#(month))"#
            )
        default: return false
        }
        return !groups(pattern.head, head).isEmpty && !groups(pattern.rest, rest).isEmpty
    }

    public static func datedParts(_ text: String, base: Date, calendar: Calendar = .current) -> [String] {
        var dated = [String]()
        var day: String?
        for part in parts(text) {
            let words = dayWords(part, base: base, calendar: calendar)
            let timed = !clocks(part).isEmpty
            if !words.isEmpty {
                let known = words.contains { $0.date != nil }
                let elsewhere =
                    known
                    && (words.contains { $0.date == calendar.startOfDay(for: base) }
                        || part.range(
                            of: #"까지|\b(?:due|by|until|till|before)\b"#,
                            options: [.regularExpression, .caseInsensitive]) != nil)
                day = timed || elsewhere ? nil : part
            }
            if words.isEmpty, timed, let day {
                if dated.last == day { dated.removeLast() }
                dated.append(day + " " + part)
            } else if timed || words.contains(where: { $0.date != nil }) {
                dated.append(part)
            }
        }
        return dated.count > 1 ? Array(dated.prefix(4)) : []
    }

    public static func deadlineFocus(_ text: String) -> String {
        let whole = text as NSString
        let days = dayWords(text, base: Date(), calendar: .current).map(\.range)
        let until = whole.range(of: "까지")
        if until.location != NSNotFound {
            let named = days.filter { NSMaxRange($0) <= until.location }
            return named.count > 1 ? whole.substring(from: named[named.count - 1].location) : text
        }
        guard let first = days.first,
            let regex = try? NSRegularExpression(
                pattern: #"\b(?:due|by|until|till|before)\b"#, options: [.caseInsensitive])
        else { return text }
        for m in regex.matches(in: text, range: NSRange(location: 0, length: whole.length))
        where NSMaxRange(first) <= m.range.location && days.contains(where: { $0.location >= m.range.location }) {
            return whole.substring(from: m.range.location)
        }
        return text
    }

    public static func isOwnPromise(_ text: String) -> Bool {
        let promise = groups(#"([가-힣])게(?:요\b|(?=[ \t]*(?:$|[^가-힣 \t\d])))|[을를할쓸갈올낼줄릴울]게\b"#, text).contains { match in
            guard let syllable = match[1].unicodeScalars.first else { return true }
            return match[1] != "실" && (syllable.value - 0xAC00) % 28 == 8
        }
        return promise
            || (!groups(
                #"^\s*(?:(?:ok(?:ay)?|sure|yes|yeah|thanks|thank you)[,.!]?\s+)*(?:I['’]ll|I will|I['’]m going to|let me(?!\s+know))\b"#,
                text
            ).isEmpty
                && groups(#"\?|\b(?:can|could|would|will) you\b|\bplease\b|\byou (?:need|have) to\b"#, text).isEmpty)
    }

    public static func addressesAssistant(_ text: String) -> Bool {
        !groups(
            #"(?<![\p{L}\d])(?:AI\s*비서|비서는|어시스턴트|(?:AI|Dopp|assistant|GPT|Claude|Gemini|인공지능)(?:에게|한테|야|아|는|은|[,!:]))"#,
            text
        ).isEmpty
    }
}
