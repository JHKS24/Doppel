import AndroidRelayCore
import Foundation

extension CallHistoryPayload.Direction {
    var label: String {
        switch self {
        case .incoming: L10n.render("수신")
        case .outgoing: L10n.render("발신")
        case .missed: L10n.render("부재중")
        case .rejected: L10n.render("거절")
        case .unknown: L10n.render("기타")
        }
    }

    var systemImage: String {
        switch self {
        case .incoming: "phone.arrow.down.left"
        case .outgoing: "phone.arrow.up.right"
        case .missed, .rejected: "phone.down.fill"
        case .unknown: "phone"
        }
    }
}
import Combine
