import AndroidRelayCore
import IOKit
import SwiftUI

enum CallAudioIssue: Equatable {
    case quarantined(HandsFreeCrashGuard.Reason)
    case mediaOnly
    case pausedAfterInstability

    @MainActor static func current(_ bluetooth: BluetoothCallController, _ service: ProductService) -> CallAudioIssue? {
        current(
            quarantine: bluetooth.quarantineReason, paused: bluetooth.automaticConnectionPaused,
            failure: bluetooth.failure, diagnosis: service.status?.bluetoothAudio?.fieldsV2?.diagnosis)
    }

    static func current(
        quarantine: HandsFreeCrashGuard.Reason?, paused: Bool,
        failure: BluetoothCallController.Failure?,
        diagnosis: BluetoothProfileEvidence.Diagnosis?
    ) -> CallAudioIssue? {
        if let quarantine { return .quarantined(quarantine) }
        if diagnosis == .mediaOnly { return .mediaOnly }
        if paused, failure == .instability { return .pausedAfterInstability }
        return nil
    }

    var symbol: String {
        switch self {
        case .quarantined: "exclamationmark.triangle"
        case .mediaOnly: "headphones"
        case .pausedAfterInstability: "pause.circle"
        }
    }

    var title: String {
        switch self {
        case .quarantined: L10n.render("Mac 통화 오디오를 껐어요")
        case .mediaOnly: L10n.render("이어폰의 통화 오디오가 폰에 연결되지 않았어요")
        case .pausedAfterInstability: L10n.render("Mac 통화 오디오를 잠시 멈췄어요")
        }
    }

    var detail: String {
        switch self {
        case .quarantined(.interruptedFrameworkSession):
            L10n.render("지난번 Mac 통화 오디오가 정리되기 전에 앱이 끝나 꺼 두었어요. 다시 켜면 통화 중에 Mac으로 오디오를 옮길 수 있어요.")
        case .quarantined(.persistenceUnavailable):
            L10n.render("Mac 통화 오디오 상태를 저장하지 못해 꺼 두었어요. 다시 켜면 통화 중에 Mac으로 오디오를 옮길 수 있어요.")
        case .mediaOnly:
            L10n.render("음악은 이어폰으로 나오지만 전화 소리는 이어폰으로 가지 않아요. 폰 블루투스 설정에서 이 이어폰의 통화를 켜 주세요.")
        case .pausedAfterInstability:
            L10n.render("연결이 여러 번 끊겨 자동 연결을 멈췄어요.")
        }
    }

    var actionTitle: String {
        switch self {
        case .quarantined: L10n.render("다시 켜기")
        case .mediaOnly: L10n.render("폰 블루투스 설정")
        case .pausedAfterInstability: L10n.render("다시 시도")
        }
    }

    static func settingsOutcome(_ result: PhoneBluetoothSettingsResult) -> String {
        switch result.state {
        case .awaitingPhoneTap where result.confirmed:
            L10n.render("폰에서 블루투스 설정을 열었어요.")
        case .awaitingPhoneTap:
            L10n.render("폰에 알림을 보냈어요. 1분 안에 알림을 눌러 블루투스 설정을 열어 주세요.")
        case .permission:
            L10n.render("폰에서 \(ProductName.app) 알림을 허용해 주세요.")
        case .updatePhone:
            L10n.render("폰 앱을 업데이트해야 이 기능을 쓸 수 있어요.")
        case .unavailable:
            L10n.render("폰에 요청하지 못했어요. 폰의 설정 > 연결 > 블루투스에서 직접 확인해 주세요.")
        }
    }
}

struct CallAudioHealthNotice: View {
    @ObservedObject var bluetooth: BluetoothCallController
    @ObservedObject var service: ProductService
    var openPhoneBluetoothSettings: (() async -> PhoneBluetoothSettingsResult)?
    var compact = false
    @State private var outcome: String?
    @State private var working = false

    private var issue: CallAudioIssue? { CallAudioIssue.current(bluetooth, service) }

    var body: some View {
        Group { content }.onChange(of: issue) { outcome = nil }
    }

    @ViewBuilder private var content: some View {
        if let issue {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                        message(issue)
                        Spacer(minLength: RelayMetrics.Spacing.m)
                        action(issue)
                    }
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                        message(issue)
                        action(issue)
                    }
                }
                if let outcome {
                    Text(outcome).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, compact ? 0 : RelayMetrics.Spacing.xl)
            .padding(.vertical, compact ? 0 : RelayMetrics.Spacing.l)
            .background { if !compact { Rectangle().fill(.regularMaterial) } }
        }
    }

    private func message(_ issue: CallAudioIssue) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
            Image(systemName: issue.symbol).foregroundStyle(RelayStatusColor.warning).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(issue.title).font(.callout.weight(.semibold))
                Text(issue.detail).font(.caption).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func action(_ issue: CallAudioIssue) -> some View {
        switch issue {
        case .mediaOnly:
            if let openPhoneBluetoothSettings {
                Button(working ? L10n.render("요청 처리 중") : issue.actionTitle) {
                    working = true
                    outcome = nil
                    let started = issue
                    Task {
                        let result = await openPhoneBluetoothSettings()
                        working = false
                        guard self.issue == started else { return }
                        outcome = CallAudioIssue.settingsOutcome(result)
                    }
                }.disabled(working).fixedSize()
            }
        case .quarantined:
            Button(issue.actionTitle) {
                do {
                    try bluetooth.enableMacAudioByUser()
                    outcome = nil
                } catch { outcome = L10n.render("설정을 저장하지 못했어요. 다시 시도해 주세요.") }
            }.fixedSize()
        case .pausedAfterInstability:
            Button(issue.actionTitle) { bluetooth.resumeAfterInstabilityByUser() }.fixedSize()
        }
    }
}

extension BluetoothCallController.Failure {
    var userMessage: String {
        switch self {
        case .quarantined: L10n.render("Mac 통화 오디오가 꺼져 있어요")
        case .disabled: L10n.render("Mac 통화 오디오 사용이 꺼져 있어요")
        case .phoneNotSelected: L10n.render("‘Mac으로 받을 폰’을 골라 주세요.")
        case .ownerUnavailable: L10n.render("통화 오디오를 맡은 \(ProductName.app) 창이 응답하지 않아요")
        case .staleEvidence: L10n.render("통화 상태를 확인하지 못해 오디오를 옮기지 않았어요")
        case .externalHeadset: L10n.render("폰에 연결된 헤드폰으로 듣는 중이라 Mac으로 옮기지 않았어요")
        case .noCall: L10n.render("진행 중인 통화가 없어요")
        case .timeout: L10n.render("제시간에 연결되지 않았어요")
        case .instability: L10n.render("연결이 불안정해 멈췄어요")
        case .setup: L10n.render("Mac 오디오를 연결하지 못했어요")
        case .audio(let code) where code == Int(kIOReturnUnsupported):
            L10n.render("macOS에서 Bluetooth 통화 오디오를 지원하지 않아요. 폰으로 통화해 주세요.")
        case .audio: L10n.render("Mac 오디오를 시작하지 못했어요")
        case .returnUnconfirmed: L10n.render("폰으로 옮겼는지 확인하지 못했어요")
        }
    }
}
