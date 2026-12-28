import AndroidRelayCore
import Foundation

struct OfflinePhoneContent: Codable, Equatable, Sendable {
    var threads: [AndroidMessageThread]?
    var calls: [CallHistoryPayload]?
    var contacts: [ProductContact]?
    var histories: [String: [AndroidTextMessage]]
    var partialHistoryIDs: Set<String>?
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
    func waitForOfflineReads() async {
        await withCheckedContinuation { done in offlineReads.notify(queue: .main) { done.resume() } }
    }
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
        onOfflineContentChanged?(device, content.threads == nil ? content : offlineMessageContent(content))
    }
    func offlineMessageContent(_ content: OfflinePhoneContent = .init()) -> OfflinePhoneContent {
        var snapshot = content
        let histories = content.threads?.isEmpty == true ? [:] : retainedHistories
        snapshot.histories = histories.mapValues(\.rows)
        let partial = Set(histories.compactMap { $0.value.complete ? nil : $0.key })
        snapshot.partialHistoryIDs = partial.isEmpty ? nil : partial
        snapshot.historiesAreAuthoritative =
            content.threads != nil || threadsCapturedComplete || !snapshot.histories.isEmpty
        return snapshot
    }
    private var retainedHistories: [String: CachedHistory] {
        messageHistoryCache.filter { $0.value.device == retainedReadDevice && $0.value.context == contextGeneration }
    }
    func completedOfflineHistories() -> [String: [AndroidTextMessage]] {
        retainedHistories.compactMapValues { $0.complete ? $0.rows : nil }
    }
    var hasPartialPagedThreads: Bool {
        messagePagingAvailable && !threadsCapturedComplete && threads.contains { !$0.id.hasPrefix("local:") }
    }
    func retainMissingThreads(
        from previous: [AndroidMessageThread], in next: inout [AndroidMessageThread], excluding ids: Set<String>
    ) {
        let retained = previous.filter { !$0.id.hasPrefix("local:") && !ids.contains($0.id) }
        staleThreadIDs.formUnion(retained.map(\.id))
        next.append(contentsOf: retained)
    }
    func persistOfflineThreads(device: String) {
        offlineDeniedFeatures.remove(.messages)
        emitOfflineContent(OfflinePhoneContent(threads: threads.filter { !$0.id.hasPrefix("local:") }), device: device)
    }
    func persistRestoredMessages(_ stored: OfflinePhoneContent?, device: String) {
        if hasPartialPagedThreads {
            persistOfflineThreads(device: device)
            return
        }
        let cached = offlineMessageContent()
        if stored?.histories != cached.histories || stored?.partialHistoryIDs != cached.partialHistoryIDs {
            emitOfflineContent(cached, device: device)
        }
    }
    func revokeOfflineMessages() {
        messageThumbnails.reset()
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
    func restoreOfflineMessages(device: String) async -> Bool {
        let context = contextGeneration
        guard !device.isEmpty, !removedMessageDevices.contains(device),
            service.status?.deviceID == nil || service.status?.deviceID == device,
            retainedReadDevice == nil || retainedReadDevice == device
        else { return false }
        retainedReadDevice = device
        await restoreMessagesIfNeeded()
        return !Task.isCancelled && context == contextGeneration && retainedReadDevice == device
    }
    func restoreOfflineContent(_ content: OfflinePhoneContent, device: String) async {
        let context = contextGeneration
        guard await restoreOfflineMessages(device: device) else { return }
        if let rows = content.threads, !offlineDeniedFeatures.contains(.messages), !threadsCapturedComplete,
            threadsLoadState != .loaded, threads.allSatisfy({ $0.id.hasPrefix("local:") })
        {
            clearMessageReadCache()
            localMessageRevision = nil
            localMessageCapturedRevision = nil
            var restored = rows.uniqueIdentities()
            staleThreadIDs = Set(restored.map(\.id))
            mergeLocalThreads(into: &restored)
            threads = restored
            threadsAreStale = true
            threadsComplete = false
            threadsCapturedComplete = true
            if threadsLoadState == .notRequested { threadsLoadState = .loaded }
            if !threads.contains(where: { $0.id == selected }) { selected = threads.first?.id }
        } else if let rows = content.threads, !offlineDeniedFeatures.contains(.messages), hasPartialPagedThreads {
            var next = threads
            retainMissingThreads(from: rows.uniqueIdentities(), in: &next, excluding: Set(threads.map(\.id)))
            if next.count != threads.count {
                next.sort { $0.updatedAtEpochMilliseconds > $1.updatedAtEpochMilliseconds }
                threads = next
            }
        }
        for id in content.histories.keys.sorted() {
            guard !Task.isCancelled, context == contextGeneration, retainedReadDevice == device else { return }
            guard !offlineDeniedFeatures.contains(.messages),
                !threadsCapturedComplete || threads.contains(where: { $0.id == id }),
                let rows = content.histories[id], rows.allSatisfy({ $0.threadID == id })
            else { continue }
            if let live = currentHistory(id, device: device) {
                guard !live.awaitingRCS.isEmpty else { continue }
                let merged = Self.retainingRCS(live.awaitingRCS, in: live.rows, from: rows, thread: id)
                guard merged.count > live.rows.count else { continue }
                if selected == id, messages == live.rows { messages = merged }
                await cacheCompletedHistory(
                    id, rows: merged, freshness: live.freshness, device: device,
                    scope: live.scope, partial: !live.complete)
                continue
            }
            await cacheCompletedHistory(
                id, rows: rows.uniqueIdentities(), freshness: .stale, device: device,
                scope: nil, restoring: true, partial: content.partialHistoryIDs?.contains(id) == true)
        }
        guard !Task.isCancelled, context == contextGeneration, retainedReadDevice == device else { return }
        if messagesLoadState == .notRequested || messagesLoadState == .loading && selectionReadTask == nil {
            if let selected, messageHistoryCache[selected] != nil {
                _ = restoreHistory(selected)
            } else {
                messages = []
                messagesAreStale = selected != nil
                messagesComplete = false
                messagesCapturedComplete = false
                messagesLoadState = .notRequested
            }
        }

        if let rows = content.calls, !offlineDeniedFeatures.contains(.calls), calls.isEmpty,
            callsLoadState != .loaded, callsLoadState != .permissionRequired, callInventoryFreshness == nil
        {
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
            if callsLoadState == .notRequested { callsLoadState = .loaded }
        }
        if let rows = content.contacts, !offlineContactsDenied, contacts.isEmpty,
            contactsLoadState != .loaded, contactsLoadState != .permissionRequired, contactRevision == nil
        {
            contactRevision = nil
            contactsRevisionEpoch = nil
            contacts = rows.uniqueIdentities()
            contactsAreStale = true
            if contactsLoadState == .notRequested { contactsLoadState = .loaded }
        }
    }
}
