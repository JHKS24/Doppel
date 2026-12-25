import AndroidRelayCore
import Foundation

extension ProductPhoneModel {
    var phoneNumberCountryISO: String? { service.status?.phoneNumberIdentityCountryISO }

    func rememberPhoneNumberIdentity(_ identity: V2PhoneNumberIdentity?) {
        guard let identity else { return }
        let key = PhoneRecipient.normalized(identity.number)
        if phoneNumberIdentities[key] != identity {
            phoneNumberIdentities[key] = identity
            recipientValidationCache.removeAll()
            messageParticipantProofCache.removeAll()
        }
    }

    func rememberPhoneNumberIdentities(_ identity: V2PhoneNumberIdentity?, fields: V2MessageFields?) {
        rememberPhoneNumberIdentity(identity)
        for participant in fields?.participants ?? [] { rememberPhoneNumberIdentity(participant.phoneNumberIdentity) }
    }

    func reconcileRecipientComparisonCountry() {
        guard recipientValidationCountryISO != phoneNumberCountryISO else { return }
        recipientValidationCountryISO = phoneNumberCountryISO
        recipientValidationCache.removeAll()
        messageParticipantProofCache.removeAll()
        guard let country = phoneNumberCountryISO else { return }
        func needsRefresh(_ identity: V2PhoneNumberIdentity?) -> Bool {
            identity.map { $0.countryISO != country } ?? false
        }
        func needsRefresh(_ identity: V2PhoneNumberIdentity?, fields: V2MessageFields?) -> Bool {
            needsRefresh(identity) || fields?.participants.contains { needsRefresh($0.phoneNumberIdentity) } == true
        }
        if threads.contains(where: { needsRefresh($0.phoneNumberIdentity, fields: $0.fieldsV2) })
            || messages.contains(where: { needsRefresh($0.phoneNumberIdentity, fields: $0.fieldsV2) })
        {
            let includeHistory = messagesVisible || !messages.isEmpty
            Task { [weak self] in await self?.refreshMessages(includeHistory: includeHistory) }
        }
        if calls.contains(where: { needsRefresh($0.phoneNumberIdentity) }) {
            Task { [weak self] in await self?.refreshCalls() }
        }
        if contacts.contains(where: { needsRefresh($0.phoneNumberIdentity) }) {
            Task { [weak self] in await self?.refreshContacts() }
        }
    }

    func callReminderKey(_ number: String) -> String {
        let identity = phoneNumberIdentities[PhoneRecipient.normalized(number)]
        return PhoneRecipient.comparisonKey(number, identity: identity, countryISO: identity?.countryISO)
    }

    func recipientKey(_ number: String) -> String {
        PhoneRecipient.comparisonKey(
            number, identity: phoneNumberIdentities[PhoneRecipient.normalized(number)],
            countryISO: phoneNumberCountryISO)
    }

    func resolvePhoneNumberForSending(_ number: String) async throws {
        guard let country = phoneNumberCountryISO else { return }
        let key = PhoneRecipient.normalized(number)
        if phoneNumberIdentities[key]?.countryISO == country { return }
        let context = contextGeneration
        let identity: V2PhoneNumberIdentity = try await service.phoneRequest(
            PhoneNumberIdentityContract.action,
            parameters: ["number": number], feature: .messages, target: service.status?.deviceID)
        try identity.validate()
        guard context == contextGeneration else { throw PhoneRequestInterruption.authorizationChangedAfterDispatch }
        rememberPhoneNumberIdentity(identity)
    }
}
