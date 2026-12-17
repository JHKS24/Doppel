import AndroidRelayCore
import Foundation

enum SettingsPhonePermissionState: Equatable {
    case allowed, needsReview, unknown, disconnected
    init(connected: Bool, available: Bool?) {
        guard connected else {
            self = .disconnected
            return
        }
        switch available {
        case true: self = .allowed
        case false: self = .needsReview
        case nil: self = .unknown
        }
    }
    var title: String {
        switch self {
        case .allowed: L10n.render("허용됨")
        case .needsReview: L10n.render("확인 필요")
        case .unknown: L10n.render("확인할 수 없음")
        case .disconnected: L10n.render("연결 후 확인")
        }
    }
}
