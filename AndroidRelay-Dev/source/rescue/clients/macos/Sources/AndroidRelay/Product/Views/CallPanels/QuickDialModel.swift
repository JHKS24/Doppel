import AndroidRelayCore
import Foundation

struct QuickDialCandidate: Equatable, Identifiable, Sendable {
    enum Source: Sendable { case typed, missed, frequent, recent, contact }
    let id: String
    let name: String?
    let number: String
    let source: Source

    var title: String {
        source == .typed ? L10n.render("이 번호로 걸기: \(shownNumber)") : name?.callPanelNonEmpty ?? shownNumber
    }
    private var shownNumber: String { RecentGroup.displayNumber(number, country: nil) }
    var detail: String {
        switch source {
        case .typed: name?.callPanelNonEmpty ?? L10n.render("폰으로 걸기")
        case .missed: L10n.render("최근 부재중, \(shownNumber)")
        case .frequent: L10n.render("자주 통화, \(shownNumber)")
        case .recent: L10n.render("최근 통화, \(shownNumber)")
        case .contact: shownNumber
        }
    }
    var confirmation: String {
        if let name = name?.callPanelNonEmpty { return L10n.render("\(name) (\(shownNumber))에게 전화할까요?") }
        return L10n.render("\(shownNumber) 번호로 전화할까요?")
    }
}

enum QuickDialRanking {
    static func dialableNumber(_ text: String) -> String? {
        let value = PhoneNumberFormatting.withoutDisplayFormatting(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let allowed = CharacterSet(charactersIn: "+0123456789*#")
        guard !value.isEmpty, value.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        guard value.contains(where: { "0123456789".contains($0) }),
            value.filter({ $0 == "+" }).count <= 1,
            !value.contains("+") || value.first == "+"
        else { return nil }
        return value
    }

    static func candidates(
        contacts: [ProductContact], calls: [CallHistoryPayload], query: String,
        limit: Int = QuickDialPolicy.suggestionLimit
    ) -> [QuickDialCandidate] {
        QuickDialIndex(contacts: contacts, calls: calls).candidates(query: query, limit: limit)
    }
}

enum QuickDialPolicy {
    static let suggestionLimit = 6
    static let frequencyCap = 6
    static let frequencyWeight = 3
    static let recencyBonus = 12
    static let recencyStep = 2
    static let favoriteBonus = 4
    static let frequentCallCount = 2
}

struct QuickDialIndex: Sendable {
    private struct Entry: Sendable {
        var name: String?
        var number: String
        var forms: Set<String> = []
        var count = 0
        var last: Int64 = 0
        var starred = false
        var latestMissed = false
        var recency = 0
        var nameKey = ""
        var score: Int {
            min(count, QuickDialPolicy.frequencyCap) * QuickDialPolicy.frequencyWeight
                + recency + (starred ? QuickDialPolicy.favoriteBonus : 0)
        }
        func candidate(key: String) -> QuickDialCandidate {
            QuickDialCandidate(
                id: key, name: name, number: number,
                source: latestMissed
                    ? .missed
                    : count >= QuickDialPolicy.frequentCallCount
                        ? .frequent : last > 0 ? .recent : .contact)
        }
    }
    private let entries: [String: Entry]
    private let ranked: [(String, Entry)]
    private let defaults: [QuickDialCandidate]
    private let locale: Locale
    private let identities: [String: V2PhoneNumberIdentity]
    private let countryISO: String?

    init(
        contacts: [ProductContact], calls: [CallHistoryPayload], locale: Locale = L10n.language.locale,
        identities: [String: V2PhoneNumberIdentity] = [:], countryISO: String? = nil
    ) {
        self.locale = locale
        self.identities = identities
        self.countryISO = countryISO
        func entryKey(_ dialable: String) -> String {
            PhoneRecipient.comparisonKey(
                dialable, identity: identities[PhoneRecipient.normalized(dialable)], countryISO: countryISO)
        }
        var entries: [String: Entry] = [:]
        for contact in contacts {
            guard let dialable = QuickDialRanking.dialableNumber(contact.number) else { continue }
            let key = entryKey(dialable)
            var entry = entries[key] ?? Entry(name: nil, number: contact.number)
            entry.forms.insert(dialable)
            if entry.name == nil { entry.name = contact.name.callPanelNonEmpty }
            entry.starred = entry.starred || contact.starred == true
            entries[key] = entry
        }
        let ordered = calls.sorted {
            if $0.startedAtEpochMilliseconds != $1.startedAtEpochMilliseconds {
                return $0.startedAtEpochMilliseconds > $1.startedAtEpochMilliseconds
            }
            return $0.id < $1.id
        }
        let missedID = ordered.first { $0.direction == .missed && QuickDialRanking.dialableNumber($0.number) != nil }?
            .id
        var seenCallIDs = Set<String>()
        var recentNumbers: [String] = []
        var seenNumbers = Set<String>()
        for call in ordered where seenCallIDs.insert(call.id).inserted {
            guard let dialable = QuickDialRanking.dialableNumber(call.number) else { continue }
            let key = entryKey(dialable)
            if seenNumbers.insert(key).inserted { recentNumbers.append(key) }
            var entry = entries[key] ?? Entry(name: call.displayName?.callPanelNonEmpty, number: call.number)
            entry.forms.insert(dialable)
            if entry.name == nil { entry.name = call.displayName?.callPanelNonEmpty }
            if call.direction == .incoming || call.direction == .outgoing { entry.count += 1 }
            entry.last = max(entry.last, call.startedAtEpochMilliseconds)
            entry.latestMissed = entry.latestMissed || call.id == missedID
            entries[key] = entry
        }
        for (index, key) in recentNumbers.enumerated() {
            entries[key]?.recency = max(0, QuickDialPolicy.recencyBonus - index * QuickDialPolicy.recencyStep)
        }
        for key in Array(entries.keys) {
            let name = entries[key]?.name ?? ""
            entries[key]?.nameKey = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        }
        let ranked = entries.sorted { lhs, rhs in
            if lhs.value.score != rhs.value.score { return lhs.value.score > rhs.value.score }
            if lhs.value.last != rhs.value.last { return lhs.value.last > rhs.value.last }
            let names = (lhs.value.name ?? lhs.key).compare(
                rhs.value.name ?? rhs.key,
                options: [.numeric, .caseInsensitive, .diacriticInsensitive], locale: locale)
            return names == .orderedSame ? lhs.key < rhs.key : names == .orderedAscending
        }.map { ($0.key, $0.value) }
        self.entries = entries
        self.ranked = ranked
        defaults = (ranked.filter { $0.1.latestMissed } + ranked.filter { !$0.1.latestMissed })
            .map { $0.1.candidate(key: $0.0) }
    }

    func candidates(query: String, limit: Int = QuickDialPolicy.suggestionLimit) -> [QuickDialCandidate] {
        guard limit > 0 else { return [] }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Array(defaults.prefix(limit)) }
        let typed = QuickDialRanking.dialableNumber(text)
        let typedKey = typed.map {
            PhoneRecipient.comparisonKey(
                $0, identity: identities[PhoneRecipient.normalized($0)], countryISO: countryISO)
        }
        let needle = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        var buckets = [[QuickDialCandidate]](repeating: [], count: 3)
        for (key, entry) in ranked where key != typedKey {
            let rank: Int
            if entry.nameKey == needle {
                rank = 0
            } else if entry.nameKey.hasPrefix(needle)
                || (typed.map { typed in entry.forms.contains { $0.hasPrefix(typed) } } ?? false)
            {
                rank = 1
            } else if entry.nameKey.contains(needle)
                || (typed.map { typed in entry.forms.contains { $0.contains(typed) } } ?? false)
            {
                rank = 2
            } else {
                continue
            }
            if buckets[rank].count < limit { buckets[rank].append(entry.candidate(key: key)) }
        }
        var result: [QuickDialCandidate] = []
        if let typed, CallDialGrammar.normalize(typed) != nil {
            result.append(
                QuickDialCandidate(
                    id: "typed:" + typed, name: typedKey.flatMap { entries[$0]?.name },
                    number: text, source: .typed))
        }
        for bucket in buckets { result.append(contentsOf: bucket.prefix(max(0, limit - result.count))) }
        return result
    }
}

struct QuickDialSelection: Equatable, Sendable {
    private(set) var selectedID: String?
    private(set) var confirmation: QuickDialCandidate?

    mutating func update(_ candidates: [QuickDialCandidate], reset: Bool = false) {
        guard reset || !candidates.contains(where: { $0.id == selectedID }) else { return }
        selectedID = candidates.first?.id
        confirmation = nil
    }
    mutating func select(_ candidate: QuickDialCandidate) {
        selectedID = candidate.id
        confirmation = nil
    }
    mutating func confirm(_ candidate: QuickDialCandidate) {
        selectedID = candidate.id
        confirmation = candidate
    }
    mutating func cancelConfirmation() { confirmation = nil }
    mutating func move(_ delta: Int, in candidates: [QuickDialCandidate]) {
        confirmation = nil
        guard !candidates.isEmpty else {
            selectedID = nil
            return
        }
        let index = candidates.firstIndex { $0.id == selectedID } ?? 0
        selectedID = candidates[min(max(index + delta, 0), candidates.count - 1)].id
    }
    func selected(in candidates: [QuickDialCandidate]) -> QuickDialCandidate? {
        candidates.first { $0.id == selectedID } ?? candidates.first
    }
}

struct QuickDialFeedback: Equatable, Sendable {
    var error: String?
    private(set) var status: String?
    private(set) var isBusy = false
    private(set) var waitingForCall = false
    private(set) var shouldClose = false
    private(set) var checkableRequestID: String?
    private(set) var isChecking = false

    mutating func clearMessage(keepingLookup: Bool = false) {
        if keepingLookup && isChecking { return }
        error = nil
        if !isBusy {
            status = nil
            checkableRequestID = nil
            isChecking = false
        }
    }
    mutating func begin() {
        error = nil
        status = L10n.render("폰에서 전화를 거는 중이에요.")
        isBusy = true
        shouldClose = false
        waitingForCall = false
        checkableRequestID = nil
        isChecking = false
    }
    mutating func finish(
        error: String?, state: ProductCallState.State, outcome: CallCommandOutcome? = nil,
        requestID: String? = nil, receiptsAvailable: Bool? = nil
    ) {
        isBusy = false
        isChecking = false
        checkableRequestID = nil
        if outcome == .confirmed && error == nil {
            confirmDial(state)
            return
        }
        switch outcome.flatMap(CallCommandNotice.current) {
        case .unconfirmed?:
            self.error = nil
            status = CallCommandNotice.unconfirmed.message
            shouldClose = state == .active
            waitingForCall = false
            if CallCommandNotice.canCheck(
                outcome: .unknown, receipt: nil, requestID: requestID,
                receiptsAvailable: receiptsAvailable)
            {
                checkableRequestID = requestID
            }
            return
        case .failed(let reason)?:
            self.error = CallCommandNotice.failed(reason).message
            status = nil
            shouldClose = false
            waitingForCall = false
            return
        case .inProgress?, .checking?, .lookupUnavailable?, .confirmed?, nil:
            break
        }
        self.error = error
        shouldClose = error == nil && state == .active
        waitingForCall = error == nil && state == .idle
        if error != nil {
            status = nil
        } else if state == .unavailable {
            self.error = L10n.render("폰 연결을 확인하고 다시 시도해 주세요.")
            status = nil
        } else if waitingForCall {
            status = L10n.render("폰에서 전화 연결을 기다리는 중이에요.")
        } else {
            status = nil
        }
    }

    private mutating func confirmDial(_ state: ProductCallState.State) {
        checkableRequestID = nil
        error = nil
        shouldClose = state == .active
        waitingForCall = false
        status = CallRequestKind.dial.confirmation
    }

    mutating func beginCheck() {
        guard checkableRequestID != nil, !isChecking else { return }
        isChecking = true
        error = nil
        status = CallCommandNotice.checking.message
    }

    mutating func finishCheck(
        _ result: ActionReceiptResult, requestID: String, outcome: CallCommandOutcome, state: ProductCallState.State
    ) {
        guard isChecking, checkableRequestID == requestID else { return }
        isChecking = false
        switch result {
        case .confirmed: confirmDial(state)
        case .failed:
            checkableRequestID = nil
            status = nil
            if case .failed(let reason) = outcome {
                error = CallCommandNotice.failed(reason).message
            } else {
                error = CallCommandNotice.failed(.unavailable).message
            }
        case .unavailable:
            checkableRequestID = nil
            error = nil
            status = CallCommandNotice.lookupUnavailable.message
        case .unknown:
            error = nil
            status = CallCommandNotice.unconfirmed.message
        }
    }
}
