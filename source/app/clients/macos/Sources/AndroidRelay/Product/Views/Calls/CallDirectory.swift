import AndroidRelayCore
import Foundation

struct CallNameIndex: Sendable {
    let identities: [String: V2PhoneNumberIdentity]
    let countryISO: String?
    private let names: [String: String]

    init(contacts: [ProductContact], calls: [CallHistoryPayload], countryISO: String?) {
        self.countryISO = countryISO
        var identities: [String: V2PhoneNumberIdentity] = [:]
        if countryISO != nil {
            for identity in contacts.compactMap(\.phoneNumberIdentity) + calls.compactMap(\.phoneNumberIdentity) {
                identities[PhoneRecipient.normalized(identity.number)] = identity
            }
        }
        self.identities = identities
        var names: [String: String] = [:]
        names.reserveCapacity(contacts.count)
        for contact in contacts {
            let raw = PhoneRecipient.normalized(contact.number)
            let key =
                identities[raw].map {
                    PhoneRecipient.comparisonKey(contact.number, identity: $0, countryISO: countryISO)
                } ?? raw
            if !key.isEmpty, names[key] == nil { names[key] = contact.name }
        }
        self.names = names
    }

    func key(_ number: String) -> String {
        PhoneRecipient.comparisonKey(
            number, identity: identities[PhoneRecipient.normalized(number)], countryISO: countryISO)
    }

    func name(for number: String) -> String? { names[key(number)] }
}

struct CallDirectoryIndex: Sendable {
    private struct ContactEntry: Sendable {
        let contact: ProductContact
        let name: String
        let number: String
        let count: Int
    }
    private struct CallEntry: Sendable {
        let call: CallHistoryPayload
        let name: String
        let number: String
        let rawNumber: String
    }
    private let contacts: [ContactEntry]
    private let frequent: [ContactEntry]
    private let calls: [CallEntry]
    private let names: CallNameIndex
    private let locale: Locale
    let quickDial: QuickDialIndex

    init(
        contacts: [ProductContact], calls: [CallHistoryPayload], locale: Locale = L10n.language.locale,
        countryISO: String? = nil
    ) {
        self.init(
            contacts: contacts, calls: calls, locale: locale,
            names: CallNameIndex(contacts: contacts, calls: calls, countryISO: countryISO))
    }

    fileprivate init(contacts: [ProductContact], calls: [CallHistoryPayload], locale: Locale, names: CallNameIndex) {
        self.locale = locale
        self.names = names
        let key = names.key
        func folded(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        }
        var counts: [String: Int] = [:]
        for call in calls where call.direction == .incoming || call.direction == .outgoing {
            counts[key(call.number), default: 0] += 1
        }
        let entries = contacts.map { contact in
            let number = PhoneRecipient.normalized(contact.number)
            return ContactEntry(
                contact: contact, name: folded(contact.name), number: number,
                count: counts[key(contact.number), default: 0])
        }.sorted {
            let order = $0.contact.name.compare(
                $1.contact.name,
                options: [.numeric, .caseInsensitive, .diacriticInsensitive], locale: locale)
            return order == .orderedSame ? $0.contact.id < $1.contact.id : order == .orderedAscending
        }
        self.contacts = entries
        frequent = entries.filter { $0.count > 0 }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            let order = $0.contact.name.compare(
                $1.contact.name,
                options: [.numeric, .caseInsensitive, .diacriticInsensitive], locale: locale)
            return order == .orderedSame ? $0.contact.id < $1.contact.id : order == .orderedAscending
        }
        self.calls = calls.sorted {
            $0.startedAtEpochMilliseconds == $1.startedAtEpochMilliseconds
                ? $0.id < $1.id : $0.startedAtEpochMilliseconds > $1.startedAtEpochMilliseconds
        }.map {
            CallEntry(
                call: $0, name: folded($0.displayName ?? ""),
                number: PhoneRecipient.normalized($0.number), rawNumber: folded($0.number))
        }
        quickDial = QuickDialIndex(
            contacts: contacts, calls: calls, locale: locale, identities: names.identities, countryISO: names.countryISO
        )
    }

    func contacts(category: ContactListCategory, query: String) -> [ProductContact] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let number = PhoneRecipient.searchNumber(text)
        return (category == .frequent ? frequent : contacts).filter {
            (category != .favorites || $0.contact.starred == true)
                && (text.isEmpty || $0.name.contains(text) || PhoneRecipient.matchesNumber($0.number, query: number))
        }.map(\.contact)
    }

    func calls(query: String) -> [CallHistoryPayload] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let number = PhoneRecipient.searchNumber(text)
        return calls.filter {
            text.isEmpty || $0.name.contains(text) || $0.rawNumber.contains(text)
                || PhoneRecipient.matchesNumber($0.number, query: number)
        }.map(\.call)
    }

    func name(for number: String) -> String? { names.name(for: number) }
}

@MainActor final class CallDirectoryCache {
    private var index: CallDirectoryIndex?
    private var language: AppLanguage?
    private var callers: CallNameIndex?
    private var contactResult: (ContactListCategory, String, [ProductContact])?
    private var callResult: (String, [CallHistoryPayload])?
    private var quickResult: (String, [QuickDialCandidate])?
    private(set) var buildCount = 0

    func invalidate(callsOnly: Bool = false) {
        if !callsOnly || callers?.countryISO != nil { callers = nil }
        index = nil
        contactResult = nil
        callResult = nil
        quickResult = nil
    }

    func names(contacts: [ProductContact], calls: [CallHistoryPayload], countryISO: String?) -> CallNameIndex {
        if let callers, callers.countryISO == countryISO { return callers }
        invalidate()
        let value = CallNameIndex(contacts: contacts, calls: calls, countryISO: countryISO)
        callers = value
        return value
    }

    private func snapshot(contacts: [ProductContact], calls: [CallHistoryPayload], countryISO: String?)
        -> CallDirectoryIndex
    {
        if language != L10n.language {
            index = nil
            language = L10n.language
        }
        let lookup = names(contacts: contacts, calls: calls, countryISO: countryISO)
        if let index { return index }
        contactResult = nil
        callResult = nil
        quickResult = nil
        let value = CallDirectoryIndex(contacts: contacts, calls: calls, locale: L10n.language.locale, names: lookup)
        index = value
        buildCount += 1
        return value
    }

    func contacts(
        _ source: [ProductContact], calls: [CallHistoryPayload], category: ContactListCategory,
        query: String, countryISO: String? = nil
    ) -> [ProductContact] {
        let index = snapshot(contacts: source, calls: calls, countryISO: countryISO)
        if let (oldCategory, oldQuery, result) = contactResult, oldCategory == category, oldQuery == query {
            return result
        }
        let result = index.contacts(category: category, query: query)
        contactResult = (category, query, result)
        return result
    }

    func calls(_ source: [CallHistoryPayload], contacts: [ProductContact], query: String, countryISO: String? = nil)
        -> [CallHistoryPayload]
    {
        let index = snapshot(contacts: contacts, calls: source, countryISO: countryISO)
        if let (oldQuery, result) = callResult, oldQuery == query { return result }
        let result = index.calls(query: query)
        callResult = (query, result)
        return result
    }

    func quickDial(contacts: [ProductContact], calls: [CallHistoryPayload], query: String, countryISO: String? = nil)
        -> [QuickDialCandidate]
    {
        let index = snapshot(contacts: contacts, calls: calls, countryISO: countryISO)
        if let (oldQuery, result) = quickResult, oldQuery == query { return result }
        let result = index.quickDial.candidates(query: query)
        quickResult = (query, result)
        return result
    }
}

enum CallListLoadState: Equatable {
    case notRequested, loading, loaded, failed, permissionRequired
}
