import AndroidRelayCore
import SwiftUI

struct V4SettingsDetail<Shared: View>: View {
    let root: ProductRoot
    let location: SettingsLocation
    let windowVisible: Bool
    @ViewBuilder let shared: (SettingsPage) -> Shared
    @ObservedObject private var prefs: ProductPreferences

    init(
        root: ProductRoot, location: SettingsLocation, windowVisible: Bool,
        @ViewBuilder shared: @escaping (SettingsPage) -> Shared
    ) {
        self.root = root
        self.location = location
        self.windowVisible = windowVisible
        self.shared = shared
        prefs = root.preferences
    }

    var body: some View {
        let entry = V4SettingsEntry.selected(location, preferAppearance: false)
        page(entry)
            .formStyle(.grouped)
            .toggleStyle(V4SwitchToggleStyle())
            .environment(\.settingsV4, true)
            .environment(
                \.settingsPageTop,
                entry.features.isEmpty
                    ? nil
                    : AnyView(V4FeatureTopCard(root: root, entry: entry))
            )
            .navigationTitle(entry.title)
            .toolbar { V4SettingsToolbar(root: root, entry: entry) }
    }

    @ViewBuilder private func page(_ entry: V4SettingsEntry) -> some View {
        switch entry {
        case .appearance: V4AppearancePage(prefs: prefs)
        case .dashboard: V4SettingsHome(root: root)
        case .permissions: Form { V4Permissions(root: root) }
        case .connection:
            SettingsConnectionPreferences(
                root: root, isVisible: windowVisible,
                leading: AnyView(V4DeviceCardView(root: root).settingsSearchTarget("connection-status")))
        case .messages, .calls: SettingsCallsPage(root: root, includeMessages: true)
        case .helper: AIConnectionSettings(root: root, accounts: .shared, prefs: prefs)
        default: shared(location.page)
        }
    }
}

struct V4FeatureTopCard: View {
    let root: ProductRoot
    let entry: V4SettingsEntry
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var pairings: PairedDeviceStore

    init(root: ProductRoot, entry: V4SettingsEntry) {
        self.root = root
        self.entry = entry
        prefs = root.preferences
        service = root.service
        pairings = root.pairings
    }

    private var phoneName: String? { pairings.main?.name ?? (service.deviceName.isEmpty ? nil : service.deviceName) }

    var body: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
            Image(systemName: entry.systemImage).font(.title3).foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                ForEach(entry.features, id: \.rawValue) { feature in
                    let mac = prefs.policy.permits(feature)
                    let phone = V4FeatureLine.phone(
                        connected: service.isConnected, policy: service.status?.policy, feature: feature)
                    HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            Text(L10n.render("\(feature.title) 사용")).font(.headline)
                            Text(V4FeatureLine.status(mac: mac, phone: phone, phoneName: phoneName)).font(.callout)
                                .foregroundStyle(RelayStatusColor.supporting)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: RelayMetrics.Spacing.m)
                        Toggle(
                            L10n.render("\(feature.title) 사용"),
                            isOn: Binding(
                                get: { prefs.policy.permits(feature) },
                                set: { prefs.set(feature, enabled: $0) })
                        )
                        .labelsHidden().toggleStyle(V4SwitchToggleStyle())
                        .disabled(!prefs.isAuthority)
                        .settingsSearchTarget(V4SettingsEntry.featureTarget(feature))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color.primary)
        .textCase(nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.render("\(entry.title) 기능 스위치"))
    }

}

enum V4SettingsLook {
    static let cardFill = Color(nsColor: .quaternarySystemFill)
    static let iconTile = Color(nsColor: RelayStatusColor.nsColor(light: 0xECECEC, dark: 0x343436))
    static let rowHeight: CGFloat = 40
}

struct V4MessageSettings: View {
    let root: ProductRoot
    @AppStorage(MessagePrivacy.key) private var hidePreviews = false
    var body: some View {
        Section {
            V4FeatureTopCard(root: root, entry: .messages)
            Toggle(L10n.render("미리보기와 인증번호 숨기기"), isOn: $hidePreviews)
                .settingsSearchTarget("message-preview")
                .help(MessagePrivacy.help)
        }
    }
}

struct V4SettingsHome: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var notifications: RelayUserNotifications
    @ObservedObject private var flow: EnableAllFlow

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
        service = root.service
        pairings = root.pairings
        notifications = root.localStatusNotifications
        flow = root.enableAll
    }

    var body: some View {
        let ready = EnableAllFlow.setupReadiness(
            prefs: prefs, service: service,
            macNotificationsReady: notifications.authorization == .enabled)
        let count = EnableAllFlow.count(states: ready)
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "iphone.gen3").font(.title).frame(width: 28).foregroundStyle(
                        RelayStatusColor.supporting)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            pairings.main?.name
                                ?? (service.deviceName.isEmpty ? L10n.render("등록된 기기 없음") : service.deviceName)
                        )
                        .font(.title3.weight(.semibold)).lineLimit(1)
                        HStack(spacing: 8) {
                            Text(
                                service.isConnected
                                    ? MirrorLinkPath.current(service).connectedSentence : service.phase.title)
                            if service.isConnected, let charge = service.status?.batteryPercent {
                                Label("\(charge)%", systemImage: "battery.\(25 * ((charge + 12) / 25))percent")
                            }
                        }.font(.callout).foregroundStyle(RelayStatusColor.supporting)
                    }
                    Spacer()
                    Button(V4SettingsEntry.connection.title) {
                        SettingsSelectionState.shared.select(V4SettingsEntry.connection.location)
                    }
                }.padding(.vertical, 4)
            }
            Section {
                HStack(spacing: 8) {
                    Text(L10n.render("기능"))
                    Spacer()
                    Text("Mac").frame(width: 76)
                    Text(L10n.render("폰")).frame(width: 76)
                    Text(L10n.render("상태")).frame(width: 80)
                }.font(.callout.weight(.medium)).foregroundStyle(RelayStatusColor.supporting)
                ForEach(V4SettingsEntry.allCases.filter { !$0.features.isEmpty }) { entry in
                    let states = entry.features.map { ready[$0] ?? .pending }
                    let mac = entry.features.map { prefs.policy.permits($0) }
                    let phone = entry.features.map {
                        V4FeatureLine.phone(connected: service.isConnected, policy: service.status?.policy, feature: $0)
                    }
                    let state = V4FeatureState.of(states)
                    Button {
                        SettingsSelectionState.shared.select(entry.location)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: entry.systemImage).frame(width: 20).foregroundStyle(
                                RelayStatusColor.supporting)
                            Text(entry.title).fontWeight(.medium)
                            Spacer()
                            Text(
                                states.contains(.macPermissionRequired)
                                    ? L10n.render("권한 필요")
                                    : mac.allSatisfy({ $0 })
                                        ? L10n.render("켜짐")
                                        : mac.contains(true) ? L10n.render("일부 켜짐") : L10n.render("꺼짐")
                            )
                            .frame(width: 76)
                            Text(
                                states.contains(.phonePermissionRequired)
                                    ? L10n.render("권한 필요")
                                    : phone.contains(.unknown)
                                        ? L10n.render("확인 전")
                                        : phone.allSatisfy({ $0 == .allowed })
                                            ? L10n.render("허용됨")
                                            : phone.contains(.allowed) ? L10n.render("일부 켜짐") : L10n.render("꺼짐")
                            )
                            .frame(width: 76)
                            Text(state == .on ? L10n.render("사용 가능") : state?.title ?? L10n.render("확인 전"))
                                .foregroundStyle(state == .on ? RelayStatusColor.success : Color.secondary)
                                .frame(width: 80)
                        }.frame(minHeight: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if flow.running || flow.statusUnavailable != nil || count.on < count.total {
                    V4SettingsEnableAllButtons(root: root).settingsTrailing()
                }
            } header: {
                HStack {
                    Text(L10n.render("기능별 상태"))
                    Spacer()
                    V4SettingsStatusItem(root: root)
                }
            }.settingsSearchTarget(V4SettingsEntry.featureListTarget)
            Section(L10n.render("바로가기")) {
                ForEach([V4SettingsEntry.permissions, .storage, .privacyHelp]) { entry in
                    Button {
                        SettingsSelectionState.shared.select(entry.location)
                    } label: {
                        HStack {
                            Label(entry.title, systemImage: entry.systemImage)
                            Spacer()
                            Text(
                                entry == .permissions
                                    ? L10n.render("Mac 권한과 폰 제어")
                                    : entry == .storage ? L10n.render("캐시와 메모리 사용량") : L10n.render("진단과 연결 점검")
                            )
                            .font(.callout).foregroundStyle(RelayStatusColor.supporting)
                            .multilineTextAlignment(.trailing)
                        }.frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

struct V4Permissions: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @AppStorage("macFindEnabled") private var macFindEnabled = true
    @AppStorage("macFindSoundEnabled") private var macFindSoundEnabled = true
    @Environment(\.macScreenSharingFeature) private var macScreenSharing

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
    }

    var body: some View {
        if !root.isPhone {
            PermissionRequestSettings(
                inbox: root.macPermissionRequests, outgoing: root.phonePermissionRequests,
                pairings: root.pairings, service: root.service, enabled: prefs.isAuthority)
        }
        Section {
            Toggle(L10n.render("폰에서 찾기 허용"), isOn: $macFindEnabled).disabled(!prefs.isAuthority)
            Toggle(L10n.render("찾기 알림 소리"), isOn: $macFindSoundEnabled).disabled(!prefs.isAuthority || !macFindEnabled)
        } header: {
            Text(L10n.render("폰에서 Mac 찾기"))
        } footer: {
            Text(L10n.render("Mac의 알림과 집중 모드 설정을 따라요.")).font(.callout).foregroundStyle(.secondary)
        }.settingsSearchTarget("mac-find")
        if !root.isPhone, MacScreenViewing.offered, let macScreenSharing {
            MacScreenSharingSettings(root: root, feature: macScreenSharing).settingsSearchTarget("mac-screen-sharing")
        }
        MacMediaPermissionSection(enabled: prefs.isAuthority, controller: root.macControlServices.media)
            .settingsSearchTarget("mac-media-control")
        if prefs.policy.developer {
            MacNotificationPermissionSection(
                enabled: prefs.isAuthority, pairings: root.pairings,
                controller: root.macControlServices.notifications.controller, producer: root.localStatusNotifications,
                operationalProducer: root.operationalStatusProducer,
                bannerSource: root.macControlServices.notifications.bannerSource)
        }
    }
}

struct V4AppearancePage: View {
    @ObservedObject var prefs: ProductPreferences

    var body: some View {
        Form {
            Section(L10n.render("화면 모드")) {
                LabeledContent(L10n.render("밝게, 어둡게")) {
                    Picker(
                        L10n.render("화면 모드"),
                        selection: Binding(get: { prefs.policy.appearance }, set: { prefs.setAppearance($0) })
                    ) {
                        Text(L10n.render("시스템")).tag("system")
                        Text(L10n.render("밝게")).tag("light")
                        Text(L10n.render("어둡게")).tag("dark")
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                    .disabled(!prefs.isAuthority)
                }
                .settingsSearchTarget("appearance")
            }
            Section(L10n.render("강조 색")) {
                HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                    ForEach(V4AppearanceChoices.accents(current: prefs.policy.accentColor), id: \.self) { color in
                        let selected = prefs.policy.accentColor == color
                        Button {
                            prefs.setAccentColor(color)
                        } label: {
                            VStack(spacing: RelayMetrics.Spacing.xs) {
                                V4AccentSwatch(color: color)
                                    .overlay(
                                        Circle().stroke(
                                            selected ? Color.primary : Color.secondary.opacity(0.35),
                                            lineWidth: selected ? 2 : 1
                                        ).padding(-4))
                                Text(color.title).font(.callout).fontWeight(selected ? .bold : .regular).lineLimit(1)
                                    .fixedSize()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!prefs.isAuthority)
                        .accessibilityLabel(color.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, RelayMetrics.Spacing.m)
                .settingsSearchTarget("accent")
                SettingsExplanation(title: L10n.render("시스템을 고르면 macOS 설정의 강조 색을 따라요"), detail: "")
            }
            Section(L10n.render("미리 보기")) {
                V4AppearancePreview(prefs: prefs)
            }
            MediaCardSettingsSection()
        }
        .formStyle(.grouped)
    }
}

enum V4AppearanceChoices {
    static let offered: [ProductAccentColor] = [.system, .blue, .purple, .pink, .red, .orange, .green, .teal]
    static func accents(current: ProductAccentColor) -> [ProductAccentColor] {
        offered.contains(current) ? offered : offered + [current]
    }
}

struct V4AccentSwatch: View {
    let color: ProductAccentColor
    var body: some View {
        Group {
            if color == .system {
                Circle().fill(
                    AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
            } else {
                Circle().fill(color.color)
            }
        }
        .frame(width: 28, height: 28)
    }
}

struct V4AppearancePreview: View {
    @ObservedObject var prefs: ProductPreferences
    @Environment(\.colorScheme) private var windowScheme

    private var scheme: ColorScheme? {
        switch prefs.policy.appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some View {
        let fill = V4MacColors.fill(prefs.policy.accentColor)
        HStack(spacing: RelayMetrics.Spacing.l) {
            Text(L10n.render("폰 화면 열기")).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.m)
                .background(Capsule().fill(fill))
            Toggle("", isOn: .constant(true)).labelsHidden().toggleStyle(V4SwitchToggleStyle()).tint(fill)
                .allowsHitTesting(false)
            Text(L10n.render("선택됨")).font(.callout.weight(.semibold)).foregroundStyle(fill)
                .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                .background(Capsule().fill(fill.opacity(0.14)))
            Label(L10n.render("알림"), systemImage: "bell").font(.callout).foregroundStyle(fill)
                .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).fill(fill.opacity(0.14)))
            Spacer(minLength: 0)
        }
        .padding(.vertical, RelayMetrics.Spacing.m)
        .environment(\.colorScheme, scheme ?? windowScheme)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.render("모양 미리 보기"))
    }
}
