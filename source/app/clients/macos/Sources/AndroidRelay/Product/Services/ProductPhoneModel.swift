import AndroidRelayCore
import Combine
import Foundation

@MainActor final class ProductPhoneModel: ObservableObject {
    @Published var threads: [AndroidMessageThread] = [] {
        didSet {
            recentGroups = nil
            messageThreadIndex.update(threads)
            recipientValidationCache.removeAll()
            messageParticipantProofCache.removeAll()
            for thread in threads { rememberPhoneNumberIdentities(thread.phoneNumberIdentity, fields: thread.fieldsV2) }
        }
    }
    let messageThreadIndex = MessageThreadIndex()
    let messageHistoryIndex = MessageHistoryIndex()
    let messageThumbnails = MessageThumbnailLoader()
    let attachmentSaves = MessageAttachmentSaves()
    var recipientValidationCache: [String: Bool] = [:]
    var recipientValidationCountryISO: String?
    var phoneNumberIdentities: [String: V2PhoneNumberIdentity] = [:]
    var messageParticipantProofCache: [String: Bool] = [:]
    var recipientValidationPasses = 0
    @Published var messages: [AndroidTextMessage] = [] {
        didSet {
            recentGroups = nil
            messageThreadIndex.invalidateUnread()
            messageHistoryIndex.invalidate()
            recipientValidationCache.removeAll()
            messageParticipantProofCache.removeAll()
            for message in messages {
                rememberPhoneNumberIdentities(message.phoneNumberIdentity, fields: message.fieldsV2)
            }
        }
    }
    @Published var contacts: [ProductContact] = [] {
        didSet {
            recentGroups = nil
            if oldValue != contacts { callDirectory.invalidate() }
            for contact in contacts { rememberPhoneNumberIdentity(contact.phoneNumberIdentity) }
        }
    }
    @Published var calls: [CallHistoryPayload] = [] {
        didSet {
            recentGroups = nil
            if oldValue != calls { callDirectory.invalidate(callsOnly: true) }
            for call in calls { rememberPhoneNumberIdentity(call.phoneNumberIdentity) }
        }
    }
    let callDirectory = CallDirectoryCache()
    @Published var callsLoadState = CallListLoadState.notRequested
    @Published var callsAreStale = false
    var callSnapshotVersion = 0
    @Published var contactsAreStale = false
    @Published var contactsLoadState = CallListLoadState.notRequested
    let callPoller = CallStatePoller()
    var readingCallState = false
    let offlineReads = DispatchGroup()
    var readingCalls = false
    var callsRequested = false
    @Published var callState = ProductCallState(state: .unavailable, controlReady: false)
    var interruptedCall: (identity: CallIdentity, number: String?)?
    var callStateObservedAt: Date?
    var callStateSourceObservedAt: Date?
    @Published var activeCallStartedAt: Date?
    @Published var currentCallNumber: String?
    @Published var selected: String? {
        didSet {
            if oldValue != selected {
                messageThreadIndex.choose(selected, device: messageContentDevice, seen: seenState)
            }
        }
    }
    @Published var dialNumber = ""
    var drafts = ConversationDraftStore<MessageAttachmentsController>()
    let draftTyping = MessageDraftTyping()
    var draftWriteTask: Task<Void, Never>?
    var draftWriteDelay: Duration = MessagePolicy.draftWriteDelay
    let unselectedDraftKey = "unselected"
    let newMessageDraftKey = "compose"
    let newMessageComposition = MessageCompositionCommitter()
    @Published private(set) var helperHandoff: (id: UUID, link: URL, result: PhoneLauncher.HandoffResult?)?
    func handOffToParent(_ url: URL) {
        let id = UUID()
        helperHandoff = (id, url, nil)
        Task { [weak self] in
            let result = await PhoneLauncher.forward(url)
            if self?.helperHandoff?.id == id { self?.helperHandoff?.result = result }
        }
    }
    @Published var composeNumber: String?
    @Published var newMessageRecipient = "" {
        didSet {
            guard oldValue != newMessageRecipient else { return }
            if messageSendFailure == .identity { messageSendFailure = nil }
            persistMessages()
        }
    }
    @Published var search = ""
    @Published var sendingDrafts: [String: String] = [:]
    var sending: Bool { !sendingDrafts.isEmpty }
    @Published var sendState = ""
    @Published private(set) var loading = false
    @Published var threadsLoadState = MessageLoadingState.notRequested {
        didSet { updateMessageLoading() }
    }
    @Published var messagesLoadState = MessageLoadingState.notRequested {
        didSet { updateMessageLoading() }
    }
    @Published var threadsAreStale = false
    @Published var staleThreadIDs = Set<String>()
    var refreshingMessages = false {
        didSet {
            guard !refreshingMessages else { return }
            let waiting = messageRefreshWaiters
            messageRefreshWaiters = []
            waiting.forEach { $0.resume() }
        }
    }
    var messageRefreshWaiters: [CheckedContinuation<Void, Never>] = []
    private func updateMessageLoading() {
        loading = threadsLoadState == .loading || messagesLoadState == .loading
    }
    @Published var subscriptions: [ProductSubscription] = []
    @Published var subscriptionsRevision: String?
    enum SubscriptionRosterState: Equatable {
        case notRequested, loading, loaded, permissionRequired, unavailable, failed
    }
    @Published var subscriptionRosterState = SubscriptionRosterState.notRequested
    var loadedSubscriptionsSourceEpoch: String?
    var refusedRoster: [String]?
    var defaultSubscriptionID: Int?
    var attachmentChanges: [String: AnyCancellable] = [:]
    @Published var outgoingMessages: [LocalOutgoingMessage] = [] {
        didSet { messageHistoryIndex.invalidate() }
    }
    var outgoingAttachments: [String: MessageAttachmentsController] = [:]
    @Published var seenState: PhoneSeenState {
        didSet { if oldValue.threads != seenState.threads { messageThreadIndex.invalidateUnread() } }
    }
    private let seenDefaults: UserDefaults?
    private let seenDefaultsKey = "phone.localSeen.v1"
    @Published var openingThread: (device: String, thread: AndroidMessageThread)?
    @Published var readUndo: MessageReadUndo? { didSet { if readUndo == nil { phoneReadWait.finish() } } }
    let phoneReadWait = PhoneReadWait()
    var mixedAdThreads: [String: AndroidMessageThread] = [:]
    @Published var phoneReads = PhoneReadAttempt()
    var messagesVisible = false
    var recentGroups:
        (withMessages: Bool, country: String?, language: AppLanguage, calendar: Calendar, groups: [RecentGroup])?
    let service: any PhoneDataTransport
    let monotonicNow: () -> TimeInterval
    var generation = UUID() {
        didSet { cancelSelectionRead() }
    }
    var latestID: String?
    var messagesWereAvailable = false
    var waitingReceiptIDs: [String] = []
    var receiptTasks: [String: Task<Void, Never>] = [:]
    var actionReceiptCheckTasks: [String: Task<ActionReceiptResult, Never>] = [:]
    var receiptCheckTasks: [String: Task<MessageReceiptCheckResult, Never>] = [:]
    @Published var checkingMessageIDs = Set<String>()
    @Published var messageReceiptCheckResults: [String: MessageReceiptCheckResult] = [:]
    var activeMessageSendIDs: Dictionary<String, String>.Keys { sendingDrafts.keys }
    var removedMessageRecordIDs: [String: Set<String>] = [:]
    @Published var messageRecordCleanupInProgress = false
    var receiptDeadlineSeconds = MessagePolicy.receiptDeadlineSeconds
    var receiptPollSeconds = MessagePolicy.receiptInitialSeconds
    @Published var sendDetails: [String: MessageSendDetail] = [:]
    @Published var messageSendFailure: MessageSendDetail.Failure?
    @Published var messageSendSizeFailure: MessageSizeFailure?
    @Published var messagePersistenceFailure: MessageSendDetail.Failure?
    @Published var messageJournalRecoveryNotice: MessageJournalRecoveryNotice?
    let messageJournal: MessageJournalStore?
    var removedMessageDevices = Set<String>()
    var replacedMessageDevices: (String) -> [String] = { _ in [] }
    var messageStateDevice: String?
    var journalDevice: String?
    var journalWriteTask: Task<Void, Never>?
    struct PendingJournalWrite {
        let snapshot: MessageJournalSnapshot
        let mergeExisting: Bool
        let context: UUID
    }
    var pendingJournalWrites: [String: PendingJournalWrite] = [:]
    var journalWriterRunning = false
    var restoringJournal = false
    var memoryJournals: [String: MessageJournalSnapshot] = [:]
    var draftKeys = Set<String>()
    var draftCleanupPasses = 0
    var selectionReadTask: Task<Void, Never>?
    var selectionReadID: String?
    var selectionReadRevision: Int64?
    var selectionReadOwner = UUID()
    var selectionReadWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @Published var threadsComplete = false
    @Published var messagesComplete = false
    @Published var threadsCapturedComplete = false
    @Published var messagesCapturedComplete = false
    @Published var messagesAreStale = false
    @Published var messageSearchAreStale = false
    @Published var messagePagingAvailable = false
    @Published var mmsLimitsAvailable = false
    @Published var mmsLimits: V2MmsLimits?
    @Published var mmsLimitsLoadState = MessageMetadataLoadState.notRequested
    @Published var messageSubscriptionsLoadState = MessageMetadataLoadState.notRequested
    var messageLimitsRefreshTask: Task<Void, Never>?
    var messageLimitsRequestTask: Task<V2MmsLimits, Error>?
    var messageLimitsRefreshID = UUID()
    var subscriptionsRefreshTask: Task<Void, Error>?
    var subscriptionsRefreshFeature: ProductFeature?
    var subscriptionsRefreshRequested = false
    var subscriptionsRefreshID = UUID()
    var observedSubscriptionsRevision: String?
    var observedSubscriptionsSourceEpoch: String?
    @Published var messageSearchFailure: MessageSendDetail.Failure?
    @Published var messageSearchResults: [AndroidTextMessage] = []
    var messageSearchID = UUID()
    var localMessageRevision: Int64?
    var localMessageCapturedRevision: Int64?
    var localMessageCapturedEpoch: String?
    var localCallCapturedEpoch: String?
    var localCallRevision: Int64?
    var onOfflineContentChanged: ((String, OfflinePhoneContent) -> Void)?
    var permitsAutomaticContentDownloads: () -> Bool = { true }
    var offlineDeniedFeatures = Set<ProductFeature>()
    var offlineContactsDenied = false
    var messageRefreshForceRequested = false
    var callRefreshForceRequested = false
    var contactsRefreshForceRequested = false
    var retainedReadDevice: String?
    var readConnectionWasAvailable = false
    var messageInventoryScope: ReadCacheScope?
    var messageContentRevision: String?
    var messageContentEpoch: String?
    var messageContentVerified = false
    var messageContentStatusRevision: Int64?
    var messageInventoryContentRevision: String?
    var callContentRevision: String?
    var callContentEpoch: String?
    var callContentVerified = false
    var callContentStatusRevision: Int64?
    var callInventoryContentRevision: String?
    var callInventoryScope: ReadCacheScope?
    var callInventoryFreshness: SnapshotFreshness?
    var messageHistoryCache: [String: CachedHistory] = [:] {
        didSet { messageThreadIndex.invalidateUnread() }
    }
    var messageHistoryWrites: [String: (id: UUID, history: CachedHistory)] = [:]
    var measureMessageHistory: @Sendable ([AndroidTextMessage]) throws -> Int = { try JSONEncoder().encode($0).count }
    var messageHistoryLRU: [String] = []
    var selectedHistoryScope: ReadCacheScope?
    var selectedHistoryFreshness: SnapshotFreshness?
    var selectedHistoryGeneration: UUID?
    var callHistoryRetryCount = 0
    var callHistoryFailedAt: TimeInterval = -.infinity
    var callHistoryRecoveryAllowed: Bool {
        callHistoryRetryCount < 3 || ProcessInfo.processInfo.systemUptime - callHistoryFailedAt >= 30
    }
    var callHistoryAttemptedRevision: Int64?
    var callHistoryRetryTask: Task<Void, Never>?
    struct ContactReadScope: Equatable {
        let device: String
        let context: UUID
        let epoch: String
        let revision: String
        let numberCountryISO: String?
    }
    var contactsReadScope: ContactReadScope?
    var contactsRevisionEpoch: String?
    struct CallCommandOperation: Equatable {
        let requestID: String
        let deviceID: String
        let action: String
        let expectedIdentity: CallIdentity?
        var outcome: CallCommandOutcome
        var receiptResult: ActionReceiptResult = .unknown

        func matchesDial(_ state: ProductCallState, device: String?) -> Bool {
            guard deviceID == device else { return false }
            guard let expectedIdentity else { return state.identity == nil }
            if state.state == .idle { return state.identity == expectedIdentity }
            guard state.state == .active, let current = state.identity,
                current.sourceEpoch == expectedIdentity.sourceEpoch,
                let previous = Int64(expectedIdentity.generation), previous < Int64.max
            else { return false }
            return Int64(current.generation) == previous + 1
        }
    }
    @Published var callCommands: [String: CallCommandOperation] = [:]
    @Published var callCommandRequestID: String?
    @Published var callCommandAttempt = 0 { didSet { callCommandSessionID = callSessionID } }
    private var callCommandSessionID: String?
    enum DialPlace: Equatable { case home, messageList, conversation(String) }
    @Published var dialPlace: DialPlace?
    @Published var revealedCaller: String?
    @Published var revealedContact: String?
    @Published var revealsMissedCalls = false
    var callCommandResultSeen: (attempt: Int, state: ProductCallState.State?)?
    @Published var callCommandOutcome: CallCommandOutcome = .idle {
        didSet {
            if !callCommandOutcome.isTerminal {
                callCommandResultSeen = nil
            } else if callCommandResultSeen?.attempt != callCommandAttempt {
                callCommandResultSeen = (
                    callCommandAttempt, callCommandSessionID == callSessionID ? callState.state : nil
                )
            }
            guard let id = callCommandRequestID else { return }
            callCommands[id]?.outcome = callCommandOutcome
            if callCommandOutcome == .confirmed { callCommands[id]?.receiptResult = .confirmed }
            if case .failed(let reason) = callCommandOutcome {
                let failure: ActionReceiptResult.Failure =
                    switch reason {
                    case .permission: .remote(.permission)
                    case .staleCall: .remote(.stale_call)
                    case .cancelled: .remote(.cancelled)
                    default: .rejected
                    }
                if case .failed = callCommands[id]?.receiptResult {
                } else {
                    callCommands[id]?.receiptResult = .failed(failure)
                }
            }
        }
    }
    @Published var callAudioOutcome: BluetoothCallController.AudioState = .phoneControlled
    @Published var callAudioOwnerResult: CallAudioOwnerReply?
    @Published var callAudioFailure: BluetoothCallController.Failure?
    var callCommandTimeout: TimeInterval = 8
    var callObservationInterval: Duration = .milliseconds(100)
    var callSessionID = UUID().uuidString
    var callObservedAtUptime: TimeInterval?
    var callRingingStartedAt: Date?
    var callRingingObservedAt: Date?
    var callQuietAt: Date?
    var callRingingAfter: Date?
    var callHistoryAtRing = Set<String>()
    typealias MissedCallCandidate = (
        identity: CallIdentity?, previousIDs: Set<String>, number: String,
        dates: [Date], expiresAt: TimeInterval?, after: Date?
    )
    var missedCallCandidates: [MissedCallCandidate] = []
    var onConfirmedMissedCall: ((CallHistoryPayload) -> Void)?
    var onFreshThreads: (([AndroidMessageThread], SnapshotFreshness) -> Void)?
    let overlayPreferences = CallOverlayPreferences(
        defaults: ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "") ? nil : .standard)
    var contactRevision: Int64?
    private(set) var contextGeneration = UUID()
    var refreshRequested = false
    var refreshHistoryRequested = false
    struct MessagePagedPushKey: Equatable {
        let deviceID: String
        let revision: Int64?
        let sourceEpoch: String?
        let response: AndroidMessageThreadResponse
    }
    var lastMessagePagedPush: MessagePagedPushKey?
    var lastMessagePagedPushContentRevision: String?
    var messageReadRequested = false
    var contactsRequested = false
    var readingContacts = false
    var threadSnapshotVersion = 0
    var messageHistoryVersion = 0
    var subscriptionsDevice: String?
    var answerOnMac: (() async -> Void)?
    let callPanelTracker = CallPanelSessionTracker()
    @Published var preparingMacAudio = false
    var onIncomingCall: (() -> Void)?
    var onCallStateChange: ((ProductCallState) -> Void)?
    var onCallAudioObservation: ((ProductCallState) -> Void)?
    init(
        service: any PhoneDataTransport, seenDefaults: UserDefaults? = nil, messageJournal: MessageJournalStore? = nil,
        monotonicNow: @escaping () -> TimeInterval = { V2MonotonicClock.now() }
    ) {
        self.service = service
        self.monotonicNow = monotonicNow
        retainedReadDevice = service.status?.deviceID
        self.messageJournal = messageJournal ?? (service is ProductService ? MessageJournalStore.production() : nil)
        let persistence =
            seenDefaults
            ?? (service is ProductService
                ? UserDefaults(suiteName: RelayIdentity.current.scoped("local.androidrelay.product")) : nil)
        self.seenDefaults = persistence
        seenState =
            persistence?.data(forKey: seenDefaultsKey).flatMap {
                try? JSONDecoder().decode(PhoneSeenState.self, from: $0)
            } ?? PhoneSeenState()
    }
    func readEvidenceIsFresh(_ freshness: SnapshotFreshness?) -> Bool {
        freshness?.isFresh(at: monotonicNow()) == true
    }
    var seenDevice: String? { service.status?.deviceID }
    var messageContentDevice: String? { service.status?.deviceID ?? retainedReadDevice }
    func saveSeenState() {
        guard let seenDefaults else { return }
        if let data = try? JSONEncoder().encode(seenState) { seenDefaults.set(data, forKey: seenDefaultsKey) }
    }
    func reset() {
        persistMessages()
        offlineDeniedFeatures = []
        offlineContactsDenied = false
        contactsAreStale = false
        messageRefreshForceRequested = false
        callRefreshForceRequested = false
        contactsRefreshForceRequested = false
        localMessageCapturedEpoch = nil
        localCallCapturedEpoch = nil
        callInventoryFreshness = nil
        clearMessageReadCache()
        callInventoryScope = nil
        callContentRevision = nil
        callContentEpoch = nil
        callContentVerified = false
        callContentStatusRevision = nil
        callInventoryContentRevision = nil
        retainedReadDevice = nil
        readConnectionWasAvailable = false
        restoringJournal = true
        defer { restoringJournal = false }
        journalDevice = nil
        messageStateDevice = nil
        messagePersistenceFailure = nil
        messageJournalRecoveryNotice = nil
        for task in receiptTasks.values { task.cancel() }
        for task in receiptCheckTasks.values { task.cancel() }
        for task in actionReceiptCheckTasks.values { task.cancel() }
        actionReceiptCheckTasks.removeAll()
        receiptCheckTasks.removeAll()
        checkingMessageIDs = []
        messageReceiptCheckResults = [:]
        sendingDrafts = [:]
        messageRecordCleanupInProgress = false
        receiptTasks.removeAll()
        waitingReceiptIDs.removeAll()
        sendDetails = [:]
        messagesWereAvailable = false
        cancelSelectionRead()
        forgetReads()
        draftKeys = []
        threadsComplete = false
        messagesComplete = false
        messagePagingAvailable = false
        threadsCapturedComplete = false
        messagesCapturedComplete = false
        messagesAreStale = false
        messageSearchAreStale = false
        messageLimitsRefreshTask?.cancel()
        messageLimitsRefreshTask = nil
        messageLimitsRefreshID = UUID()
        messageLimitsRequestTask?.cancel()
        messageLimitsRequestTask = nil
        subscriptionsRefreshTask?.cancel()
        subscriptionsRefreshTask = nil
        subscriptionsRefreshID = UUID()
        subscriptionsRefreshRequested = false
        subscriptionsRefreshFeature = nil
        mmsLimitsAvailable = false
        mmsLimits = nil
        mmsLimitsLoadState = .notRequested
        messageSubscriptionsLoadState = .notRequested
        messageSendFailure = nil
        messageSendSizeFailure = nil
        observedSubscriptionsRevision = nil
        observedSubscriptionsSourceEpoch = nil
        loadedSubscriptionsSourceEpoch = nil
        search = ""
        messageSearchResults = []
        messageSearchFailure = nil
        messageSearchID = UUID()
        contextGeneration = UUID()
        messageThumbnails.reset()
        generation = UUID()
        latestID = nil
        localMessageRevision = nil
        localMessageCapturedRevision = nil
        localCallRevision = nil
        contactRevision = nil
        callHistoryRetryTask?.cancel()
        callHistoryRetryTask = nil
        callHistoryRetryCount = 0
        callHistoryAttemptedRevision = nil
        callAudioOwnerResult = nil
        callAudioFailure = nil
        contactsRevisionEpoch = nil
        contactsReadScope = nil
        callCommandRequestID = nil
        callCommandOutcome = .idle
        callAudioOutcome = .phoneControlled
        pruneFinishedCallCommands()
        callSessionID = UUID().uuidString
        interruptedCall = nil
        callObservedAtUptime = nil
        callRingingStartedAt = nil
        callRingingObservedAt = nil
        callQuietAt = nil
        callRingingAfter = nil
        callHistoryAtRing = []
        missedCallCandidates = []
        refreshingMessages = false
        readingCalls = false
        readingContacts = false
        refreshRequested = false
        refreshHistoryRequested = false
        lastMessagePagedPush = nil
        lastMessagePagedPushContentRevision = nil
        messageReadRequested = false
        contactsRequested = false
        subscriptionsDevice = nil
        threadSnapshotVersion += 1
        sendState = ""
        callActionPending = false
        callActionError = nil
        dialPlace = nil
        composeNumber = nil
        newMessageRecipient = ""
        threads = []
        messages = []
        messageHistoryIndex.forgetThread()
        phoneNumberIdentities.removeAll()
        recipientValidationCountryISO = nil
        threadsLoadState = .notRequested
        messagesLoadState = .notRequested
        threadsAreStale = false
        staleThreadIDs = []
        contacts = []
        calls = []
        callsAreStale = false
        callSnapshotVersion += 1
        callsLoadState = .notRequested
        contactsLoadState = .notRequested
        callsRequested = false
        callDirectory.invalidate()
        callPoller.setInterval(nil)
        callPanelTracker.reset()
        callState = ProductCallState(state: .unavailable, controlReady: false)
        callStateObservedAt = nil
        callStateSourceObservedAt = nil
        activeCallStartedAt = nil
        currentCallNumber = nil
        onCallAudioObservation?(callState)
        onCallStateChange?(callState)
        selected = nil
        drafts = ConversationDraftStore()
        attachmentChanges = [:]
        outgoingAttachments = [:]
        outgoingMessages = []
        dialNumber = ""
        subscriptions = []
        defaultSubscriptionID = nil
        subscriptionsRevision = nil
        subscriptionRosterState = .notRequested
        refusedRoster = nil
    }
    func retryUnfinishedReads(_ status: ProductStatus) {
        guard
            threadsLoadState == .failed || messagesLoadState == .failed || callsLoadState == .failed
                || (contactRevision == nil && contactsLoadState != .permissionRequired)
        else { return }
        reconcileVisibility(status)
    }
    func rosterTerms(_ status: ProductStatus?, policy: ProductPolicy) -> [String] {
        [
            status?.deviceID ?? "", status?.subscriptionsSourceEpoch ?? "", status?.subscriptionsRevision ?? "",
            "\(status?.callCapabilities?.observe != false)", "\(status?.callSubscriptionsAvailable == true)",
            "\(status?.policy["messages"] == true)", "\(status?.messagesReady == true)", "\(policy.permits(.messages))",
        ]
    }
    func reconcileVisibility(_ status: ProductStatus?, policy: ProductPolicy? = nil) {
        Task { [weak self] in
            self?.reconcileCallMonitoring()
            self?.reconcileRecipientComparisonCountry()
        }
        let policy = policy ?? service.phonePolicy
        if let retainedReadDevice, let device = status?.deviceID, retainedReadDevice != device { reset() }
        if let device = status?.deviceID { retainedReadDevice = device }
        let connected = policy.connectionPermitted && status?.connected == true
        if !connected || status?.observesContentChanges(messages: true) != true { messageContentVerified = false }
        if !connected || status?.observesContentChanges(messages: false) != true { callContentVerified = false }
        let messagesAllowed =
            connected && policy.permits(.messages) && status?.policy["messages"] == true
            && status?.messagesReady == true
        let callsAllowed = connected && policy.permits(.calls) && status?.policy["calls"] == true
        let rosterChanged =
            status?.subscriptionsRevision != nil
            && (status?.subscriptionsRevision != observedSubscriptionsRevision
                || status?.subscriptionsSourceEpoch != observedSubscriptionsSourceEpoch)
        if callsAllowed || messagesAllowed {
            if rosterChanged {
                observedSubscriptionsRevision = status?.subscriptionsRevision
                observedSubscriptionsSourceEpoch = status?.subscriptionsSourceEpoch
                subscriptionsRefreshRequested = true
            }
            if rosterChanged
                || subscriptionsDevice != status?.deviceID && refusedRoster != rosterTerms(status, policy: policy)
            {
                Task { [weak self] in
                    do { try await self?.refreshSubscriptions(feature: messagesAllowed ? .messages : .calls) } catch {
                        self?.service.report(error)
                    }
                }
            }
        } else {
            subscriptionsRefreshTask?.cancel()
            subscriptionsRefreshTask = nil
            subscriptionsRefreshID = UUID()
            subscriptionsRefreshRequested = false
            subscriptionsRefreshFeature = nil
            subscriptionsDevice = nil
            subscriptions = []
            subscriptionsRevision = nil
            refusedRoster = nil
            defaultSubscriptionID = nil
            subscriptionRosterState = .notRequested
            messageSubscriptionsLoadState = .notRequested
        }
        let messageDenied = !policy.permits(.messages) || contentFeatureDenied(.messages, status: status)
        if messageDenied {
            revokeOfflineMessages()
            generation = UUID()
            cancelSelectionRead()
            forgetReads()
            lastMessagePagedPush = nil
            threadSnapshotVersion += 1
            threads = []
            messages = []
            staleThreadIDs = []
            localMessageRevision = nil
            localMessageCapturedRevision = nil
            threadsAreStale = false
            threadsCapturedComplete = false
            messagesAreStale = false
            messagesCapturedComplete = false
            messagesComplete = false
            threadsLoadState = .notRequested
            messagesLoadState = .notRequested
            messageSearchID = UUID()
            messageSearchFailure = nil
            if !messageSearchResults.isEmpty { messageSearchResults = [] }
        } else if !connected {
            if readConnectionWasAvailable || selectionReadTask != nil || refreshingMessages {
                generation = UUID()
                threadSnapshotVersion += 1
                cancelSelectionRead()
            }
            localMessageCapturedRevision = nil
            localMessageCapturedEpoch = nil
            localMessageRevision = nil
            lastMessagePagedPush = nil
            lastMessagePagedPushContentRevision = nil
            threadsAreStale = !threads.isEmpty
            messagesAreStale = selected != nil
            staleThreadIDs.formUnion(threads.filter { !$0.id.hasPrefix("local:") }.map(\.id))
            threadsComplete = false
            messagesComplete = false
            threadsLoadState = threads.isEmpty ? .notRequested : .loaded
            messagesLoadState =
                selected == nil || (!messagesCapturedComplete && messages.isEmpty) ? .notRequested : .loaded
        }
        let contactsAllowed = (callsAllowed || messagesAllowed) && status?.contactsReady == true
        let contactsDenied =
            (messageDenied && (!policy.permits(.calls) || contentFeatureDenied(.calls, status: status)))
            || (status?.connected == true && status?.contactsReady == false && !phonePauseIsActive(status))
        if contactsDenied {
            revokeOfflineContacts()
            contacts = []
            contactsAreStale = false
            contactRevision = nil
            contactsRevisionEpoch = nil
            contactsReadScope = nil
            contactsLoadState = .permissionRequired
        } else if !contactsAllowed {
            contactsAreStale = true
            contactRevision = nil
            contactsRevisionEpoch = nil
            contactsReadScope = nil
            contactsLoadState = contacts.isEmpty ? .notRequested : .loaded
        }
        let callsDenied = !policy.permits(.calls) || contentFeatureDenied(.calls, status: status)
        if callsDenied {
            revokeOfflineCalls()
            callInventoryFreshness = nil
            callInventoryScope = nil
            callContentRevision = nil
            callContentEpoch = nil
            callInventoryContentRevision = nil
            callContentVerified = false
            callSnapshotVersion += 1
            callsAreStale = false
            if !calls.isEmpty { calls = [] }
            callsLoadState = .notRequested
            localCallRevision = nil
            if !callsAllowed {
                callPoller.setInterval(nil)
                setCallState(ProductCallState(state: .unavailable, controlReady: false))
                interruptedCall = nil
                callPanelTracker.session.forgetCaller()
            }
            missedCallCandidates = []
        } else if !connected {
            if readConnectionWasAvailable || readingCalls { callSnapshotVersion += 1 }
            localCallRevision = nil
            localCallCapturedEpoch = nil
            callHistoryRetryTask?.cancel()
            callHistoryRetryTask = nil
            callsAreStale = !calls.isEmpty
            callsLoadState = calls.isEmpty ? .notRequested : .loaded
            callPoller.setInterval(nil)
            setCallState(ProductCallState(state: .unavailable, controlReady: false))
        }
        if connected && !readConnectionWasAvailable { callHistoryRetryCount = 0 }
        readConnectionWasAvailable = connected
        if messagesAllowed && !messagesWereAvailable {
            if messagesVisible, service.activeTransport == .mobileData {
                Task { [weak self, contextGeneration] in
                    guard let self else { return }
                    if refreshingMessages { await withCheckedContinuation { messageRefreshWaiters.append($0) } }
                    guard self.contextGeneration == contextGeneration, messagesVisible,
                        service.activeTransport == .mobileData,
                        service.allows(.messages)
                    else { return }
                    if threadsAreStale || threadsLoadState == .notRequested {
                        await refreshMessages()
                    } else if messagesAreStale {
                        await readSelectedMessages(changed: true, automatic: true)
                    }
                }
            }
            Task { [weak self] in
                await self?.restoreMessagesIfNeeded()
                self?.resumeMessageReceipts()
            }
        }
        messagesWereAvailable = messagesAllowed
        if contactsAllowed,
            contactRevision == nil
                || (status?.contactsRevisionV2.map { Int64($0.revision) ?? 0 } ?? contactRevision) != contactRevision
                || status?.contactsRevisionV2?.observation.sourceEpoch != contactsRevisionEpoch
        {
            Task { [weak self] in await self?.refreshContacts() }
        }
        if messagesAllowed, service.activeTransport == .local, status?.messageRevision != nil,
            (readCacheScope(messages: true).map { $0 != messageInventoryScope }
                ?? (localMessageCapturedRevision != status?.messageRevision
                    || localMessageCapturedEpoch != status?.subscriptionsSourceEpoch))
        {
            Task { [weak self] in await self?.refreshMessages(includeHistory: self?.messagesVisible == true) }
        } else if threadsLoadState == .failed {
            Task { [weak self] in
                guard let self, messagesVisible, threadsLoadState == .failed, !refreshingMessages else { return }
                await refreshMessages()
            }
        }
        if messagesAllowed, messagesVisible, messagesLoadState == .failed {
            Task { [weak self] in await self?.readSelectedMessages(automatic: true) }
        }
        guard callsAllowed, status?.callsReady == true else { return }
        if service.activeTransport == .local, let next = status?.callRevision,
            (readCacheScope(messages: false).map { $0 != callInventoryScope }
                ?? (localCallRevision != status?.callRevision
                    || localCallCapturedEpoch != status?.subscriptionsSourceEpoch))
        {
            if next != callHistoryAttemptedRevision {
                callHistoryRetryCount = 0
                callHistoryRetryTask?.cancel()
                callHistoryRetryTask = nil
            }
            if callHistoryRecoveryAllowed, callHistoryRetryTask == nil {
                Task { [weak self] in await self?.refreshCalls() }
            }
        } else if callsLoadState == .failed {
            Task { [weak self] in
                guard let self, callsLoadState == .failed, !readingCalls,
                    callHistoryRecoveryAllowed, callHistoryRetryTask == nil
                else { return }
                await refreshCalls()
            }
        }
    }
    @Published var callActionPending = false
    @Published var contactEditorHint: String?
    @Published var callActionError: String?
}
