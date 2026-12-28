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
        get { draftSubscriptionID(for: activeDraftKey) }
        set { setDraftSubscriptionID(newValue, for: activeDraftKey) }
    }
    var newMessageSubscriptionID: String {
        get { draftSubscriptionID(for: newMessageDraftKey) }
        set { setDraftSubscriptionID(newValue, for: newMessageDraftKey) }
    }
    var attachments: MessageAttachmentsController { attachmentSession(for: activeDraftKey) }
    var newMessageAttachments: MessageAttachmentsController { attachmentSession(for: newMessageDraftKey) }
    private func attachmentSession(for key: String) -> MessageAttachmentsController {
        if let session = drafts[key].attachment { return session }
        pruneEmptyDrafts(keeping: key)
        let session = MessageAttachmentsController(service: service, saves: attachmentSaves)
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
                || draft.subscriptionID != nil || draft.attachment?.fileURL != nil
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
            query: search, unreadOnly: unreadOnly, device: messageContentDevice, seen: seenState,
            includeViewed: includeViewed, title: conversationTitle)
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
    func typeDraftText(_ text: String, for threadID: String) {
        draftTyping.objectWillChange.send()
        draftKeys.insert(threadID)
        drafts[threadID].text = text
        draftWriteTask?.cancel()
        draftWriteTask = Task { [weak self, draftWriteDelay] in
            do { try await Task.sleep(for: draftWriteDelay) } catch { return }
            self?.writeTypedDrafts()
        }
    }
    func writeTypedDrafts() {
        guard draftWriteTask != nil else { return }
        objectWillChange.send()
        persistMessages()
    }
    func writeDraftsBeforeQuit() async {
        writeTypedDrafts()
        guard let write = journalWriteTask else { return }
        _ = try? await withOperationDeadline(timeout: MessagePolicy.draftQuitWait) { await write.value }
    }
    func draftAttachments(for threadID: String) -> MessageAttachmentsController { attachmentSession(for: threadID) }
    func draftSubscriptionID(for threadID: String) -> String { drafts[threadID].subscriptionID ?? "" }
    func setDraftSubscriptionID(_ id: String, for threadID: String) {
        objectWillChange.send()
        draftKeys.insert(threadID)
        drafts[threadID].subscriptionID = id
        persistMessages()
    }
    func hasDraft(for threadID: String) -> Bool {
        !drafts[threadID].text.isEmpty || drafts[threadID].attachment?.fileURL != nil
            || (threadID == newMessageDraftKey && newMessageComposition.isComposing)
    }
    func unreadCount(for thread: AndroidMessageThread) -> Int {
        thread.unreadCount
    }
    func setMessagesVisible(_ visible: Bool) {
        messagesVisible = visible
        if visible {
            Task { await readSelectedMessages(automatic: true) }
        } else {
            writeTypedDrafts()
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
    func readThreads(ifMissing threadID: String? = nil) async {
        if let threadID, messageThreadIndex[threadID] != nil { return }
        await refreshMessages(includeHistory: false, force: true)
        if refreshingMessages { await withCheckedContinuation { messageRefreshWaiters.append($0) } }
    }
    func refreshMessages(includeHistory: Bool = true, force: Bool = false) async {
        guard force || messageRefreshForceRequested || permitsContentRead else { return }
        messageRefreshForceRequested = messageRefreshForceRequested || force || ContentDownloadExecution.userInitiated
        refreshRequested = true
        refreshHistoryRequested = refreshHistoryRequested || includeHistory
        guard !refreshingMessages else { return }
        refreshingMessages = true
        offlineReads.enter()
        let refreshContext = contextGeneration
        defer {
            offlineReads.leave()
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
            if !force, threadsComplete, threadsLoadState == .loaded,
                let scope = readCacheScope(messages: true), scope == messageInventoryScope
            {
                if includeHistory { await readSelectedMessages(automatic: true) }
                continue
            }
            let context = contextGeneration
            let snapshot = threadSnapshotVersion
            let readScope = readCacheScope(messages: true)
            let readEpoch = service.status?.subscriptionsSourceEpoch
            let previouslyComplete = threadsComplete
            let revision = service.status?.messageRevision
            let previousThread = threads.first { $0.id == selected }
            guard service.allows(.messages), let target = service.status?.deviceID else { return }
            let shown = threadsLoadState
            threadsLoadState = .loading
            defer { if context == contextGeneration, threadsLoadState == .loading { threadsLoadState = shown } }
            do {
                let data: AndroidMessageThreadResponse
                let freshness: SnapshotFreshness
                if let paged = pagedThreadList {
                    data = paged
                    freshness = .stale
                } else {
                    let read: ObservedProductRead<AndroidMessageThreadResponse> =
                        try await AutomaticReadExecution.$prefetch.withValue(!force) {
                            try await service.phoneRequest("threads", feature: .messages, target: target)
                        }
                    data = read.value
                    freshness = SnapshotFreshness(
                        evidence: read.evidence,
                        legacy: service.status?.protocolVersion == 1 && data.pagingAvailable != true)
                }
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
                        complete.complete = captured.complete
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
                        updateThreads(
                            complete, freshness: freshness, capturedComplete: captured.complete, explicitRead: true)
                        if unchanged, readScope == nil, threadsComplete, let observation = freshness.observation,
                            observation.delivery == .live, observation.domain == .messages,
                            observation.sourceEpoch == readEpoch
                        {
                            messageContentRevision = nil
                            messageContentEpoch = readEpoch
                            messageContentStatusRevision = revision
                            messageContentVerified = true
                        }
                        messageInventoryScope = unchanged ? capturedScope(freshness, messages: true) : nil
                        messageInventoryContentRevision = messageContentRevision
                        if !captured.complete { forgetPagedSummary() }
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
                do { try await refreshSubscriptions(feature: .messages, reuseCurrent: true) } catch {
                    if context == contextGeneration { subscriptionsDevice = nil }
                }
            } catch {
                guard context == contextGeneration else { return }
                guard snapshot == threadSnapshotVersion else { continue }
                if snapshot == threadSnapshotVersion, target == service.status?.deviceID, service.allows(.messages),
                    !Task.isCancelled
                {
                    if case ProductError.remote("source_changed") = error {
                        forgetPagedSummary()
                        messageInventoryScope = nil
                        refreshRequested = refreshRequested || revision != service.status?.messageRevision
                        refreshHistoryRequested = refreshHistoryRequested || includeHistory
                        continue
                    }
                    threadsLoadState = .failed
                    threadsComplete = false
                    threadsAreStale = true
                    forgetPagedSummary()
                    if previouslyComplete {
                        staleThreadIDs.formUnion(threads.filter { !$0.id.hasPrefix("local:") }.map(\.id))
                    }
                }
                if force { service.report(error) }
            }
        } while refreshRequested && !Task.isCancelled
    }
    private var pagedThreadList: AndroidMessageThreadResponse? {
        let abilities = service.negotiatedCapabilities
        guard service.activeTransport == .local, abilities.isSuperset(of: ["pagedLists", "messageFieldsV2"]) else {
            return nil
        }
        var list = AndroidMessageThreadResponse(permissionGranted: true, threads: [])
        list.pagingAvailable = true
        list.mmsLimitsAvailable = abilities.contains("mmsLimitsV2")
        return list
    }
    private func forgetPagedSummary() {
        lastMessagePagedPush = nil
        lastMessagePagedPushContentRevision = nil
        localMessageCapturedRevision = nil
    }
    private func beginSelection(_ id: String) {
        writeTypedDrafts()
        generation = UUID()
        cancelSelectionRead()
        selected = id
        if !restoreHistory(id) {
            selectedHistoryScope = nil
            selectedHistoryFreshness = nil
            selectedHistoryGeneration = nil
            messages = []
            messagesAreStale = false
            messagesCapturedComplete = false
            messagesComplete = false
            messagesLoadState = id.hasPrefix("local:") ? .loaded : .notRequested
        }
    }
    func selectListedThread(_ id: String, targetMessageID: String?, selection: UUID) async {
        guard !Task.isCancelled, generation == selection else { return }
        if messageThreadIndex[id] == nil { await readThreads() }
        guard !Task.isCancelled, generation == selection, messageThreadIndex[id] != nil else { return }
        await select(id, targetMessageID: targetMessageID)
    }

    func select(_ id: String, clearDraft: Bool = true, targetMessageID: String? = nil) async {
        readUndo = nil
        if selected != id { beginSelection(id) }
        let missing = targetMessageID.map { target in !messages.contains { $0.id == target } } ?? false
        showAsRead(id)
        defer { if openingThread?.thread.id == id { openingThread = nil } }
        await readSelectedMessages(changed: missing)
    }
    private func showAsRead(_ id: String) {
        guard messagesVisible, service.isConnected, service.allows(.messages), let device = seenDevice,
            let thread = messageThreadIndex[id], thread.unreadCount > 0,
            seenState.macEvidence(thread, device: device) != .seen
        else { return }
        openingThread = (device, thread)
    }
    func shownEvidence(_ thread: AndroidMessageThread, device: String) -> PhoneSeenState.MacEvidence {
        if let openingThread, openingThread.device == device, openingThread.thread == thread { return .seen }
        return seenState.macEvidence(thread, device: device)
    }

    func readMessageHistory(_ id: String, target: String, automatic: Bool = false) async throws
        -> (result: AndroidTextMessageResponse, freshness: SnapshotFreshness, complete: Bool)
    {
        if messagePagingAvailable {
            let captured = try await collectMessagePages(
                "messages", query: ["id": .string(id)], automatic: automatic, as: AndroidTextMessage.self)
            return (.init(permissionGranted: true, messages: captured.rows), captured.freshness, captured.complete)
        }
        let read: ObservedProductRead<AndroidTextMessageResponse> = try await AutomaticReadExecution.$prefetch
            .withValue(automatic) {
                try await service.phoneRequest("messages", parameters: ["id": id], feature: .messages, target: target)
            }
        let legacy = service.status?.protocolVersion == 1
        return (read.value, SnapshotFreshness(evidence: read.evidence, legacy: legacy), read.evidence != nil || legacy)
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
        if restoreHistory(id), !changed, messagesComplete {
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
                    let (result, freshness, capturedComplete) = try await readMessageHistory(
                        id, target: target, automatic: automatic)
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
                    var live = result.permissionGranted ? result.messages.uniqueIdentities() : []
                    let unavailable = live.first?.unavailableRCS ?? []
                    if !unavailable.isEmpty { live[0].unavailableRCS = nil }
                    let previous =
                        retainedReadDevice == target ? currentHistory(id, device: target)?.rows ?? messages : []
                    let next = Self.retainingRCS(unavailable, in: live, from: previous, thread: id)
                    if messages != next { messages = next }
                    let unchanged =
                        readScope == readCacheScope(messages: true) && revision == service.status?.messageRevision
                        && readEpoch == service.status?.subscriptionsSourceEpoch
                    messagesAreStale = !readEvidenceIsFresh(freshness) || !unchanged
                    let missing = result.permissionGranted && newestIncomingIsMissing(id, in: live)
                    let incoming = next.lazy.filter { !$0.isOutgoing }
                    let latest = incoming.last?.id
                    let coversUnread =
                        unavailable.isEmpty
                        || incoming.filter { $0.isUnread ?? ($0.id == latest) }.count
                            >= (messageThreadIndex[id]?.unreadCount ?? 0)
                    messagesCapturedComplete = capturedComplete && result.permissionGranted && !missing && coversUnread
                    messagesComplete = messagesCapturedComplete && !messagesAreStale
                    messagesLoadState = result.permissionGranted && !(missing && next.isEmpty) ? .loaded : .failed
                    if !messagesAreStale, result.permissionGranted { reconcileOutgoing(with: live, threadID: id) }
                    if result.permissionGranted {
                        selectedHistoryScope =
                            unchanged && messagesCapturedComplete ? capturedScope(freshness, messages: true) : nil
                        selectedHistoryFreshness = freshness
                        selectedHistoryGeneration = token
                        let coversNewest =
                            !missing || (next.count > live.count && !newestIncomingIsMissing(id, in: next))
                        await storeHistory(
                            id, rows: next, freshness: freshness, complete: messagesCapturedComplete,
                            scope: selectedHistoryScope,
                            unavailableRCS: capturedComplete && coversNewest ? unavailable : [])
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
                    if result.permissionGranted, coversUnread { markSelectedMessagesSeen(id) }
                    if !messagesAreStale { localMessageRevision = revision }
                } catch {
                    if !Task.isCancelled, context == contextGeneration, generation == token {
                        invalidateHistoryScope(id)
                        messagesAreStale = !messages.isEmpty
                        messagesComplete = false
                        messagesLoadState = .failed
                        if !automatic { service.report(error) }
                    }
                }
            } while messageReadRequested && !Task.isCancelled
        }
        selectionReadTask = task
        await waitForSelectionRead()
    }
    private func newestIncomingIsMissing(_ id: String, in rows: [AndroidTextMessage]) -> Bool {
        guard !threadsAreStale, !staleThreadIDs.contains(id),
            let newest = messageThreadIndex[id]?.newestIncomingAtEpochMilliseconds, newest > 0
        else { return false }
        return !rows.contains { !$0.isOutgoing && $0.sentAtEpochMilliseconds >= newest }
    }
    private func markSelectedMessagesSeen(_ id: String) {
        guard !messagesAreStale, messagesVisible, !staleThreadIDs.contains(id),
            !newestIncomingIsMissing(id, in: messages),
            let device = seenDevice, let thread = messageThreadIndex[id]
        else { return }
        var updated = seenState
        guard updated.markSeen(thread, device: device) else { return }
        seenState = updated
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
        if messagesLoadState == .loading {
            messagesLoadState = messagesCapturedComplete || !messages.isEmpty ? .loaded : .notRequested
        }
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
        let hadLimits = canReadMMSLimits
        mmsLimitsAvailable = response.mmsLimitsAvailable == true
        if !hadLimits && canReadMMSLimits && draftKeys.contains(where: { drafts[$0].attachment?.fileURL != nil }) {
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
                retainMissingThreads(from: threads, in: &next, excluding: observedIDs)
            }
            if threadsComplete { recoverMissingMessageDrafts(keeping: observedIDs) }
            mergeLocalThreads(into: &next)
        }
        staleThreadIDs.formIntersection(next.filter { !$0.id.hasPrefix("local:") }.map(\.id))
        if !staleThreadIDs.isEmpty { threadsComplete = false }
        if threadsComplete {
            messageHistoryCache = messageHistoryCache.filter { observedIDs.contains($0.key) }
            messageHistoryLRU.removeAll { !observedIDs.contains($0) }
        }
        if threads != next { threads = next }
        if !threadsAreStale, !messagePagingAvailable || response.complete != false, let device = seenDevice {
            var reconciled = seenState
            let current = next.filter { !staleThreadIDs.contains($0.id) }
            reconciled.reconcile(current, device: device, complete: threadsComplete)
            if !phoneReads.isEmpty { phoneReads.reconcile(current) }
            if seenState != reconciled {
                seenState = reconciled
                saveSeenState()
            }
        }
        if response.permissionGranted,
            capturedComplete || response.complete == true || (explicitRead && hasPartialPagedThreads),
            let device = service.status?.deviceID
        {
            persistOfflineThreads(device: device)
        } else if !response.permissionGranted, !threadsAreStale {
            revokeOfflineMessages()
        }
        if !threads.contains(where: { $0.id == selected }) {
            if selected != nil { generation = UUID() }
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
        if !threadsAreStale, response.permissionGranted { onFreshThreads?(response.threads, freshness) }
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
                threadsComplete = false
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
        forgetPagedSummary()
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
    var canSend: Bool { canSend(in: selected ?? newMessageDraftKey) }
    private func sendTarget(in key: String, to number: String?) -> String {
        let thread = messageThreadIndex[key]
        let address = number ?? (key == newMessageDraftKey ? newMessageRecipient : thread?.address)
        guard thread?.fieldsV2?.group != true, let address, !address.isEmpty else { return "thread:" + key }
        return "number:" + recipientKey(address)
    }
    func isSending(in key: String, to number: String? = nil) -> Bool {
        sending
            && (sendingDrafts.values.contains(sendTarget(in: key, to: number))
                || outgoingMessages.contains { $0.threadID == key && sendingDrafts[$0.id] != nil })
    }
    func canSend(in key: String, to number: String? = nil) -> Bool {
        service.status?.sendReady == true && service.allows(.messages) && !isSending(in: key, to: number)
            && !messageRecordCleanupInProgress && !removedMessageDevices.contains(service.status?.deviceID ?? "")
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
        !staleThreadIDs.contains(threadID) && canCopyMessageNumber(in: threadID)
    }
    func canCopyMessageNumber(in threadID: String) -> Bool {
        guard !hasUnresolvedMessageParticipants(in: threadID), let thread = messageThreadIndex[threadID] else {
            return false
        }
        return PhoneRecipient.validated(thread.address, forMessage: false) != nil
    }
    private func verifiedGroupRecipients(in threadID: String) -> [String]? {
        guard service.status?.groupMMSRepliesSupported == true,
            !staleThreadIDs.contains(threadID), !(selected == threadID && messagesAreStale)
        else { return nil }
        return groupRecipientNumbers(in: threadID)
    }
    private func groupRecipientNumbers(in threadID: String) -> [String]? {
        guard let fields = messageThreadIndex[threadID]?.fieldsV2, fields.group,
            !hasUnresolvedMessageParticipants(in: threadID)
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
        if let fields = thread.fieldsV2, fields.group {
            if let status = service.status, status.groupMMSRepliesSupported != true { return .groupUnsupported }
            if fields.participants.filter({ !$0.isSelf }).count > 20 { return .groupUnsupported }
            if service.status == nil || staleThreadIDs.contains(threadID) || (selected == threadID && messagesAreStale)
            {
                return .latestConversationRequired
            }
            return groupRecipientNumbers(in: threadID) == nil ? .participantsUnknown : .allowed
        }
        if thread.address.contains(",")
            || messages.contains(where: { $0.threadID == threadID && $0.fieldsV2?.group == true })
        {
            return .groupUnsupported
        }
        guard PhoneRecipient.validated(thread.address) != nil else { return .participantsUnknown }
        if thread.fieldsV2 != nil { return .allowed }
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
    func retryRecipientsMatch(_ message: LocalOutgoingMessage) -> Bool {
        recipientsMatch(message, group: verifiedGroupRecipients(in: message.threadID))
    }
    private func recipientsMatch(_ message: LocalOutgoingMessage, group: [String]?) -> Bool {
        guard let thread = messageThreadIndex[message.threadID] else { return !message.number.contains(",") }
        let original = message.number.components(separatedBy: ",").map(recipientKey)
        let current = (group ?? [thread.address]).map(recipientKey)
        return original.count == current.count && Set(original) == Set(current)
    }
    func sizeEditProblem(_ message: LocalOutgoingMessage, fromNewMessage: Bool) -> String? {
        if hasDraft(for: fromNewMessage ? newMessageDraftKey : message.threadID) {
            return L10n.render("작성 중인 문자를 먼저 보내거나 지워 주세요.")
        }
        let matches =
            fromNewMessage
            ? newMessageRecipient == message.number
            : recipientsMatch(message, group: groupRecipientNumbers(in: message.threadID))
        if !matches {
            return MessageSendFailureText.text(.participantsUnknown, hasAttachment: message.attachmentName != nil)
        }
        return nil
    }
    func retryMessage(_ id: String, fromNewMessage: Bool = false) async {
        guard sendDetails[id]?.canRetry == true,
            let message = outgoingMessages.first(where: { $0.id == id })
        else { return }
        let key = fromNewMessage ? newMessageDraftKey : message.threadID
        if sendDetails[id]?.failure?.needsEditing == true {
            guard sizeEditProblem(message, fromNewMessage: fromNewMessage) == nil else { return }
            let attachment = outgoingAttachments[id]
            discardSendDetails(id)
            outgoingMessages.removeAll { $0.id == id }
            if drafts[key].subscriptionID == nil, !message.subscriptionID.isEmpty {
                drafts[key].subscriptionID = message.subscriptionID
            }
            setDraftText(message.body, for: key)
            if let file = attachment?.fileURL {
                attachmentSession(for: key).restoreFile(file, source: attachment?.uploadedSource)
            }
            return
        }
        _ = await sendMessage(
            number: message.number, body: message.body, draftKey: message.threadID, retry: message,
            retrySubscription: sendDetails[id]?.failure == .sim ? draftSubscriptionID(for: key) : nil)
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
        threads.insert(localThread(id: id, number: number, time: Int64(Date().timeIntervalSince1970 * 1_000)), at: 0)
        return id
    }
    private func localThread(id: String, number: String, time: Int64) -> AndroidMessageThread {
        let contact = contacts.first { recipientKey($0.number) == recipientKey(number) }
        var thread = AndroidMessageThread(
            id: id, displayName: contact?.name ?? number, address: number,
            lastMessage: "", updatedAtEpochMilliseconds: time, unreadCount: 0)
        thread.phoneNumberIdentity = phoneNumberIdentities[PhoneRecipient.normalized(number)]
        return thread
    }
    func draftRecipient(for key: String) -> String? {
        guard key != newMessageDraftKey, key != unselectedDraftKey, !key.hasPrefix("local:") else { return nil }
        guard let thread = messageThreadIndex[key] else { return drafts[key].recipient }
        guard thread.fieldsV2?.group != true, !hasUnresolvedMessageParticipants(in: key) else { return nil }
        return PhoneRecipient.validated(thread.address)
    }
    func recoverMissingMessageDrafts(keeping ids: Set<String>) {
        let missing = draftKeys.filter { key in
            key != newMessageDraftKey && key != unselectedDraftKey && !key.hasPrefix("local:") && !ids.contains(key)
                && hasDraft(for: key)
        }
        for key in missing { drafts[key].recipient = draftRecipient(for: key) }
        guard let key = selected.flatMap({ missing.contains($0) ? $0 : nil }) ?? missing.min(),
            journalDevice != nil || messageJournal == nil, composeNumber == nil, newMessageRecipient.isEmpty,
            !hasDraft(for: newMessageDraftKey), newMessageSubscriptionID.isEmpty
        else { return }
        let recipient = drafts[key].recipient ?? ""
        moveDraft(from: key, to: newMessageDraftKey)
        if recipient.isEmpty { persistMessages() } else { newMessageRecipient = recipient }
    }
    private func moveDraft(from source: String, to destination: String) {
        drafts.move(from: source, to: destination)
        draftKeys.remove(source)
        draftKeys.insert(destination)
        attachmentChanges[destination] = attachmentChanges.removeValue(forKey: source)
    }
    func mergeLocalThreads(into next: inout [AndroidMessageThread]) {
        var locals = threads.filter { $0.id.hasPrefix("local:") }
        var ids = Set(locals.map(\.id))
        for item in outgoingMessages.reversed()
        where item.threadID.hasPrefix("local:") && !item.number.isEmpty && ids.insert(item.threadID).inserted {
            locals.append(localThread(id: item.threadID, number: item.number, time: item.timestamp))
        }
        for key in draftKeys where key.hasPrefix("local:") && !ids.contains(key) {
            guard hasDraft(for: key) || drafts[key].subscriptionID != nil,
                let number = PhoneRecipient.validated(String(key.dropFirst("local:".count)))
            else { continue }
            let sent = outgoingMessages.last { $0.threadID == key }?.timestamp ?? 0
            locals.append(localThread(id: key, number: number, time: sent))
        }
        var moved = false
        for local in locals {
            guard
                let actual = next.first(where: {
                    !$0.id.hasPrefix("local:") && $0.fieldsV2?.group != true
                        && PhoneRecipient.validated($0.address) != nil
                        && recipientKey($0.address) == recipientKey(local.address)
                })
            else {
                next.append(local)
                continue
            }
            if hasDraft(for: local.id) || drafts[local.id].subscriptionID != nil,
                hasDraft(for: actual.id) || drafts[actual.id].subscriptionID != nil
            {
                next.append(local)
                continue
            }
            moved = true
            if !hasDraft(for: local.id), drafts[local.id].subscriptionID != nil {
                drafts[actual.id].subscriptionID = drafts[local.id].subscriptionID
                drafts[local.id].subscriptionID = nil
                draftKeys.remove(local.id)
                draftKeys.insert(actual.id)
                attachmentChanges.removeValue(forKey: local.id)
            } else if hasDraft(for: local.id) {
                moveDraft(from: local.id, to: actual.id)
            }
            for index in outgoingMessages.indices where outgoingMessages[index].threadID == local.id {
                outgoingMessages[index].threadID = actual.id
            }
            if selected == local.id { beginSelection(actual.id) }
        }
        if moved { persistMessages() }
        next.sort { $0.updatedAtEpochMilliseconds > $1.updatedAtEpochMilliseconds }
    }
    private func sendMessage(
        number: String, body: String, draftKey: String,
        retry: LocalOutgoingMessage? = nil, retrySubscription: String? = nil
    ) async -> Bool {
        guard let device = service.status?.deviceID else { return false }
        let context = contextGeneration
        var current: Bool { context == contextGeneration && service.status?.deviceID == device }
        let recipient = newMessageRecipient
        let file = drafts[draftKey].attachment?.fileURL
        let source = drafts[draftKey].attachment?.uploadedSource
        let subscription = retrySubscription ?? retry?.subscriptionID ?? draftSubscriptionID(for: draftKey)
        await restoreMessagesIfNeeded()
        if current && messagePersistenceFailure != nil { await retryMessagePersistence() }
        guard current, messagePersistenceFailure == nil else { return false }
        var session: MessageAttachmentsController
        if let retry {
            session = outgoingAttachments[retry.id] ?? MessageAttachmentsController(service: service)
        } else {
            session = attachmentSession(for: draftKey)
        }
        let groupRecipients = verifiedGroupRecipients(in: draftKey)
        let number = retry?.number ?? groupRecipients?.joined(separator: ",") ?? number
        let groupMMS = groupRecipients != nil
        guard canSend(in: draftKey, to: number),
            !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || (retry == nil ? file : session.fileURL) != nil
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
        if let retry, !retryRecipientsMatch(retry) {
            messageSendFailure = .participantsUnknown
            return false
        }
        guard groupMMS || PhoneRecipient.validated(number) != nil else {
            messageSendFailure = .participantsUnknown
            return false
        }
        expireConfirmedMessageReceipts()
        guard outgoingMessages.count < MessageRecordCleanupPreview.maximumRecords else {
            messageSendFailure = .space
            return false
        }
        let id = UUID().uuidString.lowercased()
        sendingDrafts[id] = sendTarget(in: draftKey, to: number)
        defer { if context == contextGeneration { sendingDrafts.removeValue(forKey: id) } }
        if !groupMMS {
            do { try await resolvePhoneNumberForSending(number) } catch {
                guard context == contextGeneration else { return false }
                if draftKey == newMessageDraftKey {
                    if newMessageRecipient == recipient { messageSendFailure = .identity }
                } else {
                    messageSendFailure = .init(error)
                    service.report(error)
                }
                return false
            }
        }
        guard current else { return false }
        let target = sendTarget(in: draftKey, to: number)
        if sendingDrafts[id] != target {
            guard !sendingDrafts.values.contains(target) else { return false }
            sendingDrafts[id] = target
        }
        let threadID = retry?.threadID ?? (groupMMS ? draftKey : ensureThread(number: number))
        if retry == nil, (session.fileURL, session.uploadedSource) != (file, source) {
            session = MessageAttachmentsController(service: service)
            session.restoreFile(file, source: source)
        }
        let item = LocalOutgoingMessage(
            id: id, threadID: threadID, number: number, body: body,
            timestamp: Int64(Date().timeIntervalSince1970 * 1_000), subscriptionID: subscription,
            attachmentName: session.fileURL?.lastPathComponent)
        if let retry {
            if sendDetails[retry.id]?.phase == .partial {
                receiptTasks.removeValue(forKey: retry.id)?.cancel()
                sendDetails[retry.id]?.replacementID = id
                outgoingAttachments.removeValue(forKey: retry.id)
            } else {
                discardSendDetails(retry.id)
                outgoingMessages.removeAll { $0.id == retry.id }
            }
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
            if drafts[draftKey].text == body, draftKey != newMessageDraftKey || newMessageRecipient == recipient {
                drafts[draftKey].text = ""
            }
            if drafts[draftKey].attachment === session {
                drafts[draftKey].attachment = nil
                attachmentChanges.removeValue(forKey: draftKey)
            }
        }
        if draftKey == newMessageDraftKey {
            beginSelection(threadID)
            if !threadID.hasPrefix("local:") { Task { [weak self] in await self?.readSelectedMessages(changed: true) } }
        }
        latestID = id
        var submitted = false
        do {
            persistMessages()
            await journalWriteTask?.value
            guard current else { throw ProductError.notConnected }
            guard messagePersistenceFailure == nil else { throw ProductError.remote("storage") }
            if let retrySubscription, retrySubscription.isEmpty || retrySubscription != retry?.subscriptionID,
                session.uploadedFileIsUnchanged
            {
                session.discardTransfer()
            }
            let (resolvedSIM, limit) = try await preflightMMS(session: session, requestedSIM: subscription)
            let attachment = try await session.upload(target: device, limit: limit, body: body)
            guard current else { throw ProductError.changedDevice }
            var parameters = ["id": id, "number": number, "body": body, "subscriptionID": resolvedSIM]
            if !threadID.hasPrefix("local:") { parameters["threadID"] = threadID }
            if let attachment { parameters["attachmentID"] = attachment }
            sendDetails[id]?.phase = .submitted
            persistMessages()
            await journalWriteTask?.value
            guard current else { throw ProductError.notConnected }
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
                    "storage", "group_reply_unsupported", "invalid",
                ].contains(code)
            } else {
                definite = !submitted
            }
            if !submitted || definite {
                var failure = MessageSendDetail.Failure(error)
                if case ProductError.remote("invalid") = error, number.contains("#") { failure = .unsupported }
                if case ProductError.remote("expired") = error { session.forgetTransfer() }
                let size =
                    error as? MessageSizeFailure
                    ?? (failure == .size ? MessageSizeFailure(source: .unknownRemote) : nil)
                setMessagePhase(id, .failed, failure: failure, sizeFailure: size)
                return false
            }
            setMessagePhase(id, .unknown)
            watchReceipt(id: id)
            return true
        }
    }
    func setMessagePhase(
        _ id: String, _ phase: MessageSendDetail.Phase, failure: MessageSendDetail.Failure? = nil,
        sizeFailure: MessageSizeFailure? = nil
    ) {
        guard let index = outgoingMessages.firstIndex(where: { $0.id == id }) else { return }
        if phase == .failed, failure?.needsEditing == true { outgoingAttachments[id]?.discardTransfer() }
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
        var retained = MessageReceiptRetention.retained(outgoingMessages)
        if retained.contains(where: { $0.threadID == threadID && $0.providerID != nil }) {
            let present = Set(messages.lazy.filter(\.isOutgoing).map(\.id))
            for index in retained.indices where retained[index].threadID == threadID {
                guard let provider = retained[index].providerID else { continue }
                if present.contains(provider) {
                    retained[index].providerPresent = true
                } else if messagesComplete, retained[index].providerPresent == true {
                    retained[index].providerPresent = false
                }
            }
        }
        guard retained != outgoingMessages else { return }
        let ids = Set(retained.map(\.id))
        for item in outgoingMessages where !ids.contains(item.id) { discardSendDetails(item.id) }
        outgoingMessages = retained
        persistMessages()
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
        guard var detail = sendDetails[id] else { return }
        if let actual = receipt.actualSubscriptionID { detail.actualSubscriptionID = actual }
        if let count = receipt.partsTotal { detail.partsTotal = count }
        if let count = receipt.partsSent { detail.partsSent = max(detail.partsSent ?? 0, count) }
        if let count = receipt.partsDelivered { detail.partsDelivered = max(detail.partsDelivered ?? 0, count) }
        let phase: MessageSendDetail.Phase
        switch receipt.state {
        case "sent": phase = .sent
        case "delivered": phase = .delivered
        case "failed": phase = (receipt.partsSent ?? 0) > 0 ? .partial : .failed
        case "partial", "partially_sent": phase = .partial
        case "accepted", "submitted", "queued": phase = .submitted
        default: phase = .unknown
        }
        let keepPhase =
            detail.phase == .delivered || (detail.phase == .sent && phase != .delivered)
            || (detail.phase == .partial && ![.sent, .delivered].contains(phase))
            || (detail.phase == .failed && [.unknown, .submitted, .checking].contains(phase))
        let provider = receipt.providerID ?? outgoingMessages[index].providerID
        guard
            detail != sendDetails[id] || provider != outgoingMessages[index].providerID
                || (!keepPhase && (phase != detail.phase || receipt.sizeFailure != detail.sizeFailure))
        else { return }
        if provider != outgoingMessages[index].providerID {
            let threadID = outgoingMessages[index].threadID
            outgoingMessages[index].providerID = provider
            outgoingMessages[index].providerPresent =
                messages.contains {
                    $0.isOutgoing && $0.threadID == threadID && $0.id == provider
                } ? true : nil
        }
        if detail != sendDetails[id] { sendDetails[id] = detail }
        if keepPhase {
            persistMessages()
            return
        }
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
    private static let receiptWatchLimit = 32
    func startWaitingReceipts() {
        guard !messageRecordCleanupInProgress else { return }
        while receiptTasks.count < Self.receiptWatchLimit, !waitingReceiptIDs.isEmpty {
            watchReceipt(id: waitingReceiptIDs.removeFirst())
        }
    }
    func receiptInterval(for phase: MessageSendDetail.Phase) -> Double {
        phase == .sent ? MessagePolicy.receiptSentMinimumSeconds : receiptPollSeconds
    }
    func watchReceipt(id: String) {
        guard service.isConnected, service.allows(.messages), !messageRecordCleanupInProgress,
            receiptTasks[id] == nil, let detail = sendDetails[id],
            ![.preparing, .uploading, .delivered, .failed].contains(detail.phase), detail.replacementID == nil,
            !(detail.receiptAction == "mmsReceipt" && detail.phase == .sent)
        else { return }
        guard receiptTasks.count < Self.receiptWatchLimit else {
            if detail.phase == .submitted, !waitingReceiptIDs.contains(id),
                let sent = outgoingMessages.first(where: {
                    receiptTasks[$0.id] != nil && !waitingReceiptIDs.contains($0.id)
                        && [.sent, .partial].contains(sendDetails[$0.id]?.phase)
                })
            {
                waitingReceiptIDs.insert(id, at: 0)
                waitingReceiptIDs.append(sent.id)
                receiptTasks[sent.id]?.cancel()
                return
            }
            if !waitingReceiptIDs.contains(id) { waitingReceiptIDs.append(id) }
            if ![.sent, .partial, .unknown].contains(detail.phase) { setMessagePhase(id, .unknown) }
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
                    startWaitingReceipts()
                }
            }
            var remaining = receiptDeadlineSeconds
            if [.sent, .partial].contains(detail.phase), let item = outgoingMessages.first(where: { $0.id == id }) {
                remaining -= max(0, Date().timeIntervalSince1970 - Double(item.timestamp) / 1_000)
                if remaining <= 0, receiptDeadlineSeconds > 0 {
                    await checkMessageAgain(id, resumeWatching: false)
                    return
                }
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(remaining))
            while ContinuousClock.now < deadline {
                guard let phase = sendDetails[id]?.phase else { return }
                let next = ContinuousClock.now.advanced(by: .seconds(receiptInterval(for: phase)))
                do { try await Task.sleep(until: min(deadline, next), clock: .continuous) } catch { return }
                guard !Task.isCancelled, context == contextGeneration else { return }
                guard service.isConnected, service.allows(.messages) else { break }
                await checkMessageAgain(id, resumeWatching: false)
                guard let current = sendDetails[id] else { return }
                if [.delivered, .failed].contains(current.phase) || current.replacementID != nil
                    || (current.receiptAction == "mmsReceipt" && current.phase == .sent)
                {
                    return
                }
            }
            if let phase = sendDetails[id]?.phase, ![.sent, .delivered, .failed, .partial, .unknown].contains(phase) {
                setMessagePhase(id, .unknown)
            }
            if sendDetails[id] != nil, messageReceiptCheckResults[id] == nil {
                messageReceiptCheckResults[id] = receiptCheckResult(for: id)
            }
        }
    }
}
