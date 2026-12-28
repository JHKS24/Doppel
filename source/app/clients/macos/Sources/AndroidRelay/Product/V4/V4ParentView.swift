import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

struct MainWindowNavigation: View {
    let root: ProductRoot
    @ObservedObject private var navigation = ShellNavigation.shared

    var body: some View {
        let sidebarLabel = navigation.sidebarVisible ? L10n.render("사이드바 숨기기") : L10n.render("사이드바 보기")
        HStack(spacing: RelayMetrics.Spacing.xs) {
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
        .font(V4PanelLook.navigationFont).buttonStyle(.plain)
        .frame(width: 124, height: 36)
    }
}

struct SettingsWindowNavigation: View {
    @ObservedObject var content: SettingsWindowContent

    var body: some View {
        let label = content.sidebarVisible ? L10n.render("사이드바 숨기기") : L10n.render("사이드바 보기")
        Button {
            content.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.leading").frame(
                width: RelayMetrics.Size.toolbarIcon, height: RelayMetrics.Size.toolbarIcon
            )
            .contentShape(Rectangle())
        }
        .help(label).accessibilityLabel(label)
        .font(V4PanelLook.navigationFont).buttonStyle(.plain)
        .frame(height: 36)
    }
}

@MainActor final class V4SidebarObservation: ObservableObject {
    struct Visible: Equatable {
        let messages: MessageUnseenBadge
        let missed: Int
        let notifications: Int
        let composeNumber: String?

        @MainActor init(_ phone: ProductPhoneModel, _ collections: ProductCollections) {
            messages = MessageUnseenBadge(
                count: phone.macUnseenThreadCount, complete: phone.macUnseenThreadCountComplete)
            missed = phone.missedCallCount
            notifications = collections.unseenNotificationCount
            composeNumber = phone.composeNumber
        }
    }

    @Published private(set) var visible: Visible
    private var subscription: AnyCancellable?

    init(_ phone: ProductPhoneModel, _ collections: ProductCollections, _ service: ProductService) {
        visible = Visible(phone, collections)
        subscription = phone.objectWillChange.merge(with: collections.objectWillChange)
            .merge(with: service.$status.map { $0?.deviceID }.removeDuplicates().dropFirst().map { _ in () })
            .receive(on: DispatchQueue.main).sink { [weak self, weak phone, weak collections] in
                guard let self, let phone, let collections else { return }
                let next = Visible(phone, collections)
                if visible != next { visible = next }
            }
    }
}

struct V4UpdateButton: View {
    @ObservedObject var update: AppUpdateController

    var body: some View {
        if update.offersUpdate {
            Group {
                if let progress = update.requestedProgress {
                    ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
                        .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                        .help(L10n.render("받는 중 \(Int(progress * 100))%"))
                } else {
                    Button {
                        update.update()
                    } label: {
                        Label(AppUpdateController.actionTitle, systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(RelayActionButtonStyle(prominent: true, iconOnly: true))
                    .help(AppUpdateController.actionTitle).accessibilityLabel(AppUpdateController.actionTitle)
                }
            }
            .padding(.trailing, RelayMetrics.Spacing.m)
        }
    }
}

struct V4ParentView: View {
    @ObservedObject private var root: ProductRoot
    private let service: ProductService
    @ObservedObject private var preferences: ProductPreferences
    private let mobile: MobileDataController
    @ObservedObject private var pairings: PairedDeviceStore
    private let phone: ProductPhoneModel
    @StateObject private var sidebar: V4SidebarObservation
    @ObservedObject private var navigation = ShellNavigation.shared
    @ObservedObject private var links: ExternalPhoneLinks
    @AppStorage("ui.v4.phonePanel") private var showsPhonePanel = true
    @State private var callsTab = "recent"
    @State private var pageProblem: ShellPageProblem?

    init(root: ProductRoot) {
        self.root = root
        service = root.service
        preferences = root.preferences
        mobile = root.mobileData
        pairings = root.pairings
        phone = root.phone
        _sidebar = StateObject(wrappedValue: V4SidebarObservation(root.phone, root.collections, root.service))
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
                ScrollViewReader { proxy in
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
                    .task(id: navigation.selection) {
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(navigation.selection.id) }
                    }
                }
                Divider()
                Button {
                    DoppActivityWindow.shared.open(root)
                } label: {
                    MacSidebarRow(title: L10n.render("Dopp 알림"), systemImage: "tray.full", color: .secondary)
                        .padding(.horizontal, RelayMetrics.Spacing.xl)
                }
                .buttonStyle(.plain)
                .help(L10n.render("Dopp 알림") + " (" + DoppActivityWindow.shortcutDisplay + ")")
                .accessibilityLabel(L10n.render("Dopp 알림"))
                HStack(spacing: 0) {
                    Button {
                        SettingsNavigator.open(location: V4SettingsEntry.dashboard.location)
                    } label: {
                        MacSidebarRow(title: L10n.render("설정"), systemImage: "gearshape", color: .secondary)
                            .padding(.horizontal, RelayMetrics.Spacing.xl)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.render("설정") + " (⌘,)")
                    .accessibilityLabel(L10n.render("설정"))
                    V4UpdateButton(update: root.appUpdate)
                }
            }
            .padding(.bottom, RelayMetrics.Spacing.m)
            .toolbar(removing: .sidebarToggle)
            .relaySidebarColumn(.main)
            .background { NativeMaterial(material: .sidebar).ignoresSafeArea() }
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    StartupNoticeBanner(startup: root.startup)
                    ShellProblemBanner(root: root, page: pageProblem)
                    if pairings.isLoading && !pairings.isLoaded {
                        ProgressView(L10n.render("기기 불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if pairings.isLoaded && pairings.problem == nil && pairings.value.devices.isEmpty {
                        ShellOnboarding()
                    } else {
                        detail
                    }
                }
                .onPreferenceChange(ShellPageProblem.self) { pageProblem = $0 }
                .frame(minWidth: RelayMetrics.Size.shellDetailMinimum, maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { TitlebarBand() }
            }
            .background(AppVisibilityReporter())
            .navigationTitle(V4Sidebar.title(navigation.selection))
        }
        .inspector(isPresented: .constant(true)) {
            V4PhonePanel(root: root, compact: !showsPhonePanel)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.22)).frame(width: 1)
                        .ignoresSafeArea(edges: .top).allowsHitTesting(false).accessibilityHidden(true)
                }
                .inspectorColumnWidth(showsPhonePanel ? RelayMetrics.Size.inspectorMinWidth : V4PanelLook.stripWidth)
                .toolbar {
                    if showsPhonePanel {
                        ToolbarItem {
                            Text(L10n.render("폰 조작")).font(.relayPageTitle).foregroundStyle(.primary).padding(
                                .leading, RelayMetrics.Spacing.xl)
                        }.productToolbarBackground()
                        if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
                    }
                    ToolbarItem(placement: .primaryAction) { phonePanelToggle }.productToolbarBackground()
                }
        }
        .modifier(
            WhatsNewPresenter(news: root.whatsNew, waits: navigation.setupPresented || navigation.shortcutsPresented)
        )
        .modifier(RelayToolbarTitle())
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
                startsAtLogin: root.loginItem.state.isEnabled,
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
        .onChange(of: sidebar.visible.composeNumber) { _, number in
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
                guard !Task.isCancelled else { return }
            }
            await service.refresh(force: true)
        }
    }

    private var phonePanelToggle: some View {
        Button {
            showsPhonePanel.toggle()
        } label: {
            Image(systemName: showsPhonePanel ? "sidebar.trailing" : "sidebar.right")
                .font(V4PanelLook.navigationFont)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.trailing, showsPhonePanel ? 12 : 0)
        .offset(x: showsPhonePanel ? 0 : 5)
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
        sidebar.visible.messages
    }
    private func badgeText(_ section: ShellSection) -> String? {
        section == .messages ? messagesBadge.text : ShellSection.badge(badgeCount(section))
    }
    private func badgeCount(_ section: ShellSection) -> Int {
        switch section {
        case .notifications: sidebar.visible.notifications
        case .messages: messagesBadge.count
        case .calls: sidebar.visible.missed
        default: 0
        }
    }

    @ViewBuilder private var detail: some View {
        switch navigation.selection {
        case .home:
            V4TodayView(root: root, showsDevice: true)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Text(V4Sidebar.title(.home)).font(.relayPageTitle).relayPageTitleInset()
                    }.productToolbarBackground()
                    if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
                    ToolbarItem {
                        Button {
                            root.showQuickAccess()
                        } label: {
                            Label(L10n.render("전화 또는 문자"), systemImage: "phone")
                                .labelStyle(RelayButtonLabelStyle()).lineLimit(1).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).relaySearchCapsule().contentShape(
                                    Capsule()
                                )
                                .frame(width: RelayMetrics.Size.workspaceSearch)
                        }.buttonStyle(.plain).padding(
                            .trailing, RelayMetrics.Spacing.xxl - RelayMetrics.Size.toolbarItemInset
                        )
                        .disabled(root.quickAction == nil).accessibilityLabel(L10n.render("전화 또는 문자"))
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
        case .clipboard:
            V4ClipboardWorkspace(root: root, service: service)
                .id(ObjectIdentifier(root.clipboardHistory))
        }
    }
}

struct V4TodayView: View {
    let root: ProductRoot
    private let service: ProductService
    @StateObject private var observation: V4TodayObservation
    @StateObject private var recent: HomeRecentModel
    @State private var clipboardFeedback = ""
    @State private var clipboardBusy = false

    private let showsDevice: Bool

    init(root: ProductRoot, showsDevice: Bool) {
        self.showsDevice = showsDevice
        self.root = root
        service = root.service
        _observation = StateObject(wrappedValue: V4TodayObservation(service: root.service))
        _recent = StateObject(
            wrappedValue: HomeRecentModel(
                collections: root.collections, phone: root.phone, history: root.$clipboardHistory.eraseToAnyPublisher())
        )
    }

    var body: some View {
        GeometryReader { area in page(wide: area.size.width >= 700, compactPhotos: area.size.width < 480) }
    }

    private func page(wide: Bool, compactPhotos: Bool) -> some View {
        let notifications = recent.visibleNotifications(root.collections.notificationRowsAccess)
        let hasPhotos = observation.visible.photosEnabled && !root.recentContent.homePhotos.items.isEmpty
        let hasItems =
            !recent.calls.isEmpty || !notifications.isEmpty || hasPhotos
            || (observation.visible.clipboardEnabled && recent.clipboard?.source == .phone)
        return ScrollView {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                if showsDevice {
                    V4DeviceCardView(root: root, placement: .dashboard(hasItems: hasItems))
                } else if !service.isConnected && hasItems {
                    Text(L10n.render("마지막으로 받은 내용")).font(.callout).foregroundStyle(.secondary).padding(
                        .horizontal, RelayMetrics.Spacing.m)
                }
                V4EnableAllHomeRow(root: root)
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: RelayMetrics.Spacing.xl, alignment: .top),
                        count: wide ? 2 : 1), spacing: RelayMetrics.Spacing.xl
                ) {
                    Self.card(root, wide, L10n.render("새 알림"), link: L10n.render("모두 보기"), section: .notifications) {
                        if notifications.isEmpty {
                            if !service.isConnected && recent.notificationsLoad == .notRequested {
                                empty(L10n.render("저장된 알림이 없어요"))
                            } else if service.isConnected && !service.allows(.notifications) {
                                featureOff(.notifications, fallback: L10n.render("알림을 사용할 수 없어요. 설정과 폰 권한을 확인해 주세요."))
                            } else if observation.visible.notificationUpdatesPaused,
                                recent.notificationsLoad == .notRequested || recent.notificationsLoad == .failed
                            {
                                empty(L10n.render("이동통신망에서 알림 업데이트 멈춤"))
                            } else {
                                stateLine(
                                    .notifications(recent.notificationsLoad), card: .notifications, phoneRefresh: false
                                ) {
                                    await root.collections.refreshNotifications()
                                }
                            }
                        }
                        ForEach(notifications) { item in
                            if item.id != notifications.first?.id { Divider() }
                            Button {
                                root.showNotification(item.id)
                            } label: {
                                HStack(spacing: RelayMetrics.Spacing.l) {
                                    NotificationAppIcon(item: item, collection: root.collections, edge: 30)
                                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                                        Text(item.title.isEmpty ? item.appName : item.title).font(.body.weight(.medium))
                                            .lineLimit(1)
                                        if item.ownReply != nil || !item.body.isEmpty
                                            || (!item.title.isEmpty && item.title != item.appName)
                                        {
                                            Text(item.ownReplyLine ?? (item.body.isEmpty ? item.appName : item.body))
                                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Text(
                                        RelayFormat.listDate(
                                            Date(timeIntervalSince1970: Double(item.postedAtEpochMilliseconds) / 1_000))
                                    )
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                                }.frame(minHeight: 38).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(item.appName)
                        }
                        if !notifications.isEmpty, recent.notificationsLoad == .failed,
                            service.allows(.notifications), !observation.visible.notificationUpdatesPaused
                        {
                            stateLine(.failed, card: .notifications, phoneRefresh: false) {
                                await root.collections.refreshNotifications()
                            }
                        }
                    }
                    Self.card(root, wide, L10n.render("최근 통화"), link: L10n.render("전화 열기"), section: .calls) {
                        switch V4TodayCalls.state(
                            connected: service.isConnected, allowed: service.allows(.calls),
                            rowCount: recent.calls.count,
                            load: recent.callsLoad, refreshing: recent.isRefreshing)
                        {
                        case .rows:
                            ForEach(Array(recent.calls.prefix(3))) { call in
                                if call.id != recent.calls.first?.id { Divider() }
                                HomeCallRow(
                                    call: call, canDial: recent.canDial, country: root.phone.phoneNumberCountryISO
                                ) { dialFromHome(call) }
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
                        DialResultLine(model: root.phone, place: .home)
                    }
                    V4TodayPhotosCard(
                        root: root, connected: service.isConnected,
                        isOff: !observation.visible.photosEnabled || service.featureOffReason(.photos) != nil,
                        wide: wide, compact: compactPhotos
                    ) {
                        featureOff(.photos, fallback: FeatureOffReason.macOff.detail)
                    }
                    Self.card(root, wide, L10n.render("클립보드"), link: L10n.render("기록 보기"), section: .clipboard) {
                        if !observation.visible.clipboardEnabled {
                            featureOff(.clipboard, fallback: FeatureOffReason.macOff.detail)
                        } else if let item = recent.clipboard {
                            HStack(spacing: RelayMetrics.Spacing.l) {
                                ClipboardThumbnail(item: item, history: root.clipboardHistory, edge: 44, width: 56)
                                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                                    Text(item.kind == .image ? L10n.render("이미지") : item.rowPreview).lineLimit(2)
                                    Text(RelayFormat.listDate(item.orderingDate)).font(.callout).foregroundStyle(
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
                        if observation.visible.clipboardEnabled, !clipboardFeedback.isEmpty {
                            Text(clipboardFeedback).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.xxxl)
        }
        .onChange(of: ObjectIdentifier(root.clipboardHistory)) { _, _ in
            clipboardBusy = false
            clipboardFeedback = ""
        }
        .onChange(of: recent.clipboard?.id) { _, _ in clipboardFeedback = "" }
        .task(id: clipboardFeedback) {
            guard !clipboardFeedback.isEmpty else { return }
            do { try await Task.sleep(for: MenuBarPolicy.feedbackDuration) } catch { return }
            clipboardFeedback = ""
        }
        .onDisappear { if root.phone.dialPlace == .home { root.phone.dialPlace = nil } }
        .task(id: "\(service.isConnected)/\(service.status?.deviceID ?? "")") {
            let refreshID = recent.beginRefresh()
            defer { recent.finishRefresh(refreshID) }
            guard service.isConnected else { return }
            await root.collections.refreshNotifications()
            guard !Task.isCancelled else { return }
            await root.phone.refreshCalls()
        }
    }

    fileprivate static func card<Content: View>(
        _ root: ProductRoot, _ wide: Bool, _ title: String, link: String, section: ShellSection,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let top = section == .notifications || section == .calls
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L10n.render("모두 보기")) { root.showMainSection(section) }
                    .buttonStyle(.link).help(link).accessibilityLabel(title + ", " + link)
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) { content() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.xl)
        .frame(
            maxWidth: .infinity, minHeight: wide ? (top ? 218 : 164) : nil, maxHeight: .infinity, alignment: .topLeading
        )
        .relayCard()
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func featureOff(_ feature: ProductFeature, fallback: String) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(service.featureOffReason(feature)?.homeDetail(feature) ?? fallback).font(.callout).foregroundStyle(
                .secondary
            )
            .fixedSize(horizontal: false, vertical: true)
            FeatureOffActions(service: service, feature: feature, prominent: false).offset(y: -1)
        }
        .frame(maxHeight: .infinity)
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
                    }.buttonStyle(RelayActionButtonStyle()).disabled(phoneRefresh && recent.isRefreshing)
                }
            }
        }
    }

    private func dialFromHome(_ call: CallHistoryPayload) {
        root.phone.onSamePhone { await root.phone.dial(number: call.number, name: call.displayName, from: .home) }
    }

    private func clipboardAction(_ item: ClipboardHistoryItem, send: Bool) {
        let history = root.clipboardHistory
        clipboardFeedback = ""
        clipboardBusy = true
        Task {
            defer { if root.clipboardHistory === history { clipboardBusy = false } }
            guard root.clipboardHistory === history else { return }
            let message: String
            if send {
                message = ClipboardDeliveryPresentation.message(await MirrorClipboardActions.send(item, root: root))
            } else {
                let copied = await MirrorClipboardActions.copy(item, history: root.clipboardHistory)
                message = copied ? L10n.render("복사했어요.") : L10n.render("복사하지 못했어요.")
            }
            if root.clipboardHistory === history, item.id == recent.clipboard?.id { clipboardFeedback = message }
        }
    }
}

struct V4PhonePanel: View {
    @ObservedObject private var root: ProductRoot
    let compact: Bool
    @ObservedObject private var navigation = ShellNavigation.shared
    @ObservedObject private var service: ProductService
    @ObservedObject private var controls: RelayControlSurfaceModel
    @ObservedObject private var phoneControl: PhoneControlCoordinator
    @ObservedObject private var utilities: PhoneUtilities
    @ObservedObject private var protection: ScreenProtectionController
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var connection: ConnectionController
    @ObservedObject private var audio: AudioSharingController
    @State private var dndFeedback = ""
    @State private var coverFailureSignal = 0
    @State private var wakeFailure: String?
    @State private var audioFailure: String?
    @State private var directEnableFailed = false
    @State private var directEnableReason: PhoneADBUserEnable.Reason?
    private enum Control { case wake, cover, dnd, find, mute, audio }
    @State private var pressed: Control?
    @State private var tip: Control?
    @State private var directEnableRequest: UUID?

    init(root: ProductRoot, compact: Bool = false) {
        self.compact = compact
        self.root = root
        service = root.service
        controls = root.uiControls.controls
        utilities = root.phoneUtilities
        phoneControl = root.phoneControl
        protection = root.mirror.protection
        prefs = root.preferences
        connection = root.connection
        audio = root.audio
    }

    private var coverControl: CoverControl {
        let need = PhoneControlNeed.screenProtection(
            connected: service.isConnected, featureOn: protection.enabled,
            adb: service.adbFeatureStates[.screenCover], mirrorOpen: protection.hasOwners,
            enableFailed: protection.userADBEnableFailure != nil || directEnableFailed,
            enableFailure: protection.userADBEnableFailureReason ?? directEnableReason,
            macScreenOn: prefs.policy.permits(.screen), canEnablePhone: service.canEnablePhoneFeaturesForSetup,
            ipv6Only: connection.unsupportedADBNetwork, phase: protection.phase, usable: cover.isEnabled,
            failure: protection.failureCode, accessibilityOpened: protection.openedPhoneAccessibility,
            openingFailure: protection.openingFailure, coversOnUnlock: protection.coversOnUnlock)
        return CoverControl(
            releases: cover.releases, enabled: cover.isEnabled,
            busy: cover.settling, need: need)
    }
    private var coverNeed: PhoneControlNeed? { coverControl.need }

    private func toggleCover() { cover.perform(on: protection) }

    private var needs: [PhoneControlNeed] {
        if !service.isConnected { return [] }
        var result: [PhoneControlNeed] = []
        if let coverNeed {
            result.append(
                coverNeed.fix == .openScreen
                    ? PhoneControlNeed(
                        reason: L10n.render("화면 가리기") + ": " + coverNeed.reason, detail: coverNeed.detail, fix: nil)
                    : coverNeed)
        }
        let paused = service.debuggingState?.pausedForApp == true
        if paused, !result.contains(.debuggingPausedForApp) { result.append(.debuggingPausedForApp) }
        if let reason = ScreenNotReadyReason.current(root: root), !result.contains(where: { $0.reason == reason.title })
        {
            result.append(reason.need)
        }
        if !paused,
            let mirror = PhoneControlNeed.mirrorADB(
                service.mirrorADBEnableFailure, macFeatureOn: prefs.policy.permits(.screen),
                canEnablePhone: service.canEnablePhoneFeaturesForSetup),
            !result.contains(where: { $0.reason == mirror.reason })
        {
            result.append(mirror)
        }
        let named: [(RelayControlCommand, String)] = [
            (.volumeMute, L10n.render("음소거")), (.phoneAudioForwarding, L10n.render("Mac 출력")),
            (.volumeUp, L10n.render("소리")), (.volumeDown, L10n.render("소리")),
        ]
        for (command, name) in named {
            if let need = PhoneControlNeed.control(controls.reported(command), name: name), !result.contains(need) {
                result.append(need)
            }
        }
        if let failure = audio.failure { result.append(PhoneControlNeed(reason: failure, detail: nil, fix: nil)) }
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
        case .reconnect:
            PhoneConnectAction.current(service, paired: root.pairings.main != nil).perform(service: service)
        case .turnOnProtection: ScreenCoverSwitch.turnOn(root.mirror)
        case .enableFeature: prefs.set(.screen, enabled: true)
        case .enablePhoneFeature:
            guard let device = service.mainDeviceID else { return }
            let source = pressed ?? .wake
            Task {
                do { try await service.requestPhoneFeatureEnable(.screen, deviceID: device) } catch {
                    guard device == service.mainDeviceID else { return }
                    pressed = source
                    dndFeedback = L10n.render("폰에서 화면 기능을 켜지 못했어요. 폰의 \(ProductName.app) 앱에서 직접 켜 주세요.")
                }
            }
        case .requestADBEnable:
            clearDirectEnable()
            if protection.hasOwners {
                protection.requestADBEnable()
            } else if let device = service.mainDeviceID {
                let request = UUID()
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
        case .requestMirrorADBEnable, .retryScreen: root.performScreenFix(fix)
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
        FindPhonePresentation(
            state: utilities.finding, nowMilliseconds: Int64(Date().timeIntervalSince1970 * 1000),
            phoneClockOffset: service.session?.phoneClockOffset)
    }
    private var finding: Bool { findPresentation.active }
    private var dndFailure: String? {
        utilities.dndFailed ? L10n.render("방해 금지 요청을 처리하지 못했어요. 다시 시도해 주세요.") : nil
    }
    private var dndLine: String? { dndFailure ?? (utilities.dndHeldByPhone ? DndPresentation.heldByPhone : nil) }
    private var findFailure: String? {
        utilities.findFailed ? L10n.render("폰 찾기 요청을 처리하지 못했어요. 다시 시도해 주세요.") : nil
    }
    private var coverFailure: String? {
        guard let need = coverNeed, need.fix == .retryCover || protection.phase == .unavailable || directEnableFailed
        else { return nil }
        return [need.reason, need.detail].compactMap { $0 }.joined(separator: ". ")
    }
    private var utilityLines: [(text: String, failure: Bool)] {
        var lines: [(text: String, failure: Bool)] = []
        if let dndLine { lines.append((dndLine, dndFailure != nil)) }
        if let findFailure {
            lines.append((findFailure, true))
        } else if findPresentation.requested, !findPresentation.active, let status = findPresentation.status {
            lines.append((status, false))
        }
        return lines
    }

    private func need(of control: Control) -> PhoneControlNeed? {
        if control == .audio, audio.isRequested { return nil }
        guard service.isConnected else {
            let action = PhoneConnectAction.current(service, paired: root.pairings.main != nil)
            return action.isEnabled
                ? .offline : PhoneControlNeed(reason: PhoneControlNeed.offline.reason, detail: action.help, fix: nil)
        }
        switch control {
        case .wake:
            return service.allows(.screen)
                ? nil
                : .screenFeatureOff(
                    macOn: prefs.policy.permits(.screen),
                    canEnablePhone: service.canEnablePhoneFeaturesForSetup)
        case .cover: return coverNeed
        case .dnd, .find: return nil
        case .mute: return .control(controls.reported(.volumeMute))
        case .audio: return .control(controls.reported(.phoneAudioForwarding))
        }
    }
    private func results(of control: Control) -> [String] {
        let said = control == pressed && !dndFeedback.isEmpty ? [dndFeedback] : []
        switch control {
        case .wake: return said.isEmpty ? [wakeFailure].compactMap { $0 } : said
        case .dnd: return said + [dndLine].compactMap { $0 }
        case .find: return said + utilityLines.map(\.text).filter { $0 != dndLine }
        case .audio: return said + [audioFailure].compactMap { $0 }
        default: return said
        }
    }
    private var pressedResults: [String] { compact ? pressed.map(results) ?? [] : [] }
    private var tipIsOver: Bool { tip.map { need(of: $0) == nil && results(of: $0).isEmpty } ?? false }

    private func followAudio(_ state: AudioSharingController.State) {
        switch state {
        case .connecting: break
        case .failed(let message): audioFailure = message
        case .off: audioFailure = nil
        case .sharing:
            audioFailure = nil
            if pressed == .audio { pressed = nil }
        }
    }

    private func tipContent(_ control: Control) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if let need = need(of: control) {
                PhoneControlNeedRow(need: need) { fix in
                    tip = nil
                    dndFeedback = ""
                    pressed = control
                    perform(fix)
                }
            }
            ForEach(results(of: control), id: \.self) { line in
                Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(RelayMetrics.Spacing.xl).frame(width: RelayMetrics.Size.shellPopoverMinimum, alignment: .leading)
    }

    private var panelContent: some View {
        VStack(spacing: compact ? RelayMetrics.Spacing.m : RelayMetrics.Spacing.l) {
            if service.isConnected || service.phase == .reconnecting || service.phase == .searching || compact
                || (!navigation.sidebarVisible && navigation.selection != .home)
            {
                ShellScreenButton(root: root, inPanel: !compact)
            } else {
                ShellScreenButton(root: root, inPanel: true, onlyWhileRequested: true)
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
                    .wake, L10n.render("폰 화면 켜기"), symbol: "sun.max", on: false,
                    enabled: service.allows(.screen) && !root.isWakingPhone,
                    why: service.blockedHelp(.screen), failure: wakeFailure
                ) {
                    wakeFailure = nil
                    let epoch = service.identityEpoch
                    Task {
                        guard epoch == service.identityEpoch, let outcome = await root.wakePhoneScreen(),
                            epoch == service.identityEpoch
                        else { return }
                        if case .failed = outcome, service.status?.isInteractive == true { return }
                        pressed = .wake
                        dndFeedback = PhoneWakePresentation.line(outcome, releasedCover: root.lastWakeReleasedCover)
                        if case .failed = outcome { wakeFailure = dndFeedback }
                    }
                }
                tile(
                    .cover, coverControl.releases ? L10n.render("가림 해제") : L10n.render("화면 가리기"), symbol: "lock.shield",
                    on: coverControl.releases, enabled: coverControl.enabled, why: coverNeed?.reason,
                    failure: coverFailure
                ) {
                    toggleCover()
                }
                dndTile
                tile(
                    .find, L10n.render("폰 찾기"), symbol: "bell.and.waves.left.and.right", on: finding,
                    enabled: service.isConnected && !utilities.findBusy, failure: findFailure
                ) {
                    let stop = findPresentation.stoppable
                    let identity = service.identityEpoch
                    Task {
                        await PhoneUtilities.perform(for: identity, current: { service.identityEpoch }) {
                            if stop { await utilities.stopFinding() } else { await utilities.find(.both) }
                        }
                    }
                }
                tile(
                    .mute, L10n.render("음소거"), symbol: "speaker.slash",
                    on: phoneControl.confirmedMediaVolume?.muted ?? (controls.phoneMuted == true),
                    enabled: controls.volumeEnabled(.volumeMute, phone: phoneControl),
                    why: PhoneControlNeed.control(controls.reported(.volumeMute))?.reason,
                    failure: PhoneControlNeed.failure(controls.reported(.volumeMute))
                ) { mute() }
                tile(
                    .audio, L10n.render("Mac 출력"), symbol: "speaker.wave.2", on: audio.isRequested,
                    enabled: controls.state(of: .phoneAudioForwarding).isEnabled,
                    why: PhoneControlNeed.control(controls.reported(.phoneAudioForwarding))?.reason,
                    progress: audio.state == .connecting ? audio.label : nil,
                    failure: audio.failure ?? PhoneControlNeed.failure(controls.reported(.phoneAudioForwarding))
                ) {
                    audioFailure = nil
                    if audio.isRequested { audio.stop() } else { shareAudio() }
                }
            }
            if !compact {
                step(
                    L10n.render("소리"), down: .volumeDown, up: .volumeUp, downSymbol: "speaker.minus",
                    upSymbol: "speaker.plus")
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
            }
        }
        .padding(.horizontal, compact ? 8 : RelayMetrics.Spacing.xxl)
        .padding(.top, compact ? 8 : 10).padding(.bottom, RelayMetrics.Spacing.xl)
    }

    var body: some View {
        VStack(spacing: 0) {
            TitlebarBand()
            ScrollView { panelContent }.scrollBounceBehavior(.basedOnSize)
            if !compact {
                root.nowPlayingCard().padding(.horizontal, RelayMetrics.Spacing.xxl).padding(
                    .bottom, RelayMetrics.Spacing.xl)
            }
        }
        .frame(width: compact ? V4PanelLook.stripWidth : RelayMetrics.Size.inspectorMinWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: protection.phase) { _, phase in
            if phase == .unavailable {
                coverFailureSignal += 1
                if compact, pressed == .cover { tip = .cover }
            } else if phase == .protected, pressed == .cover {
                pressed = nil
            }
        }
        .onChange(of: audio.state) { _, state in followAudio(state) }
        .background(V4PanelLook.fill.ignoresSafeArea())
        .onChange(of: pressedResults) { _, lines in if !lines.isEmpty { tip = pressed } }
        .onChange(of: tipIsOver) { _, over in if over { tip = nil } }
        .onChange(of: compact) { _, _ in tip = nil }
        .task(id: findPresentation.nextExpiry) { [findPresentation] in await findPresentation.refreshAtExpiry(utilities)
        }
        .task(id: dndFeedback) {
            guard !dndFeedback.isEmpty else { return }
            do { try await Task.sleep(for: MenuBarPolicy.feedbackDuration) } catch { return }
            dndFeedback = ""
        }
        .task(id: service.isConnected) {
            controls.device = service.isConnected ? .ready : .offline
            await controls.refresh()
        }
        .onChange(of: service.identityEpoch) { _, _ in
            clearDirectEnable()
            wakeFailure = nil
            audioFailure = nil
            dndFeedback = ""
            pressed = nil
            tip = nil
        }
        .onChange(of: service.status?.isInteractive) { _, on in
            if on == true, let wakeFailure {
                if pressed == .wake, dndFeedback == wakeFailure { dndFeedback = "" }
                self.wakeFailure = nil
            }
        }
        .onChange(of: service.adbFeatureStates[.screenCover]) { _, state in
            if state == .available { clearDirectEnable() }
        }
    }

    private func tile(
        _ control: Control, _ title: String, symbol: String, on: Bool, enabled usable: Bool, why: String? = nil,
        progress: String? = nil,
        failure: String? = nil, action: @escaping () -> Void
    ) -> some View {
        let canStop = control == .audio && audio.isRequested
        let ready = canStop || (usable && service.isConnected)
        return V4PanelTile(
            title: title, symbol: symbol, on: on, enabled: ready,
            why: canStop ? nil : why ?? (service.isConnected ? nil : PhoneControlNeed.offline.reason),
            progress: progress, failure: service.isConnected ? failure : nil,
            accent: prefs.policy.accentColor, compact: compact, explains: compact && need(of: control) != nil
        ) {
            dndFeedback = ""
            pressed = control
            if ready { action() } else { tip = control }
        }
        .popover(
            isPresented: Binding(get: { tip == control }, set: { if !$0, tip == control { tip = nil } }),
            arrowEdge: .leading
        ) {
            tipContent(control)
        }
    }

    private var dndTile: some View {
        return tile(
            .dnd, L10n.render("방해 금지"), symbol: "moon", on: dnd.isOn,
            enabled: service.isConnected && !utilities.dndBusy,
            failure: dndFailure
        ) {
            ChoicePopUpMenu.popUp(dndChoices)
        }
    }
    private var dndChoices: [ChoicePopUpMenu.Choice] {
        if dnd.canChange {
            let identity = service.identityEpoch
            return PhoneUtilities.DndMode.allCases.map { value in
                ChoicePopUpMenu.Choice(title: DndPresentation.title(value), checked: dnd.isChecked(value)) {
                    Task {
                        await PhoneUtilities.perform(for: identity, current: { service.identityEpoch }) {
                            await utilities.setDnd(value)
                        }
                    }
                }
            }
        }
        return [
            ChoicePopUpMenu.Choice(title: L10n.render("폰에 권한 요청"), checked: false) {
                Task {
                    if let message = await DndPermissionRequest.open(service) {
                        pressed = .dnd
                        dndFeedback = message
                    }
                }
            }
        ]
    }

    private func mute() {
        onSamePhone({ service.mainDeviceID }) {
            await controls.perform(.volumeMute)
            if compact, pressed == .mute, need(of: .mute) != nil { tip = .mute }
        }
    }

    private func shareAudio() {
        onSamePhone({ service.mainDeviceID }) {
            await controls.perform(.phoneAudioForwarding)
            audioFailure = audio.failure
            if compact, pressed == .audio, audioFailure != nil || need(of: .audio) != nil { tip = .audio }
        }
    }

    private func control(_ command: RelayControlCommand) {
        onSamePhone({ service.mainDeviceID }) { await controls.perform(command) }
    }

    private func step(
        _ title: String, down: RelayControlCommand, up: RelayControlCommand, downSymbol: String, upSymbol: String
    ) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(title).font(.body).fixedSize().frame(
                minWidth: RelayMetrics.Size.control + RelayMetrics.Spacing.xs, alignment: .leading)
            Button {
                control(down)
            } label: {
                Image(systemName: downSymbol).frame(maxWidth: .infinity, minHeight: 28)
            }
            .disabled(!controls.volumeEnabled(down, phone: phoneControl)).accessibilityLabel(
                title + ", " + L10n.render("낮추기"))
            Button {
                control(up)
            } label: {
                Image(systemName: upSymbol).frame(maxWidth: .infinity, minHeight: 28)
            }
            .disabled(!controls.volumeEnabled(up, phone: phoneControl)).accessibilityLabel(
                title + ", " + L10n.render("높이기"))
        }
        .buttonStyle(RelayActionButtonStyle())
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
        let item: ProductRecentItem
        let image: NSImage?
        var id: String { item.id }
    }
    static func previews(
        _ items: [ProductRecentItem], images: [String: NSImage], limit: Int = RecentThumbnailPipeline.homeItems
    ) -> [Preview] {
        items.prefix(limit).map { Preview(item: $0, image: images[$0.id]) }
    }
    enum Empty: Equatable {
        case notConnected, featureOff, failed, notRead, none
        var line: String {
            switch self {
            case .notConnected: L10n.render("연결되면 최근 사진을 보여 줘요")
            case .featureOff: ""
            case .failed: L10n.render("최근 사진을 읽지 못했어요. 사진 화면에서 다시 시도해 주세요.")
            case .notRead: L10n.render("사진 화면을 열면 여기에 보여요")
            case .none: L10n.render("표시할 최근 사진이 없어요")
            }
        }
    }
    static func empty(connected: Bool, off: Bool, failed: Bool, page: ProductRecentPage?) -> Empty {
        if off { return .featureOff }
        if !connected { return .notConnected }
        if failed { return .failed }
        guard let page, page.items.isEmpty else { return .notRead }
        return .none
    }
}

private struct V4TodayPhotosCard<Off: View>: View {
    let root: ProductRoot
    let connected: Bool
    let isOff: Bool
    let wide: Bool
    let compact: Bool
    let off: Off
    @ObservedObject private var content: RecentContentController

    init(root: ProductRoot, connected: Bool, isOff: Bool, wide: Bool, compact: Bool, @ViewBuilder off: () -> Off) {
        self.root = root
        self.connected = connected
        self.isOff = isOff
        self.wide = wide
        self.compact = compact
        self.off = off()
        content = root.recentContent
    }

    var body: some View {
        let title = content.homePhotos.isRecent ? L10n.render("최근 사진") : L10n.render("사진")
        V4TodayView.card(root, wide, title, link: L10n.render("사진 열기"), section: .photos) { photos }
    }

    @ViewBuilder private var photos: some View {
        let previews = V4TodayPhotos.previews(content.homePhotos.items, images: content.thumbnailImages)
        if isOff || previews.isEmpty {
            switch V4TodayPhotos.empty(
                connected: connected, off: isOff, failed: content.loadErrors[.photos] != nil,
                page: content.pages[.photos])
            {
            case .featureOff: off
            case let other:
                Text(other.line).font(.callout).foregroundStyle(.secondary).frame(
                    maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: RelayMetrics.Spacing.m), count: compact ? 2 : 4),
                spacing: RelayMetrics.Spacing.m
            ) {
                ForEach(previews, id: \.id) { preview in
                    Button {
                        root.showMainSection(.photos)
                        content.preview(preview.item, kind: .photos)
                    } label: {
                        Color.clear.aspectRatio(compact ? 1.5 : 1, contentMode: .fit)
                            .overlay {
                                if let image = preview.image {
                                    Image(nsImage: image).resizable().scaledToFill()
                                } else {
                                    Rectangle().fill(.quaternary).overlay {
                                        Image(systemName: "photo").foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                    }
                    .buttonStyle(.plain).accessibilityLabel(preview.item.name)
                }
            }
        }
    }
}

private struct V4ClipboardWorkspace: View {
    let root: ProductRoot
    @ObservedObject var service: ProductService
    @StateObject private var route: ClipboardRoute

    init(root: ProductRoot, service: ProductService) {
        self.root = root
        self.service = service
        _route = StateObject(
            wrappedValue: ClipboardRoute(
                internet: root.mobileData, local: root.sharing,
                receiveImage: { [weak root] request in
                    try await root?.imageClipboard?.receiveForOwner(request: request) ?? false
                }))
    }

    var body: some View {
        let internet = service.activeTransport == .mobileData
        ClipboardWorkspace(
            root: root,
            draft: Binding(get: { route.draft(overInternet: internet) }, set: { route.write($0) }),
            isReceiving: route.isReceiving,
            phoneStatus: service.status, connected: service.isConnected,
            copyFromMac: { route.write(V4MacClipboard.text()) },
            receiveFromPhone: { await route.receive(overInternet: internet) }, cancelReceive: route.cancelReceive)
    }
}

struct V4PanelTile: View {
    let title: String
    let symbol: String
    let on: Bool
    let enabled: Bool
    let why: String?
    var progress: String? = nil
    var failure: String? = nil
    let accent: ProductAccentColor
    var compact = false
    var explains = false
    let action: () -> Void

    static func help(title: String, enabled: Bool, why: String?, progress: String? = nil, failure: String?) -> String {
        (failure ?? progress ?? (enabled ? nil : why)).map { title + ": " + $0 } ?? title
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: RelayMetrics.Spacing.xs) {
                Image(systemName: symbol).font(.title3)
                    .frame(height: RelayMetrics.Size.iconMedium)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: progress != nil)
                    .overlay(alignment: .topTrailing) {
                        if compact, failure != nil {
                            Image(systemName: "exclamationmark.circle.fill").font(.caption).foregroundStyle(
                                RelayStatusColor.danger
                            )
                            .background(V4PanelLook.fill, in: Circle())
                            .offset(x: RelayMetrics.Spacing.m, y: -RelayMetrics.Spacing.xs)
                        }
                    }
                if !compact {
                    Text(title).font(.callout).multilineTextAlignment(.center).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .offset(y: -0.5)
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
        .disabled(!enabled && !explains)
        .help(Self.help(title: title, enabled: enabled, why: why, progress: progress, failure: failure))
        .accessibilityLabel(title)
        .accessibilityHint(failure ?? progress ?? (enabled ? "" : (why ?? "")))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct V4PlainTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

enum V4PanelLook {
    static let navigationFont = Font.title3.weight(.medium)
    static let fill = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2c / 255.0, alpha: 1)
                : NSColor(srgbRed: 0xee / 255.0, green: 0xf0 / 255.0, blue: 0xf4 / 255.0, alpha: 1)
        })
    static let stripWidth: CGFloat = 48

    static func toggleTitle(shown: Bool) -> String { shown ? L10n.render("폰 조작 접기") : L10n.render("폰 조작 펼치기") }
}
