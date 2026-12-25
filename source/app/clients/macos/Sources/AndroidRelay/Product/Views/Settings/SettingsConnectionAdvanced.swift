import AndroidRelayCore
import SwiftUI

struct SettingsConnectionAdvanced: View {
    let root: ProductRoot
    @ObservedObject private var service: ProductService
    @ObservedObject private var connection: ConnectionController
    @ObservedObject private var mobile: MobileDataController
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var activity: ActivityCenter
    @State private var routeRunning = false
    @State private var routeOutcome: ConnectionRouteOutcome?
    @State private var pairingSerial: String?
    @State private var pairingMessage: String?
    @State private var addressDraft: String?
    @State private var serverDraft: String?
    @State private var serverProblem: String?
    @FocusState private var editingServer: Bool
    @State private var confirmsLegacyWiFi = false
    @State private var confirmsNetworkChoicesReset = false
    @Environment(\.dismiss) private var dismiss

    init(root: ProductRoot) {
        self.root = root
        service = root.service
        connection = root.connection
        mobile = root.mobileData
        pairings = root.pairings
        prefs = root.preferences
        activity = root.activity
    }

    private func runRoute(onStart: () -> Void = {}, _ operation: @escaping () async -> Void) {
        guard !routeRunning else { return }
        guard !connection.usesForeignADB else {
            routeOutcome = .foreignADB
            return
        }
        routeOutcome = nil
        routeRunning = true
        onStart()
        Task {
            await operation()
            routeRunning = false
            routeOutcome = ConnectionRouteOutcome(error: activity.errorMessage)
        }
    }
    private func connectAddress() {
        runRoute(onStart: {
            if let addressDraft { connection.endpointInput = addressDraft }
            addressDraft = nil
        }) { await connection.connectEndpoint() }
    }
    private func saveServer() {
        guard let draft = serverDraft?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard draft.isEmpty || RelayConnectionConfiguration.acceptsServer(draft) else {
            serverProblem = MobileDataError.invalidServer.errorDescription
            return
        }
        prefs.setRelayServerURL(draft)
        serverDraft = nil
        serverProblem = nil
    }
    var body: some View {
        VStack(spacing: 0) {
            SettingsDetail(title: L10n.render("연결 고급 설정")) {
                Form {
                    Section(L10n.render("연결 방식")) {
                        Picker(
                            L10n.render("경로 선택"),
                            selection: Binding(
                                get: { prefs.policy.transportSelection },
                                set: { prefs.setTransportSelection($0) }
                            )
                        ) {
                            ForEach(ProductTransportSelection.allCases, id: \.self) { selection in
                                Text(Self.routeTitle(selection)).tag(selection)
                            }
                        }.settingsPopUp().disabled(!prefs.canEdit).settingsSearchTarget("route-policy")
                        ConnectionRouteRows(root: root)
                        if prefs.policy.developer { DeveloperScreenModeSettings(prefs: prefs) }
                        NativeHelp(
                            title: L10n.render("안정 우선 자동 전환"),
                            text: L10n.render(
                                "USB나 같은 Wi-Fi가 끊기면 인터넷으로 연결해요. 같은 Wi-Fi가 다시 확인되면 자동으로 돌아와요. 일시적인 끊김에 자주 바뀌지 않도록 잠시 기다려요."
                            )
                        )
                    }
                    Group {
                        Section(L10n.render("Wi-Fi")) {
                            SettingsAdaptiveRow {
                                TextField(
                                    L10n.render("폰 주소"),
                                    text: Binding(
                                        get: { addressDraft ?? connection.endpointInput },
                                        set: { addressDraft = $0 })
                                ).onSubmit(connectAddress)
                            } trailing: {
                                Button(L10n.render("이 주소로 연결"), action: connectAddress).disabled(routeRunning)
                                    .help(L10n.render("입력한 폰 주소로 연결해요."))
                            }.settingsSearchTarget("wireless")
                            Button(L10n.render("케이블에서 무선으로 전환")) {
                                runRoute { await connection.enableWirelessMode() }
                            }.settingsTrailing()
                                .disabled(connection.selectedDevice?.transport != .usb || routeRunning)
                                .settingsSearchTarget(
                                    "wireless-switch")
                            if routeRunning {
                                HStack(spacing: RelayMetrics.Spacing.m) {
                                    ProgressView().controlSize(.small)
                                    Text(activity.message).font(.callout).foregroundStyle(.secondary)
                                }
                            } else if let routeOutcome {
                                Text(routeOutcome.text).font(.callout)
                                    .foregroundStyle(
                                        routeOutcome.failed ? RelayStatusColor.danger : RelayStatusColor.supporting
                                    )
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if prefs.policy.automaticTransport {
                                LabeledContent(L10n.render("자동 다시 연결"), value: L10n.render("켬, 인터넷 사용 중에도 Wi-Fi 확인"))
                                    .settingsSearchTarget("wireless-auto")
                            } else {
                                Toggle(L10n.render("자동 다시 연결"), isOn: $connection.autoReconnectEnabled)
                                    .settingsSearchTarget("wireless-auto")
                            }
                            PhoneDebuggingControls(service: service).settingsSearchTarget("phone-debugging")
                            WirelessAdbRestoreRow(service: service)
                            NativeHelp(
                                title: L10n.render("로컬 연결"),
                                text: L10n.render(
                                    "USB 없이 처음 연결하려면 기기 추가에서 무선을 선택해 주세요. 이미 연결된 USB 기기는 케이블에서 무선으로 바꿀 수 있어요.")
                            )
                            Toggle(
                                L10n.render("기존 Wi-Fi ADB 허용"),
                                isOn: Binding(
                                    get: { connection.legacyTCPIPAllowed },
                                    set: { allow in
                                        if allow { confirmsLegacyWiFi = true } else { root.setLegacyWiFiAllowed(false) }
                                    })
                            ).settingsSearchTarget("legacy-wifi")
                            Text(L10n.render("무선 디버깅을 쓸 수 없는 폰에서만 켜 주세요. 이 방식에서는 화면 영상이 암호화되지 않아요."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Group {
                        Section(L10n.render("서버 경유")) {
                            TextField(
                                L10n.render("새 페어링의 기본 서버 주소"),
                                text: Binding(
                                    get: { serverDraft ?? prefs.policy.relayServerURL },
                                    set: { serverDraft = $0 }
                                )
                            ).focused($editingServer).onSubmit(saveServer)
                                .onChange(of: editingServer) { if !editingServer { saveServer() } }
                                .onDisappear(perform: saveServer)
                                .disabled(!prefs.canEdit).settingsSearchTarget("server")
                            if let serverProblem {
                                Text(serverProblem).font(.caption).foregroundStyle(RelayStatusColor.warning)
                            }
                            Text(L10n.render("인터넷 연결의 안내에서 주소가 채워져요. 직접 쓸 서버가 있을 때만 바꿔 주세요."))
                                .font(.caption).foregroundStyle(.secondary)
                            if let saved = pairings.main?.configuration {
                                LabeledContent(
                                    L10n.render("선택한 폰의 서버"),
                                    value: saved.localOnly
                                        ? L10n.render("서버 없음") : saved.serverURL.absoluteString)
                                LabeledContent(L10n.render("선택한 폰의 ADB 포트"), value: String(saved.screenADBPort))
                            }
                            Text(L10n.render("Wi-Fi와 모바일 데이터를 모두 써요."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Section(L10n.render("인터넷 영상 경로")) {
                            Picker(
                                L10n.render("영상 경로"),
                                selection: Binding(
                                    get: { prefs.policy.mobileScreenTransport },
                                    set: { prefs.setMobileScreenTransport($0) }
                                )
                            ) {
                                ForEach(MobileScreenTransport.allCases, id: \.self) { path in
                                    Text(path.title).tag(path)
                                }
                            }.settingsPopUp().disabled(!prefs.canEdit).settingsSearchTarget("internet-video")
                            if prefs.screenNetworkChoicesUnavailable {
                                SettingsAdaptiveRow {
                                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                                        Text(L10n.render("네트워크별 영상 경로를 읽지 못했어요"))
                                        Text(L10n.render("초기화하기 전까지는 네트워크마다 경로를 저장할 수 없어요. 위 영상 경로와 연결은 그대로 써요."))
                                            .font(.caption).foregroundStyle(.secondary).fixedSize(
                                                horizontal: false, vertical: true)
                                    }
                                } trailing: {
                                    Button(L10n.render("네트워크별 선택 초기화")) { confirmsNetworkChoicesReset = true }
                                        .disabled(!prefs.isAuthority)
                                }
                            }
                            if let choice = ScreenRouteChoicePresentation.resolve(mobile.effectiveScreenTransport) {
                                SettingsAdaptiveRow {
                                    LabeledContent(L10n.render("이 네트워크의 영상 경로"), value: choice.transport.title)
                                } trailing: {
                                    Button(L10n.render("이 네트워크 선택 지우기")) {
                                        mobile.clearScreenTransportForCurrentNetwork()
                                    }
                                    .disabled(!prefs.isAuthority)
                                }
                                Text(choice.note).font(.caption).foregroundStyle(.secondary).fixedSize(
                                    horizontal: false, vertical: true)
                            }
                            LabeledContent(L10n.render("영상 연결"), value: Self.videoState(mobile.screenPathState))
                            Text(L10n.render("다음 화면 연결부터 적용돼요.")).font(.caption).foregroundStyle(.secondary)
                            NativeHelp(
                                title: L10n.render("영상 경로"),
                                text: L10n.render(
                                    "자동과 실시간 영상은 실시간 전송을 우선해요. 일반 영상 두 설정은 같은 전송 방식을 써요. 연결 상태에 따라 직접 연결과 중계가 자동으로 바뀌어요."
                                ))
                            if prefs.policy.developer {
                                DisclosureGroup(L10n.render("화면 연결 진단")) {
                                    TextField(
                                        L10n.render("새 페어링의 기본 ADB 포트"),
                                        value: Binding(
                                            get: { prefs.policy.screenADBPort },
                                            set: { prefs.setScreenADBPort($0) }
                                        ),
                                        format: .number.grouping(.never)
                                    ).disabled(!prefs.canEdit)
                                    Text(L10n.render("일반 영상과 대체 설정은 연결 시도 횟수를 따로 세요."))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Section(L10n.render("이미 연결된 기기 등록")) {
                        let devices = connection.devices.filter {
                            $0.isReady && PairedDevice.isPersistentADBRoute($0.serial)
                        }
                        Picker(L10n.render("페어링 대상"), selection: $pairingSerial) {
                            Text(L10n.render("기기 선택")).tag(String?.none)
                            ForEach(devices) { device in
                                Text(device.displayName).tag(Optional(device.serial))
                            }
                        }.settingsPopUp()
                            .onChange(of: devices.map(\.serial), initial: true) { _, serials in
                                if let pairingSerial, !serials.contains(pairingSerial) { self.pairingSerial = nil }
                            }
                        Button(L10n.render("선택한 기기 등록")) {
                            guard let pairingSerial else { return }
                            pairingMessage = nil
                            Task {
                                await mobile.pairUsingLocalConnection(serial: pairingSerial)
                                pairingMessage = mobile.message
                            }
                        }.disabled(
                            pairingSerial == nil || mobile.isBusy || !pairings.isLoaded
                        ).settingsTrailing()
                        if let pairingMessage { Text(pairingMessage).font(.caption).foregroundStyle(.secondary) }
                    }.settingsSearchTarget("pair-existing")
                    if prefs.policy.developer {
                        Section(L10n.render("사용 모드")) {
                            LabeledContent(L10n.render("모드")) {
                                RelayViewChoice(
                                    title: L10n.render("모드"), choices: PairedDeviceMode.allCases,
                                    selection: Binding(get: { pairings.value.mode }, set: { root.setDeviceMode($0) })
                                ) {
                                    $0 == .normal ? L10n.render("주 기기") : L10n.render("시험 기기")
                                }
                            }
                            Picker(
                                L10n.render("주 기기"),
                                selection: Binding(
                                    get: { pairings.value.normal.flatMap { $0.cleanupPending == true ? nil : $0.id } },
                                    set: { root.assignDevice($0, to: .normal) })
                            ) {
                                Text(L10n.render("선택 안 됨")).tag(String?.none)
                                ForEach(
                                    pairings.value.devices.filter {
                                        $0.id != pairings.value.testDeviceID && $0.cleanupPending != true
                                    }
                                ) {
                                    Text($0.name).tag(Optional($0.id))
                                }
                            }.settingsPopUp()
                            Picker(
                                L10n.render("시험 기기"),
                                selection: Binding(
                                    get: { pairings.value.test.flatMap { $0.cleanupPending == true ? nil : $0.id } },
                                    set: { root.assignDevice($0, to: .test) })
                            ) {
                                Text(L10n.render("선택 안 됨")).tag(String?.none)
                                ForEach(
                                    pairings.value.devices.filter {
                                        $0.id != pairings.value.mainID && $0.cleanupPending != true
                                    }
                                ) {
                                    Text($0.name).tag(Optional($0.id))
                                }
                            }.settingsPopUp()
                            LabeledContent(
                                L10n.render("현재 대상"), value: pairings.main?.name ?? L10n.render("연결 대상 없음"))
                        }.disabled(!pairings.isLoaded || pairings.isLoading)
                    }
                }.formStyle(.grouped)
            }
            Divider()
            HStack {
                Spacer()
                Button(L10n.render("완료")) { dismiss() }.relayDefaultAction()
            }
            .padding(RelayMetrics.Spacing.xl)
        }.frame(
            minWidth: RelayMetrics.Size.settingsSheetMinWidth, idealWidth: RelayMetrics.Size.settingsSheetIdealWidth,
            maxWidth: .infinity,
            minHeight: RelayMetrics.Size.settingsSheetMinHeight,
            idealHeight: RelayMetrics.Size.settingsSheetIdealHeight,
            maxHeight: .infinity
        )
        .onExitCommand { dismiss() }
        .confirmationDialog(
            L10n.render("네트워크별 영상 경로를 초기화할까요?"), isPresented: $confirmsNetworkChoicesReset,
            titleVisibility: .visible
        ) {
            Button(L10n.render("초기화"), role: .destructive) { prefs.resetUnreadableScreenNetworkChoices() }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("네트워크마다 고른 영상 경로만 지워요. 읽지 못한 원래 선택은 따로 보관해요."))
        }
        .alert(L10n.render("기존 Wi-Fi ADB를 허용할까요?"), isPresented: $confirmsLegacyWiFi) {
            Button(L10n.render("허용")) { root.setLegacyWiFiAllowed(true) }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("무선 디버깅을 쓸 수 없을 때 같은 Wi-Fi에서 기존 ADB로 연결해요. 이 연결에서는 화면 영상이 암호화되지 않아요."))
        }
    }
    static func videoState(_ state: MobileDataController.ScreenPathState) -> String {
        switch state {
        case .idle: L10n.render("대기")
        case .connecting(let attempt, _): attempt > 1 ? L10n.render("다시 연결 중") : L10n.render("연결 중")
        case .ready: L10n.render("연결됨")
        case .directFailed, .relayFailed, .gatewayRejected: L10n.render("연결 안 됨")
        }
    }

    static func routeTitle(_ value: ProductTransportSelection) -> String {
        value == .localOnly ? L10n.render("USB나 같은 Wi-Fi만") : value.title
    }

}

struct ScreenRouteChoicePresentation: Equatable {
    let transport: MobileScreenTransport
    let note: String

    static func resolve(_ effective: ProductPreferences.EffectiveScreenTransport) -> Self? {
        guard effective.source == .network else { return nil }
        return Self(
            transport: effective.transport,
            note: L10n.render("이 네트워크에서는 위 영상 경로 대신 이 경로를 써요."))
    }
}

enum ConnectionRouteOutcome: Equatable {
    case done, failed(String), foreignADB

    init(error: String?) { self = error.map(Self.failed) ?? .done }

    var failed: Bool { if case .done = self { false } else { true } }
    var text: String {
        switch self {
        case .done: L10n.render("연결했어요")
        case .failed(let message): message
        case .foreignADB: L10n.render("다른 앱의 ADB를 쓰고 있어 Mac에서 연결을 바꿀 수 없어요.")
        }
    }
}
