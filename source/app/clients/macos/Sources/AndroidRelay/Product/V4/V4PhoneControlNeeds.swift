import AndroidRelayCore
import SwiftUI

struct PhoneControlNeed: Equatable {
    enum Fix: Equatable {
        case reconnect, turnOnProtection, enableFeature, enablePhoneFeature, requestADBEnable, setUpADB, openScreen,
            retryCover
        case recheckADB
        case requestMirrorADBEnable
        case retryScreen
    }
    let reason: String
    let detail: String?
    let fix: Fix?

    var fixTitle: String? {
        switch fix {
        case .reconnect: L10n.render("다시 연결")
        case .turnOnProtection, .enableFeature, .enablePhoneFeature, .requestADBEnable, .requestMirrorADBEnable:
            L10n.render("켜기")
        case .setUpADB: L10n.render("연결 설정")
        case .openScreen: L10n.render("폰 화면 열기")
        case .retryCover: L10n.render("다시 시도")
        case .recheckADB: L10n.render("다시 확인")
        case .retryScreen: L10n.render("화면 연결 복구")
        case nil: nil
        }
    }

    static var verificationTimeout: PhoneControlNeed {
        PhoneControlNeed(
            reason: L10n.render("이전 ADB 서버를 확인할 수 없어요 (9100536)"),
            detail: L10n.render("ADB를 쓰는 앱을 종료한 뒤 다시 확인을 눌러 주세요. 계속되면 Mac을 재시동해 주세요."), fix: .recheckADB)
    }
    static var offline: PhoneControlNeed {
        PhoneControlNeed(reason: L10n.render("폰과 연결되어 있지 않아요"), detail: nil, fix: .reconnect)
    }
    static var serverConflict: PhoneControlNeed {
        PhoneControlNeed(
            reason: L10n.render("다른 ADB 서버가 이 포트를 사용하고 있어요"),
            detail: L10n.render("Android Studio처럼 ADB를 쓰는 다른 앱을 종료한 뒤 다시 확인을 눌러 주세요."), fix: .recheckADB)
    }
    static var debuggingPausedForApp: PhoneControlNeed {
        PhoneControlNeed(
            reason: L10n.render("폰에서 고른 앱을 쓰는 동안 디버깅을 꺼 뒀어요"),
            detail: L10n.render("폰에서 홈 화면으로 가면 다시 켜져요."), fix: nil)
    }
    static var ipv6Only: PhoneControlNeed {
        PhoneControlNeed(
            reason: L10n.render("이 네트워크의 ADB 주소는 IPv6예요"),
            detail: L10n.render("현재 연결은 IPv4가 필요해요."), fix: nil)
    }

    static func connection(serverConflict: Bool, ipv6Only: Bool, adbRoute: Bool) -> PhoneControlNeed? {
        if serverConflict { return .serverConflict }
        if ipv6Only && !adbRoute { return .ipv6Only }
        return nil
    }

    static func screenFeatureOff(macOn: Bool, canEnablePhone: Bool) -> PhoneControlNeed {
        if !macOn { return PhoneControlNeed(reason: L10n.render("화면 기능이 꺼져 있어요"), detail: nil, fix: .enableFeature) }
        return canEnablePhone
            ? PhoneControlNeed(
                reason: L10n.render("폰에서 화면 기능이 꺼져 있어요"),
                detail: L10n.render("‘켜기’를 누르면 폰에 화면 기능을 켜 달라고 요청해요."), fix: .enablePhoneFeature)
            : PhoneControlNeed(
                reason: L10n.render("폰에서 화면 기능이 꺼져 있어요"),
                detail: L10n.render("폰의 \(ProductName.app) 앱에서 설정 > Mac에서 쓰는 기능 > 폰 화면을 켜 주세요."), fix: nil)
    }

    static func adb(
        _ availability: ADBFeatureAvailability?, macFeatureOn: Bool = true, canEnablePhone: Bool = false,
        ipv6Only: Bool = false
    ) -> PhoneControlNeed? {
        guard case .unavailable(let reason, let action)? = availability else { return nil }
        if ipv6Only, reason == .reconnecting || reason == .phoneNotTrusted { return .ipv6Only }
        switch reason {
        case .notConnected: return offline
        case .debuggingPausedForApp: return .debuggingPausedForApp
        case .featureDisabled: return screenFeatureOff(macOn: macFeatureOn, canEnablePhone: canEnablePhone)
        case .wirelessDebuggingOff:
            return action == .requestEnable
                ? PhoneControlNeed(
                    reason: L10n.render("무선 디버깅이 꺼져 있어요"),
                    detail: L10n.render("‘켜기’를 누르면 폰에 무선 디버깅을 켜 달라고 요청해요."), fix: .requestADBEnable)
                : PhoneControlNeed(
                    reason: L10n.render("무선 디버깅이 꺼져 있어요"),
                    detail: L10n.render("폰의 개발자 옵션에서 무선 디버깅을 켜 주세요."), fix: .setUpADB)
        case .phoneNotTrusted:
            return PhoneControlNeed(
                reason: L10n.render("폰이 이 Mac의 디버깅을 허용하지 않았어요"),
                detail: L10n.render("다른 앱의 ADB 키를 처음 쓰면 Android가 다시 물어요. 폰에서 허용을 눌러 주세요."), fix: .setUpADB)
        case .serverConflict: return .serverConflict
        case .usbHeldElsewhere:
            return PhoneControlNeed(
                reason: L10n.render("다른 앱이 USB로 폰을 쓰고 있어요"),
                detail: L10n.render("폰을 쓰는 다른 앱을 닫거나 케이블을 다시 연결해 주세요."), fix: nil)
        case .reconnecting:
            if action == .connectPhone {
                return PhoneControlNeed(reason: L10n.render("폰을 USB로 연결해 주세요."), detail: nil, fix: nil)
            }
            return PhoneControlNeed(
                reason: L10n.render("화면 가리기 연결 대기"),
                detail: L10n.render("폰은 연결됐습니다. 화면을 가리려면 USB 또는 무선 디버깅 연결이 필요합니다."), fix: .recheckADB)
        case .wifiOff:
            return PhoneControlNeed(
                reason: L10n.render("폰의 Wi-Fi가 꺼져 있어요"),
                detail: L10n.render("폰과 Mac을 같은 Wi-Fi에 연결해 주세요."), fix: nil)
        case .settingsPermissionRequired:
            return PhoneControlNeed(
                reason: L10n.render("폰에서 승인이 필요해요"),
                detail: L10n.render("폰에 뜬 승인 안내를 확인해 주세요."), fix: nil)
        }
    }

    static func adbEnableFailure(
        _ reason: PhoneADBUserEnable.Reason?, macFeatureOn: Bool = true,
        canEnablePhone: Bool = false
    ) -> PhoneControlNeed {
        switch reason {
        case .phoneNotTrusted:
            return PhoneControlNeed(
                reason: L10n.render("폰이 이 Mac의 디버깅을 허용하지 않았어요"),
                detail: L10n.render("다른 앱의 ADB 키를 처음 쓰면 Android가 다시 물어요. 폰에서 허용을 눌러 주세요."), fix: .setUpADB)
        case .phoneHeld:
            return PhoneControlNeed(
                reason: L10n.render("폰에서 연결을 멈췄어요"),
                detail: L10n.render("폰이나 기기 카드에서 다시 연결한 뒤 ‘켜기’를 다시 눌러 주세요."), fix: nil)
        case .featureDisabled: return screenFeatureOff(macOn: macFeatureOn, canEnablePhone: canEnablePhone)
        case .wirelessDebuggingOff:
            return PhoneControlNeed(
                reason: L10n.render("폰에서 무선 디버깅을 다시 껐어요"),
                detail: L10n.render("끈 상태를 그대로 둬요. 켜려면 ‘켜기’를 다시 눌러 주세요."), fix: .requestADBEnable)
        case .wifiOff:
            return PhoneControlNeed(
                reason: L10n.render("폰의 Wi-Fi가 꺼져 있어요"),
                detail: L10n.render("폰의 Wi-Fi를 켜고 연결될 때까지 기다린 뒤 ‘켜기’를 다시 눌러 주세요."), fix: .requestADBEnable)
        case .phoneLocked:
            return PhoneControlNeed(
                reason: L10n.render("폰 잠금을 풀어 주세요"),
                detail: L10n.render("잠금을 푼 뒤 ‘켜기’를 다시 눌러 주세요."), fix: .requestADBEnable)
        case .settingsPermissionRequired:
            return PhoneControlNeed(
                reason: L10n.render("폰에서 개발자 설정 승인이 필요해요"),
                detail: L10n.render("폰의 개발자 옵션과 승인 안내를 확인해 주세요."), fix: .setUpADB)
        case .appInUse: return .debuggingPausedForApp
        case .authorityChanged:
            return PhoneControlNeed(
                reason: L10n.render("폰 연결 상태가 바뀌었어요"),
                detail: L10n.render("지금 연결된 폰과 권한을 확인한 뒤 ‘켜기’를 다시 눌러 주세요."), fix: .requestADBEnable)
        case .unavailable, nil:
            return PhoneControlNeed(
                reason: L10n.render("폰이 무선 디버깅을 켜지 못했어요"),
                detail: L10n.render("폰의 개발자 옵션에서 무선 디버깅을 직접 켜 주세요."), fix: .setUpADB)
        }
    }

    static func mirrorADB(
        _ failure: PhoneADBUserEnable.Reason?, macFeatureOn: Bool = true,
        canEnablePhone: Bool = false
    ) -> PhoneControlNeed? {
        guard let failure else { return nil }
        let need = adbEnableFailure(failure, macFeatureOn: macFeatureOn, canEnablePhone: canEnablePhone)
        return PhoneControlNeed(
            reason: need.reason, detail: need.detail,
            fix: need.fix == .requestADBEnable ? .requestMirrorADBEnable : need.fix)
    }

    static func screenProtection(
        connected: Bool, featureOn: Bool, adb: ADBFeatureAvailability?, mirrorOpen: Bool,
        enableFailed: Bool = false, enableFailure: PhoneADBUserEnable.Reason? = nil,
        macScreenOn: Bool = true, canEnablePhone: Bool = false, ipv6Only: Bool = false,
        phase: ScreenProtectionController.Phase, usable: Bool, failure: String? = nil,
        accessibilityOpened: Bool = false, openingFailure: ScreenProtectionController.OpeningFailure? = nil,
        coversOnUnlock: Bool = false
    ) -> PhoneControlNeed? {
        if phase == .preparing {
            guard let openingFailure else { return nil }
            return PhoneControlNeed(
                reason: ScreenProtectionStatusPresentation.openingFailedTitle,
                detail: ScreenProtectionStatusPresentation.openingFailureDetail(openingFailure),
                fix: usable ? .retryCover : nil)
        }
        if phase == .protected || phase == .restoring { return nil }
        if !connected { return offline }
        if !featureOn {
            return PhoneControlNeed(reason: L10n.render("화면 보호가 꺼져 있어요"), detail: nil, fix: .turnOnProtection)
        }
        if let need = PhoneControlNeed.adb(
            adb, macFeatureOn: macScreenOn, canEnablePhone: canEnablePhone, ipv6Only: ipv6Only)
        {
            if enableFailed, need.fix == .requestADBEnable {
                return adbEnableFailure(enableFailure, macFeatureOn: macScreenOn, canEnablePhone: canEnablePhone)
            }
            return need
        }
        if phase == .unavailable, failure == "accessibility_required" {
            return PhoneControlNeed(
                reason: L10n.render("폰의 접근성이 꺼져 있어요"),
                detail: accessibilityOpened
                    ? ScreenProtectionController.accessibilityOpenedLine
                    : L10n.render(
                        "폰 설정의 접근성에서 ‘\(ProductName.app) 화면 보호’를 켠 뒤 다시 눌러 주세요. 갤럭시에서는 ‘설치된 앱’ 안에 있어요. ‘제한된 설정’ 창이 뜨면 폰 앱 정보의 ⋮ 메뉴에서 ‘제한된 설정 허용’을 먼저 눌러 주세요."
                    ),
                fix: nil)
        }
        if phase == .unavailable, failure == "guard_disabled" {
            return PhoneControlNeed(
                reason: L10n.render("폰의 화면 보호가 꺼져 있어요"),
                detail: accessibilityOpened
                    ? ScreenProtectionController.guardPageOpenedLine
                    : L10n.render("폰의 ‘화면 보호’ 설정에서 ‘미러링 중 화면 보호’를 켠 뒤 다시 눌러요."), fix: nil)
        }
        if phase == .unavailable, failure == "unsupported_android" {
            return PhoneControlNeed(reason: L10n.render("화면 가리기는 Android 14 이상에서 쓸 수 있어요"), detail: nil, fix: nil)
        }
        if usable {
            guard phase == .unavailable else { return nil }
            if coversOnUnlock {
                return PhoneControlNeed(
                    reason: L10n.render("폰이 잠겨 있어요"), detail: L10n.render("잠금을 풀면 저절로 가려요."), fix: nil)
            }
            let locked = failure == "unlock_required" || failure == "locked"
            return PhoneControlNeed(
                reason: L10n.render("화면 가리기 실패"),
                detail: locked
                    ? L10n.render("폰 잠금을 먼저 풀어 주세요.")
                    : failure.flatMap { explainedCoverFailures.contains($0) ? ScreenGuardError.message($0) : nil },
                fix: .retryCover)
        }
        if !mirrorOpen {
            return PhoneControlNeed(reason: L10n.render("폰 화면을 열면 쓸 수 있어요"), detail: nil, fix: .openScreen)
        }
        return PhoneControlNeed(reason: L10n.render("지금은 화면을 가릴 수 없어요"), detail: nil, fix: nil)
    }

    private static let explainedCoverFailures: Set<String> = [
        "phone_permission", "phone_permission_revoked", "call",
        "call_state_unavailable", "accessibility_conflict", "overlay_unavailable",
    ]

    static func control(_ availability: RelayControlAvailability, name: String? = nil) -> PhoneControlNeed? {
        switch availability {
        case .available, .pending: return nil
        case .offline: return offline
        case .unsupported, .permissionRequired, .failed(_):
            guard let message = RelayControlPresentation.message(availability) else { return nil }
            return PhoneControlNeed(reason: name.map { $0 + ": " + message } ?? message, detail: nil, fix: nil)
        default:
            return RelayControlPresentation.message(availability).map {
                PhoneControlNeed(reason: $0, detail: nil, fix: nil)
            }
        }
    }
}

extension PhoneControlNeed {
    static func failure(_ availability: RelayControlAvailability) -> String? {
        guard case .failed = availability else { return nil }
        return RelayControlPresentation.message(availability)
    }
}

struct CoverControl: Equatable {
    let releases: Bool
    let enabled: Bool
    let busy: Bool
    let need: PhoneControlNeed?
}

struct PhoneControlNeedRow: View {
    let need: PhoneControlNeed
    let perform: (PhoneControlNeed.Fix) -> Void
    var failureSignal = 0
    var actionBelow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout =
            actionBelow
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: RelayMetrics.Spacing.m))
            : AnyLayout(HStackLayout(spacing: RelayMetrics.Spacing.xs))
        layout {
            if need.fix == .retryCover {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        Image(systemName: "exclamationmark.circle.fill").frame(width: 14).accessibilityHidden(true)
                        Text(need.reason).fixedSize(horizontal: false, vertical: true)
                    }.font(.body.bold()).foregroundStyle(RelayStatusColor.warning)
                    if let detail = need.detail {
                        HStack(spacing: RelayMetrics.Spacing.l) {
                            Image(systemName: "lock.open").frame(width: 14).accessibilityHidden(true)
                            Text(detail).fixedSize(horizontal: false, vertical: true)
                        }.font(.callout).foregroundStyle(RelayStatusColor.supporting)
                    }
                }
                .padding(.leading, RelayMetrics.Spacing.m)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: failureSignal) { content, x in
                    content.offset(x: reduceMotion ? 0 : x)
                } keyframes: { _ in
                    CubicKeyframe(-4, duration: 0.064)
                    CubicKeyframe(3, duration: 0.092)
                    CubicKeyframe(0, duration: 0.088)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                        .relayOnFirstLine(.callout).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        Text(need.reason).font(.callout.weight(need.detail == nil ? .regular : .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = need.detail {
                            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                                ForEach(detail.components(separatedBy: "\n"), id: \.self) { line in
                                    Text(line).font(.caption).foregroundStyle(RelayStatusColor.supporting).fixedSize(
                                        horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }.frame(maxWidth: actionBelow ? .infinity : nil, alignment: .leading)
            }
            if !actionBelow { Spacer(minLength: RelayMetrics.Spacing.m) }
            if let fix = need.fix, let title = need.fixTitle {
                Button(title) { perform(fix) }.buttonStyle(RelayActionButtonStyle()).fixedSize()
            }
        }
        .accessibilityElement(children: .contain)
    }
}
