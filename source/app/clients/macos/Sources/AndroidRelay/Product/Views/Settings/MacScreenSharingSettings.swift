import AndroidRelayCore
import AppKit
import CoreGraphics
import SwiftUI

struct MacScreenSharingSettings: View {
    private let root: ProductRoot
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var grant: MacScreenSharingGrant
    @ObservedObject private var recovery: CloneKeychainMigrationController
    @State private var display = CGMainDisplayID()
    @StateObject private var screenRecording = MacScreenCapturePermissionState()
    @State private var allowInput = false
    @State private var displayGeneration = 0
    private let feature: MacScreenSharingFeature
    init(root: ProductRoot, feature: MacScreenSharingFeature) {
        self.root = root
        pairings = root.pairings
        grant = feature.grant
        self.feature = feature
        recovery = root.keychainRecovery
    }
    private var peer: String? {
        guard let paired = pairings.main else { return nil }
        return try? RelayPairingCredentials(device: paired, commitFloor: { _ in }).pairingID
    }
    private var displays: [UInt32] {
        _ = displayGeneration
        var values = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &values, &count) == .success else { return [CGMainDisplayID()] }
        return Array(values.prefix(Int(count)))
    }
    private var status: MacScreenSharingStatus {
        .resolve(
            peer: peer, grant: grant, screenPermitted: screenRecording.permitted,
            inputAvailable: feature.inputAvailable, displays: displays,
            inputPermissionGranted: screenRecording.accessibilityPermitted)
    }
    private func displayName(_ id: UInt32) -> String {
        let index = displays.firstIndex(of: id).map { $0 + 1 } ?? 1
        return L10n.render("디스플레이 \(index)") + ", \(CGDisplayPixelsWide(id)) × \(CGDisplayPixelsHigh(id))"
    }
    private func syncChoices() {
        let current = status
        let connected = displays
        if let display = current.display {
            self.display = display
        } else if !connected.contains(display) {
            display = connected.contains(CGMainDisplayID()) ? CGMainDisplayID() : connected.first ?? CGMainDisplayID()
        }
        if let input = current.inputAllowed { allowInput = input }
    }
    var body: some View {
        let status = status
        Section(L10n.render("Mac 화면을 폰으로 보기")) {
            MacScreenSharingStatusRow(status: status, displayName: status.display.map(displayName))
            if RelayIdentity.current.isClone,
                status.isUnreadable || KeychainRecoveryWords.outcome(recovery.state, scope: .applicationConsent) != nil
            {
                KeychainRecoveryRow(recovery: recovery, scope: .applicationConsent) {
                    grant.refreshSaved(peer: peer)
                    syncChoices()
                }
            }
            Picker(L10n.render("공유 디스플레이"), selection: $display) {
                ForEach(displays, id: \.self) { id in Text(displayName(id)).tag(id) }
            }.settingsPopUp().disabled(status.isActive)
            Toggle(L10n.render("화면 조작도 허용"), isOn: $allowInput).disabled(status.isActive)
            if allowInput && !screenRecording.accessibilityPermitted {
                Button(L10n.render("손쉬운 사용 권한 요청")) {
                    CGReverseScreenInputPlatform.requestFromLocalUserAction()
                    screenRecording.refresh()
                }.settingsTrailing()
            }
            if !screenRecording.permitted {
                Button(L10n.render("화면 기록 권한 요청")) {
                    screenRecording.requestFromLocalUserAction()
                }.settingsTrailing()
            }
            if status.canRevoke, let target = status.revocationPeer ?? peer {
                Button(L10n.render("화면 공유 허용 해제")) { revoke(target) }.settingsTrailing()
            }
            if status.canApprove {
                Button(status.hasSavedChoice ? L10n.render("선택한 설정으로 다시 허용") : L10n.render("페어링된 폰에 화면 보기 허용")) {
                    guard let peer, let device = pairings.main?.deviceID else { return }
                    do {
                        try grant.approveDurably(
                            peer: peer, display: display, inputAllowed: allowInput,
                            stillPaired: { [weak pairings] in
                                guard let main = pairings?.main, main.deviceID == device else { return false }
                                return (try? RelayPairingCredentials(device: main, commitFloor: { _ in }).pairingID)
                                    == peer
                            })
                        notice = nil
                    } catch { notice = .approval(MacScreenApprovalNotice.after(approvalError: error)) }
                }.disabled(peer == nil || !screenRecording.permitted || allowInput && !feature.inputAvailable)
                    .settingsTrailing()
            }
            if let notice {
                Label(notice.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.render("폰의 Mac 제어에서 ‘Mac 화면 보기’를 열어 주세요. 조작은 별도로 허용하며, 허용 상태는 해제하기 전까지 이 Mac에 저장돼요."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            screenRecording.refresh()
            grant.refreshSaved(peer: peer)
            syncChoices()
        }
        .onChange(of: peer) { _, peer in grant.refreshSaved(peer: peer) }
        .onChange(of: grant.approval?.epoch) { _, _ in syncChoices() }
        .onChange(of: grant.saved) { _, _ in syncChoices() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            displayGeneration += 1
            syncChoices()
        }
    }
    @State private var notice: MacScreenApprovalNotice.Shown?
    private func revoke(_ peer: String) {
        notice = nil
        do { try grant.revokeConsent(peer: peer) } catch {
        }
    }
}

enum MacScreenSharingStatus: Equatable {
    enum Waiting: Equatable { case screenRecording, accessibility, inputUnavailable, displayMissing, connection }
    case notPaired
    case checking
    case notApproved
    case active(display: UInt32, inputAllowed: Bool)
    case viewingOnly(display: UInt32)
    case saved(display: UInt32?, inputAllowed: Bool, waiting: Waiting)
    case unreadable
    case revocationNotSaved(peer: String)

    @MainActor static func resolve(
        peer: String?, grant: MacScreenSharingGrant, screenPermitted: Bool,
        inputAvailable: Bool, displays: [UInt32], inputPermissionGranted: Bool? = nil
    ) -> Self {
        if case .revocationNotSaved(let failed) = grant.saved { return .revocationNotSaved(peer: failed) }
        guard let peer else { return .notPaired }
        if let approval = grant.approval, approval.peer == peer {
            return approval.inputAllowed && !inputAvailable
                ? .viewingOnly(display: approval.display)
                : .active(display: approval.display, inputAllowed: approval.inputAllowed)
        }
        switch grant.saved {
        case .unknown: return .checking
        case .none: return .notApproved
        case .unreadable: return .unreadable
        case .revocationNotSaved(let failed): return .revocationNotSaved(peer: failed)
        case .saved(let consent):
            guard consent.peer == peer else { return .checking }
            let display = grant.display(for: consent, among: displays)
            let waiting: Waiting =
                !screenPermitted
                ? .screenRecording
                : display == nil
                    ? .displayMissing
                    : consent.inputAllowed && !inputAvailable
                        ? (inputPermissionGranted == true ? .inputUnavailable : .accessibility)
                        : .connection
            return .saved(display: display, inputAllowed: consent.inputAllowed, waiting: waiting)
        }
    }
    var isActive: Bool {
        switch self {
        case .active, .viewingOnly: true
        default: false
        }
    }
    var hasSavedChoice: Bool { if case .saved = self { true } else { false } }
    var display: UInt32? {
        switch self {
        case .active(let display, _), .viewingOnly(let display): display
        case .saved(let display, _, _): display
        default: nil
        }
    }
    var inputAllowed: Bool? {
        switch self {
        case .active(_, let input), .saved(_, let input, _): input
        case .viewingOnly: true
        default: nil
        }
    }
    var canRevoke: Bool {
        switch self {
        case .active, .viewingOnly, .saved, .unreadable, .revocationNotSaved: true
        default: false
        }
    }
    var canApprove: Bool {
        switch self {
        case .notApproved, .saved: true
        default: false
        }
    }
    var revocationPeer: String? { if case .revocationNotSaved(let peer) = self { peer } else { nil } }
    var isUnreadable: Bool { if case .unreadable = self { true } else { false } }
    var isProblem: Bool {
        switch self {
        case .unreadable, .revocationNotSaved, .viewingOnly: true
        case .saved(_, _, let waiting): waiting != .connection
        default: false
        }
    }
    var title: String {
        switch self {
        case .notPaired: L10n.render("페어링된 폰 없음")
        case .checking: L10n.render("저장된 허용 확인 중")
        case .notApproved: L10n.render("허용 안 함")
        case .active(_, let input): input ? L10n.render("공유 준비됨, 보기와 조작") : L10n.render("공유 준비됨, 보기만")
        case .viewingOnly: L10n.render("공유 준비됨, 보기만 가능")
        case .saved(_, let input, _): input ? L10n.render("허용 저장됨, 보기와 조작") : L10n.render("허용 저장됨, 보기만")
        case .unreadable: L10n.render("저장된 허용 상태를 읽지 못함")
        case .revocationNotSaved: L10n.render("허용 해제가 저장되지 않음")
        }
    }
    var detail: String {
        switch self {
        case .notPaired: L10n.render("폰을 페어링하면 화면 보기를 허용할 수 있어요.")
        case .checking: L10n.render("이 Mac에 저장된 화면 공유 허용 상태를 확인하고 있어요.")
        case .notApproved: L10n.render("디스플레이를 고른 뒤 허용하면 해제하기 전까지 저장돼요.")
        case .active: L10n.render("폰에서 이 디스플레이를 볼 수 있어요.")
        case .viewingOnly: L10n.render("화면 보기는 계속돼요. 조작하려면 입력 권한을 확인해 주세요.")
        case .saved(_, _, .screenRecording):
            L10n.render("화면 기록 권한을 확인하지 못해 멈췄어요. 이미 허용했다면 앱을 완전히 끈 뒤 다시 열어 주세요. 저장된 화면 공유 허용 상태는 유지돼요.")
        case .saved(_, _, .displayMissing): L10n.render("허용한 디스플레이가 연결되어 있지 않아 멈췄어요. 다시 연결하면 이어져요.")
        case .saved(_, _, .accessibility):
            L10n.render("폰이 다시 연결되면 화면 보기는 이어져요. 조작하려면 입력 권한을 확인해 주세요. 이미 허용했다면 앱을 완전히 끈 뒤 다시 열어 주세요.")
        case .saved(_, _, .inputUnavailable):
            L10n.render("폰이 다시 연결되면 화면 보기는 이어져요. 운영체제 권한은 허용됐지만 잠금이나 보안 입력 때문에 지금은 조작할 수 없어요.")
        case .saved(_, _, .connection): L10n.render("폰이 다시 연결되면 저장된 허용 설정으로 자동 연결돼요.")
        case .unreadable: L10n.render("허용 상태를 확인할 수 없어 공유를 멈췄어요. 잠시 후 다시 확인하거나 허용을 해제할 수 있어요.")
        case .revocationNotSaved: L10n.render("화면 공유는 멈췄지만 허용 해제를 저장하지 못했어요. 다시 해제해 주세요.")
        }
    }
}

struct MacScreenSharingStatusRow: View {
    let status: MacScreenSharingStatus
    let displayName: String?
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            Label(
                status.title,
                systemImage: status.isProblem
                    ? "exclamationmark.triangle.fill"
                    : status.isActive ? "checkmark.circle.fill" : "rectangle.on.rectangle"
            )
            .foregroundStyle(status.isProblem ? AnyShapeStyle(RelayStatusColor.warning) : AnyShapeStyle(.primary))
            if let displayName { Text(displayName).font(.caption).foregroundStyle(.secondary) }
            Text(status.detail).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

enum MacScreenApprovalNotice: Equatable {
    case notReady
    case pairingChanging
    case notSaved
    enum Shown: Equatable {
        case approval(MacScreenApprovalNotice)
        var text: String {
            switch self {
            case .approval(.notReady): L10n.render("허용하지 못했어요. 페어링, 화면 기록 권한, 선택한 디스플레이를 확인해 주세요.")
            case .approval(.pairingChanging): L10n.render("기기 정보를 정리하는 중이라 지금은 허용할 수 없어요. 잠시 후 다시 시도해 주세요.")
            case .approval(.notSaved): L10n.render("허용 상태를 저장하지 못해 화면 공유를 시작하지 못했어요. 다시 시도해 주세요.")
            }
        }
    }
    static func after(approvalError error: any Error) -> Self {
        switch error as? MacApplicationConsentStore.Failure {
        case .invalidScope?: .notReady
        case .fenced?: .pairingChanging
        case nil: .notSaved
        }
    }
}
