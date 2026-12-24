import AndroidRelayCore
import Foundation

@MainActor struct ConnectionBulkEnableFeature: BulkEnableFeature {
    let preferences: ProductPreferences
    let id = "connection"
    var title: String { L10n.render("연결") }

    func enable() async -> BulkFeatureOutcome {
        if !preferences.policy.connectionPermitted { preferences.setConnection(enabled: true) }
        return preferences.policy.connectionPermitted ? .enabled : .blocked(L10n.render("설정을 저장하지 못했어요"))
    }
}

@MainActor struct ProductFeatureBulkEnableFeature: BulkEnableFeature {
    let feature: ProductFeature
    let preferences: ProductPreferences
    let service: ProductService
    var macNotificationsReady: () -> Bool? = { nil }
    var id: String { "feature." + feature.rawValue }
    var title: String { feature.title }

    func enable() async -> BulkFeatureOutcome {
        if !preferences.policy.permits(feature) { preferences.set(feature, enabled: true) }
        guard preferences.policy.permits(feature) else {
            return .blocked(L10n.render("설정을 저장하지 못했어요"))
        }
        let readiness = ProductFeatureReadiness.state(
            feature, macEnabled: true, connected: service.isConnected,
            status: service.readinessStatus, macNotificationsReady: macNotificationsReady())
        if readiness == .phoneDisabled {
            return .permissionRequired(L10n.render("폰에서 이 기능을 허용해 주세요"))
        }
        if readiness == .ready { return .enabled }
        guard readiness == .phonePermissionRequired else { return .pending }
        switch feature {
        case .notifications:
            return .permissionRequired(L10n.render("폰의 알림 접근 권한을 허용해 주세요"))
        case .messages:
            return .permissionRequired(L10n.render("폰의 문자 권한을 허용해 주세요"))
        case .calls:
            return .permissionRequired(L10n.render("폰의 통화 권한을 허용해 주세요"))
        default: return .permissionRequired(L10n.render("폰에서 이 기능을 허용해 주세요"))
        }
    }
}

@MainActor enum ProductBulkEnableFeatures {
    static func make(
        preferences: ProductPreferences, service: ProductService,
        macNotificationsReady: @escaping () -> Bool? = { nil }
    ) -> [any BulkEnableFeature] {
        [ConnectionBulkEnableFeature(preferences: preferences)]
            + ProductFeature.allCases.filter { !preferences.turnedOff.contains($0) }.map {
                ProductFeatureBulkEnableFeature(
                    feature: $0, preferences: preferences, service: service,
                    macNotificationsReady: macNotificationsReady)
            }
    }
}

@MainActor enum ProductPhoneFeatureEnable {
    static func enable(
        owner: PermissionRequestOwner, pairings: PairedDeviceStore,
        preferences: ProductPreferences, service: ProductService,
        authorized: @escaping @Sendable () -> Bool,
        macNotificationsReady: @escaping () -> Bool? = { nil }
    ) async throws -> PhoneFeatureEnableResult {
        guard authorized(), let device = pairings.main, device.cleanupPending != true,
            device.deviceID == owner.deviceID,
            let credentials = try? RelayPairingCredentials(device: device, commitFloor: { _ in }),
            credentials.pairingID == owner.pairingID,
            let selection = service.permissionRequestSelectionLease(owner)
        else { throw MacControlErrorCode.permissionDenied }
        let live = {
            guard authorized(), selection(), let current = pairings.main, current.deviceID == owner.deviceID,
                current.cleanupPending != true,
                let currentCredentials = try? RelayPairingCredentials(device: current, commitFloor: { _ in })
            else { return false }
            return currentCredentials.pairingID == credentials.pairingID && currentCredentials.psk == credentials.psk
        }
        let skipped = preferences.turnedOff
        let summary = await BulkFeatureEnabler.run(
            ProductBulkEnableFeatures.make(
                preferences: preferences, service: service,
                macNotificationsReady: macNotificationsReady), authorized: live)
        guard live() else { throw MacControlErrorCode.stale }
        return PhoneFeatureEnableResult(
            results: summary.results.map { result in
                let outcome: PhoneFeatureEnableResult.Outcome =
                    switch result.outcome {
                    case .enabled: .enabled
                    case .pending: .pending
                    case .blocked: .blocked
                    case .permissionRequired: .permissionRequired
                    }
                return .init(featureID: result.featureID, outcome: outcome)
            }
                + ProductFeature.allCases.filter(skipped.contains).map {
                    .init(featureID: "feature." + $0.rawValue, outcome: .pending)
                })
    }
}
