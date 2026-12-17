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
    @State private var renaming = false
    @State private var nameDraft = ""
    @Environment(\.settingsV4) private var inSettings
    enum Placement { case standard, sidebar, menu, dashboard }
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

    private func state(at now: Date) -> V4DeviceCard.State {
        V4DeviceCard.state(
            paired: pairings.hasSavedDevice, phase: service.phase, connected: service.isConnected,
            pauseDeadline: root.pauseDeadline, now: now, phoneStop: hold.held ? .held : nil)
    }

    private var route: String? {
        guard service.isConnected else { return nil }
        return MirrorLinkPath.current(service).routeTitle
    }

    private func detail(_ state: V4DeviceCard.State) -> String {
        let text = V4DeviceCard.detail(state, route: route, reachability: service.reachabilityMessage)
        guard service.isConnected, let battery = service.status?.batteryPercent else { return text }
        return text + ", " + L10n.render("배터리 \(battery)%")
    }

    var body: some View {
        let now = Date()
        let schedule = V4DeviceCard.refreshSchedule(
            state(at: now), phase: service.phase, pauseDeadline: root.pauseDeadline, now: now)
        if !schedule.isEmpty {
            TimelineView(.explicit([now] + schedule)) { context in card(state(at: context.date)) }
        } else {
            card(state(at: now))
        }
    }

    @ViewBuilder private func card(_ state: V4DeviceCard.State) -> some View {
        switch placement {
        case .standard, .sidebar: fullCard(state)
        case .menu: compactCard(state)
        case .dashboard:
            HStack(spacing: 14) {
                Image(systemName: "iphone").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline).lineLimit(1).help(name)
                    Text(
                        service.isConnected
                            ? detail(state)
                            : (V4DeviceCard.offersHelper(state)
                                ? L10n.render("연결이 끊겨 마지막으로 받은 항목을 표시합니다.") : detail(state))
                    )
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if state == .connected {
                    button(.openScreen, primary: false)
                } else if let action = V4DeviceCard.buttons(state, remoteResume: hold.offered).first {
                    button(action == .retry ? .reconnect : action, primary: true)
                }
            }.padding(.horizontal, 20).padding(.vertical, 14)
                .background(V4SettingsLook.cardFill, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func compactCard(_ state: V4DeviceCard.State) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(name).font(.headline).lineLimit(1).truncationMode(.tail).help(name)
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        Circle().fill(dotColor(state)).frame(
                            width: RelayMetrics.Size.shellStatusDot, height: RelayMetrics.Size.shellStatusDot
                        )
                        .accessibilityHidden(true)
                        Text(detail(state)).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .layoutPriority(0)
                Spacer(minLength: RelayMetrics.Spacing.xs)
                if V4DeviceCard.offersHelper(state) {
                    HelperWhyButton(
                        root: root,
                        problem: V4DeviceCard.detail(state, route: route, reachability: service.reachabilityMessage)
                    )
                    .buttonStyle(.borderless).controlSize(.small).fixedSize()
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
            if let hint = V4DeviceCard.hint(state, remoteResume: hold.offered) {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let adbNeed { PhoneControlNeedRow(need: adbNeed, perform: performADBFix) }
        }
        .padding(RelayMetrics.Spacing.m)
        .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(.background.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .contain)
    }

    private func fullCard(_ state: V4DeviceCard.State) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if renaming, let device = pairings.main {
                    TextField(L10n.render("이름"), text: $nameDraft).textFieldStyle(.roundedBorder)
                        .onSubmit { commitRename(device.id) }
                    Button(L10n.render("취소")) { renaming = false }
                    Button(L10n.render("저장")) { commitRename(device.id) }.keyboardShortcut(.defaultAction)
                } else {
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
                    .buttonStyle(.plain).focusEffectDisabled()
                    .onHover { hoveringScreen = $0 }
                    .help(name + ", " + L10n.render("폰 화면 열기"))
                    .accessibilityLabel(name + ", " + L10n.render("폰 화면 열기"))
                    moreMenu(state)
                }
            }
            HStack(spacing: RelayMetrics.Spacing.m) {
                Circle().fill(dotColor(state)).frame(
                    width: RelayMetrics.Size.shellStatusDot, height: RelayMetrics.Size.shellStatusDot
                )
                .frame(width: 20).accessibilityHidden(true)
                if state == .connected && service.isConnected {
                    Text(L10n.render("\(MirrorLinkPath.current(service).label) 연결"))
                        .font(.callout.weight(.medium)).lineLimit(1).help(detail(state))
                    Spacer(minLength: RelayMetrics.Spacing.xs)
                    if let charge = service.status?.batteryPercent {
                        Label("\(charge)%", systemImage: "battery.\(25 * ((charge + 12) / 25))percent").font(
                            .callout.monospacedDigit()
                        ).fixedSize()
                            .accessibilityLabel(L10n.render("배터리 \(charge)%"))
                    }
                } else {
                    let detail = detail(state)
                    let short = placement == .sidebar && V4DeviceCard.offersHelper(state)
                    Text(short ? V4DeviceCard.detail(state) : detail)
                        .font(.callout).foregroundStyle(RelayStatusColor.supporting).lineLimit(short ? 1 : 3)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .help(detail)
                    if placement != .sidebar || navigation.selection != .home {
                        ForEach(
                            Array(
                                V4DeviceCard.rightAligned(V4DeviceCard.buttons(state, remoteResume: hold.offered))
                                    .enumerated()), id: \.offset
                        ) { _, action in
                            button(action, primary: action != .disconnect).fixedSize()
                        }
                    }
                }
            }
            if let hint = V4DeviceCard.hint(state, remoteResume: hold.offered) {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let adbNeed { PhoneControlNeedRow(need: adbNeed, perform: performADBFix) }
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

    @ViewBuilder private func button(_ action: V4DeviceCard.Action, primary: Bool) -> some View {
        let title = V4DeviceCard.label(action)
        if primary {
            Button(title) { perform(action) }.buttonStyle(.borderedProminent).controlSize(compact ? .small : .regular)
                .disabled(disabled(action))
        } else {
            Button(title) { perform(action) }.buttonStyle(.bordered).controlSize(compact ? .small : .regular)
                .disabled(disabled(action))
        }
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

    private func moreMenu(_ state: V4DeviceCard.State) -> some View {
        Menu {
            if !inSettings { Button(L10n.render("기기 설정")) { SettingsNavigator.open(.connection) } }
            if !compact, let device = pairings.main, device.cleanupPending != true {
                Button(L10n.render("기기 이름 바꾸기")) {
                    nameDraft = device.name
                    renaming = true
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
                Button(L10n.render("기기 추가")) { ShellNavigation.shared.connectPhone() }
            }
        } label: {
            Image(systemName: compact ? "ellipsis.circle" : "chevron.down")
                .foregroundStyle(RelayStatusColor.supporting).frame(width: 20, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L10n.render("기기 메뉴"))
        .accessibilityLabel(L10n.render("기기 메뉴"))
    }

    private func commitRename(_ id: String) {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { root.renamePairedDevice(id, name: trimmed) }
        renaming = false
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
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                ForEach(others) { device in
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Circle().stroke(Color.secondary, lineWidth: 1.5)
                            .frame(width: RelayMetrics.Size.shellStatusDot, height: RelayMetrics.Size.shellStatusDot)
                            .accessibilityHidden(true)
                        Text(device.name).lineLimit(1)
                        Spacer(minLength: 0)
                        Button(L10n.render("이 폰으로 바꾸기")) { root.selectShellDevice(device.id) }
                            .buttonStyle(.link).font(.callout)
                            .disabled(!pairings.isLoaded || pairings.isLoading)
                    }
                    .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
