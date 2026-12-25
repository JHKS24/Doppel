import AndroidRelayCore
import Combine
import Foundation

@MainActor final class NotificationPageObservation: ObservableObject {
    struct State: Equatable {
        let revision: UInt64
        let total: Int
        let dismissible: Int
        let retained: Int
        let previewPolicy: NotificationPreviewPolicy
        let clearing: Bool
        let pending: Set<String>
        let refreshing: Bool
        let refreshFailed: Bool
        let message: String?
        let archived: [ArchivedPhoneNotification]
        @MainActor init(_ collection: ProductCollections) {
            revision = collection.notificationRevision
            total = collection.notifications.count
            dismissible = collection.dismissibleNotificationCount
            retained = collection.retainedNotificationCount
            previewPolicy = collection.defaultPreviewPolicy
            clearing = collection.isClearingNotifications
            pending = collection.pendingNotificationActions
            refreshing = collection.refreshingNotifications
            refreshFailed = collection.notificationRefreshFailed
            message = collection.notificationMessage
            archived = collection.archivedNotificationRows
        }
    }
    @Published private(set) var state: State
    private var subscription: AnyCancellable?
    init(_ collection: ProductCollections) {
        state = State(collection)
        subscription = collection.objectWillChange.merge(with: collection.previewPolicyChanges)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak collection] in
                guard let self, let collection else { return }
                let next = State(collection)
                if state != next { state = next }
            }
    }
}

@MainActor final class DoppServiceObservation: ObservableObject {
    struct State: Equatable {
        let device: String?
        let rows: NotificationRowsAccess
        let away: ConnectionPhase?
        let accent: ProductAccentColor
        @MainActor init(_ service: ProductService, _ collections: ProductCollections) {
            device = service.mainDeviceID
            rows = collections.notificationRowsAccess
            away = service.isConnected ? nil : service.phase
            accent = service.preferences.policy.accentColor
        }
    }
    @Published private(set) var state: State
    private var subscription: AnyCancellable?
    init(_ service: ProductService, _ collections: ProductCollections) {
        state = State(service, collections)
        subscription = service.objectWillChange.merge(
            with: service.preferences.objectWillChange, collections.objectWillChange
        )
        .receive(on: RunLoop.main)
        .sink { [weak self, weak service, weak collections] in
            guard let self, let service, let collections else { return }
            let next = State(service, collections)
            if state != next { state = next }
        }
    }
}

@MainActor final class NotificationRowObservation: ObservableObject {
    typealias Operations = [ProductCollections.NotificationOperationKey: ProductCollections.NotificationActionOperation]
    @Published private(set) var busy: Bool
    @Published private(set) var operations: Operations
    @Published private(set) var privacy: NotificationContentPrivacy
    @Published private(set) var latestButtonResponse: NotificationButtonResponses.Record?
    private var subscription: AnyCancellable?
    private var operationSubscription: AnyCancellable?
    private var privacySubscription: AnyCancellable?
    private var responseSubscription: AnyCancellable?
    init(
        id: String, collection: ProductCollections, packageName: String? = nil, hasPrivacyMetadata: Bool = true,
        item: AndroidNotificationSnapshot? = nil
    ) {
        let privacy = { [weak collection] () -> NotificationContentPrivacy in
            guard let collection else { return .hidden }
            let package = packageName ?? collection.notifications.first { $0.id == id }?.packageName ?? ""
            return NotificationContentPrivacy.resolve(
                permitsDetail: collection.permitsNotificationDetail(id),
                policy: collection.previewPolicy(for: package), hasPrivacyMetadata: hasPrivacyMetadata)
        }
        self.privacy = privacy()
        let current = { (list: [AndroidNotificationSnapshot]) in list.first { $0.id == id } ?? item }
        let own = { [weak collection] (all: Operations, list: [AndroidNotificationSnapshot]) -> Operations in
            guard let collection, let item = current(list) else { return all.filter { $0.key.notificationID == id } }
            return collection.notificationOperations(for: item, in: all)
        }
        let latest = {
            [weak collection] (records: [NotificationButtonResponses.Record], list: [AndroidNotificationSnapshot])
                -> NotificationButtonResponses.Record? in
            guard let collection, let item = current(list) else {
                return NotificationOperationNotice.latestButtonResponse(records, notificationID: id)
            }
            return NotificationOperationNotice.latestButtonResponse(
                collection.notificationResponses(for: item, in: records),
                notificationID: id)
        }
        busy = collection.isClearingNotifications || collection.pendingNotificationActions.contains(id)
        operations = own(collection.notificationActionOperations, collection.notifications)
        latestButtonResponse = latest(collection.notificationButtonResponses, collection.notifications)
        responseSubscription = collection.$notificationButtonResponses
            .combineLatest(collection.$notifications, collection.$notificationRevision)
            .map { records, list, _ in latest(records, list) }
            .removeDuplicates()
            .sink { [weak self] value in
                if self?.latestButtonResponse != value { self?.latestButtonResponse = value }
            }
        subscription = collection.$isClearingNotifications.combineLatest(collection.$pendingNotificationActions)
            .map { clearing, actions in clearing || actions.contains(id) }
            .removeDuplicates()
            .sink { [weak self] value in
                if self?.busy != value { self?.busy = value }
            }
        operationSubscription = collection.$notificationActionOperations
            .combineLatest(collection.$notifications, collection.$notificationRevision)
            .map { all, list, _ in own(all, list) }
            .removeDuplicates()
            .sink { [weak self] value in
                if self?.operations != value { self?.operations = value }
            }
        privacySubscription = collection.previewPolicyChanges
            .merge(with: collection.$notifications.map { _ in () })
            .receive(on: RunLoop.main)
            .map { privacy() }
            .removeDuplicates()
            .sink { [weak self] value in
                if self?.privacy != value { self?.privacy = value }
            }
    }
}

@MainActor final class NotificationReplyObservation: ObservableObject {
    @Published private(set) var replies: [NotificationReplyOperation]
    @Published private(set) var pending: Set<String>
    @Published private(set) var lookupUnavailable: Set<String>
    @Published private(set) var revision: UInt64
    private var revisionSubscription: AnyCancellable?
    private var subscription: AnyCancellable?
    private var operationSubscription: AnyCancellable?
    init(collection: ProductCollections) {
        replies = collection.notificationReplies
        pending = collection.pendingNotificationActions
        lookupUnavailable = Self.unavailable(collection.notificationActionOperations)
        revision = collection.notificationRevision
        revisionSubscription = collection.$notificationRevision.removeDuplicates()
            .sink { [weak self] value in
                if self?.revision != value { self?.revision = value }
            }
        subscription = collection.$notificationReplies.combineLatest(collection.$pendingNotificationActions)
            .sink { [weak self] replies, pending in
                guard let self else { return }
                if self.replies != replies { self.replies = replies }
                if self.pending != pending { self.pending = pending }
            }
        operationSubscription = collection.$notificationActionOperations.map(Self.unavailable).removeDuplicates()
            .sink { [weak self] value in
                if self?.lookupUnavailable != value { self?.lookupUnavailable = value }
            }
    }
    private static func unavailable(_ operations: NotificationRowObservation.Operations) -> Set<String> {
        Set(
            operations.values.filter { $0.action == "notificationAction" && $0.receiptResult == .unavailable }.map(
                \.key.requestID))
    }
}
