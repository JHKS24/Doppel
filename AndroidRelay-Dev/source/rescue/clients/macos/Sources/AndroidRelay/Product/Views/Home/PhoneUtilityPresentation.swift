import AndroidRelayCore
import Foundation

struct FindPhonePresentation: Equatable {
    let soundActive: Bool
    let vibrationActive: Bool
    let nextExpiry: Int64?
    let requested: Bool

    init(state: ProductFindPhoneState?, nowMilliseconds: Int64) {
        requested = state?.active == true && state?.state == "requested"
        guard let state, state.active else {
            soundActive = false
            vibrationActive = false
            nextExpiry = nil
            return
        }
        let legacy = state.soundActive == nil && state.vibrationActive == nil
        let soundUntil = state.soundExpiresAt ?? state.expiresAt
        let vibrationUntil = state.vibrationExpiresAt ?? state.expiresAt
        soundActive = !requested && (state.soundActive ?? legacy) && soundUntil > nowMilliseconds
        vibrationActive = (state.vibrationActive ?? false) && vibrationUntil > nowMilliseconds
        nextExpiry = [soundActive ? soundUntil : nil, vibrationActive ? vibrationUntil : nil].compactMap { $0 }.min()
    }

    var active: Bool { soundActive || vibrationActive }
    var stoppable: Bool { active || requested }

    var status: String? {
        switch (soundActive, vibrationActive) {
        case (true, true): L10n.render("소리와 진동을 울리는 중")
        case (true, false): L10n.render("소리를 울리는 중")
        case (false, true): L10n.render("진동을 울리는 중")
        case (false, false): requested ? L10n.render("폰에 울리기를 요청했어요") : nil
        }
    }

    static func title(_ mode: PhoneUtilities.FindMode) -> String {
        switch mode {
        case .sound: L10n.render("소리")
        case .vibration: L10n.render("진동")
        case .both: L10n.render("소리와 진동")
        }
    }
}

enum DndPresentation: Equatable {
    case granted(mode: String, actual: String)
    case needsAccess
    case unknown(String?)

    init(state: ProductDndState?, legacy: String?) {
        if let state {
            self = state.granted ? .granted(mode: state.mode, actual: state.actual) : .needsAccess
        } else {
            self = .unknown(legacy)
        }
    }

    var canChange: Bool { if case .granted = self { true } else { false } }

    var isOn: Bool { MenuBarDndMode.isHighlighted(actual) }

    var actual: String? {
        switch self {
        case .granted(_, let actual): actual
        case .needsAccess: nil
        case .unknown(let legacy): legacy
        }
    }

    var subtitle: String {
        switch self {
        case .needsAccess: L10n.render("권한 필요")
        case .granted, .unknown: actual.flatMap(MenuBarDndMode.init(rawValue:))?.title ?? L10n.render("확인할 수 없음")
        }
    }

    static func title(_ mode: PhoneUtilities.DndMode) -> String {
        MenuBarDndMode(rawValue: mode.rawValue)?.title ?? L10n.render("확인할 수 없음")
    }
}
