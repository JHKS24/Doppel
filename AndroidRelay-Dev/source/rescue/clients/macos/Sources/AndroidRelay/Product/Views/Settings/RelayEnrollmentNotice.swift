import AndroidRelayCore
import SwiftUI

enum RelayEnrollmentPresentation: Equatable {
    case checking, ready, relayUpdateRequired, attemptFailed, authenticationFailed
    case unavailable(RelayEnrollmentUnavailableReason)

    static func current(_ availability: RelayEnrollmentAvailability, attemptFailure: RelayAdmissionError?) -> Self {
        if attemptFailure == .relayAuthenticationFailed,
            availability == .ready || availability == .unavailable(.invalidRelayResponse)
        {
            return .authenticationFailed
        }
        if attemptFailure != nil, availability == .ready { return .attemptFailed }
        switch availability {
        case .checking: return .checking
        case .ready: return .ready
        case .relayUpdateRequired: return .relayUpdateRequired
        case .unavailable(let reason): return .unavailable(reason)
        }
    }

    var message: String {
        switch self {
        case .checking: L10n.render("릴레이 등록 설정을 확인하는 중이에요.")
        case .ready: L10n.render("새 폰을 등록할 수 있어요.")
        case .relayUpdateRequired:
            L10n.render("새 폰을 추가하거나 다시 페어링하려면 이 Mac의 릴레이를 업데이트해 주세요. 기존 페어링은 유지돼요.")
        case .attemptFailed: L10n.render("릴레이 등록을 확인하지 못했어요. 설정을 확인한 뒤 다시 시도해 주세요.")
        case .authenticationFailed: L10n.render("이 Mac의 릴레이를 인증하지 못했어요. 릴레이 설정을 확인해 주세요.")
        case .unavailable(let reason):
            switch reason {
            case .notConfigured, .hostNotInstalled:
                L10n.render("이 Mac에서 릴레이를 찾지 못했어요. 새 폰을 추가하려면 릴레이를 설치해야 해요.")
            case .hostUnmanaged:
                L10n.render("이 Mac의 릴레이가 이전 방식으로 실행되고 있어요. 새 폰을 추가하려면 릴레이를 다시 설치해 주세요.")
            case .hostNeedsRepair: L10n.render("이 Mac의 릴레이 파일을 복구해야 해요.")
            case .hostStopped: L10n.render("이 Mac의 릴레이가 실행 중이 아니에요.")
            case .hostStatusUnavailable: L10n.render("이 Mac의 릴레이 상태를 확인하지 못했어요.")
            case .keyMissing, .keySymlink, .keyNotRegular, .keyNotOwned, .keyPermissions, .keySize, .keyEncoding,
                .keyUnreadable:
                L10n.render("릴레이 등록 키를 안전하게 읽지 못했어요. 이 Mac의 릴레이 설정을 확인해 주세요.")
            case .relayUnreachable: L10n.render("이 Mac의 릴레이에 연결하지 못했어요.")
            case .invalidRelayResponse: L10n.render("이 Mac의 릴레이를 인증하지 못했어요. 릴레이 설정을 확인해 주세요.")
            case .hostChanged: L10n.render("확인하는 동안 릴레이 설정이 바뀌었어요. 다시 확인해 주세요.")
            }
        }
    }

    var symbol: String {
        switch self {
        case .checking: "arrow.triangle.2.circlepath"
        case .ready: "checkmark.circle"
        case .relayUpdateRequired: "arrow.down.circle"
        case .attemptFailed, .authenticationFailed, .unavailable: "exclamationmark.triangle"
        }
    }

    var offersRetry: Bool {
        switch self {
        case .checking, .ready: false
        case .relayUpdateRequired, .attemptFailed, .authenticationFailed, .unavailable: true
        }
    }

    var existingPhonesUnaffected: Bool {
        switch self {
        case .relayUpdateRequired, .attemptFailed: true
        case .unavailable(let reason):
            switch reason {
            case .hostUnmanaged, .keyMissing, .keySymlink, .keyNotRegular, .keyNotOwned, .keyPermissions, .keySize,
                .keyEncoding, .keyUnreadable:
                true
            default: false
            }
        case .checking, .ready, .authenticationFailed: false
        }
    }

    var isProblem: Bool { self != .ready && self != .checking }
}

struct RelayEnrollmentNotice: View {
    @ObservedObject var mobile: MobileDataController
    var enrollment: RelayEnrollmentController? = nil
    var showsReady = false
    @State private var refreshing = false
    @State private var installing = false
    @State private var installFailed = false

    var body: some View {
        let state = RelayEnrollmentPresentation.current(
            mobile.relayEnrollmentAvailability,
            attemptFailure: mobile.pairingAdmissionFailure)
        if !mobile.newPairingUsesRelay {
            Label(L10n.render("서버 없이 USB나 같은 Wi-Fi로 연결해요."), systemImage: "cable.connector")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            if state.isProblem || (showsReady && state == .ready) || (showsReady && state == .checking) {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: state.symbol).foregroundStyle(
                        state.isProblem ? RelayStatusColor.warning : .secondary
                    ).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        Text(state.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if state.existingPhonesUnaffected {
                            Text(L10n.render("지금 연결된 폰은 그대로 쓸 수 있어요."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if installFailed, !showsReady {
                            Text(L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요."))
                                .font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                                    horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    if state.offersRetry, let refresh = mobile.refreshRelayEnrollment {
                        Button(L10n.render("다시 확인")) {
                            refreshing = true
                            Task {
                                await refresh()
                                refreshing = false
                            }
                        }.disabled(refreshing).fixedSize().settingsTrailing()
                    }
                    if let enrollment,
                        [.unavailable(.hostNotInstalled), .unavailable(.hostNeedsRepair), .unavailable(.hostUnmanaged)]
                            .contains(state)
                    {
                        Button(L10n.render(state == .unavailable(.hostNotInstalled) ? "설치" : "다시 설치")) {
                            installing = true
                            installFailed = false
                            Task {
                                installFailed =
                                    !(await enrollment.installHost(
                                        tunnel: FileManager.default.fileExists(
                                            atPath: RelayHostInstallation.current.tunnelPlist.path)))
                                installing = false
                            }
                        }.disabled(installing).fixedSize()
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }
}
