import AndroidRelayCore
import SwiftUI

enum PhoneMutePresentation {
    static func resolve(confirmedMuted: Bool?) -> (symbol: String, title: String, value: String) {
        switch confirmedMuted {
        case true?: ("speaker.slash.fill", L10n.render("폰 음소거 해제"), L10n.render("음소거됨"))
        case false?: ("speaker.wave.2.fill", L10n.render("폰 음소거"), L10n.render("소리 켜짐"))
        case nil: ("speaker.slash", L10n.render("폰 음소거 전환"), "")
        }
    }
}
