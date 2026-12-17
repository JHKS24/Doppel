import AndroidRelayCore
import AppKit
import SwiftUI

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
    @StateObject private var recentNotifications = MenuBarRecentNotifications()
    @FocusState private var focus: MenuBarFocus?
    @State private var clipboardBusy = false
    @State private var feedback = ""
    @Binding private var contentHeight: CGFloat
    private let maximumHeight: CGFloat
    private let showMainWindow: () -> Void

    init(
        root: ProductRoot, contentHeight: Binding<CGFloat>, maximumHeight: CGFloat, showMainWindow: @escaping () -> Void
    ) {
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
    }

    var body: some View {
        ScrollView {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(key: MenuBarContentHeight.self, value: geometry.size.height)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight, maximumHeight))
        .onPreferenceChange(MenuBarContentHeight.self) { height in
            if height > .zero, contentHeight != height { contentHeight = height }
        }
        .background(NativeMaterial(material: .popover))
        .productAppearance(prefs.policy.appearance, accent: prefs.policy.accentColor)
        .v4Tint(prefs)
        .onAppear { recentNotifications.start(collection.$notifications.eraseToAnyPublisher()) }
        .onDisappear { recentNotifications.stop() }
        .task(id: feedback) {
            guard !feedback.isEmpty else { return }
            do { try await Task.sleep(for: MenuBarPolicy.feedbackDuration) } catch { return }
            feedback = ""
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if pairings.value.devices.count >= 2 { deviceSelector }
            V4DeviceCardView(root: root, placement: .menu)
            PhoneDebuggingControls(service: service)
            groupLabel(L10n.render("바로 하기"))
            quickActions
            groupLabel(L10n.render("새 소식"))
            counts
            ForEach(recent) { item in
                Button {
                    root.showMainSection(.notifications)
                } label: {
                    MenuBarNotificationRow(
                        item: item, collection: collection, showBodies: false, identityEpoch: service.identityEpoch)
                }
                .buttonStyle(MenuBarButtonStyle())
                .help(L10n.render("알림 모두 보기"))
            }
            if let item = MenuBarPlayerPresentation.visibleItem(
                collection.nowPlayingMedia, allowed: service.allows(.notifications))
            {
                groupLabel(L10n.render("재생 중"))
                MenuBarPlayerRow(item: item, collection: collection, service: service, audio: root.audio, focus: $focus)
            }
            Button {
                root.showQuickAccess()
            } label: {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: "phone").accessibilityHidden(true)
                    Text(L10n.render("이름이나 번호로 전화 또는 문자")).font(.callout).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary).padding(.horizontal, RelayMetrics.Spacing.m).frame(
                    minHeight: RelayMetrics.Size.control)
            }
            .buttonStyle(MenuBarButtonStyle(filled: true)).disabled(root.quickAction == nil)
            .accessibilityLabel(L10n.render("전화와 문자 빠른 걸기"))
            if !feedback.isEmpty {
                Text(feedback).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Button(action: showMainWindow) {
                    Text(L10n.render("\(ProductName.app) 열기")).padding(RelayMetrics.Spacing.m)
                }
                Spacer(minLength: 0)
                DoppelConversationButton(root: root, origin: .menuBar).padding(RelayMetrics.Spacing.m)
                Button {
                    SettingsNavigator.open(location: V4SettingsEntry.dashboard.location)
                } label: {
                    Text(L10n.render("설정")).padding(RelayMetrics.Spacing.m)
                }
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text(L10n.render("종료")).padding(RelayMetrics.Spacing.m)
                }
            }
            .font(.callout).buttonStyle(MenuBarButtonStyle())
        }
        .padding(RelayMetrics.Spacing.l).font(.body)
    }

    private func groupLabel(_ title: String) -> some View {
        Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(
            .horizontal, RelayMetrics.Spacing.xs
        )
        .accessibilityAddTraits(.isHeader)
    }

    private var deviceSelector: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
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
                    .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.compactRow)
                }
                .buttonStyle(MenuBarButtonStyle(filled: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(!pairings.isLoaded || pairings.isLoading)
            }
        }
    }

    private var canSendClipboard: Bool {
        service.allows(.clipboard) && prefs.policy.permitsClipboard(.macToPhone) && !clipboardBusy
    }

    private var quickActions: some View {
        Grid(horizontalSpacing: RelayMetrics.Spacing.m, verticalSpacing: RelayMetrics.Spacing.m) {
            GridRow {
                Button {
                    root.showPhoneScreen()
                } label: {
                    V4MenuTile(title: L10n.render("폰 화면"), symbol: "iphone.gen3")
                }.disabled(!service.allows(.screen)).help(L10n.render("폰 화면을 Mac에서 봐요"))
                Button {
                    sendClipboard()
                } label: {
                    V4MenuTile(
                        title: clipboardBusy ? L10n.render("보내는 중") : L10n.render("클립보드 보내기"),
                        symbol: "doc.on.clipboard")
                }.disabled(!canSendClipboard).help(L10n.render("지금 복사한 것"))
            }
            GridRow {
                Button {
                    Task { await root.wakePhoneScreen() }
                } label: {
                    V4MenuTile(title: L10n.render("폰 화면 켜기"), symbol: "sun.max")
                }.disabled(!service.allows(.screen) || root.isWakingPhone).help(L10n.render("폰 화면을 켜요"))
                dndTile
            }
        }
        .buttonStyle(MenuBarButtonStyle(filled: true))
    }

    private var dndTile: some View {
        let dnd = DndPresentation(state: utilities.dnd, legacy: service.status?.dnd)
        return Button {
            if case .granted(let mode, _) = dnd {
                ChoicePopUpMenu.popUp(
                    PhoneUtilities.DndMode.allCases.map { value in
                        ChoicePopUpMenu.Choice(title: DndPresentation.title(value), checked: mode == value.rawValue) {
                            Task {
                                await utilities.setDnd(value)
                                if utilities.dndFailed { feedback = L10n.render("방해 금지 요청을 처리하지 못했어요. 다시 시도해 주세요.") }
                            }
                        }
                    })
            } else {
                ChoicePopUpMenu.popUp([
                    ChoicePopUpMenu.Choice(title: L10n.render("폰에서 방해 금지 권한 열기"), checked: false) {
                        Task { if let message = await DndPermissionRequest.open(service) { feedback = message } }
                    }
                ])
            }
        } label: {
            V4MenuTile(title: L10n.render("방해 금지"), symbol: "moon")
        }
        .help(dnd.subtitle)
        .disabled(!service.isConnected || utilities.dndBusy)
    }

    private var counts: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            count(L10n.render("알림"), value: "\(collection.unseenNotificationCount)", section: .notifications)
            count(
                L10n.render("문자"),
                value: MessageUnseenBadge(
                    count: phone.macUnseenThreadCount,
                    complete: phone.macUnseenThreadCountComplete
                ).text ?? "0", section: .messages)
            count(
                L10n.render("부재중"), value: "\(phone.missedCallCount)", section: .calls,
                attention: phone.missedCallCount > 0)
        }
    }

    private func count(_ title: String, value: String, section: ShellSection, attention: Bool = false) -> some View {
        Button {
            root.showMainSection(section)
        } label: {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Text(title).font(.callout)
                Text(verbatim: value).font(.callout.weight(.bold)).foregroundStyle(
                    attention ? RelayStatusColor.danger : Color.primary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.compactRow)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MenuBarButtonStyle(filled: true))
    }

    private var recent: [AndroidNotificationSnapshot] {
        service.allows(.notifications) ? Array(recentNotifications.items.prefix(2)) : []
    }

    private func sendClipboard() {
        guard canSendClipboard else { return }
        clipboardBusy = true
        let identity = service.identityEpoch
        Task {
            defer { clipboardBusy = false }
            let outcome = await root.sendCurrentClipboard()
            guard service.identityEpoch == identity else { return }
            feedback = outcome.message
        }
    }
}

struct V4MenuTile: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: symbol).font(.callout.weight(.medium)).foregroundStyle(Color.primary)
                .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                .background(V4SettingsLook.iconTile, in: Circle())
                .accessibilityHidden(true)
            Text(title).font(.callout.weight(.semibold)).lineLimit(2).minimumScaleFactor(1)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
