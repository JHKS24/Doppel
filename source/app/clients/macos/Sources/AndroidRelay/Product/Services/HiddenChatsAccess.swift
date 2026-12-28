import AndroidRelayCore
import Combine
import Foundation

@MainActor final class HiddenChatsAccess: ObservableObject {
    enum Notice: Equatable { case connect, refused }

    @Published private(set) var notice: Notice?
    private let service: ProductService
    private let wanted: @MainActor (ProductStatus?, Bool) -> Bool
    private let request: @MainActor (ProductService) async throws -> SensitiveNotificationAccess
    private let refreshed: () async -> Void
    private var tried: String?
    private var attempt: Task<Void, Never>?
    private var subscription: AnyCancellable?

    init(
        service: ProductService, wanted: @escaping @MainActor (ProductStatus?, Bool) -> Bool = HiddenChatsAccess.wanted,
        request: @escaping @MainActor (ProductService) async throws -> SensitiveNotificationAccess = {
            try await $0.allowHiddenChats()
        },
        refreshed: @escaping () async -> Void
    ) {
        self.service = service
        self.wanted = wanted
        self.request = request
        self.refreshed = refreshed
        subscription = Publishers.CombineLatest4(
            service.connection.$devices, service.connection.$selectedDeviceID,
            service.connection.$devicesAreStale, service.$identityEpoch
        )
        .map { _, _, _, _ in () }
        .merge(with: service.$status.map { _ in () }, service.preferences.$policy.map { _ in () })
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.update() }
    }

    static func wanted(_ status: ProductStatus?, messagesOn: Bool) -> Bool {
        guard messagesOn, let status else { return false }
        return status.chats == "hidden" && status.messagesReady && status.policy["messages"] == true
    }

    static func readsWanted(_ status: ProductStatus?, messagesOn: Bool) -> Bool {
        guard messagesOn, let status else { return false }
        return status.messageReads == "off" && status.messagesReady && status.policy["messages"] == true
    }

    func retry() {
        tried = nil
        update()
    }

    private func update() {
        let messagesOn = service.preferences.isAuthority && service.preferences.policy.permits(.messages)
        guard wanted(service.status, messagesOn) else {
            tried = nil
            show(nil)
            return
        }
        guard let main = service.mainDeviceID, let route = service.sensitiveNotificationRoute else {
            tried = nil
            show(.connect)
            return
        }
        let key = "\(main)|\(route)|\(service.identityEpoch)"
        guard tried != key else { return }
        tried = key
        show(nil)
        attempt?.cancel()
        attempt = Task { await allow(key) }
    }

    private func allow(_ key: String) async {
        let result: Result<SensitiveNotificationAccess, Error>
        do { result = .success(try await request(service)) } catch { result = .failure(error) }
        guard !Task.isCancelled, tried == key else { return }
        switch result {
        case .success(.allowed), .success(.notNeeded): await refreshed()
        case .success(.unavailable):
            tried = nil
            show(.connect)
        case .success(.notAllowed), .failure(CompanionBridgeError.commandRejected): show(.refused)
        case .failure: tried = nil
        }
    }

    private func show(_ value: Notice?) {
        if notice != value { notice = value }
    }
}
