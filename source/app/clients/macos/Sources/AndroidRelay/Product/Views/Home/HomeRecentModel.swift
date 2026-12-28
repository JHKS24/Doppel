import AndroidRelayCore
import Combine
import Foundation

@MainActor final class HomeRecentModel: ObservableObject {
    @Published private(set) var notifications: [AndroidNotificationSnapshot] = []
    @Published private(set) var calls: [CallHistoryPayload] = []
    @Published private(set) var clipboard: ClipboardHistoryItem?
    @Published private(set) var canDial = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var notificationsFailed = false
    @Published private(set) var notificationsLoad = HomeNotificationLoadState.notRequested
    @Published private(set) var callsLoad = CallListLoadState.loaded
    @Published private(set) var clipboardLoad = ClipboardHistoryLoadState.ready
    private var refreshID: UUID?
    private var subscriptions = Set<AnyCancellable>()

    func visibleNotifications(_ access: NotificationRowsAccess) -> [AndroidNotificationSnapshot] {
        access == .hidden ? [] : notifications
    }

    func beginRefresh() -> UUID {
        let id = UUID()
        refreshID = id
        isRefreshing = true
        return id
    }

    func finishRefresh(_ id: UUID) {
        guard refreshID == id else { return }
        refreshID = nil
        isRefreshing = false
    }

    static func activeHistory<Value>(
        _ stores: AnyPublisher<ClipboardHistoryStore, Never>,
        _ stream: @escaping (ClipboardHistoryStore) -> Published<Value>.Publisher
    ) -> AnyPublisher<Value, Never> {
        stores.map(stream).switchToLatest().eraseToAnyPublisher()
    }

    convenience init(
        collections: ProductCollections, phone: ProductPhoneModel, history: AnyPublisher<ClipboardHistoryStore, Never>
    ) {
        let archived = collections.$archivedNotificationRows.combineLatest(collections.$deliveryPolicy).map {
            rows, policy in
            let available = rows.lazy.compactMap { row in
                (try? row.snapshot()).map { (id: row.id, source: $0) }
            }.filter { policy.allows(packageName: $0.source.packageName) }
            return HomeRecentSelection.latestNotifications(
                available, time: { $0.source.postedAtEpochMilliseconds }, id: { $0.id })
        }.combineLatest(collections.$notificationRevision).map {
            [weak collections] rows, _ -> [AndroidNotificationSnapshot] in
            guard let collections else { return [] }
            return rows.map { id, source in
                let shown = ArchivedNotificationPresentation.projected(
                    source, customization: collections.customization(for: source),
                    policy: collections.previewPolicy(for: source.packageName))
                return AndroidNotificationSnapshot(
                    id: id, packageName: shown.packageName, appName: shown.appName,
                    title: shown.title, body: shown.body, postedAtEpochMilliseconds: shown.postedAtEpochMilliseconds,
                    isClearable: false,
                    sourceProfileID: shown.sourceProfileID, sourceIsCurrentProfile: shown.sourceIsCurrentProfile,
                    sourceProfileKind: shown.sourceProfileKind,
                    ownReply: shown.ownReply)
            }
        }.removeDuplicates()
        self.init(
            notifications: collections.$notifications.combineLatest(archived) { live, saved in
                saved.isEmpty ? live : live + saved
            }.eraseToAnyPublisher(),
            calls: phone.$calls.eraseToAnyPublisher(), clipboard: Self.activeHistory(history) { $0.$items },
            canDial: phone.$callState.combineLatest(phone.$callActionPending)
                .map { $0.canDial && !$1 }.eraseToAnyPublisher(),
            notificationsFailed: collections.$notificationRefreshFailed.eraseToAnyPublisher(),
            notificationsRefreshing: collections.$refreshingNotifications.eraseToAnyPublisher(),
            notificationInventoryComplete: collections.$notificationInventoryComplete.eraseToAnyPublisher(),
            callsLoad: phone.$callsLoadState.eraseToAnyPublisher(),
            clipboardLoad: Self.activeHistory(history) { $0.$loadState })
        collections.$notificationListenerHealth.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
    }

    init(
        notifications: AnyPublisher<[AndroidNotificationSnapshot], Never>,
        calls: AnyPublisher<[CallHistoryPayload], Never>,
        clipboard: AnyPublisher<[ClipboardHistoryItem], Never>,
        canDial: AnyPublisher<Bool, Never>,
        notificationsFailed: AnyPublisher<Bool, Never> = Just(false).eraseToAnyPublisher(),
        notificationsRefreshing: AnyPublisher<Bool, Never> = Just(false).eraseToAnyPublisher(),
        notificationInventoryComplete: AnyPublisher<Bool, Never> = Just(false).eraseToAnyPublisher(),
        callsLoad: AnyPublisher<CallListLoadState, Never> = Just(.loaded).eraseToAnyPublisher(),
        clipboardLoad: AnyPublisher<ClipboardHistoryLoadState, Never> = Just(.ready).eraseToAnyPublisher()
    ) {
        notifications.removeDuplicates().map(HomeRecentSelection.notifications).removeDuplicates()
            .sink { [weak self] in self?.notifications = $0 }.store(in: &subscriptions)
        calls.removeDuplicates().map(HomeRecentSelection.calls).removeDuplicates()
            .sink { [weak self] in self?.calls = $0 }.store(in: &subscriptions)
        clipboard.removeDuplicates().map { HomeRecentSelection.newest($0, date: { $0.orderingDate }, id: { $0.id }) }
            .removeDuplicates().sink { [weak self] in self?.clipboard = $0 }.store(in: &subscriptions)
        canDial.removeDuplicates().sink { [weak self] in self?.canDial = $0 }.store(in: &subscriptions)
        notificationsFailed.removeDuplicates().sink { [weak self] in self?.notificationsFailed = $0 }.store(
            in: &subscriptions)
        notificationsRefreshing.combineLatest(notificationsFailed, notificationInventoryComplete)
            .map { HomeNotificationLoadState(refreshing: $0, failed: $1, inventoryComplete: $2) }
            .removeDuplicates().sink { [weak self] in self?.notificationsLoad = $0 }.store(in: &subscriptions)
        callsLoad.removeDuplicates().sink { [weak self] in self?.callsLoad = $0 }.store(in: &subscriptions)
        clipboardLoad.removeDuplicates().sink { [weak self] in self?.clipboardLoad = $0 }.store(in: &subscriptions)
    }
}

enum HomeNotificationLoadState: Equatable {
    case notRequested, loading, loaded, failed

    init(refreshing: Bool, failed: Bool, inventoryComplete: Bool) {
        if refreshing {
            self = inventoryComplete ? .loaded : .loading
        } else if failed {
            self = .failed
        } else {
            self = inventoryComplete ? .loaded : .notRequested
        }
    }
}

enum HomeRecentListState: Equatable {
    case loading, empty, failed, permissionRequired
    enum Card: Equatable { case notifications, calls, clipboard }

    static func notifications(_ state: HomeNotificationLoadState) -> Self {
        notifications(refreshing: state == .notRequested || state == .loading, failed: state == .failed)
    }

    static func notifications(refreshing: Bool, failed: Bool) -> Self {
        refreshing ? .loading : failed ? .failed : .empty
    }
    static func calls(_ state: CallListLoadState, refreshing: Bool) -> Self {
        switch state {
        case .loaded: refreshing ? .loading : .empty
        case .notRequested, .loading: .loading
        case .failed: .failed
        case .permissionRequired: .permissionRequired
        }
    }
    static func clipboard(_ state: ClipboardHistoryLoadState) -> Self {
        switch state {
        case .loading: .loading
        case .ready: .empty
        case .locked, .partial, .failed: .failed
        }
    }

    func text(_ card: Card) -> String {
        switch (card, self) {
        case (_, .loading): L10n.render("최근 항목 불러오는 중")
        case (.notifications, .failed): L10n.render("알림을 불러오지 못했어요")
        case (.calls, .failed): L10n.render("최근 통화를 불러오지 못했어요")
        case (.clipboard, .failed): L10n.render("클립보드 기록을 읽지 못했어요")
        case (.calls, .permissionRequired): L10n.render("통화 기록 권한을 허용해 주세요")
        case (.notifications, _): L10n.render("새 알림이 없어요")
        case (.calls, _): L10n.render("최근 통화가 없어요")
        case (.clipboard, _): L10n.render("복사한 내용이 없어요")
        }
    }
    var offersRetry: Bool { self == .failed }
}

enum HomeCallPreviewState: Equatable {
    case rows, notConnected, featureOff, state(HomeRecentListState)

    static func resolve(connected: Bool, allowed: Bool, rowCount: Int, load: CallListLoadState, refreshing: Bool)
        -> Self
    {
        if !connected { return .notConnected }
        if !allowed { return .featureOff }
        if rowCount > 0 { return .rows }
        return .state(.calls(load, refreshing: refreshing))
    }
}
