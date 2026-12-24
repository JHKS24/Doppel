import AndroidRelayCore
import Combine
import Foundation

struct FindPhonePresentation: Equatable {
    let soundActive: Bool
    let vibrationActive: Bool
    let nextExpiry: Int64?
    let requested: Bool

    init(state: ProductFindPhoneState?, nowMilliseconds: Int64, phoneClockOffset: Int64? = nil) {
        guard let state, state.active else {
            requested = false
            soundActive = false
            vibrationActive = false
            nextExpiry = nil
            return
        }
        func expiry(_ milliseconds: Int64) -> Int64 {
            ClipboardClockCalibration.macMilliseconds(milliseconds, offset: phoneClockOffset) ?? milliseconds
        }
        let until = expiry(state.expiresAt)
        requested = state.state == "requested" && until > nowMilliseconds
        let legacy = state.soundActive == nil && state.vibrationActive == nil
        let soundUntil = state.soundExpiresAt.map(expiry) ?? until
        let vibrationUntil = state.vibrationExpiresAt.map(expiry) ?? until
        soundActive = !requested && (state.soundActive ?? legacy) && soundUntil > nowMilliseconds
        vibrationActive = (state.vibrationActive ?? false) && vibrationUntil > nowMilliseconds
        nextExpiry = [soundActive ? soundUntil : nil, vibrationActive ? vibrationUntil : nil, requested ? until : nil]
            .compactMap { $0 }.min()
    }

    @MainActor func refreshAtExpiry(_ utilities: PhoneUtilities) async {
        guard let nextExpiry else { return }
        let expiry = Date(timeIntervalSince1970: Double(nextExpiry) / 1_000)
        do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
        if !Task.isCancelled { utilities.objectWillChange.send() }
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
    func isChecked(_ value: PhoneUtilities.DndMode) -> Bool { actual == value.rawValue }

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

    static var heldByPhone: String { L10n.render("폰에서 켠 방해 금지는 폰에서 꺼 주세요.") }

    static func title(_ mode: PhoneUtilities.DndMode) -> String {
        MenuBarDndMode(rawValue: mode.rawValue)?.title ?? L10n.render("확인할 수 없음")
    }
}
