import AndroidRelayCore
import Foundation

extension ProductStatus {
    func observesContentChanges(messages: Bool) -> Bool {
        (messages ? messagesAnnounced ?? eventDrivenUpdates : eventDrivenUpdates) == true
    }
}

extension ProductPhoneModel {
    struct ReadCacheScope: Equatable {
        let device: String
        let epoch: String
        let revision: Int64
        let contentRevision: String?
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
        var awaitingRCS: [String] = []
    }

    func currentHistory(_ id: String, device: String) -> CachedHistory? {
        guard let entry = messageHistoryWrites[id]?.history ?? messageHistoryCache[id],
            entry.device == device, entry.context == contextGeneration
        else { return nil }
        return entry
    }

    static func retainingRCS(
        _ unavailable: [String], in live: [AndroidTextMessage],
        from previous: [AndroidTextMessage], thread: String
    ) -> [AndroidTextMessage] {
        guard !unavailable.isEmpty, !previous.isEmpty else { return live }
        let text = unavailable.contains("text")
        let file = unavailable.contains("file")
        let retained = previous.filter {
            $0.threadID == thread && ((text && $0.id.hasPrefix("rcs-")) || (file && $0.id.hasPrefix("rcsfile-")))
        }
        guard !retained.isEmpty else { return live }
        return (live + retained).uniqueIdentities().sorted {
            if $0.sentAtEpochMilliseconds != $1.sentAtEpochMilliseconds {
                return $0.sentAtEpochMilliseconds < $1.sentAtEpochMilliseconds
            }
            let mms = $0.id.hasPrefix("mms-")
            if mms != $1.id.hasPrefix("mms-") { return mms }
            if $0.id.utf8.count != $1.id.utf8.count { return $0.id.utf8.count < $1.id.utf8.count }
            return $0.id < $1.id
        }
    }
    func readCacheScope(messages: Bool) -> ReadCacheScope? {
        guard service.isConnected, let status = service.status, !removedMessageDevices.contains(status.deviceID),
            status.observesContentChanges(messages: messages),
            let epoch = status.subscriptionsSourceEpoch, epoch.count == 32,
            let revision = messages ? status.messageRevision : status.callRevision,
            (messages ? status.messagesReady : status.callsReady),
            (messages ? messageContentVerified : callContentVerified && callContentRevision != nil),
            (messages ? messageContentStatusRevision : callContentStatusRevision) == revision,
            (messages ? messageContentEpoch : callContentEpoch) == epoch
        else { return nil }
        return ReadCacheScope(
            device: status.deviceID, epoch: epoch, revision: revision,
            contentRevision: messages ? messageContentRevision : callContentRevision,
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
        guard service.activeTransport == .local, let status = service.status,
            status.observesContentChanges(messages: messages),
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
        scope: ReadCacheScope? = nil, unavailableRCS: [String] = []
    ) async {
        guard let device = service.status?.deviceID, retainedReadDevice == device,
            !removedMessageDevices.contains(device)
        else { return }
        messageHistoryVersion += 1
        guard complete || !unavailableRCS.isEmpty else {
            invalidateHistoryScope(id)
            return
        }
        let context = contextGeneration
        let previous = currentHistory(id, device: device)
        let awaiting = unavailableRCS.filter { previous?.awaitingRCS.contains($0) ?? true }
        await cacheCompletedHistory(
            id, rows: rows, freshness: freshness, device: device, scope: scope,
            partial: !complete, awaitingRCS: awaiting)
        guard context == contextGeneration, retainedReadDevice == device else { return }
        emitOfflineContent(offlineMessageContent(), device: device)
    }
    func cacheCompletedHistory(
        _ id: String, rows: [AndroidTextMessage], freshness: SnapshotFreshness,
        device: String, scope: ReadCacheScope?, restoring: Bool = false, partial: Bool = false,
        awaitingRCS: [String] = []
    ) async {
        let context = contextGeneration
        let write = UUID()
        let version = threadSnapshotVersion
        let measure = measureMessageHistory
        let limit = 4 * 1024 * 1024
        messageHistoryWrites[id] = (
            write,
            CachedHistory(
                device: device, context: context, scope: scope, rows: rows,
                freshness: freshness, complete: !partial, bytes: 0, awaitingRCS: awaitingRCS)
        )
        defer { if messageHistoryWrites[id]?.id == write { messageHistoryWrites[id] = nil } }
        let saved = try? await BackgroundWork.run { () -> (rows: [AndroidTextMessage], bytes: Int) in
            let bytes = try measure(rows)
            if bytes <= limit { return (rows, bytes) }
            var start = rows.endIndex
            var size = 1
            for index in rows.indices.reversed() {
                let rowAndSeparator = try measure([rows[index]]) - 1
                guard size + rowAndSeparator <= limit / 4 else { break }
                size += rowAndSeparator
                start = index
            }
            return (Array(rows[start...]), size)
        }
        guard !Task.isCancelled, context == contextGeneration, retainedReadDevice == device,
            messageHistoryWrites[id]?.id == write, restoring || version == threadSnapshotVersion,
            !restoring
                || (!offlineDeniedFeatures.contains(.messages)
                    && (!threadsCapturedComplete || threads.contains(where: { $0.id == id }))),
            !removedMessageDevices.contains(device)
        else { return }
        messageHistoryCache.removeValue(forKey: id)
        messageHistoryLRU.removeAll { $0 == id }
        guard let saved, !saved.rows.isEmpty || rows.isEmpty else { return }
        let complete = !partial && saved.rows.count == rows.count
        messageHistoryCache[id] = CachedHistory(
            device: device, context: contextGeneration,
            scope: complete ? scope : nil, rows: saved.rows, freshness: freshness, complete: complete,
            bytes: saved.bytes,
            awaitingRCS: awaitingRCS)
        messageHistoryLRU.append(id)
        while messageHistoryCache.values.reduce(0, { $0 + $1.bytes }) > limit {
            messageHistoryCache.removeValue(forKey: messageHistoryLRU.removeFirst())
        }
    }
    func invalidateHistoryScope(_ id: String) {
        messageHistoryWrites[id] = nil
        if let entry = messageHistoryCache[id] {
            messageHistoryCache[id] = CachedHistory(
                device: entry.device, context: entry.context, scope: nil,
                rows: entry.rows, freshness: entry.freshness, complete: entry.complete, bytes: entry.bytes,
                awaitingRCS: entry.awaitingRCS)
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
        if !entry.complete, messagesCapturedComplete, messages.first?.threadID == id { return false }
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
