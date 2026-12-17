import AndroidRelayCore
import SwiftUI

private struct ScreenIdlePreferences: View {
    @ObservedObject var protection: ScreenProtectionController
    var internet = false
    var body: some View {
        Picker(L10n.render("조작 없으면 자동 절전"), selection: $protection.idleMinutes) {
            Text(L10n.render("끄기")).tag(0)
            ForEach(ScreenProtectionController.idleMinuteChoices.filter { $0 > 0 }, id: \.self) { minutes in
                Text(L10n.render("\(minutes)분")).tag(minutes)
            }
        }.help(L10n.render("폰이나 Mac 화면을 조작하지 않으면 선택한 시간 뒤 다시 가려요. 가리기를 직접 해제했을 때는 다시 가리지 않아요."))
        if protection.idleMinutes > 0, !ScreenProtectionRoute.resolve(protection, internet: internet).readsPhoneActivity
        {
            Text(L10n.render("인터넷 연결에서는 폰 사용 여부를 확인할 수 없어 자동으로 다시 가리지 않아요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Picker(L10n.render("가리기 해제 후"), selection: $protection.releaseBehavior) {
            ForEach(ScreenGuardReleaseBehavior.allCases, id: \.self) { behavior in
                Text(behavior.title).tag(behavior)
            }
        }.help(L10n.render("가리기 해제와 화면 보기 종료에 적용돼요. 화면이 꺼진 뒤의 잠금은 폰 설정을 따라요."))
    }
}
private struct ScreenProtectionRows: View {
    @ObservedObject var controller: MirroringController
    var internet = false
    var body: some View {
        Section {
            ScreenIdlePreferences(protection: controller.protection, internet: internet).settingsSearchTarget(
                "screen-idle")
            ScreenProtectionStatus(
                protection: controller.protection, internet: internet,
                openSettings: { Task { await controller.openProtectionSettings() } },
                openUpdate: { SettingsNavigator.open(.updates) }
            )
            .settingsSearchTarget("screen-protection-status")
        }
    }
}
private struct MirrorQualityRows: View {
    @ObservedObject var controller: MirroringController
    @ObservedObject var preferences: ProductPreferences
    var body: some View {
        Group {
            if controller.state.isActive { MirrorSessionRows(controller: controller) }
            if preferences.policy.developer || controller.options.viewOnlyProjection {
                Section {
                    Toggle(isOn: $controller.options.viewOnlyProjection) {
                        FeatureTitle(title: L10n.render("화면 공유로 보기"), beta: true)
                    }
                    .settingsSwitch()
                    .disabled(controller.state.isActive)
                    .help(L10n.render("폰에서 화면 공유를 허용한 뒤 다시 열어 주세요."))
                } footer: {
                    Text(L10n.render("보기 전용입니다. 원격 조작, 화면 가리기, 소리는 지원하지 않습니다."))
                }.settingsSearchTarget("screen-capture-route")
            }
            Section(L10n.render("USB 및 Wi-Fi 화질")) {
                Picker(L10n.render("영상 해상도"), selection: $controller.options.maxSize) {
                    Text("1280 px").tag(1280)
                    Text("1920 px").tag(1920)
                    Text("2560 px").tag(2560)
                }
                Picker(L10n.render("데이터 상한"), selection: $controller.options.videoBitRateMbps) {
                    ForEach(MirrorQualityPreferences.bitratesMbps, id: \.self) { megabits in
                        Text("\(megabits) Mbps").tag(megabits)
                    }
                }
                Picker(L10n.render("프레임"), selection: $controller.options.maxFPS) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Picker(L10n.render("코덱"), selection: $controller.options.videoCodec) {
                    ForEach(ScrcpyVideoCodec.allCases, id: \.self) { codec in Text(codec.label).tag(codec) }
                }
                if controller.state.isActive, let active = controller.streamQuality,
                    MirrorActiveQuality.differs(saved: controller.options, active: active)
                {
                    LabeledContent(L10n.render("지금 화면"), value: MirrorActiveQuality.summary(active))
                    Text(L10n.render("다음 화면 연결부터 적용")).font(.caption).foregroundStyle(.secondary)
                }
            }.settingsSearchTarget("screen-quality")
            SettingsInternetQualitySection(prefs: preferences)
        }
    }
}

private struct MirrorControlRows: View {
    @ObservedObject var controller: MirroringController
    @ObservedObject var preferences: ProductPreferences
    private var languageSyncDetail: String {
        L10n.render("화면 창에서 Mac의 입력 언어를 바꾸면 폰 키보드도 한글 또는 영어로 바꿔요. 폰 키보드에 한글이 설정되어 있어야 해요.")
    }
    var body: some View {
        Group {
            Section(L10n.render("조작")) {
                Toggle(L10n.render("Mac 한/영 전환에 폰 키보드 맞추기"), isOn: $controller.options.keyboardLanguageSync)
                    .settingsSwitch()
                    .help(languageSyncDetail)
                    .settingsSearchTarget("keyboard-language")
                sensitivityRow(
                    title: L10n.render("트랙패드 스크롤 감도"),
                    value: Binding(
                        get: { preferences.policy.trackpadSensitivity },
                        set: { preferences.setTrackpadSensitivity($0) }
                    ), range: ScrcpyOptions.trackpadSensitivityRange
                ).settingsSearchTarget("trackpad")
                sensitivityRow(
                    title: L10n.render("휠 스크롤 감도"),
                    value: Binding(
                        get: { preferences.policy.scrollSensitivity },
                        set: { preferences.setScrollSensitivity($0) }
                    ), range: ScrcpyOptions.scrollSensitivityRange
                ).settingsSearchTarget("mouse-wheel")
            }
        }
    }
    private func sensitivityRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(RelayFormat.settingsPercent(value.wrappedValue)).monospacedDigit().fixedSize()
            }
            Slider(value: value, in: range, step: SettingsControlChoices.sensitivityStep)
                .accessibilityLabel(title)
                .accessibilityValue(RelayFormat.settingsPercent(value.wrappedValue))
                .disabled(!preferences.isAuthority)
        }
    }

}

private struct MirrorSessionRows: View {
    @ObservedObject var controller: MirroringController
    var body: some View {
        Section(L10n.render("지금 화면 연결")) {
            if controller.transportWarning == .legacyWiFiADB {
                Label(L10n.render("이 연결에서는 화면 영상이 암호화되지 않아요."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(RelayStatusColor.warning).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(
                MirrorQualityPresentation.rows(quality: controller.streamQuality, decoder: controller.decoderSelection)
            ) { row in
                LabeledContent(row.title, value: row.value)
            }
            if let screenOff = MirrorScreenOffCopy.text(controller.screenOffRequest) {
                LabeledContent(L10n.render("폰 화면 끄기"), value: screenOff)
            }
        }
    }
}

struct SettingsScreenPage: View {
    @ObservedObject private var controller: MirroringController
    @ObservedObject private var protection: ScreenProtectionController
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var pairings: PairedDeviceStore
    private let root: ProductRoot
    private let isVisible: Bool
    @StateObject private var unlockSettings: RecordedUnlockSettingsModel

    init(root: ProductRoot, isVisible: Bool = true) {
        controller = root.mirror
        protection = root.mirror.protection
        prefs = root.preferences
        service = root.service
        pairings = root.pairings
        self.root = root
        self.isVisible = isVisible
        _unlockSettings = StateObject(wrappedValue: RecordedUnlockSettingsModel(port: root.recordedUnlock))
    }

    private var unlockDetail: String {
        L10n.text("잠긴 폰 화면을 열 때 기록한 입력을 한 번 실행해요. 끄면 자동으로 입력하지 않아요. 기록은 이 Mac의 키체인에만 저장돼요.")
    }

    var body: some View {
        Form {
            SettingsPageTopSection()
            Section(L10n.render("폰 화면")) {
                Toggle(L10n.render("미러링 중 폰 화면 가리기"), isOn: ScreenCoverSwitch.binding(controller))
                    .settingsSwitch()
                    .disabled(!prefs.isAuthority)
                    .help(L10n.render("폰만 검게 가려요. Mac 화면은 그대로예요") + "\n" + L10n.render("폰 화면 가리기 설정은 지금 열린 화면에도 적용돼요."))
                    .settingsSearchTarget("screen-cover")
                Toggle(
                    isOn: Binding(
                        get: { unlockSettings.enabled },
                        set: { value in
                            Task {
                                await unlockSettings.select(deviceID: pairings.main?.deviceID)
                                await unlockSettings.setEnabled(value)
                            }
                        })
                ) {
                    FeatureTitle(title: L10n.render("자동 잠금 해제"), beta: true)
                }
                .settingsSwitch()
                .disabled(!prefs.isAuthority || pairings.main?.deviceID == nil || unlockSettings.busy)
                .help(unlockDetail)
                .settingsSearchTarget("recorded-unlock")
                if unlockSettings.canRecord || unlockSettings.isRunning || unlockSettings.enabled
                    || unlockSettings.hasStoredInput || unlockSettings.failure != nil
                {
                    RecordedUnlockRows(model: unlockSettings, allowed: service.allows(.screen) && prefs.isAuthority)
                }
                if prefs.policy.developer {
                    LabeledContent(L10n.render("Mac이 잠기거나 잠들면"), value: L10n.render("폰 화면 끄기"))
                        .settingsSearchTarget("mac-away")
                    LabeledContent(L10n.render("화면이 안 올 때"), value: L10n.render("자동 다시 연결"))
                        .settingsSearchTarget("screen-recovery")
                }
            }
            ScreenProtectionRows(
                controller: controller,
                internet: controller.preparedGatewayDeviceID != nil || service.activeTransport == .mobileData)
            if prefs.policy.developer { EngineSelectionSettings(mirror: controller) }
            MirrorQualityRows(controller: controller, preferences: prefs)
            MirrorToolbarSettings(hub: root.uiControls, developer: prefs.policy.developer)
            MouseMappingSettings(hub: root.uiControls)
            MirrorControlRows(controller: controller, preferences: prefs)
        }
        .formStyle(.grouped)
        .task(id: pairings.main?.deviceID) { await unlockSettings.select(deviceID: pairings.main?.deviceID) }
        .task(id: isVisible) {
            guard isVisible else { return }
            while !Task.isCancelled {
                unlockSettings.refreshAvailability()
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
    }
}

struct SettingsCallsPage: View {
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var phone: ProductPhoneModel
    @ObservedObject private var overlay: CallOverlayPreferences
    @ObservedObject private var notifications: RelayUserNotifications
    private let bluetooth: BluetoothCallController?
    private let root: ProductRoot

    private let includeMessages: Bool

    init(root: ProductRoot, includeMessages: Bool = false) {
        self.includeMessages = includeMessages
        prefs = root.preferences
        service = root.service
        phone = root.phone
        overlay = root.phone.overlayPreferences
        notifications = root.localStatusNotifications
        bluetooth = root.bluetooth
        self.root = root
    }
    private var dialing: SettingsPhonePermissionState {
        SettingsPhonePermissionState(
            connected: service.isConnected,
            available: service.status?.callCapabilities?.dial ?? phone.callState.dialReady)
    }
    private var incomingNoticeIssue: IncomingCallNotificationIssue? {
        root.isPhone
            ? nil
            : IncomingCallNotificationIssue.current(
                delivery: notifications.incomingDelivery, authorization: notifications.authorization)
    }

    var body: some View {
        Form {
            if includeMessages { V4MessageSettings(root: root) } else { SettingsPageTopSection() }
            Section {
                if includeMessages { V4FeatureTopCard(root: root, entry: .calls) }
                if let bluetooth, overlay.listenOnMac {
                    CallAudioHealthNotice(
                        bluetooth: bluetooth, service: service,
                        openPhoneBluetoothSettings: { await root.requestPhoneBluetoothSettings() }, compact: true)
                }
                if let issue = incomingNoticeIssue {
                    SettingsAdaptiveRow {
                        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                            Image(systemName: "bell.slash").frame(width: RelayMetrics.Size.iconMedium)
                                .accessibilityHidden(true)
                            SettingsExplanation(
                                title: issue.message,
                                detail: L10n.render("Mac이 잠겨 있거나 다른 앱을 쓰는 중에도 전화가 오면 알림으로 보여 줘요."))
                        }
                    } trailing: {
                        Button(issue.actionTitle) { IncomingCallNotificationSettings.perform(issue) }
                    }
                }
                Toggle(
                    isOn: Binding(
                        get: { overlay.listenOnMac },
                        set: { allowed in
                            overlay.listenOnMac = allowed
                            if !allowed { root.moveCallAudioToPhone() }
                            root.updateBluetoothLifecycle(createIfEnabled: allowed)
                        })
                ) {
                    FeatureTitle(title: L10n.render("Mac에서 통화 듣기"), beta: true)
                }.settingsSwitch().settingsSearchTarget("call-audio")
                    .help(L10n.render("켜면 통화 중에 소리를 Mac으로 옮길 수 있습니다."))
                SettingsAdaptiveRow {
                    HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                        Image(systemName: "phone").frame(width: RelayMetrics.Size.iconMedium).accessibilityHidden(true)
                        SettingsExplanation(
                            title: L10n.render("Mac에서 전화 걸기"),
                            detail: L10n.render("폰이 대신 걸어요. 긴급 전화는 폰에서 걸어 주세요"))
                    }
                } trailing: {
                    Text(dialAvailability).foregroundStyle(.secondary)
                }.settingsSearchTarget("mac-dial")
                if overlay.listenOnMac {
                    LabeledContent(L10n.render("통화 소리"), value: L10n.render("직접 옮길 때만"))
                        .help(L10n.render("‘Mac으로 오디오 이동’을 누를 때만 써요. 폰에 헤드폰이 있으면 옮기지 않아요"))
                }
                Toggle(L10n.render("폰에서 처리하는 통화도 작은 창 표시"), isOn: $overlay.showForPhoneHandledCalls)
                    .settingsSwitch()
                    .help(L10n.render("통화 중 Mac 구석에 작은 창을 띄워요"))
                    .settingsSearchTarget("call-overlay")
            }
            SettingsPhoneCallPermissions(root: root)
            Section(L10n.render("빠른 실행")) {
                HotkeyPreference(quickAccess: root.quickAccess).settingsSearchTarget("quick-access")
                Button(L10n.render("전화 열기")) { PhoneLauncher.open(root: root) }.settingsTrailing()
                Button(L10n.render("전화 수신 창 미리보기")) { root.previewIncomingCall() }.settingsTrailing()
            }
        }
        .formStyle(.grouped)
        .task { await notifications.refreshAuthorization() }
    }

    private var dialAvailability: String {
        if service.isConnected && (!prefs.policy.permits(.calls) || !service.phonePolicy.permits(.calls)) {
            return L10n.render("전화 기능 꺼짐")
        }
        return dialing == .allowed ? L10n.render("사용 가능") : dialing.title
    }

}

struct SettingsPhoneCallPermissions: View {
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var phone: ProductPhoneModel
    @State private var permissionRequestPending = false
    @State private var permissionMessage = ""

    init(root: ProductRoot) {
        prefs = root.preferences
        service = root.service
        phone = root.phone
    }
    private var dialing: SettingsPhonePermissionState {
        SettingsPhonePermissionState(
            connected: service.isConnected,
            available: service.status?.callCapabilities?.dial ?? phone.callState.dialReady)
    }
    private var nearby: SettingsPhonePermissionState {
        SettingsPhonePermissionState(
            connected: service.isConnected,
            available: service.status?.callCapabilities?.headset ?? service.status?.bluetoothAudio?.available)
    }

    var body: some View {
        Section(L10n.render("폰에서 허용할 권한")) {
            permissionRow(
                title: L10n.render("전화 걸기"),
                detail: L10n.render("Mac에서 거는 전화"), state: dialing, permission: .calls
            )
            .settingsSearchTarget("dial-permission")
            permissionRow(
                title: L10n.render("주변 기기"),
                detail: L10n.render("통화 중 헤드폰 연결을 확인해요. 확인하기 전에는 Mac에서 소리를 전환하지 않아요."), state: nearby,
                permission: .bluetooth
            )
            .settingsSearchTarget("nearby-permission")
            if !permissionMessage.isEmpty { Text(permissionMessage).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func permissionRow(
        title: String, detail: String, state: SettingsPhonePermissionState,
        permission: PhonePermission
    ) -> some View {
        SettingsAdaptiveRow {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                SettingsExplanation(title: title, detail: detail)
                if state == .needsReview || state == .unknown,
                    !PermissionRepairPresentation.canOpenFromMac(
                        connected: service.isConnected, local: service.activeTransport == .local)
                {
                    Text(PermissionRepairPresentation.steps(permission)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } trailing: {
            if state == .allowed {
                Label(L10n.render("허용됨"), systemImage: "checkmark").foregroundStyle(RelayStatusColor.success)
            } else {
                VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.s) {
                    Text(state.title).foregroundStyle(.secondary)
                    if PermissionRepairPresentation.canOpenFromMac(
                        connected: service.isConnected, local: service.activeTransport == .local)
                    {
                        Button(L10n.render("폰에서 권한 설정 열기")) { openPhoneSettings(permission) }
                            .buttonStyle(.borderedProminent)
                            .disabled(permissionRequestPending)
                            .accessibilityLabel(title + ", " + L10n.render("폰에서 권한 설정 열기"))
                            .help(L10n.render("폰에서 \(ProductName.app)의 앱 권한 설정을 열어요.")).settingsTrailing()
                    }
                }
            }
        }
    }

    private func openPhoneSettings(_ permission: PhonePermission) {
        permissionRequestPending = true
        permissionMessage = ""
        Task {
            defer { permissionRequestPending = false }
            permissionMessage = PermissionRepairPresentation.message(
                await service.openPhonePermissionSettings(permission))
        }
    }
}
