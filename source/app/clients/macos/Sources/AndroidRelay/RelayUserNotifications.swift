import AndroidRelayCore
import AppKit
import Combine
import Foundation
import UserNotifications

private struct StagedNotificationIcon: @unchecked Sendable {
    let value: RelayNotificationIcon?
}

final class NotificationLifecycleObservers: Sendable {
    private let cancellations: [@MainActor @Sendable () -> Void]
    init(_ cancellations: [@MainActor @Sendable () -> Void]) { self.cancellations = cancellations }
    deinit {
        let cancellations = cancellations
        Task { @MainActor in cancellations.forEach { $0() } }
    }
}

struct RelayNotificationActionContext: Sendable, Equatable {
    let category: String
    let device: String?
    let generation: String?
    let notificationID: String?
    let packageName: String?
    let appName: String?
    let openID: String?
    let replyID: String?
    let readID: String?
    var submissionID: String? = nil
    var additionalActionIDs: [String: String] = [:]
    var sourceRevision: String? = nil
    var customization: String? = nil
    var sourceProfileID: String? = nil
    var sourceIsCurrentProfile: Bool? = nil
    var archiveID: String? = nil
}

@MainActor
final class RelayUserNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = RelayUserNotifications()

    enum AuthorizationState: String, Equatable {
        case unknown, notDetermined, denied, enabled, alertsDisabled, deliveryFailed
    }
    @Published private(set) var authorization: AuthorizationState = .unknown
    static let offNoticeClosedKey = "notifications.macOffNoticeClosed"
    @Published private(set) var offNoticeClosed: AuthorizationState?
    @Published private(set) var actionRequiresUnlock = false
    var bannersReady: Bool? {
        switch authorization {
        case .enabled: true
        case .denied, .alertsDisabled, .notDetermined: false
        case .unknown, .deliveryFailed: nil
        }
    }
    enum ButtonAcceptanceIssue: Equatable { case busy, storageFailed }
    @Published private(set) var buttonAcceptanceIssue: ButtonAcceptanceIssue?
    enum PhoneActionLockState: Equatable { case unchecked, locked, unlocked }
    @Published private(set) var phoneActionLockState = PhoneActionLockState.unchecked
    private let isUnlocked: () -> Bool
    var phoneActionsUnlocked: Bool { isUnlocked() }
    @discardableResult func recheckPhoneActionAuthorization() -> Bool {
        let unlocked = isUnlocked()
        let state: PhoneActionLockState = unlocked ? .unlocked : .locked
        if state != phoneActionLockState { phoneActionLockState = state }
        return unlocked
    }
    func closeUnlockNotice() { if actionRequiresUnlock { actionRequiresUnlock = false } }
    private var previewPolicy: (String) -> NotificationPreviewPolicy = { _ in .showContent }
    private var categoryLanguage: AppLanguage?
    private var lifecycleObservers: NotificationLifecycleObservers?
    nonisolated static let archiveCategory = androidCategory + ".archive.v1"
    private var retainedVersions: [String: String] = [:]
    private var retainedNotificationIDs: [String: String] = [:]
    private var retainedPackages: [String: String] = [:]
    private var lastInventory: [AndroidNotificationSnapshot] = []
    private var inventoryPositions: [String: Int] = [:]
    private func inventoryItem(_ id: String) -> AndroidNotificationSnapshot? {
        inventoryPositions[id].map { lastInventory[$0] }
    }
    private struct AdditionalActions: Equatable {
        let baseCategory: String
        let actions: [AndroidNotificationAction]
        init?(_ notification: AndroidNotificationSnapshot) {
            actions = notification.additionalActions
            guard !actions.isEmpty else { return nil }
            baseCategory = RelayUserNotifications.androidBaseCategory(notification)
        }
        var category: String {
            let values = [baseCategory] + actions.map { $0.title ?? "" }
            let signature = values.map { "\($0.utf8.count):\($0)" }.joined()
            return baseCategory + ".actions." + NotificationRetentionContract.hash(signature)
        }
        var bindings: [String: String] {
            Dictionary(uniqueKeysWithValues: actions.enumerated().map { (Self.identifier($0.offset), $0.element.id) })
        }
        static func identifier(_ index: Int) -> String { "ANDROID_RELAY_PHONE_ACTION.\(index)" }
    }
    private var additionalActions: [String: AdditionalActions] = [:]
    private var baseCategories: [String: UNNotificationCategory] = [:]
    private var actionCategories: [String: UNNotificationCategory] = [:]
    private var pendingAlertRevisions: [String: String] = [:]
    private var snapshotActionAuthority: @MainActor (String) -> Bool = { _ in false }
    private var quietRestorations = Set<String>()
    private var holdsNewMessages = false
    private enum SummaryAlert { case incoming, previouslyQuiet }
    private var summaryAlertRepresentatives: [String: SummaryAlert] = [:]
    private let center: any RelayNotificationCenterClient
    private var dismissHandler: ((String, String?) -> Void)?
    private var dismissAllHandler: (() -> Void)?
    private var openHandler: ((String, String, String, String) -> Void)?
    var hiddenCodesPrompt: () -> Bool = { false }
    var openHiddenCodes: (() -> Void)?
    struct BannerResponse {
        let device: String
        let previous: Task<Void, Never>?
    }
    typealias ResponseHandler = @MainActor (String, String, String, BannerResponse) async -> Void
    private var notificationActionHandler: ResponseHandler?
    typealias ButtonHandler =
        @MainActor (NotificationButtonResponses.Button, Bool, String) async -> NotificationButtonResponses.Outcome
    private var buttonHandler: ButtonHandler?
    private var buttonStateHandler: (([NotificationButtonResponses.Record]) -> Void)?
    private var buttonTasks: [String: Task<Void, Never>] = [:]
    let buttonResponses: NotificationButtonResponses
    private let buttonRunID = UUID()
    private var buttonEvents: Task<Void, Never>?
    private var buttonExpiry: Task<Void, Never>?
    private var buttonAuthorityRevision: UInt64 = 0
    private var buttonPolicyPending = false
    private var buttonSourceRevision: UInt64 = 0
    private var buttonSourceConfirmation: @MainActor (String) -> Bool = { _ in false }
    private var actionInventory: [AndroidNotificationSnapshot] = []
    private var buttonPresentationBindings: [String: [String: String]] = [:]
    private var queuedReplyHandler: ResponseHandler?
    private var replyEvents: [String: (ticket: UUID, task: Task<Void, Never>)] = [:]
    private var launchReplies: [(context: RelayNotificationActionContext, text: String)] = []
    enum IncomingDelivery: Equatable { case idle, posting, posted, permissionRequired, failed }
    @Published private(set) var incomingDelivery: IncomingDelivery = .idle
    private var incomingSessionID: String?
    private var incomingRequestID: String?
    private var lastIncomingSessionID: String?
    private var incomingCategory: String?
    private var incomingAnswerHandler: ((String) -> Void)?
    private var incomingRejectHandler: ((String) -> Void)?
    private var incomingOpenHandler: (() -> Void)?
    var openDoppInbox: ((UUID) -> Void)?
    var openPermissionRequests: (() -> Void)?
    var doppAutoAction: ((UUID?, Bool) -> Void)?
    var ownNoticeAction: ((String) -> Void)?
    nonisolated static let doppAutoCategory = "doppel.dopp.auto"
    nonisolated static let doppUndoAction = "doppel.dopp.undo"
    private var missedCallOpenHandler: (() -> Void)?
    var callReminderAction: ((String, Bool) -> Void)?
    nonisolated static let callBackAction = "doppel.call.back"
    private var pendingMissedCalls = Set<String>()
    private var postedMissedCalls: [String] = []
    private static let missedCallHistoryLimit = 128
    private var presentationMode: (String?) -> MacNotificationMode = { _ in .sound }
    private var iconProvider: ((String) async -> Data?)?
    private var sourceIconLoader: ((AndroidNotificationSnapshot, String) async -> Data?)?
    private var sourceIconRevisionLookup: (AndroidNotificationSnapshot, String) -> String = { _, _ in "1" }
    private var customizationLookup: (NotificationCustomizationKey, Bool?) -> NotificationCustomization = { _, _ in
        .init()
    }
    private let iconWaitBudget: Duration
    private lazy var iconJobs = NotificationIconJobs(
        budget: iconWaitBudget,
        onAvailable: { [weak self] _ in
            self?.scheduleIconRepairs()
        })
    private var queuedSnapshot: [AndroidNotificationSnapshot]?
    private(set) var pendingNewIDs = Set<String>()
    private var reconciliationTask: Task<Void, Never>?
    private var mainDeviceID: String?
    private var mainSourceDeviceID: String?
    private var needsInitialDeliveredCleanup = false
    private func actionsAreReady(for notificationID: String?) -> Bool {
        guard let notificationID else { return false }
        return snapshotActionAuthority(notificationID)
    }
    private let actionClockOrigin: ContinuousClock.Instant
    private let actionDateOrigin: Date
    private let actionNow: @MainActor () -> ContinuousClock.Instant
    private var mainGeneration = UUID()
    private var snapshotRevision: UInt64 = 0
    private var customizationRemoval: Task<Void, Never>?
    private var customizationRemovalRequested = false
    private var androidSubmissionLanes: [String: (id: String, task: Task<Bool, Never>)] = [:]
    private var androidSubmissionDepth: [String: Int] = [:]
    private var latestAndroidSubmission: [String: String] = [:]
    private var dismissedIDs = Set<String>()
    private struct IconRepair {
        let notification: AndroidNotificationSnapshot
        let source: NotificationIconJobs.Key
        let generation: UUID
        let submission: String
        let customization: String
        let intent: UUID
        let expires: ContinuousClock.Instant
        let inventoryOwned: Bool
        let inventorySnapshot: AndroidNotificationSnapshot?
    }
    private var iconRepairs: [String: IconRepair] = [:]
    private var presentationIntents: [String: UUID] = [:]
    private var iconRepairTask: Task<Void, Never>?
    private var iconRepairRequested = false
    private struct PreservedAndroidReceipt {
        let context: RelayNotificationActionContext
        let snapshot: AndroidNotificationSnapshot
        let customization: String
    }
    private var preservedAndroidReceipts: [String: PreservedAndroidReceipt] = [:]

    func setMainDevice(_ id: String?, sourceDeviceID: String? = nil) {
        let source = id == nil ? nil : (sourceDeviceID ?? id)
        guard mainDeviceID != id || mainSourceDeviceID != source else { return }
        let previousDevice = mainDeviceID
        let isInitialAttach = previousDevice == nil && id != nil
        needsInitialDeliveredCleanup = isInitialAttach
        if mainDeviceID != nil && mainSourceDeviceID != source { enqueueButtonEvent(.deviceChanged(nil)) }
        enqueueButtonEvent(.deviceChanged(id))
        actionInventory = []
        buttonPolicyPending = false
        buttonPresentationBindings = [:]
        mainDeviceID = id
        mainSourceDeviceID = source
        mainGeneration = UUID()
        customizationRemoval?.cancel()
        customizationRemoval = nil
        customizationRemovalRequested = false
        androidSubmissionLanes.values.forEach { $0.task.cancel() }
        queuedSnapshot = nil
        pendingNewIDs = []
        pendingAlertRevisions = [:]
        snapshotRevision &+= 1
        dismissedIDs = []
        retainedVersions = [:]
        retainedNotificationIDs = [:]
        retainedPackages = [:]
        additionalActions = [:]
        if categoryLanguage != nil { registerCategories() }
        lastInventory = []
        inventoryPositions = [:]
        quietRestorations = []
        summaryAlertRepresentatives = [:]
        presentationIntents = [:]
        preservedAndroidReceipts = [:]
        invalidateSourceIcons()
        pendingMissedCalls = []
        postedMissedCalls = []
        incomingSessionID = nil
        incomingRequestID = nil
        lastIncomingSessionID = nil
        incomingDelivery = .idle
        reconciliationTask?.cancel()
        reconciliationTask = nil
        let replies = launchReplies
        launchReplies = []
        for reply in replies { keepReply(Self.replyAction, context: reply.context, text: reply.text) }
        if isInitialAttach {
            let generation = mainGeneration
            Task { [weak self] in
                guard let self else { return }
                let pending = await self.center.pendingNotificationRequests()
                guard self.mainGeneration == generation else { return }
                let stale = pending.filter {
                    guard let device = $0.content.userInfo[Self.mainDeviceKey] as? String else { return false }
                    return device != id
                        || ($0.content.categoryIdentifier != Self.missedCallCategory
                            && $0.content.categoryIdentifier != Self.callReminderCategory
                            && $0.content.userInfo[Self.mainGenerationKey] as? String != generation.uuidString)
                }.map(\.identifier)
                if !stale.isEmpty { self.center.removePendingNotificationRequests(withIdentifiers: stale) }
            }
        } else if let previousDevice {
            Task { [weak self] in
                guard let self else { return }
                let obsolete: (UNNotificationRequest) -> Bool = { request in
                    let info = request.content.userInfo
                    guard info[Self.mainDeviceKey] as? String == previousDevice else { return false }
                    if [Self.callReminderCategory, Self.missedCallCategory].contains(request.content.categoryIdentifier)
                    {
                        return self.mainDeviceID != nil && self.mainDeviceID != previousDevice
                    }
                    return info[Self.mainGenerationKey] as? String != self.mainGeneration.uuidString
                }
                let pending = await self.center.pendingNotificationRequests().filter(obsolete)
                self.center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier))
                let delivered = await self.center.deliveredRequests().filter(obsolete)
                self.center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.identifier))
            }
        }
    }

    func removeNotices(of device: String) async {
        let owned: (UNNotificationRequest) -> Bool = { $0.content.userInfo[Self.mainDeviceKey] as? String == device }
        center.removePendingNotificationRequests(
            withIdentifiers: await center.pendingNotificationRequests().filter(owned).map(\.identifier))
        center.removeDeliveredNotifications(
            withIdentifiers: await center.deliveredRequests().filter(owned).map(\.identifier))
    }

    func setPresentationModeProvider(_ provider: @escaping (String?) -> MacNotificationMode) {
        presentationMode = provider
    }
    func setPreviewPolicyProvider(_ provider: @escaping (String) -> NotificationPreviewPolicy) {
        previewPolicy = provider
    }
    func setIconProvider(_ provider: @escaping (String) async -> Data?) { iconProvider = provider }
    func setCustomizationProvider(
        _ provider: @escaping (NotificationCustomizationKey, Bool?) -> NotificationCustomization
    ) { customizationLookup = provider }
    func setSourceIconProvider(
        _ provider: @escaping (AndroidNotificationSnapshot, String) async -> Data?,
        revision: @escaping (AndroidNotificationSnapshot, String) -> String
    ) {
        sourceIconLoader = provider
        sourceIconRevisionLookup = revision
    }
    private func customizationProvider(_ key: NotificationCustomizationKey, _ current: Bool?)
        -> NotificationCustomization
    {
        guard key.deviceID == mainDeviceID, let source = mainSourceDeviceID else { return .init() }
        return customizationLookup(
            .init(deviceID: source, profileID: key.profileID, packageName: key.packageName), current)
    }
    private func sourceIconRevision(_ notification: AndroidNotificationSnapshot, _ owner: String) -> String {
        guard owner == mainDeviceID, let source = mainSourceDeviceID else { return "invalid-owner" }
        return sourceIconRevisionLookup(notification, source)
    }
    private func iconKey(_ notification: AndroidNotificationSnapshot, owner: String, generation: UUID)
        -> NotificationIconJobs.Key?
    {
        guard owner == mainDeviceID, generation == mainGeneration, let source = mainSourceDeviceID else { return nil }
        return .init(
            generation: generation, owner: owner, sourceDevice: source, profile: notification.sourceProfileID,
            package: notification.packageName, revision: sourceIconRevision(notification, owner))
    }
    private func iconLoad(_ notification: AndroidNotificationSnapshot, key: NotificationIconJobs.Key)
        -> NotificationIconJobs.Load?
    {
        guard let provider = sourceIconLoader else { return nil }
        return .init(
            key: key,
            isCurrent: { [weak self] in
                self?.iconKey(notification, owner: key.owner, generation: key.generation) == key
            }, provider: { await provider(notification, key.sourceDevice) })
    }
    func invalidateSourceIcons() {
        iconJobs.invalidate()
        iconRepairs = [:]
        iconRepairTask?.cancel()
        iconRepairTask = nil
        iconRepairRequested = false
    }
    func customizationsChanged() {
        customizationRemovalRequested = true
        guard customizationRemoval == nil else { return }
        let generation = mainGeneration
        customizationRemoval = Task { [weak self] in
            guard let self else { return }
            defer { if self.mainGeneration == generation { self.customizationRemoval = nil } }
            while self.mainGeneration == generation, !Task.isCancelled, self.customizationRemovalRequested {
                self.customizationRemovalRequested = false
                await self.removeRestrictedAndroidNotifications()
            }
            if self.mainGeneration == generation, !Task.isCancelled, !self.pendingNewIDs.isEmpty {
                Task {
                    await self.synchronizeAndroid(
                        self.lastInventory, newIDs: [], actionAuthority: self.snapshotActionAuthority,
                        presentationOnly: true)
                }
            }
        }
    }
    func removeRestrictedAndroidNotifications() async {
        guard let device = mainDeviceID else { return }
        let generation = mainGeneration
        let delivered = await center.deliveredRequests()
        guard mainDeviceID == device, mainGeneration == generation, !Task.isCancelled else { return }
        let pending = await center.pendingNotificationRequests()
        guard mainDeviceID == device, mainGeneration == generation, !Task.isCancelled else { return }
        let identifiers = Set(
            (delivered + pending).compactMap { request -> String? in
                let content = request.content
                guard content.categoryIdentifier.hasPrefix(Self.androidCategory),
                    let notificationID = content.userInfo[Self.notificationIDKey] as? String,
                    request.identifier == requestIdentifier(for: notificationID),
                    content.userInfo[Self.mainDeviceKey] as? String == device,
                    let package = content.userInfo[Self.packageNameKey] as? String
                else { return nil }
                let key = NotificationCustomizationKey(
                    deviceID: device, profileID: content.userInfo["androidSourceProfileID"] as? String,
                    packageName: package)
                let custom = customizationProvider(key, content.userInfo["androidSourceIsCurrentProfile"] as? Bool)
                let exposed =
                    custom.hideContent
                    && content.userInfo["androidCustomizationToken"] as? String
                        != customizationToken(
                            key: key, current: content.userInfo["androidSourceIsCurrentProfile"] as? Bool)
                return exposed || !contentMode(content).deliversToNotificationCenter ? request.identifier : nil
            })
        center.removeDeliveredNotifications(withIdentifiers: Array(identifiers))
        center.removePendingNotificationRequests(withIdentifiers: Array(identifiers))
    }
    private func customizationToken(key: NotificationCustomizationKey, current: Bool?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(customizationProvider(key, current)).base64EncodedString()) ?? "invalid"
    }
    private func customizationStillFits(_ token: String?, key: NotificationCustomizationKey, current: Bool?) -> Bool {
        guard let token, let data = Data(base64Encoded: token),
            let shown = try? JSONDecoder().decode(NotificationCustomization.self, from: data)
        else { return false }
        let now = customizationProvider(key, current)
        return shown.hideContent == now.hideContent && shown.deliveryMode == now.deliveryMode
    }
    private func presentationIsCurrent(_ content: UNNotificationContent) -> Bool {
        if content.categoryIdentifier == Self.archiveCategory {
            guard let id = content.userInfo["androidArchiveID"] as? String,
                let hash = content.userInfo["androidArchiveContentHash"] as? String,
                retainedVersions[id] == hash
            else { return false }
        }
        guard content.categoryIdentifier.hasPrefix(Self.androidCategory) else { return true }
        guard let device = content.userInfo[Self.mainDeviceKey] as? String,
            let package = content.userInfo[Self.packageNameKey] as? String,
            let captured = content.userInfo["androidCustomizationToken"] as? String
        else { return false }
        let key = NotificationCustomizationKey(
            deviceID: device, profileID: content.userInfo["androidSourceProfileID"] as? String, packageName: package)
        return captured
            == customizationToken(key: key, current: content.userInfo["androidSourceIsCurrentProfile"] as? Bool)
            && contentMode(content).deliversToNotificationCenter
    }
    private func removeObsoleteSubmission(_ content: UNNotificationContent, identifier: String) async -> Bool {
        guard let submission = content.userInfo["androidSubmissionID"] as? String else {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return false
        }
        let matches: (UNNotificationRequest) -> Bool = { request in
            request.identifier == identifier && request.content.userInfo["androidSubmissionID"] as? String == submission
                && request.content.userInfo[Self.mainDeviceKey] as? String == content.userInfo[Self.mainDeviceKey]
                    as? String
                && request.content.userInfo[Self.mainGenerationKey] as? String == content.userInfo[
                    Self.mainGenerationKey] as? String
        }
        var removed = false
        let delivered = await center.deliveredRequests()
        if latestAndroidSubmission[identifier] == submission, delivered.contains(where: matches) {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            removed = true
        }
        let pending = await center.pendingNotificationRequests()
        if latestAndroidSubmission[identifier] == submission, pending.contains(where: matches) {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            removed = true
        }
        return removed
    }
    func mode(_ value: AndroidNotificationSnapshot) -> MacNotificationMode {
        presentationMode(value.packageName)
    }

    func synchronizeAndroid(
        _ values: [AndroidNotificationSnapshot], newIDs: Set<String>, allowAlerts: Bool = true,
        actionAuthority: @escaping @MainActor (String) -> Bool = { _ in true }, buttonInventoryRevision: UInt64? = nil,
        presentationOnly: Bool = false
    ) async {
        guard buttonInventoryRevision == nil || buttonInventoryRevision == buttonSourceRevision else { return }
        snapshotActionAuthority = actionAuthority
        guard mainDeviceID != nil else { return }
        snapshotRevision &+= 1
        var positions = [String: Int](minimumCapacity: values.count)
        for index in values.indices { positions[values[index].id] = index }
        let currentIDs = positions.keys
        dismissedIDs.formIntersection(currentIDs)
        let changedMessages = Set(
            values.filter { value in
                guard let fields = value.fieldsV2, let prior = inventoryItem(value.id), prior.fieldsV2 != nil else {
                    return false
                }
                return allowAlerts && !fields.alertOnce && value.seenRevision != prior.seenRevision
            }.map(\.id))
        dismissedIDs.subtract(changedMessages)
        quietRestorations.formIntersection(currentIDs)
        quietRestorations.subtract(changedMessages)
        if !presentationOnly { holdsNewMessages = !allowAlerts }
        let incoming = newIDs.union(changedMessages)
        if allowAlerts {
            for value in values where incoming.contains(value.id) {
                pendingAlertRevisions[value.id] = value.seenRevision
            }
        }
        pendingAlertRevisions = pendingAlertRevisions.filter { currentIDs.contains($0.key) }
        var delegatedGroups = Set<String>()
        var newSummaries = Set<String>()
        for summary in values where summary.fieldsV2?.groupSummary == true && summary.groupAlertBehavior == .summary {
            guard summary.fieldsV2?.alertOnce != true || inventoryPositions[summary.id] == nil,
                let group = summary.groupingIdentity
            else { continue }
            delegatedGroups.insert(group)
            if allowAlerts, incoming.contains(summary.id), inventoryPositions[summary.id] == nil {
                newSummaries.insert(group)
            }
        }
        if !delegatedGroups.isEmpty {
            var firstChild: [String: String] = [:]
            var quietChild: [String: AndroidNotificationSnapshot] = [:]
            for child in values where child.fieldsV2?.groupSummary == false && !dismissedIDs.contains(child.id) {
                guard let group = child.groupingIdentity, delegatedGroups.contains(group) else { continue }
                if incoming.contains(child.id) {
                    firstChild[group] = min(firstChild[group] ?? child.id, child.id)
                } else if newSummaries.contains(group), child.groupAlertBehavior == .summary,
                    quietChild[group].map({ child.id < $0.id }) ?? true
                {
                    quietChild[group] = child
                }
            }
            for id in firstChild.values { summaryAlertRepresentatives[id] = .incoming }
            for (group, child) in quietChild where firstChild[group] == nil {
                summaryAlertRepresentatives[child.id] = .previouslyQuiet
                pendingAlertRevisions[child.id] = child.seenRevision
                pendingNewIDs.insert(child.id)
            }
        }
        summaryAlertRepresentatives = summaryAlertRepresentatives.filter { currentIDs.contains($0.key) }
        lastInventory = values
        inventoryPositions = positions
        if buttonInventoryRevision == nil {
            observeButtonInventory(
                values, confirmed: actionAuthority, ready: actionAuthority, sourceChanged: !presentationOnly)
        }
        additionalActions = additionalActions.filter { currentIDs.contains($0.key) }
        queuedSnapshot = AndroidNotificationSnapshot.withoutRedundantSummaries(values)
        pendingNewIDs.formUnion(newIDs)
        pendingNewIDs.formUnion(changedMessages)
        pendingNewIDs.formUnion(quietRestorations)
        pendingNewIDs.formIntersection(currentIDs)
        if reconciliationTask != nil {
            await buttonEvents?.value
            return
        }
        reconciliationTask = Task { [weak self] in
            guard let self else { return }
            let generation = mainGeneration
            while generation == mainGeneration, !Task.isCancelled, let snapshot = queuedSnapshot {
                queuedSnapshot = nil
                let eligible = snapshot.filter {
                    !dismissedIDs.contains($0.id)
                        && mode($0).deliversToNotificationCenter
                }
                pendingNewIDs.formIntersection(Set(eligible.map(\.id)))
                let alerts = pendingAlertRevisions
                let fulfilled = await reconcileAndroid(eligible, newIDs: pendingNewIDs)
                guard generation == mainGeneration, !Task.isCancelled else { return }
                pendingNewIDs.subtract(fulfilled)
                for id in fulfilled where pendingAlertRevisions[id] == alerts[id] { pendingAlertRevisions[id] = nil }
            }
            if generation == mainGeneration { reconciliationTask = nil }
        }
        await reconciliationTask?.value
        await buttonEvents?.value
    }

    private func reconcileAndroid(_ values: [AndroidNotificationSnapshot], newIDs: Set<String>) async -> Set<String> {
        let generation = mainGeneration
        let revision = snapshotRevision
        let banners = await center.deliveredRequests()
        var delivered = banners.filter { $0.content.categoryIdentifier != Self.archiveCategory }
        let pending = await center.pendingNotificationRequests().filter {
            $0.content.categoryIdentifier != Self.archiveCategory
        }
        guard generation == mainGeneration, revision == snapshotRevision, !Task.isCancelled else { return [] }
        if needsInitialDeliveredCleanup {
            needsInitialDeliveredCleanup = false
            let obsolete = banners.filter { request in
                let info = request.content.userInfo
                let category = request.content.categoryIdentifier
                if category.hasPrefix(Self.incomingCallCategory)
                    || [Self.missedCallCategory, Self.callReminderCategory, Self.archiveCategory].contains(category)
                {
                    return !isCurrent(request.content)
                }
                guard category.hasPrefix(Self.androidCategory) else { return false }
                guard info[Self.mainDeviceKey] as? String == mainDeviceID,
                    let id = info[Self.notificationIDKey] as? String, !id.isEmpty,
                    request.identifier == requestIdentifier(for: id),
                    let package = info[Self.packageNameKey] as? String, !package.isEmpty,
                    let owner = info[Self.mainGenerationKey] as? String, !owner.isEmpty,
                    let submission = info["androidSubmissionID"] as? String, !submission.isEmpty
                else { return true }
                return false
            }.map(\.identifier)
            center.removeDeliveredNotifications(withIdentifiers: obsolete)
            delivered.removeAll { obsolete.contains($0.identifier) }
        }
        var revisions: [String: String] = [:]
        var logicalRevisions: [String: String] = [:]
        for request in pending + delivered where request.content.userInfo[Self.mainDeviceKey] as? String == mainDeviceID
        {
            if let id = request.content.userInfo[Self.notificationIDKey] as? String {
                logicalRevisions[id] = request.content.userInfo[Self.logicalRevisionKey] as? String
                revisions[id] = request.content.userInfo[Self.revisionKey] as? String ?? ""
            }
        }
        for (id, alert) in summaryAlertRepresentatives where alert == .previouslyQuiet && newIDs.contains(id) {
            revisions[id] = nil
        }
        let presented = values.map { $0.preview(previewPolicy($0.packageName)) }
        let plan = NotificationReconciliation(current: presented, newIDs: newIDs, delivered: revisions)
        additionalActions = Dictionary(
            values.compactMap { value in
                AdditionalActions(effectivePreview(value)).map { (value.id, $0) }
            }, uniquingKeysWith: { _, latest in latest })
        registerCategories()
        if !plan.removed.isEmpty {
            removeAndroidPresentation(ids: plan.removed)
            await ProductDiagnostics.shared.record("notification.sync.removed")
        }
        var fulfilled = Set(revisions.keys).subtracting(plan.updated.map(\.id))
        for value in plan.added {
            guard generation == mainGeneration, !Task.isCancelled else { return [] }
            guard revision == snapshotRevision else { break }
            if await postAndroid(
                value,
                silently: pendingAlertRevisions[value.id] == nil || quietRestorations.contains(value.id)
                    || !(value.sourceAllowsAlert || summaryAlertRepresentatives[value.id] != nil), revision: revision)
            {
                fulfilled.insert(value.id)
            }
        }
        var changed = false
        for value in plan.updated {
            guard generation == mainGeneration, !Task.isCancelled else { return [] }
            guard revision == snapshotRevision else { break }
            let newMessage =
                value.fieldsV2.map { fields in
                    logicalRevisions[value.id] != nil && logicalRevisions[value.id] != value.seenRevision
                        && !fields.alertOnce
                } ?? false
            if newMessage, holdsNewMessages { continue }
            if await postAndroid(
                value,
                silently: pendingAlertRevisions[value.id] == nil || !newMessage
                    || !(value.sourceAllowsAlert || summaryAlertRepresentatives[value.id] != nil), revision: revision)
            {
                changed = true
                fulfilled.insert(value.id)
            }
        }
        if changed { await ProductDiagnostics.shared.record("notification.sync.updated") }
        if generation == mainGeneration, revision == snapshotRevision {
            adoptExistingAndroidReceipts(
                values.filter { snapshotActionAuthority($0.id) },
                delivered: delivered, excluding: Set((plan.added + plan.updated).map(\.id)))
        }
        if revision != snapshotRevision {
            fulfilled.formIntersection(
                values.filter { inventoryItem($0.id)?.seenRevision == $0.seenRevision }.map(\.id))
        }
        quietRestorations.subtract(fulfilled)
        summaryAlertRepresentatives = summaryAlertRepresentatives.filter { !fulfilled.contains($0.key) }
        return fulfilled
    }

    init(
        center: any RelayNotificationCenterClient = SystemRelayNotificationCenter(),
        isUnlocked: @escaping () -> Bool = NotificationActionAuthorization.isUnlocked,
        iconWaitBudget: Duration = .milliseconds(150),
        actionNow: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        buttonResponses: NotificationButtonResponses? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        offNoticeClosed = defaults.string(forKey: Self.offNoticeClosedKey).flatMap(AuthorizationState.init(rawValue:))
        self.center = center
        self.isUnlocked = isUnlocked
        self.iconWaitBudget = iconWaitBudget
        self.actionNow = actionNow
        self.actionClockOrigin = actionNow()
        self.actionDateOrigin = Date()
        self.buttonResponses = buttonResponses ?? NotificationButtonResponses()
        super.init()
        center.setDelegate(self)
        registerCategories()
        var cancellations: [@MainActor @Sendable () -> Void] = []
        let activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recheckPhoneActionAuthorization()
                await self?.refreshAuthorization()
            }
        }
        cancellations.append { NotificationCenter.default.removeObserver(activation) }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.recheckPhoneActionAuthorization() }
            }
            cancellations.append { workspace.removeObserver(token) }
        }
        let distributed = DistributedNotificationCenter.default()
        let unlock = distributed.addObserver(
            forName: .init("com.apple.screenIsUnlocked"), object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.recheckPhoneActionAuthorization() }
        }
        cancellations.append { distributed.removeObserver(unlock) }
        let language = distributed.addObserver(
            forName: AppLanguagePreference.changedNotification, object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.registerCategories() }
        }
        cancellations.append { distributed.removeObserver(language) }
        lifecycleObservers = NotificationLifecycleObservers(cancellations)
    }

    func registerCategories(language: AppLanguage? = nil) {
        let language = language ?? L10n.language
        let languageChanged = categoryLanguage != language
        let definitions = Dictionary(
            additionalActions.values.map { ($0.category, $0) }, uniquingKeysWith: { first, _ in first })
        guard languageChanged || Set(definitions.keys) != Set(actionCategories.keys) else { return }
        if languageChanged {
            categoryLanguage = language
            baseCategories = makeBaseCategories(language: language)
            actionCategories = [:]
        }
        actionCategories = actionCategories.filter { definitions[$0.key] != nil }
        for (identifier, value) in definitions where actionCategories[identifier] == nil {
            guard let base = baseCategories[value.baseCategory] else { continue }
            let actions = value.actions.enumerated().map { index, action in
                UNNotificationAction(
                    identifier: AdditionalActions.identifier(index), title: action.title ?? "",
                    options: [.authenticationRequired])
            }
            actionCategories[identifier] = UNNotificationCategory(
                identifier: identifier,
                actions: actions + base.actions, intentIdentifiers: [], options: base.options)
        }
        center.setNotificationCategories(Set(baseCategories.values).union(actionCategories.values))
    }

    private func makeBaseCategories(language: AppLanguage) -> [String: UNNotificationCategory] {
        let dismiss = UNNotificationAction(
            identifier: Self.dismissAction,
            title: L10n.render("폰에서도 지우기", language: language),
            options: [.destructive, .authenticationRequired]
        )
        let clearAll = UNNotificationAction(
            identifier: Self.dismissAllAction,
            title: L10n.render("폰 알림 전체 지우기", language: language), options: [.destructive, .authenticationRequired])
        let category = UNNotificationCategory(
            identifier: Self.androidCategory,
            actions: [dismiss, clearAll],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let answer = UNNotificationAction(
            identifier: IncomingCallNotificationRoute.answerIdentifier,
            title: L10n.render("받기", language: language),
            options: [.authenticationRequired]
        )
        let reject = UNNotificationAction(
            identifier: IncomingCallNotificationRoute.rejectIdentifier,
            title: L10n.render("거절", language: language),
            options: [.destructive, .authenticationRequired]
        )
        let incoming = UNNotificationCategory(
            identifier: Self.incomingCallCategory,
            actions: [answer, reject],
            intentIdentifiers: [],
            options: []
        )
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyAction, title: L10n.render("답장", language: language),
            options: [.authenticationRequired],
            textInputButtonTitle: L10n.render("보내기", language: language),
            textInputPlaceholder: L10n.render("답장 입력", language: language))
        let read = UNNotificationAction(
            identifier: Self.readAction, title: L10n.render("읽음으로 표시", language: language),
            options: [.authenticationRequired])
        let waiting = UNNotificationCategory(
            identifier: Self.waitingCallCategory,
            actions: [], intentIdentifiers: [], options: [])
        let missed = UNNotificationCategory(
            identifier: Self.missedCallCategory,
            actions: [], intentIdentifiers: [], options: [])
        let callBack = UNNotificationCategory(
            identifier: Self.callReminderCategory,
            actions: [
                UNNotificationAction(
                    identifier: Self.callBackAction, title: L10n.render("전화 걸기", language: language),
                    options: [.authenticationRequired])
            ], intentIdentifiers: [], options: [])
        let find = UNNotificationCategory(
            identifier: MacFinderController.category,
            actions: [
                UNNotificationAction(
                    identifier: MacFinderController.stopAction, title: L10n.render("소리 끄기", language: language),
                    options: [])
            ],
            intentIdentifiers: [], options: [.customDismissAction])
        var categories: Set<UNNotificationCategory> = [category, incoming, waiting, missed, callBack, find]
        for outcome in [DoppAutoEntry.Outcome.added, .moved, .completed] {
            let undo = UNNotificationAction(
                identifier: Self.doppUndoAction,
                title: L10n.render(outcome.undoTitle, language: language), options: [])
            categories.insert(
                UNNotificationCategory(
                    identifier: Self.doppAutoCategory + "." + outcome.rawValue,
                    actions: [undo], intentIdentifiers: [], options: []))
        }
        for mask in 1...3 {
            var actions: [UNNotificationAction] = []
            if mask & 1 != 0 { actions.append(reply) }
            if mask & 2 != 0 { actions.append(read) }
            actions.append(dismiss)
            actions.append(clearAll)
            categories.insert(
                UNNotificationCategory(
                    identifier: Self.androidCategory + ".\(mask)",
                    actions: actions, intentIdentifiers: [], options: [.customDismissAction]))
        }
        for mask in 0...3 {
            let actions: [UNNotificationAction] = (mask & 1 != 0 ? [reply] : []) + (mask & 2 != 0 ? [read] : [])
            categories.insert(
                UNNotificationCategory(
                    identifier: Self.androidCategory + ".retained.\(mask)",
                    actions: actions, intentIdentifiers: [], options: []))
            categories.insert(
                UNNotificationCategory(
                    identifier: Self.androidCategory + ".single.\(mask)",
                    actions: actions + [dismiss], intentIdentifiers: [], options: [.customDismissAction]))
        }
        categories.insert(
            UNNotificationCategory(identifier: Self.archiveCategory, actions: [], intentIdentifiers: [], options: []))
        return Dictionary(uniqueKeysWithValues: categories.map { ($0.identifier, $0) })
    }

    func setDismissHandler(_ handler: @escaping (String) -> Void) {
        dismissHandler = { id, _ in handler(id) }
    }
    func setDismissHandler(_ handler: @escaping (String, String?) -> Void) { dismissHandler = handler }
    func setDismissAllHandler(_ handler: @escaping () -> Void) { dismissAllHandler = handler }

    func setOpenHandler(_ handler: @escaping (String, String, String, String) -> Void) {
        openHandler = handler
    }
    func setNotificationActionHandler(_ handler: @escaping (String, String, String) async -> Void) {
        notificationActionHandler = { id, action, text, _ in await handler(id, action, text) }
        setNotificationButtonHandler { button, queryOnly, _ in
            guard !queryOnly else { return .unknown }
            await handler(button.notificationID, button.actionID, "")
            return .acknowledged
        }
    }
    func setNotificationButtonHandler(_ handler: @escaping ButtonHandler) {
        buttonHandler = handler
        enqueueButtonEvent(.senderChanged(true))
    }
    func setNotificationButtonStateHandler(_ handler: @escaping ([NotificationButtonResponses.Record]) -> Void) {
        buttonStateHandler = handler
        enqueueButtonEvent(.deliveredListRefresh)
    }
    func setQueuedReplyHandler(_ handler: @escaping (String, String, String) async -> Void) {
        queuedReplyHandler = { id, action, text, _ in await handler(id, action, text) }
    }
    func setBannerHandlers(send: @escaping ResponseHandler, keep: @escaping ResponseHandler) {
        notificationActionHandler = send
        queuedReplyHandler = keep
    }

    func setIncomingCallHandlers(
        answer: @escaping (String) -> Void,
        reject: @escaping (String) -> Void,
        open: @escaping () -> Void
    ) {
        incomingAnswerHandler = answer
        incomingRejectHandler = reject
        incomingOpenHandler = open
    }

    func setMissedCallOpenHandler(_ handler: @escaping () -> Void) {
        missedCallOpenHandler = handler
    }

    func refreshAuthorization() async {
        if categoryLanguage != L10n.language { registerCategories() }
        switch await center.authorizationStatus() {
        case .notDetermined: authorization = .notDetermined
        case .denied: authorization = .denied
        case .authorized, .provisional, .ephemeral:
            authorization = await center.alertsEnabled() ? .enabled : .alertsDisabled
        @unknown default: authorization = .unknown
        }
        if let offNoticeClosed, authorization != offNoticeClosed {
            self.offNoticeClosed = nil
            defaults.removeObject(forKey: Self.offNoticeClosedKey)
        }
    }
    func closeOffNotice() {
        offNoticeClosed = authorization
        defaults.set(authorization.rawValue, forKey: Self.offNoticeClosedKey)
    }
    func resolveDismissal(_ id: String, confirmed: Bool) {
        guard dismissedIDs.remove(id) != nil, !confirmed else { return }
        quietRestorations.insert(id)
        Task {
            await synchronizeAndroid(
                lastInventory, newIDs: [], actionAuthority: snapshotActionAuthority, presentationOnly: true)
        }
    }
    func permitsBanners() async -> Bool { [.authorized, .provisional].contains(await center.authorizationStatus()) }
    func requestAuthorization() async -> Bool {
        if categoryLanguage != L10n.language { registerCategories() }
        switch await center.authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            let granted = await center.requestAuthorization()
            await refreshAuthorization()
            return granted
        default:
            return false
        }
    }

    @discardableResult
    func postStatus(
        title: String, body: String, audible: Bool? = nil, mayRequestPermission: Bool = false,
        statusID: String? = nil, category: String? = nil
    ) async -> Bool {
        let submission = statusID ?? UUID().uuidString
        let content = UNMutableNotificationContent()
        if let category { content.categoryIdentifier = category }
        content.title = title
        content.body = body
        content.userInfo["statusAudible"] = audible
        content.userInfo["relayOrigin"] = OwnAppMacNotificationSource.origin
        content.userInfo["macSubmissionID"] = submission
        content.userInfo["macCreatedAtMilliseconds"] = Int64(Date().timeIntervalSince1970 * 1000)
        if submission.hasPrefix(ProductCollections.replyNoticePrefix) {
            content.userInfo[Self.mainDeviceKey] = mainDeviceID
        }
        return await deliver(
            content, identifier: OwnAppMacNotificationSource.prefix + submission,
            mayRequestPermission: mayRequestPermission)
    }

    func removeStatus(_ statusID: String) {
        let identifiers = [OwnAppMacNotificationSource.prefix + statusID]
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func openStatus(_ statusID: String?) -> Bool {
        guard statusID == IncomingPermissionNotice.statusID, let openPermissionRequests else { return false }
        openPermissionRequests()
        return true
    }

    nonisolated static let doppRingPrefix = "dopp.ring."
    nonisolated static let doppAutoPrefix = "dopp.auto."

    nonisolated static func doppEntry(_ submission: String) -> UUID? {
        guard let prefix = [doppAutoPrefix, doppRingPrefix].first(where: submission.hasPrefix) else { return nil }
        return UUID(uuidString: String(submission.dropFirst(prefix.count).prefix(36)))
    }

    func pendingDoppRings() async -> [String] {
        let start = OwnAppMacNotificationSource.prefix + Self.doppRingPrefix
        return await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(start) }
            .map { String($0.dropFirst(OwnAppMacNotificationSource.prefix.count)) }
    }

    func scheduleDoppRing(id: String, title: String, body: String, at: Date, audible: Bool) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo["statusAudible"] = audible
        content.userInfo["relayOrigin"] = OwnAppMacNotificationSource.origin
        content.userInfo["macSubmissionID"] = id
        content.userInfo["macCreatedAtMilliseconds"] = Int64(Date().timeIntervalSince1970 * 1000)
        let parts = Calendar.current.dateComponents(
            [.timeZone, .year, .month, .day, .hour, .minute, .second], from: at)
        return await deliverPrepared(
            content, identifier: OwnAppMacNotificationSource.prefix + id,
            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    func removeDoppRings(_ ids: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: ids.map { OwnAppMacNotificationSource.prefix + $0 })
    }

    static func retentionContentHash(_ value: AndroidNotificationSnapshot) -> String {
        let values = [
            value.id, value.packageName, value.sourceProfileID ?? "", value.fieldsV2?.logicalRevision ?? "",
            value.appName, value.title, value.body,
        ]
        let bytes = (try? JSONEncoder().encode(values)) ?? Data()
        return NotificationRetentionContract.hash(String(decoding: bytes, as: UTF8.self))
    }
    @discardableResult
    func removeRetainedNotifications(
        package: String? = nil, rows: Set<String>? = nil,
        matching: @escaping (String) -> Bool = { _ in true }
    ) -> Task<Void, Never> {
        func includes(_ candidate: String?) -> Bool {
            (package == nil || candidate == package) && matching(candidate ?? "")
        }
        let keys = retainedNotificationIDs.keys.filter {
            includes(retainedPackages[$0]) && rows?.contains($0) != false
        }
        let ids = keys.compactMap { retainedNotificationIDs[$0] }
        for key in keys {
            retainedVersions[key] = nil
            retainedNotificationIDs[key] = nil
            retainedPackages[key] = nil
        }
        removeAndroid(ids: ids)
        let generation = mainGeneration
        let device = mainDeviceID
        return Task { @MainActor [weak self] in
            guard let self else { return }
            let delivered = await self.center.deliveredRequests()
            let pending = await self.center.pendingNotificationRequests()
            guard self.mainGeneration == generation, !Task.isCancelled else { return }
            let obsolete = (delivered + pending).filter { notice in
                guard notice.content.categoryIdentifier == Self.archiveCategory,
                    notice.content.userInfo[Self.mainDeviceKey] as? String == device,
                    let id = notice.content.userInfo["androidArchiveID"] as? String,
                    self.retainedVersions[id] == nil, rows?.contains(id) != false
                else { return false }
                return includes(notice.content.userInfo[Self.packageNameKey] as? String)
            }.map(\.identifier)
            self.center.removeDeliveredNotifications(withIdentifiers: obsolete)
            self.center.removePendingNotificationRequests(withIdentifiers: obsolete)
        }
    }
    func postRetained(_ row: ArchivedPhoneNotification, previousHash: String?, first: Bool) async
        -> NotificationArchiveDeliveryState
    {
        guard row.deviceID == mainSourceDeviceID, let source = try? row.snapshot() else { return .notSubmitted }
        let generation = mainGeneration
        let contentID = "archive/" + NotificationRetentionContract.hash(row.id)
        retainedVersions[row.id] = row.item.contentSHA256
        retainedNotificationIDs[row.id] = contentID
        retainedPackages[row.id] = source.packageName
        let notices = await center.deliveredRequests()
        guard generation == mainGeneration, retainedVersions[row.id] == row.item.contentSHA256, !Task.isCancelled else {
            return .notSubmitted
        }
        let existing = notices.first { $0.identifier == requestIdentifier(for: contentID) }
        let sourceContent = Self.retentionContentHash(effectivePreview(source))
        let live = notices.first {
            $0.identifier == requestIdentifier(for: source.id)
                && ($0.content.userInfo["androidSourceContentHash"] as? String == sourceContent
                    || inventoryItem(source.id).map(Self.retentionContentHash) == sourceContent)
        }
        if live != nil { removeAndroid(ids: [source.id]) }
        if previousHash != nil, existing == nil, live == nil { return .notRepeated }
        let snapshot = AndroidNotificationSnapshot(
            id: contentID, packageName: source.packageName, appName: source.appName,
            title: source.title, body: source.body, postedAtEpochMilliseconds: source.postedAtEpochMilliseconds,
            isClearable: false, actions: [], isOngoing: false, usesChronometer: false,
            canDismiss: false, canDismissAll: false, hasExpandedContent: false, fieldsV2: source.fieldsV2,
            groupAlertBehavior: source.groupAlertBehavior, sourceProfileID: source.sourceProfileID,
            sourceIsCurrentProfile: source.sourceIsCurrentProfile)
        if let existing, existing.content.userInfo["androidArchiveID"] as? String == row.id,
            existing.content.userInfo["androidArchiveContentHash"] as? String == row.item.contentSHA256,
            existing.content.userInfo["androidSourceContentHash"] as? String
                == Self.retentionContentHash(effectivePreview(snapshot))
        {
            return .delivered
        }
        if existing != nil { removeAndroid(ids: [contentID]) }
        guard await permitsBanners() else {
            return .permissionUnavailable
        }
        guard generation == mainGeneration, retainedVersions[row.id] == row.item.contentSHA256, !Task.isCancelled else {
            return .notSubmitted
        }
        var submissionState: NotificationArchiveDeliveryState = .notSubmitted
        let delivered = await postAndroid(
            snapshot, silently: !first || live != nil || existing != nil || source.incomingRevision != nil,
            archive: row,
            submissionState: { submissionState = $0 })
        return delivered ? .delivered : submissionState
    }

    private func effectivePreview(_ notification: AndroidNotificationSnapshot) -> AndroidNotificationSnapshot {
        let customization =
            mainDeviceID.map {
                customizationProvider(notification.customizationKey(device: $0), notification.sourceIsCurrentProfile)
            } ?? NotificationCustomization()
        return notification.preview(previewPolicy(notification.packageName), customization: customization)
    }

    @discardableResult
    private func recordPresentationIntent(_ intent: UUID, for identifier: String) -> Bool {
        if presentationIntents.count >= 256, presentationIntents[identifier] == nil,
            let old = presentationIntents.keys.first(where: {
                iconRepairs[$0] == nil && androidSubmissionLanes[$0] == nil
            })
        {
            presentationIntents[old] = nil
        }
        guard presentationIntents.count < 256 || presentationIntents[identifier] != nil else { return false }
        presentationIntents[identifier] = intent
        return true
    }

    @discardableResult
    func postAndroid(
        _ notification: AndroidNotificationSnapshot, silently: Bool = false,
        revision: UInt64? = nil, archive: ArchivedPhoneNotification? = nil,
        submissionState: ((NotificationArchiveDeliveryState) -> Void)? = nil
    ) async -> Bool {
        guard let mainDeviceID, notification.fieldsV2?.localOnly != true,
            mode(notification).deliversToNotificationCenter
        else { return false }
        if categoryLanguage != L10n.language { registerCategories() }
        let generation = mainGeneration
        let source = revision == snapshotRevision ? inventoryItem(notification.id) : nil
        let inventorySnapshot =
            source?.customizationKey(device: mainDeviceID) == notification.customizationKey(device: mainDeviceID)
            ? source : nil
        let identifier = requestIdentifier(for: notification.id)
        let intent = UUID()
        iconRepairs[identifier] = nil
        preservedAndroidReceipts[identifier] = nil
        recordPresentationIntent(intent, for: identifier)
        let customization = customizationProvider(
            notification.customizationKey(device: mainDeviceID), notification.sourceIsCurrentProfile)
        let preview = notification.preview(previewPolicy(notification.packageName), customization: customization)
        let content = Self.androidContent(preview, silently: silently)
        if notification.hiddenByAndroid == true, archive == nil, hiddenCodesPrompt() {
            content.body = SensitiveCodesAccess.hiddenRowBody
        }
        content.userInfo["androidSourceContentHash"] = Self.retentionContentHash(preview)
        if let archive {
            content.categoryIdentifier = Self.archiveCategory
            content.userInfo["androidArchiveID"] = archive.id
            content.userInfo["androidArchiveContentHash"] = archive.item.contentSHA256
            content.userInfo[Self.openIDKey] = nil
            content.userInfo[Self.replyIDKey] = nil
            content.userInfo[Self.readIDKey] = nil
        } else {
            let value = AdditionalActions(preview)
            if additionalActions[notification.id] != value {
                additionalActions[notification.id] = value
                registerCategories()
            }
            if let value {
                content.categoryIdentifier = value.category
                content.userInfo[Self.additionalIDsKey] = value.bindings
            }
        }
        content.userInfo[Self.mainDeviceKey] = mainDeviceID
        content.userInfo[Self.mainGenerationKey] = generation.uuidString
        content.userInfo["androidCustomizationToken"] = customizationToken(
            key: notification.customizationKey(device: mainDeviceID), current: notification.sourceIsCurrentProfile)
        content.userInfo["androidSubmissionID"] = UUID().uuidString
        content.userInfo[Self.revisionKey] = NotificationReconciliation.fingerprint(
            notification.preview(previewPolicy(notification.packageName)))
        let iconVersion = sourceIconRevision(notification, mainDeviceID)
        guard let sourceKey = iconKey(notification, owner: mainDeviceID, generation: generation) else { return false }
        let bytes: Data?
        if let load = iconLoad(notification, key: sourceKey) {
            bytes = await iconJobs.value(for: load)
        } else {
            bytes = iconJobs.cached(for: sourceKey.legacy)
        }
        var staged = StagedNotificationIcon(value: nil)
        if let bytes {
            staged = await Task.detached(priority: .utility) {
                StagedNotificationIcon(value: try? RelayNotificationIcon(png: bytes))
            }.value
            if let icon = staged.value { content.attachments = [icon.attachment] }
        }
        var delivered = false
        if generation == mainGeneration, revision == nil || revision == snapshotRevision,
            iconVersion == sourceIconRevision(notification, mainDeviceID),
            !dismissedIDs.contains(notification.id), !Task.isCancelled
        {
            delivered = await deliver(
                content, identifier: requestIdentifier(for: notification.id),
                mayRequestPermission: false, revision: revision, submissionState: submissionState)
        }
        if delivered, staged.value == nil, sourceIconLoader != nil,
            generation == mainGeneration, presentationIntents[identifier] == intent,
            !dismissedIDs.contains(notification.id), presentationIsCurrent(content),
            iconJobs.hasWorkOrCached(for: sourceKey)
        {
            iconRepairs = iconRepairs.filter { $0.value.expires > .now }
            if iconRepairs.count < 256 {
                iconRepairs[identifier] = IconRepair(
                    notification: notification, source: sourceKey, generation: generation,
                    submission: content.userInfo["androidSubmissionID"] as? String ?? "",
                    customization: content.userInfo["androidCustomizationToken"] as? String ?? "", intent: intent,
                    expires: .now + .seconds(60), inventoryOwned: revision != nil, inventorySnapshot: inventorySnapshot)
                scheduleIconRepairs()
            }
        }
        let cleanup = staged
        await Task.detached(priority: .utility) { cleanup.value?.removeStagingFile() }.value
        if delivered && staged.value != nil { await ProductDiagnostics.shared.record("notification.icon.attached") }
        if sourceIconLoader == nil, let provider = iconProvider {
            let key = sourceKey.legacy
            iconJobs.warmLegacy(
                .init(
                    key: key,
                    isCurrent: { [weak self] in
                        self?.iconKey(notification, owner: key.owner, generation: key.generation)?.legacy == key
                    }, provider: { await provider(notification.packageName) }))
        }
        return delivered
    }

    private func adoptExistingAndroidReceipts(
        _ values: [AndroidNotificationSnapshot], delivered: [UNNotificationRequest], excluding: Set<String>
    ) {
        guard let device = mainDeviceID else { return }
        let previousActions = additionalActions
        let byIdentifier = Dictionary(delivered.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        preservedAndroidReceipts = [:]
        iconRepairs = iconRepairs.filter { repairIsCurrent($0.value, identifier: $0.key) }
        for value in values where !excluding.contains(value.id) && !dismissedIDs.contains(value.id) {
            let identifier = requestIdentifier(for: value.id)
            let key = value.customizationKey(device: device)
            guard androidSubmissionLanes[identifier] == nil, mode(value).deliversToNotificationCenter,
                let request = byIdentifier[identifier],
                request.content.categoryIdentifier.hasPrefix(Self.androidCategory),
                request.content.userInfo[Self.mainGenerationKey] as? String != mainGeneration.uuidString,
                request.content.userInfo[Self.mainDeviceKey] as? String == device,
                request.content.userInfo[Self.notificationIDKey] as? String == value.id,
                request.content.userInfo[Self.packageNameKey] as? String == value.packageName,
                request.content.userInfo["androidSourceProfileID"] as? String == value.sourceProfileID,
                request.content.userInfo["androidSourceIsCurrentProfile"] as? Bool == value.sourceIsCurrentProfile,
                request.content.userInfo[Self.revisionKey] as? String
                    == NotificationReconciliation.fingerprint(value.preview(previewPolicy(value.packageName))),
                customizationStillFits(
                    request.content.userInfo["androidCustomizationToken"] as? String, key: key,
                    current: value.sourceIsCurrentProfile),
                let submission = request.content.userInfo["androidSubmissionID"] as? String, !submission.isEmpty
            else { continue }
            let context = Self.actionContext(for: request.content)
            let baseCategory = Self.androidBaseCategory(value)
            let restoredActions = AdditionalActions(effectivePreview(value))
            guard context.category == (restoredActions?.category ?? baseCategory),
                context.additionalActionIDs == (restoredActions?.bindings ?? [:])
            else { continue }
            if preservedAndroidReceipts.count < 256 {
                additionalActions[value.id] = restoredActions
                preservedAndroidReceipts[identifier] = PreservedAndroidReceipt(
                    context: context,
                    snapshot: value, customization: customizationToken(key: key, current: value.sourceIsCurrentProfile))
            }
            guard sourceIconLoader != nil, request.content.attachments.isEmpty, iconRepairs[identifier] == nil,
                iconRepairs.count < 256
            else { continue }
            guard let source = iconKey(value, owner: device, generation: mainGeneration),
                let load = iconLoad(value, key: source)
            else { continue }
            iconJobs.warmSource(load)
            guard iconJobs.hasWorkOrCached(for: source) else { continue }
            let intent = UUID()
            guard recordPresentationIntent(intent, for: identifier) else { continue }
            iconRepairs[identifier] = IconRepair(
                notification: value, source: source, generation: mainGeneration,
                submission: submission,
                customization: customizationToken(key: key, current: value.sourceIsCurrentProfile),
                intent: intent, expires: .now + .seconds(60), inventoryOwned: true, inventorySnapshot: value)
        }
        if !iconRepairs.isEmpty { scheduleIconRepairs() }
        if previousActions != additionalActions { registerCategories() }
    }

    private func repairIsCurrent(_ ticket: IconRepair, identifier: String) -> Bool {
        guard ticket.generation == mainGeneration, mainDeviceID != nil, ticket.expires > .now,
            presentationIntents[identifier] == ticket.intent, !dismissedIDs.contains(ticket.notification.id),
            mode(ticket.notification).deliversToNotificationCenter,
            ticket.customization
                == customizationToken(
                    key: ticket.notification.customizationKey(device: mainDeviceID!),
                    current: ticket.notification.sourceIsCurrentProfile),
            ticket.source == iconKey(ticket.notification, owner: mainDeviceID!, generation: ticket.generation)
        else { return false }
        if ticket.inventoryOwned {
            guard let current = inventoryItem(ticket.notification.id),
                current.customizationKey(device: mainDeviceID!)
                    == ticket.notification.customizationKey(device: mainDeviceID!),
                current == ticket.inventorySnapshot
            else { return false }
        }
        return true
    }
    private func repairIsCurrent(_ content: UNNotificationContent, identifier: String) -> Bool {
        guard let original = content.userInfo["androidIconRepairOf"] as? String else { return true }
        guard let ticket = iconRepairs[identifier], ticket.submission == original else { return false }
        return repairIsCurrent(ticket, identifier: identifier)
    }
    private func scheduleIconRepairs() {
        iconRepairRequested = true
        guard iconRepairTask == nil else { return }
        let generation = mainGeneration
        iconRepairTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            defer { if generation == self.mainGeneration { self.iconRepairTask = nil } }
            while generation == self.mainGeneration, !Task.isCancelled, self.iconRepairRequested {
                self.iconRepairRequested = false
                if let reconciliation = self.reconciliationTask { await reconciliation.value }
                guard generation == self.mainGeneration, !Task.isCancelled else { return }
                self.iconRepairs = self.iconRepairs.filter { self.repairIsCurrent($0.value, identifier: $0.key) }
                let ready = self.iconRepairs.filter { self.iconJobs.cached(for: $0.value.source) != nil }
                guard !ready.isEmpty else { continue }
                let delivered = await self.center.deliveredRequests()
                guard generation == self.mainGeneration, !Task.isCancelled else { return }
                let byIdentifier = Dictionary(grouping: delivered, by: \.identifier)
                for (identifier, ticket) in ready {
                    guard self.repairIsCurrent(ticket, identifier: identifier),
                        let original = byIdentifier[identifier]?.first(where: {
                            $0.content.userInfo["androidSubmissionID"] as? String == ticket.submission
                        }),
                        original.content.attachments.isEmpty,
                        let bytes = self.iconJobs.cached(for: ticket.source),
                        let content = original.content.mutableCopy() as? UNMutableNotificationContent
                    else {
                        if self.iconRepairs[identifier]?.intent == ticket.intent { self.iconRepairs[identifier] = nil }
                        continue
                    }
                    let staged = await Task.detached(priority: .utility) {
                        StagedNotificationIcon(value: try? RelayNotificationIcon(png: bytes))
                    }.value
                    if let icon = staged.value {
                        content.attachments = [icon.attachment]
                        content.userInfo[Self.mainGenerationKey] = generation.uuidString
                        content.sound = nil
                        content.interruptionLevel = .passive
                        content.userInfo[Self.silentUpdateKey] = true
                        content.userInfo["androidIconRepairOf"] = ticket.submission
                        content.userInfo["androidSubmissionID"] = UUID().uuidString
                        if self.repairIsCurrent(ticket, identifier: identifier), !Task.isCancelled {
                            let preview = self.effectivePreview(ticket.notification)
                            if content.userInfo[Self.appNameKey] as? String == content.title {
                                content.title = preview.appName
                            }
                            content.subtitle = preview.appName
                            content.userInfo[Self.appNameKey] = preview.appName
                            content.userInfo["androidSourceContentHash"] = Self.retentionContentHash(preview)
                            content.userInfo["androidCustomizationToken"] = ticket.customization
                            if await self.deliver(content, identifier: identifier, mayRequestPermission: false) {
                                await ProductDiagnostics.shared.record("notification.icon.attached")
                            }
                        }
                        await Task.detached(priority: .utility) { staged.value?.removeStagingFile() }.value
                    }
                    if self.iconRepairs[identifier]?.intent == ticket.intent { self.iconRepairs[identifier] = nil }
                }
            }
        }
    }

    nonisolated private static func androidBaseCategory(_ notification: AndroidNotificationSnapshot) -> String {
        let mask = (notification.replyAction == nil ? 0 : 1) + (notification.readAction == nil ? 0 : 2)
        if notification.isDismissible, NotificationListSnapshot.isRetainedStatus(notification) {
            return Self.androidCategory + ".single.\(mask)"
        }
        return notification.isDismissible
            ? Self.androidCategory + (mask == 0 ? "" : ".\(mask)")
            : Self.androidCategory + ".retained.\(mask)"
    }

    static func androidContent(_ notification: AndroidNotificationSnapshot, silently: Bool = false)
        -> UNMutableNotificationContent
    {
        let content = UNMutableNotificationContent()
        content.title = notification.title.isEmpty ? notification.appName : notification.title
        content.subtitle = notification.appName
        content.body = notification.body
        content.categoryIdentifier = Self.androidBaseCategory(notification)
        content.threadIdentifier =
            notification.groupingIdentity
            ?? (notification.isSeparateProfileSource
                ? notification.packageName + "/" + (notification.sourceProfileID ?? "") : notification.packageName)
        content.userInfo = [
            Self.notificationIDKey: notification.id,
            Self.packageNameKey: notification.packageName,
            Self.appNameKey: notification.appName,
        ]
        content.userInfo["androidSourceProfileID"] = notification.sourceProfileID
        content.userInfo["androidSourceIsCurrentProfile"] = notification.sourceIsCurrentProfile
        content.userInfo[Self.openIDKey] = notification.openAction?.id
        content.userInfo[Self.replyIDKey] = notification.replyAction?.id
        content.userInfo[Self.readIDKey] = notification.readAction?.id
        content.userInfo[Self.logicalRevisionKey] = notification.fieldsV2 == nil ? nil : notification.seenRevision
        content.userInfo[Self.revisionKey] = NotificationReconciliation.fingerprint(notification)
        if silently {
            content.userInfo[Self.silentUpdateKey] = true
            content.interruptionLevel = .passive
        }
        return content
    }

    func postIncomingCall(
        caller: String?, sessionID: String = UUID().uuidString, control: CallControlAvailability = .ready
    ) async {
        guard let mainDeviceID else { return }
        let category = control == .ready ? Self.incomingCallCategory : Self.waitingCallCategory
        let updating = incomingSessionID == sessionID
        guard lastIncomingSessionID != sessionID || (updating && incomingCategory != category) else { return }
        if !updating { removeIncomingCall() }
        incomingCategory = category
        incomingSessionID = sessionID
        lastIncomingSessionID = sessionID
        incomingDelivery = .posting
        let generation = mainGeneration
        let identifier = incomingRequestID ?? (Self.incomingCallRequest + "." + UUID().uuidString)
        incomingRequestID = identifier
        let authorization = await center.authorizationStatus()
        guard incomingRequestID == identifier, incomingCategory == category, mainGeneration == generation else {
            return
        }
        let content = UNMutableNotificationContent()
        if updating { content.userInfo[Self.silentUpdateKey] = true }
        guard RelayNotificationPresentation.prepare(content, mode: presentationMode(nil)) else {
            removeIncomingCall()
            return
        }
        guard authorization == .authorized || authorization == .provisional else {
            incomingDelivery = .permissionRequired
            return
        }
        content.title = L10n.render("수신 전화")
        content.body =
            caller?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyForIncomingCall
            ?? L10n.render("폰에 전화가 왔어요.")
        content.interruptionLevel = updating ? .passive : .timeSensitive
        content.categoryIdentifier = category
        content.userInfo[Self.mainDeviceKey] = mainDeviceID
        content.userInfo[Self.mainGenerationKey] = generation.uuidString
        content.userInfo["callSessionID"] = sessionID
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            guard incomingRequestID == identifier, mainGeneration == generation else {
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                return
            }
            if incomingCategory == category { incomingDelivery = .posted }
        } catch { if incomingRequestID == identifier, incomingCategory == category { incomingDelivery = .failed } }
    }

    func handleIncomingCallAction(_ action: String, sessionID: String?, device: String?, generation: String?) {
        guard let sessionID, sessionID == incomingSessionID,
            isCurrent(category: Self.incomingCallCategory, device: device, generation: generation)
        else { return }
        let route = IncomingCallNotificationRoute.route(action)
        switch route {
        case .answer:
            guard incomingCategory == Self.incomingCallCategory else { return }
            incomingAnswerHandler?(sessionID)
        case .reject:
            guard incomingCategory != Self.waitingCallCategory else { return }
            incomingRejectHandler?(sessionID)
        case .open: incomingOpenHandler?()
        case .ignore: break
        }
        if route != .ignore { removeIncomingCall() }
    }

    @discardableResult
    func postMissedCall(
        name: String? = nil, number: String? = nil, time: Date = Date(),
        sessionID: String? = nil
    ) async -> Bool {
        guard let mainDeviceID else { return false }
        let generation = mainGeneration
        func nonempty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        let name = nonempty(name)
        let number = nonempty(number)
        let milliseconds = Int64(time.timeIntervalSince1970 * 1_000)
        let key = nonempty(sessionID) ?? "\(number ?? name ?? "unknown")/\(milliseconds)"
        guard !postedMissedCalls.contains(key), pendingMissedCalls.insert(key).inserted else { return false }
        defer { if generation == mainGeneration { pendingMissedCalls.remove(key) } }
        let content = UNMutableNotificationContent()
        content.title = L10n.render("부재중 전화")
        if let name, let number, name != number {
            content.body = L10n.render("\(name) (\(number))")
        } else {
            content.body = name ?? number ?? L10n.render("알 수 없는 발신자")
        }
        content.subtitle = RelayFormat.notificationDate(milliseconds)
        content.categoryIdentifier = Self.missedCallCategory
        content.threadIdentifier = Self.missedCallCategory + "/" + mainDeviceID
        content.interruptionLevel = .passive
        content.userInfo[Self.silentUpdateKey] = true
        content.userInfo[Self.mainDeviceKey] = mainDeviceID
        content.userInfo[Self.mainGenerationKey] = generation.uuidString
        content.userInfo["missedCallTime"] = time.timeIntervalSince1970
        let identifier = "android-relay-missed-call-" + Data((mainDeviceID + "/" + key).utf8).base64EncodedString()
        guard await deliver(content, identifier: identifier, mayRequestPermission: false),
            generation == mainGeneration
        else { return false }
        postedMissedCalls.append(key)
        if postedMissedCalls.count > Self.missedCallHistoryLimit {
            postedMissedCalls.removeFirst(postedMissedCalls.count - Self.missedCallHistoryLimit)
        }
        return true
    }

    private func callReminderID(_ key: String) -> String? {
        mainDeviceID.map { "doppel-call-reminder-" + Data(($0 + "/" + key).utf8).base64EncodedString() }
    }

    func callReminder(_ key: String) async -> Date? {
        guard let identifier = callReminderID(key),
            let request = await center.pendingNotificationRequests().first(where: { $0.identifier == identifier }),
            let due = request.content.userInfo[Self.callReminderDueKey] as? Double
        else { return nil }
        return Date(timeIntervalSince1970: due)
    }

    func cancelCallReminder(_ key: String) {
        guard let identifier = callReminderID(key) else { return }
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    func remindToCall(_ displayName: String, number: String, key: String? = nil, minutes: Int) async -> Bool {
        guard let mainDeviceID, let identifier = callReminderID(key ?? number) else { return false }
        let content = UNMutableNotificationContent()
        content.title = L10n.render("다시 전화하기")
        content.body = displayName
        content.categoryIdentifier = Self.callReminderCategory
        content.userInfo[Self.callReminderNumberKey] = number
        content.userInfo[Self.mainDeviceKey] = mainDeviceID
        content.userInfo[Self.callReminderDueKey] =
            Date.now.addingTimeInterval(Double(minutes * 60)).timeIntervalSince1970
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(minutes * 60), repeats: false)
        return await deliverPrepared(content, identifier: identifier, trigger: trigger)
    }

    func handleCallReminderAction(_ actionIdentifier: String, number: String?, device: String?) {
        guard let number,
            actionIdentifier == UNNotificationDefaultActionIdentifier || actionIdentifier == Self.callBackAction,
            isCurrent(category: Self.callReminderCategory, device: device, generation: nil)
        else { return }
        callReminderAction?(number, actionIdentifier == Self.callBackAction)
    }

    func handleMissedCallAction(_ actionIdentifier: String, context: RelayNotificationActionContext) {
        guard actionIdentifier == UNNotificationDefaultActionIdentifier,
            context.category == Self.missedCallCategory,
            isCurrent(category: context.category, device: context.device, generation: context.generation)
        else { return }
        if let missedCallOpenHandler {
            missedCallOpenHandler()
        } else {
            ShellNavigation.shared.select(.calls)
        }
    }

    @discardableResult
    private func deliver(
        _ content: UNMutableNotificationContent, identifier: String,
        mayRequestPermission: Bool = false, revision: UInt64? = nil,
        submissionState: ((NotificationArchiveDeliveryState) -> Void)? = nil
    ) async -> Bool {
        guard content.categoryIdentifier.hasPrefix(Self.androidCategory),
            let submission = content.userInfo["androidSubmissionID"] as? String
        else {
            return await deliverPrepared(
                content, identifier: identifier, mayRequestPermission: mayRequestPermission, revision: revision,
                submissionState: submissionState)
        }
        let depth = androidSubmissionDepth[identifier, default: 0]
        guard depth < 2, depth > 0 || androidSubmissionDepth.count < 256 else { return false }
        let previous = androidSubmissionLanes[identifier]?.task
        androidSubmissionDepth[identifier] = depth + 1
        let task = Task { @MainActor [weak self] in
            if let previous { _ = await previous.value }
            guard let self, !Task.isCancelled, self.isCurrent(content), self.presentationIsCurrent(content),
                self.repairIsCurrent(content, identifier: identifier)
            else { return false }
            return await self.deliverPrepared(
                content, identifier: identifier, mayRequestPermission: mayRequestPermission, revision: revision,
                submissionState: submissionState)
        }
        androidSubmissionLanes[identifier] = (submission, task)
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if androidSubmissionLanes[identifier]?.id == submission { androidSubmissionLanes[identifier] = nil }
        let remaining = androidSubmissionDepth[identifier, default: 1] - 1
        androidSubmissionDepth[identifier] = remaining > 0 ? remaining : nil
        if latestAndroidSubmission[identifier] == submission { latestAndroidSubmission[identifier] = nil }
        return result
    }
    private func deliverPrepared(
        _ content: UNMutableNotificationContent, identifier: String,
        trigger: UNNotificationTrigger? = nil, mayRequestPermission: Bool = false, revision: UInt64? = nil,
        submissionState: ((NotificationArchiveDeliveryState) -> Void)? = nil
    ) async -> Bool {
        guard contentMode(content).deliversToNotificationCenter, presentationIsCurrent(content), !Task.isCancelled
        else { return false }
        if mayRequestPermission {
            guard await requestAuthorization() else {
                await refreshAuthorization()
                return false
            }
        } else {
            guard await permitsBanners() else {
                await refreshAuthorization()
                return false
            }
        }
        guard RelayNotificationPresentation.prepare(content, mode: contentMode(content)), isCurrent(content),
            revision == nil || revision == snapshotRevision, presentationIsCurrent(content),
            repairIsCurrent(content, identifier: identifier), !Task.isCancelled
        else { return false }
        if let original = content.userInfo["androidIconRepairOf"] as? String {
            let delivered = await center.deliveredRequests()
            guard
                delivered.contains(where: {
                    $0.identifier == identifier && $0.content.userInfo["androidSubmissionID"] as? String == original
                }),
                repairIsCurrent(content, identifier: identifier), isCurrent(content), presentationIsCurrent(content),
                !Task.isCancelled
            else { return false }
        }
        do {
            if let submission = content.userInfo["androidSubmissionID"] as? String {
                latestAndroidSubmission[identifier] = submission
            }
            try await addWithRetry(
                UNNotificationRequest(identifier: identifier, content: content, trigger: trigger),
                revision: revision, submissionState: submissionState)
            if Task.isCancelled || !isCurrent(content) || !presentationIsCurrent(content)
                || !repairIsCurrent(content, identifier: identifier)
            {
                if await removeObsoleteSubmission(content, identifier: identifier) { submissionState?(.withdrawn) }
                return false
            }
            if authorization == .deliveryFailed { await refreshAuthorization() }
            return true
        } catch is CancellationError { return false } catch {
            submissionState?(.notSubmitted)
            authorization = .deliveryFailed
            await ProductDiagnostics.shared.record("notification.delivery.failed")
            return false
        }
    }

    private func addWithRetry(
        _ request: UNNotificationRequest, revision: UInt64?,
        submissionState: ((NotificationArchiveDeliveryState) -> Void)? = nil
    ) async throws {
        func submit() async throws {
            submissionState?(.unknown)
            do {
                try await center.add(request)
                submissionState?(.delivered)
            } catch {
                if !(error is CancellationError) { submissionState?(.notSubmitted) }
                throw error
            }
        }
        do { try await submit() } catch {
            try await Task.sleep(for: .milliseconds(250))
            guard isCurrent(request.content), revision == nil || revision == snapshotRevision,
                contentMode(request.content).deliversToNotificationCenter, presentationIsCurrent(request.content),
                repairIsCurrent(request.content, identifier: request.identifier),
                request.content.userInfo["androidIconRepairOf"] == nil
            else { throw CancellationError() }
            try await submit()
        }
    }

    nonisolated private static func doppMode(_ content: UNNotificationContent) -> MacNotificationMode? {
        guard let id = content.userInfo["macSubmissionID"] as? String, id.hasPrefix("dopp.") else { return nil }
        return content.userInfo["statusAudible"] as? Bool == false ? .silent : .sound
    }
    private func contentMode(_ content: UNNotificationContent) -> MacNotificationMode {
        Self.doppMode(content)
            ?? effectiveMode(
                content.userInfo[Self.packageNameKey] as? String, audible: content.userInfo["statusAudible"] as? Bool,
                device: content.userInfo[Self.mainDeviceKey] as? String,
                profile: content.userInfo["androidSourceProfileID"] as? String,
                isCurrentProfile: content.userInfo["androidSourceIsCurrentProfile"] as? Bool)
    }
    private func effectiveMode(
        _ packageName: String?, audible: Bool?, device: String? = nil, profile: String? = nil,
        isCurrentProfile: Bool? = nil
    ) -> MacNotificationMode {
        let configured = presentationMode(packageName)
        guard configured != .off, let audible else { return configured }
        return audible ? .sound : .silent
    }

    func removeIncomingCall(connectionLost: Bool = false) {
        guard let identifier = incomingRequestID else { return }
        if connectionLost { lastIncomingSessionID = nil }
        incomingSessionID = nil
        incomingRequestID = nil
        incomingDelivery = .idle
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    func removeAndroid(ids: some Sequence<String>) {
        let ids = Set(ids)
        enqueueButtonEvent(.removed(device: mainDeviceID, ids: ids))
        actionInventory.removeAll { ids.contains($0.id) }
        removeAndroidPresentation(ids: ids)
        let remaining = lastInventory.filter { !ids.contains($0.id) }
        guard remaining.count < lastInventory.count else { return }
        lastInventory = remaining
        inventoryPositions = Dictionary(
            remaining.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, latest in latest })
        snapshotRevision &+= 1
        Task {
            await synchronizeAndroid(
                lastInventory, newIDs: [], actionAuthority: snapshotActionAuthority, presentationOnly: true)
        }
    }

    private func removeAndroidPresentation(ids: some Sequence<String>) {
        let ids = Array(ids)
        let previous = additionalActions
        for id in ids { additionalActions[id] = nil }
        if previous != additionalActions { registerCategories() }
        let identifiers = ids.map(requestIdentifier(for:))
        for identifier in identifiers {
            iconRepairs[identifier] = nil
            presentationIntents[identifier] = nil
            preservedAndroidReceipts[identifier] = nil
        }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func isCurrent(_ content: UNNotificationContent) -> Bool {
        isCurrent(
            category: content.categoryIdentifier, device: content.userInfo[Self.mainDeviceKey] as? String,
            generation: content.userInfo[Self.mainGenerationKey] as? String)
    }
    private func isCurrent(category: String, device: String?, generation: String?) -> Bool {
        guard
            category.hasPrefix(Self.androidCategory) || category.hasPrefix(Self.incomingCallCategory)
                || category == Self.missedCallCategory || category == Self.callReminderCategory
        else { return true }
        if category == Self.missedCallCategory || category == Self.callReminderCategory
            || category == Self.archiveCategory
        {
            return mainDeviceID != nil && device == mainDeviceID
        }
        return mainDeviceID != nil && device == mainDeviceID && generation == mainGeneration.uuidString
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let packageName = notification.request.content.userInfo[Self.packageNameKey] as? String
        let isUpdate = notification.request.content.userInfo[Self.silentUpdateKey] as? Bool == true
        let audible = notification.request.content.userInfo["statusAudible"] as? Bool
        let category = notification.request.content.categoryIdentifier
        let device = notification.request.content.userInfo[Self.mainDeviceKey] as? String
        let generation = notification.request.content.userInfo[Self.mainGenerationKey] as? String
        let profile = notification.request.content.userInfo["androidSourceProfileID"] as? String
        let isCurrentProfile = notification.request.content.userInfo["androidSourceIsCurrentProfile"] as? Bool
        let dopp = Self.doppMode(notification.request.content)
        if category == MacFinderController.category {
            return notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
        }
        return await MainActor.run {
            guard self.isCurrent(category: category, device: device, generation: generation) else { return [] }
            return RelayNotificationPresentation.options(
                for: dopp
                    ?? self.effectiveMode(
                        packageName, audible: audible, device: device, profile: profile,
                        isCurrentProfile: isCurrentProfile), silently: isUpdate)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionIdentifier = response.actionIdentifier
        let categoryIdentifier = response.notification.request.content.categoryIdentifier
        let device = response.notification.request.content.userInfo[Self.mainDeviceKey] as? String
        let generation = response.notification.request.content.userInfo[Self.mainGenerationKey] as? String
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
            await openStatus(response.notification.request.content.userInfo["macSubmissionID"] as? String)
        {
            return
        }
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
            let id = response.notification.request.content.userInfo["macSubmissionID"] as? String,
            id.hasPrefix("dopp.rule."), let rule = UUID(uuidString: String(id.dropFirst("dopp.rule.".count)))
        {
            await MainActor.run { [weak self] in self?.openDoppInbox?(rule) }
            return
        }
        if let id = response.notification.request.content.userInfo["macSubmissionID"] as? String,
            id.hasPrefix(Self.doppAutoPrefix) || id.hasPrefix(Self.doppRingPrefix)
        {
            let entry = Self.doppEntry(id)
            let undo = actionIdentifier == Self.doppUndoAction
            await MainActor.run { [weak self] in self?.doppAutoAction?(entry, undo) }
            return
        }
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
            let id = response.notification.request.content.userInfo["macSubmissionID"] as? String,
            id.hasPrefix("files.") || id.hasPrefix("update.") || id.hasPrefix(ProductCollections.replyNoticePrefix)
        {
            await MainActor.run { [weak self] in self?.ownNoticeAction?(id) }
            return
        }
        if categoryIdentifier == MacFinderController.category {
            if actionIdentifier == MacFinderController.stopAction,
                let session = response.notification.request.content.userInfo["macFindSession"] as? String,
                let token = response.notification.request.content.userInfo["macFindToken"] as? String
            {
                _ = await MacFinderController.shared.stop(session: session, token: token)
            }
            return
        }
        if categoryIdentifier == Self.callReminderCategory {
            let number = response.notification.request.content.userInfo[Self.callReminderNumberKey] as? String
            await MainActor.run { [weak self] in
                self?.handleCallReminderAction(actionIdentifier, number: number, device: device)
            }
            return
        }
        if categoryIdentifier == Self.missedCallCategory {
            let context = Self.actionContext(for: response.notification.request.content)
            await MainActor.run { [weak self] in self?.handleMissedCallAction(actionIdentifier, context: context) }
            return
        }
        if categoryIdentifier.hasPrefix(Self.incomingCallCategory) {
            let session = response.notification.request.content.userInfo["callSessionID"] as? String
            await MainActor.run { [weak self] in
                self?.handleIncomingCallAction(
                    actionIdentifier, sessionID: session, device: device, generation: generation)
            }
            return
        }
        let context = Self.actionContext(for: response.notification.request.content)
        let replyText = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run { [weak self] in
            self?.handleAndroidAction(actionIdentifier, context: context, replyText: replyText)
        }
        await waitForButtonEvents()
    }

    nonisolated static func actionContext(for content: UNNotificationContent) -> RelayNotificationActionContext {
        let info = content.userInfo
        return RelayNotificationActionContext(
            category: content.categoryIdentifier,
            device: info[mainDeviceKey] as? String, generation: info[mainGenerationKey] as? String,
            notificationID: info[notificationIDKey] as? String, packageName: info[packageNameKey] as? String,
            appName: info[appNameKey] as? String, openID: info[openIDKey] as? String,
            replyID: info[replyIDKey] as? String,
            readID: info[readIDKey] as? String, submissionID: info["androidSubmissionID"] as? String,
            additionalActionIDs: info[additionalIDsKey] as? [String: String] ?? [:],
            sourceRevision: info[revisionKey] as? String, customization: info["androidCustomizationToken"] as? String,
            sourceProfileID: info["androidSourceProfileID"] as? String,
            sourceIsCurrentProfile: info["androidSourceIsCurrentProfile"] as? Bool,
            archiveID: info["androidArchiveID"] as? String)
    }

    private func buttonBinding(_ context: RelayNotificationActionContext, action: String) -> String {
        let parts = [
            context.device ?? "", context.notificationID ?? "", context.packageName ?? "",
            context.sourceProfileID ?? "", String(describing: context.sourceIsCurrentProfile),
            context.sourceRevision ?? "", context.category, action,
            context.additionalActionIDs.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(
                separator: "|"),
        ]
        return NotificationRetentionContract.hash(parts.map { "\($0.utf8.count):\($0)" }.joined())
    }
    private func buttonContext(_ value: AndroidNotificationSnapshot, includeHiddenActions: Bool = false)
        -> RelayNotificationActionContext?
    {
        guard let device = mainDeviceID,
            let actions = AdditionalActions(includeHiddenActions ? value : effectivePreview(value))
        else { return nil }
        return .init(
            category: actions.category, device: device, generation: mainGeneration.uuidString,
            notificationID: value.id, packageName: value.packageName, appName: nil,
            openID: nil, replyID: nil, readID: nil, additionalActionIDs: actions.bindings,
            sourceRevision: NotificationReconciliation.fingerprint(
                includeHiddenActions ? value : value.preview(previewPolicy(value.packageName))),
            customization: customizationToken(
                key: value.customizationKey(device: device), current: value.sourceIsCurrentProfile),
            sourceProfileID: value.sourceProfileID, sourceIsCurrentProfile: value.sourceIsCurrentProfile)
    }
    @discardableResult func observeButtonInventory(
        _ values: [AndroidNotificationSnapshot],
        confirmed: @escaping @MainActor (String) -> Bool, ready: @escaping @MainActor (String) -> Bool,
        sourceChanged: Bool = true, checkingPolicy: Bool = false
    ) -> UInt64 {
        let sameSource = !sourceChanged && actionInventory == values
        actionInventory = values
        snapshotActionAuthority = ready
        if sourceChanged {
            buttonSourceRevision &+= 1
            buttonSourceConfirmation = confirmed
            buttonPolicyPending = checkingPolicy
        }
        buttonAuthorityRevision &+= 1
        var bindings: [String: Set<String>] = [:]
        var presentationBindings: [String: [String: String]] = [:]
        for value in values where !dismissedIDs.contains(value.id) {
            if let context = buttonContext(value, includeHiddenActions: true) {
                let hidden = AdditionalActions(effectivePreview(value)) == nil
                var actions: [String: String] = [:]
                for action in context.additionalActionIDs.values {
                    let binding = (hidden ? "hidden:" : "") + buttonBinding(context, action: action)
                    actions["card:" + action] = "card:" + binding
                    if mode(value).deliversToNotificationCenter { actions["banner:" + action] = binding }
                }
                presentationBindings[value.id] = actions
                bindings[value.id] = Set(actions.values)
            }
        }
        var rebindings: [String: [String: String]] = [:]
        if sameSource {
            for (id, actions) in presentationBindings {
                for (action, binding) in actions {
                    if let previous = buttonPresentationBindings[id]?[action], previous != binding {
                        rebindings[id, default: [:]][previous] = binding
                    }
                }
            }
        }
        buttonPresentationBindings = presentationBindings
        let complete = buttonSourceConfirmation("")
        let confirmedIDs = Set(values.filter { buttonSourceConfirmation($0.id) }.map(\.id))
        enqueueButtonEvent(
            .inventory(
                .init(
                    revision: buttonAuthorityRevision, device: mainDeviceID,
                    bindings: bindings, confirmedIDs: confirmedIDs, complete: complete,
                    fresh: complete || !confirmedIDs.isEmpty,
                    policyReady: !buttonPolicyPending && (ready("") || values.contains { ready($0.id) }),
                    presentationRebindings: rebindings)))
        return buttonSourceRevision
    }
    func completeButtonPolicy(revision: UInt64, fresh: Bool, ready: @escaping @MainActor (String) -> Bool) {
        guard revision == buttonSourceRevision else { return }
        buttonPolicyPending = false
        snapshotActionAuthority = ready
        buttonSourceConfirmation = { fresh && ready($0) }
        enqueueButtonEvent(.freshnessChanged(revision: buttonAuthorityRevision, fresh: fresh))
        enqueueButtonEvent(
            .policyResult(
                revision: buttonAuthorityRevision, ready: ready("") || actionInventory.contains { ready($0.id) }))
        enqueueButtonEvent(
            .readyNotifications(
                revision: buttonAuthorityRevision,
                ids: Set(actionInventory.filter { ready($0.id) }.map(\.id))))
    }
    private func enqueueButton(_ action: String, context: RelayNotificationActionContext) {
        guard let actionID = context.additionalActionIDs[action],
            let notificationID = context.notificationID, !notificationID.isEmpty,
            let device = context.device, !device.isEmpty, mainDeviceID == nil || mainDeviceID == device,
            let owner = context.generation, UUID(uuidString: owner) != nil,
            let submission = context.submissionID, !submission.isEmpty,
            context.sourceRevision != nil, context.customization != nil
        else { return }
        let key = NotificationRetentionContract.hash(
            "banner|" + buttonRunID.uuidString + "|" + submission + "|" + buttonBinding(context, action: actionID))
        enqueueButtonEvent(
            .tapped(
                .init(
                    key: key, device: device, notificationID: notificationID,
                    actionID: actionID, binding: buttonBinding(context, action: actionID),
                    requestID: UUID().uuidString.lowercased(),
                    sourceRevision: context.sourceRevision)))
    }
    private var actionDate: Date {
        actionDateOrigin.addingTimeInterval(actionClockOrigin.duration(to: actionNow()) / .seconds(1))
    }
    private func enqueueButtonEvent(_ event: NotificationButtonResponses.Event) {
        let previous = buttonEvents
        let observedAt = actionDate
        buttonEvents = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                let offers = try await buttonResponses.handle(event, at: observedAt)
                if case .tapped = event { buttonAcceptanceIssue = nil }
                let records = try await buttonResponses.feedback(device: mainDeviceID)
                let live = Set(records.filter { !$0.state.terminal }.map { $0.button.key })
                for key in buttonTasks.keys where !live.contains(key) {
                    buttonTasks.removeValue(forKey: key)?.cancel()
                }
                buttonStateHandler?(records.filter { $0.button.device == mainDeviceID })
                for offer in offers { dispatchButton(offer) }
                buttonExpiry?.cancel()
                buttonExpiry = nil
                if let expiry = try await buttonResponses.nextExpiry() {
                    let delay = max(0, expiry.timeIntervalSince(actionDate))
                    buttonExpiry = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                        self?.enqueueButtonEvent(.expiry)
                    }
                }
            } catch V2Error.busy { buttonAcceptanceIssue = .busy } catch { buttonAcceptanceIssue = .storageFailed }
        }
    }
    private func buttonStillMatches(_ button: NotificationButtonResponses.Button) -> Bool {
        guard button.device == mainDeviceID, !dismissedIDs.contains(button.notificationID),
            let value = actionInventory.first(where: { $0.id == button.notificationID }),
            let context = buttonContext(value), context.additionalActionIDs.values.contains(button.actionID)
        else { return false }
        let card = button.binding.hasPrefix("card:")
        guard card || mode(value).deliversToNotificationCenter else { return false }
        return (card ? "card:" : "") + buttonBinding(context, action: button.actionID) == button.binding
    }
    private func dispatchButton(_ offer: NotificationButtonResponses.Offer) {
        buttonTasks[offer.button.key] = Task { [weak self] in
            guard let self else { return }
            await buttonEvents?.value
            guard !Task.isCancelled, let handler = buttonHandler else { return }
            do {
                guard try await buttonResponses.claim(offer, at: actionDate) else { return }
                let outcome: NotificationButtonResponses.Outcome
                if Task.isCancelled { return }
                if !actionsAreReady(for: offer.button.notificationID) {
                    outcome = .deferred
                } else if !buttonStillMatches(offer.button) {
                    outcome = .failed
                } else if !recheckPhoneActionAuthorization() {
                    actionRequiresUnlock = true
                    outcome = .failed
                } else {
                    actionRequiresUnlock = false
                    outcome = await handler(offer.button, offer.queryOnly, mainSourceDeviceID ?? offer.button.device)
                }
                enqueueButtonEvent(.sendResult(offer, outcome))
            } catch { buttonAcceptanceIssue = .storageFailed }
        }
    }
    func performPhoneButton(id: String, actionID: String, requestID: String) async -> Bool {
        guard let value = actionInventory.first(where: { $0.id == id }),
            let context = buttonContext(value), let device = mainDeviceID,
            context.additionalActionIDs.values.contains(actionID), actionsAreReady(for: id)
        else { return false }
        let key = NotificationRetentionContract.hash(device + "|card|" + requestID)
        enqueueButtonEvent(
            .tapped(
                .init(
                    key: key, device: device, notificationID: id, actionID: actionID,
                    binding: "card:" + buttonBinding(context, action: actionID), requestID: requestID,
                    sourceRevision: context.sourceRevision)))
        await buttonEvents?.value
        do { return try await buttonResponses.wait(for: key) == .acknowledged } catch {
            buttonAcceptanceIssue = .storageFailed
            return false
        }
    }
    func waitForButtonEvents() async {
        for reply in replyEvents.values { await reply.task.value }
        await buttonEvents?.value
    }
    func completeButtonReceipt(notificationID: String, requestID: String, result: ActionReceiptResult) async {
        await buttonEvents?.value
        guard
            let record = try? await buttonResponses.all().first(where: {
                $0.button.notificationID == notificationID && $0.button.requestID == requestID
                    && $0.button.device == mainDeviceID
            })
        else { return }
        enqueueButtonEvent(.receiptResult(key: record.button.key, .receipt(result)))
        await buttonEvents?.value
    }

    private func androidActionIsCurrent(_ context: RelayNotificationActionContext) -> Bool {
        if isCurrent(category: context.category, device: context.device, generation: context.generation) { return true }
        guard let device = mainDeviceID, context.device == device, let id = context.notificationID,
            !dismissedIDs.contains(id), let preserved = preservedAndroidReceipts[requestIdentifier(for: id)],
            preserved.context == context, let current = inventoryItem(id),
            current == preserved.snapshot, mode(current).deliversToNotificationCenter,
            customizationStillFits(
                preserved.customization, key: current.customizationKey(device: device),
                current: current.sourceIsCurrentProfile)
        else { return false }
        return true
    }

    private func enqueueReply(_ handler: ResponseHandler?, id: String, action: String, text: String) {
        guard let handler, let device = mainSourceDeviceID else { return }
        let key = device + "\0" + id
        let ticket = UUID()
        let generation = mainGeneration
        let response = BannerResponse(device: device, previous: replyEvents[key]?.task)
        replyEvents[key] = (
            ticket,
            Task { @MainActor [weak self] in
                defer { if self?.replyEvents[key]?.ticket == ticket { self?.replyEvents[key] = nil } }
                if text.isEmpty {
                    await response.previous?.value
                    guard self?.mainGeneration == generation else { return }
                }
                await handler(id, action, text, response)
                await response.previous?.value
            }
        )
    }

    private func keepReply(_ actionIdentifier: String, context: RelayNotificationActionContext, text: String?) {
        guard actionIdentifier == Self.replyAction, let device = context.device, let id = context.notificationID,
            let replyID = context.replyID, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        if mainDeviceID == nil {
            launchReplies.append((context, text))
        } else if mainDeviceID == device {
            enqueueReply(queuedReplyHandler, id: id, action: replyID, text: text)
        }
    }

    func handleAndroidAction(
        _ actionIdentifier: String, context: RelayNotificationActionContext, replyText: String? = nil
    ) {
        if context.category == Self.archiveCategory {
            guard actionIdentifier == UNNotificationDefaultActionIdentifier,
                isCurrent(category: context.category, device: context.device, generation: context.generation)
            else { return }
            if let id = context.archiveID, let ownNoticeAction {
                ownNoticeAction(ProductCollections.replyNoticePrefix + id)
            } else {
                ShellNavigation.shared.select(.notifications)
            }
            return
        }
        guard context.category.hasPrefix(Self.androidCategory) else { return }
        if actionIdentifier == UNNotificationDefaultActionIdentifier, let id = context.notificationID,
            inventoryItem(id)?.hiddenByAndroid == true, hiddenCodesPrompt(), let openHiddenCodes,
            androidActionIsCurrent(context)
        {
            openHiddenCodes()
            return
        }
        if context.additionalActionIDs[actionIdentifier] != nil {
            guard replyText == nil else { return }
            if actionsAreReady(for: context.notificationID), !recheckPhoneActionAuthorization() {
                actionRequiresUnlock = true
                return
            }
            enqueueButton(actionIdentifier, context: context)
            return
        }
        guard androidActionIsCurrent(context) else {
            return keepReply(actionIdentifier, context: context, text: replyText)
        }
        guard recheckPhoneActionAuthorization() else {
            actionRequiresUnlock = true
            return keepReply(actionIdentifier, context: context, text: replyText)
        }
        actionRequiresUnlock = false
        let isDismiss =
            actionIdentifier == Self.dismissAction || actionIdentifier == UNNotificationDismissActionIdentifier
        let notificationID = context.notificationID
        let packageName = context.packageName
        let appName = context.appName
        let replyID = context.replyID
        let readID = context.readID
        if actionIdentifier == Self.replyAction, let notificationID, let replyID, let replyText,
            !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            enqueueReply(notificationActionHandler, id: notificationID, action: replyID, text: replyText)
        } else if actionIdentifier == Self.readAction, let notificationID, let readID {
            enqueueReply(notificationActionHandler, id: notificationID, action: readID, text: "")
        } else if isDismiss, let notificationID {
            guard let current = inventoryItem(notificationID),
                context.sourceRevision
                    == NotificationReconciliation.fingerprint(current.preview(previewPolicy(current.packageName)))
            else { return }
            dismissedIDs.insert(notificationID)
            iconRepairs[requestIdentifier(for: notificationID)] = nil
            pendingNewIDs.remove(notificationID)
            dismissHandler?(notificationID, NotificationReconciliation.fingerprint(current))
        } else if actionIdentifier == Self.dismissAllAction {
            dismissAllHandler?()
        } else if actionIdentifier == UNNotificationDefaultActionIdentifier, let notificationID {
            if let openID = context.openID, let packageName, let appName {
                openHandler?(notificationID, openID, packageName, appName)
            } else {
                ownNoticeAction?(ProductCollections.replyNoticePrefix + notificationID)
            }
        }
    }

    private func requestIdentifier(for id: String) -> String {
        "android-relay-" + Data(((mainDeviceID ?? "") + "/" + id).utf8).base64EncodedString()
    }

    nonisolated private static let androidCategory = "ANDROID_RELAY_NOTIFICATION"
    nonisolated private static let incomingCallCategory = "ANDROID_RELAY_INCOMING_CALL"
    nonisolated private static let waitingCallCategory = incomingCallCategory + ".waiting"
    nonisolated private static let missedCallCategory = "ANDROID_RELAY_MISSED_CALL"
    nonisolated private static let callReminderCategory = "doppel.call.reminder"
    nonisolated static let callReminderNumberKey = "callReminderNumber"
    nonisolated private static let incomingCallRequest = "android-relay-incoming-call"
    nonisolated private static let dismissAction = "ANDROID_RELAY_DISMISS_ON_PHONE"
    nonisolated private static let dismissAllAction = "ANDROID_RELAY_DISMISS_ALL_ON_PHONE"
    nonisolated private static let replyAction = "ANDROID_RELAY_REPLY"
    nonisolated private static let readAction = "ANDROID_RELAY_MARK_READ"
    nonisolated private static let openIDKey = "androidOpenActionID"
    nonisolated private static let replyIDKey = "androidReplyActionID"
    nonisolated private static let readIDKey = "androidReadActionID"
    nonisolated private static let additionalIDsKey = "androidAdditionalActionIDs"
    nonisolated private static let logicalRevisionKey = "androidLogicalRevision"
    nonisolated private static let revisionKey = "androidNotificationRevision"
    nonisolated static let silentUpdateKey = "androidSilentUpdate"
    nonisolated private static let notificationIDKey = "androidNotificationID"
    nonisolated private static let packageNameKey = "androidPackageName"
    nonisolated private static let appNameKey = "androidAppName"
    nonisolated private static let mainDeviceKey = "androidMainDevice"
    nonisolated private static let mainGenerationKey = "androidMainGeneration"
    private static let callReminderDueKey = "callReminderDue"
    private let defaults: UserDefaults
}

enum RelayNotificationPresentation {
    static func prepare(_ content: UNMutableNotificationContent, mode: MacNotificationMode) -> Bool {
        let quietly = content.userInfo[RelayUserNotifications.silentUpdateKey] as? Bool == true
        content.sound = mode.playsSound && !quietly ? .default : nil
        return mode.deliversToNotificationCenter
    }

    static func options(for mode: MacNotificationMode, silently: Bool = false) -> UNNotificationPresentationOptions {
        guard mode.deliversToNotificationCenter else { return [] }
        if silently { return [.list] }
        return mode.playsSound ? [.banner, .list, .sound] : [.banner, .list]
    }
}

extension String {
    fileprivate var nonEmptyForIncomingCall: String? { isEmpty ? nil : self }
}
