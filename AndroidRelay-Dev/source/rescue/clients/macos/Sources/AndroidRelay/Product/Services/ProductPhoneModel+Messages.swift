import AndroidRelayCore
import Combine
import Foundation

extension ProductPhoneModel {
    private var activeDraftKey: String { selected ?? unselectedDraftKey }
    var draft: String {
        get { drafts[activeDraftKey].text }
        set { setDraftText(newValue, for: activeDraftKey) }
    }
    var newMessageDraft: String {
        get { drafts[newMessageDraftKey].text }
        set { setDraftText(newValue, for: newMessageDraftKey) }
    }
    var selectedSubscriptionID: String {
        get { drafts[activeDraftKey].subscriptionID }
        set { setDraftSubscriptionID(newValue, for: activeDraftKey) }
    }
    var newMessageSubscriptionID: String {
        get { drafts[newMessageDraftKey].subscriptionID }
        set { setDraftSubscriptionID(newValue, for: newMessageDraftKey) }
    }
    var attachments: MessageAttachmentsController { attachmentSession(for: activeDraftKey) }
    var newMessageAttachments: MessageAttachmentsController { attachmentSession(for: newMessageDraftKey) }
    private func attachmentSession(for key: String) -> MessageAttachmentsController {
        if let session = drafts[key].attachment { return session }
        pruneEmptyDrafts(keeping: key)
        let session = MessageAttachmentsController(service: service)
        draftKeys.insert(key)
        drafts[key].attachment = session
        session.onChange = { [weak self] in self?.persistMessages() }
        session.onFileSelected = { [weak self] in self?.scheduleMessageLimitsRefresh() }
        attachmentChanges[key] = session.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        return session
    }
    private func pruneEmptyDrafts(keeping key: String) {
        draftCleanupPasses += 1
        let retained = draftKeys.filter { id in
            let draft = drafts[id]
            return id == key || id == selected || id == newMessageDraftKey || !draft.text.isEmpty
                || !draft.subscriptionID.isEmpty || draft.attachment?.fileURL != nil
                || draft.attachment?.verifiedTransferID != nil
        }
        guard retained.count != draftKeys.count else { return }
        var next = ConversationDraftStore<MessageAttachmentsController>()
        for id in retained { next[id] = drafts[id] }
        for id in draftKeys.subtracting(retained) {
            drafts[id].attachment?.onChange = nil
            drafts[id].attachment?.onFileSelected = nil
            attachmentChanges.removeValue(forKey: id)
        }
        drafts = next
        draftKeys = Set(retained)
    }
    func visibleMessageThreads(unreadOnly: Bool, includeViewed: Bool = true) -> [MessageThreadEntry] {
        messageThreadIndex.filtered(
            query: search, unreadOnly: unreadOnly, device: seenDevice, seen: seenState,
            includeViewed: includeViewed)
    }
    func messageHistory(threadID: String) -> [MessageHistoryRow] {
        messageHistoryIndex.snapshot(messages: messages, outgoing: outgoingMessages, threadID: threadID)
    }
    func draftText(for threadID: String) -> String { drafts[threadID].text }
    func setDraftText(_ text: String, for threadID: String) {
        objectWillChange.send()
        draftKeys.insert(threadID)
        drafts[threadID].text = text
        persistMessages()
    }
    func draftAttachments(for threadID: String) -> MessageAttachmentsController { attachmentSession(for: threadID) }
    func draftSubscriptionID(for threadID: String) -> String { drafts[threadID].subscriptionID }
    func setDraftSubscriptionID(_ id: String, for threadID: String) {
        objectWillChange.send()
        draftKeys.insert(threadID)
        drafts[threadID].subscriptionID = id
        persistMessages()
    }
    func hasDraft(for threadID: String) -> Bool {
        !drafts[threadID].text.isEmpty || drafts[threadID].attachment?.fileURL != nil
    }
    func unreadCount(for thread: AndroidMessageThread) -> Int {
        thread.unreadCount
    }
    func setMessagesVisible(_ visible: Bool) {
        messagesVisible = visible
        if visible {
            Task { await readSelectedMessages(automatic: true) }
        } else {
            generation = UUID()
            cancelSelectionRead()
        }
    }
    func beginMessage(to number: String) { composeNumber = number }
    func thread(forNumber number: String) -> AndroidMessageThread? {
        let key = recipientKey(number)
        guard !key.isEmpty else { return nil }
        return threads.first { recipientKey($0.address) == key }
    }
    func refreshMessages(includeHistory: Bool = true, force: Bool = false) async {
        guard force || messageRefreshForceRequested || permitsContentRead else { return }
        messageRefreshForceRequested = messageRefreshForceRequested || force || ContentDownloadExecution.userInitiated
        refreshRequested = true
        refreshHistoryRequested = refreshHistoryRequested || includeHistory
        guard !refreshingMessages else { return }
        refreshingMessages = true
        let refreshContext = contextGeneration
        defer {
            if refreshContext == contextGeneration {
                refreshingMessages = false
                if refreshRequested { Task { [weak self] in await self?.refreshMessages(includeHistory: false) } }
            }
        }
        repeat {
            let force = messageRefreshForceRequested
            messageRefreshForceRequested = false
            refreshRequested = false
            guard force || permitsContentRead else { return }
            let includeHistory = refreshHistoryRequested
            refreshHistoryRequested = false
            if !force, threadsCapturedComplete, threadsLoadState == .loaded,
                let scope = readCacheScope(messages: true), scope == messageInventoryScope
            {
                if includeHistory { await readSelectedMessages(automatic: true) }
                return
            }
            let context = contextGeneration
            let snapshot = threadSnapshotVersion
            let contentRevision = messageContentRevision
            let readScope = readCacheScope(messages: true)
            let readEpoch = service.status?.subscriptionsSourceEpoch
            let previouslyComplete = threadsComplete
            let revision = service.status?.messageRevision
            let previousThread = threads.first { $0.id == selected }
            guard service.allows(.messages), let target = service.status?.deviceID else { return }
            threadsLoadState = .loading
            do {
                let read: ObservedProductRead<AndroidMessageThreadResponse> = try await AutomaticReadExecution.$prefetch
                    .withValue(!force) {
                        try await service.phoneRequest("threads", feature: .messages, target: target)
                    }
                let data = read.value
                let freshness = SnapshotFreshness(
                    evidence: read.evidence,
                    legacy: service.status?.protocolVersion == 1 && data.pagingAvailable != true)
                guard context == contextGeneration, service.allows(.messages), target == service.status?.deviceID,
                    !Task.isCancelled
                else { return }
                if snapshot == threadSnapshotVersion {
                    if data.permissionGranted, data.pagingAvailable == true {
                        messagePagingAvailable = true
                        let captured = try await collectMessagePages(
                            "threads", query: [:], automatic: !force, as: AndroidMessageThread.self)
                        guard context == contextGeneration, snapshot == threadSnapshotVersion,
                            target == service.status?.deviceID, service.allows(.messages), !Task.isCancelled
                        else { return }
                        var complete = AndroidMessageThreadResponse(permissionGranted: true, threads: captured.rows)
                        complete.complete = true
                        complete.pagingAvailable = true
                        complete.mmsLimitsAvailable = data.mmsLimitsAvailable
                        let unchanged =
                            readScope == readCacheScope(messages: true) && revision == service.status?.messageRevision
                            && readEpoch == service.status?.subscriptionsSourceEpoch
                        let freshness =
                            unchanged
                            ? captured.freshness
                            : SnapshotFreshness(
                                decision: .applyStale,
                                observation: captured.freshness.observation, receivedAt: captured.freshness.receivedAt)
                        updateThreads(complete, freshness: freshness, capturedComplete: true, explicitRead: true)
                        messageInventoryScope = unchanged ? capturedScope(freshness, messages: true) : nil
                        messageInventoryContentRevision = contentRevision
                    } else {
                        updateThreads(
                            data, freshness: freshness, capturedComplete: data.complete == true, explicitRead: true)
                    }
                }
                if includeHistory {
                    let historyRevision = selectionReadTask == nil ? localMessageRevision : selectionReadRevision
                    await readSelectedMessages(
                        changed: force || revision != historyRevision
                            || previousThread != threads.first { $0.id == selected }, automatic: !force)
                }
                guard context == contextGeneration else { return }
                if snapshot == threadSnapshotVersion, threadsCapturedComplete {
                    localMessageCapturedRevision = revision
                    localMessageCapturedEpoch = readEpoch
                }
                if selected == nil, !threadsAreStale { localMessageRevision = revision }
                do { try await refreshSubscriptions(feature: .messages) } catch {
                    if context == contextGeneration { subscriptionsDevice = nil }
                }
            } catch {
                guard context == contextGeneration else { return }
                guard snapshot == threadSnapshotVersion else { continue }
                if snapshot == threadSnapshotVersion, target == service.status?.deviceID, service.allows(.messages),
                    !Task.isCancelled
                {
                    threadsLoadState = .failed
                    threadsComplete = false
                    threadsAreStale = true
                    lastMessagePagedPush = nil
                    lastMessagePagedPushContentRevision = nil
                    localMessageCapturedRevision = nil
                    if previouslyComplete {
                        staleThreadIDs.formUnion(threads.filter { !$0.id.hasPrefix("local:") }.map(\.id))
                    }
                }
                if force { service.report(error) }
            }
        } while refreshRequested && !Task.isCancelled
    }
    func select(_ id: String, clearDraft: Bool = true) async {
        let changed = selected != id
        if changed {
            generation = UUID()
            cancelSelectionRead()
        }
        selected = id
        if changed {
            selectedHistoryScope = nil
            selectedHistoryFreshness = nil
            selectedHistoryGeneration = nil
            if !restoreHistory(id, reuse: false) {
                messages = []
                messagesAreStale = false
                messagesCapturedComplete = false
                messagesComplete = false
                messagesLoadState = .notRequested
            }
        }
        await readSelectedMessages()
    }

    func displayedUnread(_ visible: MessageReadExposure) -> AndroidMessageThread? {
        guard messagesVisible, selected == visible.thread, messagesLoadState == .loaded,
            !messagesAreStale, !staleThreadIDs.contains(visible.thread),
            let thread = messageThreadIndex[visible.thread], thread.unreadCount > 0,
            thread.newestIncomingAtEpochMilliseconds == visible.time
        else { return nil }
        return thread
    }

    func readSelectedMessages(changed: Bool = false, automatic: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard let id = selected, !id.hasPrefix("local:") else {
            messagesAreStale = false
            messagesCapturedComplete = false
            messagesComplete = false
            messagesLoadState = selected == nil ? .notRequested : .loaded
            return
        }
        if selectionReadID == id, selectionReadTask != nil {
            if changed { messageReadRequested = true }
            await waitForSelectionRead()
            return
        }
        if restoreHistory(id, reuse: !changed) {
            markSelectedMessagesSeen(id)
            return
        }
        guard service.isConnected, !automatic || permitsContentRead else { return }
        cancelSelectionRead()
        let token = generation
        let context = contextGeneration
        let owner = selectionReadOwner
        selectionReadID = id
        messageReadRequested = false
        selectionReadRevision = service.status?.messageRevision
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if context == contextGeneration, generation == token, owner == selectionReadOwner {
                    selectionReadTask = nil
                    selectionReadID = nil
                    selectionReadRevision = nil
                    finishSelectionReadWaiters()
                }
            }
            repeat {
                messageReadRequested = false
                guard service.allows(.messages), let target = service.status?.deviceID else { return }
                messagesLoadState = .loading
                let revision = service.status?.messageRevision
                let readScope = readCacheScope(messages: true)
                let readEpoch = service.status?.subscriptionsSourceEpoch
                selectionReadRevision = revision
                do {
                    let result: AndroidTextMessageResponse
                    let freshness: SnapshotFreshness
                    let capturedComplete: Bool
                    if messagePagingAvailable {
                        let captured = try await collectMessagePages(
                            "messages", query: ["id": .string(id)], automatic: automatic, as: AndroidTextMessage.self)
                        result = AndroidTextMessageResponse(permissionGranted: true, messages: captured.rows)
                        freshness = captured.freshness
                        capturedComplete = true
                    } else {
                        let read: ObservedProductRead<AndroidTextMessageResponse> =
                            try await AutomaticReadExecution.$prefetch.withValue(automatic) {
                                try await service.phoneRequest(
                                    "messages", parameters: ["id": id], feature: .messages, target: target)
                            }
                        result = read.value
                        freshness = SnapshotFreshness(
                            evidence: read.evidence, legacy: service.status?.protocolVersion == 1)
                        capturedComplete = read.evidence != nil || service.status?.protocolVersion == 1
                    }
                    guard !Task.isCancelled, context == contextGeneration, generation == token, selected == id,
                        target == service.status?.deviceID, service.allows(.messages)
                    else { return }
                    if !result.permissionGranted, !readEvidenceIsFresh(freshness) {
                        invalidateHistoryScope(id)
                        messagesAreStale = true
                        messagesComplete = false
                        messagesLoadState = .failed
                        continue
                    }
                    let next = result.permissionGranted ? result.messages.uniqueIdentities() : []
                    if messages != next { messages = next }
                    let unchanged =
                        readScope == readCacheScope(messages: true) && revision == service.status?.messageRevision
                        && readEpoch == service.status?.subscriptionsSourceEpoch
                    messagesAreStale = !readEvidenceIsFresh(freshness) || !unchanged
                    messagesCapturedComplete = capturedComplete && result.permissionGranted
                    messagesComplete = messagesCapturedComplete && !messagesAreStale
                    messagesLoadState = result.permissionGranted ? .loaded : .failed
                    if result.permissionGranted {
                        selectedHistoryScope = unchanged ? capturedScope(freshness, messages: true) : nil
                        selectedHistoryFreshness = freshness
                        selectedHistoryGeneration = token
                        await storeHistory(
                            id, rows: next, freshness: freshness, complete: capturedComplete,
                            scope: selectedHistoryScope)
                    } else {
                        revokeOfflineMessages()
                        threads = []
                        messages = []
                        threadsCapturedComplete = false
                        threadsComplete = false
                        staleThreadIDs = []
                        threadsLoadState = .failed
                    }
                    guard !Task.isCancelled, context == contextGeneration, generation == token, selected == id,
                        target == service.status?.deviceID
                    else { return }
                    if !messagesAreStale { reconcileOutgoing(with: next, threadID: id) }
                    if result.permissionGranted { markSelectedMessagesSeen(id) }
                    if !messagesAreStale { localMessageRevision = revision }
                } catch {
                    if !Task.isCancelled, context == contextGeneration, generation == token {
                        invalidateHistoryScope(id)
                        messagesAreStale = !messages.isEmpty
                        messagesComplete = false
                        messagesLoadState = .failed
                        service.report(error)
                    }
                }
            } while messageReadRequested && !Task.isCancelled
        }
        selectionReadTask = task
        await waitForSelectionRead()
    }
    private func markSelectedMessagesSeen(_ id: String) {
        guard !messagesAreStale, messagesVisible, !staleThreadIDs.contains(id),
            let device = seenDevice, let thread = messageThreadIndex[id]
        else { return }
        let marker = seenState.threads[device]?[id]
        guard marker?.timestamp != thread.updatedAtEpochMilliseconds || marker?.unread != thread.unreadCount else {
            return
        }
        seenState.markSeen(thread, device: device)
        saveSeenState()
    }
    private func waitForSelectionRead() async {
        let waiter = UUID()
        await withTaskCancellationHandler {
            guard !Task.isCancelled else {
                if selectionReadWaiters.isEmpty { cancelSelectionRead() }
                return
            }
            guard selectionReadTask != nil else { return }
            await withCheckedContinuation { selectionReadWaiters[waiter] = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let continuation = selectionReadWaiters.removeValue(forKey: waiter) else { return }
                continuation.resume()
                if selectionReadWaiters.isEmpty { cancelSelectionRead() }
            }
        }
    }
    func cancelSelectionRead() {
        selectionReadOwner = UUID()
        selectionReadTask?.cancel()
        selectionReadTask = nil
        selectionReadID = nil
        selectionReadRevision = nil
        messageReadRequested = false
        finishSelectionReadWaiters()
    }
    private func finishSelectionReadWaiters() {
        let waiters = selectionReadWaiters.values
        selectionReadWaiters = [:]
        for continuation in waiters { continuation.resume() }
    }
    enum MessageThreadUpdate { case inventory, pushedChanges }
    func updateThreads(
        _ response: AndroidMessageThreadResponse, source: MessageThreadUpdate = .inventory,
        freshness: SnapshotFreshness = SnapshotFreshness(), capturedComplete: Bool = false, explicitRead: Bool = false
    ) {
        messageHistoryVersion += 1
        threadsAreStale = !readEvidenceIsFresh(freshness)
        if !response.permissionGranted, !threadsAreStale { revokeOfflineMessages() }
        if threadsAreStale && !response.permissionGranted {
            staleThreadIDs.formUnion(threads.filter { !$0.id.hasPrefix("local:") }.map(\.id))
            threadsComplete = false
            threadsCapturedComplete = false
            threadsLoadState = explicitRead ? .failed : .notRequested
            if explicitRead, messagesLoadState == .loading { messagesLoadState = .failed }
            return
        }
        messagePagingAvailable = response.pagingAvailable == true
        let hadLimits = mmsLimitsAvailable
        mmsLimitsAvailable = response.mmsLimitsAvailable == true
        if !hadLimits && mmsLimitsAvailable && draftKeys.contains(where: { drafts[$0].attachment?.fileURL != nil }) {
            scheduleMessageLimitsRefresh()
        }
        threadsComplete = !threadsAreStale && response.permissionGranted && response.complete == true
        if source == .inventory {
            threadsCapturedComplete = response.permissionGranted && capturedComplete
        } else if response.complete == true || !response.permissionGranted {
            threadsCapturedComplete = response.permissionGranted && response.complete == true
        }
        threadsLoadState =
            threadsAreStale && !capturedComplete && !explicitRead
            ? .notRequested : response.permissionGranted ? .loaded : .failed
        var next = response.permissionGranted ? response.threads.uniqueIdentities() : []
        for thread in next { rememberPhoneNumberIdentities(thread.phoneNumberIdentity, fields: thread.fieldsV2) }
        let observedIDs = Set(next.map(\.id))
        if threadsAreStale { staleThreadIDs.formUnion(observedIDs) } else { staleThreadIDs.subtract(observedIDs) }
        if response.permissionGranted {
            if response.complete != true || threadsAreStale {
                let ids = Set(next.map(\.id))
                let retained = threads.filter { !$0.id.hasPrefix("local:") && !ids.contains($0.id) }
                staleThreadIDs.formUnion(retained.map(\.id))
                next.append(contentsOf: retained)
            }
            for local in threads where local.id.hasPrefix("local:") {
                if let actual = next.first(where: { recipientKey($0.address) == recipientKey(local.address) }) {
                    if hasDraft(for: local.id) {
                        drafts.move(from: local.id, to: actual.id)
                        draftKeys.remove(local.id)
                        draftKeys.insert(actual.id)
                    }
                    for index in outgoingMessages.indices where outgoingMessages[index].threadID == local.id {
                        outgoingMessages[index].threadID = actual.id
                    }
                    if selected == local.id {
                        selected = actual.id
                        generation = UUID()
                        messagesLoadState = .notRequested
                    }
                } else {
                    next.append(local)
                }
            }
            next.sort { $0.updatedAtEpochMilliseconds > $1.updatedAtEpochMilliseconds }
        }
        staleThreadIDs.formIntersection(next.filter { !$0.id.hasPrefix("local:") }.map(\.id))
        if !staleThreadIDs.isEmpty { threadsComplete = false }
        if threadsComplete {
            messageHistoryCache = messageHistoryCache.filter { observedIDs.contains($0.key) }
            messageHistoryLRU.removeAll { !observedIDs.contains($0) }
        }
        if threads != next { threads = next }
        if !threadsAreStale, let device = seenDevice {
            var reconciled = seenState
            reconciled.reconcile(next.filter { !staleThreadIDs.contains($0.id) }, device: device)
            if seenState != reconciled {
                seenState = reconciled
                saveSeenState()
            }
        }
        if response.permissionGranted, (capturedComplete || response.complete == true),
            let device = service.status?.deviceID
        {
            persistOfflineThreads(threads.filter { !$0.id.hasPrefix("local:") }, device: device)
        } else if !response.permissionGranted, !threadsAreStale {
            revokeOfflineMessages()
        }
        if !threads.contains(where: { $0.id == selected }) {
            generation = UUID()
            cancelSelectionRead()
            selectedHistoryScope = nil
            selectedHistoryFreshness = nil
            selectedHistoryGeneration = nil
            if selected == nil, let first = threads.first, draftKeys.contains(unselectedDraftKey) {
                drafts.move(from: unselectedDraftKey, to: first.id)
                draftKeys.remove(unselectedDraftKey)
                draftKeys.insert(first.id)
            }
            selected = threads.first?.id
            messages = []
            messagesAreStale = false
            messagesCapturedComplete = false
            messagesComplete = false
            messagesLoadState = .notRequested
        }
    }
    func applyRemoteThreads(
        _ response: AndroidMessageThreadResponse, freshness: SnapshotFreshness = SnapshotFreshness(),
        contentRevision: String? = nil
    ) async {
        if readEvidenceIsFresh(freshness), contentRevision == nil { messageContentVerified = false }
        if readEvidenceIsFresh(freshness), let observation = freshness.observation, observation.delivery == .live,
            observation.domain == .messages,
            observation.sourceEpoch == service.status?.subscriptionsSourceEpoch, let contentRevision
        {
            messageContentRevision = contentRevision
            messageContentEpoch = observation.sourceEpoch
            messageContentVerified = true
            messageContentStatusRevision = service.status?.messageRevision
            if response.permissionGranted, threadsLoadState == .loaded, threadsCapturedComplete,
                response.pagingAvailable == true, response.complete == false,
                messageInventoryContentRevision == contentRevision, let scope = readCacheScope(messages: true),
                scope == messageInventoryScope
            {
                threadsLoadState = .loaded
                return
            }
        }
        guard service.allows(.messages) else {
            if !service.isConnected {
                messageContentVerified = false
                threadSnapshotVersion += 1
                threadsAreStale = !threads.isEmpty
                messagesAreStale = !messages.isEmpty
                staleThreadIDs.formUnion(threads.filter { !$0.id.hasPrefix("local:") }.map(\.id))
                return
            }
            guard contentFeatureDenied(.messages, status: service.status) else { return }
            revokeOfflineMessages()
            threads = []
            messages = []
            threadsAreStale = false
            staleThreadIDs = []
            messagesAreStale = false
            messagesCapturedComplete = false
            messagesComplete = false
            threadsCapturedComplete = false
            threadsLoadState = .notRequested
            messagesLoadState = .notRequested
            return
        }
        if readEvidenceIsFresh(freshness), response.permissionGranted, response.complete == false,
            response.pagingAvailable == true,
            let device = service.status?.deviceID
        {
            guard permitsContentRead else { return }
            let key = MessagePagedPushKey(
                deviceID: device, revision: service.status?.messageRevision,
                sourceEpoch: freshness.observation?.sourceEpoch, response: response)
            if lastMessagePagedPush == key && lastMessagePagedPushContentRevision == contentRevision { return }
            lastMessagePagedPush = key
            lastMessagePagedPushContentRevision = contentRevision
            localMessageCapturedRevision = nil
            threadSnapshotVersion += 1
            if permitsContentRead { await refreshMessages(includeHistory: messagesVisible) }
            return
        }
        lastMessagePagedPush = nil
        lastMessagePagedPushContentRevision = nil
        localMessageCapturedRevision = nil
        threadSnapshotVersion += 1
        updateThreads(response, source: .pushedChanges, freshness: freshness)
        if !threadsAreStale {
            localMessageRevision = service.status?.messageRevision
            if messagesVisible, permitsContentRead { await readSelectedMessages(changed: true, automatic: true) }
        }
    }
    func send(number: String, body: String) async -> Bool {
        await sendMessage(number: number, body: body, draftKey: activeDraftKey)
    }
    var canSend: Bool {
        service.status?.sendReady == true && service.allows(.messages) && !sending && !messageRecordCleanupInProgress
            && !removedMessageDevices.contains(service.status?.deviceID ?? "")
    }
    func hasUnresolvedMessageParticipants(in threadID: String) -> Bool {
        reconcileRecipientComparisonCountry()
        if let cached = recipientValidationCache[threadID] { return cached }
        let result = computeUnresolvedMessageParticipants(in: threadID)
        recipientValidationCache[threadID] = result
        return result
    }
    private func computeUnresolvedMessageParticipants(in threadID: String) -> Bool {
        recipientValidationPasses += 1
        if messageThreadIndex[threadID]?.participantsResolved == false
            || messages.contains(where: { $0.threadID == threadID && $0.participantsResolved == false })
        {
            return true
        }
        guard let thread = messageThreadIndex[threadID],
            let recipient = PhoneRecipient.validated(thread.address)
        else { return false }
        return messages.contains { row in
            guard row.threadID == threadID, let fields = row.fieldsV2, !fields.group else { return false }
            return fields.participants.contains {
                !$0.isSelf
                    && (PhoneRecipient.validated($0.address) == nil
                        || recipientKey($0.address) != recipientKey(recipient))
            }
        }
    }
    func messageRecipientActionsAvailable(in threadID: String) -> Bool {
        guard !staleThreadIDs.contains(threadID), !(selected == threadID && messagesAreStale),
            !hasUnresolvedMessageParticipants(in: threadID),
            let thread = messageThreadIndex[threadID]
        else { return false }
        return PhoneRecipient.validated(thread.address, forMessage: false) != nil
    }
    private func verifiedGroupRecipients(in threadID: String) -> [String]? {
        guard service.status?.groupMMSRepliesSupported == true,
            !staleThreadIDs.contains(threadID), !(selected == threadID && messagesAreStale),
            !hasUnresolvedMessageParticipants(in: threadID),
            let fields = messageThreadIndex[threadID]?.fieldsV2, fields.group
        else { return nil }
        let people = fields.participants.filter { !$0.isSelf }
        let numbers = people.compactMap { PhoneRecipient.validated($0.address) }
        guard numbers.count == people.count, (2...20).contains(numbers.count),
            Set(numbers.map(recipientKey)).count == numbers.count
        else { return nil }
        return numbers
    }
    func replyAvailability(in threadID: String) -> MessageReplyAvailability {
        guard let thread = messageThreadIndex[threadID] else {
            return threadID.hasPrefix("local:") ? .allowed : .participantsUnknown
        }
        if hasUnresolvedMessageParticipants(in: threadID) { return .participantsUnknown }
        if let fields = thread.fieldsV2 {
            return fields.group && verifiedGroupRecipients(in: threadID) == nil ? .groupUnsupported : .allowed
        }
        if thread.address.contains(",")
            || messages.contains(where: { $0.threadID == threadID && $0.fieldsV2?.group == true })
        {
            return .groupUnsupported
        }
        if messages.contains(where: { $0.threadID == threadID && $0.kind == "mms" }) { return .participantsUnknown }
        if !threadID.hasPrefix("local:"),
            !messages.contains(where: { $0.threadID == threadID }) || messagesLoadState != .loaded
        {
            return .participantsUnknown
        }
        return .allowed
    }
    func sendDraft() async {
        guard let selected else { return }
        await sendDraft(in: selected)
    }
    func sendDraft(in threadID: String) async {
        guard let thread = messageThreadIndex[threadID] else { return }
        _ = await sendMessage(number: thread.address, body: drafts[threadID].text, draftKey: threadID)
    }
    func sendNewMessage(to number: String) async -> Bool {
        await sendMessage(number: number, body: newMessageDraft, draftKey: newMessageDraftKey)
    }
    func retryMessage(_ id: String) async {
        guard sendDetails[id]?.canRetry == true,
            let message = outgoingMessages.first(where: { $0.id == id })
        else { return }
        _ = await sendMessage(number: message.number, body: message.body, draftKey: message.threadID, retry: message)
    }
    func resendPartialMessage(_ id: String, duplicatesConfirmed: Bool) async {
        guard duplicatesConfirmed, sendDetails[id]?.needsDuplicateConfirmation == true,
            let message = outgoingMessages.first(where: { $0.id == id })
        else { return }
        _ = await sendMessage(number: message.number, body: message.body, draftKey: message.threadID, retry: message)
    }
    private func ensureThread(number: String) -> String {
        if let thread = thread(forNumber: number) { return thread.id }
        let id = "local:" + recipientKey(number)
        let contact = contacts.first { recipientKey($0.number) == recipientKey(number) }
        var thread = AndroidMessageThread(
            id: id, displayName: contact?.name ?? number, address: number,
            lastMessage: "", updatedAtEpochMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000), unreadCount: 0)
        thread.phoneNumberIdentity = phoneNumberIdentities[PhoneRecipient.normalized(number)]
        threads.insert(thread, at: 0)
        return id
    }
    private func sendMessage(
        number: String, body: String, draftKey: String,
        retry: LocalOutgoingMessage? = nil
    ) async -> Bool {
        await restoreMessagesIfNeeded()
        if messagePersistenceFailure != nil { await retryMessagePersistence() }
        guard messagePersistenceFailure == nil else { return false }
        let session: MessageAttachmentsController
        if let retry {
            session = outgoingAttachments[retry.id] ?? MessageAttachmentsController(service: service)
        } else {
            session = attachmentSession(for: draftKey)
        }
        let groupRecipients = verifiedGroupRecipients(in: retry?.threadID ?? draftKey)
        let number = groupRecipients?.joined(separator: ",") ?? number
        let groupMMS = groupRecipients != nil
        guard canSend, groupMMS || PhoneRecipient.validated(number) != nil,
            !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.fileURL != nil,
            let device = service.status?.deviceID
        else { return false }
        messageSendFailure = nil
        messageSendSizeFailure = nil
        guard body.utf16.count <= 10_000 else {
            messageSendFailure = .size
            messageSendSizeFailure = MessageSizeFailure(
                source: .appBody, maximum: 10_000, actual: Int64(body.utf16.count))
            return false
        }
        if threads.contains(where: { $0.id == draftKey }) {
            let availability = replyAvailability(in: draftKey)
            guard availability == .allowed else {
                messageSendFailure = availability == .groupUnsupported ? .groupUnsupported : .participantsUnknown
                return false
            }
        }
        expireConfirmedMessageReceipts()
        guard outgoingMessages.count < MessageRecordCleanupPreview.maximumRecords else {
            messageSendFailure = .space
            return false
        }
        let context = contextGeneration
        sending = true
        defer { if context == contextGeneration { sending = false } }
        if !groupMMS {
            do { try await resolvePhoneNumberForSending(number) } catch {
                guard context == contextGeneration else { return false }
                messageSendFailure = .init(error)
                service.report(error)
                return false
            }
        }
        let id = UUID().uuidString.lowercased()
        activeMessageSendIDs.insert(id)
        defer { if context == contextGeneration { activeMessageSendIDs.remove(id) } }
        let threadID = retry?.threadID ?? (groupMMS ? draftKey : ensureThread(number: number))
        let subscription = retry?.subscriptionID ?? drafts[draftKey].subscriptionID
        let item = LocalOutgoingMessage(
            id: id, threadID: threadID, number: number, body: body,
            timestamp: Int64(Date().timeIntervalSince1970 * 1_000), subscriptionID: subscription,
            attachmentName: session.fileURL?.lastPathComponent)
        if let retry {
            receiptTasks.removeValue(forKey: retry.id)?.cancel()
            if sendDetails[retry.id]?.phase == .partial {
                sendDetails[retry.id]?.replacementID = id
            } else {
                outgoingMessages.removeAll { $0.id == retry.id }
                sendDetails.removeValue(forKey: retry.id)
            }
            outgoingAttachments.removeValue(forKey: retry.id)
        }
        outgoingMessages.append(item)
        outgoingAttachments[id] = session
        let requestID = UUID().uuidString.lowercased()
        sendDetails[id] = MessageSendDetail(
            receiptAction: session.fileURL == nil && !groupMMS ? "smsReceipt" : "mmsReceipt",
            transportRequestID: requestID, actionReceiptResult: .unknown)
        session.onUpload = { [weak self] done, total in
            self?.sendDetails[id]?.phase = .uploading
            self?.sendDetails[id]?.bytesSent = done
            self?.sendDetails[id]?.bytesTotal = total
        }
        if retry == nil {
            if drafts[draftKey].text == body { drafts[draftKey].text = "" }
            drafts[draftKey].attachment = nil
            attachmentChanges.removeValue(forKey: draftKey)
        }
        if draftKey == newMessageDraftKey {
            generation = UUID()
            selected = threadID
            if !restoreHistory(threadID, reuse: false) {
                messages = []
                messagesCapturedComplete = false
                messagesComplete = false
                messagesAreStale = false
                messagesLoadState = threadID.hasPrefix("local:") ? .loaded : .notRequested
            }
            if !threadID.hasPrefix("local:") { Task { [weak self] in await self?.readSelectedMessages() } }
        }
        latestID = id
        var submitted = false
        do {
            persistMessages()
            await journalWriteTask?.value
            guard messagePersistenceFailure == nil else { throw ProductError.remote("storage") }
            let resolvedSIM = try await preflightMMS(session: session, body: body, requestedSIM: subscription)
            let attachment = try await session.upload(target: device)
            guard context == contextGeneration, service.status?.deviceID == device else {
                throw ProductError.changedDevice
            }
            var parameters = ["id": id, "number": number, "body": body, "subscriptionID": resolvedSIM]
            if !threadID.hasPrefix("local:") { parameters["threadID"] = threadID }
            if let attachment { parameters["attachmentID"] = attachment }
            sendDetails[id]?.phase = .submitted
            persistMessages()
            await journalWriteTask?.value
            guard messagePersistenceFailure == nil else { throw ProductError.remote("storage") }
            submitted = true
            let receipt: MessageSendReceipt = try await service.phoneRequest(
                attachment == nil && !groupMMS ? "sendSMS" : "sendMMS", parameters: parameters, feature: .messages,
                target: device, requestID: requestID)
            guard context == contextGeneration else { return false }
            guard receipt.id == id else { throw ProductError.invalidFile }
            applyMessageReceipt(receipt)
            watchReceipt(id: id)
            return sendDetails[id]?.phase != .failed
        } catch {
            guard context == contextGeneration else { return false }
            let definite: Bool
            if case ProductError.remote(let code) = error {
                definite = [
                    "sim", "permission", "disabled", "paused", "size", "space", "unsupported", "identity", "expired",
                    "storage", "group_reply_unsupported",
                ].contains(code)
            } else {
                definite = !submitted
            }
            if !submitted || definite {
                if case ProductError.remote("expired") = error { session.restoreTransfer(nil, device: device) }
                let size =
                    error as? MessageSizeFailure
                    ?? (MessageSendDetail.Failure(error) == .size ? MessageSizeFailure(source: .unknownRemote) : nil)
                setMessagePhase(id, .failed, failure: .init(error), sizeFailure: size)
                return false
            }
            setMessagePhase(id, .checking)
            watchReceipt(id: id)
            return true
        }
    }
    func setMessagePhase(
        _ id: String, _ phase: MessageSendDetail.Phase, failure: MessageSendDetail.Failure? = nil,
        sizeFailure: MessageSizeFailure? = nil
    ) {
        guard let index = outgoingMessages.firstIndex(where: { $0.id == id }) else { return }
        sendDetails[id]?.phase = phase
        sendDetails[id]?.failure = failure
        sendDetails[id]?.sizeFailure = sizeFailure
        if phase == .sent || phase == .delivered { sendDetails[id]?.actionReceiptResult = .confirmed }
        if phase == .failed,
            sendDetails[id]?.actionReceiptResult == nil || sendDetails[id]?.actionReceiptResult == .unknown
        {
            sendDetails[id]?.actionReceiptResult = .failed(.rejected)
        }
        outgoingMessages[index].state = legacyState(phase)
        if phase == .sent || phase == .delivered { outgoingAttachments.removeValue(forKey: id) }
        persistMessages()
    }
    private func reconcileOutgoing(with messages: [AndroidTextMessage], threadID: String) {
        let retained = MessageReceiptRetention.retained(outgoingMessages)
        let ids = Set(retained.map(\.id))
        for id in receiptTasks.keys where !ids.contains(id) { receiptTasks.removeValue(forKey: id)?.cancel() }
        sendDetails = sendDetails.filter { ids.contains($0.key) }
        if retained != outgoingMessages {
            outgoingMessages = retained
            persistMessages()
        }
    }
    func subscriptionLabel(_ subscriptionID: String) -> String? {
        guard let resolved = Int(subscriptionID), let slot = subscriptions.first(where: { $0.id == resolved })?.slot,
            slot >= 0
        else { return nil }
        return L10n.render("SIM \(slot + 1)")
    }
    func applyMessageReceipt(_ receipt: MessageSendReceipt) {
        guard let index = outgoingMessages.firstIndex(where: { $0.id == receipt.id }) else { return }
        let id = receipt.id
        if let actual = receipt.actualSubscriptionID { sendDetails[id]?.actualSubscriptionID = actual }
        if let provider = receipt.providerID { outgoingMessages[index].providerID = provider }
        if let count = receipt.partsTotal { sendDetails[id]?.partsTotal = count }
        if let count = receipt.partsSent { sendDetails[id]?.partsSent = max(sendDetails[id]?.partsSent ?? 0, count) }
        if let count = receipt.partsDelivered {
            sendDetails[id]?.partsDelivered = max(sendDetails[id]?.partsDelivered ?? 0, count)
        }
        let phase: MessageSendDetail.Phase
        switch receipt.state {
        case "sent": phase = .sent
        case "delivered": phase = .delivered
        case "failed": phase = (receipt.partsSent ?? 0) > 0 ? .partial : .failed
        case "partial", "partially_sent": phase = .partial
        case "accepted", "submitted", "queued": phase = .submitted
        default: phase = .unknown
        }
        if sendDetails[id]?.phase == .delivered || (sendDetails[id]?.phase == .sent && phase != .delivered) {
            persistMessages()
            return
        }
        if sendDetails[id]?.phase == .failed && [.unknown, .submitted, .checking].contains(phase) { return }
        setMessagePhase(id, phase, failure: receipt.sizeFailure == nil ? nil : .size, sizeFailure: receipt.sizeFailure)
        if id == latestID {
            switch phase {
            case .sent: sendState = L10n.render("전송됨")
            case .delivered: sendState = L10n.render("수신 확인됨")
            case .failed: sendState = L10n.render("실패")
            default: sendState = ""
            }
        }
    }
    func resumeMessageReceipts() {
        guard service.isConnected, service.allows(.messages) else { return }
        for item in outgoingMessages { watchReceipt(id: item.id) }
    }
    func watchReceipt(id: String) {
        guard service.isConnected, service.allows(.messages), !messageRecordCleanupInProgress,
            receiptTasks[id] == nil, let detail = sendDetails[id],
            ![.delivered, .failed, .partial].contains(detail.phase),
            !(detail.receiptAction == "mmsReceipt" && detail.phase == .sent)
        else { return }
        guard receiptTasks.count < 32 else {
            if detail.phase != .sent && detail.phase != .unknown { setMessagePhase(id, .unknown) }
            return
        }
        let context = contextGeneration
        checkingMessageIDs.insert(id)
        receiptTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if context == contextGeneration {
                    receiptTasks.removeValue(forKey: id)
                    finishReceiptChecking(id)
                }
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(receiptDeadlineSeconds))
            while ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .seconds(receiptPollSeconds)) } catch { return }
                guard !Task.isCancelled, context == contextGeneration else { return }
                await checkMessageAgain(id, resumeWatching: false)
                guard let current = sendDetails[id] else { return }
                if [.delivered, .failed, .partial].contains(current.phase)
                    || (current.receiptAction == "mmsReceipt" && current.phase == .sent)
                {
                    return
                }
            }
            if let phase = sendDetails[id]?.phase, ![.sent, .delivered, .failed, .partial, .unknown].contains(phase) {
                setMessagePhase(id, .unknown)
            }
            if messageReceiptCheckResults[id] == nil { messageReceiptCheckResults[id] = receiptCheckResult(for: id) }
        }
    }
}
