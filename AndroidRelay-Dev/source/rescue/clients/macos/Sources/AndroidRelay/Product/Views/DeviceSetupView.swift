import AndroidRelayCore
import SwiftUI

struct SetupPhoneUpdatePrompt: View {
    @ObservedObject var mobile: MobileDataController
    @ObservedObject var service: ProductService
    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        if mobile.phoneUpdateRequired || service.connectionIssue == .phoneUpdateRequired {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(ScreenGatewayIssue.updatePhone.title).font(.callout).fixedSize(
                        horizontal: false, vertical: true)
                    Text(L10n.render("USB나 같은 Wi-Fi로 연결하면 이 과정에서 폰 앱을 업데이트해요."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct DeviceSetupView: View {
    @ObservedObject var setup: DeviceSetupController
    @ObservedObject var connection: ConnectionController
    var mobile: MobileDataController? = nil
    var service: ProductService? = nil
    var keychainRecovery: CloneKeychainMigrationController? = nil
    var relayEnrollment: RelayEnrollmentController? = nil
    var previouslyConnected = false
    var startsAtLogin = false
    var openScreen: () -> Void = {
        NotificationCenter.default.post(name: Notification.Name("AndroidRelay.shell.openScreen"), object: nil)
    }
    @Environment(\.dismiss) private var dismiss
    @State private var wireless = true
    @State private var pairingAddress = ""
    @State private var pairingCode = ""
    @State private var connectionAddress = ""
    @State private var usbSerial: String?
    @State private var discoveredID: String?
    @State private var manualExpanded = false
    @State private var work: Task<Void, Never>?

    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxl) {
            Text(L10n.render("폰 연결")).font(.title2.bold())
            progress
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                    if setup.stage == .ready {
                        completion
                    } else {
                        if let mobile {
                            if let service { SetupPhoneUpdatePrompt(mobile: mobile, service: service) }
                            RelayEnrollmentNotice(mobile: mobile, enrollment: relayEnrollment)
                        }
                        if connection.usesForeignADB {
                            PhoneControlNeedRow(need: .serverConflict) { _ in Task { await connection.refresh() } }
                        } else {
                            RelayViewChoice(title: L10n.render("연결 방식"), choices: [true, false], selection: $wireless) {
                                $0 ? L10n.render("무선") : L10n.render("USB")
                            }.disabled(setup.busy)
                            if wireless { wirelessSteps } else { usbSteps }
                        }
                    }
                    SetupStepMessage(readiness: setup.readiness, busy: setup.busy, message: setup.message)
                    SetupReadinessStatus(readiness: setup.readiness)
                    SetupReadinessRetry(
                        readiness: setup.readiness, started: setup.pairingResult?.didStart == true,
                        busy: setup.busy
                    ) { work = Task { await setup.retryReadiness() } }
                    if let outcome = SetupPairingOutcome.resolve(setup.pairingResult) {
                        SetupPairingOutcomeView(outcome: outcome)
                    } else if let problem = setup.problem {
                        Text(problem).foregroundStyle(RelayStatusColor.danger).textSelection(.enabled)
                        if let keychainRecovery, RelayIdentity.current.isClone,
                            KeychainRecoveryWords.isKeychainProblem(problem)
                        {
                            KeychainRecoveryRow(recovery: keychainRecovery, scope: .pairings)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: RelayMetrics.Spacing.m) {
                if setup.stage != .prepare {
                    Button(L10n.render("이전")) {
                        setup.returnTo(setup.stage.previous(wireless: wireless))
                    }.disabled(setup.busy)
                }
                Spacer(minLength: 0)
                if setup.stage == .ready {
                    Button(L10n.render("완료")) { dismiss() }.relayCancelAction()
                    Button(L10n.render("폰 화면 열기")) {
                        dismiss()
                        openScreen()
                    }
                    .buttonStyle(RelayActionButtonStyle(prominent: true))
                } else {
                    Button(L10n.render("닫기")) {
                        work?.cancel()
                        dismiss()
                    }.relayCancelAction()
                    if !connection.usesForeignADB { forwardButtons }
                }
            }
        }
        .padding(RelayMetrics.Spacing.xxxl)
        .frame(
            minWidth: RelayMetrics.Size.shellSetupMinimumWidth, idealWidth: RelayMetrics.Size.shellSetupIdealWidth,
            minHeight: RelayMetrics.Size.shellSetupMinimumHeight, idealHeight: RelayMetrics.Size.shellSetupIdealHeight
        )
        .interactiveDismissDisabled(setup.busy)
        .staysWhenChanged([pairingAddress, pairingCode, connectionAddress], saving: setup.busy)
        .onAppear { setup.begin(previouslyConnected: previouslyConnected) }
        .onDisappear { pairingCode = "" }
        .task(id: "\(wireless)/\(connection.usesForeignADB)/\(setup.stage)") {
            guard wireless, !connection.usesForeignADB, setup.stage.step == 1 else { return }
            await setup.discover()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await setup.discover(quietly: true)
            }
        }
        .onChange(of: availablePhones.map(\.id)) { _, ids in
            if let discoveredID, !ids.contains(discoveredID) { self.discoveredID = nil }
            chooseTheOnlyPhone()
        }
        .onChange(of: setup.stage) { _, _ in
            discoveredID = nil
            pairingCode = ""
            chooseTheOnlyPhone()
        }
        .onChange(of: wireless) { _, _ in
            discoveredID = nil
            setup.returnTo(.prepare)
        }
    }

    private var progress: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            ForEach(Array([L10n.render("폰 준비"), L10n.render("페어링"), L10n.render("완료")].enumerated()), id: \.offset) {
                index, title in
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    Image(
                        systemName: setup.stage.hasCompletedStep(index)
                            ? "checkmark.circle.fill" : "\(index + 1).circle")
                    Text(title)
                }
                .foregroundStyle(index == setup.stage.step ? Color.accentColor : Color.secondary)
                .font(.callout.weight(index == setup.stage.step ? .semibold : .regular))
                .fixedSize()
                if index < 2 {
                    Capsule().fill(Color(nsColor: .separatorColor)).frame(height: 1).frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.render("연결 단계 \(setup.stage.step + 1)/3"))
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
            Text("\(number).").monospacedDigit()
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var wirelessSteps: some View {
        if setup.stage == .prepare {
            Text(L10n.render("Mac과 폰을 같은 Wi-Fi에 연결해 주세요. Android 11 이상에서는 USB 없이 설정할 수 있어요."))
            instruction(1, L10n.render("설정 > 휴대전화 정보 > 소프트웨어 정보 > 빌드번호를 7번 눌러 주세요. 개발자 옵션이 이미 켜져 있으면 건너뛰어 주세요."))
            instruction(2, L10n.render("설정 > 개발자 옵션 > 무선 디버깅을 켜 주세요."))
            instruction(3, L10n.render("무선 디버깅 > 페어링 코드로 기기 페어링을 눌러 주세요."))
            Text(L10n.render("갤럭시에서 디버깅을 켤 수 없으면 설정 > 보안 및 개인정보 보호 > 보안 위험 자동 차단을 꺼 주세요.")).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(
                setup.stage == .pair
                    ? L10n.render("발견된 폰을 선택하고 폰에 표시된 코드를 입력해 주세요.")
                    : setup.pairedHost != nil && setup.busy
                        ? L10n.render("페어링했어요. 연결을 마칠 때까지 잠시 기다려 주세요.")
                        : setup.pairedHost != nil
                            ? L10n.render("페어링했어요. 이어서 연결할 폰을 선택해 주세요.")
                            : L10n.render("이미 연결한 폰을 선택해 주세요."))
            discoveredPhones
            if setup.stage == .pair {
                SecureField(L10n.render("6자리 페어링 코드"), text: $pairingCode).textFieldStyle(.roundedBorder)
            }
            DisclosureGroup(
                L10n.render("IP 주소와 포트 직접 입력"),
                isExpanded: Binding(
                    get: { manualExpanded || availablePhones.isEmpty || !typedText.isEmpty },
                    set: { manualExpanded = $0 })
            ) {
                if setup.stage == .pair {
                    TextField(L10n.render("페어링 IP 주소:포트, 예: 192.168.0.8:37123"), text: $pairingAddress)
                } else {
                    Text(L10n.render("무선 디버깅 기본 화면의 연결 주소를 입력해 주세요. 페어링 포트와 달라요."))
                        .font(.caption).foregroundStyle(.secondary)
                    TextField(L10n.render("연결 IP 주소:포트, 예: 192.168.0.8:40567"), text: $connectionAddress)
                }
                if let line = WirelessSetupHint.addressLine(typedText, allowRouted: allowsRoutedAddress) {
                    Text(line.text).font(.caption)
                        .foregroundStyle(line.problem ? RelayStatusColor.danger : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textFieldStyle(.roundedBorder)
            if !setup.busy, !missing.isEmpty {
                Text(missing.joined(separator: " ")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var typedText: String {
        (setup.stage == .pair ? pairingAddress : connectionAddress).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var missing: [String] {
        WirelessSetupHint.missing(
            pairing: setup.stage == .pair, address: selectedAddress, typed: !typedText.isEmpty, code: pairingCode,
            allowRouted: allowsRoutedAddress)
    }
    private var allowsRoutedAddress: Bool { setup.stage != .pair && setup.allowsRoutedConnectionAddress }
    private var availablePhones: [SetupDiscoveredPhone] {
        setup.discoveredPhones.filter {
            $0.kind == (setup.stage == .pair ? .pairing : .connection)
                && (setup.stage == .pair || setup.pairedHost == nil || $0.endpoint.host == setup.pairedHost)
        }
    }
    private func chooseTheOnlyPhone() {
        guard discoveredID == nil, setup.stage == .pair || setup.pairedHost != nil, availablePhones.count == 1 else {
            return
        }
        discoveredID = availablePhones[0].id
    }
    private var selectedAddress: String {
        if !typedText.isEmpty { return typedText }
        return availablePhones.first { $0.id == discoveredID }?.endpoint.description ?? ""
    }
    private var discoveredPhones: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if availablePhones.isEmpty {
                Text(
                    connection.localNetworkProblem
                        ?? (setup.stage == .pair
                            ? L10n.render("아직 찾은 폰이 없어요. 폰의 페어링 화면을 확인해 주세요.")
                            : L10n.render("아직 찾은 폰이 없어요. 폰의 무선 디버깅이 켜져 있는지 확인해 주세요."))
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(L10n.render("발견된 폰"), selection: $discoveredID) {
                    Text(L10n.render("기기 선택")).tag(String?.none)
                    ForEach(availablePhones) { phone in Text(phone.name).tag(Optional(phone.id)) }
                }
                .pickerStyle(.radioGroup).disabled(setup.busy || !typedText.isEmpty)
            }
            HStack {
                Button(L10n.render("새로고침")) { Task { await setup.discover() } }
                    .disabled(setup.discovering || setup.busy)
                if connection.localNetworkProblem != nil {
                    Button(L10n.render("시스템 설정 열기")) {
                        guard
                            let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
                        else { return }
                        NSWorkspace.shared.open(url)
                    }
                }
                if setup.discovering { ProgressView().controlSize(.small) }
            }
        }
    }
    private var usbSteps: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            instruction(1, L10n.render("폰 설정 > 휴대전화 정보 > 소프트웨어 정보 > 빌드번호를 7번 눌러 주세요."))
            instruction(2, L10n.render("설정 > 개발자 옵션 > USB 디버깅을 켜고 USB 케이블로 Mac에 연결해 주세요."))
            instruction(3, L10n.render("폰의 USB 디버깅 허용 창에서 이 Mac을 허용해 주세요."))
            Text(L10n.render("갤럭시에서 디버깅을 켤 수 없으면 설정 > 보안 및 개인정보 보호 > 보안 위험 자동 차단을 꺼 주세요.")).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker(L10n.render("폰"), selection: $usbSerial) {
                Text(
                    usbPhones.isEmpty && connection.waitingForUSBApproval
                        ? L10n.render("폰에서 USB 디버깅을 허용해 주세요")
                        : L10n.render("기기 선택")
                ).tag(String?.none)
                ForEach(usbPhones) { device in
                    Text(device.displayName).tag(Optional(device.serial))
                }
            }.disabled(setup.busy)
                .onChange(of: usbPhones.map(\.serial)) { _, serials in
                    if let usbSerial, !serials.contains(usbSerial) { self.usbSerial = nil }
                }
            Button(L10n.render("새로고침")) { Task { await connection.refresh() } }.disabled(setup.busy)
        }
    }

    @ViewBuilder private var forwardButtons: some View {
        if wireless {
            if setup.stage == .prepare {
                Button(L10n.render("이미 연결한 적 있어요")) { setup.stage = .connect }
                Button(L10n.render("다음")) { setup.stage = .pair }.buttonStyle(RelayActionButtonStyle(prominent: true))
                    .relayDefaultAction()
            } else {
                Button(
                    setup.stage == .pair
                        ? L10n.render("인증하고 연결")
                        : setup.allowsRoutedConnectionAddress ? L10n.render("연결") : L10n.render("앱 설치 및 연결")
                ) {
                    guard
                        let address = WirelessSetupContract.typedAddress(
                            selectedAddress, allowRoutedAddress: allowsRoutedAddress)
                    else { return }
                    if setup.stage == .pair {
                        let code = pairingCode
                        pairingCode = ""
                        work = Task { await setup.pair(address: address, code: code) }
                    } else {
                        work = Task { await setup.connect(address: address) }
                    }
                }
                .buttonStyle(RelayActionButtonStyle(prominent: true)).relayDefaultAction()
                .disabled(setup.installBusy || !missing.isEmpty)
            }
        } else {
            Button(L10n.render("앱 설치 및 연결")) {
                guard let usbSerial else { return }
                setup.stage = .connect
                work = Task { await setup.useUSB(serial: usbSerial) }
            }.buttonStyle(RelayActionButtonStyle(prominent: true)).relayDefaultAction()
                .disabled(setup.installBusy || !usbPhones.contains { $0.serial == usbSerial })
        }
    }
    private var usbPhones: [AndroidDevice] {
        connection.devices.filter { $0.isReady && RelayIdentity.current.allowsSetupTransport($0.transport) }
    }
    private var completion: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Label(L10n.render("폰 연결 완료"), systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(
                RelayStatusColor.success)
            Text(L10n.render("폰 앱에서 사용할 기능의 권한을 확인해 주세요."))
            Text(L10n.render("폰 앱의 설정 > 연결에서 여러 Mac을 함께 연결하거나 사용할 Mac을 전환할 수 있어요."))
                .fixedSize(horizontal: false, vertical: true)
            if let service {
                LiveSetupPermissionList(readiness: setup.readiness, service: service)
            } else {
                SetupPermissionList(status: setup.readiness.permissions)
            }
            Text(L10n.render("허용하지 않은 기능은 나중에 폰 앱에서 켤 수 있어요."))
                .font(.caption).foregroundStyle(.secondary)
            if startsAtLogin {
                Text(L10n.render("Mac에 로그인하면 \(ProductName.app)이 자동으로 시작해요. 설정에서 끌 수 있어요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SetupPairingOutcome: Equatable {
    let saved: String
    let failure: String
    let advice: String?

    static func resolve(_ result: LocalPairingResult?) -> Self? {
        guard case .failed(let step, _, .some) = result else { return nil }
        let saved = L10n.render("연결은 저장됐어요.")
        switch step {
        case .openingCompanion:
            return Self(
                saved: saved, failure: L10n.render("폰 앱을 열지 못했어요."),
                advice: L10n.render("폰에서 \(ProductName.app)을 직접 열어 주세요."))
        case .startingRelay:
            return Self(saved: saved, failure: L10n.render("릴레이를 시작하지 못했어요."), advice: nil)
        case .checkingDevice, .savingPending, .enrollingRelay, .provisioningPhone, .savingPairing:
            return Self(saved: saved, failure: L10n.render("연결 설정을 마치지 못했어요."), advice: nil)
        }
    }
}

struct SetupPairingOutcomeView: View {
    let outcome: SetupPairingOutcome
    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
            Label(outcome.saved, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            Text(outcome.failure).foregroundStyle(RelayStatusColor.danger).fixedSize(horizontal: false, vertical: true)
            if let advice = outcome.advice {
                Text(advice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

enum WirelessSetupHint {
    struct Line: Equatable {
        let text: String
        let problem: Bool
    }

    static func addressLine(_ typed: String, allowRouted: Bool = false) -> Line? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let address = WirelessSetupContract.typedAddress(text, allowRoutedAddress: allowRouted) {
            return Line(text: L10n.render("\(address)로 연결"), problem: false)
        }
        if WirelessSetupContract.typedAddress(text, allowRoutedAddress: true) != nil {
            return Line(
                text: L10n.render("이 Wi-Fi의 주소로는 연결할 수 없어요. USB로 연결하거나 집 Wi-Fi 같은 다른 네트워크를 써 주세요."), problem: true)
        }
        return Line(text: L10n.render("숫자 IP:포트 형식으로 입력해 주세요(예: 192.168.0.8:37123)"), problem: true)
    }

    static func missing(pairing: Bool, address: String, typed: Bool, code: String, allowRouted: Bool = false)
        -> [String]
    {
        var result: [String] = []
        if WirelessSetupContract.typedAddress(address, allowRoutedAddress: allowRouted) == nil {
            if !typed {
                result.append(L10n.render("발견된 폰을 고르거나 IP 주소와 포트를 입력해 주세요."))
            } else {
                result.append(
                    WirelessSetupContract.typedAddress(address, allowRoutedAddress: true) == nil
                        ? L10n.render("주소를 숫자 IP:포트 형식으로 입력해 주세요.") : L10n.render("이 주소로는 연결할 수 없어요."))
            }
        }
        if pairing, WirelessSetupContract.codeInput(code) == nil {
            result.append(L10n.render("폰에 표시된 6자리 코드를 입력해 주세요."))
        }
        return result
    }
}
