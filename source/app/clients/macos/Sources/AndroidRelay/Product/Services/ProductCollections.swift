import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor final class ProductCollections: ProductObservable {
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    let uiPublication = ProductUIPublication()
    @ProductPublished private(set) var autoDismissRules: [NotificationAutoDismissRule] = []
    @ProductPublished private(set) var autoDismissedToday = 0
    private let autoDismissStore: NotificationAutoDismissStore
    private var autoDismissDay: Date
    private var autoDismissTask: Task<Void, Never>?
    private var autoDismissEpoch = UUID()
    private var autoDismissAttempts: [String: Int] = [:]
    private var autoDismissHandled = Set<String>()
    private var automaticReadPackages = Set<String>()
    private var automaticReadAttempts = Set<String>()
    private var pendingAutomaticReads: [String: String] = [:]
    private var unlockRecovery: Task<Void, Never>?
    private var unlockRecoveryAgain = false
    static let missedWindowMilliseconds: Int64 = 24 * 3_600_000
    var onDoppNotifications: ((String?, [AndroidNotificationSnapshot], Bool) -> Void)?
    var onFreshNotifications: (([AndroidNotificationSnapshot], SnapshotFreshness) -> Void)?
    var onMovedNotifications: (([AndroidNotificationSnapshot]) -> Void)?
    private(set) var notificationFreshness: SnapshotFreshness?
    var lastNotificationReceipt: Date? {
        guard let notificationFreshness else { return nil }
        let elapsed = max(0, V2MonotonicClock.now() - notificationFreshness.receivedAt)
        return now().addingTimeInterval(-elapsed)
    }
    var hiddenCodesPrompt: () -> Bool = { false }
    var onNotificationPolicyEvidenceChanged: (() async -> Void)?
    private var autoDismissInventoryRevision: UInt64 = 0
    @ProductPublished private(set) var applications: [AndroidApplication] = []
    private let mediaOwner: ProductMediaController
    private var mediaChanges: AnyCancellable?
    typealias MediaReadFailure = ProductMediaController.MediaReadFailure
    var media: [ProductMedia] { mediaOwner.media }
    var mediaTimelines: [String: MediaPlaybackTimeline] { mediaOwner.mediaTimelines }
    var mediaIsStale: Bool { mediaOwner.mediaIsStale }
    var mediaReadFailure: MediaReadFailure? { mediaOwner.mediaReadFailure }
    var pendingMediaActions: Set<String> { mediaOwner.pendingMediaActions }
    func mediaCommandNotice(for id: String) -> String? { mediaOwner.mediaCommandNotice(for: id) }
    func mediaCommandFailure(for id: String) -> ProductMediaController.CommandNotice? { mediaOwner.commandNotices[id] }
    var hiddenMedia: Set<ProductMedia.TrackKey> { mediaOwner.hiddenMedia }
    enum ActionIssue: Equatable { case locked, paused, unavailable, storage, failed, unknown, updatePhone }
    enum NotificationDetailError: Error { case previewRestricted, sourceChanged }
    enum ReplyDelivery { case sendIfAuthorized, queueUntilUnlocked }
    @ProductPublished private(set) var notificationActionIssue: ActionIssue?
    static let maximumTerminalNotificationOperations = NotificationReplyStore.maximumTerminalRecords
    static let terminalNotificationOperationRetention = NotificationReplyStore.terminalRetention
    @ProductPublished private(set) var notificationActionOperations:
        [NotificationOperationKey: NotificationActionOperation] = [:]
    @ProductPublished private(set) var notificationButtonResponses: [NotificationButtonResponses.Record] = []
    private var checkingNotificationOperations: [NotificationOperationKey: Int] = [:]
    private var notificationLockChanges: AnyCancellable?
    @ProductPublished private(set) var notificationReplies: [NotificationReplyOperation] = []
    @ProductPublished private(set) var notificationClearResults: [NotificationClearResult] = []
    @ProductPublished private(set) var notificationsAreStale = false
    @ProductPublished private(set) var notificationListenerHealth: NotificationListenerState?
    @ProductPublished private(set) var notificationInventoryComplete = false
    var selectedMediaID: String? { mediaOwner.selectedMediaID }
    private let replyStore: NotificationReplyStore
    private var removedReplyDevices = Set<String>()
    private var replyWork: [String: Int] = [:]
    private var replyDrainWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var notificationSourceEpoch: String?
    private var notificationInventoryTask: Task<Bool, Never>?
    private var notificationInventoryOwner = UUID()
    private var notificationFollowupPaged = false
    private var appliedApplicationContext: String?
    @ProductPublished private(set) var applicationReadRevision: UInt64 = 0
    private var prefetchedApplicationRevisions: [String: String] = [:]
    @ProductPublished private(set) var archivedNotificationRows: [ArchivedPhoneNotification] = []
    func applyRetainedNotifications(_ rows: [ArchivedPhoneNotification], profile: NotificationPolicyTarget? = nil) {
        if let profile, let id = profile.profileID, profile.deviceID == service.mainDeviceID,
            notificationCustomizations.currentProfile(for: profile.deviceID) != id
        {
            notificationCustomizations.observeCurrentProfile(deviceID: profile.deviceID, profileID: id)
            applyNotificationInventory(notificationInventory)
        }
        let own = rows.filter { $0.deviceID == service.mainDeviceID }
        guard own != archivedNotificationRows else { return }
        let gone = Set(archivedNotificationRows.map(\.id)).subtracting(own.map(\.id))
        if !gone.isEmpty { notificationCenter.removeRetainedNotifications(rows: gone) }
        archivedNotificationRows = own
        countUnseenArchived()
    }
    @ProductPublished private(set) var unseenArchivedCount = 0
    private func countUnseenArchived() {
        unseenArchivedCount = notificationViewingState.unseenArchivedCount(archivedNotificationRows)
    }
    func retainedDeliveryEnabled(_ source: AndroidNotificationSnapshot) -> Bool {
        guard deliveryPolicy.allows(packageName: source.packageName),
            notificationCenter.mode(source).deliversToNotificationCenter
        else { return false }
        guard service.sessionRole == .owner, !autoDismissRules.isEmpty else { return true }
        let posted = source.asPosted
        return !autoDismissRules.contains { autoDismissMatches($0, posted) }
    }
    func permitsBanners() async -> Bool { await notificationCenter.permitsBanners() }
    func deliverRetainedNotification(_ row: ArchivedPhoneNotification, previousHash: String?, first: Bool) async
        -> NotificationArchiveDeliveryState
    {
        guard let source = try? row.snapshot(), deliveryPolicy.allows(packageName: source.packageName),
            row.deviceID == service.mainDeviceID, service.allows(.notifications)
        else { return .permissionUnavailable }
        return await notificationCenter.postRetained(row, previousHash: previousHash, first: first)
    }
    func receiveMoved(_ rows: [AndroidNotificationSnapshot], device: String) {
        guard service.mainDeviceID == device, service.allows(.notifications) else { return }
        onMovedNotifications?(rows.filter { deliveryPolicy.allows(packageName: $0.packageName) })
    }
    static func movedForDopp(_ rows: [AndroidNotificationSnapshot], phoneNow: Int64, since start: Int64)
        -> (recent: [AndroidNotificationSnapshot], missed: [AndroidNotificationSnapshot])
    {
        let rows = rows.filter { $0.postedAtEpochMilliseconds >= phoneNow - missedWindowMilliseconds }
            .sorted { $0.postedAtEpochMilliseconds > $1.postedAtEpochMilliseconds }.map(\.asPosted)
        return (
            rows.filter { $0.postedAtEpochMilliseconds >= start }, rows.filter { $0.postedAtEpochMilliseconds < start }
        )
    }
    func revokeRetainedNotificationDelivery() {
        notificationCenter.removeRetainedNotifications()
    }
    @ProductPublished private(set) var notifications: [AndroidNotificationSnapshot] = []
    @ProductPublished private(set) var notificationRevision: UInt64 = 0
    private let notificationSnapshotCache = NotificationSnapshotCache()
    private(set) var cachedUnseenNotificationCount = 0
    private(set) var dismissibleNotificationCount = 0
    private(set) var retainedNotificationCount = 0
    @ProductPublished private(set) var notificationsLastViewed: Date?
    @ProductPublished private(set) var notificationSources: [NotificationSource] = []
    @ProductPublished private(set) var icons: [String: NSImage] = [:]
    @ProductPublished private(set) var sourceIcons: [NotificationCustomizationKey: NSImage] = [:]
    let notificationCustomizations: NotificationCustomizationStore
    let replyDraftRestore = NotificationReplyDraftRestore()
    let replyDrafts = NotificationReplyDrafts()
    func replyDraft(for id: String) -> NotificationReplyDraft {
        let source = notificationInventoryByID[id]
        return replyDrafts.draft(
            deviceID: notificationDeviceID, notificationID: id, title: source?.title ?? "",
            action: source?.replyAction?.id)
    }
    func replySource(_ reply: NotificationReplyOperation) -> AndroidNotificationSnapshot? {
        guard let current = notificationInventoryByID[reply.notificationID],
            reply.packageName == nil || current.packageName == reply.packageName,
            current.replyAction?.id == reply.actionID
                || reply.title.map(NotificationReplyDrafts.conversation)
                    == NotificationReplyDrafts.conversation(current.title)
        else { return nil }
        return notifications.first { $0.id == reply.notificationID }
    }
    let revealedNotification = CurrentValueSubject<String?, Never>(nil)
    private var customizationChanges: AnyCancellable?
    private struct CustomIconKey: Hashable {
        let source: NotificationCustomizationKey
        let digest: String
        let current: Bool?
    }
    private var customIconDevice: String?
    private var customIconGeneration = UUID()
    private var customIconBytes: [CustomIconKey: Data] = [:]
    private var customIconImages: [CustomIconKey: NSImage] = [:]
    private var customIconRecency: [CustomIconKey] = []
    private var customIconLoads: [CustomIconKey: (id: UUID, task: Task<Data?, Never>)] = [:]
    private let readCustomNotificationIcon: (NotificationCustomizationKey, Bool?) async -> Data?
    private let decodeCustomNotificationIcon: (Data) async -> NSImage?
    var notificationDeviceID: String? { service.mainDeviceID }
    var notificationRowsAccess: NotificationRowsAccess {
        let policy = service.preferences.policy
        return .resolve(
            allowed: service.allows(.notifications),
            macPermits: policy.connectionPermitted && policy.permits(.notifications),
            phonePolicyOn: service.status?.policy["notifications"], connected: service.isConnected,
            listener: notificationListenerHealth)
    }
    var applicationAccess: some Publisher<AppAccessSnapshot, Never> {
        service.$status.combineLatest(service.$phase, service.preferences.$policy, service.$identityEpoch)
            .map { [weak service] status, phase, policy, _ in
                AppAccessSnapshot(status: status, phase: phase, policy: policy, selectedDeviceID: service?.mainDeviceID)
            }
            .removeDuplicates()
    }
    var mediaArtwork: [ProductMedia.ArtworkKey: NSImage] { mediaOwner.mediaArtwork }
    @ProductPublished private(set) var macNotificationsReady = false
    @ProductPublished private(set) var deliveryPolicy: NotificationDeliveryPolicy
    @ProductPublished var search = ""
    @ProductPublished private(set) var pendingNotificationActions = Set<String>()
    @ProductPublished private(set) var isClearingNotifications = false
    @ProductPublished private(set) var notificationMessage: String?
    var onOpenNotification: ((String, String, String) -> Void)?
    private(set) var openedNotificationTarget: AndroidNotificationSnapshot?
    private(set) var openedNotificationPrefersPhone = false
    private let service: ProductService
    private let notificationCenter: RelayUserNotifications
    private let iconStorage: any NotificationIconStorage
    private var iconData: [String: (bytes: Data, revision: String?)] = [:]
    private var unavailableProfileIcons: Set<String> = []
    private var lastApplicationRevision: Int64?
    private var pendingIconChecks: Set<String>?
    private var applicationContext: String {
        "\(service.mainDeviceID ?? "")/\(iconGeneration)/\(service.status?.applicationRevision ?? 0)"
    }
    func iconRevision(_ id: String) -> String {
        applicationIconRevisions[id] ?? (service.status?.applicationRevision == nil ? "1" : "")
    }
    private var iconLoading: [NotificationIconBatcher.Key: Task<Data?, Never>] = [:]
    private var notificationIconsTask: Task<Void, Never>?
    private lazy var iconBatcher = NotificationIconBatcher { [weak self] keys in
        guard let self, let first = keys.first,
            first.generation == iconGeneration, service.status?.deviceID == first.device
        else { return [] }
        return await AutomaticReadExecution.$maximumRetries.withValue(5) {
            await AutomaticReadExecution.$purpose.withValue({ [weak self] in
                guard let self else { return false }
                return first.generation == self.iconGeneration && self.service.status?.deviceID == first.device
                    && keys.contains { self.iconRevision($0.package) == $0.revision }
            }) {
                await iconBatch(keys.map(\.package), target: first.device) ?? []
            }
        }
    }
    private var iconDiskLoading: [String: Task<Void, Never>] = [:]
    private var iconRecency = NotificationIconRecency()
    private var applicationIconRevisions: [String: String] = [:]
    @ProductPublished private(set) var iconGeneration = UUID()
    private var notificationBaselineEstablished = false
    private var lastNotificationRevisions: [String: String] = [:]
    private struct SentReply { let device: String, text: String, seen: String, sent: String }
    private var sentReplies: [String: SentReply] = [:]
    private(set) var notificationInventory: [AndroidNotificationSnapshot] = []
    private var visibleNoticePositions: [String: Int]?
    private var notificationInventoryByID: [String: AndroidNotificationSnapshot] = [:]
    private var notificationOrder = NotificationSnapshotOrder()
    private var notificationListSequence: Int64?
    private var notificationListWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private static let announcedChangeLimit: Duration = .seconds(2)
    private var notificationGeneration = UUID()
    private var notificationActionInventoryRevision: UInt64 = 0
    private var notificationActionReadyRevision: UInt64?
    private var notificationPolicyReadyRevision: UInt64?
    private var notificationActionConfirmedIDs = Set<String>()
    struct NotificationDetailScope: Equatable {
        let generation: UUID
        let deviceID: String?
    }
    var notificationDetailScope: NotificationDetailScope {
        .init(generation: notificationGeneration, deviceID: service.mainDeviceID)
    }
    private var requestedNotificationRemovalIDs = Set<String>()
    private var confirmedNotificationRemovalCount = 0
    private var notificationFeedbackTask: Task<Void, Never>?
    private let deliveryStore: NotificationDeliveryStore
    private let destinationStore: NotificationDestinationStore
    private var notificationViewingState: NotificationViewingState
    private var notificationHealthChanges: AnyCancellable?
    @ProductPublished private(set) var macNotificationHealth: RelayUserNotifications.AuthorizationState = .unknown
    func allowMacNotifications() async { _ = await notificationCenter.requestAuthorization() }
    private var statusChanges: AnyCancellable?
    @ProductPublished private(set) var refreshingNotifications = false
    @ProductPublished private(set) var notificationRefreshFailed = false
    private(set) var notificationCapturedComplete = false
    private var notificationRefreshRequested = false
    private var lastLocalNotificationRevision: Int64?
    private let now: () -> Date
    private let notificationInventoryCompletion: (() async -> Void)?
    var visibleMedia: [ProductMedia] { mediaOwner.visibleMedia }
    var nowPlayingMedia: ProductMedia? { mediaOwner.nowPlayingMedia }
    func selectMedia(id: String) { mediaOwner.selectMedia(id: id) }
    func hideMedia(_ item: ProductMedia) { mediaOwner.hideMedia(item) }
    func showMedia() { mediaOwner.showMedia() }
    private var refreshingApplications = false
    private var applicationRefreshWaiters: [CheckedContinuation<Void, Never>] = []
    init(
        service: ProductService, notificationCenter: RelayUserNotifications = .shared,
        deliveryStore: NotificationDeliveryStore = NotificationDeliveryStore(), now: @escaping () -> Date = Date.init,
        monotonicNow: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        decodeMediaArtwork: @escaping (Data) async -> NSImage? = ShellMediaArtworkDecoder.decode,
        notificationInventoryCompletion: (() async -> Void)? = nil,
        notificationDefaults: UserDefaults = .standard,
        iconStorage: any NotificationIconStorage = NotificationPreviewIconStorage(),
        replyStore: NotificationReplyStore = NotificationReplyStore(),
        notificationCustomizations: NotificationCustomizationStore? = nil,
        readCustomNotificationIcon: ((NotificationCustomizationKey, Bool?) async -> Data?)? = nil,
        decodeCustomNotificationIcon: @escaping (Data) async -> NSImage? = { await NotificationImageDecoder.decode($0) }
    ) {
        self.replyStore = replyStore
        let customizations =
            notificationCustomizations ?? NotificationCustomizationStore(authority: service.sessionRole == .owner)
        self.notificationCustomizations = customizations
        self.readCustomNotificationIcon =
            readCustomNotificationIcon ?? { await customizations.iconData(for: $0, isCurrentProfile: $1) }
        self.decodeCustomNotificationIcon = decodeCustomNotificationIcon
        autoDismissStore = NotificationAutoDismissStore(defaults: notificationDefaults)
        autoDismissRules = autoDismissStore.load()
        autoDismissDay = Calendar.current.startOfDay(for: now())
        autoDismissedToday = autoDismissStore.count(on: autoDismissDay)
        self.now = now
        self.mediaOwner = ProductMediaController(
            service: service, monotonicNow: monotonicNow,
            decodeMediaArtwork: decodeMediaArtwork)
        self.notificationInventoryCompletion = notificationInventoryCompletion
        self.service = service
        self.notificationCenter = notificationCenter
        self.iconStorage = iconStorage
        self.deliveryStore = deliveryStore
        self.destinationStore = NotificationDestinationStore(defaults: notificationDefaults)
        self.deliveryPolicy = deliveryStore.load()
        notificationCenter.setPreviewPolicyProvider { deliveryStore.previewPolicy($0) }
        let viewingState = NotificationViewingState(defaults: notificationDefaults, deviceID: service.mainDeviceID)
        self.notificationViewingState = viewingState
        self.notificationsLastViewed = viewingState.lastViewed
        mediaChanges = mediaOwner.objectWillChange.sink { [weak self] in
            self.map { $0.uiPublication.schedule($0.objectWillChange) }
        }
        notificationCenter.setCustomizationProvider { [weak self] key, current in
            self?.notificationCustomizations.customization(for: key, isCurrentProfile: current) ?? .init()
        }
        notificationCenter.setSourceIconProvider(
            { [weak self] value, device in
                guard let self, self.service.mainDeviceID == device else { return nil }
                return await self.notificationIcon(for: value)
            },
            revision: { [weak self] value, device in
                guard let self else { return "1" }
                let custom = self.notificationCustomizations.customization(
                    for: value.customizationKey(device: device), isCurrentProfile: value.sourceIsCurrentProfile)
                return custom.iconDigest.map { "custom/" + $0 } ?? "app/"
                    + self.iconRevision(NotificationSource(value).iconID ?? value.packageName) + "/"
                    + String(describing: value.sourceIsCurrentProfile)
            })
        customizationChanges = self.notificationCustomizations.$revision.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.pruneCustomNotificationIcons()
            self.notificationCenter.customizationsChanged()
            self.applyNotificationInventory(self.notificationInventory, previewChanged: true)
            self.scheduleNotificationIcons()
        }
        notificationHealthChanges = notificationCenter.$authorization.sink { [weak self] in
            self?.macNotificationHealth = $0
        }
        notificationLockChanges = notificationCenter.$phoneActionLockState.sink { [weak self] state in
            guard state == .unlocked else { return }
            Task { @MainActor [weak self] in
                self?.clearNotificationLockIssues()
                self?.scheduleAutoDismiss()
                self?.recoverNotificationWorkAfterUnlock()
            }
        }
        notificationCenter.setDismissHandler { [weak self] notificationID, revision in
            guard let self, let revision else { return }
            guard let target = service.status?.deviceID else {
                return self.notificationCenter.resolveDismissal(notificationID, confirmed: false)
            }
            Task { await self.dismiss(notificationID, target: target, expectedRevision: revision) }
        }
        notificationCenter.setDismissAllHandler { [weak self] in
            guard let self, let target = service.status?.deviceID else { return }
            Task { await self.dismissAll(target: target) }
        }
        notificationCenter.setOpenHandler { [weak self] id, actionID, package, name in
            guard let self, let target = service.status?.deviceID else { return }
            Task {
                await self.openNotification(
                    id: id, actionID: actionID, packageName: package, appName: name, target: target)
            }
        }
        notificationCenter.setBannerHandlers { [weak self] id, actionID, text, response in
            await self?.answerFromMacNotification(id: id, actionID: actionID, text: text, response: response)
        } keep: { [weak self] id, actionID, text, response in
            await self?.answerFromMacNotification(
                id: id, actionID: actionID, text: text, delivery: .queueUntilUnlocked, response: response)
        }
        notificationCenter.setNotificationButtonStateHandler { [weak self] records in
            self?.applyNotificationButtonStates(records)
        }
        notificationCenter.setNotificationButtonHandler { [weak self] button, queryOnly, sourceDevice in
            guard let self, service.mainDeviceID == sourceDevice else { return .failed }
            guard !notificationsAreStale, service.allows(.notifications) else { return .deferred }
            if queryOnly {
                let lookup = await service.lookupActionReceipt(
                    requestID: button.requestID, action: "notificationAction",
                    device: sourceDevice, feature: .notifications)
                if let receipt = try? lookup.receipt?.decodeReply(V2NotificationActionReceipt.self),
                    receipt.requestID == button.requestID, receipt.notificationID == button.notificationID,
                    receipt.logicalRevision
                        == notificationActionOperations[
                            .init(notificationID: button.notificationID, requestID: button.requestID)]?.logicalRevision
                {
                    return .receipt(
                        receipt.state == .submitted
                            ? .confirmed : receipt.state == .failed ? .failed(.rejected) : .unknown)
                }
                return .receipt(lookup.result)
            }
            let acknowledged = await performNotificationAction(
                id: button.notificationID, actionID: button.actionID,
                target: sourceDevice, requestID: button.requestID, refreshAfter: false, managedButton: true)
            if acknowledged { return .acknowledged }
            let result = notificationActionOperations[
                .init(notificationID: button.notificationID, requestID: button.requestID)]?.receiptResult
            if let result { return .receipt(result) }
            return .unknown
        }
    }
    nonisolated static let replyNoticePrefix = "reply."
    func answerFromMacNotification(
        id: String, actionID: String, text: String, delivery: ReplyDelivery = .sendIfAuthorized,
        response: RelayUserNotifications.BannerResponse? = nil
    ) async {
        guard let target = response?.device ?? service.mainDeviceID else { return }
        let requestID = UUID().uuidString.lowercased()
        guard
            await !performNotificationAction(
                id: id, actionID: actionID, text: text, target: target, requestID: requestID,
                delivery: delivery, after: response?.previous), !text.isEmpty, target == service.mainDeviceID
        else { return }
        let reply = notificationReplies.first { $0.id == requestID }
        guard reply?.state != .submitted else { return }
        let unknown = reply?.state == .unknown
        guard !unknown || reply?.logicalRevision != nil else { return }
        _ = await notificationCenter.postStatus(
            title: unknown ? L10n.render("답장이 갔는지 확인하지 못했어요") : L10n.render("답장을 보내지 못했어요"),
            body: reply == nil ? L10n.render("눌러서 다시 답장해 주세요.") : L10n.render("쓴 답장은 남아 있어요. 눌러서 확인해 주세요."),
            statusID: Self.replyNoticePrefix + id)
    }
    private func applyNotificationButtonStates(_ records: [NotificationButtonResponses.Record]) {
        guard records != notificationButtonResponses else { return }
        let previous = Dictionary(uniqueKeysWithValues: notificationButtonResponses.map { ($0.button.key, $0) })
        notificationButtonResponses = records
        var operations = notificationActionOperations
        for record in records where previous[record.button.key] != record {
            let key = NotificationOperationKey(
                notificationID: record.button.notificationID, requestID: record.button.requestID)
            var operation =
                operations[key]
                ?? .init(
                    key: key, deviceID: service.mainDeviceID,
                    action: "notificationAction", transportRequestID: nil, logicalRevision: nil)
            operation.buttonState = record.state
            operation.sourceRevision = record.button.sourceRevision
            if let receipt = record.receipt {
                operation.receiptResult = receipt
                switch receipt {
                case .confirmed: operation.issue = nil
                case .failed: operation.issue = .failed
                case .unknown: operation.issue = .unknown
                case .unavailable: operation.issue = .updatePhone
                }
            }
            switch record.state {
            case .expired, .deleted:
                operation.issue = .unavailable
                operation.receiptResult = .unavailable
                operation.transportRequestID = nil
                operation.terminalAt = record.updatedAt
            case .failed:
                if operation.issue == nil || operation.issue == .unknown { operation.issue = .failed }
                if case .failed = operation.receiptResult {} else { operation.receiptResult = .failed(.rejected) }
                operation.terminalAt = record.updatedAt
            case .acknowledged:
                operation.terminalAt = record.updatedAt
            case .pending, .sent: break
            }
            operations[key] = operation
        }
        notificationActionOperations = prunedNotificationActionOperations(operations)
    }
    func markNotificationsViewed(at date: Date? = nil) {
        guard notificationViewingState.deviceID == service.mainDeviceID else { return }
        if unseenArchivedCount > 0 {
            notificationViewingState.markArchiveViewed(archivedNotificationRows)
            unseenArchivedCount = 0
        }
        guard service.isConnected, !notificationsAreStale else { return }
        let newest =
            notificationSnapshot().chronological.first { !NotificationListSnapshot.isRetainedStatus($0) }?
            .postedAtEpochMilliseconds ?? 0
        let cutoff = max(date ?? now(), Date(timeIntervalSince1970: Double(newest) / 1_000))
        let displayedIDs = Set(notifications.map(\.id))
        let sourceRows = notificationInventory.filter { displayedIDs.contains($0.id) }
        if notificationInventory.isEmpty {
            notificationViewingState.markViewed(at: cutoff)
        } else {
            notificationViewingState.markViewed(sourceRows, among: notificationInventory, at: cutoff)
        }
        notificationsLastViewed = notificationViewingState.lastViewed
        cachedUnseenNotificationCount = notificationViewingState.unseenCount(sourceRows)
    }
    private func notificationPresentationRevision(_ item: AndroidNotificationSnapshot) -> String {
        NotificationReconciliation.fingerprint(item.preview(previewPolicy(for: item.packageName)))
    }
    func notificationOperations(for item: AndroidNotificationSnapshot) -> [NotificationOperationKey:
        NotificationActionOperation]
    {
        notificationOperations(for: item, in: notificationActionOperations)
    }
    func notificationOperations(
        for item: AndroidNotificationSnapshot,
        in operations: [NotificationOperationKey: NotificationActionOperation]
    ) -> [NotificationOperationKey: NotificationActionOperation] {
        let revision = notificationPresentationRevision(notificationInventoryByID[item.id] ?? item)
        return operations.filter {
            $0.key.notificationID == item.id
                && ($0.value.logicalRevision.map(item.onlyRepliesFollow) ?? ($0.value.sourceRevision == revision))
        }
    }
    func notificationResponses(for item: AndroidNotificationSnapshot) -> [NotificationButtonResponses.Record] {
        notificationResponses(for: item, in: notificationButtonResponses)
    }
    func notificationResponses(
        for item: AndroidNotificationSnapshot,
        in records: [NotificationButtonResponses.Record]
    ) -> [NotificationButtonResponses.Record] {
        let revision = notificationPresentationRevision(notificationInventoryByID[item.id] ?? item)
        return records.filter { $0.button.notificationID == item.id && $0.button.sourceRevision == revision }
    }
    func archivedNotifications(search: String = "") -> [ArchivedPhoneNotification] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return archivedNotificationRows.filter { row in
            guard let source = try? row.snapshot() else { return false }
            let custom = customization(for: source)
            let shown = source.preview(previewPolicy(for: source.packageName), customization: custom)
            return query.isEmpty || !NotificationListSnapshot([shown], search: query).isEmpty
        }
    }
    func notificationContentIsEmpty(search: String = "") -> Bool {
        notificationSnapshot(search: search).isEmpty && archivedNotifications(search: search).isEmpty
    }
    func notificationSnapshot(search: String = "") -> NotificationListSnapshot {
        notificationSnapshotCache.value(revision: notificationRevision, notifications: notifications, search: search)
    }
    var notificationActionsAllowed: Bool {
        service.allows(.notifications) && !notificationsAreStale
            && notificationActionReadyRevision == notificationActionInventoryRevision
            && notificationCenter.phoneActionsUnlocked
    }
    private func authorizeNotificationAction(automatic: Bool = false) -> Bool {
        let unlocked = recheckNotificationActionAuthorization()
        if unlocked, !automatic { notificationCenter.closeUnlockNotice() }
        return service.allows(.notifications) && !notificationsAreStale
            && notificationActionReadyRevision == notificationActionInventoryRevision && unlocked
    }
    @discardableResult func recheckNotificationActionAuthorization() -> Bool {
        let unlocked = notificationCenter.recheckPhoneActionAuthorization()
        if unlocked { clearNotificationLockIssues() }
        return unlocked
    }
    private func clearNotificationLockIssues() {
        if notificationActionIssue == .locked { notificationActionIssue = nil }
        for key in notificationActionOperations.keys where notificationActionOperations[key]?.issue == .locked {
            notificationActionOperations[key]?.issue = nil
        }
    }
    func notificationActionIssue(notificationID: String, requestID: String) -> ActionIssue? {
        notificationActionOperations[.init(notificationID: notificationID, requestID: requestID)]?.issue
    }
    private func beginNotificationOperation(
        id: String, requestID: String, device: String?, action: String,
        transportRequestID: String?, revision: String? = nil,
        resetLatestIssue: Bool = true
    ) -> NotificationOperationKey {
        pruneNotificationActionOperations()
        let key = NotificationOperationKey(notificationID: id, requestID: requestID)
        notificationActionOperations[key] = .init(
            key: key, deviceID: device, action: action,
            transportRequestID: transportRequestID, logicalRevision: revision,
            sourceRevision: notificationInventoryByID[id].map(notificationPresentationRevision))
        if resetLatestIssue { notificationActionIssue = nil }
        return key
    }
    private func finishNotificationOperation(
        _ key: NotificationOperationKey, issue: ActionIssue?,
        receipt: ActionReceiptResult = .unknown, terminalAt: Date? = nil
    ) {
        guard notificationActionOperations[key]?.receiptResult != .confirmed || receipt == .confirmed else { return }
        notificationActionOperations[key]?.finish(issue: issue, receipt: receipt, at: terminalAt ?? now())
        if issue == .unknown, notificationActionOperations[key]?.removalRequested == true {
            announce(NotificationOperationNotice.unconfirmed(.dismiss).message)
        }
        notificationActionIssue = issue
        pruneNotificationActionOperations()
    }
    private func pruneNotificationActionOperations() {
        notificationActionOperations = prunedNotificationActionOperations(notificationActionOperations)
    }
    private func prunedNotificationActionOperations(
        _ operations: [NotificationOperationKey: NotificationActionOperation]
    ) -> [NotificationOperationKey: NotificationActionOperation] {
        let terminal = operations.values.filter {
            guard $0.terminalAt != nil, checkingNotificationOperations[$0.key] == nil,
                !pendingNotificationActions.contains($0.key.notificationID),
                !(isClearingNotifications && $0.action == "notificationClearAll")
            else { return false }
            if $0.buttonState == .expired || $0.buttonState == .deleted { return true }
            switch $0.receiptResult {
            case .confirmed, .failed: return true
            case .unknown, .unavailable: return false
            }
        }
        let cutoff = now().addingTimeInterval(-Self.terminalNotificationOperationRetention)
        if terminal.count <= Self.maximumTerminalNotificationOperations
            && terminal.allSatisfy({ $0.terminalAt! > cutoff })
        {
            return operations
        }
        let retained = Set(
            terminal.filter { $0.terminalAt! > cutoff }.sorted {
                if $0.terminalAt != $1.terminalAt { return $0.terminalAt! > $1.terminalAt! }
                if $0.key.requestID != $1.key.requestID { return $0.key.requestID < $1.key.requestID }
                return $0.key.notificationID < $1.key.notificationID
            }.prefix(Self.maximumTerminalNotificationOperations).map(\.key))
        let removed = Set(terminal.map(\.key)).subtracting(retained)
        return removed.isEmpty ? operations : operations.filter { !removed.contains($0.key) }
    }
    func quiescePreviews(device: String) async {
        await PreviewDiskCache.shared.quiesce(device: device)
        guard service.status?.deviceID == device || service.mainDeviceID == device else { return }
        let work = Array(iconLoading.values)
        let disk = Array(iconDiskLoading.values)
        reset()
        for task in work { await task.value }
        for task in disk { await task.value }
    }
    func reset() {
        invalidateNotificationActionInventory()
        resetAutoDismiss()
        pruneNotificationActionOperations()
        archivedNotificationRows = archivedNotificationRows.filter { $0.deviceID == service.mainDeviceID }
        applications = []
        appliedApplicationContext = nil
        lastApplicationRevision = nil
        prefetchedApplicationRevisions = [:]
        pendingIconChecks = nil
        clearMedia()
        visibleNoticePositions = nil
        notifications = []
        replyDraftRestore.keepSources([])
        notificationRevision &+= 1
        _ = notificationSnapshot()
        cachedUnseenNotificationCount = 0
        dismissibleNotificationCount = 0
        retainedNotificationCount = 0
        notificationViewingState.selectDevice(service.mainDeviceID)
        notificationsLastViewed = notificationViewingState.lastViewed
        countUnseenArchived()
        notificationSources = []
        notificationReplies = []
        notificationClearResults = []
        notificationActionIssue = nil
        notificationButtonResponses = []
        notificationsAreStale = false
        notificationInventoryComplete = false
        notificationSourceEpoch = nil
        automaticReadAttempts = []
        pendingAutomaticReads = [:]
        notificationInventory = []
        notificationInventoryByID = [:]
        notificationFreshness = nil
        onDoppNotifications?(service.mainDeviceID, [], false)
        icons = [:]
        if customIconDevice != service.mainDeviceID { invalidateCustomNotificationIcons(device: service.mainDeviceID) }
        iconGeneration = UUID()
        notificationIconsTask?.cancel()
        notificationIconsTask = nil
        iconBatcher.reset()
        iconLoading.values.forEach { $0.cancel() }
        iconLoading = [:]
        iconDiskLoading.values.forEach { $0.cancel() }
        unavailableProfileIcons.removeAll()
        iconDiskLoading = [:]
        iconRecency = NotificationIconRecency()
        applicationIconRevisions = [:]
        iconData = [:]
        notificationBaselineEstablished = false
        lastNotificationRevisions = [:]
        notificationOrder = NotificationSnapshotOrder()
        lastLocalNotificationRevision = nil
        notificationGeneration = UUID()
        notificationInventoryTask?.cancel()
        notificationInventoryTask = nil
        notificationInventoryOwner = UUID()
        notificationRefreshRequested = false
        notificationFollowupPaged = false
        refreshingNotifications = false
        requestedNotificationRemovalIDs = []
        confirmedNotificationRemovalCount = 0
        notificationFeedbackTask?.cancel()
        notificationFeedbackTask = nil
        pendingNotificationActions = []
        isClearingNotifications = false
        notificationMessage = nil
        notificationRefreshFailed = false
        notificationCapturedComplete = false
    }
    func startMonitoring() {
        guard statusChanges == nil else { return }
        statusChanges = service.$status
            .map { $0.map { "\($0.deviceID)/\($0.revision)/\($0.applicationRevision ?? 0)" } }
            .removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in await self?.refreshAutomatically() } }
    }
    func refreshAutomatically() async {
        async let updated: Void = refreshChangedIcons()
        if service.allows(.notifications) {
            if let status = service.status {
                let key = "\(status.deviceID)/\(status.mediaRevision ?? 0)/\(status.notificationsReady)"
                if key != mediaOwner.lastMediaRefreshKey || mediaIsStale || mediaReadFailure != nil {
                    await refreshMedia()
                }
            }
            await refreshNotificationsAfterStatusChange(service.status)
            await notificationCenter.refreshAuthorization()
        }
        await updated
    }

    private func refreshChangedIcons() async {
        guard let status = service.status, let revision = status.applicationRevision, service.isConnected else {
            return
        }
        let changed = revision != lastApplicationRevision
        guard changed || (!service.notificationUpdatesPaused && pendingIconChecks?.isEmpty != true) else { return }
        let remaining = changed ? nil : pendingIconChecks
        lastApplicationRevision = revision
        pendingIconChecks = []
        let context = applicationContext
        var displayed = remaining ?? Set(iconData.keys)
        if remaining == nil, appliedApplicationContext != nil, service.allows(.screen) {
            let prefetch = !prefetchedApplicationRevisions.isEmpty
            let result = await refreshApplications(loadIcons: prefetch)
            guard context == applicationContext else { return }
            guard result == .updated || result == .reused else {
                lastApplicationRevision = nil
                return
            }
            if prefetch, appliedApplicationContext == context { displayed.subtract(applications.map(\.packageName)) }
        }
        var others = displayed
        if appliedApplicationContext == context { others.subtract(applications.map(\.packageName)) }
        if remaining == nil { others.formUnion(unavailableProfileIcons) }
        if service.notificationUpdatesPaused {
            pendingIconChecks = nil
        } else {
            var unchecked = others
            while !others.isEmpty {
                let ids = Array(others.prefix(NotificationCollectionLimits.iconBatchSize))
                others.subtract(ids)
                let entries = await iconBatch(ids, target: status.deviceID, revisionOnly: true)
                guard context == applicationContext else { return }
                for entry in entries ?? [] {
                    if let version = entry.iconRevision { updateIconRevision(entry.id, version: version) }
                    if entry.iconRevision != nil || (remaining != nil && entry.error != "timeout") {
                        unchecked.remove(entry.id)
                    }
                }
            }
            pendingIconChecks = unchecked
        }
        await fillIcons(displayed.filter { currentIconData($0) == nil && applicationIconRevisions[$0] != nil })
        scheduleNotificationIcons()
    }

    private func updateIconRevision(_ id: String, version: String?, force: Bool = false) {
        let previous = iconData[id]?.revision ?? applicationIconRevisions[id]
        applicationIconRevisions[id] = version
        if force || previous != version || unavailableProfileIcons.contains(id) {
            if icons[id] != nil, version == nil || currentIconData(id) != nil {
                icons[id] = nil
                iconData[id] = nil
            }
            unavailableProfileIcons.remove(id)
            prefetchedApplicationRevisions[id] = nil
        }
    }

    enum ApplicationRefreshResult: Equatable { case updated, reused, failed, unavailable }
    func apps(force: Bool = false, loadIcons: Bool = true) async {
        _ = await refreshApplications(force: force, loadIcons: loadIcons)
    }
    @discardableResult func refreshApplications(force: Bool = false, loadIcons: Bool = true) async
        -> ApplicationRefreshResult
    {
        if !force, !loadIcons, appliedApplicationContext == applicationContext { return .reused }
        while refreshingApplications {
            await withCheckedContinuation { applicationRefreshWaiters.append($0) }
        }
        let requestedContext = applicationContext
        if !force && appliedApplicationContext == requestedContext {
            if !loadIcons
                || applications.allSatisfy({
                    prefetchedApplicationRevisions[$0.packageName] == applicationIconRevisions[$0.packageName]
                })
            {
                return .reused
            }
        }
        guard !Task.isCancelled else { return .unavailable }
        refreshingApplications = true
        defer {
            refreshingApplications = false
            let waiters = applicationRefreshWaiters
            applicationRefreshWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        let token = iconGeneration
        guard let target = service.status?.deviceID else { return .unavailable }
        do {
            if !force, appliedApplicationContext == requestedContext {
                var missing: [String] = []
                for application in applications
                where prefetchedApplicationRevisions[application.packageName]
                    != applicationIconRevisions[application.packageName]
                {
                    let ready = await prepareIcon(application.packageName, target: target)
                    guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else {
                        return .unavailable
                    }
                    if ready {
                        prefetchedApplicationRevisions[application.packageName] =
                            applicationIconRevisions[application.packageName]
                    } else {
                        missing.append(application.packageName)
                    }
                }
                let loaded = await fillIcons(missing)
                guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else {
                    return .unavailable
                }
                for package in loaded { prefetchedApplicationRevisions[package] = applicationIconRevisions[package] }
                return .reused
            }
            let next: ProductApplicationList = try await service.request(
                "apps", parameters: ["force": force ? "true" : "false"], feature: .screen, target: target)
            guard requestedContext == applicationContext, service.status?.deviceID == target else {
                return .unavailable
            }
            let previous = Set(applications.map(\.packageName))
            let shown = Set(iconData.keys)
            applications = next.applications.uniqueIdentities()
            appliedApplicationContext = requestedContext
            let revisions = Dictionary(
                uniqueKeysWithValues: applications.map { ($0.packageName, $0.iconRevision ?? "1") })
            let forcedLegacy =
                force ? Set(applications.filter { $0.iconRevision?.isEmpty != false }.map(\.packageName)) : []
            for package in previous.union(revisions.keys) {
                updateIconRevision(package, version: revisions[package], force: forcedLegacy.contains(package))
            }
            applicationReadRevision &+= 1
            guard loadIcons else { return .updated }
            var missing: [AndroidApplication] = []
            for application in applications
            where prefetchedApplicationRevisions[application.packageName] != revisions[application.packageName]
                || (force && currentIconData(application.packageName) == nil)
            {
                let ready =
                    if forcedLegacy.contains(application.packageName) {
                        currentIconData(application.packageName) != nil
                    } else {
                        await prepareIcon(
                            application.packageName, target: target, shown: shown.contains(application.packageName))
                    }
                guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else {
                    return .unavailable
                }
                if !ready { missing.append(application) }
                prefetchedApplicationRevisions[application.packageName] =
                    ready ? revisions[application.packageName] : nil
            }
            let loaded = await fillIcons(missing.filter { !forcedLegacy.contains($0.packageName) }.map(\.packageName))
            let forced = await fillIcons(
                missing.filter { forcedLegacy.contains($0.packageName) }.map(\.packageName), force: true)
            guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else {
                return .unavailable
            }
            for package in loaded.union(forced) { prefetchedApplicationRevisions[package] = revisions[package] }
            return .updated
        } catch {
            service.report(error)
            return .failed
        }
    }
    private func prepareIcon(_ package: String, target: String, shown: Bool = false) async -> Bool {
        if !shown, iconData[package] == nil,
            await iconStorage.has(device: target, package: package, revision: iconRevision(package))
        {
            return true
        }
        await loadIcon(package)
        return currentIconData(package) != nil
    }
    private func iconBatch(_ ids: [String], target: String, revisionOnly: Bool = false) async -> [ProductPreviewEntry]?
    {
        guard !ids.isEmpty, let encoded = try? JSONEncoder().encode(ids),
            let value = String(data: encoded, encoding: .utf8)
        else { return [] }
        var parameters = ["ids": value]
        if revisionOnly { parameters["revisionOnly"] = "true" }
        do {
            let result: ProductPreviewBatch = try await AutomaticReadExecution.$prefetch.withValue(true) {
                try await service.request("icons", parameters: parameters, target: target)
            }
            return result.entries
        } catch { return nil }
    }
    func reconcileVisibility(_ status: ProductStatus?, policy: ProductPolicy? = nil) {
        let policy = policy ?? service.preferences.policy
        if let health = status?.notificationListenerHealth { notificationListenerHealth = health }
        if !policy.connectionPermitted || !policy.permits(.notifications) || status?.policy["notifications"] == false {
            invalidateNotificationActionInventory()
            notificationCenter.removeAndroid(ids: notificationInventory.map(\.id))
            applyNotificationInventory([])
            notificationOrder = NotificationSnapshotOrder()
            lastLocalNotificationRevision = nil
            notificationCapturedComplete = false
            lastNotificationRevisions = [:]
            notificationBaselineEstablished = false
            clearMedia()
        } else if status?.connected != true || status?.notificationsReady != true {
            notificationCapturedComplete = false
            notificationsAreStale = true
            if status?.notificationsReady == false { clearMedia() } else { markMediaStale(.unavailable) }
        }
    }

    private func currentIconData(_ package: String) -> Data? {
        guard let cached = iconData[package], cached.revision != nil else { return nil }
        return cached.bytes
    }

    func loadVisibleAppIcon(_ package: String) async {
        await ContentDownloadExecution.$userInitiated.withValue(true) {
            _ = await fetchIcon(package, force: false)
        }
    }

    func loadIcon(_ package: String) async {
        guard let target = service.mainDeviceID else { return }
        let revision = service.status?.deviceID == target ? iconRevision(package) : ""
        if let cached = iconData[package], cached.revision != nil || revision.isEmpty {
            _ = iconRecency.touch(package)
            return
        }
        if let pending = iconDiskLoading[package] {
            await pending.value
            return
        }
        let token = iconGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if token == iconGeneration { iconDiskLoading.removeValue(forKey: package) } }
            let exact =
                revision.isEmpty ? nil : await iconStorage.read(device: target, package: package, revision: revision)
            let data: Data?
            if let exact {
                data = exact
            } else if !package.contains("@"), iconData[package] == nil {
                data = await iconStorage.lastIcon(device: target, package: package)
            } else {
                return
            }
            guard let data, data.count <= NotificationCollectionLimits.iconBytes,
                !Task.isCancelled, token == iconGeneration, service.mainDeviceID == target,
                let image = await NotificationImageDecoder.decode(data),
                !Task.isCancelled, token == iconGeneration, service.mainDeviceID == target,
                currentIconData(package) == nil,
                exact == nil || (service.status?.deviceID == target && iconRevision(package) == revision)
            else { return }
            cacheIcon(image, data: data, package: package, revision: exact == nil ? nil : revision)
        }
        iconDiskLoading[package] = task
        await task.value
    }
    private func cacheIcon(_ image: NSImage, data: Data, package: String, revision: String?) {
        if let evicted = iconRecency.touch(package) {
            icons.removeValue(forKey: evicted)
            iconData.removeValue(forKey: evicted)
        }
        icons[package] = image
        iconData[package] = (data, revision)
    }
    private func profileIconFallback(_ key: NotificationIconBatcher.Key, fetchMain: Bool) async -> Data? {
        guard let separator = key.package.firstIndex(of: "@") else { return nil }
        let main = String(key.package[..<separator])
        func current() -> Bool {
            !Task.isCancelled && key.generation == iconGeneration && service.mainDeviceID == key.device
                && iconRevision(key.package) == key.revision && unavailableProfileIcons.contains(key.package)
        }
        func restore(_ id: String) async -> Data? {
            guard let data = await iconStorage.lastIcon(device: key.device, package: id),
                data.count <= NotificationCollectionLimits.iconBytes, current(),
                let image = await NotificationImageDecoder.decode(data), current()
            else { return nil }
            cacheIcon(image, data: data, package: key.package, revision: "")
            return data
        }
        if let last = await restore(key.package) { return last }
        guard current() else { return nil }
        let borrowed = fetchMain ? await notificationIcon(main) : iconData[main]?.bytes
        if let data = borrowed, current(), let image = icons[main] {
            cacheIcon(image, data: data, package: key.package, revision: "")
            return data
        }
        guard current() else { return nil }
        return await restore(main)
    }

    func notificationIcon(_ package: String, force: Bool = false) async -> Data? {
        let generation = iconGeneration
        let data = await fetchIcon(package, force: force)
        guard generation == iconGeneration, !Task.isCancelled else { return nil }
        return data ?? iconData[package]?.bytes
    }
    private func fetchIcon(_ package: String, force: Bool) async -> Data? {
        if force && unavailableProfileIcons.contains(package) { updateIconRevision(package, version: nil, force: true) }
        if let cached = currentIconData(package) {
            _ = iconRecency.touch(package)
            return cached
        }
        let token = iconGeneration
        if !force { await loadIcon(package) }
        guard token == iconGeneration, !Task.isCancelled else { return nil }
        if let cached = currentIconData(package) { return cached }
        guard let target = service.mainDeviceID, service.status?.deviceID == target || package.contains("@") else {
            return nil
        }
        let revision = iconRevision(package)
        let task: Task<Data?, Never>
        let key = NotificationIconBatcher.Key(device: target, generation: token, package: package, revision: revision)
        if let pending = iconLoading[key] {
            task = pending
        } else {
            task = Task { [weak self] in
                guard let self else { return nil }
                defer { if token == iconGeneration { iconLoading.removeValue(forKey: key) } }
                if !force && unavailableProfileIcons.contains(package) {
                    return await profileIconFallback(key, fetchMain: false)
                }
                let entry = service.status?.deviceID == target ? await iconBatcher.entry(for: key) : nil
                guard !Task.isCancelled, token == iconGeneration, service.mainDeviceID == target,
                    iconRevision(package) == revision
                else { return nil }
                if entry?.data == nil && package.contains("@") {
                    unavailableProfileIcons.insert(package)
                    return await profileIconFallback(key, fetchMain: true)
                }
                guard let entry, let data = entry.data, data.count <= NotificationCollectionLimits.iconBytes,
                    let image = await NotificationImageDecoder.decode(data),
                    !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target,
                    iconRevision(package) == revision
                else { return nil }
                let received = entry.iconRevision ?? revision
                unavailableProfileIcons.remove(package)
                cacheIcon(image, data: data, package: package, revision: received)
                if !received.isEmpty {
                    await iconStorage.write(data, device: target, package: package, revision: received)
                }
                return data
            }
            iconLoading[key] = task
        }
        let data = await task.value
        guard !Task.isCancelled, token == iconGeneration, service.mainDeviceID == target else { return nil }
        return data
    }
    func customization(for value: AndroidNotificationSnapshot) -> NotificationCustomization {
        customization(for: NotificationSource(value))
    }
    func customization(for value: NotificationSource) -> NotificationCustomization {
        guard let device = service.mainDeviceID else { return .init() }
        return notificationCustomizations.customization(
            for: value.customizationKey(device: device), isCurrentProfile: value.sourceIsCurrentProfile)
    }
    func notificationImage(_ value: AndroidNotificationSnapshot) -> NSImage? {
        notificationImage(NotificationSource(value))
    }
    func notificationImage(_ value: NotificationSource) -> NSImage? {
        if let device = service.mainDeviceID, customization(for: value).iconDigest != nil {
            return sourceIcons[value.customizationKey(device: device)]
        }
        return icons[value.iconID ?? value.packageName]
    }
    func notificationIcon(for value: AndroidNotificationSnapshot) async -> Data? {
        await notificationIcon(for: NotificationSource(value))
    }
    func notificationIcon(for value: NotificationSource, retryProfile: Bool = false) async -> Data? {
        guard let device = service.mainDeviceID else { return nil }
        if customIconDevice != device { invalidateCustomNotificationIcons(device: device) }
        let source = value.customizationKey(device: device)
        if let digest = notificationCustomizations.customization(
            for: source, isCurrentProfile: value.sourceIsCurrentProfile
        ).iconDigest {
            let key = CustomIconKey(source: source, digest: digest, current: value.sourceIsCurrentProfile)
            if let bytes = customIconBytes[key] {
                touchCustomIcon(key)
                return bytes
            }
            let task: Task<Data?, Never>
            if let pending = customIconLoads[key] {
                task = pending.task
            } else {
                let generation = customIconGeneration
                let job = UUID()
                let current = value.sourceIsCurrentProfile
                task = Task { [weak self] in
                    guard let self else { return nil }
                    defer { if self.customIconLoads[key]?.id == job { self.customIconLoads[key] = nil } }
                    guard let bytes = await self.readCustomNotificationIcon(source, current),
                        self.customIconIsCurrent(key, current: current, generation: generation), !Task.isCancelled,
                        bytes.count <= 262_144
                    else { return nil }
                    guard let image = await self.decodeCustomNotificationIcon(bytes),
                        self.customIconIsCurrent(key, current: current, generation: generation), !Task.isCancelled
                    else { return nil }
                    self.customIconBytes[key] = bytes
                    self.customIconImages[key] = image
                    self.sourceIcons[source] = image
                    self.touchCustomIcon(key)
                    return bytes
                }
                customIconLoads[key] = (job, task)
            }
            let bytes = await task.value
            guard !Task.isCancelled, customIconDevice == device, service.mainDeviceID == device,
                notificationCustomizations.customization(for: source, isCurrentProfile: value.sourceIsCurrentProfile)
                    .iconDigest == digest
            else { return nil }
            return bytes
        }
        let id = value.iconID ?? value.packageName
        return await notificationIcon(id, force: retryProfile && unavailableProfileIcons.contains(id))
    }
    private func customIconIsCurrent(_ key: CustomIconKey, current: Bool?, generation: UUID) -> Bool {
        customIconGeneration == generation && customIconDevice == key.source.deviceID
            && service.mainDeviceID == key.source.deviceID
            && notificationCustomizations.customization(for: key.source, isCurrentProfile: current).iconDigest
                == key.digest
    }
    private func invalidateCustomNotificationIcons(device: String?) {
        customIconGeneration = UUID()
        customIconDevice = device
        customIconLoads.values.forEach { $0.task.cancel() }
        customIconLoads = [:]
        customIconBytes = [:]
        customIconImages = [:]
        customIconRecency = []
        sourceIcons = [:]
    }
    private func pruneCustomNotificationIcons() {
        let invalid = Set(
            (Array(customIconBytes.keys) + Array(customIconLoads.keys)).filter {
                notificationCustomizations.customization(for: $0.source, isCurrentProfile: $0.current).iconDigest
                    != $0.digest
            })
        for key in invalid {
            customIconLoads.removeValue(forKey: key)?.task.cancel()
            customIconBytes[key] = nil
            customIconImages[key] = nil
            sourceIcons[key.source] = nil
        }
        customIconRecency.removeAll { invalid.contains($0) }
    }
    private func touchCustomIcon(_ key: CustomIconKey) {
        customIconRecency.removeAll { $0 == key }
        customIconRecency.append(key)
        while customIconRecency.count > 128 || customIconBytes.values.reduce(0, { $0 + $1.count }) > 16 * 1_024 * 1_024
        {
            let oldest = customIconRecency.removeFirst()
            customIconBytes[oldest] = nil
            customIconImages[oldest] = nil
            sourceIcons[oldest.source] = nil
        }
    }
    @discardableResult private func fillIcons(_ packages: [String], force: Bool = false) async -> Set<String> {
        let tasks = Array(Set(packages)).sorted().map { package in
            (package, Task { await self.fetchIcon(package, force: force) })
        }
        return await withTaskCancellationHandler {
            var loaded = Set<String>()
            for (package, task) in tasks {
                if await task.value != nil { loaded.insert(package) }
            }
            return loaded
        } onCancel: {
            tasks.forEach { $0.1.cancel() }
        }
    }
    private func scheduleNotificationIcons() {
        guard notificationIconsTask == nil else { return }
        let token = iconGeneration
        notificationIconsTask = Task { [weak self] in
            guard let self else { return }
            defer { if token == iconGeneration { notificationIconsTask = nil } }
            var attempted = Set<String>()
            while !Task.isCancelled, token == iconGeneration, !service.notificationUpdatesPaused {
                if let device = service.mainDeviceID {
                    var prepared = Set<NotificationCustomizationKey>()
                    for value in notifications
                    where notificationCustomizations.customization(
                        for: value.customizationKey(device: device), isCurrentProfile: value.sourceIsCurrentProfile
                    ).iconDigest != nil {
                        guard prepared.insert(value.customizationKey(device: device)).inserted else { continue }
                        _ = await notificationIcon(for: value)
                    }
                }
                let missing = Set(
                    notifications.compactMap { value in
                        customization(for: value).iconDigest == nil
                            ? (NotificationSource(value).iconID ?? value.packageName) : nil
                    }
                ).subtracting(attempted).filter { currentIconData($0) == nil }
                guard !missing.isEmpty else { return }
                attempted.formUnion(missing)
                await fillIcons(Array(missing))
            }
        }
    }
    private func clearMedia() { mediaOwner.reset() }
    private func markMediaStale(_ failure: MediaReadFailure) { mediaOwner.markMediaStale(failure) }
    func refreshMedia() async { await mediaOwner.refreshMedia() }
    func mediaPosition(_ item: ProductMedia) -> Double { mediaOwner.mediaPosition(item) }
    func mediaArtwork(for item: ProductMedia) -> NSImage? { mediaOwner.mediaArtwork(for: item) }
    func loadMediaArtwork(_ item: ProductMedia) async { await mediaOwner.loadMediaArtwork(item) }
    func mediaAction(_ action: String, id: String) async { await mediaOwner.mediaAction(action, id: id) }
    @discardableResult func beginMediaAction(_ action: String, id: String) -> Task<Void, Never> {
        mediaOwner.beginMediaAction(action, id: id)
    }
    @discardableResult func beginMediaSeek(id: String, positionMilliseconds: Int64) -> Task<Void, Never> {
        mediaOwner.beginMediaSeek(id: id, positionMilliseconds: positionMilliseconds)
    }
    func dismissMediaCommandNotice(id: String) { mediaOwner.dismissMediaCommandNotice(id: id) }
    func mediaSeek(id: String, positionMilliseconds: Int64) async {
        await mediaOwner.mediaSeek(id: id, positionMilliseconds: positionMilliseconds)
    }
    func refreshNotificationsAfterStatusChange(_ status: ProductStatus?) async {
        guard service.activeTransport == .local, service.allows(.notifications), !service.notificationUpdatesPaused,
            let status,
            status.deviceID == service.status?.deviceID,
            (status.notificationRevision ?? status.revision) != lastLocalNotificationRevision
                || (notificationInventoryTask == nil && notificationsAreStale && !notificationCapturedComplete)
        else { return }
        let revision = status.notificationRevision ?? status.revision
        lastLocalNotificationRevision = revision
        if status.notificationListSequence != nil {
            while let task = notificationInventoryTask {
                _ = await task.value
                guard lastLocalNotificationRevision == revision || lastLocalNotificationRevision == nil,
                    status.deviceID == service.status?.deviceID, service.activeTransport == .local,
                    service.allows(.notifications), !service.notificationUpdatesPaused
                else { return }
                if notificationInventoryTask == task { break }
            }
            lastLocalNotificationRevision = revision
            if heldNotificationsCover(status) { return }
        }
        await AutomaticReadExecution.$prefetch.withValue(true) { await refreshNotifications(changed: true) }
    }
    private func heldNotificationsCover(_ status: ProductStatus) -> Bool {
        guard notificationInventoryComplete, !notificationsAreStale,
            status.notificationListEpoch == notificationSourceEpoch,
            let changed = status.notificationListSequence, let held = notificationListSequence
        else { return false }
        return held > changed
    }
    private var readsNotificationPagesDirectly: Bool {
        guard service.activeTransport == .local, let capabilities = service.session?.channel.negotiatedCapabilities
        else { return false }
        return capabilities.contains("pagedLists") && capabilities.contains("notificationFieldsV2")
    }
    private var announcesNotificationChanges: Bool {
        service.status?.notificationListSequence != nil && notificationInventoryComplete && !notificationsAreStale
            && !service.notificationUpdatesPaused
    }
    private func readAfterNotificationAction(until settled: () -> Bool) async {
        guard announcesNotificationChanges else { return await refreshNotifications(changed: true) }
        let generation = notificationGeneration
        let deadline = ContinuousClock.now + Self.announcedChangeLimit
        while !settled() {
            guard generation == notificationGeneration, !Task.isCancelled else { return }
            guard await nextNotificationList(before: deadline) else {
                guard generation == notificationGeneration else { return }
                return await refreshNotifications(changed: true)
            }
        }
    }
    private func readAfterNotificationButton() async {
        guard announcesNotificationChanges else { return await refreshNotifications(changed: true) }
        let generation = notificationGeneration
        let held = notificationListSequence
        Task { [weak self] in
            try? await Task.sleep(for: Self.announcedChangeLimit)
            guard let self, generation == notificationGeneration, held == notificationListSequence else { return }
            await refreshNotifications(changed: true)
        }
    }
    private func nextNotificationList(before deadline: ContinuousClock.Instant) async -> Bool {
        let id = UUID()
        let limit = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            self?.notificationListWaiters.removeValue(forKey: id)?.resume(returning: false)
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { notificationListWaiters[id] = $0 }
    }
    func refreshNotifications(changed: Bool = false) async {
        pruneNotificationActionOperations()
        guard !service.notificationUpdatesPaused else { return }
        _ = await refreshNotificationInventory(paged: false, changed: changed)
    }
    private func refreshNotificationInventory(paged: Bool, changed: Bool) async -> Bool {
        if let task = notificationInventoryTask {
            if changed {
                notificationRefreshRequested = true
                notificationFollowupPaged = notificationFollowupPaged || paged
            }
            return await task.value
        }
        let generation = notificationGeneration
        let owner = UUID()
        let target = service.status?.deviceID
        notificationInventoryOwner = owner
        let task = Task { [self] in
            refreshingNotifications = true
            defer {
                if owner == notificationInventoryOwner {
                    refreshingNotifications = false
                    notificationInventoryTask = nil
                }
            }
            var usePages = paged || readsNotificationPagesDirectly
            var applied = false
            var cursorRestarts = 0
            var retryStaleCursor = false
            repeat {
                retryStaleCursor = false
                notificationRefreshRequested = false
                notificationFollowupPaged = false
                guard !Task.isCancelled, generation == notificationGeneration, target == service.status?.deviceID,
                    service.allows(.notifications), !service.notificationUpdatesPaused
                else { return false }
                do {
                    if usePages {
                        applied = try await readNotificationPages(generation: generation)
                    } else {
                        let read: ObservedProductRead<AndroidNotificationSnapshotResponse> = try await service.request(
                            "notifications", feature: .notifications)
                        let data = read.value
                        let freshness: SnapshotFreshness
                        if read.evidence == nil, service.status?.protocolVersion == 1, data.pagingAvailable != true {
                            freshness = SnapshotFreshness(observation: data.observation)
                        } else {
                            freshness = SnapshotFreshness(evidence: read.evidence)
                        }
                        guard generation == notificationGeneration, target == service.status?.deviceID,
                            service.allows(.notifications), !service.notificationUpdatesPaused, !Task.isCancelled
                        else { return false }
                        if data.pagingAvailable == true, data.complete == false,
                            freshness.isFresh()
                                || (read.evidence?.decision == .applyStale
                                    && read.evidence?.observation.delivery == .live)
                        {
                            applied = try await readNotificationPages(generation: generation)
                        } else {
                            applied = await applyRemoteNotifications(
                                data, freshness: freshness, capturedComplete: data.isComplete)
                        }
                    }
                } catch {
                    guard generation == notificationGeneration, target == service.status?.deviceID,
                        service.allows(.notifications), !service.notificationUpdatesPaused, !Task.isCancelled
                    else { return false }
                    lastLocalNotificationRevision = nil
                    if error as? ConnectionEngineError == .staleObservation, cursorRestarts == 0 {
                        cursorRestarts += 1
                        retryStaleCursor = true
                    } else {
                        notificationRefreshFailed = true
                        notificationsAreStale = true
                    }
                    applied = false
                }
                usePages = retryStaleCursor || notificationFollowupPaged || readsNotificationPagesDirectly
            } while retryStaleCursor || notificationRefreshRequested
            return applied
        }
        notificationInventoryTask = task
        let result = await task.value
        await notificationInventoryCompletion?()
        return result
    }
    @discardableResult
    func applyRemoteNotifications(
        _ response: AndroidNotificationSnapshotResponse,
        freshness: SnapshotFreshness? = nil, capturedComplete: Bool = false
    ) async -> Bool {
        pruneNotificationActionOperations()
        let evidence = freshness ?? SnapshotFreshness(observation: response.observation)
        let fresh = evidence.isFresh()
        let inventoryCurrent = evidence.isInventoryCurrent()
        guard !service.notificationUpdatesPaused else { return false }
        if let health = response.listenerHealth { notificationListenerHealth = health }
        if fresh, response.pagingAvailable == true, response.complete == false {
            var order = notificationOrder
            if !order.accepts(response), notificationInventoryComplete, !notificationsAreStale { return true }
            return await AutomaticReadExecution.$prefetch.withValue(true) {
                await refreshNotificationInventory(paged: true, changed: true)
            }
        }
        guard response.permissionGranted else {
            invalidateNotificationActionInventory()
            notificationsAreStale = true
            notificationInventoryComplete = false
            if fresh, response.listenerHealth == .accessDenied || response.listenerHealth == .disabled {
                notificationCenter.removeAndroid(ids: notificationInventory.map(\.id))
                applyNotificationInventory([])
                notificationOrder = NotificationSnapshotOrder()
            }
            return false
        }
        guard service.allows(.notifications) else { return false }
        guard notificationOrder.accepts(response) else {
            return fresh && response.pagingAvailable == true && notificationInventoryComplete && !notificationsAreStale
        }
        notificationListSequence = response.observation.flatMap { Int64($0.sequence) }
        invalidateNotificationActionInventory()
        let revision = notificationActionInventoryRevision
        let generation = notificationGeneration
        let target = service.mainDeviceID
        notificationCapturedComplete = capturedComplete
        let sameListener = notificationSourceEpoch == response.observation?.sourceEpoch
        let firstInventory = !sameListener || !notificationBaselineEstablished
        if let previous = notificationSourceEpoch, let current = response.observation?.sourceEpoch, previous != current
        {
            resetAutoDismiss()
            automaticReadAttempts = []
            pendingAutomaticReads = [:]
        }
        notificationSourceEpoch = response.observation?.sourceEpoch
        notificationInventoryComplete = inventoryCurrent && response.isComplete
        notificationsAreStale = !inventoryCurrent
        if notificationRefreshFailed { notificationRefreshFailed = false }
        let incoming = response.notifications.uniqueIdentities().filter { $0.fieldsV2?.localOnly != true }
        let incomingIDs = Set(incoming.map(\.id))
        notificationActionConfirmedIDs = incomingIDs
        let next =
            notificationInventoryComplete
            ? incoming : incoming + notificationInventory.filter { !incomingIDs.contains($0.id) }
        let currentIDs = Set(next.map(\.id))
        if notificationInventoryComplete {
            var confirmed: [NotificationOperationKey] = []
            for (key, operation) in notificationActionOperations
            where operation.deviceID == target
                && ((operation.logicalRevision != nil && operation.issue == nil) || operation.removalRequested)
                && operation.receiptResult == .unknown
                && ["notification", "notificationClearAll"].contains(operation.action)
                && !currentIDs.contains(key.notificationID)
            {
                confirmed.append(key)
            }
            if !confirmed.isEmpty {
                let hasClear = confirmed.contains { notificationActionOperations[$0]?.action == "notificationClearAll" }
                applyNotificationOutcomes(confirmed.map { ($0, .confirmed, .dismissed) })
                if hasClear && !isClearingNotifications { showClearResult() }
            }
        }
        let gone = notificationInventoryComplete ? requestedNotificationRemovalIDs.subtracting(currentIDs) : []
        if !gone.isEmpty {
            requestedNotificationRemovalIDs.subtract(gone)
            confirmedNotificationRemovalCount = gone.count
            announce(L10n.render("알림 지움"))
        }
        let currentRevisions = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0.seenRevision) })
        let newIDs: Set<String> =
            notificationBaselineEstablished && fresh
            ? Set(currentRevisions.compactMap { lastNotificationRevisions[$0.key] != $0.value ? $0.key : nil }) : []
        if notificationInventoryComplete {
            let currentKeys = Set(next.map(autoDismissKey))
            autoDismissHandled.formIntersection(currentKeys)
            autoDismissAttempts = autoDismissAttempts.filter { currentKeys.contains($0.key) }
        }
        notificationActionReadyRevision = fresh ? revision : nil
        applyNotificationInventory(next)
        let waiters = notificationListWaiters.values
        notificationListWaiters = [:]
        waiters.forEach { $0.resume(returning: true) }
        let buttonRevision = notificationCenter.observeButtonInventory(
            next.filter { deliveryPolicy.allows(packageName: $0.packageName) },
            confirmed: { [weak self] id in
                guard let self else { return false }
                return revision == notificationActionInventoryRevision && generation == notificationGeneration
                    && target == service.mainDeviceID && fresh
                    && (response.isComplete || incomingIDs.contains(id))
            }, ready: notificationActionAuthority(), checkingPolicy: fresh && onNotificationPolicyEvidenceChanged != nil
        )
        if fresh {
            autoDismissInventoryRevision &+= 1
            for item in notifications where newIDs.contains(item.id) {
                if let id = NotificationSource(item).iconID, unavailableProfileIcons.contains(id) {
                    updateIconRevision(id, version: nil, force: true)
                }
            }
            scheduleNotificationIcons()
            await onNotificationPolicyEvidenceChanged?()
        }
        guard revision == notificationActionInventoryRevision, generation == notificationGeneration,
            target == service.mainDeviceID, service.allows(.notifications), !service.notificationUpdatesPaused,
            !Task.isCancelled
        else { return false }
        let currentFresh = fresh && !notificationsAreStale
        notificationPolicyReadyRevision = currentFresh ? revision : nil
        notificationCenter.completeButtonPolicy(
            revision: buttonRevision, fresh: currentFresh, ready: notificationActionAuthority())
        if currentFresh { scheduleAutoDismiss() }
        var clearing = service.sessionRole == .owner ? Set(autoDismissCandidates().map(\.id)) : []
        if !clearing.isEmpty { clearing.formUnion(summariesCovered(by: clearing).map(\.id)) }
        let repeated = Set(
            next.filter { $0.fieldsV2?.alertOnce == true && lastNotificationRevisions[$0.id] != nil }.map(\.id))
        await notificationCenter.synchronizeAndroid(
            next.filter { deliveryPolicy.allows(packageName: $0.packageName) && !clearing.contains($0.id) },
            newIDs: newIDs.subtracting(repeated), allowAlerts: currentFresh,
            actionAuthority: notificationActionAuthority(), buttonInventoryRevision: buttonRevision)
        guard revision == notificationActionInventoryRevision, generation == notificationGeneration,
            target == service.mainDeviceID
        else { return false }
        if currentFresh {
            notificationBaselineEstablished = true
            lastNotificationRevisions = currentRevisions
        }
        if currentFresh { notificationFreshness = evidence }
        if currentFresh, let onFreshNotifications {
            onFreshNotifications(next.filter { deliveryPolicy.allows(packageName: $0.packageName) }, evidence)
        }
        if currentFresh, let onDoppNotifications {
            let oldest = Int64(now().timeIntervalSince1970 * 1000) - Self.missedWindowMilliseconds
            let incoming =
                firstInventory
                ? notifications.filter { $0.postedAtEpochMilliseconds >= oldest && permitsNotificationDetail($0.id) }
                : newIDs.isEmpty
                    ? [] : notifications.filter { newIDs.contains($0.id) && permitsNotificationDetail($0.id) }
            onDoppNotifications(target, incoming, firstInventory)
        }
        await performAutomaticReads(next, newIDs: newIDs)
        return true
    }
    private func invalidateNotificationActionInventory() {
        notificationActionInventoryRevision &+= 1
        notificationActionReadyRevision = nil
        notificationPolicyReadyRevision = nil
        notificationActionConfirmedIDs = []
    }
    private func notificationActionAuthority() -> @MainActor (String) -> Bool {
        let revision = notificationActionInventoryRevision
        let generation = notificationGeneration
        let target = service.mainDeviceID
        return { [weak self] notificationID in
            guard let self else { return false }
            return target != nil && target == service.mainDeviceID && generation == notificationGeneration
                && revision == notificationActionInventoryRevision && notificationActionReadyRevision == revision
                && (notificationInventoryComplete || notificationActionConfirmedIDs.contains(notificationID))
                && !notificationsAreStale && service.allows(.notifications)
        }
    }
    private func readNotificationPages(generation: UUID) async throws -> Bool {
        guard let target = service.status?.deviceID else { return false }
        var assembly = NotificationPageAssembly()
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let request = try V2PageRequest(
                requestID: UUID().uuidString.lowercased(), domain: .notifications,
                query: [:], cursor: cursor, budgetBytes: 720_896)
            let encoded = String(decoding: try V2JSON.encode(request), as: UTF8.self)
            let read: ObservedProductRead<V2Page> = try await AutomaticReadExecution.$scope.withValue(
                generation.uuidString
            ) {
                try await AutomaticReadExecution.$purpose.withValue({ [self] in
                    generation == notificationGeneration && target == service.status?.deviceID
                        && service.allows(.notifications)
                        && !service.notificationUpdatesPaused
                }) {
                    try await service.request(
                        "notifications", parameters: ["notificationPage": encoded], feature: .notifications,
                        target: target)
                }
            }
            try Task.checkCancellation()
            let page = read.value
            if let evidence = read.evidence {
                guard evidence.observation == page.observation else { throw V2Error.invalid }
            }
            guard generation == notificationGeneration, target == service.status?.deviceID,
                service.allows(.notifications), !service.notificationUpdatesPaused
            else { throw CancellationError() }
            if let complete = try assembly.append(page) {
                return await applyRemoteNotifications(
                    complete, freshness: SnapshotFreshness(evidence: read.evidence), capturedComplete: true)
            }
            cursor = page.nextCursor
        } while cursor != nil
        return false
    }
    func previewPolicy(for package: String) -> NotificationPreviewPolicy { deliveryStore.previewPolicy(package) }
    func savedPreviewPolicy(for package: String) -> NotificationPreviewPolicy? {
        deliveryStore.savedPreviewPolicy(package)
    }
    func menuBarPreview(_ item: AndroidNotificationSnapshot) -> MenuBarNotificationPreview {
        MenuBarNotificationPreview(
            item, policy: previewPolicy(for: item.packageName), customization: customization(for: item))
    }
    lazy var previewPolicyChanges: AnyPublisher<Void, Never> = { [deliveryStore] in
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in deliveryStore.previewFingerprint }
            .removeDuplicates()
            .map { _ in () }
            .share()
            .eraseToAnyPublisher()
    }()
    var defaultPreviewPolicy: NotificationPreviewPolicy { deliveryStore.defaultPreviewPolicy }
    func setDefaultPreviewPolicy(_ policy: NotificationPreviewPolicy) {
        deliveryStore.setDefaultPreviewPolicy(policy)
        if policy != .showContent {
            notificationCenter.removeRetainedNotifications { [deliveryStore] in
                deliveryStore.savedPreviewPolicy($0) == nil
            }
        }
        previewPolicyChanged()
    }
    func setPreviewPolicy(_ policy: NotificationPreviewPolicy?, for package: String) {
        deliveryStore.setPreviewPolicy(policy, package: package)
        if previewPolicy(for: package) != .showContent {
            notificationCenter.removeRetainedNotifications(package: package)
        }
        previewPolicyChanged()
    }
    private func previewPolicyChanged() {
        applyNotificationInventory(notificationInventory, previewChanged: true)
        Task {
            await notificationCenter.synchronizeAndroid(
                notificationInventory.filter { deliveryPolicy.allows(packageName: $0.packageName) },
                newIDs: [], actionAuthority: notificationActionAuthority(), presentationOnly: true)
        }
    }
    func isPhoneOnlyDestination(_ packageName: String) -> Bool {
        destinationStore.load()[packageName]?.destination == .phoneOnly
    }
    func isNotificationEnabled(for packageName: String) -> Bool {
        deliveryPolicy.allows(packageName: packageName)
    }
    func setNotificationEnabled(_ enabled: Bool, for packageName: String) {
        guard !enabled || destinationStore.load()[packageName]?.destination != .phoneOnly else { return }
        deliveryPolicy.setEnabled(enabled, packageName: packageName)
        deliveryStore.save(deliveryPolicy)
        if !enabled {
            notificationCenter.removeRetainedNotifications(package: packageName)
            let ids = notificationInventory.lazy.filter { $0.packageName == packageName }.map(\.id)
            notificationCenter.removeAndroid(ids: ids)
        }
        applyNotificationInventory(notificationInventory)
        if enabled { scheduleNotificationIcons() }
    }
    func setMacNotificationMode(_ mode: MacNotificationMode?, for packageName: String, appName: String) {
        setNotificationEnabled(true, for: packageName)
        service.preferences.setMacNotificationMode(mode, for: packageName, appName: appName)
        notificationCenter.customizationsChanged()
    }
    func enableAllNotifications() {
        let destinations = destinationStore.load()
        for packageName in deliveryPolicy.mutedPackageNames where destinations[packageName]?.destination != .phoneOnly {
            deliveryPolicy.setEnabled(true, packageName: packageName)
        }
        deliveryStore.save(deliveryPolicy)
        applyNotificationInventory(notificationInventory)
        scheduleNotificationIcons()
    }
    func notificationReadCapability(for packageName: String) -> NotificationReadCapability {
        guard service.status?.appVersionCode ?? 0 >= 158 else { return .unsupported }
        let rows = notificationInventory.filter { $0.packageName == packageName }
        if rows.contains(where: { $0.readAction != nil }) { return .markAsRead }
        if rows.contains(where: \.isDismissible) { return .dismissOnly }
        return notificationsAreStale || rows.isEmpty ? .unknown : .unsupported
    }
    func setAutomaticRead(_ enabled: Bool, for packageName: String) {
        guard AndroidPackageName.isNotificationSource(packageName) else { return }
        if enabled { automaticReadPackages.insert(packageName) } else { automaticReadPackages.remove(packageName) }
    }
    var notificationStatusMessage: String? {
        guard let message = notificationMessage else { return nil }
        if SavedWords.has(message, for: "알림 지움") {
            return L10n.render("\(confirmedNotificationRemovalCount)개 지움")
        }
        if SavedWords.has(message, for: "지우기 요청됨") {
            return L10n.render("폰에서 알림을 지우는 중")
        }
        return message
    }

    private func announce(_ message: String) {
        notificationMessage = message
        expireNotificationFeedback()
    }
    func refuseNotificationAction() {
        announce(NotificationOperationNotice.unavailable(.action).message)
        Task { await refreshNotifications(changed: true) }
    }
    private func confirmNotificationRemovals(_ revisions: [String: String]) {
        let removed = Set(
            notificationInventory.filter { $0.fieldsV2 != nil && revisions[$0.id] == $0.fieldsV2?.logicalRevision }.map(
                \.id))
        guard !removed.isEmpty else { return }
        applyNotificationInventory(notificationInventory.filter { !removed.contains($0.id) })
        notificationCenter.removeAndroid(ids: removed)
    }

    private func recordRequestedNotificationRemoval(_ key: NotificationOperationKey) {
        notificationActionOperations[key]?.removalRequested = true
        notificationFeedbackTask?.cancel()
        notificationFeedbackTask = nil
        requestedNotificationRemovalIDs.insert(key.notificationID)
        notificationMessage = L10n.render("지우기 요청됨")
    }

    private func showClearResult() {
        guard let summary = NotificationClearSummary.text(notificationClearResults) else { return }
        announce(summary)
    }

    private func expireNotificationFeedback() {
        notificationFeedbackTask?.cancel()
        let receipt = notificationMessage
        let deadline = ContinuousClock.now.advanced(by: NotificationCollectionLimits.feedbackDuration)
        notificationFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, notificationMessage == receipt else { return }
            notificationMessage = nil
        }
    }

    func dismissNotifications(for packageName: String, ids requestedIDs: Set<String>? = nil) async {
        await clearDisplayedNotifications(
            notifications.filter { $0.packageName == packageName && requestedIDs?.contains($0.id) != false })
    }

    @discardableResult func dismiss(
        _ id: String, target: String? = nil,
        requestID: String = UUID().uuidString.lowercased(), refreshAfter: Bool = true,
        expectedRevision: String? = nil, logicalRevision: String? = nil
    ) async -> Bool {
        let device = target ?? service.mainDeviceID
        let key = beginNotificationOperation(
            id: id, requestID: requestID, device: device,
            action: "notification", transportRequestID: requestID)
        guard authorizeNotificationAction(automatic: !refreshAfter), !pendingNotificationActions.contains(id),
            !isClearingNotifications,
            let shown = notificationInventoryByID[id], shown.isDismissible,
            expectedRevision == nil || expectedRevision == NotificationReconciliation.fingerprint(shown),
            logicalRevision == nil || logicalRevision == shown.fieldsV2?.logicalRevision
        else {
            notificationCenter.resolveDismissal(id, confirmed: false)
            finishNotificationOperation(
                key, issue: notificationCenter.phoneActionsUnlocked ? .unavailable : .locked,
                receipt: .failed(.rejected))
            return false
        }
        notificationActionOperations[key]?.logicalRevision = shown.fieldsV2?.logicalRevision
        var parameters = ["id": id]
        if let fields = shown.fieldsV2 {
            guard let epoch = notificationSourceEpoch else {
                finishNotificationOperation(key, issue: .unavailable, receipt: .failed(.rejected))
                return false
            }
            parameters["logicalRevision"] = fields.logicalRevision
            parameters["sourceEpoch"] = epoch
        }
        let generation = notificationGeneration
        pendingNotificationActions.insert(id)
        notificationMessage = nil
        defer { releaseNotificationAction(id, generation: generation) }
        do {
            let receipt: ProductReceipt = try await service.request(
                "notification", parameters: parameters, feature: .notifications, target: device, requestID: requestID)
            guard generation == notificationGeneration else { return false }
            if !refreshAfter, receipt.state == "already_absent" { autoDismissHandled.insert(autoDismissKey(shown)) }
            if let fields = shown.fieldsV2 {
                finishNotificationOperation(key, issue: nil, receipt: .confirmed)
                confirmNotificationRemovals([id: fields.logicalRevision])
                confirmedNotificationRemovalCount = 1
                announce(L10n.render("알림 지움"))
            } else if notificationActionOperations[key]?.receiptResult != .confirmed {
                recordRequestedNotificationRemoval(key)
            }
            if refreshAfter {
                await readAfterNotificationAction { [self] in
                    notificationInventoryComplete && notificationInventoryByID[id] == nil
                }
            }
            let confirmed =
                notificationActionOperations[key]?.receiptResult == .confirmed
                || (notificationInventoryComplete && notificationInventoryByID[id] == nil)
            guard confirmed || refreshAfter else { return true }
            notificationCenter.resolveDismissal(id, confirmed: confirmed)
            finishNotificationOperation(
                key, issue: confirmed ? nil : .unknown, receipt: confirmed ? .confirmed : .unknown)
            return true
        } catch {
            guard generation == notificationGeneration else { return false }
            let confirmed = notificationActionOperations[key]?.receiptResult == .confirmed
            notificationCenter.resolveDismissal(id, confirmed: confirmed)
            let result = Self.notificationMutationFailure(error)
            finishNotificationOperation(key, issue: result == .unknown ? .unknown : .failed, receipt: result)
            return confirmed
        }
    }

    func dismissAll(target: String? = nil) async {
        await clearDisplayedNotifications(
            notifications.filter { !NotificationListSnapshot.isRetainedStatus($0) }, target: target)
    }
    private func applyNotificationOutcomes(
        _ updates: [(NotificationOperationKey, ActionReceiptResult, V2ClearOutcome?)]
    ) {
        var operations = notificationActionOperations
        var changed: [NotificationClearResult] = []
        var ids = Set<String>()
        var issue: ActionIssue?
        let date = now()
        for (key, receipt, outcome) in updates {
            guard var operation = operations[key], operation.receiptResult != .confirmed else { continue }
            let failure: ActionIssue? = receipt == .confirmed ? nil : receipt == .unknown ? .unknown : .failed
            operation.finish(issue: failure, receipt: receipt, at: date)
            operations[key] = operation
            issue = issue ?? failure
            if operation.action == "notificationClearAll", ids.insert(key.notificationID).inserted {
                changed.append(.init(id: key.notificationID, outcome: outcome))
            }
        }
        notificationActionOperations = prunedNotificationActionOperations(operations)
        if !changed.isEmpty {
            notificationClearResults = notificationClearResults.filter { !ids.contains($0.id) } + changed
        }
        notificationActionIssue = issue
    }
    private func summariesCovered(by selected: Set<String>) -> [AndroidNotificationSnapshot] {
        let children = Dictionary(
            grouping: notificationInventory.filter { $0.fieldsV2?.groupSummary == false }, by: \.groupingIdentity)
        return notificationInventory.filter { summary in
            summary.fieldsV2?.groupSummary == true && !selected.contains(summary.id)
                && summary.groupingIdentity.flatMap { children[$0] }?.allSatisfy { selected.contains($0.id) } == true
        }
    }
    func clearDisplayedNotifications(_ displayed: [AndroidNotificationSnapshot], target: String? = nil) async {
        guard !isClearingNotifications, target == nil || target == service.status?.deviceID else { return }
        var selected = displayed.uniqueIdentities().filter {
            !NotificationListSnapshot.isRetainedStatus($0) && !pendingNotificationActions.contains($0.id)
        }
        guard !selected.isEmpty else { return }
        let shown = Set(selected.map(\.id))
        selected += summariesCovered(by: shown)
        guard authorizeNotificationAction() else { return refuseNotificationAction() }
        let generation = notificationGeneration
        let target = target ?? service.status?.deviceID
        isClearingNotifications = true
        notificationClearResults = []
        notificationActionIssue = nil
        notificationMessage = nil
        defer {
            if generation == notificationGeneration {
                isClearingNotifications = false
                scheduleAutoDismiss(excluding: Set(selected.map(autoDismissKey)))
            }
            pruneNotificationActionOperations()
        }
        let exact = notificationSourceEpoch != nil && selected.allSatisfy { $0.fieldsV2 != nil }
        var legacyKeys: [String: NotificationOperationKey] = [:]
        if exact, let sourceEpoch = notificationSourceEpoch {
            for start in stride(from: 0, to: selected.count, by: 200) {
                guard authorizeNotificationAction(), generation == notificationGeneration else { return }
                let values = Array(selected[start..<min(selected.count, start + 200)])
                let selectionIDs = Set(values.map(\.id))
                let requestID = UUID().uuidString.lowercased()
                var operations = prunedNotificationActionOperations(notificationActionOperations)
                let keys = values.filter { shown.contains($0.id) }.map { item in
                    let key = NotificationOperationKey(notificationID: item.id, requestID: requestID)
                    operations[key] = .init(
                        key: key, deviceID: target, action: "notificationClearAll",
                        transportRequestID: requestID, logicalRevision: item.fieldsV2?.logicalRevision,
                        clearSelectionIDs: selectionIDs,
                        sourceRevision: notificationInventoryByID[item.id].map(notificationPresentationRevision))
                    return key
                }
                notificationActionOperations = operations
                do {
                    let request = try V2ClearAllRequest(
                        requestID: requestID,
                        items: values.map {
                            try V2ClearItem(id: $0.id, logicalRevision: $0.fieldsV2!.logicalRevision)
                        })
                    let result = try await service.clearSelection(
                        request, ids: selectionIDs, epoch: sourceEpoch, device: target)
                    guard generation == notificationGeneration else { return }
                    applyNotificationOutcomes(
                        result.results.map { item in
                            let confirmed = item.outcome == .dismissed || item.outcome == .already_absent
                            return (
                                .init(notificationID: item.id, requestID: requestID),
                                confirmed ? .confirmed : .failed(.rejected), item.outcome
                            )
                        })
                    let cleared = Set(
                        result.results.filter { $0.outcome == .dismissed || $0.outcome == .already_absent }.map(\.id))
                    confirmNotificationRemovals(
                        Dictionary(
                            uniqueKeysWithValues: values.filter { cleared.contains($0.id) }
                                .map { ($0.id, $0.fieldsV2!.logicalRevision) }))
                } catch {
                    guard generation == notificationGeneration else { return }
                    let result = Self.notificationMutationFailure(error)
                    applyNotificationOutcomes(keys.map { ($0, result, result == .unknown ? nil : .failed) })
                }
            }
        } else {
            notificationActionIssue = .updatePhone
            for item in selected {
                guard authorizeNotificationAction(), generation == notificationGeneration else { return }
                let requestID = UUID().uuidString.lowercased()
                let key = beginNotificationOperation(
                    id: item.id, requestID: requestID, device: target,
                    action: "notification", transportRequestID: requestID, resetLatestIssue: false)
                legacyKeys[item.id] = key
                do {
                    let _: ProductReceipt = try await service.request(
                        "notification", parameters: ["id": item.id],
                        feature: .notifications, target: target, requestID: requestID)
                    guard generation == notificationGeneration else { return }
                    recordRequestedNotificationRemoval(key)
                } catch {
                    guard generation == notificationGeneration else { return }
                    let result = Self.notificationMutationFailure(error)
                    if case .failed = result { notificationClearResults.append(.init(id: item.id, outcome: .failed)) }
                    finishNotificationOperation(key, issue: result == .unknown ? .unknown : .failed, receipt: result)
                }
            }
        }
        let cleared =
            exact
            ? selected.map(\.id).filter { id in
                notificationClearResults.contains {
                    $0.id == id && ($0.outcome == .dismissed || $0.outcome == .already_absent)
                }
            } : selected.map(\.id)
        await readAfterNotificationAction { [self] in
            notificationInventoryComplete && cleared.allSatisfy { notificationInventoryByID[$0] == nil }
        }
        guard generation == notificationGeneration else { return }
        if !exact {
            let existing = Set(notificationClearResults.map(\.id))
            for item in selected where !existing.contains(item.id) {
                let confirmed = notificationInventoryComplete && notificationInventoryByID[item.id] == nil
                if confirmed { notificationClearResults.append(.init(id: item.id, outcome: .dismissed)) }
                if let key = legacyKeys[item.id], notificationActionOperations[key]?.receiptResult != .confirmed {
                    finishNotificationOperation(
                        key, issue: confirmed ? nil : .unknown, receipt: confirmed ? .confirmed : .unknown)
                }
            }
        }
        showClearResult()
    }
    func openNotification(_ notification: AndroidNotificationSnapshot, preferPhone: Bool = false) {
        guard authorizeNotificationAction() else { return refuseNotificationAction() }
        guard let action = notification.openAction, let target = service.status?.deviceID else {
            return announce(L10n.render("이 알림에는 열기 동작이 없어요."))
        }
        Task {
            await openNotification(
                id: notification.id, actionID: action.id,
                packageName: notification.packageName, appName: notification.appName, target: target,
                preferPhone: preferPhone)
        }
    }

    private func openNotification(
        id: String, actionID: String, packageName: String, appName: String, target: String,
        preferPhone: Bool = false
    ) async {
        guard
            let notification = notificationInventory.first(where: {
                $0.id == id && $0.packageName == packageName && $0.openAction?.id == actionID
            })
        else {
            return announce(ProductError.remote("stale_action").localizedDescription)
        }
        guard !pendingNotificationActions.contains(id) else { return }
        let generation = notificationGeneration
        let requested = await performNotificationAction(id: id, actionID: actionID, target: target)
        guard generation == notificationGeneration, service.status?.deviceID == target else { return }
        guard requested else { return announce(L10n.render("폰에서 알림을 열지 못했어요")) }
        openedNotificationTarget = notification
        openedNotificationPrefersPhone = preferPhone
        defer {
            openedNotificationTarget = nil
            openedNotificationPrefersPhone = false
        }
        onOpenNotification?(packageName, appName, target)
    }
    func notificationDetail(_ id: String) async throws -> ProductNotificationDetail {
        let revision = notificationInventoryByID[id]?.fieldsV2?.logicalRevision
        do { return try await readNotificationDetail(id) } catch NotificationDetailError.sourceChanged {
            guard let revision, let current = notificationInventoryByID[id]?.fieldsV2?.logicalRevision,
                current != revision
            else { throw NotificationDetailError.sourceChanged }
            return try await readNotificationDetail(id)
        }
    }
    private func readNotificationDetail(_ id: String) async throws -> ProductNotificationDetail {
        guard permitsNotificationDetail(id) else { throw NotificationDetailError.previewRestricted }
        let generation = notificationGeneration
        let target = service.mainDeviceID
        guard let notification = notificationInventoryByID[id] else { throw ProductError.changedDevice }
        var parameters = ["id": id]
        if deliveryStore.previewPolicy(notification.packageName) == .showContent {
            parameters["allowSensitiveContent"] = "true"
        }
        if let revision = notification.fieldsV2?.logicalRevision {
            parameters["logicalRevision"] = revision
            parameters["me"] = L10n.render("나")
        }
        let detail: ProductNotificationDetail = try await service.request(
            "notificationDetail", parameters: parameters, feature: .notifications)
        guard detail.id == id, detail.png.count <= NotificationCollectionLimits.detailBytes,
            detail.body.count <= NotificationCollectionLimits.detailCharacters,
            notifications.contains(where: { $0.id == id }), generation == notificationGeneration,
            target == service.mainDeviceID
        else { throw ProductError.changedDevice }
        guard notificationInventoryByID[id] == notification else { throw NotificationDetailError.sourceChanged }
        guard permitsNotificationDetail(id) else { throw NotificationDetailError.previewRestricted }
        let prepared = await NotificationDetailImage.prepare(detail)
        guard generation == notificationGeneration, target == service.mainDeviceID,
            notifications.contains(where: { $0.id == id })
        else { throw ProductError.changedDevice }
        guard notificationInventoryByID[id] == notification else { throw NotificationDetailError.sourceChanged }
        guard permitsNotificationDetail(id) else { throw NotificationDetailError.previewRestricted }
        return prepared
    }
    func canShowDoppNotice(_ item: DoppNotice, device: String) -> Bool {
        guard service.mainDeviceID == device, notificationRowsAccess != .hidden,
            deliveryPolicy.allows(packageName: item.package)
        else { return false }
        let key = NotificationCustomizationKey(deviceID: device, profileID: item.profile, packageName: item.package)
        return !notificationCustomizations.customization(for: key, isCurrentProfile: item.isCurrent).hideContent
            && previewPolicy(for: item.package).permitsFullContent(visibility: item.isPublic ? .public : .private)
    }
    func doppNotice(_ source: String) -> AndroidNotificationSnapshot? {
        if visibleNoticePositions == nil {
            var positions = [String: Int](minimumCapacity: notifications.count)
            for i in notifications.indices { positions[DoppNotice.fingerprint(notifications[i])] = i }
            visibleNoticePositions = positions
        }
        return visibleNoticePositions?[source].map { notifications[$0] }
    }
    static func movedToMac(_ source: String, in rows: [ArchivedPhoneNotification]) -> Bool {
        rows.contains { (try? $0.snapshot()).map { DoppNotice.fingerprint($0.asPosted) } == source }
    }
    func dismissDoppNotice(_ item: DoppNotice, device: String, memory: DoppMemory = DoppMemory()) async -> Bool {
        if canShowDoppNotice(item, device: device), doppNotice(item.source) == nil,
            Self.movedToMac(item.source, in: archivedNotificationRows)
        {
            return true
        }
        guard canShowDoppNotice(item, device: device), notificationActionsAllowed,
            let current = doppNotice(item.source), current.isBulkDismissible,
            DoppNotice.eligible(current, memory: memory),
            let actual = notificationInventoryByID[current.id]
        else { return false }
        return await dismiss(
            current.id, target: device, expectedRevision: NotificationReconciliation.fingerprint(actual))
    }
    func offersShowingContent(_ item: AndroidNotificationSnapshot) -> Bool {
        service.preferences.isAuthority && !item.isSeparateProfileSource && !customization(for: item).hideContent
    }
    func permitsNotificationDetail(_ id: String) -> Bool { notificationInventoryByID[id].map(permitsDetail) ?? false }
    func permitsDetail(_ item: AndroidNotificationSnapshot) -> Bool {
        !customization(for: item).hideContent
            && item.permitsFullContentPreview(deliveryStore.previewPolicy(item.packageName))
    }
    func loadPendingReplies() async {
        guard let device = service.mainDeviceID, beginReplyWork(device) else { return }
        defer { endReplyWork(device) }
        do {
            let values = try await replyStore.all(device: device)
            if service.mainDeviceID == device, !removedReplyDevices.contains(device) {
                notificationReplies = values
                for value in values {
                    let key = NotificationOperationKey(notificationID: value.notificationID, requestID: value.id)
                    if notificationActionOperations[key] == nil {
                        _ = beginNotificationOperation(
                            id: value.notificationID, requestID: value.id, device: device,
                            action: "notificationAction", transportRequestID: value.transportRequestID,
                            revision: value.logicalRevision)
                        let result: ActionReceiptResult =
                            value.state == .submitted
                            ? .confirmed : value.state == .failed ? .failed(.rejected) : .unknown
                        finishNotificationOperation(
                            key, issue: value.state == .unknown ? .unknown : value.state == .failed ? .failed : nil,
                            receipt: result, terminalAt: value.terminalAt ?? value.createdAt)
                    }
                }
            }
        } catch { if !removedReplyDevices.contains(device) { notificationActionIssue = .storage } }
    }
    func discardReply(_ id: String) async {
        let notificationID = notificationReplies.first { $0.id == id }?.notificationID
        do { try await replyStore.remove(id) } catch {
            notificationActionIssue = .storage
            return
        }
        notificationReplies.removeAll { $0.id == id }
        guard let notificationID else { return }
        notificationActionOperations[.init(notificationID: notificationID, requestID: id)] = nil
        removeReplyNotice(notificationID)
    }
    private func rememberSentReply(_ reply: NotificationReplyOperation, queryOnly: Bool) {
        guard reply.deviceID == service.mainDeviceID, let sent = reply.logicalRevision, !reply.text.isEmpty,
            let item = notificationInventoryByID[reply.notificationID], item.onlyRepliesFollow(sent)
        else { return }
        if queryOnly,
            notificationReplies.contains(where: {
                $0.notificationID == item.id && $0.deviceID == reply.deviceID && $0.state == .submitted
                    && $0.createdAt > reply.createdAt && $0.logicalRevision.map(item.onlyRepliesFollow) == true
            })
        {
            return
        }
        sentReplies[item.id] = .init(device: reply.deviceID, text: reply.text, seen: item.seenRevision, sent: sent)
        applyNotificationInventory(notificationInventory)
    }
    private func withSentReply(_ item: AndroidNotificationSnapshot) -> AndroidNotificationSnapshot {
        guard let reply = sentReplies[item.id], item.ownReply == nil || item.fieldsV2?.logicalRevision == reply.sent
        else { return item }
        let fields = item.fieldsV2
        let legacyHidden =
            fields?.visibility == .public
            ? fields?.imageStatus == .restricted
            : item.body.isEmpty
                || (fields?.publicVersion?.title == item.title && fields?.publicVersion?.body == item.body)
        guard item.hiddenByAndroid != true, !(item.contentHidden ?? legacyHidden) else { return item }
        var item = item
        item.ownReply = reply.text
        return item
    }
    private func showReply(_ reply: NotificationReplyOperation) {
        guard let index = notificationReplies.firstIndex(where: { $0.id == reply.id }) else { return }
        notificationReplies[index] = reply
    }
    private func removeReplyNotice(_ notificationID: String) {
        guard !notificationReplies.contains(where: { $0.notificationID == notificationID && $0.state != .submitted })
        else { return }
        notificationCenter.removeStatus(Self.replyNoticePrefix + notificationID)
    }
    private func beginReplyWork(_ device: String) -> Bool {
        guard !removedReplyDevices.contains(device) else { return false }
        replyWork[device, default: 0] += 1
        return true
    }
    private func endReplyWork(_ device: String) {
        replyWork[device, default: 1] -= 1
        if replyWork[device] == 0 {
            replyWork.removeValue(forKey: device)
            for waiter in replyDrainWaiters.removeValue(forKey: device) ?? [] { waiter.resume() }
        }
    }
    func quiesceNotificationReplies(for device: String) async {
        removedReplyDevices.insert(device)
        await replyStore.quiesce(device: device)
        if replyWork[device, default: 0] > 0 {
            await withCheckedContinuation { replyDrainWaiters[device, default: []].append($0) }
        }
    }
    func resumeNotificationRepliesAfterPairing(for device: String) async {
        await replyStore.resumeAfterPairing(device: device)
        removedReplyDevices.remove(device)
    }
    @discardableResult func forgetNotificationReplies(for device: String) async throws -> Int {
        await quiesceNotificationReplies(for: device)
        do {
            let removed = try await replyStore.forget(device: device)
            replyDrafts.forget(deviceID: device)
            notificationReplies.removeAll { $0.deviceID == device }
            notificationActionOperations = notificationActionOperations.filter { $0.value.deviceID != device }
            return removed
        } catch {
            notificationActionIssue = .storage
            throw error
        }
    }
    func recoverReply(_ id: String) async {
        guard let operation = notificationReplies.first(where: { $0.id == id }),
            operation.deviceID == service.mainDeviceID,
            operation.state != .submitted && operation.state != .failed
        else { return }
        _ = await dispatchReply(operation, queryOnly: operation.state != .queued)
    }
    @discardableResult
    func performNotificationAction(
        id: String, actionID: String, text: String = "", target: String? = nil,
        requestID: String = UUID().uuidString.lowercased(), delivery: ReplyDelivery = .sendIfAuthorized,
        refreshAfter: Bool = true, managedButton: Bool = false, after previous: Task<Void, Never>? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let device = target ?? service.mainDeviceID
        if !managedButton, text.isEmpty, device == service.mainDeviceID, !notificationsAreStale,
            notificationCenter.phoneActionsUnlocked,
            notificationInventoryByID[id]?.additionalActions.contains(where: { $0.id == actionID }) == true
        {
            let acknowledged = await notificationCenter.performPhoneButton(
                id: id, actionID: actionID, requestID: requestID)
            if acknowledged, refreshAfter { await readAfterNotificationButton() }
            return acknowledged
        }
        guard let device, beginReplyWork(device) else { return false }
        defer { endReplyWork(device) }
        let generation = notificationGeneration
        let source = device == service.mainDeviceID ? notificationInventoryByID[id] : nil
        let fields = source?.fieldsV2
        let sourceEpoch = device == service.mainDeviceID ? notificationSourceEpoch : nil
        let key = beginNotificationOperation(
            id: id, requestID: requestID, device: device,
            action: "notificationAction", transportRequestID: delivery == .queueUntilUnlocked ? nil : requestID,
            revision: fields?.logicalRevision, resetLatestIssue: delivery != .queueUntilUnlocked)
        if !text.isEmpty {
            let storeGeneration = await replyStore.generation(device: device)
            guard !removedReplyDevices.contains(device) else { return false }
            let operation = NotificationReplyOperation(
                id: requestID, deviceID: device, notificationID: id, actionID: actionID,
                logicalRevision: fields?.logicalRevision, sourceEpoch: sourceEpoch, text: text,
                state: NotificationReplyPresentation.tooLong(text) ? .failed : .queued, createdAt: now(),
                packageName: source?.packageName, title: source?.title)
            do { try await replyStore.put(operation, generation: storeGeneration) } catch {
                finishNotificationOperation(
                    key, issue: .storage, receipt: .failed(error as? V2Error == .busy ? .remote(.busy) : .rejected))
                return false
            }
            guard generation == notificationGeneration, device == service.mainDeviceID,
                !removedReplyDevices.contains(device)
            else { return false }
            notificationReplies.append(operation)
            guard operation.state == .queued else {
                finishNotificationOperation(key, issue: .failed, receipt: .failed(.rejected))
                return false
            }
            if delivery == .queueUntilUnlocked {
                let unlocked = recheckNotificationActionAuthorization()
                finishNotificationOperation(key, issue: unlocked ? nil : .locked)
                if unlocked { recoverNotificationWorkAfterUnlock() }
                return false
            }
            if let previous {
                await previous.value
                guard generation == notificationGeneration, device == service.mainDeviceID,
                    notificationReplies.contains(where: { $0.id == requestID && $0.state == .queued })
                else { return false }
            }
            return await dispatchReply(operation)
        }
        guard !notificationsAreStale, authorizeNotificationAction(automatic: !refreshAfter),
            !pendingNotificationActions.contains(id)
        else {
            finishNotificationOperation(
                key, issue: notificationCenter.phoneActionsUnlocked ? .unavailable : .locked,
                receipt: .failed(.rejected))
            return false
        }
        pendingNotificationActions.insert(id)
        defer { releaseNotificationAction(id, generation: generation) }
        var parameters = ["id": id, "actionID": actionID, "text": "", "requestID": requestID]
        do {
            var resultState = ActionReceiptResult.unknown
            var acknowledged = false
            if let fields, let epoch = notificationSourceEpoch {
                parameters["logicalRevision"] = fields.logicalRevision
                parameters["sourceEpoch"] = epoch
                let result: V2NotificationActionReceipt = try await service.request(
                    "notificationAction", parameters: parameters,
                    feature: .notifications, target: device, requestID: requestID)
                try result.validate()
                guard result.requestID == requestID, result.notificationID == id,
                    result.logicalRevision == fields.logicalRevision
                else { throw V2Error.invalid }
                resultState =
                    result.state == .submitted ? .confirmed : result.state == .failed ? .failed(.rejected) : .unknown
                acknowledged = resultState == .confirmed
            } else {
                let result: ProductReceipt = try await service.request(
                    "notificationAction", parameters: parameters,
                    feature: .notifications, target: device, requestID: requestID)
                acknowledged = result.state == "requested"
            }
            guard generation == notificationGeneration, !managedButton || !Task.isCancelled else { return false }
            finishNotificationOperation(
                key, issue: resultState == .confirmed ? nil : resultState == .unknown ? .unknown : .failed,
                receipt: resultState)
            if acknowledged, refreshAfter { await readAfterNotificationButton() }
            return acknowledged
        } catch {
            guard generation == notificationGeneration, !managedButton || !Task.isCancelled else { return false }
            let result = Self.notificationMutationFailure(error)
            finishNotificationOperation(key, issue: result == .unknown ? .unknown : .failed, receipt: result)
            service.report(error)
            return false
        }
    }
    private func dispatchReply(_ original: NotificationReplyOperation, queryOnly: Bool = false) async -> Bool {
        guard beginReplyWork(original.deviceID) else { return false }
        defer { endReplyWork(original.deviceID) }
        let key = NotificationOperationKey(notificationID: original.notificationID, requestID: original.id)
        if notificationActionOperations[key] == nil {
            _ = beginNotificationOperation(
                id: original.notificationID, requestID: original.id, device: original.deviceID,
                action: "notificationAction", transportRequestID: original.transportRequestID,
                revision: original.logicalRevision)
        }
        guard authorizeNotificationAction(), original.deviceID == service.mainDeviceID,
            !pendingNotificationActions.contains(original.notificationID)
        else {
            finishNotificationOperation(
                key,
                issue: !notificationCenter.phoneActionsUnlocked
                    ? .locked : service.notificationUpdatesPaused ? .paused : .unavailable)
            return false
        }
        var operation = original
        if !queryOnly, operation.logicalRevision == nil,
            let current = notificationInventoryByID[operation.notificationID],
            current.replyAction?.id == operation.actionID, let revision = current.fieldsV2?.logicalRevision
        {
            operation.logicalRevision = revision
            operation.sourceEpoch = notificationSourceEpoch
            notificationActionOperations[key]?.logicalRevision = revision
        }
        if queryOnly && operation.logicalRevision == nil {
            finishNotificationOperation(key, issue: .updatePhone, receipt: .unavailable)
            return false
        }
        let generation = notificationGeneration
        let storeGeneration = await replyStore.generation(device: operation.deviceID)
        guard generation == notificationGeneration, operation.deviceID == service.mainDeviceID,
            !removedReplyDevices.contains(operation.deviceID),
            !pendingNotificationActions.contains(operation.notificationID)
        else { return false }
        pendingNotificationActions.insert(operation.notificationID)
        defer { releaseNotificationAction(operation.notificationID, generation: generation) }
        do {
            if !queryOnly {
                operation.state = .submitting
                operation.transportRequestID = operation.id
                try await replyStore.put(operation, generation: storeGeneration)
                notificationActionOperations[key]?.transportRequestID = operation.transportRequestID
                showReply(operation)
            }
        } catch {
            finishNotificationOperation(key, issue: .storage)
            return false
        }
        guard !removedReplyDevices.contains(operation.deviceID) else {
            if !queryOnly { await replyStore.finishSubmission(operation.id) }
            return false
        }
        var parameters = [
            "id": operation.notificationID, "actionID": operation.actionID, "text": operation.text,
            "requestID": operation.id, "queryOnly": queryOnly ? "true" : "false",
        ]
        var receiptResult = ActionReceiptResult.unknown
        do {
            if let revision = operation.logicalRevision, let epoch = operation.sourceEpoch {
                parameters["logicalRevision"] = revision
                parameters["sourceEpoch"] = epoch
                let result: V2NotificationActionReceipt = try await service.request(
                    "notificationAction", parameters: parameters,
                    feature: .notifications, target: operation.deviceID,
                    requestID: queryOnly ? UUID().uuidString.lowercased() : operation.transportRequestID!)
                try result.validate()
                guard result.requestID == operation.id, result.notificationID == operation.notificationID,
                    result.logicalRevision == revision
                else { throw V2Error.invalid }
                operation.state = result.state == .submitted ? .submitted : result.state == .failed ? .failed : .unknown
                receiptResult =
                    operation.state == .submitted
                    ? .confirmed : operation.state == .failed ? .failed(.rejected) : .unknown
            } else {
                let _: ProductReceipt = try await service.request(
                    "notificationAction", parameters: parameters,
                    feature: .notifications, target: operation.deviceID, requestID: operation.transportRequestID!)
                operation.state = .unknown
            }
        } catch {
            receiptResult = Self.notificationMutationFailure(error)
            if !queryOnly, error is ProductRequestNotSubmitted {
                operation.state = .queued
                operation.transportRequestID = nil
                notificationActionOperations[key]?.transportRequestID = nil
            } else if case .failed = receiptResult {
                operation.state = .failed
            } else {
                operation.state = .unknown
            }
            service.report(error)
        }
        if !queryOnly { await replyStore.finishSubmission(operation.id) }
        if operation.state == .submitted {
            rememberSentReply(operation, queryOnly: queryOnly)
            operation.text = ""
        }
        guard !removedReplyDevices.contains(operation.deviceID) else { return false }
        showReply(operation)
        do { try await replyStore.put(operation, generation: storeGeneration) } catch {
            finishNotificationOperation(key, issue: .storage)
            return false
        }
        guard generation == notificationGeneration else { return false }
        do {
            let values = try await replyStore.all(device: operation.deviceID)
            guard generation == notificationGeneration, operation.deviceID == service.mainDeviceID,
                !removedReplyDevices.contains(operation.deviceID)
            else { return false }
            notificationReplies = values
        } catch {
            finishNotificationOperation(key, issue: .storage)
            return false
        }
        guard generation == notificationGeneration, operation.deviceID == service.mainDeviceID else { return false }
        finishNotificationOperation(
            key,
            issue: operation.state == .submitted
                ? nil : operation.state == .queued ? .unavailable : operation.state == .failed ? .failed : .unknown,
            receipt: receiptResult)
        if operation.state == .submitted { removeReplyNotice(operation.notificationID) }
        return operation.state == .submitted
    }
    @discardableResult
    func checkNotificationActionReceipt(notificationID: String, requestID: String) async -> ActionReceiptResult {
        let key = NotificationOperationKey(notificationID: notificationID, requestID: requestID)
        guard let operation = notificationActionOperations[key], let device = operation.deviceID,
            service.mainDeviceID == device, beginReplyWork(device)
        else { return .unknown }
        defer { endReplyWork(device) }
        if operation.buttonState == .expired || operation.buttonState == .deleted { return .unavailable }
        if operation.receiptResult == .confirmed { return .confirmed }
        guard let transportID = operation.transportRequestID else {
            finishNotificationOperation(key, issue: .updatePhone, receipt: .unavailable)
            return .unavailable
        }
        checkingNotificationOperations[key, default: 0] += 1
        defer {
            checkingNotificationOperations[key, default: 1] -= 1
            if checkingNotificationOperations[key] == 0 { checkingNotificationOperations.removeValue(forKey: key) }
            pruneNotificationActionOperations()
        }
        let generation = notificationGeneration
        let storeGeneration = await replyStore.generation(device: device)
        guard generation == notificationGeneration, service.mainDeviceID == device,
            !removedReplyDevices.contains(device)
        else { return .unknown }
        let lookup = await service.lookupActionReceipt(
            requestID: transportID, action: operation.action, device: device, feature: .notifications)
        guard generation == notificationGeneration, service.mainDeviceID == device,
            !removedReplyDevices.contains(device)
        else { return .unknown }
        var result = lookup.result
        if operation.action == "notificationAction",
            let receipt = try? lookup.receipt?.decodeReply(V2NotificationActionReceipt.self),
            receipt.requestID == requestID, receipt.notificationID == notificationID,
            receipt.logicalRevision == operation.logicalRevision
        {
            result = receipt.state == .submitted ? .confirmed : receipt.state == .failed ? .failed(.rejected) : .unknown
        } else if operation.action == "notificationClearAll", let expected = operation.clearSelectionIDs,
            let receipt = try? lookup.receipt?.decodeReply(V2ClearAllResult.self), receipt.requestID == requestID
        {
            if receipt.matches(requestID, expected),
                let item = receipt.results.first(where: { $0.id == notificationID })
            {
                result = item.outcome == .dismissed || item.outcome == .already_absent ? .confirmed : .failed(.rejected)
                notificationClearResults.removeAll { $0.id == notificationID }
                notificationClearResults.append(.init(id: notificationID, outcome: item.outcome))
                showClearResult()
            }
        } else if operation.action == "notification", lookup.receipt?.reply?.ok == true {
            await refreshNotifications(changed: true)
            guard generation == notificationGeneration else { return .unknown }
            if notificationInventoryComplete && !notificationInventory.contains(where: { $0.id == notificationID }) {
                result = .confirmed
            }
        }
        if var reply = notificationReplies.first(where: { $0.id == requestID }) {
            if result == .confirmed {
                reply.state = .submitted
                rememberSentReply(reply, queryOnly: true)
                reply.text = ""
            } else if case .failed = result {
                reply.state = .failed
            }
            do {
                try await replyStore.put(reply, generation: storeGeneration)
                let values = try await replyStore.all(device: device)
                guard generation == notificationGeneration, service.mainDeviceID == device,
                    !removedReplyDevices.contains(device)
                else { return .unknown }
                notificationReplies = values
                if result == .confirmed { removeReplyNotice(notificationID) }
            } catch {
                finishNotificationOperation(key, issue: .storage)
                return .unknown
            }
        }
        if operation.buttonState != nil {
            await notificationCenter.completeButtonReceipt(
                notificationID: notificationID, requestID: requestID, result: result)
            return notificationActionOperations[key]?.receiptResult ?? .unknown
        }
        finishNotificationOperation(
            key,
            issue: result == .confirmed
                ? nil : result == .unknown ? .unknown : result == .unavailable ? .updatePhone : .failed,
            receipt: result)
        return result
    }

    var canEditAutoDismissRules: Bool { service.sessionRole == .owner }
    func addAutoDismissRule(_ rule: NotificationAutoDismissRule) {
        guard canEditAutoDismissRules, rule.isValid, autoDismissRules.count < 100,
            !autoDismissRules.contains(where: { $0.id == rule.id })
        else { return }
        autoDismissRules.append(rule)
        saveAutoDismissRules()
    }
    func updateAutoDismissRule(_ rule: NotificationAutoDismissRule) {
        guard canEditAutoDismissRules, rule.isValid,
            let index = autoDismissRules.firstIndex(where: { $0.id == rule.id })
        else { return }
        autoDismissRules[index] = rule
        saveAutoDismissRules()
    }
    func removeAutoDismissRule(_ id: UUID) {
        guard canEditAutoDismissRules else { return }
        autoDismissRules.removeAll { $0.id == id }
        saveAutoDismissRules()
    }
    private func autoDismissMatches(_ rule: NotificationAutoDismissRule, _ item: AndroidNotificationSnapshot) -> Bool {
        let preview =
            customization(for: item).hideContent
            ? NotificationPreviewPolicy.hideContent : previewPolicy(for: item.packageName)
        return NotificationAutoDismissPolicy.matches(rule, item, preview: preview)
    }
    private var autoDismissRows: [AndroidNotificationSnapshot] {
        AndroidNotificationSnapshot.withoutRedundantSummaries(notificationInventory).filter {
            deliveryPolicy.allows(packageName: $0.packageName)
        }
    }
    func autoDismissMatches(_ rule: NotificationAutoDismissRule) -> Int {
        var rule = rule
        rule.isEnabled = true
        return autoDismissRows.filter { autoDismissMatches(rule, $0) }.count
    }
    func refreshAutoDismissDay() {
        let day = Calendar.current.startOfDay(for: now())
        if day != autoDismissDay {
            autoDismissDay = day
            autoDismissedToday = 0
        }
    }
    private func saveAutoDismissRules() {
        autoDismissStore.save(autoDismissRules)
        ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_040, count: Int64(autoDismissRules.count))
        autoDismissInventoryRevision &+= 1
        scheduleAutoDismiss()
    }
    private func resetAutoDismiss() {
        autoDismissEpoch = UUID()
        autoDismissTask?.cancel()
        autoDismissTask = nil
        autoDismissAttempts = [:]
        autoDismissHandled = []
    }
    private func recoverNotificationWorkAfterUnlock() {
        let hasQueuedContext = notificationReplies.contains {
            $0.state == .queued && $0.logicalRevision != nil && $0.sourceEpoch != nil
        }
        guard hasQueuedContext || !pendingAutomaticReads.isEmpty, let device = service.mainDeviceID else { return }
        guard unlockRecovery == nil else {
            unlockRecoveryAgain = true
            return
        }
        let generation = notificationGeneration
        unlockRecovery = Task { [weak self] in
            guard let self else { return }
            defer {
                unlockRecovery = nil
                unlockRecoveryAgain = false
            }
            repeat {
                unlockRecoveryAgain = false
                await refreshNotifications(changed: true)
                guard generation == notificationGeneration, device == service.mainDeviceID, notificationActionsAllowed
                else { return }
                await performAutomaticReads(notificationInventory, newIDs: [])
            } while unlockRecoveryAgain
        }
    }
    private func releaseNotificationAction(_ id: String, generation: UUID) {
        guard generation == notificationGeneration else { return }
        pendingNotificationActions.remove(id)
        pruneNotificationActionOperations()
        if pendingAutomaticReads[id] != nil {
            Task { [weak self] in
                guard let self, generation == notificationGeneration else { return }
                await performAutomaticReads(notificationInventory, newIDs: [])
            }
        }
    }
    private func performAutomaticReads(_ values: [AndroidNotificationSnapshot], newIDs: Set<String>) async {
        guard service.status?.appVersionCode ?? 0 >= 158, let target = service.mainDeviceID else { return }
        func key(_ item: AndroidNotificationSnapshot, _ action: AndroidNotificationAction) -> String {
            target + "/" + (notificationSourceEpoch ?? "unknown") + "/" + item.id + "/"
                + (item.fieldsV2?.logicalRevision ?? String(item.postedAtEpochMilliseconds)) + "/" + action.id
        }
        let eligible = values.filter { automaticReadPackages.contains($0.packageName) && $0.readAction != nil }
        let current = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, key($0, $0.readAction!)) })
        pendingAutomaticReads = pendingAutomaticReads.filter { current[$0.key] == $0.value }
        if notificationInventoryComplete { automaticReadAttempts.formIntersection(current.values) }
        for item in eligible where newIDs.contains(item.id) {
            pendingAutomaticReads[item.id] = current[item.id]
        }
        guard notificationActionsAllowed, notificationPolicyReadyRevision == notificationActionInventoryRevision else {
            return
        }
        for item in eligible {
            guard let action = item.readAction, let pending = pendingAutomaticReads[item.id],
                pending == key(item, action),
                automaticReadPackages.contains(item.packageName), !pendingNotificationActions.contains(item.id)
            else { continue }
            pendingAutomaticReads[item.id] = nil
            guard automaticReadAttempts.insert(pending).inserted else { continue }
            _ = await performNotificationAction(
                id: item.id, actionID: action.id, target: target,
                requestID: UUID().uuidString.lowercased(), refreshAfter: false)
        }
    }
    private func autoDismissKey(_ item: AndroidNotificationSnapshot) -> String { item.id + "\u{0}" + item.seenRevision }
    private func autoDismissCandidates() -> [AndroidNotificationSnapshot] {
        guard !notificationsAreStale else { return [] }
        return autoDismissRows.filter { item in
            let key = autoDismissKey(item)
            return !autoDismissHandled.contains(key) && (autoDismissAttempts[key] ?? 0) < 3
                && autoDismissRules.contains { autoDismissMatches($0, item) }
        }
    }
    private func scheduleAutoDismiss(excluding cleared: Set<String> = []) {
        refreshAutoDismissDay()
        guard service.sessionRole == .owner, !autoDismissRules.isEmpty, let target = service.status?.deviceID else {
            return
        }
        guard notificationActionsAllowed, notificationPolicyReadyRevision == notificationActionInventoryRevision,
            authorizeNotificationAction(automatic: true)
        else {
            if !autoDismissCandidates().isEmpty { ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_043) }
            return
        }
        guard !isClearingNotifications, autoDismissTask == nil else { return }
        let candidates = autoDismissCandidates().filter { !cleared.contains(autoDismissKey($0)) }
        guard !candidates.isEmpty else { return }
        let initialRevision = autoDismissInventoryRevision
        let epoch = autoDismissEpoch
        autoDismissTask = Task { [weak self] in
            guard let self else { return }
            defer { if epoch == autoDismissEpoch { autoDismissTask = nil } }
            repeat {
                let revision = autoDismissInventoryRevision
                for item in revision == initialRevision ? candidates : autoDismissCandidates() {
                    guard !Task.isCancelled, epoch == autoDismissEpoch, service.status?.deviceID == target,
                        notificationActionsAllowed, authorizeNotificationAction(automatic: true)
                    else { return }
                    guard !pendingNotificationActions.contains(item.id), !isClearingNotifications,
                        let current = notificationInventoryByID[item.id],
                        deliveryPolicy.allows(packageName: current.packageName),
                        autoDismissRules.contains(where: { autoDismissMatches($0, current) })
                    else { continue }
                    guard current.seenRevision == item.seenRevision else { continue }
                    let itemKey = autoDismissKey(item)
                    autoDismissAttempts[itemKey, default: 0] += 1
                    let accepted = await dismiss(
                        item.id, target: target, refreshAfter: false,
                        expectedRevision: NotificationReconciliation.fingerprint(item))
                    guard !Task.isCancelled, epoch == autoDismissEpoch, service.status?.deviceID == target else {
                        return
                    }
                    if accepted, autoDismissHandled.insert(itemKey).inserted {
                        refreshAutoDismissDay()
                        autoDismissedToday += 1
                        autoDismissStore.saveCount(autoDismissedToday, on: autoDismissDay)
                        ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_041)
                    } else if !accepted, autoDismissAttempts[itemKey] == 3 {
                        ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_042)
                    }
                }
                if revision == autoDismissInventoryRevision { break }
            } while !Task.isCancelled
        }
    }

    private func applyNotificationInventory(_ values: [AndroidNotificationSnapshot], previewChanged: Bool = false) {
        let inventoryChanged = notificationInventory != values
        notificationInventory = values
        if inventoryChanged {
            notificationInventoryByID = Dictionary(
                values.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        if !sentReplies.isEmpty {
            sentReplies = sentReplies.filter { id, reply in
                reply.device == service.mainDeviceID && notificationInventoryByID[id]?.seenRevision == reply.seen
            }
        }
        let sourceRows = AndroidNotificationSnapshot.withoutRedundantSummaries(values).filter {
            deliveryPolicy.allows(packageName: $0.packageName)
        }
        let visible = sourceRows.map { value in
            let customization = customization(for: value)
            return withSentReply(value).preview(
                deliveryStore.previewPolicy(value.packageName), customization: customization)
        }
        if previewChanged || notifications != visible || inventoryChanged {
            if notifications != visible {
                visibleNoticePositions = nil
                notifications = visible
                replyDraftRestore.keepSources(visible)
                replyDrafts.keepSources(sourceRows, deviceID: service.mainDeviceID)
            }
            notificationRevision &+= 1
        }
        cachedUnseenNotificationCount = notificationViewingState.unseenCount(sourceRows)
        dismissibleNotificationCount = visible.reduce(0) {
            $0 + (NotificationListSnapshot.isRetainedStatus($1) ? 0 : 1)
        }
        retainedNotificationCount = visible.count - dismissibleNotificationCount
        let device = service.mainDeviceID
        if let device {
            for value in values where value.sourceIsCurrentProfile == true {
                if let profile = value.sourceProfileID {
                    notificationCustomizations.observeCurrentProfile(deviceID: device, profileID: profile)
                }
            }
        }
        var sources = Dictionary(
            grouping: AndroidNotificationSnapshot.withoutRedundantSummaries(values),
            by: {
                NotificationCustomizationKey(
                    deviceID: device ?? "", profileID: $0.sourceProfileID, packageName: $0.packageName)
            }
        ).compactMap { key, grouped in
            grouped.first.map {
                NotificationSource(
                    packageName: key.packageName, appName: $0.appName, activeCount: grouped.count,
                    deviceID: device, sourceProfileID: key.profileID, sourceIsCurrentProfile: $0.sourceIsCurrentProfile,
                    sourceProfileKind: $0.sourceProfileKind, appPart: $0.appPart,
                    mail: grouped.contains { $0.category == "email" })
            }
        }
        if let device {
            for key in notificationCustomizations.entries.keys
            where key.deviceID == device && !sources.contains(where: { $0.customizationKey == key }) {
                sources.append(
                    .init(
                        packageName: key.packageName,
                        appName: notificationCustomizations.sourceNames[key] ?? key.packageName,
                        activeCount: 0, deviceID: device, sourceProfileID: key.profileID,
                        sourceIsCurrentProfile: notificationCustomizations.isCurrentProfile(key)))
            }
        }
        notificationSources = sources.sorted { $0.appName.localizedStandardCompare($1.appName) == .orderedAscending }
    }
}
