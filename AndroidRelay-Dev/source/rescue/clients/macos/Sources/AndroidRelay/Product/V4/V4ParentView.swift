import AndroidRelayCore
import AppKit
import SwiftUI

struct MainWindowNavigation: View {
    let root: ProductRoot
    @ObservedObject private var navigation = ShellNavigation.shared

    var body: some View {
        let sidebarLabel = navigation.sidebarVisible ? L10n.render("사이드바 숨기기") : L10n.render("사이드바 보기")
        HStack(spacing: 4) {
            Button {
                navigation.sidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.leading").offset(x: -2).frame(width: 28, height: 28).contentShape(
                    Rectangle())
            }.help(sidebarLabel).accessibilityLabel(sidebarLabel)
            HStack(spacing: 0) {
                Button {
                    navigation.goBack()
                } label: {
                    Image(systemName: "chevron.left").frame(width: 26, height: 28).contentShape(Rectangle())
                }.disabled(!navigation.canGoBack).help(L10n.render("뒤로")).accessibilityLabel(L10n.render("뒤로"))
                Button {
                    navigation.goForward()
                } label: {
                    Image(systemName: "chevron.right").frame(width: 26, height: 28).contentShape(Rectangle())
                }.disabled(!navigation.canGoForward).help(L10n.render("앞으로")).accessibilityLabel(L10n.render("앞으로"))
            }
            DoppelConversationButton(root: root, origin: .mainWindow).frame(width: 28, height: 28)
        }
        .font(.system(size: 15, weight: .medium)).buttonStyle(.plain)
        .frame(width: 124, height: 36)
    }
}

struct V4ParentView: View {
    @ObservedObject private var root: ProductRoot
    private let service: ProductService
    @ObservedObject private var preferences: ProductPreferences
    @ObservedObject private var mobile: MobileDataController
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var phone: ProductPhoneModel
    @ObservedObject private var collections: ProductCollections
    @ObservedObject private var navigation = ShellNavigation.shared
    @ObservedObject private var links: ExternalPhoneLinks
    @AppStorage("ui.v4.phonePanel") private var showsPhonePanel = true
    @State private var callsTab = "recent"

    init(root: ProductRoot) {
        self.root = root
        service = root.service
        preferences = root.preferences
        mobile = root.mobileData
        pairings = root.pairings
        phone = root.phone
        collections = root.collections
        links = root.externalPhoneLinks
    }

    private var visibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { navigation.sidebarVisible ? .all : .detailOnly },
            set: { navigation.sidebarVisible = $0 != .detailOnly })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: visibility) {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                V4DeviceCardView(root: root, placement: .sidebar).padding([.horizontal, .top], RelayMetrics.Spacing.m)
                V4OtherDevicesView(root: root)
                List(selection: $navigation.selection) {
                    ForEach(V4Sidebar.groups) { group in
                        if let title = group.title {
                            Section(title) { ForEach(group.sections) { sectionRow($0) } }
                        } else {
                            Section { ForEach(group.sections) { sectionRow($0) } }
                        }
                    }
                }
                .listStyle(.sidebar)
                Divider()
                Button {
                    DoppActivityWindow.shared.open(root)
                } label: {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: "tray.full").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(L10n.render("Dopp 알림"))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.render("Dopp 알림") + " (" + DoppActivityWindow.shortcutDisplay + ")")
                .accessibilityLabel(L10n.render("Dopp 알림"))
                Button {
                    SettingsNavigator.open(location: V4SettingsEntry.dashboard.location)
                } label: {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: "gearshape").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(L10n.render("설정"))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.render("설정") + " (⌘,)")
                .accessibilityLabel(L10n.render("설정"))
            }
            .toolbar(removing: .sidebarToggle)
            .relaySidebarColumn(.main)
            .background { NativeMaterial(material: .sidebar).ignoresSafeArea() }
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    StartupNoticeBanner(startup: root.startup)
                    ShellProblemBanner(root: root)
                    if pairings.isLoading && !pairings.isLoaded {
                        ProgressView(L10n.render("기기 불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if pairings.isLoaded && pairings.problem == nil && pairings.value.devices.isEmpty {
                        ShellOnboarding()
                    } else {
                        detail
                    }
                }
                .frame(minWidth: RelayMetrics.Size.shellDetailMinimum, maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { TitlebarBand() }
            }
            .background(AppVisibilityReporter())
            .navigationTitle(V4Sidebar.title(navigation.selection))
        }
        .inspector(isPresented: .constant(true)) {
            V4PhonePanel(root: root, compact: !showsPhonePanel)
                .overlay(alignment: .top) { TitlebarBand() }
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.22)).frame(width: 1)
                        .ignoresSafeArea(edges: .top).allowsHitTesting(false).accessibilityHidden(true)
                }
                .inspectorColumnWidth(showsPhonePanel ? RelayMetrics.Size.inspectorMinWidth : V4PanelLook.stripWidth)
                .toolbar {
                    if showsPhonePanel {
                        ToolbarItem {
                            Text(L10n.render("폰 조작")).font(.headline).foregroundStyle(.primary).padding(.leading, 16)
                        }.productToolbarBackground()
                        if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
                    }
                    ToolbarItem(placement: .primaryAction) { phonePanelToggle }.productToolbarBackground()
                }
        }
        .background(WindowChromeConfigurator(mainRoot: root))
        .environmentObject(preferences)
        .productAppearance(preferences.policy.appearance, accent: preferences.policy.accentColor)
        .v4Tint(preferences)
        .sheet(isPresented: $navigation.setupPresented) {
            DeviceSetupView(
                setup: root.deviceSetup, connection: root.connection, mobile: root.mobileData, service: root.service,
                keychainRecovery: root.keychainRecovery,
                relayEnrollment: root.isPhone ? nil : root.relayEnrollment,
                previouslyConnected: navigation.setupPreviouslyConnected,
                openScreen: {
                    Task {
                        await service.refresh(force: true)
                        root.showPhoneScreen()
                    }
                })
        }
        .sheet(isPresented: $navigation.shortcutsPresented) { ShellKeyboardShortcuts(section: navigation.selection) }
        .background(SettingsNavigationRegistration())
        .onOpenURL { root.route($0) }
        .environment(\.externalPhoneLinks, links)
        .onChange(of: links.pendingMessage) { _, pending in
            if pending != nil, phone.composeNumber == nil { phone.beginMessage(to: phone.newMessageRecipient) }
        }
        .onReceive(root.$phoneSection) { section in
            if section == "최근 통화" { callsTab = "recent" } else if section == "연락처" { callsTab = "contacts" }
        }
        .onChange(of: callsTab) { _, tab in
            if navigation.selection == .calls { root.phoneSection = tab == "contacts" ? "연락처" : "최근 통화" }
        }
        .onChange(of: phone.composeNumber) { _, number in
            if number != nil { navigation.select(.messages) }
        }
        .onChange(of: preferences.policy.enabled) { _, _ in
            if !preferences.policy.permits(.screen) {
                root.mirror.stop()
                root.appWindows.stopAll()
            }
        }
        .task(id: preferences.policy.transportSelection) {
            if preferences.policy.automaticTransport || preferences.policy.connectionMode == .mobileData {
                await mobile.refresh()
            }
            await service.refresh(force: true)
        }
    }

    private var phonePanelToggle: some View {
        Button {
            showsPhonePanel.toggle()
        } label: {
            Image(systemName: showsPhonePanel ? "sidebar.trailing" : "sidebar.right")
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.trailing, showsPhonePanel ? 12 : 0)
        .help(V4PanelLook.toggleTitle(shown: showsPhonePanel))
        .accessibilityLabel(V4PanelLook.toggleTitle(shown: showsPhonePanel))
    }

    private func sectionRow(_ section: ShellSection) -> some View {
        HStack {
            MacSidebarRow(
                title: V4Sidebar.title(section), systemImage: section.systemImage,
                color: .accentColor)
            if let count = badgeText(section) {
                Text(count).font(.callout).monospacedDigit()
                    .foregroundStyle(section == .calls ? RelayStatusColor.danger : Color.secondary)
            }
        }
        .tag(section)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(V4Sidebar.title(section))
        .accessibilityValue(
            section == .messages
                ? messagesBadge.accessibilityValue : section.badgeAccessibilityValue(badgeCount(section))
        )
        .help(V4Sidebar.title(section) + " (⌘" + section.shortcut + ")")
    }

    private var messagesBadge: MessageUnseenBadge {
        MessageUnseenBadge(count: phone.macUnseenThreadCount, complete: phone.macUnseenThreadCountComplete)
    }
    private func badgeText(_ section: ShellSection) -> String? {
        section == .messages ? messagesBadge.text : ShellSection.badge(badgeCount(section))
    }
    private func badgeCount(_ section: ShellSection) -> Int {
        switch section {
        case .notifications: collections.unseenNotificationCount
        case .messages: phone.macUnseenThreadCount
        case .calls: phone.missedCallCount
        default: 0
        }
    }

    @ViewBuilder private var detail: some View {
        switch navigation.selection {
        case .home:
            V4TodayView(root: root, showsDevice: true)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Text(V4Sidebar.title(.home)).font(.headline).padding(.leading, 24)
                    }.productToolbarBackground()
                    if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
                    ToolbarItem {
                        Button {
                            root.showQuickAccess()
                        } label: {
                            Label(L10n.render("전화 또는 문자"), systemImage: "phone")
                                .labelStyle(.titleAndIcon).lineLimit(1)
                        }.buttonStyle(RelayActionButtonStyle()).padding(.trailing, 24)
                            .disabled(root.quickAction == nil).accessibilityLabel(L10n.render("전화와 문자 빠른 걸기"))
                    }.productToolbarBackground()
                }
        case .notifications: NotificationsPage(root: root)
        case .messages: MessagesWorkspace(model: phone, service: service, pairings: root.pairings, root: root)
        case .calls:
            VStack(spacing: 0) {
                if let bluetooth = root.bluetooth {
                    CallsWorkspace(
                        bluetooth: bluetooth, model: phone, service: service, root: root, callsTab: $callsTab)
                } else {
                    Color.clear.task { _ = root.prepareBluetooth() }
                }
            }
        case .apps: AppsWorkspace(root: root)
        case .photos, .files:
            RecentFilesWorkspace(root: root, photos: navigation.selection == .photos)
                .id(navigation.selection == .photos ? "photos" : "files")
        case .clipboard: V4ClipboardWorkspace(root: root, service: service, mobile: mobile)
        }
    }
}

struct V4TodayView: View {
    let root: ProductRoot
    private let service: ProductService
    @StateObject private var observation: V4TodayObservation
    @StateObject private var recent: HomeRecentModel
    @ObservedObject private var content: RecentContentController
    @State private var wide = false
    @State private var compactPhotos = false
    @State private var clipboardFeedback = ""
    @State private var clipboardBusy = false

    private let showsDevice: Bool

    init(root: ProductRoot, showsDevice: Bool) {
        self.showsDevice = showsDevice
        self.root = root
        service = root.service
        content = root.recentContent
        _observation = StateObject(wrappedValue: V4TodayObservation(service: root.service))
        _recent = StateObject(
            wrappedValue: HomeRecentModel(
                collections: root.collections, phone: root.phone, history: root.clipboardHistory))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if showsDevice {
                    V4DeviceCardView(root: root, placement: .dashboard)
                } else if !service.isConnected
                    && (!recent.calls.isEmpty || !recent.notifications.isEmpty || !content.thumbnailImages.isEmpty)
                {
                    Text(L10n.render("마지막으로 받은 내용")).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8)
                }
                V4EnableAllHomeRow(root: root)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: wide ? 2 : 1),
                    spacing: 16
                ) {
                    card(L10n.render("새 알림"), link: L10n.render("모두 보기"), section: .notifications) {
                        if recent.notifications.isEmpty {
                            if !service.isConnected && recent.notificationsLoad == .notRequested {
                                empty(L10n.render("저장된 알림이 없어요."))
                            } else if service.isConnected && !service.allows(.notifications) {
                                featureOff(.notifications, fallback: L10n.render("알림을 사용할 수 없어요. 설정과 폰 권한을 확인해 주세요."))
                            } else {
                                stateLine(
                                    .notifications(recent.notificationsLoad), card: .notifications, phoneRefresh: false
                                ) {
                                    await root.collections.refreshNotifications()
                                }
                            }
                        }
                        ForEach(Array(recent.notifications.prefix(3))) { item in
                            if item.id != recent.notifications.first?.id { Divider() }
                            Button {
                                root.showMainSection(.notifications)
                            } label: {
                                HStack(spacing: 12) {
                                    NotificationAppIcon(item: item, collection: root.collections, edge: 30)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title.isEmpty ? item.appName : item.title).font(.body.weight(.medium))
                                            .lineLimit(1)
                                        if !item.body.isEmpty || !item.title.isEmpty {
                                            Text(item.body.isEmpty ? item.appName : item.body).font(.callout)
                                                .foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Text(
                                        RelayFormat.time(
                                            Date(timeIntervalSince1970: Double(item.postedAtEpochMilliseconds) / 1_000))
                                    )
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                                }.frame(minHeight: 38).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(item.appName)
                        }
                    }
                    card(L10n.render("최근 기록"), link: L10n.render("전화 열기"), section: .calls) {
                        switch V4TodayCalls.state(
                            connected: service.isConnected, allowed: service.allows(.calls),
                            rowCount: recent.calls.count,
                            load: recent.callsLoad, refreshing: recent.isRefreshing)
                        {
                        case .rows:
                            ForEach(Array(recent.calls.prefix(3))) { call in
                                if call.id != recent.calls.first?.id { Divider() }
                                HomeCallRow(call: call, canDial: recent.canDial) { dialFromHome(call) }
                            }
                            if recent.callsLoad == .failed {
                                stateLine(.failed, card: .calls) { await root.phone.refreshCalls(force: true) }
                            }
                        case .notConnected: empty(L10n.render("연결되면 최근 통화를 보여 줘요"))
                        case .featureOff:
                            featureOff(.calls, fallback: L10n.render("통화 기록을 사용할 수 없어요. 설정과 폰 권한을 확인해 주세요."))
                        case .state(let state):
                            stateLine(state, card: .calls) { await root.phone.refreshCalls(force: true) }
                        }
                    }
                    card(L10n.render("최근 사진"), link: L10n.render("사진 열기"), section: .photos) {
                        let previews = V4TodayPhotos.previews(
                            content.pages[.photos]?.items ?? [], images: content.thumbnailImages)
                        if previews.isEmpty {
                            empty(
                                service.isConnected ? L10n.render("표시할 최근 사진이 없어요.") : L10n.render("연결되면 최근 사진을 보여 줘요.")
                            )
                        } else {
                            LazyVGrid(
                                columns: Array(
                                    repeating: GridItem(.flexible(), spacing: 8), count: compactPhotos ? 2 : 4),
                                spacing: 8
                            ) {
                                ForEach(previews, id: \.id) { preview in
                                    Button {
                                        root.showMainSection(.photos)
                                    } label: {
                                        Color.clear.aspectRatio(compactPhotos ? 1.5 : 1, contentMode: .fit)
                                            .overlay { Image(nsImage: preview.image).resizable().scaledToFill() }
                                            .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                                    }
                                    .buttonStyle(.plain).accessibilityLabel(preview.name)
                                }
                            }
                        }
                    }
                    card(L10n.render("클립보드"), link: L10n.render("기록 보기"), section: .clipboard) {
                        if let item = recent.clipboard {
                            HStack(spacing: 12) {
                                ClipboardThumbnail(item: item, history: root.clipboardHistory, edge: 44, width: 56)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.kind == .image ? L10n.render("이미지") : item.previewText ?? "").lineLimit(2)
                                    Text(RelayFormat.dayAndTime(item.createdAt)).font(.callout).foregroundStyle(
                                        .secondary)
                                }
                            }
                            HStack {
                                Spacer()
                                Button {
                                    clipboardAction(item, send: false)
                                } label: {
                                    Label(L10n.render("복사"), systemImage: "doc.on.doc")
                                }
                                if service.isConnected {
                                    Button {
                                        clipboardAction(item, send: true)
                                    } label: {
                                        Text(L10n.render("폰으로 보내기"))
                                    }
                                    .disabled(!MirrorClipboardActions.canSend(root))
                                }
                            }.buttonStyle(RelayActionButtonStyle()).disabled(clipboardBusy)
                        } else {
                            stateLine(.clipboard(recent.clipboardLoad), card: .clipboard, phoneRefresh: false) {
                                try? await root.clipboardHistory.reload()
                            }
                        }
                        if !clipboardFeedback.isEmpty {
                            Text(clipboardFeedback).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, wide ? 32 : 20).padding(.vertical, 22)
        }
        .onGeometryChange(for: Bool.self) {
            $0.size.width >= 700
        } action: {
            wide = $0
        }
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 480
        } action: {
            compactPhotos = $0
        }
        .onChange(of: recent.clipboard?.id) { _, _ in clipboardFeedback = "" }
        .task(id: "\(service.isConnected)/\(service.status?.deviceID ?? "")") {
            let refreshID = recent.beginRefresh()
            defer { recent.finishRefresh(refreshID) }
            guard service.isConnected else { return }
            await root.collections.refreshNotifications()
            guard !Task.isCancelled else { return }
            await root.phone.refreshCalls()
        }
    }

    private func card<Content: View>(
        _ title: String, link: String, section: ShellSection,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let top = section == .notifications || section == .calls
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L10n.render("모두 보기")) { root.showMainSection(section) }
                    .buttonStyle(.link).help(link).accessibilityLabel(title + ", " + link)
            }
            VStack(alignment: .leading, spacing: 8) { content() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(
            maxWidth: .infinity, minHeight: wide ? (top ? 218 : 164) : 104, maxHeight: .infinity, alignment: .topLeading
        )
        .background(V4SettingsLook.cardFill, in: RoundedRectangle(cornerRadius: 14))
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func featureOff(_ feature: ProductFeature, fallback: String) -> some View {
        Text(service.featureOffReason(feature)?.detail ?? fallback).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        FeatureOffActions(service: service, feature: feature)
    }

    @ViewBuilder private func stateLine(
        _ state: HomeRecentListState, card: HomeRecentListState.Card,
        phoneRefresh: Bool = true, retry: @escaping @MainActor () async -> Void
    ) -> some View {
        if state == .loading {
            ProgressView(state.text(card)).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state == .empty {
            empty(state.text(card))
        } else {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Text(state.text(card)).font(.callout).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
                if state.offersRetry {
                    Button(L10n.render("다시 시도")) {
                        Task {
                            guard phoneRefresh else {
                                await retry()
                                return
                            }
                            let refreshID = recent.beginRefresh()
                            defer { recent.finishRefresh(refreshID) }
                            await retry()
                        }
                    }.buttonStyle(.link).disabled(phoneRefresh && recent.isRefreshing)
                }
            }
        }
    }

    private func dialFromHome(_ call: CallHistoryPayload) {
        let epoch = service.identityEpoch
        root.incomingCallPanel.rememberOutgoing(name: call.displayName, number: call.number)
        Task { @MainActor in
            await root.phone.dial(number: call.number)
            guard service.identityEpoch == epoch else { return }
            if root.phone.callCommandOutcome != .unknown, root.phone.callActionError != nil {
                root.incomingCallPanel.clearOutgoing()
            }
        }
    }

    private func clipboardAction(_ item: ClipboardHistoryItem, send: Bool) {
        clipboardBusy = true
        Task {
            defer { clipboardBusy = false }
            let message: String
            if send {
                message = ClipboardDeliveryPresentation.message(await MirrorClipboardActions.send(item, root: root))
            } else {
                let copied = await MirrorClipboardActions.copy(item, history: root.clipboardHistory)
                message = copied ? L10n.render("복사했어요.") : L10n.render("복사하지 못했어요.")
            }
            if item.id == recent.clipboard?.id { clipboardFeedback = message }
        }
    }
}

struct V4PhonePanel: View {
    let root: ProductRoot
    let compact: Bool
    @ObservedObject private var navigation = ShellNavigation.shared
    @ObservedObject private var service: ProductService
    @ObservedObject private var controls: RelayControlSurfaceModel
    @ObservedObject private var utilities: PhoneUtilities
    @ObservedObject private var protection: ScreenProtectionController
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var connection: ConnectionController
    @State private var dndFeedback = ""
    @State private var coverFailureSignal = 0
    @State private var directEnableFailed = false
    @State private var directEnableReason: PhoneADBUserEnable.Reason?
    @State private var directEnableRequest: UUID?

    init(root: ProductRoot, compact: Bool = false) {
        self.compact = compact
        self.root = root
        service = root.service
        controls = root.uiControls.controls
        utilities = root.phoneUtilities
        protection = root.mirror.protection
        prefs = root.preferences
        connection = root.connection
    }

    private var coverControl: CoverControl {
        let need = PhoneControlNeed.screenProtection(
            connected: service.isConnected, featureOn: protection.enabled,
            adb: service.adbFeatureStates[.screenCover], mirrorOpen: protection.hasOwners,
            enableFailed: protection.userADBEnableFailure != nil || directEnableFailed,
            enableFailure: protection.userADBEnableFailureReason ?? directEnableReason,
            macScreenOn: prefs.policy.permits(.screen), canEnablePhone: service.canEnablePhoneFeaturesForSetup,
            ipv6Only: connection.unsupportedADBNetwork, phase: protection.phase, usable: cover.isEnabled,
            failure: protection.failureCode, accessibilityOpened: protection.openedPhoneAccessibility)
        return CoverControl(
            releases: cover.releases, enabled: cover.isEnabled,
            busy: protection.phase == .preparing || protection.phase == .restoring, need: need)
    }
    private var coverNeed: PhoneControlNeed? { coverControl.need }

    private func toggleCover() { cover.perform(on: protection) }

    private var needs: [PhoneControlNeed] {
        if !service.isConnected { return [] }
        var result: [PhoneControlNeed] = []
        if let coverNeed {
            result.append(
                coverNeed.fix == .openScreen
                    ? PhoneControlNeed(reason: coverNeed.reason, detail: coverNeed.detail, fix: nil) : coverNeed)
        }
        if let mirror = PhoneControlNeed.mirrorADB(
            service.mirrorADBEnableFailure, macFeatureOn: prefs.policy.permits(.screen),
            canEnablePhone: service.canEnablePhoneFeaturesForSetup),
            !result.contains(where: { $0.reason == mirror.reason })
        {
            result.append(mirror)
        }
        let named: [(RelayControlCommand, String)] = [
            (.volumeMute, L10n.render("음소거")), (.phoneAudioForwarding, L10n.render("Mac 출력")),
            (.volumeUp, L10n.render("소리")),
        ]
        for (command, name) in named {
            if let need = PhoneControlNeed.control(controls.state(of: command).availability, name: name),
                !result.contains(need)
            {
                result.append(need)
            }
        }
        return result
    }

    private func finishDirectEnable(_ request: UUID, device: String, reason: PhoneADBUserEnable.Reason?) {
        guard request == directEnableRequest, device == service.mainDeviceID else { return }
        directEnableFailed = true
        directEnableReason = reason
    }
    private func clearDirectEnable() {
        directEnableRequest = nil
        directEnableFailed = false
        directEnableReason = nil
    }

    private func perform(_ fix: PhoneControlNeed.Fix) {
        switch fix {
        case .reconnect: ConnectionControlsRunner.perform(.resume, service: service)
        case .turnOnProtection: ScreenCoverSwitch.turnOn(root.mirror)
        case .enableFeature: prefs.set(.screen, enabled: true)
        case .enablePhoneFeature:
            guard let device = service.mainDeviceID else { return }
            Task {
                do { try await service.requestPhoneFeatureEnable(.screen, deviceID: device) } catch {
                    dndFeedback = L10n.render("폰에서 화면 기능을 켜지 못했어요. 폰의 \(ProductName.app) 앱에서 직접 켜 주세요.")
                }
            }
        case .requestADBEnable:
            if protection.hasOwners {
                protection.requestADBEnable()
            } else if let device = service.mainDeviceID {
                let request = UUID()
                clearDirectEnable()
                directEnableRequest = request
                Task {
                    do { try await service.requestADBForScreenCover(deviceID: device) } catch let failure
                        as PhoneADBUserEnable.Failure
                    { finishDirectEnable(request, device: device, reason: failure.knownReason) } catch {
                        finishDirectEnable(request, device: device, reason: nil)
                    }
                }
            }
        case .setUpADB: ShellNavigation.shared.connectPhone(previouslyConnected: true)
        case .openScreen: root.showPhoneScreen()
        case .retryCover: if !cover.releases { toggleCover() }
        case .recheckADB: Task { await connection.refresh() }
        case .requestMirrorADBEnable:
            guard let device = service.mainDeviceID else { return }
            Task { try? await service.requestADBForMirroring(deviceID: device) }
        }
    }

    private var cover: PhoneMenuGuardCommand {
        PhoneMenuGuardCommand(
            phase: protection.phase, enabled: protection.enabled, hasOwners: protection.hasOwners,
            adbRequestable: PhoneMenuGuardCommand.requestable(service.adbFeatureStates[.screenCover]),
            openingFailed: protection.openingFailure != nil)
    }
    private var dnd: DndPresentation { DndPresentation(state: utilities.dnd, legacy: service.status?.dnd) }
    private var findPresentation: FindPhonePresentation {
        FindPhonePresentation(state: utilities.finding, nowMilliseconds: Int64(Date().timeIntervalSince1970 * 1000))
    }
    private var finding: Bool { findPresentation.active }
    private var utilityLines: [(text: String, failure: Bool)] {
        var lines: [(text: String, failure: Bool)] = []
        if utilities.dndFailed { lines.append((L10n.render("방해 금지 요청을 처리하지 못했어요. 다시 시도해 주세요."), true)) }
        if utilities.findFailed {
            lines.append((L10n.render("폰 찾기 요청을 처리하지 못했어요. 다시 시도해 주세요."), true))
        } else if findPresentation.requested, !findPresentation.active, let status = findPresentation.status {
            lines.append((status, false))
        }
        return lines
    }

    private var panelContent: some View {
        VStack(spacing: compact ? RelayMetrics.Spacing.m : RelayMetrics.Spacing.l) {
            if service.isConnected || compact || root.mirror.wantsScreen || root.mirror.state.isActive {
                ShellScreenButton(root: root, inPanel: !compact)
            } else if !navigation.sidebarVisible && navigation.selection != .home {
                ShellScreenButton(root: root, inPanel: true)
            }
            if compact {
                Divider()
            } else if prefs.policy.developer {
                PhoneDebuggingControls(service: service, switches: true)
            }
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: RelayMetrics.Spacing.m), count: compact ? 1 : 3),
                spacing: RelayMetrics.Spacing.m
            ) {
                tile(
                    L10n.render("폰 화면 켜기"), symbol: "sun.max", on: false,
                    enabled: service.allows(.screen) && !root.isWakingPhone
                ) {
                    Task { await root.wakePhoneScreen() }
                }
                tile(
                    coverControl.releases ? L10n.render("가림 해제") : L10n.render("화면 가리기"), symbol: "eye.slash",
                    on: coverControl.releases, enabled: coverControl.enabled, why: coverNeed?.reason
                ) {
                    toggleCover()
                }
                dndTile
                tile(
                    L10n.render("폰 찾기"), symbol: "bell.and.waves.left.and.right", on: finding,
                    enabled: service.isConnected && !utilities.findBusy
                ) {
                    let stop = findPresentation.stoppable
                    Task { if stop { await utilities.stopFinding() } else { await utilities.find(.both) } }
                }
                tile(
                    L10n.render("음소거"), symbol: "speaker.slash", on: controls.phoneMuted == true,
                    enabled: controls.state(of: .volumeMute).isEnabled,
                    why: PhoneControlNeed.control(controls.state(of: .volumeMute).availability)?.reason
                ) { Task { await controls.perform(.volumeMute) } }
                tile(
                    L10n.render("Mac 출력"), symbol: "speaker.wave.2", on: controls.forwardingPhoneAudio == true,
                    enabled: controls.state(of: .phoneAudioForwarding).isEnabled,
                    why: PhoneControlNeed.control(controls.state(of: .phoneAudioForwarding).availability)?.reason
                ) {
                    Task { await controls.perform(.phoneAudioForwarding) }
                }
            }
            if !compact {
                ForEach(Array(needs.enumerated()), id: \.offset) { _, need in
                    PhoneControlNeedRow(need: need, perform: perform, failureSignal: coverFailureSignal)
                }
                if !dndFeedback.isEmpty {
                    Text(dndFeedback).font(.callout).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                ForEach(Array(utilityLines.enumerated()), id: \.offset) { _, line in
                    Text(line.text).font(.callout).foregroundStyle(line.failure ? RelayStatusColor.danger : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                step(
                    L10n.render("소리"), down: .volumeDown, up: .volumeUp, downSymbol: "speaker.minus",
                    upSymbol: "speaker.plus")
                root.nowPlayingCard()
            }
        }
        .padding(.horizontal, compact ? 8 : RelayMetrics.Spacing.xxl)
        .padding(.top, compact ? 8 : 10).padding(.bottom, 16)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            panelContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { panelContent }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .frame(width: compact ? V4PanelLook.stripWidth : RelayMetrics.Size.inspectorMinWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: protection.phase) { _, phase in
            if phase == .unavailable { coverFailureSignal += 1 }
        }
        .background(V4PanelLook.fill.ignoresSafeArea())
        .task(id: dndFeedback) {
            guard !dndFeedback.isEmpty else { return }
            do { try await Task.sleep(for: MenuBarPolicy.feedbackDuration) } catch { return }
            dndFeedback = ""
        }
        .task(id: service.isConnected) {
            controls.device = service.isConnected ? .ready : .offline
            await controls.refresh()
        }
        .onChange(of: service.mainDeviceID) { _, _ in clearDirectEnable() }
        .onChange(of: service.adbFeatureStates[.screenCover]) { _, state in
            if state == .available { clearDirectEnable() }
        }
    }

    private func tile(
        _ title: String, symbol: String, on: Bool, enabled usable: Bool, why: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        V4PanelTile(
            title: title, symbol: symbol, on: on, enabled: usable && service.isConnected,
            why: why ?? (service.isConnected ? nil : PhoneControlNeed.offline.reason), accent: prefs.policy.accentColor,
            compact: compact, action: action)
    }

    private var dndTile: some View {
        return tile(
            L10n.render("방해 금지"), symbol: "moon", on: dnd.isOn, enabled: service.isConnected && !utilities.dndBusy
        ) {
            ChoicePopUpMenu.popUp(dndChoices)
        }
    }
    private var dndChoices: [ChoicePopUpMenu.Choice] {
        if case .granted(let mode, _) = dnd {
            return PhoneUtilities.DndMode.allCases.map { value in
                ChoicePopUpMenu.Choice(title: DndPresentation.title(value), checked: mode == value.rawValue) {
                    Task { await utilities.setDnd(value) }
                }
            }
        }
        return [
            ChoicePopUpMenu.Choice(title: L10n.render("폰에서 방해 금지 권한 열기"), checked: false) {
                Task { if let message = await DndPermissionRequest.open(service) { dndFeedback = message } }
            }
        ]
    }

    private func step(
        _ title: String, down: RelayControlCommand, up: RelayControlCommand, downSymbol: String, upSymbol: String
    ) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(title).font(.body).frame(width: 36, alignment: .leading)
            Button {
                Task { await controls.perform(down) }
            } label: {
                Image(systemName: downSymbol).frame(maxWidth: .infinity, minHeight: 28)
            }
            .disabled(!controls.state(of: down).isEnabled).accessibilityLabel(title + ", " + L10n.render("낮추기"))
            Button {
                Task { await controls.perform(up) }
            } label: {
                Image(systemName: upSymbol).frame(maxWidth: .infinity, minHeight: 28)
            }
            .disabled(!controls.state(of: up).isEnabled).accessibilityLabel(title + ", " + L10n.render("높이기"))
        }
        .buttonStyle(.bordered)
    }
}

enum V4MacClipboard {
    static func text(from pasteboard: NSPasteboard = .relay) -> String { pasteboard.string(forType: .string) ?? "" }
}

enum V4TodayCalls {
    static func state(connected: Bool, allowed: Bool, rowCount: Int, load: CallListLoadState, refreshing: Bool)
        -> HomeCallPreviewState
    {
        rowCount > 0 && (allowed || !connected)
            ? .rows
            : HomeCallPreviewState.resolve(
                connected: connected, allowed: allowed, rowCount: rowCount, load: load, refreshing: refreshing)
    }
}

enum V4TodayPhotos {
    struct Preview {
        let id: String
        let name: String
        let image: NSImage
    }
    static func previews(_ items: [ProductRecentItem], images: [String: NSImage], limit: Int = 4) -> [Preview] {
        Array(
            items.lazy.compactMap { item in images[item.id].map { Preview(id: item.id, name: item.name, image: $0) } }
                .prefix(limit))
    }
}

private struct V4ClipboardWorkspace: View {
    let root: ProductRoot
    @ObservedObject var service: ProductService
    @ObservedObject var mobile: MobileDataController

    var body: some View {
        if service.activeTransport == .mobileData {
            ClipboardWorkspace(
                root: root, draft: $mobile.draft, isBusy: mobile.isBusy, isReceiving: mobile.isReceivingClipboard,
                phoneStatus: service.status, connected: service.isConnected,
                copyFromMac: { mobile.draft = V4MacClipboard.text() },
                receiveFromPhone: { await mobile.receiveClipboardCompletion() },
                cancelReceive: mobile.cancelClipboardReceive)
        } else if let sharing = root.sharing {
            DirectClipboardWorkspace(root: root, service: service, controller: sharing)
        }
    }
}

struct V4PanelTile: View {
    let title: String
    let symbol: String
    let on: Bool
    let enabled: Bool
    let why: String?
    let accent: ProductAccentColor
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: RelayMetrics.Spacing.xs) {
                Image(systemName: symbol).font(.title3)
                if !compact {
                    Text(title).font(.callout).multilineTextAlignment(.center).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 32 : 50)
            .foregroundStyle(enabled || on ? Color.primary : RelayStatusColor.metadata)
            .background(
                on ? RelayStatusColor.actionFill : compact ? Color.clear : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
            )
            .overlay(
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
                    .strokeBorder(
                        on ? V4MacColors.fill(accent) : Color.primary.opacity(compact ? 0 : 0.25),
                        lineWidth: on ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(V4PlainTileStyle())
        .disabled(!enabled)
        .help(enabled ? title : why.map { title + ": " + $0 } ?? title)
        .accessibilityLabel(title)
        .accessibilityHint(enabled ? "" : (why ?? ""))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct V4PlainTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

enum V4PanelLook {
    static let fill = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2c / 255.0, alpha: 1)
                : NSColor(srgbRed: 0xee / 255.0, green: 0xf0 / 255.0, blue: 0xf4 / 255.0, alpha: 1)
        })
    static let stripWidth: CGFloat = 48

    static func toggleTitle(shown: Bool) -> String { shown ? L10n.render("폰 조작 접기") : L10n.render("폰 조작 펼치기") }
}
