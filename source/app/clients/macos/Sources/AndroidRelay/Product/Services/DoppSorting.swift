import AndroidRelayCore
import Foundation

struct DoppCorrection: Codable, Equatable, Sendable {
    enum Change: Sendable { case spam, notSpam, ad, notAd }
    let package: String
    var profile: String?
    var isCurrent: Bool?
    var sender: String
    var spam: Bool?
    var ad: Bool?

    static func senderKey(
        _ name: String, package: String, profile: String? = nil, isCurrent: Bool? = nil,
        threads: [AndroidMessageThread] = []
    ) -> String {
        guard NotificationRoute.smsPackages.contains(package.lowercased()) else {
            return DoppNames.number(name) ?? name
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sender = NotificationRoute.messageSender(title)
        if let number = DoppNames.number(sender) { return number }
        guard title != sender, isCurrent ?? (profile == nil) else { return sender }
        func number(_ name: String) -> String? {
            let matches = threads.filter {
                $0.displayName == name && $0.fieldsV2?.group != true && $0.participantsResolved != false
            }
            return matches.count == 1 ? DoppNames.number(matches[0].address) : nil
        }
        let label = threads.contains { $0.displayName == title } ? title : sender
        let plain = NotificationRoute.messageSender(label)
        if label != plain, let named = number(label), let other = number(plain), named != other { return named }
        return sender
    }
}

extension DoppMemory {
    func correction(
        package: String, profile: String?, sender: String, isCurrent: Bool? = nil, threads: [AndroidMessageThread] = []
    ) -> DoppCorrection? {
        let key = DoppCorrection.senderKey(
            sender, package: package, profile: profile, isCurrent: isCurrent, threads: threads)
        return correction(package: package, profile: profile, key: key)
    }

    private func correction(package: String, profile: String?, key: String) -> DoppCorrection? {
        corrections.last { $0.package == package && $0.profile == profile && $0.sender == key }
    }

    mutating func correct(_ row: DoppSortedNotice, change: DoppCorrection.Change, threads: [AndroidMessageThread] = [])
    {
        let key = DoppCorrection.senderKey(
            row.author, package: row.package, profile: row.profile, isCurrent: row.isCurrent, threads: threads)
        var choice =
            correction(package: row.package, profile: row.profile, key: key)
            ?? DoppCorrection(package: row.package, profile: row.profile, isCurrent: row.isCurrent, sender: key)
        switch change {
        case .spam: choice.spam = true
        case .notSpam: choice.spam = false
        case .ad:
            if choice.spam == true { choice.spam = false }
            choice.ad = true
        case .notAd: choice.ad = false
        }
        corrections.removeAll { $0.package == row.package && $0.profile == row.profile && $0.sender == choice.sender }
        corrections.append(choice)
    }
}

enum DoppSender: String, Sendable {
    case contact = "a saved contact"
    case known = "a person the owner knows"
    case app = "an installed app"
    case company = "a company line"
    case personal = "an unknown personal number, not a company line"
    case overseas = "an overseas number the owner does not know"
    case chat = "a messenger chat that is new to the owner: an official company channel, an acquaintance or a stranger"

    var familiar: Bool { self == .contact || self == .known }
}

enum DoppVerdict: String, Sendable { case genuine, advertising, scam, refused }

struct DoppScreening {
    enum Decision: Equatable {
        case real, ad, spam(DoppSpamReason)
    }

    private static let numbers = try! NSRegularExpression(pattern: #"(?<!\d)(?:\+?\d[\d ()\-]{6,}\d)"#)

    private let item: DoppIncoming
    let sender: DoppSender
    let message: (speaker: String?, rest: String)
    let correction: DoppCorrection?
    private let sales: Bool
    private let paid: Bool
    private let receipt: Bool
    private(set) var direct: Decision = .real
    private var unlessGenuine: DoppSpamReason?
    private var ifScam: DoppSpamReason?

    init(
        _ item: DoppIncoming, memory: DoppMemory, region: String? = Locale.current.region?.identifier,
        threads: [AndroidMessageThread] = []
    ) {
        self.item = item
        let sms = NotificationRoute.smsPackages.contains(item.package.lowercased())
        let name =
            sms
            ? NotificationRoute.messageSender(item.sender) : item.sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = DoppNames.number(name)
        let parts = item.conversation ? DoppWhen.dropSpeaker(item.body) : (speaker: nil, rest: item.body)
        message = parts.speaker.map(DoppNames.readerTitles.contains) == true ? (nil, item.body) : parts
        correction = memory.correction(
            package: item.package, profile: item.profile, sender: message.speaker ?? item.sender,
            isCurrent: item.isCurrent, threads: threads)
        let text = (name + "\n" + item.body).precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: #"[a-z0-9._%+-]+@[a-z0-9.-]+"#, with: "", options: .regularExpression)
        let words = text.replacingOccurrences(
            of:
                #"https?://\S+|(?:[a-z0-9-]+\.)+[a-z]{2,}/\S+|(?:[a-z0-9-]+\.)+(?:example|com|org|net|kr|ly|me|xyz|top|shop|info|site|link|club|online|store|vip|io|cc|gl|la|do)\b"#,
            with: "", options: .regularExpression)
        let compact = words.filter { $0.isNumber || $0.isLetter || $0 == "%" }
        func has(_ pattern: String) -> Bool { compact.range(of: pattern, options: .regularExpression) != nil }
        let spaced = words.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(
            separator: " ")
        func says(_ pattern: String) -> Bool { spaced.range(of: pattern, options: .regularExpression) != nil }
        let homes = [memory.country, region].compactMap { $0?.uppercased() }
        let inKorea = homes.first == "KR"

        if sms && number == nil {
            sender = .contact
        } else if memory.sender(name) != nil || message.speaker.flatMap(memory.sender) != nil
            || (!sms && item.conversation
                && memory.seen.contains {
                    ($0.package == item.package && $0.profile == item.profile
                        || $0.package == nil && item.isCurrent != false) && $0.rooms.contains(name)
                })
        {
            sender = .known
        } else if !sms {
            sender = item.conversation ? .chat : .app
        } else {
            sender = compact.contains("국제발신") ? .overseas : DoppDialing.sender(name, homes: homes)
        }

        sales =
            has(
                "쿠폰|할인|세일|적립|무료배송|캐시백|특가|증정|반값|혜택|이벤트|가입하면|가입시|등록하면|구독하면|개설하면|주문하면|첫달|무료체험|타임딜|포인트[0-9]+배|장바구니|접속하면|접속만해도|품절|coupon|discount|specialoffer"
            ) || says(DoppEnglish.sales)
        paid =
            has("승인[0-9]|[0-9]원.{0,12}승인|usd.{0,14}승인|승인usd|승인.{0,10}usd|결제예정|결제(?:가)?(?:완료|되었)|출금|입금|자동이체|이용내역")
            || says(DoppEnglish.paid)
        receipt =
            paid || says(DoppEnglish.receipt)
            || has(
                "승인|입금|출금|결제예정|납부|자동이체|예약(?:이|되|완료|확정|하신|일|번호)|(?<!무료)배송|출고|주문하신|이용내역|결제(?:가)?(?:완료|되었)|확인되었습니다|변경되었|bookingconfirmed|paymentreceived|shipped"
            )
        if correction?.spam == true {
            direct = .spam(.manual)
            return
        }
        if correction?.ad == true && sales && !receipt {
            direct = .ad
            return
        }
        let label = #"^(?:\s*\[(?:web|국제)발신\]\s*)*[(\[]\s*광\s*고\s*[)\]]"#
        if correction?.ad != false,
            item.body.precomposedStringWithCompatibilityMapping.range(
                of: label, options: [.regularExpression, .caseInsensitive]) != nil
                || item.body.lowercased().range(of: DoppEnglish.label, options: .regularExpression) != nil
                || (says(DoppEnglish.optOut) && sales && !receipt)
                || (has("무료(?:수신)?거부|수신거부") && item.body.contains("080") && !receipt)
        {
            direct = .ad
            return
        }
        guard !sender.familiar, sender != .app, correction?.spam != false else { return }

        var kinds = [DoppSpamReason]()
        if has("첫충|매충|카지노|바카라|토토(?!로)|슬롯머신|온라인슬롯|확정배당|스포츠베팅|스포츠픽|확정픽|픽무료|안전놀이터|casino|betting") {
            kinds.append(.gambling)
        }
        if has(
            "무직자|저신용|신용불량|무서류|급전|대환대출|저금리.{0,6}대출|서민.{0,4}대출|대출.{0,8}(?:대상자|가능|상담|승인)|당일승인|신용무관|연체자도|누구나대출|guaranteedloan"
        ) {
            kinds.append(.loans)
        }
        if has(
            "리딩방|급등주|상한가|투자방|코인.{0,10}(?:배갑니다|배간다|배수익)|investmenttip|적중|종목추천|종목.{0,6}무료|수익보장|수익인증|비공개코인|에어드랍|지갑연결|체험방|[0-9]+%보장|주식정보방|코인정보방|stocktips"
        ) {
            kinds.append(.investment)
        }
        if has("(?:일당|건당|일급|하루)[0-9]+(?:만|천)(?!보)|재택알바|당일정산|부업|easyincome") { kinds.append(.jobs) }
        if has("당첨|상품권.{0,12}수령|claimyourprize|youwon") { kinds.append(.prize) }
        if has("(?:엄마|아빠|어머니|아버지|아들|딸).{0,10}(?:폰|액정|휴대전화|전화기).{0,14}(?:고장|깨|수리|잃어|바꿨)|newnumber") {
            kinds.append(.family)
        }
        if has("(?:기프트카드|상품권|giftcard).{0,12}(?:사줘|사줄|구매|번호보내|코드보내|pin보내)|신분증.{0,8}(?:사진|보내)") { kinds.append(.family) }
        for (reason, pattern) in DoppEnglish.kinds where says(pattern) {
            kinds.append(reason == .overseas && sender != .overseas ? .notice : reason)
        }
        if says(DoppEnglish.parent) { kinds.append(.family) }
        let broken = has("(?:고장|깨[졌져]|수리|액정).{0,30}이번호로") || says(DoppEnglish.broken)
        if broken { kinds.append(.family) }
        if has("(?:합의금|병원비|보증금|수술비).{0,16}(?:입금|송금|보내|급)|급(?:히|하게).{0,6}(?:입금|송금)|(?:사고가?났|다쳤).{0,30}(?:입금|송금)") {
            kinds.append(.notice)
        }
        if has("법적조치|가압류|(?:지인|가족|회사)들?(?:에게|한테|에).{0,8}(?:영상|사진).{0,6}(?:전송|유포|뿌)|영상.{0,4}유포") {
            kinds.append(.notice)
        }
        if has(
            "(?:텔레그램|텔레|카톡|(?<!온)라인|whatsapp)(?:아이디|추가해|문의|친추|로연락|으로연락)|(?:텔레그램|텔레|(?<!온)라인|whatsapp)으?로.{0,4}(?:얘기|이야기|대화)|단톡방.{0,3}입장|addmeon|addme"
        ) {
            kinds.append(sender == .overseas ? .overseas : .notice)
        }
        var seen = Set<DoppSpamReason>()
        kinds = kinds.filter { seen.insert($0).inserted }
        if sender == .company {
            if !receipt { ifScam = kinds.first }
            return
        }

        let link = words != text
        let claim =
            has(
                "부고|별세|장례식장|청첩장|초대장|과태료|범칙금|벌점|고지서|출석요구|건강검진|환급금|통관|세관|등기|반송|주소불일치|주소오류|배송.{0,3}보류|계정.{0,15}로그인|카드.{0,12}발급|계좌정지|계좌에서|명의|택배|신고.{0,4}접수|범죄|해외결제|customs|parcel"
            ) || has("건강보험|국민연금|검찰|지검|경찰|법원|금융감독|금감원|관세청|세관|우체국|민원24|정부24|교통민원|국세청|세무서|구청|시청|도로공사|통신사|은행|카드사|아마존|쿠팡|택배")
            || says(DoppEnglish.claim)
        let phone = sender != .chat
        let person = sender == .overseas || inKorea
        if (phone && claim && link && person) || broken || (kinds.count >= 2 && link) {
            direct = .spam(kinds.first ?? .notice)
            return
        }
        if kinds != [.prize] { unlessGenuine = kinds.first }
        if let reason = kinds.first {
            ifScam = reason
            return
        }
        let other = Self.numbers.matches(in: words, range: NSRange(words.startIndex..., in: words)).contains { match in
            guard let range = Range(match.range, in: words), let digits = DoppNames.number(String(words[range])),
                (8...12).contains(digits.count), digits != number
            else { return false }
            return digits.range(
                of: inKorea ? #"^(?:0|1[5-9]\d\d)"# : #"^(?:0|1?[2-9]\d{9}$)"#, options: .regularExpression) != nil
        }
        let suspect =
            phone
            && (has("검찰|지검|경찰|법원|금융감독|금감원|관세청|국세청|건강보험|국민연금|민원24|정부24|교통민원")
                || has("(?:결제|승인|이체|출금).{0,30}본인(?:이)?(?:아니|아닐|아닌)|해외직구.{0,20}승인|계좌.{0,12}이체.{0,20}연락")
                || says(DoppEnglish.officials) || says(DoppEnglish.notMe)
                || (claim && (other || link || sender == .overseas)))
        let impersonation = !phone && (has("검찰|지검|수사관|금감원|금융감독") || says(DoppEnglish.agents))
        let subject =
            has(
                "카드|계좌|결제|납부|미납|요금|환불|환급|과납|지원금|코인|주식|투자|수익|승률|시그널|경품|추첨|당첨|수령|결혼|돌잔치|해킹|보호서비스|도용|이용.{0,3}제한|사용.{0,3}정지"
            ) || says(DoppEnglish.subject)
        if suspect || impersonation || (link && subject && (phone || !(receipt || claim))) { ifScam = .notice }
    }

    func decision(second: DoppVerdict?, first: DoppKind?) -> Decision {
        if direct != .real { return direct }
        let advertising = second == .advertising
        let promotion = first == .promotion
        if correction?.ad == true && !receipt && (advertising || promotion) { return .ad }
        if sender.familiar { return .real }
        if second == .scam, let ifScam { return .spam(ifScam) }
        if second != nil && second != .genuine, let unlessGenuine { return .spam(unlessGenuine) }
        if paid || correction?.ad == false { return .real }
        let vote = advertising || promotion
        if sender == .personal || sender == .overseas || sender == .chat {
            return sales && vote && second != .genuine ? .ad : .real
        }
        if receipt { return sales && advertising && promotion ? .ad : .real }
        return (advertising && promotion) || (sales && vote) ? .ad : .real
    }

    func read(using reader: any DoppNoticeReader, calendar: Calendar? = nil, restoring: Bool = false)
        async throws -> (Decision, [(String, DoppReading)])
    {
        if item.isEmpty { return (.real, []) }
        if !restoring && direct != .real { return (direct, []) }
        if DoppWhen.addressesAssistant(item.body) { return (.real, []) }
        func check() async throws -> DoppVerdict {
            do {
                return try await reader.verdict(app: item.app, sender: item.sender, body: item.body, source: sender)
                    ?? .refused
            } catch  where DoppNoticeFailure.reportable(error) {
                throw DoppNoticeFailure.spamCheck
            }
        }
        var second: DoppVerdict?
        if !restoring, !sender.familiar, sender != .app,
            ifScam != nil || unlessGenuine != nil || decision(second: .advertising, first: nil) != .real
        {
            second = try await check()
            let early = decision(second: second, first: nil)
            if early != .real { return (early, []) }
        }

        let body = calendar == nil ? item.body : message.rest
        let parts = calendar.map { DoppWhen.datedParts(body, base: item.date, calendar: $0) } ?? []
        var readings = [(String, DoppReading)]()
        let pieces: [String?] = parts.isEmpty ? [nil] : parts
        for part in pieces {
            try Task.checkCancellation()
            do {
                let text = part ?? body
                var reading = try await reader.read(app: item.app, sender: item.sender, body: body, part: part)
                if reading.kind == .deadline
                    && DoppWhen.isOwnPromise(text, base: item.date, calendar: calendar ?? .current)
                {
                    reading.kind = .update
                }
                readings.append((text, reading))
            } catch  where DoppNoticeFailure.reportable(error) {
                throw DoppNoticeFailure.reading
            }
        }
        let promotion = readings.allSatisfy { $0.1.kind == .promotion }
        let first: DoppKind? = promotion ? .promotion : nil
        if !restoring, second == nil,
            decision(second: .advertising, first: first) != decision(second: nil, first: first)
        {
            second = try await check()
        }
        let result = restoring ? .real : decision(second: second, first: first)
        if result != .real { return (result, []) }
        for i in readings.indices where readings[i].1.kind == .promotion { readings[i].1.kind = .update }
        return (.real, readings)
    }
}
