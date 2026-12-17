import AndroidRelayCore
import SwiftUI

struct SettingsConnectionAdvanced: View {
    let root: ProductRoot
    @ObservedObject private var service: ProductService
    @ObservedObject private var connection: ConnectionController
    @ObservedObject private var mobile: MobileDataController
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var prefs: ProductPreferences
    @State private var pairingSerial: String?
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
                        }.settingsSearchTarget("route-policy")
                        ConnectionRouteRows(root: root)
                        if prefs.policy.developer { DeveloperScreenModeSettings(prefs: prefs) }
                        NativeHelp(
                            title: L10n.render("안정 우선 자동 전환"),
                            text: L10n.render(
                                "USB나 같은 Wi-Fi가 끊기면 인터넷으로 연결해요. 같은 Wi-Fi가 다시 확인되면 자동으로 돌아와요. 인터넷은 폰과 Mac의 Wi-Fi, 모바일 데이터, 핫스팟을 모두 지원해요. 일시적인 끊김에 자주 바뀌지 않도록 잠시 기다려요."
                            )
                        )
                    }
                    Group {
                        Section(L10n.render("Wi-Fi")) {
                            SettingsAdaptiveRow {
                                TextField(L10n.render("폰 주소"), text: $connection.endpointInput)
                            } trailing: {
                                Button(L10n.render("이 주소로 연결")) { Task { await connection.connectEndpoint() } }
                                    .help(L10n.render("입력한 폰 주소로 연결해요."))
                            }.settingsSearchTarget("wireless")
                            Button(L10n.render("케이블에서 무선으로 전환")) {
                                Task { await connection.enableWirelessMode() }
                            }.settingsTrailing()
                                .disabled(connection.selectedDevice?.transport != .usb).settingsSearchTarget(
                                    "wireless-switch")
                            if prefs.policy.automaticTransport {
                                LabeledContent(L10n.render("자동 다시 연결"), value: L10n.render("켬, 인터넷 사용 중에도 Wi-Fi 확인"))
                                    .settingsSearchTarget("wireless-auto")
                            } else {
                                Toggle(L10n.render("자동 다시 연결"), isOn: $connection.autoReconnectEnabled)
                                    .settingsSearchTarget("wireless-auto")
                            }
                            if service.supportsFullDebuggingControl {
                                PhoneDebuggingControls(service: service).settingsSearchTarget("phone-debugging")
                                    .settingsSearchTarget("wireless-restore")
                            } else {
                                PhoneDebuggingControls(service: service).settingsSearchTarget("phone-debugging")
                                WirelessAdbRestoreRow(service: service)
                            }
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
                                    get: { prefs.policy.relayServerURL },
                                    set: { prefs.setRelayServerURL($0) }
                                )
                            ).settingsSearchTarget("server")
                            Text(L10n.render("인터넷 연결의 안내에서 주소가 채워져요. 직접 쓸 서버가 있을 때만 바꿔 주세요."))
                                .font(.caption).foregroundStyle(.secondary)
                            if let saved = pairings.main?.configuration {
                                LabeledContent(
                                    L10n.render("선택한 폰의 서버"),
                                    value: saved.localOnly
                                        ? L10n.render("서버 없음") : saved.serverURL.absoluteString)
                                LabeledContent(L10n.render("선택한 폰의 ADB 포트"), value: String(saved.screenADBPort))
                            }
                            if let problem = prefs.loadProblem {
                                Text(problem)
                                Button(L10n.render("읽지 못한 설정 초기화")) { root.resetInvalidSettings() }.settingsTrailing()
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
                                    Text(videoTitle(path)).tag(path)
                                }
                            }.settingsSearchTarget("internet-video")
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
                                    LabeledContent(L10n.render("이 네트워크의 영상 경로"), value: videoTitle(choice.transport))
                                } trailing: {
                                    Button(L10n.render("이 네트워크 선택 지우기")) {
                                        mobile.clearScreenTransportForCurrentNetwork()
                                    }
                                    .disabled(!prefs.isAuthority)
                                }
                                Text(choice.note).font(.caption).foregroundStyle(.secondary).fixedSize(
                                    horizontal: false, vertical: true)
                            }
                            LabeledContent(L10n.render("영상 연결"), value: mobile.videoTransportStatus)
                            Text(L10n.render("다음 화면 연결부터 적용돼요.")).font(.caption).foregroundStyle(.secondary)
                            NativeHelp(
                                title: L10n.render("영상 경로"),
                                text: L10n.render(
                                    "자동은 연결 상태에 맞춰 영상 경로를 골라요. 빠름은 직접 연결을, 안정은 서버 경유를 써요. 다음 화면 연결부터 적용돼요."))
                            if prefs.policy.developer {
                                DisclosureGroup(L10n.render("화면 연결 진단")) {
                                    TextField(
                                        L10n.render("새 페어링의 기본 ADB 포트"),
                                        value: Binding(
                                            get: { prefs.policy.screenADBPort },
                                            set: { prefs.setScreenADBPort($0) }
                                        ),
                                        format: .number
                                    )
                                    Text(L10n.render("빠름: UDP 스트림, 안정: 인터넷 중계, 자동: WebRTC"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Section(L10n.render("이미 연결된 기기 등록")) {
                        Picker(L10n.render("페어링 대상"), selection: $pairingSerial) {
                            Text(L10n.render("기기 선택")).tag(String?.none)
                            ForEach(
                                connection.devices.filter {
                                    $0.isReady && PairedDevice.isPersistentADBRoute($0.serial)
                                }
                            ) { device in
                                Text(device.displayName).tag(Optional(device.serial))
                            }
                        }
                        Button(L10n.render("선택한 기기 등록")) {
                            guard let pairingSerial else { return }
                            Task { await mobile.pairUsingLocalConnection(serial: pairingSerial) }
                        }.disabled(
                            pairingSerial == nil || mobile.isBusy || !pairings.isLoaded
                        ).settingsTrailing()
                        Text(mobile.message).font(.caption).foregroundStyle(.secondary)
                    }.settingsSearchTarget("pair-existing")
                    if prefs.policy.developer {
                        Section(L10n.render("사용 모드")) {
                            Picker(
                                L10n.render("모드"),
                                selection: Binding(get: { pairings.value.mode }, set: { root.setDeviceMode($0) })
                            ) {
                                ForEach(PairedDeviceMode.allCases, id: \.self) {
                                    Text($0 == .normal ? L10n.render("주 기기") : L10n.render("시험 기기")).tag($0)
                                }
                            }.pickerStyle(.segmented)
                            Picker(
                                L10n.render("주 기기"),
                                selection: Binding(
                                    get: { pairings.value.normal?.id }, set: { root.assignDevice($0, to: .normal) })
                            ) {
                                Text(L10n.render("선택 안 됨")).tag(String?.none)
                                ForEach(
                                    pairings.value.devices.filter {
                                        $0.id != pairings.value.testDeviceID && $0.cleanupPending != true
                                    }
                                ) {
                                    Text($0.name).tag(Optional($0.id))
                                }
                            }
                            Picker(
                                L10n.render("시험 기기"),
                                selection: Binding(
                                    get: { pairings.value.test?.id }, set: { root.assignDevice($0, to: .test) })
                            ) {
                                Text(L10n.render("선택 안 됨")).tag(String?.none)
                                ForEach(
                                    pairings.value.devices.filter {
                                        $0.id != pairings.value.mainID && $0.cleanupPending != true
                                    }
                                ) {
                                    Text($0.name).tag(Optional($0.id))
                                }
                            }
                            LabeledContent(
                                L10n.render("현재 대상"), value: pairings.main?.name ?? L10n.render("연결 대상 없음"))
                        }.disabled(!pairings.isLoaded || pairings.isLoading)
                    }
                }.formStyle(.grouped)
            }
            Divider()
            HStack {
                Spacer()
                Button(L10n.render("완료")) { dismiss() }.keyboardShortcut(.defaultAction)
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
    static func routeTitle(_ value: ProductTransportSelection) -> String {
        switch value {
        case .automaticStable: L10n.render("자동, 안정 우선")
        case .localOnly: L10n.render("USB나 같은 Wi-Fi만")
        case .directOnly: L10n.render("서버 경유만")
        }
    }
    private func videoTitle(_ value: MobileScreenTransport) -> String {
        switch value {
        case .automatic: L10n.render("자동")
        case .realtime: L10n.render("실시간 영상")
        case .directStream: L10n.render("빠름(직접 연결)")
        case .relay: L10n.render("안정(서버 경유)")
        }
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
