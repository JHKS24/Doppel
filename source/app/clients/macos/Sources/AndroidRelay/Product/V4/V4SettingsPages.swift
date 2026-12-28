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
            .buttonStyle(RelayActionButtonStyle())
            .labeledContentStyle(RelaySettingsRowStyle())
            .settingsSwitch()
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
    @ObservedObject private var notifications: RelayUserNotifications

    init(root: ProductRoot, entry: V4SettingsEntry) {
        self.root = root
        self.entry = entry
        prefs = root.preferences
        service = root.service
        pairings = root.pairings
        notifications = root.localStatusNotifications
    }

    private var phoneName: String? { pairings.main?.name ?? (service.deviceName.isEmpty ? nil : service.deviceName) }

    var body: some View {
        let status = service.isConnected ? service.readinessStatus : nil
        let ready = EnableAllFlow.readiness(
            prefs: prefs, service: service,
            macNotificationsReady: notifications.bannersReady)
        ForEach(entry.features, id: \.rawValue) { feature in
            let labels = V4FeatureLine.labels(
                ready[feature] ?? .pending, feature: feature, mac: prefs.policy.permits(feature),
                status: status, macNotificationsReady: notifications.bannersReady, clipboard: service.clipboardDetection
            )
            HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
                Image(
                    systemName: feature == .files
                        ? ShellSection.files.systemImage
                        : feature == .photos ? ShellSection.photos.systemImage : entry.systemImage
                )
                .font(.title3).foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("\(feature.title) 사용")).font(.headline)
                    V4FeatureStateLine(mac: labels.mac, phone: labels.phone, phoneName: phoneName)
                }
                Spacer(minLength: RelayMetrics.Spacing.m)
                if labels.mac == .needed {
                    if notifications.authorization == .notDetermined {
                        Button(L10n.render("알림 허용")) { Task { _ = await notifications.requestAuthorization() } }
                            .buttonStyle(RelayActionButtonStyle()).fixedSize()
                    } else {
                        Button(L10n.render("시스템 설정 열기")) { NotificationHealthNotice.openSystemSettings() }
                            .buttonStyle(RelayActionButtonStyle()).fixedSize()
                    }
                }
                Toggle(
                    L10n.render("\(feature.title) 사용"),
                    isOn: Binding(
                        get: { prefs.policy.permits(feature) },
                        set: { prefs.set(feature, enabled: $0) })
                )
                .labelsHidden().toggleStyle(V4SwitchToggleStyle(showsLabel: false))
                .disabled(!prefs.canEdit)
                .settingsSearchTarget(V4SettingsEntry.featureTarget(feature))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color.primary)
            .textCase(nil)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.render("\(feature.title) 기능 스위치"))
        }
    }
}

struct V4FeatureStateLine: View {
    let mac: RelayFeatureState
    let phone: RelayFeatureState
    let phoneName: String?

    var body: some View {
        let name = (phoneName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let computer = HStack(spacing: RelayMetrics.Spacing.xs) {
            Text(verbatim: "Mac").foregroundStyle(RelayStatusColor.supporting)
            RelayStateLabel(state: mac)
        }
        let device = HStack(spacing: RelayMetrics.Spacing.xs) {
            Text(name.isEmpty ? L10n.render("폰") : name).foregroundStyle(RelayStatusColor.supporting).lineLimit(1)
            RelayStateLabel(state: phone).fixedSize()
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                computer
                device
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                computer
                device
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(V4FeatureLine.status(mac: mac, phone: phone, phoneName: phoneName))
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
            Toggle(L10n.render("미리보기와 인증번호 보기"), isOn: Binding(get: { !hidePreviews }, set: { hidePreviews = !$0 }))
                .settingsSearchTarget("message-preview")
                .help(MessagePrivacy.help)
        }
    }
}

extension EnableAllFlow {
    func showsSettingsButtons(in root: ProductRoot) -> Bool {
        if running || statusUnavailable != nil { return true }
        guard root.pairings.main != nil else { return false }
        let setup = root.setupCount()
        return setup.on < setup.total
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
        let status = service.isConnected ? service.readinessStatus : nil
        let ready = EnableAllFlow.readiness(
            prefs: prefs, service: service,
            macNotificationsReady: notifications.bannersReady)
        Form {
            Section {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    Image(systemName: "iphone.gen3").font(.title).frame(width: 28).foregroundStyle(
                        RelayStatusColor.supporting)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        Text(pairings.main?.name ?? L10n.render("등록된 기기 없음"))
                            .font(.title3.weight(.semibold)).lineLimit(1)
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            V4ConnectionText(root: root)
                            if service.isConnected, let charge = service.status?.batteryPercent {
                                Label("\(charge)%", systemImage: "battery.\(25 * ((charge + 12) / 25))percent")
                            }
                        }.font(.callout).foregroundStyle(RelayStatusColor.supporting)
                    }
                    Spacer()
                    Button(V4SettingsEntry.connection.title) {
                        SettingsSelectionState.shared.select(V4SettingsEntry.connection.location)
                    }
                    .buttonStyle(RelayActionButtonStyle())
                }.padding(.vertical, RelayMetrics.Spacing.xs)
            }
            Section {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("기능"))
                    Spacer()
                    Text("Mac").frame(width: 76)
                    Text(L10n.render("폰")).frame(width: 76)
                    Text(L10n.render("상태")).frame(width: 80)
                }.font(.callout.weight(.medium)).foregroundStyle(RelayStatusColor.supporting)
                    .frame(minHeight: RelayMetrics.Size.compactRow)
                ForEach(V4SettingsEntry.allCases.filter { !$0.features.isEmpty }) { entry in
                    let states = entry.features.map { ready[$0] ?? .pending }
                    let detection = entry == .clipboard ? service.clipboardDetection : nil
                    let labels = zip(entry.features, states).map { feature, state in
                        V4FeatureLine.labels(
                            state, feature: feature, mac: prefs.policy.permits(feature),
                            status: status, macNotificationsReady: notifications.bannersReady, clipboard: detection)
                    }
                    let state = V4FeatureState.of(states)
                    let macLabel = V4FeatureLine.merged(labels.map(\.mac))
                    let phoneLabel = V4FeatureLine.merged(labels.map(\.phone))
                    let label: RelayFeatureState =
                        detection?.summary
                        ?? (state == .on
                            ? .ready
                            : state == .partial
                                ? .partial : state == .check ? .needed : state == .off ? .off : .unchecked)
                    Button {
                        SettingsSelectionState.shared.select(entry.location)
                    } label: {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            entryLabel(entry, detail: detection?.title)
                            Spacer()
                            RelayStateLabel(state: macLabel).frame(width: 76)
                            RelayStateLabel(state: phoneLabel).frame(width: 76)
                            RelayStateLabel(state: label).frame(width: 80)
                        }.frame(minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(
                            [
                                entry.title, "Mac " + macLabel.title, L10n.render("폰") + " " + phoneLabel.title,
                                label.title, detection?.title,
                            ].compactMap { $0 }.joined(separator: ", "))
                }
                if flow.showsSettingsButtons(in: root) {
                    V4SettingsEnableAllButtons(root: root).settingsTrailing().settingsSearchTarget("bulk-enable")
                }
            } header: {
                SettingsSectionHeader(title: L10n.render("기능별 상태")) {
                    V4SettingsStatusItem(root: root)
                }
            } footer: {
                if let reason = V4EnableAllWords.limitations(root.unavailableSetupFeatures) {
                    Text(reason).fixedSize(horizontal: false, vertical: true)
                }
            }.settingsSearchTarget(V4SettingsEntry.featureListTarget)
            Section(L10n.render("바로가기")) {
                ForEach([V4SettingsEntry.permissions, .storage, .privacyHelp]) { entry in
                    Button {
                        SettingsSelectionState.shared.select(entry.location)
                    } label: {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            entryLabel(entry)
                            Spacer()
                            Text(
                                entry == .permissions
                                    ? L10n.render("Mac 권한과 권한 요청")
                                    : entry == .storage ? L10n.render("캐시와 메모리 사용량") : L10n.render("진단과 연결 점검")
                            )
                            .font(.callout).foregroundStyle(RelayStatusColor.supporting)
                            .multilineTextAlignment(.trailing)
                        }.frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func entryLabel(_ entry: V4SettingsEntry, detail: String? = nil) -> some View {
        Image(systemName: entry.systemImage).frame(width: RelayMetrics.Size.iconMedium)
            .foregroundStyle(RelayStatusColor.supporting)
        if let detail {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(entry.title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(RelayStatusColor.supporting).fixedSize(
                    horizontal: false, vertical: true)
            }
        } else {
            Text(entry.title).fontWeight(.medium)
        }
    }
}

struct V4Permissions: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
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
        MacFindSettings(root: root)
        if !root.isPhone, MacScreenViewing.offered, let macScreenSharing {
            MacScreenSharingSettings(root: root, feature: macScreenSharing).settingsSearchTarget("mac-screen-sharing")
        }
        MacMediaPermissionSection(enabled: prefs.isAuthority, controller: root.macControlServices.media)
            .settingsSearchTarget("mac-media-control")
        if prefs.policy.developer, MacNotificationViewing.offered {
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
            Section {
                LabeledContent(L10n.render("화면 모드")) {
                    Picker(
                        L10n.render("화면 모드"),
                        selection: Binding(get: { prefs.policy.appearance }, set: { prefs.setAppearance($0) })
                    ) {
                        Text(L10n.render("시스템")).tag("system")
                        Text(L10n.render("밝게")).tag("light")
                        Text(L10n.render("어둡게")).tag("dark")
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                    .disabled(!prefs.canEdit)
                }
                .settingsSearchTarget("appearance")
            }
            Section {
                let colors = V4AppearanceChoices.accents(current: prefs.policy.accentColor)
                let swatches = ForEach(colors, id: \.self) { color in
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
                                    ).padding(-RelayMetrics.Spacing.xs))
                            Text(color.title).font(.callout).fontWeight(selected ? .bold : .regular).lineLimit(1)
                                .fixedSize()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!prefs.canEdit)
                    .accessibilityLabel(color.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) { swatches }
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: RelayMetrics.Spacing.m, alignment: .top),
                            count: colors.count == 8 ? 4 : 3), spacing: RelayMetrics.Spacing.l
                    ) { swatches }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, RelayMetrics.Spacing.l)
                .padding(.bottom, RelayMetrics.Spacing.xs)
                .settingsSearchTarget("accent")
            } header: {
                Text(L10n.render("강조 색"))
            } footer: {
                Text(L10n.render("시스템을 고르면 macOS 설정의 강조 색을 따라요")).font(.caption).foregroundStyle(.secondary)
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
        let ink = prefs.policy.accentColor.color
        let controls = Group {
            Button(L10n.render("폰 화면 열기")) {}.buttonStyle(RelayActionButtonStyle(prominent: true)).environment(
                \.relayActionFill, fill
            ).allowsHitTesting(false)
            Toggle("", isOn: .constant(true)).labelsHidden().toggleStyle(V4SwitchToggleStyle(showsLabel: false)).tint(
                fill
            ).allowsHitTesting(false)
            Text(L10n.render("선택됨")).font(.callout.weight(.semibold)).foregroundStyle(ink)
                .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).fill(fill.opacity(0.14)))
            Label(L10n.render("알림"), systemImage: "bell").font(.callout).foregroundStyle(ink)
                .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).fill(fill.opacity(0.14)))
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.l) { controls }
            HStack(spacing: RelayMetrics.Spacing.xs) { controls }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, RelayMetrics.Spacing.m)
        .environment(\.colorScheme, scheme ?? windowScheme)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.render("모양 미리 보기"))
    }
}
