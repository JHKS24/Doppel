import AndroidRelayCore
import Combine
import Foundation

@MainActor final class SensitiveCodesAccess: ObservableObject {
    enum State: Equatable { case allowed, notAllowed, notNeeded, unknown, remembered }

    struct Phone: Equatable {
        let loaded: Bool
        let id: String?
    }

    static let rememberedKey = "notifications.codes.rememberedPhone"
    static let allowedKey = "notifications.codes.allowedPhone"
    static let hiddenSeenKey = "notifications.codes.hiddenSeen"
    static let noticeClosedKey = "notifications.codes.noticeClosed"
    static let settingsItemID = "notifications-codes"
    static var hiddenRowBody: String { L10n.render("인증번호가 가려져서 왔어요. 눌러서 허용하면 다음부터 보여요.") }

    @Published private(set) var access: SensitiveNotificationAccess = .unavailable
    @Published private(set) var rememberedPhone: String?
    @Published private(set) var allowedPhone: String?
    @Published private(set) var hiddenSeen: [String: String]
    @Published private(set) var noticeClosed: [String: String]
    @Published private(set) var isWorking = false
    @Published private(set) var error: Error?
    private let service: ProductService
    private let defaults: UserDefaults
    private let phone: () -> Phone
    private let refreshed: () async -> Void
    private let announce: (String) async -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var readers = 0
    private var seenEpoch = -1
    private var seenRoute: String?
    private var readPending = false
    private var allowPending: String?
    private var rememberedPending = false
    private var recheckedKey: String?

    private struct Refused: LocalizedError {
        var errorDescription: String? { L10n.render("폰이 허용하지 않았어요.") }
    }

    private enum Outcome: Equatable {
        case busy, failed, refused
        case done(SensitiveNotificationAccess)
    }

    init(
        service: ProductService, defaults: UserDefaults, phone: @escaping () -> Phone,
        phoneChanges: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        refreshed: @escaping () async -> Void, announce: @escaping (String) async -> Void
    ) {
        self.service = service
        self.defaults = defaults
        self.phone = phone
        self.refreshed = refreshed
        self.announce = announce
        rememberedPhone = defaults.string(forKey: Self.rememberedKey)
        allowedPhone = defaults.string(forKey: Self.allowedKey)
        hiddenSeen = defaults.dictionary(forKey: Self.hiddenSeenKey) as? [String: String] ?? [:]
        noticeClosed = defaults.dictionary(forKey: Self.noticeClosedKey) as? [String: String] ?? [:]
        seenEpoch = service.identityEpoch
        seenRoute = service.sensitiveNotificationRoute
        if rememberedReady { Task { await runRemembered() } }
        Publishers.CombineLatest4(
            service.connection.$devices, service.connection.$selectedDeviceID,
            service.connection.$devicesAreStale, service.$identityEpoch
        )
        .map { _, _, _, _ in () }
        .merge(with: phoneChanges)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.routeChanged() }
        .store(in: &subscriptions)
    }

    var state: State {
        Self.state(access: access, remembered: rememberedPhone, allowed: allowedPhone, main: service.mainDeviceID)
    }

    var promptsForHiddenRows: Bool {
        service.preferences.isAuthority && [.notAllowed, .unknown].contains(state)
    }

    var noticeState: State? {
        let main = service.mainDeviceID
        return Self.notice(
            authority: service.preferences.isAuthority, seen: main.flatMap { hiddenSeen[$0] },
            closed: main.flatMap { noticeClosed[$0] }, state: state)
    }

    static func state(access: SensitiveNotificationAccess, remembered: String?, allowed: String? = nil, main: String?)
        -> State
    {
        switch access {
        case .allowed: return .allowed
        case .notNeeded: return .notNeeded
        case .notAllowed, .unavailable:
            if access == .unavailable, let allowed, allowed == main { return .allowed }
            if let remembered, remembered == main { return .remembered }
            return access == .notAllowed ? .notAllowed : .unknown
        }
    }

    static func detail(_ state: State) -> String {
        switch state {
        case .allowed: ""
        case .remembered: L10n.render("폰을 USB로 연결하거나, 같은 Wi-Fi에서 폰의 무선 디버깅을 켜면 허용해요.")
        case .notAllowed: L10n.render("Android가 인증번호 알림을 가려서 보내고 있어요.")
        case .unknown, .notNeeded: L10n.render("Android 15부터는 허용해야 인증번호 알림 내용이 보여요.")
        }
    }

    static func notice(authority: Bool, seen: String?, closed: String?, state: State) -> State? {
        guard authority, state != .allowed, state != .notNeeded, let seen, seen != closed else { return nil }
        return state
    }

    static func hiddenKey(_ rows: [AndroidNotificationSnapshot]) -> String? {
        rows.filter { $0.hiddenByAndroid == true }
            .max { ($0.postedAtEpochMilliseconds, $0.id) < ($1.postedAtEpochMilliseconds, $1.id) }
            .map { $0.id + "|" + $0.seenRevision }
    }

    static func openSettings() {
        SettingsNavigator.open(location: SettingsLocation(page: .notifications, itemID: settingsItemID))
    }

    func observe(rows: [AndroidNotificationSnapshot]) {
        guard let main = service.mainDeviceID, let key = Self.hiddenKey(rows), access != .notNeeded else { return }
        if access == .allowed {
            guard recheckedKey != key else { return }
            recheckedKey = key
            Task {
                await refresh()
                if access != .allowed { observe(rows: rows) }
            }
            return
        }
        if allowedPhone == main { setAllowed(nil) }
        guard hiddenSeen[main] != key else { return }
        hiddenSeen[main] = key
        defaults.set(hiddenSeen, forKey: Self.hiddenSeenKey)
    }

    func closeNotice() {
        guard let main = service.mainDeviceID, let seen = hiddenSeen[main] else { return }
        noticeClosed[main] = seen
        defaults.set(noticeClosed, forKey: Self.noticeClosedKey)
    }

    func cancelRemembered() {
        forget()
        closeNotice()
    }

    static func forgets(remembered: String?, phone: Phone) -> Bool {
        guard let remembered else { return false }
        return phone.loaded && phone.id != remembered
    }

    func watch(_ active: Bool) {
        readers = max(0, readers + (active ? 1 : -1))
        if active { Task { await refresh() } }
    }

    func refresh() async {
        _ = await run(allow: false)
    }

    func allow() async {
        guard service.preferences.isAuthority else {
            error = ProductError.remote("permission")
            return
        }
        guard let target = service.mainDeviceID else {
            error = ProductError.changedDevice
            return
        }
        guard service.sensitiveNotificationRoute != nil else {
            remember(target)
            return
        }
        switch await run(allow: true) {
        case .done(.unavailable): remember(target)
        case .done(.allowed):
            forget()
            await refreshed()
        case .done(let value):
            forget()
            if value == .notAllowed { error = Refused() }
        case .refused: if rememberedPhone == target { forget() }
        case .failed, .busy: break
        }
    }

    private func routeChanged() {
        if Self.forgets(remembered: rememberedPhone, phone: phone()) { forget() }
        let route = service.sensitiveNotificationRoute
        guard seenEpoch != service.identityEpoch || seenRoute != route else { return }
        seenEpoch = service.identityEpoch
        seenRoute = route
        access = .unavailable
        error = nil
        if rememberedReady { Task { await runRemembered() } } else if readers > 0 { Task { await refresh() } }
    }

    private var rememberedReady: Bool {
        guard let rememberedPhone, rememberedPhone == service.mainDeviceID else { return false }
        return service.sensitiveNotificationRoute != nil
    }

    private func runRemembered() async {
        guard rememberedReady else { return }
        guard !isWorking else {
            rememberedPending = true
            return
        }
        switch await run(allow: true) {
        case .done(.allowed):
            forget()
            await announce(L10n.render("이제 인증번호 알림도 내용이 보여요."))
            await refreshed()
        case .done(.unavailable), .failed, .busy: break
        case .done, .refused: forget()
        }
    }

    private func run(allow: Bool) async -> Outcome {
        guard !isWorking else {
            if allow { allowPending = service.mainDeviceID } else { readPending = true }
            return .busy
        }
        seenEpoch = service.identityEpoch
        seenRoute = service.sensitiveNotificationRoute
        isWorking = true
        error = nil
        rememberedPending = !allow
        defer {
            isWorking = false
            let pendingAllow = allowPending
            allowPending = nil
            if let pendingAllow, pendingAllow == service.mainDeviceID {
                readPending = false
                Task { await self.allow() }
            } else if rememberedPending, rememberedReady {
                Task { await runRemembered() }
            } else if readPending {
                readPending = false
                Task { await refresh() }
            }
        }
        let epoch = service.identityEpoch
        do {
            let value =
                try await allow && access == .allowed
                ? service.reconnectNotificationListener()
                : service.sensitiveNotificationAccess(allow: allow)
            guard epoch == service.identityEpoch else { return .failed }
            access = value
            confirm(value)
            return .done(value)
        } catch {
            guard epoch == service.identityEpoch else { return .failed }
            access = .unavailable
            self.error = error
            return Self.isRefusal(error) ? .refused : .failed
        }
    }

    static func isRefusal(_ error: Error) -> Bool {
        switch error {
        case CompanionBridgeError.commandRejected: true
        case CommandRunnerError.commandFailed(_, _, let message):
            !message.allSatisfy(\.isWhitespace)
                && !message.split(whereSeparator: \.isNewline).contains { line in
                    ["adb: ", "error: ", "cmd: "].contains { line.hasPrefix($0) }
                }
        default: false
        }
    }

    private func confirm(_ value: SensitiveNotificationAccess) {
        guard let main = service.mainDeviceID else { return }
        switch value {
        case .allowed:
            setAllowed(main)
            if hiddenSeen.removeValue(forKey: main) != nil { defaults.set(hiddenSeen, forKey: Self.hiddenSeenKey) }
            if noticeClosed.removeValue(forKey: main) != nil {
                defaults.set(noticeClosed, forKey: Self.noticeClosedKey)
            }
        case .notAllowed:
            if allowedPhone == main { setAllowed(nil) }
        case .notNeeded, .unavailable:
            break
        }
    }

    private func setAllowed(_ device: String?) {
        allowedPhone = device
        if let device {
            defaults.set(device, forKey: Self.allowedKey)
        } else {
            defaults.removeObject(forKey: Self.allowedKey)
        }
    }

    private func remember(_ device: String) {
        rememberedPhone = device
        defaults.set(device, forKey: Self.rememberedKey)
    }

    private func forget() {
        rememberedPhone = nil
        defaults.removeObject(forKey: Self.rememberedKey)
    }
}
