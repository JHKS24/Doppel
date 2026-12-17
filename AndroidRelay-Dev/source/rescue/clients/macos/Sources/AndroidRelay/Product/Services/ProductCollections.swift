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
    var onDoppNotifications: ((String?, [AndroidNotificationSnapshot]) -> Void)?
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
    private var prefetchedApplicationRevisions: [String: String] = [:]
    @ProductPublished private(set) var archivedNotificationRows: [ArchivedPhoneNotification] = []
    func applyRetainedNotifications(_ rows: [ArchivedPhoneNotification]) {
        let own = rows.filter { $0.deviceID == service.mainDeviceID }
        guard own != archivedNotificationRows else { return }
        archivedNotificationRows = own
    }
    func deliverRetainedNotification(_ row: ArchivedPhoneNotification, previousHash: String?, first: Bool) async
        -> NotificationArchiveDeliveryState
    {
        guard let source = try? row.snapshot(), deliveryPolicy.allows(packageName: source.packageName),
            row.deviceID == service.mainDeviceID, service.allows(.notifications)
        else { return .permissionUnavailable }
        return await notificationCenter.postRetained(row, previousHash: previousHash, first: first)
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
    private var iconData: [String: Data] = [:]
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
                    && keys.contains { (self.applicationIconRevisions[$0.package] ?? "1") == $0.revision }
            }) {
                await iconBatch(keys.map(\.package), target: first.device)
            }
        }
    }
    private var iconDiskLoading: [String: Task<Void, Never>] = [:]
    private var iconRecency = NotificationIconRecency()
    private var applicationIconRevisions: [String: String] = [:]
    @ProductPublished private(set) var iconGeneration = UUID()
    private var notificationBaselineEstablished = false
    private var lastNotificationRevisions: [String: String] = [:]
    private var notificationInventory: [AndroidNotificationSnapshot] = []
    private var visibleNoticePositions: [String: Int]?
    private var notificationInventoryByID: [String: AndroidNotificationSnapshot] = [:]
    private var notificationOrder = NotificationSnapshotOrder()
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
    private var requestedNotificationRemovalCount = 0
    private var confirmedNotificationRemovalCount = 0
    private var notificationFeedbackTask: Task<Void, Never>?
    private let deliveryStore: NotificationDeliveryStore
    private let destinationStore: NotificationDestinationStore
    private var notificationViewingState: NotificationViewingState
    private var notificationHealthChanges: AnyCancellable?
    @ProductPublished private(set) var macNotificationHealth: RelayUserNotifications.AuthorizationState = .unknown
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
                    + (self.applicationIconRevisions[value.packageName] ?? "1") + "/"
                    + String(describing: value.sourceIsCurrentProfile)
            })
        customizationChanges = self.notificationCustomizations.$revision.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.pruneCustomNotificationIcons()
            self.notificationCenter.customizationsChanged()
            self.applyNotificationInventory(self.notificationInventory)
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
            guard let self, let target = service.status?.deviceID, let revision else { return }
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
        notificationCenter.setNotificationActionHandler { [weak self] id, actionID, text in
            guard let self, let target = service.mainDeviceID else { return }
            _ = await self.performNotificationAction(id: id, actionID: actionID, text: text, target: target)
        }
        notificationCenter.setNotificationButtonStateHandler { [weak self] records, confirmedRequest in
            self?.applyNotificationButtonStates(records, confirmedRequest: confirmedRequest)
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
        notificationCenter.setQueuedReplyHandler { [weak self] id, actionID, text in
            guard let self, let target = service.mainDeviceID else { return }
            _ = await self.performNotificationAction(
                id: id, actionID: actionID, text: text,
                target: target, delivery: .queueUntilUnlocked)
        }
    }
    private func applyNotificationButtonStates(
        _ records: [NotificationButtonResponses.Record], confirmedRequest: String?
    ) {
        guard records != notificationButtonResponses || confirmedRequest != nil else { return }
        let previous = Dictionary(uniqueKeysWithValues: notificationButtonResponses.map { ($0.button.key, $0) })
        if notificationButtonResponses != records { notificationButtonResponses = records }
        var operations = notificationActionOperations
        for record in records where previous[record.button.key] != record || confirmedRequest == record.button.requestID
        {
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
                if confirmedRequest == record.button.requestID {
                    operation.issue = nil
                    operation.receiptResult = .confirmed
                }
                operation.terminalAt = record.updatedAt
            case .pending, .sent: break
            }
            operations[key] = operation
        }
        notificationActionOperations = prunedNotificationActionOperations(operations)
    }
    func markNotificationsViewed(at date: Date? = nil) {
        guard service.isConnected, !notificationsAreStale, notificationViewingState.deviceID == service.mainDeviceID
        else { return }
        let newest =
            notificationSnapshot().chronological.first(where: { !NotificationListSnapshot.isRetainedStatus($0) }).map {
                Date(timeIntervalSince1970: Double($0.postedAtEpochMilliseconds) / 1_000)
            } ?? .distantPast
        let cutoff = max(date ?? now(), newest)
        let displayedIDs = Set(notifications.map(\.id))
        let sourceRows = notificationInventory.filter { displayedIDs.contains($0.id) }
        notificationViewingState.markViewed(sourceRows, at: cutoff)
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
                && ($0.value.logicalRevision != nil
                    ? $0.value.logicalRevision == item.fieldsV2?.logicalRevision : $0.value.sourceRevision == revision)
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
            let shown = source.preview(custom.hideContent ? .hideContent : previewPolicy(for: source.packageName))
                .applying(custom)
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
    private func authorizeNotificationAction() -> Bool {
        let unlocked = recheckNotificationActionAuthorization()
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
    private func notificationMutationFailure(_ error: Error) -> ActionReceiptResult {
        guard case ProductError.remote(let code) = error,
            [
                "permission", "disabled", "paused", "notifications_paused_cellular", "stale_action", "expired", "busy",
                "size", "invalid",
            ].contains(code)
        else { return .unknown }
        return .failed(V2ErrorCode(rawValue: code).map(ActionReceiptResult.Failure.remote) ?? .rejected)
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
        prefetchedApplicationRevisions = [:]
        clearMedia()
        visibleNoticePositions = nil
        notifications = []
        notificationRevision &+= 1
        _ = notificationSnapshot()
        cachedUnseenNotificationCount = 0
        dismissibleNotificationCount = 0
        retainedNotificationCount = 0
        notificationViewingState.selectDevice(service.mainDeviceID)
        onDoppNotifications?(service.mainDeviceID, [])
        notificationsLastViewed = notificationViewingState.lastViewed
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
        icons = [:]
        if customIconDevice != service.mainDeviceID { invalidateCustomNotificationIcons(device: service.mainDeviceID) }
        iconGeneration = UUID()
        notificationIconsTask?.cancel()
        notificationIconsTask = nil
        iconBatcher.reset()
        iconLoading.values.forEach { $0.cancel() }
        iconLoading = [:]
        iconDiskLoading.values.forEach { $0.cancel() }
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
        requestedNotificationRemovalCount = 0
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
            .map { $0.map { "\($0.deviceID)/\($0.revision)" } }
            .removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in await self?.refreshAutomatically() } }
    }
    func refreshAutomatically() async {
        guard service.allows(.notifications) else { return }
        if let status = service.status {
            let key = "\(status.deviceID)/\(status.mediaRevision ?? 0)/\(status.notificationsReady)"
            if key != mediaOwner.lastMediaRefreshKey || mediaIsStale || mediaReadFailure != nil {
                await refreshMedia()
            }
        }
        await refreshNotificationsAfterStatusChange(service.status)
        await notificationCenter.refreshAuthorization()
    }
    enum ApplicationRefreshResult: Equatable { case updated, reused, failed, unavailable }
    func apps(force: Bool = false, loadIcons: Bool = true) async {
        _ = await refreshApplications(force: force, loadIcons: loadIcons)
    }
    @discardableResult func refreshApplications(force: Bool = false, loadIcons: Bool = true) async
        -> ApplicationRefreshResult
    {
        if !force, !loadIcons, appliedApplicationContext == "\(service.mainDeviceID ?? "")/\(iconGeneration)" {
            return .reused
        }
        while refreshingApplications {
            await withCheckedContinuation { applicationRefreshWaiters.append($0) }
        }
        let requestedContext = "\(service.mainDeviceID ?? "")/\(iconGeneration)"
        if !force && appliedApplicationContext == requestedContext {
            if !loadIcons || prefetchedApplicationRevisions == applicationIconRevisions { return .reused }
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
                    await loadIcon(application.packageName)
                    guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else {
                        return .unavailable
                    }
                    if icons[application.packageName] != nil {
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
            guard token == iconGeneration, service.status?.deviceID == target else { return .unavailable }
            applications = next.applications.uniqueIdentities()
            appliedApplicationContext = requestedContext
            let revisions = Dictionary(
                uniqueKeysWithValues: applications.map { ($0.packageName, $0.iconRevision ?? "1") })
            let forcedLegacy =
                force ? Set(applications.filter { $0.iconRevision?.isEmpty != false }.map(\.packageName)) : []
            for package in icons.keys
            where forcedLegacy.contains(package) || revisions[package] != applicationIconRevisions[package] {
                icons.removeValue(forKey: package)
                iconData.removeValue(forKey: package)
            }
            applicationIconRevisions = revisions
            prefetchedApplicationRevisions = prefetchedApplicationRevisions.filter {
                revisions[$0.key] == $0.value && !forcedLegacy.contains($0.key)
            }
            guard loadIcons else { return .updated }
            var missing: [AndroidApplication] = []
            for application in applications
            where prefetchedApplicationRevisions[application.packageName] != revisions[application.packageName] {
                if !forcedLegacy.contains(application.packageName) { await loadIcon(application.packageName) }
                guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else {
                    return .unavailable
                }
                if icons[application.packageName] == nil {
                    missing.append(application)
                } else {
                    prefetchedApplicationRevisions[application.packageName] = revisions[application.packageName]
                }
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
    private func iconBatch(_ ids: [String], target: String) async -> [ProductPreviewEntry] {
        guard !ids.isEmpty, let encoded = try? JSONEncoder().encode(ids),
            let value = String(data: encoded, encoding: .utf8)
        else { return [] }
        do {
            let result: ProductPreviewBatch = try await AutomaticReadExecution.$prefetch.withValue(true) {
                try await service.request("icons", parameters: ["ids": value], target: target)
            }
            return result.entries
        } catch { return [] }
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

    func loadIcon(_ package: String) async {
        if icons[package] != nil {
            _ = iconRecency.touch(package)
            return
        }
        if let pending = iconDiskLoading[package] {
            await pending.value
            return
        }
        guard let target = service.status?.deviceID else { return }
        let token = iconGeneration
        let revision = applicationIconRevisions[package] ?? "1"
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if token == iconGeneration { iconDiskLoading.removeValue(forKey: package) } }
            guard let data = await iconStorage.read(device: target, package: package, revision: revision),
                data.count <= NotificationCollectionLimits.iconBytes,
                !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target,
                let image = await NotificationImageDecoder.decode(data),
                !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target,
                (applicationIconRevisions[package] ?? "1") == revision
            else { return }
            cacheIcon(image, data: data, package: package)
        }
        iconDiskLoading[package] = task
        await task.value
    }
    private func cacheIcon(_ image: NSImage, data: Data, package: String) {
        if let evicted = iconRecency.touch(package) {
            icons.removeValue(forKey: evicted)
            iconData.removeValue(forKey: evicted)
        }
        icons[package] = image
        iconData[package] = data
    }
    func notificationIcon(_ package: String, force: Bool = false) async -> Data? {
        if let cached = iconData[package] {
            _ = iconRecency.touch(package)
            return cached
        }
        if !force { await loadIcon(package) }
        if let cached = iconData[package] { return cached }
        let token = iconGeneration
        guard let target = service.status?.deviceID else { return nil }
        let revision = applicationIconRevisions[package] ?? "1"
        let task: Task<Data?, Never>
        let key = NotificationIconBatcher.Key(device: target, generation: token, package: package, revision: revision)
        if let pending = iconLoading[key] {
            task = pending
        } else {
            task = Task { [weak self] in
                guard let self else { return nil }
                defer { if token == iconGeneration { iconLoading.removeValue(forKey: key) } }
                guard let data = await iconBatcher.data(for: key),
                    data.count <= NotificationCollectionLimits.iconBytes,
                    !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target,
                    let image = await NotificationImageDecoder.decode(data),
                    !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target,
                    (applicationIconRevisions[package] ?? "1") == revision
                else { return nil }
                cacheIcon(image, data: data, package: package)
                await iconStorage.write(data, device: target, package: package, revision: revision)
                return data
            }
            iconLoading[key] = task
        }
        let data = await task.value
        guard !Task.isCancelled, token == iconGeneration, service.status?.deviceID == target else { return nil }
        return data
    }
    func customization(for value: AndroidNotificationSnapshot) -> NotificationCustomization {
        guard let device = service.mainDeviceID else { return .init() }
        return notificationCustomizations.customization(
            for: value.customizationKey(device: device), isCurrentProfile: value.sourceIsCurrentProfile)
    }
    func notificationImage(_ value: AndroidNotificationSnapshot) -> NSImage? {
        if let device = service.mainDeviceID {
            let key = value.customizationKey(device: device)
            if notificationCustomizations.customization(for: key, isCurrentProfile: value.sourceIsCurrentProfile)
                .iconDigest != nil
            {
                return sourceIcons[key]
            }
        }
        return value.permitsPackageIconFallback ? icons[value.packageName] : nil
    }
    func notificationIcon(for value: AndroidNotificationSnapshot) async -> Data? {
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
                guard customIconLoads.count < 4 else { return nil }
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
        guard value.permitsPackageIconFallback else { return nil }
        return await notificationIcon(value.packageName)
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
            (package, Task { await self.notificationIcon(package, force: force) })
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
                let missing = Set(notifications.filter(\.permitsPackageIconFallback).map(\.packageName)).subtracting(
                    attempted
                ).filter { icons[$0] == nil }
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
        lastLocalNotificationRevision = status.notificationRevision ?? status.revision
        await AutomaticReadExecution.$prefetch.withValue(true) { await refreshNotifications(changed: true) }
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
            var usePages = paged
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
                usePages = retryStaleCursor || notificationFollowupPaged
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
        guard service.allows(.notifications), notificationOrder.accepts(response) else { return false }
        invalidateNotificationActionInventory()
        let revision = notificationActionInventoryRevision
        let generation = notificationGeneration
        let target = service.mainDeviceID
        notificationCapturedComplete = capturedComplete
        let sameListener = notificationSourceEpoch == response.observation?.sourceEpoch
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
        if notificationInventoryComplete, !requestedNotificationRemovalIDs.isEmpty {
            requestedNotificationRemovalIDs.formIntersection(currentIDs)
            if requestedNotificationRemovalIDs.isEmpty {
                confirmedNotificationRemovalCount = requestedNotificationRemovalCount
                requestedNotificationRemovalCount = 0
                notificationMessage = L10n.render("알림 지움")
                expireNotificationFeedback()
            }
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
            scheduleNotificationIcons()
            await onNotificationPolicyEvidenceChanged?()
        }
        guard revision == notificationActionInventoryRevision, generation == notificationGeneration,
            target == service.mainDeviceID, service.allows(.notifications), !service.notificationUpdatesPaused,
            !Task.isCancelled
        else { return false }
        let currentFresh = fresh && !notificationsAreStale
        notificationsAreStale = !inventoryCurrent
        notificationInventoryComplete = inventoryCurrent && response.isComplete
        notificationPolicyReadyRevision = currentFresh ? revision : nil
        notificationCenter.completeButtonPolicy(
            revision: buttonRevision, fresh: currentFresh, ready: notificationActionAuthority())
        if currentFresh { scheduleAutoDismiss() }
        await notificationCenter.synchronizeAndroid(
            next.filter { deliveryPolicy.allows(packageName: $0.packageName) },
            newIDs: newIDs, allowAlerts: currentFresh, actionAuthority: notificationActionAuthority(),
            buttonInventoryRevision: buttonRevision)
        guard revision == notificationActionInventoryRevision, generation == notificationGeneration,
            target == service.mainDeviceID
        else { return false }
        if currentFresh {
            notificationBaselineEstablished = true
            lastNotificationRevisions = currentRevisions
        }
        if currentFresh, let onDoppNotifications {
            let incoming =
                sameListener && !newIDs.isEmpty
                ? notifications.filter { newIDs.contains($0.id) && permitsNotificationDetail($0.id) } : []
            onDoppNotifications(target, incoming)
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
        applyNotificationInventory(notificationInventory)
        Task {
            await notificationCenter.synchronizeAndroid(
                notificationInventory.filter { deliveryPolicy.allows(packageName: $0.packageName) },
                newIDs: [], actionAuthority: notificationActionAuthority(), presentationOnly: true)
        }
    }
    func setPreviewPolicy(_ policy: NotificationPreviewPolicy, for package: String) {
        deliveryStore.setPreviewPolicy(policy, package: package)
        if policy != .showContent { notificationCenter.removeRetainedNotifications(package: package) }
        applyNotificationInventory(notificationInventory)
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
        guard AndroidPackageName.isValid(packageName) else { return }
        if enabled { automaticReadPackages.insert(packageName) } else { automaticReadPackages.remove(packageName) }
    }
    var notificationStatusMessage: String? {
        guard let message = notificationMessage else { return nil }
        if AppLanguage.allCases.contains(where: { message == L10n.render("알림 지움", language: $0) }) {
            return L10n.render("\(confirmedNotificationRemovalCount)개 지움")
        }
        if AppLanguage.allCases.contains(where: { message == L10n.render("지우기 요청됨", language: $0) }) {
            return L10n.render("폰에서 알림을 지우는 중")
        }
        return message
    }

    private func recordRequestedNotificationRemoval(_ key: NotificationOperationKey) {
        notificationActionOperations[key]?.removalRequested = true
        let ids: Set<String> = [key.notificationID]
        notificationFeedbackTask?.cancel()
        notificationFeedbackTask = nil
        requestedNotificationRemovalCount += ids.subtracting(requestedNotificationRemovalIDs).count
        requestedNotificationRemovalIDs.formUnion(ids)
        notificationMessage = L10n.render("지우기 요청됨")
    }

    private func showClearResult() {
        guard let summary = NotificationClearSummary.text(notificationClearResults) else { return }
        notificationMessage = summary
        expireNotificationFeedback()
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
        let shown = notifications.filter {
            $0.packageName == packageName && requestedIDs?.contains($0.id) != false
                && !NotificationListSnapshot.isRetainedStatus($0)
        }
        await clearDisplayedNotifications(shown, target: service.status?.deviceID)
    }

    @discardableResult func dismiss(
        _ id: String, target: String? = nil,
        requestID: String = UUID().uuidString.lowercased(), refreshAfter: Bool = true,
        expectedRevision: String? = nil
    ) async -> Bool {
        let device = target ?? service.mainDeviceID
        let key = beginNotificationOperation(
            id: id, requestID: requestID, device: device,
            action: "notification", transportRequestID: requestID)
        guard authorizeNotificationAction(), !pendingNotificationActions.contains(id), !isClearingNotifications,
            let shown = notificationInventoryByID[id], shown.isDismissible,
            expectedRevision == nil || expectedRevision == NotificationReconciliation.fingerprint(shown)
        else {
            notificationCenter.resolveDismissal(id, confirmed: false)
            finishNotificationOperation(key, issue: notificationCenter.phoneActionsUnlocked ? .unavailable : .locked)
            return false
        }
        notificationActionOperations[key]?.logicalRevision = shown.fieldsV2?.logicalRevision
        var parameters = ["id": id]
        if let fields = shown.fieldsV2 {
            guard let epoch = notificationSourceEpoch else {
                finishNotificationOperation(key, issue: .unavailable)
                return false
            }
            parameters["logicalRevision"] = fields.logicalRevision
            parameters["sourceEpoch"] = epoch
        }
        let generation = notificationGeneration
        pendingNotificationActions.insert(id)
        notificationMessage = nil
        defer {
            if generation == notificationGeneration { pendingNotificationActions.remove(id) }
            pruneNotificationActionOperations()
        }
        do {
            let _: ProductReceipt = try await service.request(
                "notification", parameters: parameters, feature: .notifications, target: device, requestID: requestID)
            guard generation == notificationGeneration else { return false }
            recordRequestedNotificationRemoval(key)
            if refreshAfter { await refreshNotifications(changed: true) }
            let confirmed =
                notificationActionOperations[key]?.receiptResult == .confirmed
                || (notificationInventoryComplete && notificationInventoryByID[id] == nil)
            notificationCenter.resolveDismissal(id, confirmed: confirmed)
            finishNotificationOperation(
                key, issue: confirmed ? nil : .unknown, receipt: confirmed ? .confirmed : .unknown)
            return true
        } catch {
            guard generation == notificationGeneration else { return false }
            let confirmed = notificationActionOperations[key]?.receiptResult == .confirmed
            notificationCenter.resolveDismissal(id, confirmed: confirmed)
            let result = notificationMutationFailure(error)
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
            if operation.action == "notificationClearAll", let outcome, ids.insert(key.notificationID).inserted {
                changed.append(.init(id: key.notificationID, outcome: outcome))
            }
        }
        notificationActionOperations = prunedNotificationActionOperations(operations)
        if !changed.isEmpty {
            notificationClearResults = notificationClearResults.filter { !ids.contains($0.id) } + changed
        }
        notificationActionIssue = issue
    }
    func clearDisplayedNotifications(_ displayed: [AndroidNotificationSnapshot], target: String? = nil) async {
        guard authorizeNotificationAction(), !isClearingNotifications, pendingNotificationActions.isEmpty,
            !displayed.isEmpty
        else { return }
        let generation = notificationGeneration
        let target = target ?? service.status?.deviceID
        isClearingNotifications = true
        notificationClearResults = []
        notificationActionIssue = nil
        notificationMessage = nil
        defer {
            if generation == notificationGeneration { isClearingNotifications = false }
            pruneNotificationActionOperations()
        }
        let selected = displayed.uniqueIdentities().filter { !NotificationListSnapshot.isRetainedStatus($0) }
        let exact = notificationSourceEpoch != nil && selected.allSatisfy { $0.fieldsV2 != nil }
        var legacyKeys: [String: NotificationOperationKey] = [:]
        if exact, let sourceEpoch = notificationSourceEpoch {
            for start in stride(from: 0, to: selected.count, by: 200) {
                guard authorizeNotificationAction(), generation == notificationGeneration else { return }
                let values = Array(selected[start..<min(selected.count, start + 200)])
                let selectionIDs = Set(values.map(\.id))
                let requestID = UUID().uuidString.lowercased()
                var operations = prunedNotificationActionOperations(notificationActionOperations)
                let keys = values.map { item in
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
                } catch {
                    guard generation == notificationGeneration else { return }
                    let result = notificationMutationFailure(error)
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
                    action: "notification", transportRequestID: requestID)
                legacyKeys[item.id] = key
                finishNotificationOperation(key, issue: .updatePhone)
                do {
                    let _: ProductReceipt = try await service.request(
                        "notification", parameters: ["id": item.id],
                        feature: .notifications, target: target, requestID: requestID)
                    recordRequestedNotificationRemoval(key)
                } catch {
                    let result = notificationMutationFailure(error)
                    if case .failed = result { notificationClearResults.append(.init(id: item.id, outcome: .failed)) }
                    finishNotificationOperation(key, issue: result == .unknown ? .unknown : .failed, receipt: result)
                }
            }
        }
        await refreshNotifications(changed: true)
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
        guard authorizeNotificationAction() else { return }
        guard let action = notification.openAction, let target = service.status?.deviceID else {
            notificationMessage = L10n.render("이 알림에는 열기 동작이 없어요.")
            return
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
            notificationMessage = ProductError.remote("stale_action").localizedDescription
            return
        }
        let generation = notificationGeneration
        guard await performNotificationAction(id: id, actionID: actionID, target: target),
            generation == notificationGeneration, service.status?.deviceID == target
        else { return }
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
        guard service.mainDeviceID == device, service.allows(.notifications),
            deliveryPolicy.allows(packageName: item.package)
        else { return false }
        let key = NotificationCustomizationKey(deviceID: device, profileID: item.profile, packageName: item.package)
        return !notificationCustomizations.customization(for: key, isCurrentProfile: item.isCurrent).hideContent
            && previewPolicy(for: item.package).permitsFullContent(visibility: item.isPublic ? .public : .private)
    }
    func dismissDoppNotice(_ item: DoppNotice, device: String) async -> Bool {
        guard canShowDoppNotice(item, device: device), notificationActionsAllowed else { return false }
        if visibleNoticePositions == nil {
            var positions = [String: Int](minimumCapacity: notifications.count)
            for i in notifications.indices { positions[DoppNotice.fingerprint(notifications[i])] = i }
            visibleNoticePositions = positions
        }
        guard let i = visibleNoticePositions?[item.source] else { return false }
        let current = notifications[i]
        guard current.isBulkDismissible, DoppNotice.eligible(current),
            let actual = notificationInventoryByID[current.id]
        else { return false }
        return await dismiss(
            current.id, target: device, expectedRevision: NotificationReconciliation.fingerprint(actual))
    }
    func permitsNotificationDetail(_ id: String) -> Bool {
        guard let item = notificationInventoryByID[id] else { return false }
        return !customization(for: item).hideContent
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
        do {
            try await replyStore.remove(id)
            notificationReplies.removeAll { $0.id == id }
        } catch { notificationActionIssue = .storage }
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
        refreshAfter: Bool = true, managedButton: Bool = false
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let device = target ?? service.mainDeviceID
        if !managedButton, text.isEmpty, device == service.mainDeviceID, !notificationsAreStale,
            notificationCenter.phoneActionsUnlocked,
            notificationInventoryByID[id]?.additionalActions.contains(where: { $0.id == actionID }) == true
        {
            let acknowledged = await notificationCenter.performPhoneButton(
                id: id, actionID: actionID, requestID: requestID)
            if acknowledged, refreshAfter { await refreshNotifications(changed: true) }
            return acknowledged
        }
        guard let device, beginReplyWork(device) else { return false }
        defer { endReplyWork(device) }
        let fields = notificationInventory.first { $0.id == id }?.fieldsV2
        let sourceEpoch = notificationSourceEpoch
        let key = beginNotificationOperation(
            id: id, requestID: requestID, device: device,
            action: "notificationAction", transportRequestID: delivery == .queueUntilUnlocked ? nil : requestID,
            revision: fields?.logicalRevision, resetLatestIssue: delivery != .queueUntilUnlocked)
        if !text.isEmpty {
            let storeGeneration = await replyStore.generation(device: device)
            guard device == service.mainDeviceID, !removedReplyDevices.contains(device) else { return false }
            let operation = NotificationReplyOperation(
                id: requestID, deviceID: device, notificationID: id, actionID: actionID,
                logicalRevision: fields?.logicalRevision, sourceEpoch: sourceEpoch, text: text, state: .queued,
                createdAt: now())
            do { try await replyStore.put(operation, generation: storeGeneration) } catch {
                finishNotificationOperation(key, issue: .storage)
                return false
            }
            guard !removedReplyDevices.contains(device) else { return false }
            notificationReplies.append(operation)
            if delivery == .queueUntilUnlocked {
                let unlocked = recheckNotificationActionAuthorization()
                finishNotificationOperation(key, issue: unlocked ? nil : .locked)
                if unlocked { recoverNotificationWorkAfterUnlock() }
                return false
            }
            return await dispatchReply(operation)
        }
        guard !notificationsAreStale, authorizeNotificationAction(), !pendingNotificationActions.contains(id) else {
            finishNotificationOperation(key, issue: notificationCenter.phoneActionsUnlocked ? .unavailable : .locked)
            return false
        }
        let generation = notificationGeneration
        pendingNotificationActions.insert(id)
        defer {
            if generation == notificationGeneration { pendingNotificationActions.remove(id) }
            pruneNotificationActionOperations()
        }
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
            if acknowledged, refreshAfter { await refreshNotifications(changed: true) }
            return acknowledged
        } catch {
            guard generation == notificationGeneration, !managedButton || !Task.isCancelled else { return false }
            let result = notificationMutationFailure(error)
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
        defer {
            if generation == notificationGeneration { pendingNotificationActions.remove(operation.notificationID) }
            pruneNotificationActionOperations()
        }
        do {
            if !queryOnly {
                operation.state = .submitting
                operation.transportRequestID = operation.id
                try await replyStore.put(operation, generation: storeGeneration)
                notificationActionOperations[key]?.transportRequestID = operation.transportRequestID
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
            receiptResult = notificationMutationFailure(error)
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
        if operation.state == .submitted { operation.text = "" }
        guard !removedReplyDevices.contains(operation.deviceID) else { return false }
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
            } catch {
                finishNotificationOperation(key, issue: .storage, receipt: result)
                return result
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
    func autoDismissMatches(_ rule: NotificationAutoDismissRule) -> Int {
        notificationInventory.filter { NotificationAutoDismissPolicy.matches(rule, $0) }.count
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
    private func performAutomaticReads(_ values: [AndroidNotificationSnapshot], newIDs: Set<String>) async {
        guard service.status?.appVersionCode ?? 0 >= 158, let target = service.mainDeviceID else { return }
        func key(_ item: AndroidNotificationSnapshot, _ action: AndroidNotificationAction) -> String {
            target + "/" + (notificationSourceEpoch ?? "unknown") + "/" + item.id + "/"
                + (item.fieldsV2?.logicalRevision ?? String(item.postedAtEpochMilliseconds)) + "/" + action.id
        }
        let eligible = values.filter { automaticReadPackages.contains($0.packageName) && $0.readAction != nil }
        let current = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, key($0, $0.readAction!)) })
        pendingAutomaticReads = pendingAutomaticReads.filter { current[$0.key] == $0.value }
        for item in eligible where newIDs.contains(item.id) {
            pendingAutomaticReads[item.id] = current[item.id]
        }
        guard notificationActionsAllowed, notificationPolicyReadyRevision == notificationActionInventoryRevision else {
            return
        }
        for item in eligible {
            guard let action = item.readAction, let pending = pendingAutomaticReads[item.id],
                pending == key(item, action)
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
        return notificationInventory.filter { item in
            let key = autoDismissKey(item)
            return !autoDismissHandled.contains(key) && (autoDismissAttempts[key] ?? 0) < 3
                && autoDismissRules.contains { NotificationAutoDismissPolicy.matches($0, item) }
        }
    }
    private func scheduleAutoDismiss() {
        refreshAutoDismissDay()
        guard service.sessionRole == .owner, !autoDismissRules.isEmpty, let target = service.status?.deviceID else {
            return
        }
        guard notificationActionsAllowed, notificationPolicyReadyRevision == notificationActionInventoryRevision,
            authorizeNotificationAction()
        else {
            if !autoDismissCandidates().isEmpty { ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_043) }
            return
        }
        guard autoDismissTask == nil else { return }
        let candidates = autoDismissCandidates()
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
                        notificationActionsAllowed, authorizeNotificationAction()
                    else { return }
                    guard !pendingNotificationActions.contains(item.id), !isClearingNotifications,
                        let current = notificationInventoryByID[item.id],
                        autoDismissRules.contains(where: { NotificationAutoDismissPolicy.matches($0, current) })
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
                        ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_041)
                    } else if autoDismissAttempts[itemKey] == 3 {
                        ProductDiagnostics.shared.recordAutoDismiss(code: 9_300_042)
                    }
                }
                if revision == autoDismissInventoryRevision { break }
            } while !Task.isCancelled
        }
    }

    private func applyNotificationInventory(_ values: [AndroidNotificationSnapshot]) {
        let inventoryChanged = notificationInventory != values
        notificationInventory = values
        if inventoryChanged {
            notificationInventoryByID = Dictionary(
                values.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        let sourceRows = AndroidNotificationSnapshot.withoutRedundantSummaries(values).filter {
            deliveryPolicy.allows(packageName: $0.packageName)
        }
        let visible = sourceRows.map { value in
            let customization = customization(for: value)
            return value.preview(
                customization.hideContent ? .hideContent : deliveryStore.previewPolicy(value.packageName)
            ).applying(customization)
        }
        if notifications != visible || inventoryChanged {
            if notifications != visible {
                visibleNoticePositions = nil
                notifications = visible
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
                    deviceID: device, sourceProfileID: key.profileID, sourceIsCurrentProfile: $0.sourceIsCurrentProfile)
            }
        }
        if let device {
            for key in notificationCustomizations.entries.keys
            where key.deviceID == device && !sources.contains(where: { $0.customizationKey == key }) {
                sources.append(
                    .init(
                        packageName: key.packageName,
                        appName: notificationCustomizations.sourceNames[key] ?? key.packageName,
                        activeCount: 0, deviceID: device, sourceProfileID: key.profileID))
            }
        }
        notificationSources = sources.sorted { $0.appName.localizedStandardCompare($1.appName) == .orderedAscending }
    }
}

extension AndroidNotificationSnapshot {
    var permitsPackageIconFallback: Bool {
        sourceIsCurrentProfile == true || (sourceProfileID == nil && sourceIsCurrentProfile == nil)
    }
}
