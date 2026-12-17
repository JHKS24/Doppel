import AndroidRelayCore
import Foundation

struct OfflinePhoneContent: Codable, Equatable, Sendable {
    var threads: [AndroidMessageThread]?
    var calls: [CallHistoryPayload]?
    var contacts: [ProductContact]?
    var histories: [String: [AndroidTextMessage]]
    var historiesAreAuthoritative: Bool?
    init(
        threads: [AndroidMessageThread]? = nil, calls: [CallHistoryPayload]? = nil,
        contacts: [ProductContact]? = nil, histories: [String: [AndroidTextMessage]]? = nil
    ) {
        self.threads = threads
        self.calls = calls
        self.contacts = contacts
        self.histories = histories ?? [:]
        historiesAreAuthoritative = histories != nil
    }
}

extension ProductPhoneModel {
    var permitsContentRead: Bool { service.isConnected }
    func phonePauseIsActive(_ status: ProductStatus?) -> Bool {
        (status?.pausedUntil ?? 0) > Int64(Date().timeIntervalSince1970 * 1000)
    }
    func contentFeatureDenied(_ feature: ProductFeature, status: ProductStatus?) -> Bool {
        guard service.phonePolicy.permits(feature) else { return true }
        guard let status, status.connected else { return false }
        if status.policy[feature.rawValue] == false { return true }
        guard !phonePauseIsActive(status) else { return false }
        return feature == .messages ? !status.messagesReady : !status.callsReady
    }
    func emitOfflineContent(_ content: OfflinePhoneContent, device: String) {
        guard retainedReadDevice == device, !removedMessageDevices.contains(device),
            service.status?.deviceID == nil || service.status?.deviceID == device
        else { return }
        var snapshot = content
        snapshot.histories = content.threads?.isEmpty == true ? [:] : completedOfflineHistories()
        snapshot.historiesAreAuthoritative =
            content.threads != nil || threadsCapturedComplete || !snapshot.histories.isEmpty
        onOfflineContentChanged?(device, snapshot)
    }
    func completedOfflineHistories() -> [String: [AndroidTextMessage]] {
        messageHistoryCache.filter {
            $0.value.complete && $0.value.device == retainedReadDevice && $0.value.context == contextGeneration
        }
        .mapValues(\.rows)
    }
    func persistOfflineThreads(_ rows: [AndroidMessageThread], device: String) {
        offlineDeniedFeatures.remove(.messages)
        emitOfflineContent(OfflinePhoneContent(threads: rows, histories: completedOfflineHistories()), device: device)
    }
    func revokeOfflineMessages() {
        clearMessageReadCache()
        guard let device = service.status?.deviceID ?? retainedReadDevice,
            offlineDeniedFeatures.insert(.messages).inserted
        else { return }
        emitOfflineContent(OfflinePhoneContent(threads: []), device: device)
    }
    func revokeOfflineCalls() {
        guard let device = service.status?.deviceID ?? retainedReadDevice,
            offlineDeniedFeatures.insert(.calls).inserted
        else { return }
        emitOfflineContent(OfflinePhoneContent(calls: []), device: device)
    }
    func revokeOfflineContacts() {
        guard let device = service.status?.deviceID ?? retainedReadDevice, !offlineContactsDenied else { return }
        offlineContactsDenied = true
        emitOfflineContent(OfflinePhoneContent(contacts: []), device: device)
    }
    func restoreOfflineContent(_ content: OfflinePhoneContent, device: String) async {
        let context = contextGeneration
        guard !device.isEmpty, !removedMessageDevices.contains(device),
            service.status?.deviceID == nil || service.status?.deviceID == device,
            retainedReadDevice == nil || retainedReadDevice == device
        else { return }
        retainedReadDevice = device
        if let rows = content.threads, threadsLoadState == .notRequested, threads.isEmpty {
            clearMessageReadCache()
            localMessageRevision = nil
            localMessageCapturedRevision = nil
            threads = rows.uniqueIdentities()
            threadsAreStale = true
            threadsComplete = false
            threadsCapturedComplete = true
            staleThreadIDs = Set(threads.map(\.id))
            threadsLoadState = .loaded
            if !threads.contains(where: { $0.id == selected }) { selected = threads.first?.id }
        }
        for id in content.histories.keys.sorted() {
            guard !Task.isCancelled, context == contextGeneration, retainedReadDevice == device else { return }
            guard !offlineDeniedFeatures.contains(.messages),
                !threadsCapturedComplete || threads.contains(where: { $0.id == id }),
                messageHistoryCache[id] == nil, messageHistoryWrites[id] == nil,
                let rows = content.histories[id], rows.allSatisfy({ $0.threadID == id })
            else { continue }
            await cacheCompletedHistory(
                id, rows: rows.uniqueIdentities(), freshness: .stale, device: device,
                scope: nil, restoring: true)
        }
        guard !Task.isCancelled, context == contextGeneration, retainedReadDevice == device else { return }
        if messagesLoadState == .notRequested || messagesLoadState == .loading && selectionReadTask == nil {
            if let selected, messageHistoryCache[selected] != nil {
                _ = restoreHistory(selected, reuse: false)
            } else {
                messages = []
                messagesAreStale = selected != nil
                messagesComplete = false
                messagesCapturedComplete = false
                messagesLoadState = .notRequested
            }
        }

        if let rows = content.calls, callsLoadState == .notRequested, calls.isEmpty {
            callInventoryFreshness = nil
            callInventoryScope = nil
            callContentRevision = nil
            callContentEpoch = nil
            callContentVerified = false
            callContentStatusRevision = nil
            callInventoryContentRevision = nil
            localCallRevision = nil
            localCallCapturedEpoch = nil
            calls = rows.uniqueIdentities()
            callsAreStale = true
            callsLoadState = .loaded
        }
        if let rows = content.contacts, contactsLoadState == .notRequested, contacts.isEmpty {
            contactRevision = nil
            contactsRevisionEpoch = nil
            contacts = rows.uniqueIdentities()
            contactsAreStale = true
            contactsLoadState = .loaded
        }
    }
}
