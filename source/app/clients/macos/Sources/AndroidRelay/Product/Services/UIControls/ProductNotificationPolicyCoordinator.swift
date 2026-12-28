import AndroidRelayCore
import Combine
import Foundation

@MainActor final class ProductNotificationPolicyCoordinator: NotificationPolicyPort {
    private let retention: NotificationRetentionController?
    var policyTarget: NotificationPolicyTarget? { retention?.policyTarget }
    var retentionController: NotificationRetentionController? { retention }
    private var retentionChanges: AnyCancellable?
    private var serviceChanges: AnyCancellable?
    private var identityChanges: AnyCancellable?
    private var synchronizesAfterReconciling = false
    private let capability: (String) -> NotificationReadCapability
    private let setAutomaticRead: (Bool, String) -> Void
    private let setNotificationEnabled: (Bool, String) -> Void

    convenience init(collections: ProductCollections) {
        self.init(
            capability: { collections.notificationReadCapability(for: $0) },
            setAutomaticRead: { collections.setAutomaticRead($0, for: $1) },
            setNotificationEnabled: { collections.setNotificationEnabled($0, for: $1) })
    }

    convenience init(
        collections: ProductCollections, service: ProductService,
        archive: NotificationArchiveStore = .init()
    ) {
        let retention = NotificationRetentionController(
            archive: archive,
            selectedDevice: { [weak service] in service?.mainDeviceID },
            authority: { [weak service] in service?.notificationRetentionAuthority },
            knownPackage: { [weak collections] package, profile in
                guard let collections else { return false }
                return collections.applications.contains { $0.packageName == package }
                    || collections.notifications.contains {
                        $0.packageName == package && $0.sourceProfileID == profile && $0.sourceIsCurrentProfile == true
                    }
            },
            policyRevision: { [weak service] in service?.status?.notificationPolicyRevision
            },
            preparePackageInventory: { [weak collections] in
                await collections?.apps(loadIcons: false)
            },
            request: { [weak service] action, parameters, device, requestID in
                guard let service else { throw ProductError.notConnected }
                let feature: ProductFeature? =
                    action == "notificationRetainedList" || action == "notificationRetainedAck" ? .notifications : nil
                let value: V2JSONValue = try await service.request(
                    action, parameters: parameters,
                    feature: feature, target: device, requestID: requestID ?? UUID().uuidString.lowercased())
                return try JSONEncoder().encode(value)
            },
            deliveryEnabled: { [weak collections] source in
                collections?.retainedDeliveryEnabled(source) == true
            },
            bannersAllowed: { [weak collections] in
                await collections?.permitsBanners() == true
            },
            deliver: { [weak collections] row, previous, first in
                guard let collections else { return .unavailable }
                return await collections.deliverRetainedNotification(row, previousHash: previous, first: first)
            }, moved: { [weak collections] rows, device in collections?.receiveMoved(rows, device: device) })
        self.init(
            capability: { collections.notificationReadCapability(for: $0) },
            setAutomaticRead: { collections.setAutomaticRead($0, for: $1) },
            setNotificationEnabled: { collections.setNotificationEnabled($0, for: $1) }, retention: retention)
        retentionChanges = retention.$rows.combineLatest(retention.$observedProfile.removeDuplicates())
            .sink { [weak collections] rows, profile in collections?.applyRetainedNotifications(rows, profile: profile)
            }
        identityChanges = service.identityChanges.sink { [weak retention] in
            Task { @MainActor [weak retention] in await retention?.synchronize() }
        }
        serviceChanges = service.$status.combineLatest(service.$activeTransport).map {
            [weak service] snapshot, transport in
            service?.notificationRetentionAuthority(status: snapshot, transport: transport)
        }.removeDuplicates().sink { [weak retention, weak collections] owner in
            if owner?.notificationPermission == false { collections?.revokeRetainedNotificationDelivery() }
            retention?.contextChanged(observedAuthority: owner)
            Task { @MainActor [weak retention] in await retention?.synchronize() }
        }
    }

    init(
        capability: @escaping (String) -> NotificationReadCapability,
        setAutomaticRead: @escaping (Bool, String) -> Void,
        setNotificationEnabled: @escaping (Bool, String) -> Void, retention: NotificationRetentionController? = nil
    ) {
        self.retention = retention
        self.capability = capability
        self.setAutomaticRead = setAutomaticRead
        self.setNotificationEnabled = setNotificationEnabled
    }

    func readCapability(packageName: String) async -> NotificationReadCapability {
        capability(packageName)
    }

    func quiesce(device: String) async throws {
        guard let retention else { throw V2Error.invalid }
        try await retention.quiesce(device: device)
    }
    func removeDerivedData(device: String) async throws -> Int {
        guard let retention else { throw V2Error.invalid }
        return try await retention.removeDerivedData(device: device)
    }
    func resumeAfterPairing(device: String) async throws {
        guard let retention else { throw V2Error.invalid }
        try await retention.resumeAfterPairing(device: device)
    }

    func reconcile(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult {
        await apply(policy, reconciling: true)
    }
    func finishReconciling() async {
        guard synchronizesAfterReconciling else { return }
        synchronizesAfterReconciling = false
        await retention?.synchronize()
    }
    func apply(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult {
        await apply(policy, reconciling: false)
    }
    func applyDestination(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult {
        await apply(policy, reconciling: false, preservingAutoRead: true)
    }
    private func apply(_ policy: NotificationAppPolicy, reconciling: Bool, preservingAutoRead: Bool = false) async
        -> NotificationPolicyApplyResult
    {
        guard AndroidPackageName.isNotificationSource(policy.packageName) else {
            return .blocked(L10n.render("앱 정보가 잘못됐어요"))
        }
        if policy.destination == .macOnlyWhileConnected {
            return .blocked(L10n.render("이 연결 전용 정책은 지원하지 않아요"))
        }
        func acceptsAutomaticRead() -> Bool {
            reconciling || preservingAutoRead || capability(policy.packageName) == .markAsRead
        }
        if policy.destination == .both && policy.autoRead && !acceptsAutomaticRead() {
            return .blocked(L10n.render("앱이 의미가 확인된 읽음 동작을 제공하지 않아요"))
        }
        if policy.destination == .phoneOnly {
            setAutomaticRead(false, policy.packageName)
            setNotificationEnabled(false, policy.packageName)
        }
        if let retention {
            do {
                try await retention.apply(
                    package: policy.packageName, mode: policy.destination.rawValue, reconciling: reconciling)
            } catch ProductError.notConnected {
                if policy.destination == .both || policy.destination == .macOnly {
                    setNotificationEnabled(true, policy.packageName)
                }
                return .pending
            } catch ProductError.remote("storageFull") {
                return .blocked(L10n.render("폰의 알림 보관 공간이 가득 찼어요. 옮겨 온 알림을 지우면 다시 받아요"))
            } catch {
                return .blocked(L10n.render("알림 정책을 적용하지 못했어요. 연결과 폰 권한을 확인해 주세요"))
            }
        }
        switch policy.destination {
        case .phoneOnly:
            return .applied
        case .both:
            guard !policy.autoRead || acceptsAutomaticRead() else {
                return .blocked(L10n.render("앱이 의미가 확인된 읽음 동작을 제공하지 않아요"))
            }
            setNotificationEnabled(true, policy.packageName)
            setAutomaticRead(policy.autoRead, policy.packageName)
            return policy.autoRead && capability(policy.packageName) == .unknown ? .pending : .applied
        case .macOnly:
            guard let retention else { return .blocked(L10n.render("Mac 보존 확인 후 폰에서 옮기는 기능이 아직 완료되지 않았어요")) }
            setAutomaticRead(false, policy.packageName)
            setNotificationEnabled(true, policy.packageName)
            if reconciling { synchronizesAfterReconciling = true } else { await retention.synchronize() }
            return .applied
        case .macOnlyWhileConnected:
            return .blocked(L10n.render("이 연결 전용 정책은 지원하지 않아요"))
        }
    }
}
