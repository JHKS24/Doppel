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

    @Published private(set) var access: SensitiveNotificationAccess = .unavailable
    @Published private(set) var rememberedPhone: String?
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
    private var allowPending = false

    private enum Outcome: Equatable {
        case busy, failed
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

    var state: State { Self.state(access: access, remembered: rememberedPhone, main: service.mainDeviceID) }

    static func state(access: SensitiveNotificationAccess, remembered: String?, main: String?) -> State {
        switch access {
        case .allowed: return .allowed
        case .notNeeded: return .notNeeded
        case .notAllowed, .unavailable:
            if let remembered, remembered == main { return .remembered }
            return access == .notAllowed ? .notAllowed : .unknown
        }
    }

    static func detail(_ state: State) -> String {
        switch state {
        case .allowed: L10n.render("허용했어요.")
        case .remembered: L10n.render("폰이 USB나 같은 Wi-Fi로 연결되면 허용해요.")
        case .notAllowed: L10n.render("Android가 인증번호 알림을 가려서 보내고 있어요.")
        case .unknown, .notNeeded: L10n.render("Android 15부터는 허용해야 인증번호 알림 내용이 보여요.")
        }
    }

    static func notice(authority: Bool, rows: [AndroidNotificationSnapshot], state: State) -> State? {
        guard authority, state != .allowed, state != .notNeeded, rows.contains(where: { $0.hiddenByAndroid == true })
        else {
            return nil
        }
        return state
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
        case .done, .failed: forget()
        case .busy: break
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
        guard rememberedReady, let target = rememberedPhone, !isWorking else { return }
        forget()
        switch await run(allow: true) {
        case .done(.allowed):
            await announce(L10n.render("이제 인증번호 알림도 내용이 보여요."))
            await refreshed()
        case .done(.unavailable), .busy: remember(target)
        case .done, .failed: break
        }
    }

    private func run(allow: Bool) async -> Outcome {
        guard !isWorking else {
            if allow { allowPending = true } else { readPending = true }
            return .busy
        }
        seenEpoch = service.identityEpoch
        seenRoute = service.sensitiveNotificationRoute
        isWorking = true
        error = nil
        defer {
            isWorking = false
            if allowPending {
                allowPending = false
                readPending = false
                Task { await self.allow() }
            } else if rememberedReady {
                Task { await runRemembered() }
            } else if readPending {
                readPending = false
                Task { await refresh() }
            }
        }
        do {
            let value = try await service.sensitiveNotificationAccess(allow: allow)
            access = value
            return .done(value)
        } catch {
            access = .unavailable
            self.error = error
            return .failed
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
