import AndroidRelayCore
import SwiftUI

enum FeatureOffReason: Equatable {
    case macOff, phoneOff, phonePermission, primaryMac
    case notificationService(NotificationHealthIssue)

    static func resolve(
        macPermits: Bool, phonePolicyOn: Bool, phoneReady: Bool, notificationStatus: ProductStatus? = nil
    ) -> Self {
        if !macPermits { return .macOff }
        if !phonePolicyOn { return .phoneOff }
        if !phoneReady, let notificationStatus, notificationStatus.notificationAccessGranted != false {
            return .notificationService(
                NotificationHealthIssue.interruption(notificationStatus.notificationListenerHealth) ?? .phoneReadFailed)
        }
        if !phoneReady { return .phonePermission }
        return .macOff
    }

    func title(_ feature: ProductFeature) -> String {
        switch self {
        case .macOff:
            switch feature {
            case .photos: L10n.render("Mac에서 사진 공유가 꺼져 있어요")
            case .files: L10n.render("Mac에서 파일 공유가 꺼져 있어요")
            case .calls: L10n.render("Mac에서 전화 기능이 꺼져 있어요")
            case .messages: L10n.render("Mac에서 문자 기능이 꺼져 있어요")
            default: L10n.render("\(feature.title) 기능이 꺼져 있어요")
            }
        case .phoneOff: L10n.render("폰에서 \(feature.title) 기능이 꺼져 있어요")
        case .phonePermission: L10n.render("폰에서 권한을 확인하세요")
        case .primaryMac: L10n.render("기본 Mac 필요")
        case .notificationService: L10n.render("알림을 사용할 수 없어요")
        }
    }

    var detail: String {
        switch self {
        case .macOff: L10n.render("Mac에서 꺼져 있어요.")
        case .phoneOff: L10n.render("폰 앱의 기능 탭에서 켜 주세요.")
        case .phonePermission: L10n.render("폰에서 권한을 허용해 주세요.")
        case .primaryMac: L10n.render("폰에서 이 Mac을 기본 Mac으로 선택해 주세요.")
        case .notificationService(let issue): issue.message
        }
    }

    var pageDetail: String? {
        switch self {
        case .phoneOff, .notificationService, .primaryMac: detail
        case .macOff, .phonePermission: nil
        }
    }

    func homeDetail(_ feature: ProductFeature) -> String {
        guard self == .phoneOff else { return detail }
        switch feature {
        case .calls: return L10n.render("폰 앱의 설정 > Mac에서 쓰는 기능에서 전화와 연락처를 켜 주세요.")
        case .notifications: return L10n.render("폰 앱의 설정 > Mac에서 쓰는 기능에서 알림을 켜 주세요.")
        case .photos: return L10n.render("폰 앱의 설정 > Mac에서 쓰는 기능에서 사진을 켜 주세요.")
        default: return detail
        }
    }

    func help(_ feature: ProductFeature) -> String {
        title(feature) + (pageDetail.map { ". " + $0 } ?? "")
    }
}

extension ProductService {
    func featureOffReason(_ feature: ProductFeature) -> FeatureOffReason? {
        guard isConnected, !allows(feature) else { return nil }
        if feature == .clipboard, preferences.policy.permits(feature), status?.isPrimaryMac == false {
            return .primaryMac
        }
        let ready: Bool =
            switch feature {
            case .messages: status?.messagesReady == true
            case .notifications: status?.notificationsReady == true
            default: true
            }
        return FeatureOffReason.resolve(
            macPermits: preferences.policy.permits(feature),
            phonePolicyOn: status?.policy[feature.rawValue] == true, phoneReady: ready,
            notificationStatus: feature == .notifications ? status : nil)
    }
}

extension ProductService {
    func blockedHelp(_ feature: ProductFeature) -> String? {
        if allows(feature) { return nil }
        return isConnected ? featureOffReason(feature)?.help(feature) : PhoneControlNeed.offline.reason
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

struct PhonePermissionOpenButton: View {
    let service: ProductService
    let permission: PhonePermission
    var prominent = true
    @State private var message: String?
    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            Button(L10n.render("폰에 권한 요청")) {
                Task {
                    message = PermissionRepairPresentation.message(
                        await service.openPhonePermissionSettings(permission))
                }
            }.buttonStyle(RelayActionButtonStyle(prominent: prominent))
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct FeatureOffActions: View {
    @ObservedObject var service: ProductService
    let feature: ProductFeature
    var prominent = true
    var body: some View {
        switch service.featureOffReason(feature) {
        case .phoneOff, .notificationService, .primaryMac:
            EmptyView()
        case .phonePermission:
            if let permission = feature.phonePermission {
                PhonePermissionOpenButton(service: service, permission: permission, prominent: prominent)
            }
        case .macOff, nil:
            Button(L10n.render("기능 켜기")) {
                let preferences = service.preferences
                if preferences.canEdit, !preferences.policy.permits(feature) {
                    preferences.set(feature, enabled: true)
                } else {
                    SettingsNavigator.open(feature: feature)
                }
            }.buttonStyle(RelayActionButtonStyle(prominent: prominent))
        }
    }
}
