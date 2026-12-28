import AndroidRelayCore
import AppKit
import SwiftUI

struct MenuBarDeviceRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let column = GridItem(.flexible(), spacing: RelayMetrics.Spacing.m)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.m) { content }
            LazyVGrid(columns: [column, column], spacing: RelayMetrics.Spacing.m) { content }
        }
    }
}

struct V4MenuPopover: View {
    let root: ProductRoot
    let showMainWindow: () -> Void
    @State private var visibility = MenuBarWindowVisibility()
    @State private var contentHeight = RelayMetrics.Size.menuPopoverInitialHeight

    var body: some View {
        Group {
            if visibility.isPresented {
                V4MenuContent(
                    root: root, contentHeight: $contentHeight, maximumHeight: visibility.maximumHeight,
                    showMainWindow: showMainWindow)
            } else {
                Color.clear.frame(height: min(contentHeight, visibility.maximumHeight))
            }
        }
        .frame(width: MenuBarPolicy.preferredWidth(language: L10n.language))
        .background(MenuBarVisibilityProbe { visibility = $0 }.frame(width: .zero, height: .zero))
        .onDisappear { visibility.isPresented = false }
    }
}

struct V4MenuContent: View {
    @ObservedObject private var root: ProductRoot
    @ObservedObject private var service: ProductService
    @ObservedObject private var collection: ProductCollections
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var phone: ProductPhoneModel
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var utilities: PhoneUtilities
    @ObservedObject private var appUpdate: AppUpdateController
    @StateObject private var recentNotifications = MenuBarRecentNotifications()
    @FocusState private var focus: MenuBarFocus?
    @State private var clipboardBusy = false
    @State private var feedback: MenuBarFeedback?
    @State private var measured = false
    @Binding private var contentHeight: CGFloat
    private let maximumHeight: CGFloat
    private let showMainWindow: () -> Void

    init(
        root: ProductRoot, contentHeight: Binding<CGFloat>, maximumHeight: CGFloat, message: String = "",
        showMainWindow: @escaping () -> Void
    ) {
        _feedback = State(initialValue: message.isEmpty ? nil : MenuBarFeedback(message))
        self.root = root
        _contentHeight = contentHeight
        self.maximumHeight = maximumHeight
        self.showMainWindow = showMainWindow
        service = root.service
        collection = root.collections
        prefs = root.preferences
        phone = root.phone
        pairings = root.pairings
        utilities = root.phoneUtilities
        appUpdate = root.appUpdate
    }

    var body: some View {
        ScrollView {
            content.frame(minHeight: measured ? contentHeight : nil, alignment: .top).background {
                GeometryReader { geometry in
                    Color.clear.preference(key: MenuBarContentHeight.self, value: geometry.size.height)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight, maximumHeight))
        .onPreferenceChange(MenuBarContentHeight.self) { height in
            guard height > .zero else { return }
            let next = measured ? max(contentHeight, height) : height
            measured = true
            if contentHeight != next { contentHeight = next }
        }
        .background(NativeMaterial(material: .popover))
        .productAppearance(prefs.policy.appearance, accent: prefs.policy.accentColor)
        .v4Tint(prefs)
        .onAppear { recentNotifications.start(collection.$notifications.eraseToAnyPublisher()) }
        .onDisappear { recentNotifications.stop() }
        .onChange(of: service.identityEpoch) {
            feedback = nil
            clipboardBusy = false
        }
        .onChange(of: playerNotice?.id, initial: true) {
            feedback = MenuBarFeedback.updating(feedback, for: playerNotice)
        }
        .onChange(of: utilities.dndHeldByPhone) { _, held in
            if held {
                feedback = .init(DndPresentation.heldByPhone)
            } else if feedback?.text == DndPresentation.heldByPhone {
                feedback = nil
            }
        }
        .task(id: feedback) {
            guard let current = feedback else { return }
            do { try await Task.sleep(until: current.deadline, clock: .continuous) } catch { return }
            if feedback == current { feedback = nil }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            sections.fixedSize(horizontal: false, vertical: true)
            VStack(spacing: .zero) {
                Spacer(minLength: .zero)
                Divider()
                HStack(alignment: .top, spacing: .zero) {
                    MenuBarBottomRow(message: $feedback) {
                        Button(action: showMainWindow) { bottomLabel(Text(L10n.render("\(ProductName.app) 열기"))) }
                    }
                    HStack(spacing: .zero) {
                        DoppelConversationButton(root: root, origin: .menuBar).padding(
                            .horizontal, RelayMetrics.Spacing.m)
                        Button {
                            SettingsNavigator.open(location: V4SettingsEntry.dashboard.location)
                        } label: {
                            bottomLabel(Text(L10n.render("설정")))
                        }
                        Button {
                            NSApp.terminate(nil)
                        } label: {
                            bottomLabel(Text(L10n.render("종료")))
                        }
                    }.fixedSize().frame(minHeight: RelayMetrics.Size.menuLine)
                }
                .font(.callout).buttonStyle(MenuBarButtonStyle())
            }
        }
        .padding([.top, .horizontal], RelayMetrics.Size.menuInset).font(.body)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if pairings.value.devices.contains(where: { $0.cleanupPending != true && $0.id != pairings.main?.id }) {
                deviceSelector
            }
            V4DeviceCardView(root: root, placement: .menu)
            if prefs.policy.developer { PhoneDebuggingControls(service: service, inMenu: true) }
            groupLabel(L10n.render("바로 하기"))
            quickActions
            groupLabel(L10n.render("새 소식"))
            counts
            ForEach(recent) { item in
                Button {
                    root.showNotification(item.id)
                } label: {
                    MenuBarNotificationRow(
                        item: item, preview: collection.menuBarPreview(item), collection: collection,
                        identityEpoch: service.identityEpoch)
                }
                .buttonStyle(MenuBarButtonStyle(filled: true))
                .help(L10n.render("이 알림 보기"))
            }
            if let item = player {
                groupLabel(L10n.render("미디어"))
                MenuBarPlayerRow(
                    item: item, collection: collection, service: service, audio: root.audio, focus: $focus,
                    failure: feedback?.playerFailure)
            }
            Button {
                root.showQuickAccess()
            } label: {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: "phone").accessibilityHidden(true)
                    Text(L10n.render("전화 또는 문자")).font(.callout).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary).padding(.horizontal, RelayMetrics.Size.menuInset)
                .frame(minHeight: RelayMetrics.Size.menuLine)
            }
            .buttonStyle(MenuBarButtonStyle(filled: true)).disabled(root.quickAction == nil)
            .accessibilityLabel(L10n.render("전화 또는 문자"))
            if let version = appUpdate.waitingVersion {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("새 버전이 나왔어요: \(version)")).font(.callout).fixedSize(
                        horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(AppUpdateController.actionTitle) { appUpdate.update() }.buttonStyle(
                        RelayActionButtonStyle(prominent: true))
                }
                .padding(.horizontal, RelayMetrics.Size.menuInset)
            }
        }
    }

    private func bottomLabel(_ text: Text) -> some View {
        text.padding(.horizontal, RelayMetrics.Size.menuInset).padding(.vertical, RelayMetrics.Spacing.xs)
    }

    private func groupLabel(_ title: String) -> some View {
        Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, RelayMetrics.Size.menuInset).padding(.top, RelayMetrics.Spacing.m)
            .accessibilityAddTraits(.isHeader)
    }

    private var deviceSelector: some View {
        MenuBarDeviceRows {
            ForEach(pairings.value.devices.filter { $0.cleanupPending != true }) { device in
                let selected = device.id == pairings.main?.id
                Button {
                    if !selected { root.selectShellDevice(device.id) }
                } label: {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        Circle().fill(
                            selected && service.isConnected ? RelayStatusColor.success : Color.secondary.opacity(0.5)
                        )
                        .frame(width: RelayMetrics.Size.menuConnectionDot, height: RelayMetrics.Size.menuConnectionDot)
                        .accessibilityHidden(true)
                        Text(device.name).lineLimit(1)
                    }
                    .padding(.horizontal, RelayMetrics.Size.menuInset)
                    .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.menuLine)
                    .background(selected ? Color.accentColor.opacity(0.13) : Color.clear, in: MenuBarSurface.shape)
                }
                .buttonStyle(MenuBarButtonStyle(filled: true))
                .help(device.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(!pairings.isLoaded || pairings.isLoading)
            }
        }
    }

    private var canSendClipboard: Bool {
        service.allows(.clipboard) && prefs.policy.permitsClipboard(.macToPhone) && !clipboardBusy
    }

    private var clipboardBlocked: String? {
        if service.isConnected, service.status?.isPrimaryMac == false { return FeatureOffReason.primaryMac.detail }
        return ClipboardManualSendOutcome.preflight(
            directionOn: prefs.policy.permitsClipboard(.macToPhone),
            connected: service.isConnected, phoneSharingOn: service.allows(.clipboard))?.message
    }

    private var findPresentation: FindPhonePresentation {
        FindPhonePresentation(
            state: utilities.finding, nowMilliseconds: Int64(Date().timeIntervalSince1970 * 1000),
            phoneClockOffset: service.session?.phoneClockOffset)
    }

    private var quickActions: some View {
        Grid(horizontalSpacing: RelayMetrics.Spacing.m, verticalSpacing: RelayMetrics.Spacing.m) {
            GridRow {
                Button {
                    root.showPhoneScreen()
                } label: {
                    V4MenuTile(title: L10n.render("폰 화면 열기"), symbol: "iphone.gen3")
                }.disabled(!service.allows(.screen)).help(service.blockedHelp(.screen) ?? L10n.render("폰 화면을 Mac에서 봐요"))
                Button {
                    sendClipboard()
                } label: {
                    V4MenuTile(
                        title: clipboardBusy ? L10n.render("보내는 중") : L10n.render("클립보드 보내기"),
                        symbol: "doc.on.clipboard")
                }.disabled(!canSendClipboard).help(clipboardBlocked ?? L10n.render("지금 복사한 것"))
            }
            GridRow {
                Button {
                    let epoch = service.identityEpoch
                    Task {
                        guard epoch == service.identityEpoch, let outcome = await root.wakePhoneScreen(),
                            epoch == service.identityEpoch
                        else { return }
                        feedback = .init(PhoneWakePresentation.line(outcome, releasedCover: root.lastWakeReleasedCover))
                    }
                } label: {
                    V4MenuTile(title: L10n.render("폰 화면 켜기"), symbol: "sun.max")
                }.disabled(!service.allows(.screen) || root.isWakingPhone).help(
                    service.blockedHelp(.screen) ?? L10n.render("폰 화면을 켜요"))
                dndTile
            }
            GridRow { findTile.gridCellColumns(2) }
        }
        .buttonStyle(MenuBarButtonStyle(filled: true))
    }

    private var findTile: some View {
        let find = findPresentation
        return Button {
            let stop = findPresentation.stoppable
            let identity = service.identityEpoch
            Task {
                let failed = await PhoneUtilities.perform(for: identity, current: { service.identityEpoch }) {
                    if stop { await utilities.stopFinding() } else { await utilities.find(.both) }
                    return utilities.findFailed
                }
                if failed == true { feedback = .init(L10n.render("폰 찾기 요청을 처리하지 못했어요. 다시 시도해 주세요.")) }
            }
        } label: {
            V4MenuTile(
                title: L10n.render("폰 찾기"), symbol: "bell.and.waves.left.and.right", detail: find.status,
                on: find.active, accent: prefs.policy.accentColor)
        }
        .help(service.isConnected ? L10n.render("폰 찾기") : PhoneControlNeed.offline.reason)
        .disabled(!service.isConnected || utilities.findBusy)
        .task(id: find.nextExpiry) { await find.refreshAtExpiry(utilities) }
    }

    private var dndTile: some View {
        let dnd = DndPresentation(state: utilities.dnd, legacy: service.status?.dnd)
        return Button {
            if dnd.canChange {
                let identity = service.identityEpoch
                ChoicePopUpMenu.popUp(
                    PhoneUtilities.DndMode.allCases.map { value in
                        ChoicePopUpMenu.Choice(title: DndPresentation.title(value), checked: dnd.isChecked(value)) {
                            Task {
                                let failed = await PhoneUtilities.perform(
                                    for: identity, current: { service.identityEpoch }
                                ) {
                                    await utilities.setDnd(value)
                                    return utilities.dndFailed
                                }
                                if failed == true { feedback = .init(L10n.render("방해 금지 요청을 처리하지 못했어요. 다시 시도해 주세요.")) }
                            }
                        }
                    })
            } else {
                ChoicePopUpMenu.popUp([
                    ChoicePopUpMenu.Choice(title: L10n.render("폰에 권한 요청"), checked: false) {
                        Task { if let message = await DndPermissionRequest.open(service) { feedback = .init(message) } }
                    }
                ])
            }
        } label: {
            V4MenuTile(
                title: L10n.render("방해 금지"), symbol: "moon", detail: dnd.isOn ? dnd.subtitle : nil, on: dnd.isOn,
                accent: prefs.policy.accentColor)
        }
        .help(service.isConnected ? dnd.subtitle : PhoneControlNeed.offline.reason)
        .disabled(!service.isConnected || utilities.dndBusy)
    }

    private var counts: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            count(
                .notifications, value: "\(collection.unseenNotificationCount)", section: .notifications,
                evidence: .list(
                    hasRows: !collection.notifications.isEmpty, loaded: collection.notificationInventoryComplete))
            let messages = MessageUnseenBadge(
                count: phone.macUnseenThreadCount, complete: phone.macUnseenThreadCountComplete)
            count(.messages, value: messages.text ?? "0", section: .messages, evidence: .messages(messages))
            count(
                .calls, value: "\(phone.missedCallCount)", section: .calls,
                evidence: .calls(
                    hasRows: !phone.calls.isEmpty, load: phone.callsLoadState,
                    historyGranted: service.isConnected ? service.status?.callsReady : nil),
                attention: phone.missedCallCount > 0)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func count(
        _ feature: ProductFeature, value: String, section: ShellSection, evidence: MenuBarCount.Evidence,
        attention: Bool = false
    ) -> some View {
        let item = MenuBarCount(
            feature, macPermits: prefs.policy.permits(feature), reason: service.featureOffReason(feature),
            evidence: evidence)
        return Button {
            root.showMainSection(section)
        } label: {
            let name = Text(item.title).font(.callout)
            Group {
                if let state = item.state {
                    let status = RelayStateLabel(state: state, title: item.stateTitle)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: RelayMetrics.Spacing.xs) {
                            name
                            status
                        }.fixedSize()
                        VStack(spacing: RelayMetrics.Spacing.xxs) {
                            name
                            status.lineLimit(1).minimumScaleFactor(0.9)
                        }.offset(y: -1)
                    }
                } else {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        name
                        Text(verbatim: value).font(.callout.weight(.bold)).foregroundStyle(
                            attention ? RelayStatusColor.danger : Color.primary)
                    }.lineLimit(1)
                }
            }
            .padding(RelayMetrics.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.menuLine, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MenuBarButtonStyle(filled: true))
        .help(item.help)
    }

    private var player: ProductMedia? {
        MenuBarPlayerPresentation.visibleItem(collection.nowPlayingMedia, allowed: service.allows(.notifications))
    }

    private var playerNotice: ProductMediaController.CommandNotice? {
        player.flatMap { collection.mediaCommandFailure(for: $0.id) }
    }

    private var recent: [AndroidNotificationSnapshot] {
        service.allows(.notifications) ? recentNotifications.items : []
    }

    private func sendClipboard() {
        guard canSendClipboard else { return }
        clipboardBusy = true
        let identity = service.identityEpoch
        Task {
            guard
                let outcome = await PhoneUtilities.perform(
                    for: identity,
                    current: { service.identityEpoch }, root.sendCurrentClipboard)
            else { return }
            clipboardBusy = false
            feedback = .init(outcome.message)
        }
    }
}

struct MenuBarBottomRow<Content: View>: View {
    @Binding var message: MenuBarFeedback?
    @ViewBuilder var content: Content

    var body: some View {
        Group {
            if let text = message?.text, !text.isEmpty {
                Button {
                    message = nil
                } label: {
                    Text(text).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        .padding(.leading, RelayMetrics.Size.menuInset)
                        .padding(.vertical, RelayMetrics.Spacing.xxs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(L10n.render("닫기"))
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.menuLine, alignment: .leading)
    }
}

struct V4MenuTile: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    var on = false
    var accent: ProductAccentColor = .system

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: symbol).font(.callout.weight(.medium)).foregroundStyle(Color.primary)
                .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RelayMetrics.Size.menuInset).padding(.vertical, RelayMetrics.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(on ? RelayStatusColor.actionFill : Color.clear, in: MenuBarSurface.shape)
        .overlay(MenuBarSurface.shape.strokeBorder(on ? V4MacColors.fill(accent) : Color.clear, lineWidth: 1.5))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
