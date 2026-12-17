import AndroidRelayCore
import SwiftUI

enum FeatureOffReason: Equatable {
    case macOff, phoneOff, phonePermission

    static func resolve(macPermits: Bool, phonePolicyOn: Bool, phoneReady: Bool) -> Self {
        if !macPermits { return .macOff }
        if !phonePolicyOn { return .phoneOff }
        if !phoneReady { return .phonePermission }
        return .macOff
    }

    var detail: String {
        switch self {
        case .macOff: L10n.render("Mac에서 꺼져 있어요.")
        case .phoneOff: L10n.render("폰 앱의 기능 탭에서 켜 주세요.")
        case .phonePermission: L10n.render("폰에서 권한을 허용해 주세요.")
        }
    }
}

extension ProductService {
    func featureOffReason(_ feature: ProductFeature) -> FeatureOffReason? {
        guard isConnected, !allows(feature) else { return nil }
        let ready: Bool =
            switch feature {
            case .messages: status?.messagesReady == true
            case .notifications: status?.notificationsReady == true
            default: true
            }
        return FeatureOffReason.resolve(
            macPermits: preferences.policy.permits(feature),
            phonePolicyOn: status?.policy[feature.rawValue] == true, phoneReady: ready)
    }
}

extension ProductFeature {
    var phonePermission: PhonePermission? {
        switch self {
        case .notifications: .notifications
        case .messages: .messages
        case .calls: .calls
        default: nil
        }
    }
}

struct FeatureOffActions: View {
    @ObservedObject var service: ProductService
    let feature: ProductFeature
    @State private var message: String?
    var body: some View {
        switch service.featureOffReason(feature) {
        case .phoneOff:
            EmptyView()
        case .phonePermission:
            if let permission = feature.phonePermission {
                VStack(spacing: RelayMetrics.Spacing.m) {
                    Button(L10n.render("폰에서 권한 설정 열기")) {
                        Task {
                            message = PermissionRepairPresentation.message(
                                await service.openPhonePermissionSettings(permission))
                        }
                    }
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                }
            }
        case .macOff, nil:
            Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: feature) }
        }
    }
}
