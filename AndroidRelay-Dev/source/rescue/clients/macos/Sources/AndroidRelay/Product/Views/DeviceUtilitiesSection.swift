import AndroidRelayCore
import SwiftUI

enum PhoneRequestIssue: Equatable {
    case busy, expired

    init?(_ error: Error) {
        switch error {
        case ProductError.remote("busy"), V2Error.busy, GatewayError.rejected(.busy): self = .busy
        case ProductError.remote("expired"), V2Error.expired, GatewayError.rejected(.expired): self = .expired
        default: return nil
        }
    }

    var message: String {
        switch self {
        case .busy: L10n.render("폰이 다른 요청을 처리하고 있어요. 잠시 뒤 다시 시도해 주세요.")
        case .expired: L10n.render("요청 시간이 지나 처리하지 못했어요. 다시 시도해 주세요.")
        }
    }
}
