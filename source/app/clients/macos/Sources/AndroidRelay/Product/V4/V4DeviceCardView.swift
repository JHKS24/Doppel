import AndroidRelayCore
import SwiftUI

struct V4DeviceCardView: View {
    let root: ProductRoot
    @ObservedObject private var service: ProductService
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var hold: PhoneHoldLift
    @ObservedObject private var connection: ConnectionController
    @ObservedObject private var navigation = ShellNavigation.shared
    @State private var hoveringScreen = false
    @State private var renaming: String?
    @FocusState private var editingName: Bool
    @State private var nameDraft = ""
    @Environment(\.settingsV4) private var inSettings
    @Environment(\.deviceCardAccessory) private var accessory
    enum Placement: Equatable { case standard, sidebar, menu, dashboard(hasItems: Bool) }
    private let placement: Placement
    private var compact: Bool { placement == .menu }

    init(root: ProductRoot, placement: Placement = .standard) {
        self.root = root
        service = root.service
        pairings = root.pairings
        hold = root.phoneHoldLift
        self.placement = placement
        connection = root.connection
    }

    private var adbNeed: PhoneControlNeed? {
        if connection.adbServerFailure == .verificationTimeout { return .verificationTimeout }
        if case .serverConflict(_, true)? = connection.adbServerFailure {
            return PhoneControlNeed(
                reason: L10n.render("앱과 ADB의 서명을 확인할 수 없어요"),
                detail: L10n.render("앱과 같은 개발자가 서명한 ADB를 사용해 주세요."), fix: .recheckADB)
        }
        let conflict: Bool
        if case .serverConflict? = connection.adbServerFailure { conflict = true } else { conflict = false }
        return PhoneControlNeed.connection(
            serverConflict: conflict, ipv6Only: connection.unsupportedADBNetwork,
            adbRoute: connection.adbSnapshot != nil)
    }

    private func performADBFix(_ fix: PhoneControlNeed.Fix) {
        if fix == .recheckADB { Task { await connection.refresh() } }
    }

    private var name: String { pairings.main?.name ?? service.deviceName }
    private var reportedName: String? {
        guard let reported = service.status?.name.trimmingCharacters(in: .whitespacesAndNewlines), !reported.isEmpty,
            reported != pairings.main?.name
        else { return nil }
        return reported
    }

    private var route: MirrorLinkPath? { service.isConnected ? .current(service) : nil }

    private func detail(_ state: V4DeviceCard.State) -> String {
        let text = V4DeviceCard.detail(state, route: route)
        guard service.isConnected, let status = service.status, let battery = status.batteryPercent else { return text }
        return text + ", "
            + ShellConnectionPresentation.batteryText(
                battery, charging: status.isCharging,
                completion: status.chargeCompletionEpochMilliseconds)
    }

    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    private var styledBody: some View { V4ConnectionReading(root: root) { card($0) } }

    @ViewBuilder private func card(_ state: V4DeviceCard.State) -> some View {
        switch placement {
        case .standard, .sidebar: fullCard(state)
        case .menu: compactCard(state)
        case .dashboard(let hasItems):
            HStack(spacing: RelayMetrics.Spacing.l) {
                Image(systemName: "iphone").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(name).font(.headline).lineLimit(1).help(name)
                    Text(
                        V4DeviceCard.homeLine(
                            state, detail: detail(state), hasItems: hasItems, remoteResume: hold.offered)
                    )
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if state == .connected {
                    button(.openScreen, primary: false)
                } else if let action = V4DeviceCard.buttons(state, remoteResume: hold.offered).first {
                    button(action, primary: true)
                }
            }.padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.xl)
                .relayCard()
        }
    }

    private func compactCard(_ state: V4DeviceCard.State) -> some View {
        let hint = V4DeviceCard.hint(state, remoteResume: hold.offered)
        let status = HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
            Circle().fill(dotColor(state)).frame(
                width: RelayMetrics.Size.shellStatusDot, height: RelayMetrics.Size.shellStatusDot
            )
            .relayOnFirstLine(.callout).accessibilityHidden(true)
            Text(detail(state)).font(.callout).foregroundStyle(.secondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(name).font(.headline).lineLimit(1).truncationMode(.tail).help(name)
                    if hint == nil { status }
                }
                .layoutPriority(0)
                Spacer(minLength: RelayMetrics.Spacing.xs)
                if V4DeviceCard.offersHelper(state) {
                    HelperWhyButton(root: root, problem: V4DeviceCard.full(state, route: route))
                        .buttonStyle(RelayActionButtonStyle()).fixedSize()
                }
                ForEach(
                    Array(
                        V4DeviceCard.rightAligned(V4DeviceCard.buttons(state, remoteResume: hold.offered)).enumerated()),
                    id: \.offset
                ) { _, action in
                    button(action, primary: action != .disconnect).fixedSize()
                }
                moreMenu(state)
            }
            if let hint {
                status
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let adbNeed { PhoneControlNeedRow(need: adbNeed, perform: performADBFix) }
        }
        .padding(RelayMetrics.Size.menuInset)
        .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.card).fill(.background.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.card).strokeBorder(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .contain)
    }

    private func fullCard(_ state: V4DeviceCard.State) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if let device = pairings.main, renaming == device.id {
                    TextField(L10n.render("이름"), text: $nameDraft).textFieldStyle(.roundedBorder)
                        .focused($editingName).onAppear { editingName = true }
                        .onSubmit { commitRename(device.id) }
                        .onChange(of: nameDraft) { _, name in
                            if name.count > PairedDevice.nameLimit {
                                nameDraft = String(name.prefix(PairedDevice.nameLimit))
                            }
                        }
                    Button(L10n.render("취소")) { renaming = nil }.relayCancelAction()
                    Button(L10n.render("저장")) { commitRename(device.id) }.relayDefaultAction()
                        .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    let opensSettings =
                        ShellScreenAction.resolve(
                            requested: false, connected: service.isConnected,
                            paired: pairings.hasSavedDevice, allowed: service.allows(.screen)) == .settings
                    let offer = ShellScreenPresentation(
                        requested: root.mirror.wantsScreen || root.mirror.state.isActive,
                        connectAction: service.isConnected
                            ? nil : PhoneConnectAction.current(service, paired: pairings.main != nil))
                    let screen =
                        name + ", "
                        + (opensSettings
                            ? L10n.render("설정 열기") : offer.isEnabled ? offer.primaryTitle : offer.primaryHelp)
                    Button {
                        root.showPhoneScreen()
                    } label: {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            Image(systemName: "iphone.gen3").foregroundStyle(RelayStatusColor.supporting).frame(
                                width: 20)
                            Text(name).font(.title3.weight(.semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(
                                hoveringScreen ? Color.primary : RelayStatusColor.metadata)
                        }
                        .frame(minHeight: RelayMetrics.Size.iconLarge).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!offer.isEnabled)
                    .onHover { hoveringScreen = $0 }
                    .help(screen)
                    .accessibilityLabel(screen)
                    moreMenu(state)
                }
                accessory
            }
            let dot = Circle().fill(dotColor(state)).frame(
                width: RelayMetrics.Size.shellStatusDot, height: RelayMetrics.Size.shellStatusDot
            )
            .frame(width: RelayMetrics.Size.iconMedium).accessibilityHidden(true)
            if state == .connected && service.isConnected {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    dot
                    Text(MirrorLinkPath.current(service).connectedSentence)
                        .font(.callout.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(
                            detail(state))
                    Spacer(minLength: RelayMetrics.Spacing.xs)
                    if let charge = service.status?.batteryPercent {
                        Label("\(charge)%", systemImage: "battery.\(25 * ((charge + 12) / 25))percent").font(
                            .callout.monospacedDigit()
                        ).fixedSize()
                            .accessibilityLabel(L10n.render("배터리 \(charge)%"))
                    }
                }
            } else {
                let status = HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                    dot.relayOnFirstLine(.callout)
                    Text(detail(state))
                        .font(.callout).foregroundStyle(RelayStatusColor.supporting).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true).help(
                            V4DeviceCard.full(state, remoteResume: hold.offered))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        status.fixedSize()
                        Spacer(minLength: 0)
                        connectionButtons(state)
                    }
                    VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.xs) {
                        status.frame(maxWidth: .infinity, alignment: .leading)
                        connectionButtons(state)
                    }
                }
            }
            if let hint = V4DeviceCard.hint(state, remoteResume: hold.offered),
                placement != .sidebar || !V4DeviceCard.offersHelper(state)
            {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, RelayMetrics.Size.iconMedium + RelayMetrics.Spacing.m)
            }
            if let adbNeed {
                PhoneControlNeedRow(
                    need: adbNeed, perform: performADBFix, actionBelow: placement == .sidebar && adbNeed.fix != nil)
            }
        }
        .padding(inSettings ? 0 : RelayMetrics.Spacing.l)
        .background(
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(
                Color.primary.opacity(inSettings ? 0 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(
                inSettings ? Color.clear : Color(nsColor: .separatorColor))
        )
        .accessibilityElement(children: .contain)
    }

    private func dotColor(_ state: V4DeviceCard.State) -> Color {
        switch V4DeviceCard.tone(state) {
        case .on: RelayStatusColor.success
        case .stopped: RelayStatusColor.warning
        case .off: .secondary
        case .trying: .accentColor
        }
    }

    @ViewBuilder private func connectionButtons(_ state: V4DeviceCard.State) -> some View {
        if placement != .sidebar || navigation.selection != .home {
            ForEach(
                Array(V4DeviceCard.rightAligned(V4DeviceCard.buttons(state, remoteResume: hold.offered)).enumerated()),
                id: \.offset
            ) { _, action in
                button(action, primary: action != .disconnect).fixedSize()
            }
        }
    }

    @ViewBuilder private func button(_ action: V4DeviceCard.Action, primary: Bool) -> some View {
        let title = V4DeviceCard.label(action, paired: pairings.hasSavedDevice)
        let control = Button(role: action == .disconnect ? .destructive : nil) {
            perform(action)
        } label: {
            if action == .disconnect { Text(title).foregroundStyle(RelayStatusColor.danger) } else { Text(title) }
        }.disabled(disabled(action))
        control.buttonStyle(
            RelayActionButtonStyle(prominent: primary && action != .retry && (compact || placement == .standard))
        )
        .help(V4DeviceCard.help(action))
    }

    private func disabled(_ action: V4DeviceCard.Action) -> Bool {
        switch action {
        case .openScreen: !service.allows(.screen)
        default: false
        }
    }

    private func perform(_ action: V4DeviceCard.Action) {
        if action == .openScreen {
            root.showPhoneScreen()
            return
        }
        if action == .connect, !pairings.hasSavedDevice {
            ShellNavigation.shared.connectPhone()
            return
        }
        if let shared = V4DeviceCard.shared(action) { ConnectionControlsRunner.perform(shared, service: service) }
    }

    @ViewBuilder private func moreMenu(_ state: V4DeviceCard.State) -> some View {
        if !inSettings || (pairings.main != nil && pairings.main?.cleanupPending != true) { menu(state) }
    }

    private func menu(_ state: V4DeviceCard.State) -> some View {
        Menu {
            if !inSettings { Button(L10n.render("기기 설정")) { SettingsNavigator.open(.connection) } }
            if !compact, let device = pairings.main, device.cleanupPending != true {
                Button(L10n.render("기기 이름 바꾸기")) {
                    nameDraft = device.name
                    renaming = device.id
                }
            }
            if V4DeviceCard.offersPause(state) {
                Button(V4DeviceCard.label(.pause)) { perform(.pause) }
            }
            if V4DeviceCard.offersDisconnectInMenu(state) || (!compact && state == .connected) {
                Button(V4DeviceCard.label(.disconnect)) { perform(.disconnect) }
            }
            if let reported = reportedName, let device = pairings.main {
                Button(L10n.render("원래 이름으로: \(reported)")) { root.renamePairedDevice(device.id, name: reported) }
            }
            if !inSettings {
                Divider()
                Button(L10n.render("기기 추가"), systemImage: "plus") { ShellNavigation.shared.connectPhone() }
            }
        } label: {
            if compact || inSettings {
                Image(systemName: "ellipsis")
            } else {
                Image(systemName: "chevron.down").font(.caption)
                    .foregroundStyle(RelayStatusColor.supporting).frame(
                        width: RelayMetrics.Size.iconMedium, height: RelayMetrics.Size.iconLarge
                    ).contentShape(Rectangle())
            }
        }
        .moreMenuLook(compact: compact, settings: inSettings)
        .help(L10n.render("기기 메뉴"))
        .accessibilityLabel(L10n.render("기기 메뉴"))
    }

    private func commitRename(_ id: String) {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        root.renamePairedDevice(id, name: trimmed)
        renaming = nil
    }
}

struct V4OtherDevicesView: View {
    let root: ProductRoot
    @ObservedObject private var pairings: PairedDeviceStore

    init(root: ProductRoot) {
        self.root = root
        pairings = root.pairings
    }

    var body: some View {
        let others = pairings.value.devices.filter { $0.id != pairings.main?.id && $0.cleanupPending != true }
        if !others.isEmpty {
            V4DeviceChoices(devices: others, name: \.name, disabled: !pairings.isLoaded || pairings.isLoading) {
                root.selectShellDevice($0.id)
            }
        }
    }
}

struct V4DeviceChoices<Device: Identifiable>: View {
    let devices: [Device]
    let name: KeyPath<Device, String>
    let disabled: Bool
    let select: (Device) -> Void

    var body: some View {
        let spacing = RelayMetrics.Spacing.xs
        let row = RelayMetrics.Size.compactRow + 2 * spacing
        if devices.count < 4 {
            rows
        } else {
            let maximum = 4 * row + 3 * spacing
            ScrollView { rows }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: 2 * row + spacing, idealHeight: maximum, maxHeight: maximum)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            ForEach(devices) { device in
                let title = device[keyPath: name]
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Circle().stroke(Color.secondary, lineWidth: 1.5)
                        .frame(width: RelayMetrics.Size.shellStatusDot, height: RelayMetrics.Size.shellStatusDot)
                        .accessibilityHidden(true)
                    Text(title).lineLimit(2).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading).help(title)
                    Button(L10n.render("이 폰으로 바꾸기")) { select(device) }
                        .buttonStyle(RelayActionButtonStyle()).fixedSize()
                        .disabled(disabled)
                }
                .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

extension View {
    @ViewBuilder fileprivate func moreMenuLook(compact: Bool, settings: Bool) -> some View {
        if compact {
            menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayToolbarIconStyle()).fixedSize()
        } else if settings {
            menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle(iconOnly: true)).fixedSize()
        } else {
            menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Color(nsColor: .secondaryLabelColor)).fixedSize()
        }
    }
}

struct V4ConnectionReading<Content: View>: View {
    let root: ProductRoot
    @ObservedObject private var service: ProductService
    @ObservedObject private var hold: PhoneHoldLift
    @ViewBuilder let content: (V4DeviceCard.State) -> Content

    init(root: ProductRoot, @ViewBuilder content: @escaping (V4DeviceCard.State) -> Content) {
        self.root = root
        service = root.service
        hold = root.phoneHoldLift
        self.content = content
    }

    var body: some View {
        let now = Date()
        let schedule = V4DeviceCard.refreshSchedule(
            root.connectionState(at: now), phase: service.phase, pauseDeadline: root.pauseDeadline, now: now)
        if !schedule.isEmpty {
            TimelineView(.explicit([now] + schedule)) { context in content(root.connectionState(at: context.date)) }
        } else {
            content(root.connectionState(at: now))
        }
    }
}

struct V4ConnectionText: View {
    let root: ProductRoot
    var body: some View {
        V4ConnectionReading(root: root) { state in
            Text(V4DeviceCard.detail(state, route: root.service.isConnected ? .current(root.service) : nil))
                .help(V4DeviceCard.full(state))
        }
    }
}
