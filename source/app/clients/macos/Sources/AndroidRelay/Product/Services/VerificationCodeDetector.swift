import Foundation

enum VerificationCodeDetector {
    private enum LabelKind { case strong, proof, weak, refusal, contact, expiry, approval, pin }
    private struct Label {
        let range: NSRange
        let kind: LabelKind
        let mayStateItsTime: Bool
    }
    private enum Rank: Int { case elsewhere, sameSentence, bound }
    private struct Found {
        let value: String
        let rank: Rank
        let location: Int
        let end: Int
        let sentence: NSRange
        let namedBefore: Bool
    }
    private struct Sentence {
        let range: NSRange
        let labels: Range<Int>
        let completed: Bool
        let asksInput: Bool
        let mentionsSignIn: Bool
        let refusesWeak: Bool
    }
    private struct Tally {
        private var before = [0]
        init(_ marks: [Bool]) {
            before.reserveCapacity(marks.count + 1)
            var count = 0
            for mark in marks {
                if mark { count += 1 }
                before.append(count)
            }
        }
        subscript(_ range: NSRange) -> Int { before[NSMaxRange(range)] - before[range.location] }
    }

    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])(?:[A-Za-z]-)?([0-9]{3}[ -][0-9]{3}|[0-9]{4}[ -][0-9]{4}|[0-9]{4,8})(?![0-9A-Za-z])"#
    )
    private static let strong = try! NSRegularExpression(
        pattern: [
            #"인증\s*번호"#, #"인증\s*코드"#, #"인증\s*문자"#, #"본인\s*확인"#, #"일회용\s*비밀\s*번호"#, #"보안\s*코드"#,
            #"일회용\s*(?:번호|코드|암호)(?!표)"#, #"로그인\s*(?:번호|코드)(?!표)"#,
            #"[\[\(【]\s*인증\s*[\]\)】]"#, #"\bOTP\b"#, #"\bone[\s-]?time\s+pass(?:word|code)\b"#,
            #"\bverification\s+code\b"#,
            #"\bverify\s+code\b"#, #"\bsecurity\s+code\b"#, #"\blog[\s-]?in\s+code\b"#, #"\bsign[\s-]?in\s+code\b"#,
            #"\bauthentication\s+code\b"#, #"\bauth\s+code\b"#, #"\b2FA\s+code\b"#, #"\btwo[\s-]factor\s+code\b"#,
            #"認証\s*コード"#, #"認証\s*番号"#, #"ワンタイム\s*パスワード"#, #"验证码"#, #"驗證碼"#, #"认证码"#, #"認證碼"#,
            #"校验码"#, #"校驗碼"#, #"动态码"#, #"動態碼"#, #"动态密码"#, #"動態密碼"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let weak = try! NSRegularExpression(
        pattern: [
            #"확인\s*번호"#, #"확인\s*코드"#, #"確認\s*コード"#, #"確認\s*番号"#, #"确认码"#, #"確認碼"#,
            #"\bconfirmation\s+code\b"#, #"\bpass\s?code\b"#, #"\baccess\s+code\b"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let bareWord = try! NSRegularExpression(
        pattern: #"\bcode\b|\bverify\b|인증"#, options: .caseInsensitive)
    private static let gatheringWord = #"\s*(?:샷|방(?!법|식)|모임|챌린지|사진)"#
    private static let gathering = try! NSRegularExpression(pattern: "인증" + gatheringWord)
    private static let certificate = try! NSRegularExpression(pattern: #"인증서"#)
    private static let proof = try! NSRegularExpression(
        pattern: "인증(?!" + gatheringWord + #")|認証|\bverification\b"#, options: .caseInsensitive)
    private static let contact = try! NSRegularExpression(
        pattern: [
            #"고객\s*센터"#, #"대표\s*번호"#, #"상담"#, #"문의"#, #"전화"#, #"연락처"#, #"\bcall\b"#, #"\bphone\b"#, #"\btel\b"#,
            #"\bcontact\b"#, #"\bcustomer\s+(?:service|care|support)\b"#, #"\bhelpline\b"#, #"お問い合わせ"#, #"電話"#, #"客服"#,
            #"电话"#,
            #"(?:카드|\bcard)(?=\s*[\(\[]\s*[0-9]{4}\s*[\)\]])"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let approval = try! NSRegularExpression(
        pattern: #"승인\s*번호|\bapproval\s+(?:number|code)\b"#, options: .caseInsensitive)
    private static let pin = try! NSRegularExpression(pattern: #"\bPIN\b"#, options: .caseInsensitive)
    private static let refusal = try! NSRegularExpression(
        pattern: [
            #"주문"#, #"운송장"#, #"송장"#, #"배송"#, #"택배"#, #"예약"#, #"계좌"#, #"쿠폰"#, #"할인"#, #"초대"#, #"우편\s*번호"#,
            #"오류"#, #"에러"#, #"끝\s*자리"#,
            #"카드\s*번호"#, #"회원\s*번호"#, #"접수\s*번호"#, #"사업자"#, #"금액"#, #"가격"#, #"합계"#, #"잔액"#, #"포인트"#,
            #"일시불"#, #"할부"#, #"승인\s*완료"#, #"결제\s*완료"#,
            #"\border\b"#, #"\btracking\b"#, #"\bshipment\b"#, #"\bshipping\b"#, #"\bdelivery\s+(?:number|no)\b"#,
            #"\bparcel\b"#, #"\breservation\b"#, #"\bbooking\b"#, #"\baccount\s+(?:number|no)\b"#, #"\bacct\b"#,
            #"\bcoupon\b"#, #"\bpromo\b"#, #"\bdiscount\b"#, #"\bvoucher\b"#, #"\bgift\b"#, #"\binvite\b"#,
            #"\binvitation\b"#, #"\breferral\b"#, #"\bzip\b"#, #"\bpostal\b"#, #"\bpostcode\b"#, #"\berror\b"#,
            #"\breference\b"#, #"\bref\b"#, #"\bticket\b"#, #"\binvoice\b"#, #"\bcustomer\s+(?:number|id)\b"#,
            #"\bending\s+in\b"#, #"\bends\s+in\b"#, #"\blast\s+(?:4|four)\b"#, #"\bmember\b"#,
            #"\bprice\b"#, #"\btotal\b"#,
            #"\bamount\b"#, #"\bbalance\b"#, #"\bpoints\b"#, #"\bflight\b"#, #"\barea\s+code\b"#,
            #"\bcountry\s+code\b"#,
            #"\bQR\b"#,
            #"注文"#, #"配送"#, #"予約"#, #"口座"#, #"クーポン"#, #"割引"#, #"招待"#, #"郵便"#, #"エラー"#,
            #"末尾"#, #"カード番号"#, #"会員"#, #"合計"#, #"金額"#,
            #"订单"#, #"訂單"#, #"快递"#, #"快遞"#, #"运单"#, #"運單"#, #"物流"#, #"预约"#, #"預約"#, #"预订"#, #"預訂"#,
            #"账号"#, #"帳號"#, #"账户"#, #"帳戶"#, #"优惠"#, #"優惠"#, #"折扣"#, #"邀请"#, #"邀請"#, #"邮编"#, #"郵遞"#,
            #"错误"#, #"錯誤"#, #"尾号"#, #"尾號"#, #"卡号"#, #"卡號"#, #"會員"#, #"金额"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let expiry = try! NSRegularExpression(
        pattern: [
            #"유효\s*기간"#, #"만료"#, #"\bvalid\s+(?:until|till|thru|through)\b"#, #"\bexpires?\b"#, #"\bexpiry\b"#,
            #"有効期限"#, #"有效期"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let completed = try! NSRegularExpression(
        pattern: [
            #"완료\s*되었"#, #"완료\s*됐"#, #"승인\s*되었"#, #"결제\s*되었"#, #"\bwas\s+approved\b"#, #"\bhas\s+been\s+approved\b"#,
            #"\bhas\s+been\s+completed\b"#, #"\bhas\s+been\s+charged\b"#, #"完了しました"#, #"已完成"#, #"支付成功"#, #"付款成功"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let inputVerb = try! NSRegularExpression(
        pattern: #"입력|\benter\b|入力|输入|輸入"#, options: .caseInsensitive)
    private static let signIn = try! NSRegularExpression(
        pattern: #"\blog[\s-]?in\b|\bsign[\s-]?in\b|로그인|ログイン|登录|登入|登錄"#, options: .caseInsensitive)
    private static let otherName = try! NSRegularExpression(
        pattern: [
            #"(?:요청|거래|주문|예약|운?송장|배송|접수|문의|회원|계좌|카드|처리|신청|조회|참조|관리|고객|일련|추적|세션|티켓|민원|결제|이체|전표|계약|등록)\s*(?:번호|ID|아이디)"#,
            #"\b(?:request|transaction|txn|order|booking|reservation|tracking|delivery|reference|account|card|trace|case|session|inquiry|enquiry|application|receipt|customer|client|user|serial)\s*(?:id|number|no)\b"#,
            #"(?:受付|取引|注文|予約|配送|口座|照会|申込|申請|依頼|処理|管理|参照|整理|お客様|リクエスト)\s*(?:番号|ID)"#,
            #"(?:请求|請求|交易|订单|訂單|预约|預約|运单|運單|账户|帳戶|受理|申请|申請|查询|查詢|参考|參考|业务|業務|客户|客戶|流水|序列)\s*(?:号码?|號碼?|编号|編號|单号|單號|ID)"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let identifierAfterName = try! NSRegularExpression(
        pattern: #"\s*(?:[:：=#]\s*[A-Za-z0-9*]|[A-Za-z_*-]+[0-9*])"#)
    private static let timeOrLength = try! NSRegularExpression(
        pattern:
            #"(?<![0-9])[0-9]++(?:\s*+(?:시간|분|초|(?:hours?|hrs?|minutes?|mins?|seconds?|secs?)\b|小时|小時|時間|分|秒)|[\s-]*+(?:자리|digits?\b|桁|位))"#,
        options: .caseInsensitive)
    private static let length = try! NSRegularExpression(
        pattern: #"(?<![0-9])[0-9]++[\s-]*+(?:자리|digits?\b|桁|位)"#, options: .caseInsensitive)
    private static let sentenceEnd = CharacterSet(charactersIn: ".!?\n。！？")
    private static let fillers: Set<String> = [
        "is", "are", "was", "your", "the", "a", "an", "my", "here", "here's", "it's", "use",
        "는", "은", "이", "가", "을", "를", "의", "로", "으로", "란", "입니다", "이에요", "예요",
        "は", "が", "の", "を", "为", "為", "是", "您的", "你的", "的", "为您的", "為您的",
    ]
    private static let fillerSeparators = CharacterSet.whitespaces
        .union(CharacterSet(charactersIn: ":：[]()【】「」『』<>\"'=-–,，、"))
    private static let maximumDistance = 24
    private static let units = ["원", "円", "元", "USD", "KRW", "JPY", "CNY", "EUR", "won", "dollars", "달러", "위안", "%"]
    private static let longestUnit = units.map(\.utf16.count).max()!

    static func codes(in text: String) -> [String] {
        var seen = Set<String>()
        return surest(scan(normalized(text))).map(\.value).filter { seen.insert($0).inserted }
    }

    static func best(in text: String) -> String? { onlyCode(scan(normalized(text))) }

    static func best(title: String, body: String) -> String? {
        let title = normalized(title)
        let body = normalized(body)
        let bodyNumbers = scan(body)
        let titleNumbers = scan(title)
        if !bodyNumbers.isEmpty {
            guard let code = onlyCode(bodyNumbers) else { return nil }
            return titleNumbers.isEmpty || onlyCode(titleNumbers) == code ? code : nil
        }
        if !titleNumbers.isEmpty { return onlyCode(titleNumbers) }
        if isCodeAlone(body) {
            let name = gathering.stringByReplacingMatches(
                in: title, range: NSRange(location: 0, length: (title as NSString).length), withTemplate: "")
            return onlyCode(scan(name + ": " + body))
        }
        guard title.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789")) == nil,
            labels(in: title).contains(where: { $0.kind == .strong })
        else { return nil }
        return onlyCode(scan(title + ": " + body))
    }

    private static func onlyCode(_ numbers: [Found]) -> String? {
        let found = surest(numbers)
        guard let first = found.first, found.allSatisfy({ $0.value == first.value }) else { return nil }
        let another = numbers.contains { other in
            other.value != first.value && other.value.count == first.value.count
                && NSEqualRanges(other.sentence, first.sentence)
                && other.location > first.location
        }
        return another ? nil : first.value
    }

    private static func surest(_ found: [Found]) -> [Found] {
        guard let top = found.map(\.rank.rawValue).max() else { return [] }
        return found.filter { $0.rank.rawValue == top }
    }

    private static func isCodeAlone(_ body: String) -> Bool {
        let source = body as NSString
        guard let code = candidate.firstMatch(in: body, range: NSRange(location: 0, length: source.length)) else {
            return false
        }
        return source.replacingCharacters(in: code.range, with: "").rangeOfCharacter(from: .alphanumerics) == nil
    }

    private static func normalized(_ text: String) -> String {
        let wide: ClosedRange<UInt32> = 0xFF10...0xFF19
        guard text.unicodeScalars.contains(where: { wide.contains($0.value) }) else { return text }
        return String(
            String.UnicodeScalarView(
                text.unicodeScalars.map { scalar in
                    wide.contains(scalar.value) ? Unicode.Scalar(scalar.value - 0xFF10 + 0x30)! : scalar
                }))
    }

    private static func labels(in text: String) -> [Label] {
        let range = NSRange(location: 0, length: (text as NSString).length)
        var taken = [Bool](repeating: false, count: range.length)
        var all: [Label] = []
        for (expression, kind, mayStateItsTime) in [
            (refusal, LabelKind.refusal, true), (contact, .contact, false), (expiry, .expiry, false),
            (strong, .strong, false),
            (approval, .approval, true), (pin, .pin, true), (certificate, .proof, false), (proof, .proof, true),
            (weak, .weak, true),
            (bareWord, .weak, false),
        ] {
            for match in expression.matches(in: text, range: range) {
                let units = match.range.location..<NSMaxRange(match.range)
                guard !taken[units].contains(true) else { continue }
                for unit in units { taken[unit] = true }
                all.append(Label(range: match.range, kind: kind, mayStateItsTime: mayStateItsTime))
            }
        }
        return all.sorted { $0.range.location < $1.range.location }
    }

    private static func sentence(around range: NSRange, in source: NSString) -> NSRange {
        var start = range.location
        while start > 0, !isSentenceEnd(source.character(at: start - 1)) { start -= 1 }
        var end = NSMaxRange(range)
        while end < source.length, !isSentenceEnd(source.character(at: end)) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func isSentenceEnd(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return sentenceEnd.contains(scalar)
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func scan(_ message: String) -> [Found] {
        let source = NSString(string: message)
        let text = source as String
        let all = NSRange(location: 0, length: source.length)
        let numbers = candidate.matches(in: text, range: all)
        let labels = numbers.isEmpty ? [] : labels(in: text)
        guard !labels.isEmpty else { return [] }
        let strongLabels = labels.indices.filter { labels[$0].kind == .strong }
        let digitMarks = text.unicodeScalars.reduce(into: [Bool]()) { marks, scalar in
            let isDigit = CharacterSet.decimalDigits.contains(scalar)
            for _ in 0..<UTF16.width(scalar) { marks.append(isDigit) }
        }
        let digits = Tally(digitMarks)
        func marks(_ expression: NSRegularExpression) -> [Bool] {
            expression.matches(in: text, range: all).reduce(into: [Bool](repeating: false, count: all.length)) {
                marks, match in
                for unit in match.range.location..<NSMaxRange(match.range) { marks[unit] = true }
            }
        }
        lazy var timeMarks = marks(timeOrLength)
        lazy var times = Tally(timeMarks)
        lazy var digitsBesideTimes = Tally(zip(digitMarks, timeMarks).map { $0 && !$1 })
        lazy var digitsBesideLengths = Tally(zip(digitMarks, marks(length)).map { $0 && !$1 })
        func onlyFiller(_ gap: NSRange) -> Bool {
            if digits[gap] == 0 { return isFiller(source.substring(with: gap)) }
            guard gap.length <= maximumDistance, digitsBesideTimes[gap] == 0 else { return false }
            return isFiller(
                timeOrLength.stringByReplacingMatches(
                    in: source.substring(with: gap),
                    range: NSRange(location: 0, length: gap.length), withTemplate: " "))
        }

        func isFollowedByANumber(_ name: NSRange) -> Bool {
            let end = NSMaxRange(name)
            var index = end
            while index < all.length, index - end <= maximumDistance, !digitMarks[index] { index += 1 }
            return index < all.length && digitMarks[index]
                && isFiller(source.substring(with: NSRange(location: end, length: index - end)))
        }

        var found: [Found] = []
        var current: Sentence?
        var next = 0
        var nextStrong = 0
        for match in numbers {
            let whole = match.range
            let end = NSMaxRange(whole)
            let written = source.substring(with: match.range(at: 1))
            let value = written.filter(\.isASCII).filter(\.isNumber)
            guard neighboursAllow(whole, digits: match.range(at: 1), in: source), plausible(value, digits: written)
            else { continue }
            let sentence: Sentence
            if let current, whole.location < NSMaxRange(current.range) {
                sentence = current
            } else {
                sentence = readSentence(
                    around: whole, in: source, labels: labels, from: current?.labels.upperBound ?? 0)
                current = sentence
            }
            if sentence.completed { continue }
            while next < labels.count, labels[next].range.location < whole.location { next += 1 }
            while nextStrong < strongLabels.count, strongLabels[nextStrong] < next { nextStrong += 1 }

            func gap(_ index: Int) -> NSRange {
                let label = labels[index].range
                return index < next
                    ? NSRange(location: NSMaxRange(label), length: whole.location - NSMaxRange(label))
                    : NSRange(location: end, length: label.location - end)
            }
            func reaches(_ index: Int) -> Bool {
                let label = labels[index]
                let gap = gap(index)
                let before = index < next
                switch label.kind {
                case .strong: return true
                default:
                    if before, label.mayStateItsTime, digits[gap] > 0 {
                        return gap.length - times[gap] <= maximumDistance && digitsBesideTimes[gap] == 0
                    }
                    if before, label.kind == .weak, digits[gap] > 0 {
                        return gap.length <= maximumDistance && digitsBesideLengths[gap] == 0
                    }
                    guard gap.length <= maximumDistance, digits[gap] == 0 else { return false }
                    if !before, [.contact, .refusal, .expiry].contains(label.kind), isFollowedByANumber(label.range) {
                        return false
                    }
                    guard !before, label.kind == .weak else { return true }
                    let between = source.substring(with: gap)
                    guard between.contains(",") else { return true }
                    let name = source.substring(with: label.range)
                    guard matches(weak, name) || (name.lowercased() == "code" && between.lowercased().contains("your"))
                    else { return false }
                    var start = sentence.range.location
                    if let previous = found.last, previous.rank == .bound { start = max(start, previous.end) }
                    return isFiller(between) && onlyFiller(NSRange(location: start, length: whole.location - start))
                }
            }
            let before = sentence.labels.clamped(to: 0..<next)
            let after = sentence.labels.clamped(to: next..<labels.count)
            let preceding =
                before.suffix(maximumDistance + 1).last(where: reaches)
                ?? strongLabels.prefix(nextStrong).last.flatMap { before.contains($0) ? $0 : nil }
            let following =
                after.prefix(maximumDistance + 1).first(where: reaches)
                ?? strongLabels.dropFirst(nextStrong).first.flatMap { after.contains($0) ? $0 : nil }
            func add(_ rank: Rank, namedBefore: Bool = false) {
                found.append(
                    Found(
                        value: value, rank: rank, location: whole.location, end: end, sentence: sentence.range,
                        namedBefore: namedBefore))
            }
            guard let nearest = preceding ?? following else {
                if !strongLabels.isEmpty,
                    sentence.asksInput || standsAlone(whole, in: sentence.range, onlyFiller: onlyFiller)
                {
                    add(.elsewhere)
                }
                continue
            }
            var governing = nearest
            var bound = onlyFiller(gap(nearest))
            if preceding != nil, !bound, let following, onlyFiller(gap(following)) {
                governing = following
                bound = true
            }
            let kind: LabelKind
            switch labels[governing].kind {
            case .approval: kind = sentence.asksInput ? .strong : .refusal
            case .pin: kind = sentence.mentionsSignIn ? .strong : .refusal
            default: kind = labels[governing].kind
            }
            guard [.strong, .proof, .weak].contains(kind) else { continue }
            if kind != .strong, refusedBefore(governing, labels: labels, in: source) { continue }
            if kind == .weak, sentence.refusesWeak { continue }
            add(bound ? .bound : .sameSentence, namedBefore: governing < next && (bound || digits[gap(governing)] == 0))
        }
        guard !found.isEmpty else { return [] }

        let otherNames = otherName.matches(in: text, range: all).map(\.range)
        var passed = 0
        var kept: [Found] = []
        var beforeAnotherName: [Found] = []
        for number in found {
            while passed < otherNames.count, NSMaxRange(otherNames[passed]) <= number.location { passed += 1 }
            if passed > 0, otherNames[passed - 1].location >= number.sentence.location {
                let end = NSMaxRange(otherNames[passed - 1])
                if onlyFiller(NSRange(location: end, length: number.location - end)) { continue }
            }
            guard passed < otherNames.count, NSMaxRange(otherNames[passed]) <= NSMaxRange(number.sentence) else {
                kept.append(number)
                continue
            }
            let name = otherNames[passed]
            let gap = NSRange(location: number.end, length: name.location - number.end)
            let tail = NSRange(location: NSMaxRange(name), length: NSMaxRange(number.sentence) - NSMaxRange(name))
            if !onlyFiller(gap) || isFollowedByANumber(name)
                || identifierAfterName.firstMatch(in: text, options: .anchored, range: tail) != nil
            {
                kept.append(number)
            } else if number.namedBefore {
                beforeAnotherName.append(number)
            }
        }
        let surestKept = kept.map(\.rank.rawValue).max() ?? -1
        return beforeAnotherName.contains { $0.rank.rawValue > surestKept } ? beforeAnotherName : kept
    }

    private static func readSentence(around number: NSRange, in source: NSString, labels: [Label], from start: Int)
        -> Sentence
    {
        let range = sentence(around: number, in: source)
        let text = source.substring(with: range)
        var lower = start
        while lower < labels.count, labels[lower].range.location < range.location { lower += 1 }
        var upper = lower
        while upper < labels.count, NSMaxRange(labels[upper].range) <= NSMaxRange(range) { upper += 1 }
        return Sentence(
            range: range, labels: lower..<upper, completed: matches(completed, text),
            asksInput: matches(inputVerb, text),
            mentionsSignIn: labels[lower..<upper].contains { $0.kind == .pin } && matches(signIn, text),
            refusesWeak: text.contains("%") || labels[lower..<upper].contains { $0.kind == .refusal })
    }

    private static func standsAlone(_ code: NSRange, in sentence: NSRange, onlyFiller: (NSRange) -> Bool) -> Bool {
        onlyFiller(NSRange(location: sentence.location, length: code.location - sentence.location))
            && onlyFiller(NSRange(location: NSMaxRange(code), length: NSMaxRange(sentence) - NSMaxRange(code)))
    }

    private static func refusedBefore(_ cue: Int, labels: [Label], in source: NSString) -> Bool {
        guard cue > 0, [.refusal, .expiry].contains(labels[cue - 1].kind) else { return false }
        let end = NSMaxRange(labels[cue - 1].range)
        let gap = labels[cue].range.location - end
        return gap <= 3
            && source.substring(with: NSRange(location: end, length: gap)).trimmingCharacters(in: fillerSeparators)
                .isEmpty
    }

    private static func isFiller(_ between: String) -> Bool {
        between.components(separatedBy: fillerSeparators).allSatisfy { $0.isEmpty || fillers.contains($0.lowercased()) }
    }

    private static func neighboursAllow(_ whole: NSRange, digits: NSRange, in source: NSString) -> Bool {
        let start = whole.location
        let end = NSMaxRange(whole)
        let before = start > 0 ? source.substring(with: NSRange(location: start - 1, length: 1)) : ""
        let beforeBefore = start > 1 ? source.substring(with: NSRange(location: start - 2, length: 1)) : ""
        let after = end < source.length ? source.substring(with: NSRange(location: end, length: 1)) : ""
        let afterAfter = end + 1 < source.length ? source.substring(with: NSRange(location: end + 1, length: 1)) : ""
        if before == ",", digitRun(endingAt: start - 1, in: source) > 0 { return false }
        if after == ",", digitRun(startingAt: end + 1, in: source) > 0 { return false }
        if whole.location == digits.location,
            ["-", "+", "/", "#", "*", "$", "€", "£", "¥", "₩", "@", "№", "~"].contains(before)
        {
            return false
        }
        if before == ".", beforeBefore.rangeOfCharacter(from: .alphanumerics) != nil { return false }
        if [
            "-", "/", "%", "원", "円", "元", "₩", "년", "年", "월", "月", "일", "日", "시", "時", "분", "分", "초", "秒", "개", "명",
            "건", "회", "호", "층", "x", "×",
        ].contains(after) {
            return false
        }
        if [".", ":", "：", "'", "’"].contains(after), afterAfter.rangeOfCharacter(from: .decimalDigits) != nil {
            return false
        }
        if [" ", "-"].contains(before), digitRun(endingAt: start - 1, in: source) >= 2 { return false }
        if [" ", "-"].contains(after), digitRun(startingAt: end + 1, in: source) >= 3 { return false }
        if after == " " {
            var start = end
            while start < source.length, let scalar = Unicode.Scalar(source.character(at: start)),
                CharacterSet.whitespaces.contains(scalar)
            { start += 1 }
            let rest = source.substring(with: NSRange(location: start, length: min(longestUnit, source.length - start)))
            if units.contains(where: { rest.hasPrefix($0) }) { return false }
        }
        return true
    }

    private static func digitRun(endingAt end: Int, in source: NSString) -> Int {
        var index = end
        var count = 0
        while index > 0, isDigit(source.character(at: index - 1)) {
            index -= 1
            count += 1
        }
        return count
    }

    private static func digitRun(startingAt start: Int, in source: NSString) -> Int {
        var index = start
        var count = 0
        while index < source.length, isDigit(source.character(at: index)) {
            index += 1
            count += 1
        }
        return count
    }

    private static func isDigit(_ unit: unichar) -> Bool { unit >= 0x30 && unit <= 0x39 }

    private static func plausible(_ value: String, digits: String) -> Bool {
        if value.count == 8 {
            let year = Int(value.prefix(4)) ?? 0
            let month = Int(value.dropFirst(4).prefix(2)) ?? 0
            let day = Int(value.suffix(2)) ?? 0
            if (1900...2099).contains(year), (1...12).contains(month), (1...31).contains(day) { return false }
            if digits.count == 9, let first = Int(value.prefix(2)), [15, 16, 18].contains(first) { return false }
        }
        return true
    }
}
