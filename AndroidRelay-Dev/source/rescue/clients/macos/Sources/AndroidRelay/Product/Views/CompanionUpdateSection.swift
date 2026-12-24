import AndroidRelayCore
import SwiftUI

enum UpdateCancellationPresentation {
    static func title(_ action: CompanionUpdateController.CancellationAction, stopRequested: Bool) -> String? {
        switch action {
        case .cancelTransfer: L10n.render("전송 취소")
        case .stopAfterInstall: stopRequested ? nil : L10n.render("설치 응답 후 중지")
        case .stopWaiting: L10n.render("업데이트 확인 중지")
        case .unavailable: nil
        }
    }

    static func note(_ action: CompanionUpdateController.CancellationAction, stopRequested: Bool) -> String? {
        action == .stopAfterInstall && stopRequested
            ? L10n.render("설치 응답을 받으면 멈춰요. 이미 시작된 설치는 되돌릴 수 없어요.") : nil
    }
}

struct CompanionUpdateGuidance: Equatable {
    enum Kind: Equatable { case held(canLift: Bool), receptionOff, unknownStop }
    let kind: Kind
    let title: String
    let detail: String?

    static let receptionSetting = "연결된 Mac에서 업데이트 받기"

    @MainActor static func resolve(
        phoneHeld: Bool, blocker: CompanionUpdateBlocker?, canLift: Bool,
        phase: CompanionUpdateController.Phase, cancelledByUser: Bool
    ) -> Self? {
        if phoneHeld || blocker == .phoneHeld {
            return Self(
                kind: .held(canLift: canLift),
                title: canLift
                    ? L10n.render("폰에서 연결을 멈췄어요. 다시 연결한 뒤 업데이트할 수 있어요.")
                    : L10n.render("폰에서 연결을 멈췄어요. 폰의 \(ProductName.app) 앱에서 다시 연결한 뒤 업데이트해 주세요."), detail: nil)
        }
        if blocker == .updateReceptionDisabled {
            return Self(
                kind: .receptionOff,
                title: L10n.render("폰에서 ‘\(L10n.render("연결된 Mac에서 업데이트 받기"))’를 켠 뒤 다시 시도해 주세요."), detail: nil)
        }
        if case .failed(let message) = phase, !cancelledByUser,
            message == CompanionUpdateController.failureMessage(for: CompanionUpdateError.interrupted)
        {
            return Self(kind: .unknownStop, title: message, detail: nil)
        }
        return nil
    }
}

struct CompanionUpdateGuidanceRow: View {
    let guidance: CompanionUpdateGuidance
    let lift: () -> Void
    let details: () -> Void

    var body: some View {
        SettingsAdaptiveRow {
            SettingsExplanation(title: guidance.title, detail: guidance.detail ?? "")
        } trailing: {
            switch guidance.kind {
            case .held(canLift: true):
                Button(ConnectionControlsModel.title(.liftPhoneHold), action: lift)
            case .unknownStop:
                Button(L10n.render("자세히"), action: details).help(L10n.render("문제 해결에서 진단 보기"))
            case .held(canLift: false), .receptionOff:
                EmptyView()
            }
        }
    }
}

struct CompanionUpdateStatusPresentation: Equatable {
    enum Tone: Equatable { case progress, done, problem }
    let text: String
    let tone: Tone

    static func resolve(phase: CompanionUpdateController.Phase, gatewayFailure: GatewayError?) -> Self? {
        switch phase {
        case .idle: return nil
        case .preparing, .transferring, .awaitingTransferReconnect, .waitingForUnmetered, .installing,
            .awaitingReconnect,
            .awaitingPhoneConsent, .blockedInstallPermission:
            return phase.label.map { Self(text: $0, tone: .progress) }
        case .completed, .upToDate: return phase.label.map { Self(text: $0, tone: .done) }
        case .unknownOutcome: return phase.label.map { Self(text: $0, tone: .problem) }
        case .failed(let message): return Self(text: gatewayFailure.map(failure) ?? message, tone: .problem)
        }
    }

    static func failure(_ error: GatewayError) -> String {
        if let issue = PhoneRequestIssue(error) { return issue.message }
        switch ScreenGatewayIssue.classify(error) {
        case .phoneSetup: return L10n.render("폰에서 업데이트를 허용하지 않았어요. 폰의 \(ProductName.app) 설정을 확인해 주세요.")
        case .busy: return PhoneRequestIssue.busy.message
        case .updatePhone: return L10n.render("이 연결에서는 폰 앱을 업데이트할 수 없어요. USB나 같은 Wi-Fi로 연결한 뒤 업데이트해 주세요.")
        case .unavailable(.timedOut): return L10n.render("폰이 제때 응답하지 않아 업데이트하지 못했어요. 다시 시도해 주세요.")
        case .unavailable(.closed): return L10n.render("폰 연결이 닫혀 업데이트하지 못했어요. 다시 시도해 주세요.")
        case .unavailable(.directUnavailable): return ScreenGatewayIssue.unavailable(.directUnavailable).detail
        case .unavailable(.other), .unavailable(.shellNotReady), .unavailable(.refused), .unavailable(.outOfOrder):
            return L10n.render("폰이 지금 업데이트를 받을 수 없어요. 잠시 뒤 다시 시도해 주세요.")
        }
    }
}

struct InstallerCleanupPresentation: Equatable {
    let message: String?
    let detail: String?
    let canRetry: Bool

    init(pending: Int, failure: CleanupFailure?, connected: Bool, updating: Bool, retrying: Bool) {
        if pending > 0 {
            message =
                failure == nil
                ? L10n.render("설치 파일 \(pending)개의 정리 확인을 기다리고 있어요.")
                : L10n.render("폰의 설치 파일 \(pending)개를 정리하지 못했어요.")
        } else if let failure {
            message = Self.reason(failure)
        } else {
            message = nil
            detail = nil
            canRetry = false
            return
        }
        if let failure {
            detail = pending > 0 ? Self.reason(failure) : Self.advice(failure)
        } else {
            detail = L10n.render("같은 폰이 연결되면 다시 정리해요. 폰에서 지운 것이 확인되어야 개수가 줄어요.")
        }
        canRetry = connected && !updating && !retrying
    }

    init(pending: Int, failed: Bool, connected: Bool, updating: Bool, retrying: Bool) {
        self.init(
            pending: pending, failure: failed && pending > 0 ? .unavailable : nil, connected: connected,
            updating: updating, retrying: retrying)
    }

    static func reason(_ failure: CleanupFailure) -> String {
        switch failure {
        case .phoneUnreachable: L10n.render("폰에 연결할 수 없어 설치 파일 정리를 확인하지 못했어요.")
        case .rejected(let code):
            if let issue = PhoneRequestIssue(GatewayError.rejected(code)) {
                issue.message
            } else if ScreenGatewayIssue.classify(code) == .updatePhone {
                L10n.render("폰 앱을 업데이트해야 설치 파일 정리를 확인할 수 있어요.")
            } else {
                L10n.render("폰이 정리 요청을 거절했어요.")
            }
        case .commandRejected: L10n.render("폰이 정리 요청을 거절했어요.")
        case .capabilityRequired: L10n.render("폰 앱을 업데이트해야 설치 파일 정리를 확인할 수 있어요.")
        case .deviceChanged: L10n.render("폰이 바뀌어 정리를 멈췄어요. 설치 파일을 받은 폰을 연결한 뒤 다시 시도해 주세요.")
        case .storage: L10n.render("정리 기록을 저장하거나 읽지 못했어요.")
        case .cancelled, .invalidState, .unavailable: L10n.render("설치 파일 정리를 확인하지 못했어요. 다시 시도해 주세요.")
        }
    }

    static func advice(_ failure: CleanupFailure) -> String {
        failure == .storage
            ? L10n.render("Mac의 저장 공간을 확인한 뒤 다시 시도해 주세요.")
            : L10n.render("같은 폰이 연결되면 다시 정리해요. 폰에서 지운 것이 확인되어야 개수가 줄어요.")
    }
}

struct LocalCompanionUpdatePresentation: Equatable {
    enum Action: Equatable { case install(serial: String), setup }
    let title: String
    let detail: String
    let action: Action
    let failure: String?

    static func resolve(
        updateRequired: Bool, connected: Bool, localSerial: String?,
        result: DeviceSetupController.LocalUpdateResult?
    ) -> Self? {
        let installed: Bool
        if case .confirmed = result { installed = true } else { installed = false }
        guard updateRequired || (installed && !connected) else { return nil }
        if installed {
            return Self(
                title: L10n.render("폰 앱이 업데이트됐어요. 연결을 확인하는 중이에요."),
                detail: L10n.render("계속 연결되지 않으면 폰 연결을 다시 설정해 주세요."), action: .setup, failure: nil)
        }
        let failure: String? =
            switch result {
            case .failed(.unavailable)?: L10n.render("USB나 같은 Wi-Fi로 연결된 이 폰을 찾지 못했어요. 연결을 확인한 뒤 다시 시도해 주세요.")
            case .failed(.installation)?: L10n.render("폰 앱을 설치하지 못했어요. 폰의 설치 허용 안내를 확인해 주세요.")
            case .failed(.artifact(let error))?: error.localizedDescription
            case .confirmed?, nil: nil
            }
        if let localSerial {
            return Self(
                title: L10n.render("폰 앱을 업데이트해 주세요"),
                detail: L10n.render("USB나 같은 Wi-Fi로 연결된 이 폰에 바로 설치해요. 페어링과 폰의 데이터는 그대로예요."),
                action: .install(serial: localSerial), failure: failure)
        }
        return Self(
            title: L10n.render("폰 앱을 업데이트해 주세요"),
            detail: L10n.render("USB로 연결하거나 같은 Wi-Fi에서 무선 디버깅을 켠 뒤 폰 연결을 설정하면 업데이트돼요."),
            action: .setup, failure: failure)
    }

    var actionTitle: String {
        if case .install = action { return L10n.render("USB나 Wi-Fi로 업데이트") }
        return L10n.render("폰 연결 설정")
    }
}

struct CompanionUpdateSection: View {
    let root: ProductRoot
    @ObservedObject private var update: CompanionUpdateController
    @ObservedObject private var service: ProductService
    @ObservedObject private var setup: DeviceSetupController
    @ObservedObject private var mobile: MobileDataController
    @ObservedObject private var connection: ConnectionController
    @State private var showsDeviceSetup = false

    init(root: ProductRoot) {
        self.root = root
        update = root.companionUpdate
        service = root.service
        setup = root.deviceSetup
        mobile = root.mobileData
        connection = root.connection
    }

    private var localSerial: String? {
        guard let serial = connection.localRecoverySnapshot?.device.serial,
            connection.pairingSnapshot(serial: serial) != nil
        else { return nil }
        return serial
    }
    private var localUpdate: LocalCompanionUpdatePresentation? {
        LocalCompanionUpdatePresentation.resolve(
            updateRequired: service.connectionIssue == .phoneUpdateRequired || mobile.phoneUpdateRequired,
            connected: service.isConnected, localSerial: localSerial,
            result: setup.localUpdateResult(for: service.mainDeviceID))
    }

    private var cleanup: InstallerCleanupPresentation {
        InstallerCleanupPresentation(
            pending: update.pendingCleanupCount, failure: update.cleanupFailure,
            connected: service.isConnected, updating: update.isRunning || setup.busy, retrying: update.retryingCleanup)
    }

    private var displayedPhase: CompanionUpdateController.Phase { update.displayedPhase(for: service.mainDeviceID) }

    private var phaseOutlivesGuidance: Bool {
        if case .unknownOutcome = displayedPhase { return true }
        return displayedPhase.isActive
    }

    private var guidance: CompanionUpdateGuidance? {
        CompanionUpdateGuidance.resolve(
            phoneHeld: service.phoneHeld, blocker: update.displayedBlocker(for: service.mainDeviceID),
            canLift: service.authenticatedAllowMacResume == true && service.phoneHoldLiftAvailable,
            phase: displayedPhase, cancelledByUser: update.cancellationOutcome == .interruptedBeforeInstall)
    }

    private var showsTransferProgress: Bool {
        guard update.totalBytes > 0 else { return false }
        switch displayedPhase {
        case .transferring, .awaitingTransferReconnect: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            SettingsAdaptiveRow {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("폰 앱 업데이트"))
                    if let installed = service.status?.appVersionName {
                        Text(L10n.render("폰 버전") + " " + MacAppVersion.shown(installed))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let bundle = update.bundled {
                        Text(L10n.render("설치 가능한 폰 버전") + " " + MacAppVersion.shown(bundle.versionName))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(
                        L10n.render(
                            "폰에서 ‘연결된 Mac에서 업데이트 받기’를 켜 두면 USB나 무선 디버깅으로 연결할 때 새 버전을 자동으로 설치해요. 디버깅 없이 연결할 때는 ‘새 버전을 자동으로 받기’도 켜야 해요."
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    if displayedPhase.isActive && !showsTransferProgress {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(L10n.render("폰 앱 업데이트"))
                    }
                    if displayedPhase != .idle, let route = update.routeLabel {
                        Text(route).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if displayedPhase != .idle,
                        let title = UpdateCancellationPresentation.title(
                            update.cancellationAction, stopRequested: update.stopAfterInstall)
                    {
                        Button(title) { update.cancel() }
                    }
                    Button(
                        L10n.render(
                            update.phase.isActive && displayedPhase == .idle ? "다른 폰 업데이트를 마치는 중" : "연결된 폰 업데이트")
                    ) { update.start() }
                    .disabled(
                        !service.isConnected || update.bundled == nil || update.phase.isActive || update.installBusy
                    )
                    .help(L10n.render("연결된 폰의 \(ProductName.app) 앱을 업데이트해요."))
                }
            }.settingsSearchTarget("updates")
            if showsTransferProgress {
                let received = min(max(0, update.transferredBytes), update.totalBytes)
                let fraction = Double(received) / Double(update.totalBytes)
                ProgressView(value: fraction) {
                    Text(L10n.render("폰 앱 업데이트"))
                } currentValueLabel: {
                    Text(
                        "\(Int(fraction * 100))%, \(RelayFormat.byteCount(received)) / \(RelayFormat.byteCount(update.totalBytes))"
                    )
                    .monospacedDigit()
                }
                .font(.caption)
            }
            if isUnknownOutcome {
                Button(L10n.render("다시 연결된 폰 확인")) { update.reconcileConnectedPhone() }
                    .disabled(!service.isConnected || update.installBusy).settingsTrailing()
            }
            if let guidance {
                CompanionUpdateGuidanceRow(
                    guidance: guidance, lift: { Task { await service.liftPhoneHold() } },
                    details: { SettingsNavigator.open(.help) })
            }
            if guidance == nil || phaseOutlivesGuidance,
                let status = CompanionUpdateStatusPresentation.resolve(
                    phase: displayedPhase, gatewayFailure: update.gatewayFailure)
            {
                Text(status.text).font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if guidance == nil, let problem = update.bundleProblem {
                Text(problem).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if displayedPhase != .idle,
                let note = UpdateCancellationPresentation.note(
                    update.cancellationAction, stopRequested: update.stopAfterInstall)
            {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let local = localUpdate {
                SettingsAdaptiveRow {
                    SettingsExplanation(title: local.title, detail: local.detail)
                } trailing: {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        if setup.busy { ProgressView().controlSize(.small) }
                        Button(local.actionTitle) {
                            switch local.action {
                            case .install(let serial):
                                Task {
                                    if !update.installBusy { await setup.updateCompanion(serial: serial) }
                                }
                            case .setup: showsDeviceSetup = true
                            }
                        }.disabled(update.installBusy)
                    }
                }
                if let failure = local.failure {
                    Text(failure).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
            if let message = cleanup.message {
                SettingsAdaptiveRow {
                    SettingsExplanation(title: message, detail: cleanup.detail ?? "")
                } trailing: {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        if update.retryingCleanup { ProgressView().controlSize(.small) }
                        Button(L10n.render("정리 다시 시도")) { retryCleanup() }.disabled(!cleanup.canRetry)
                    }
                }
            }
        }
        .sheet(isPresented: $showsDeviceSetup) {
            DeviceSetupView(
                setup: root.deviceSetup, connection: root.connection, mobile: root.mobileData, service: root.service,
                keychainRecovery: root.keychainRecovery,
                relayEnrollment: root.isPhone ? nil : root.relayEnrollment,
                startsAtLogin: root.loginItem.state.isEnabled)
        }
        .confirmationDialog(L10n.render("요금이 부과될 수 있는 연결로 업데이트할까요?"), isPresented: $update.requiresMeteredConsent) {
            Button(L10n.render("업데이트")) { update.start(allowMetered: true) }.disabled(update.installBusy)
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("데이터 요금이 부과될 수 있어요. 폰이 모바일 데이터를 쓰면 폰에서도 ‘모바일 데이터로 업데이트 허용’을 켜 주세요."))
        }
    }

    private var isUnknownOutcome: Bool {
        if case .unknownOutcome = displayedPhase { return true }
        return false
    }

    private func retryCleanup() {
        Task { await update.retryPendingCleanup() }
    }
}
