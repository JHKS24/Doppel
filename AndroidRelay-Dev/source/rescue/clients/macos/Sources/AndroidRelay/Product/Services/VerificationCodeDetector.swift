import Foundation

enum VerificationCodeDetector {
    private enum LabelKind { case strong, weak, refusal, expiry, approval, pin }
    private struct Label {
        let range: NSRange
        let kind: LabelKind
    }
    private struct Found {
        let value: String
        let bound: Bool
        let sentence: NSRange
        let labelled: Bool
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
            #"확인\s*번호"#, #"확인\s*코드"#, #"인증"#, #"確認\s*コード"#, #"確認\s*番号"#, #"認証"#, #"确认码"#, #"確認碼"#,
            #"\bconfirmation\s+code\b"#, #"\bpass\s?code\b"#, #"\baccess\s+code\b"#, #"\bcode\b"#, #"\bverification\b"#,
            #"\bverify\b"#,
        ].joined(separator: "|"), options: .caseInsensitive)
    private static let approval = try! NSRegularExpression(
        pattern: #"승인\s*번호|\bapproval\s+(?:number|code)\b"#, options: .caseInsensitive)
    private static let pin = try! NSRegularExpression(pattern: #"\bPIN\b"#, options: .caseInsensitive)
    private static let refusal = try! NSRegularExpression(
        pattern: [
            #"주문"#, #"운송장"#, #"송장"#, #"배송"#, #"택배"#, #"예약"#, #"계좌"#, #"쿠폰"#, #"할인"#, #"초대"#, #"우편\s*번호"#,
            #"오류"#, #"에러"#, #"고객\s*센터"#, #"대표\s*번호"#, #"상담"#, #"문의"#, #"전화"#, #"연락처"#, #"끝\s*자리"#,
            #"카드\s*번호"#, #"회원\s*번호"#, #"접수\s*번호"#, #"사업자"#, #"금액"#, #"가격"#, #"합계"#, #"잔액"#, #"포인트"#,
            #"일시불"#, #"할부"#, #"승인\s*완료"#, #"결제\s*완료"#,
            #"\border\b"#, #"\btracking\b"#, #"\bshipment\b"#, #"\bshipping\b"#, #"\bdelivery\s+(?:number|no)\b"#,
            #"\bparcel\b"#, #"\breservation\b"#, #"\bbooking\b"#, #"\baccount\s+(?:number|no)\b"#, #"\bacct\b"#,
            #"\bcoupon\b"#, #"\bpromo\b"#, #"\bdiscount\b"#, #"\bvoucher\b"#, #"\bgift\b"#, #"\binvite\b"#,
            #"\binvitation\b"#, #"\breferral\b"#, #"\bzip\b"#, #"\bpostal\b"#, #"\bpostcode\b"#, #"\berror\b"#,
            #"\breference\b"#, #"\bref\b"#, #"\bticket\b"#, #"\binvoice\b"#, #"\bcall\b"#, #"\bphone\b"#, #"\btel\b"#,
            #"\bcontact\b"#, #"\bcustomer\s+(?:service|care|support|number|id)\b"#, #"\bhelpline\b"#,
            #"\bending\s+in\b"#, #"\bends\s+in\b"#, #"\blast\s+(?:4|four)\b"#, #"\bmember\b"#,
            #"\bprice\b"#, #"\btotal\b"#,
            #"\bamount\b"#, #"\bbalance\b"#, #"\bpoints\b"#, #"\bflight\b"#, #"\barea\s+code\b"#,
            #"\bcountry\s+code\b"#,
            #"\bQR\b"#,
            #"注文"#, #"配送"#, #"お問い合わせ"#, #"予約"#, #"口座"#, #"クーポン"#, #"割引"#, #"招待"#, #"郵便"#, #"エラー"#,
            #"電話"#, #"末尾"#, #"カード番号"#, #"会員"#, #"合計"#, #"金額"#,
            #"订单"#, #"訂單"#, #"快递"#, #"快遞"#, #"运单"#, #"運單"#, #"物流"#, #"预约"#, #"預約"#, #"预订"#, #"預訂"#,
            #"账号"#, #"帳號"#, #"账户"#, #"帳戶"#, #"优惠"#, #"優惠"#, #"折扣"#, #"邀请"#, #"邀請"#, #"邮编"#, #"郵遞"#,
            #"错误"#, #"錯誤"#, #"客服"#, #"电话"#, #"尾号"#, #"尾號"#, #"卡号"#, #"卡號"#, #"會員"#, #"金额"#,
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
    private static let sentenceEnd = CharacterSet(charactersIn: ".!?\n。！？")
    private static let fillers: Set<String> = [
        "is", "are", "was", "your", "the", "a", "an", "my", "here", "here's", "it's", "use",
        "는", "은", "이", "가", "을", "를", "의", "로", "으로", "란", "입니다", "이에요", "예요",
        "は", "が", "の", "を", "为", "為", "是", "您的", "你的", "的", "为您的", "為您的",
    ]
    private static let fillerSeparators = CharacterSet.whitespaces
        .union(CharacterSet(charactersIn: ":：[]()【】「」『』<>\"'=-–,，、"))
    private static let maximumDistance = 24

    static func codes(in text: String) -> [String] {
        var values: [String] = []
        for found in scan(text) where found.labelled && !values.contains(found.value) { values.append(found.value) }
        return values
    }

    static func best(in text: String) -> String? {
        let scanned = scan(text)
        let found = scanned.filter(\.labelled)
        let orphans = scanned.filter { !$0.labelled }
        if found.contains(where: { code in
            orphans.contains { NSEqualRanges($0.sentence, code.sentence) && $0.value != code.value }
        }) {
            return nil
        }
        let values = found.reduce(into: [String]()) { if !$0.contains($1.value) { $0.append($1.value) } }
        if values.count == 1 { return values[0] }
        let bound = found.filter(\.bound).reduce(into: [String]()) { if !$0.contains($1.value) { $0.append($1.value) } }
        return bound.count == 1 ? bound[0] : nil
    }

    static func best(title: String, body: String) -> String? {
        if let value = best(in: body) ?? best(in: title) { return value }
        guard title.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789")) == nil,
            !labels(in: normalized(title)).filter({ $0.kind == .strong }).isEmpty
        else { return nil }
        return best(in: title + ": " + body)
    }

    private static func normalized(_ text: String) -> String {
        String(
            String.UnicodeScalarView(
                text.unicodeScalars.map { scalar in
                    (0xFF10...0xFF19).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0xFF10 + 0x30)! : scalar
                }))
    }

    private static func labels(in text: String) -> [Label] {
        let range = NSRange(location: 0, length: (text as NSString).length)
        var all: [Label] = []
        for (expression, kind) in [
            (refusal, LabelKind.refusal), (expiry, .expiry), (strong, .strong), (approval, .approval), (pin, .pin),
            (weak, .weak),
        ] {
            for match in expression.matches(in: text, range: range) {
                guard !all.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) else { continue }
                all.append(Label(range: match.range, kind: kind))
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

    private static func scan(_ raw: String) -> [Found] {
        let text = normalized(raw)
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        let labels = labels(in: text)
        var found: [Found] = []
        for match in candidate.matches(in: text, range: all) {
            let whole = match.range
            let digits = source.substring(with: match.range(at: 1))
            let value = digits.filter(\.isASCII).filter(\.isNumber)
            guard neighboursAllow(whole, digits: match.range(at: 1), in: source), plausible(value, digits: digits)
            else { continue }
            let sentenceRange = sentence(around: whole, in: source)
            let sentenceText = source.substring(with: sentenceRange)
            let sentenceAll = NSRange(location: 0, length: (sentenceText as NSString).length)
            if completed.firstMatch(in: sentenceText, range: sentenceAll) != nil { continue }
            let asksInput = inputVerb.firstMatch(in: sentenceText, range: sentenceAll) != nil
            let mentionsSignIn = signIn.firstMatch(in: sentenceText, range: sentenceAll) != nil
            let near = labels.compactMap { label -> (Label, Int, Bool, Bool)? in
                guard NSIntersectionRange(label.range, sentenceRange).length == label.range.length else { return nil }
                let before = NSMaxRange(label.range) <= whole.location
                guard before || label.range.location >= NSMaxRange(whole) else { return nil }
                let gap =
                    before
                    ? NSRange(location: NSMaxRange(label.range), length: whole.location - NSMaxRange(label.range))
                    : NSRange(location: NSMaxRange(whole), length: label.range.location - NSMaxRange(whole))
                guard gap.length <= maximumDistance else { return nil }
                let between = source.substring(with: gap)
                guard between.rangeOfCharacter(from: .decimalDigits) == nil else { return nil }
                return (label, gap.length, before, isFiller(between))
            }
            let preceding = near.filter { $0.2 }.min { $0.1 < $1.1 }
            let following = near.filter { !$0.2 }.min { $0.1 < $1.1 }
            guard
                let governing =
                    (preceding.map { lead in
                        if let trail = following, trail.3, !lead.3 { return trail }
                        return lead
                    } ?? following)
            else {
                found.append(Found(value: value, bound: false, sentence: sentenceRange, labelled: false))
                continue
            }
            let kind: LabelKind
            switch governing.0.kind {
            case .approval: kind = asksInput ? .strong : .refusal
            case .pin: kind = mentionsSignIn ? .strong : .refusal
            default: kind = governing.0.kind
            }
            guard kind == .strong || kind == .weak else { continue }
            if kind == .weak, refusedBefore(governing.0, labels: labels, in: source) { continue }
            if kind == .weak,
                sentenceText.contains("%")
                    || labels.contains(where: {
                        $0.kind == .refusal && NSIntersectionRange($0.range, sentenceRange).length == $0.range.length
                    })
            {
                continue
            }
            found.append(Found(value: value, bound: governing.3, sentence: sentenceRange, labelled: true))
        }
        return found
    }

    private static func refusedBefore(_ cue: Label, labels: [Label], in source: NSString) -> Bool {
        labels.contains { label in
            guard label.kind == .refusal || label.kind == .expiry, NSMaxRange(label.range) <= cue.range.location else {
                return false
            }
            let gap = cue.range.location - NSMaxRange(label.range)
            guard gap <= 3 else { return false }
            let between = source.substring(with: NSRange(location: NSMaxRange(label.range), length: gap))
            return between.trimmingCharacters(in: fillerSeparators).isEmpty
        }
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
            "건", "회", "x", "×",
        ].contains(after) {
            return false
        }
        if [".", ":", "：", "'", "’"].contains(after), afterAfter.rangeOfCharacter(from: .decimalDigits) != nil {
            return false
        }
        if [" ", "-"].contains(before), digitRun(endingAt: start - 1, in: source) >= 2 { return false }
        if [" ", "-"].contains(after), digitRun(startingAt: end + 1, in: source) >= 3 { return false }
        if after == " " {
            let rest = source.substring(from: end).trimmingCharacters(in: .whitespaces)
            if ["원", "円", "元", "USD", "KRW", "JPY", "CNY", "EUR", "won", "dollars", "달러", "위안", "%"].contains(where: {
                rest.hasPrefix($0)
            }) {
                return false
            }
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
