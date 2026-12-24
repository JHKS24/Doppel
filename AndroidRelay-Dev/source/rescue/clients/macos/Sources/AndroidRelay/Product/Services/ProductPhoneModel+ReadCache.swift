import AndroidRelayCore
import Foundation

extension ProductPhoneModel {
    struct ReadCacheScope: Equatable {
        let device: String
        let epoch: String
        let revision: Int64
        let contentRevision: String
        let numberCountryISO: String?
    }
    struct CachedHistory {
        let device: String
        let context: UUID
        let scope: ReadCacheScope?
        let rows: [AndroidTextMessage]
        let freshness: SnapshotFreshness
        let complete: Bool
        let bytes: Int
    }
    func readCacheScope(messages: Bool) -> ReadCacheScope? {
        guard service.isConnected, let status = service.status, !removedMessageDevices.contains(status.deviceID),
            status.eventDrivenUpdates == true,
            let epoch = status.subscriptionsSourceEpoch, epoch.count == 32,
            let revision = messages ? status.messageRevision : status.callRevision,
            (messages ? status.messagesReady : status.callsReady),
            (messages ? messageContentVerified : callContentVerified),
            (messages ? messageContentStatusRevision : callContentStatusRevision) == revision,
            (messages ? messageContentEpoch : callContentEpoch) == epoch,
            let content = messages ? messageContentRevision : callContentRevision
        else { return nil }
        return ReadCacheScope(
            device: status.deviceID, epoch: epoch, revision: revision, contentRevision: content,
            numberCountryISO: status.phoneNumberIdentityCountryISO)
    }
    func capturedScope(_ freshness: SnapshotFreshness, messages: Bool) -> ReadCacheScope? {
        guard let scope = readCacheScope(messages: messages), let observation = freshness.observation,
            observation.delivery == .live, observation.domain == (messages ? .messages : .calls),
            observation.sourceEpoch == scope.epoch
        else { return nil }
        return scope
    }
    func holdsCurrentInventory(messages: Bool) -> Bool {
        guard service.activeTransport == .local, let status = service.status, status.eventDrivenUpdates == true,
            let epoch = status.subscriptionsSourceEpoch,
            let revision = messages ? status.messageRevision : status.callRevision
        else { return false }
        return messages
            ? threadsLoadState == .loaded && threadsComplete && !threadsAreStale
                && localMessageCapturedRevision == revision && localMessageCapturedEpoch == epoch
            : callsLoadState == .loaded && !callsAreStale && localCallRevision == revision
                && localCallCapturedEpoch == epoch
    }
    func reuseCallInventory() -> Bool {
        guard callsLoadState == .loaded, let scope = readCacheScope(messages: false), scope == callInventoryScope else {
            return false
        }
        callsAreStale = callsAreStale || !readEvidenceIsFresh(callInventoryFreshness)
        return !callsAreStale
    }
    func clearMessageReadCache() {
        messageHistoryVersion += 1
        messageHistoryCache.removeAll()
        messageHistoryLRU.removeAll()
        messageHistoryWrites.removeAll()
        localMessageCapturedEpoch = nil
        messageInventoryScope = nil
        messageContentRevision = nil
        messageContentEpoch = nil
        messageContentVerified = false
        messageContentStatusRevision = nil
        messageInventoryContentRevision = nil
        selectedHistoryScope = nil
        selectedHistoryFreshness = nil
        selectedHistoryGeneration = nil
    }
    func storeHistory(
        _ id: String, rows: [AndroidTextMessage], freshness: SnapshotFreshness, complete: Bool,
        scope: ReadCacheScope? = nil
    ) async {
        guard let device = service.status?.deviceID, retainedReadDevice == device,
            !removedMessageDevices.contains(device)
        else { return }
        messageHistoryVersion += 1
        messageHistoryWrites[id] = nil
        guard complete else { return }
        let context = contextGeneration
        await cacheCompletedHistory(id, rows: rows, freshness: freshness, device: device, scope: scope)
        guard context == contextGeneration, retainedReadDevice == device else { return }
        emitOfflineContent(OfflinePhoneContent(histories: completedOfflineHistories()), device: device)
    }
    func cacheCompletedHistory(
        _ id: String, rows: [AndroidTextMessage], freshness: SnapshotFreshness,
        device: String, scope: ReadCacheScope?, restoring: Bool = false
    ) async {
        let context = contextGeneration
        let write = UUID()
        let version = threadSnapshotVersion
        let measure = measureMessageHistory
        messageHistoryWrites[id] = write
        defer { if messageHistoryWrites[id] == write { messageHistoryWrites[id] = nil } }
        let bytes = (try? await BackgroundWork.run { try measure(rows) }) ?? Int.max
        guard !Task.isCancelled, context == contextGeneration, retainedReadDevice == device,
            messageHistoryWrites[id] == write, restoring || version == threadSnapshotVersion,
            !restoring
                || (!offlineDeniedFeatures.contains(.messages)
                    && (!threadsCapturedComplete || threads.contains(where: { $0.id == id }))),
            !removedMessageDevices.contains(device)
        else { return }
        messageHistoryCache.removeValue(forKey: id)
        messageHistoryLRU.removeAll { $0 == id }
        guard bytes <= 4 * 1024 * 1024 else { return }
        messageHistoryCache[id] = CachedHistory(
            device: device, context: contextGeneration,
            scope: scope, rows: rows, freshness: freshness, complete: true, bytes: bytes)
        messageHistoryLRU.append(id)
        while messageHistoryLRU.count > 32 || messageHistoryCache.values.reduce(0, { $0 + $1.bytes }) > 4 * 1024 * 1024
        {
            messageHistoryCache.removeValue(forKey: messageHistoryLRU.removeFirst())
        }
    }
    func invalidateHistoryScope(_ id: String) {
        messageHistoryWrites[id] = nil
        if let entry = messageHistoryCache[id] {
            messageHistoryCache[id] = CachedHistory(
                device: entry.device, context: entry.context, scope: nil,
                rows: entry.rows, freshness: entry.freshness, complete: entry.complete, bytes: entry.bytes)
        }
        if selected == id {
            selectedHistoryScope = nil
            selectedHistoryFreshness = nil
            selectedHistoryGeneration = nil
        }
    }
    @discardableResult func restoreHistory(_ id: String) -> Bool {
        guard let entry = messageHistoryCache[id], entry.device == (service.status?.deviceID ?? retainedReadDevice),
            entry.context == contextGeneration
        else { return false }
        messageHistoryLRU.removeAll { $0 == id }
        messageHistoryLRU.append(id)
        messages = entry.rows
        messagesCapturedComplete = entry.complete
        let fresh =
            service.isConnected && entry.scope != nil && entry.scope == readCacheScope(messages: true)
            && readEvidenceIsFresh(entry.freshness)
        messagesAreStale = !fresh
        messagesComplete = entry.complete && fresh
        messagesLoadState = .loaded
        selectedHistoryScope = entry.scope
        selectedHistoryFreshness = entry.freshness
        selectedHistoryGeneration = generation
        return true
    }
    func selectedHistoryProvesRecipient(_ threadID: String) -> Bool {
        reconcileRecipientComparisonCountry()
        guard selected == threadID, selectedHistoryGeneration == generation, messagesCapturedComplete,
            service.isConnected,
            let freshness = selectedHistoryFreshness, readEvidenceIsFresh(freshness),
            freshness.observation?.delivery == .live,
            let scope = selectedHistoryScope, scope == readCacheScope(messages: true),
            let thread = threads.first(where: { $0.id == threadID }), thread.participantsResolved != false,
            let destination = PhoneRecipient.validated(thread.address), !messages.isEmpty
        else { return false }
        if let cached = messageParticipantProofCache[threadID] { return cached }
        let proof = messages.allSatisfy { row in
            guard row.threadID == threadID, row.participantsResolved != false, let fields = row.fieldsV2,
                !fields.group, fields.participants.count == 1, let participant = fields.participants.first,
                !participant.isSelf, let canonical = PhoneRecipient.validated(participant.address)
            else { return false }
            return recipientKey(canonical) == recipientKey(destination)
        }
        messageParticipantProofCache[threadID] = proof
        return proof
    }
}
