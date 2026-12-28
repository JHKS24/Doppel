import AndroidRelayCore
import Combine
import SwiftUI

struct V4EnableAllControl: View {
    @ObservedObject var flow: EnableAllFlow
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var owner: EnableAllResultOwner
    var alignment: HorizontalAlignment = .trailing
    var showsStatusFailure = true

    init(root: ProductRoot, alignment: HorizontalAlignment = .trailing, showsStatusFailure: Bool = true) {
        flow = root.enableAll
        pairings = root.pairings
        owner = EnableAllResultOwner.for(root)
        self.alignment = alignment
        self.showsStatusFailure = showsStatusFailure
    }

    var body: some View {
        let shown = V4EnableAllShown.make(
            phase: flow.phase, owner: owner.owner, current: EnableAllFlow.selection(pairings.main))
        VStack(alignment: alignment, spacing: RelayMetrics.Spacing.xs) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if shown.canContinue {
                    Button(V4EnableAllWords.continueTitle(shown)) { Task { await flow.run(continuing: true) } }
                }
                Button(shown.running ? L10n.render("진행 중") : L10n.render("모두 켜고 권한 요청")) { Task { await flow.run() } }
                    .buttonStyle(RelayActionButtonStyle(prominent: true))
                    .disabled(flow.running)
                    .help(L10n.render("이 폰의 기능을 모두 켜고, 빠진 권한을 차례로 요청해요"))
            }
            if let progress = EnableAllFlow.progress(shown.phase) {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            } else if showsStatusFailure, let failure = shown.statusUnavailable {
                Text(V4EnableAllWords.unavailable(failure)).font(.callout).foregroundStyle(RelayStatusColor.warning)
                    .lineLimit(3)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            } else if case .done(let result) = shown.phase {
                Text(V4EnableAllWords.line(result)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

@MainActor final class EnableAllResultOwner: ObservableObject {
    @Published private(set) var owner: EnableAllFlow.Selection?
    private var subscription: AnyCancellable?
    private struct Held {
        weak var flow: EnableAllFlow?
        let owner: EnableAllResultOwner
    }
    private static var owners: [ObjectIdentifier: Held] = [:]
    static func holds(_ flow: ObjectIdentifier) -> Bool { owners[flow] != nil }

    init(flow: EnableAllFlow, current: @escaping @MainActor () -> EnableAllFlow.Selection?) {
        subscription = flow.$phase.sink { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .idle: owner = nil
            case .enabling: if owner == nil || owner != current() { owner = current() }
            default: if owner == nil { owner = current() }
            }
        }
    }

    static func `for`(_ root: ProductRoot) -> EnableAllResultOwner {
        held(for: root.enableAll) { [weak root] in EnableAllFlow.selection(root?.pairings.main) }
    }

    static func held(for flow: EnableAllFlow, current: @escaping @MainActor () -> EnableAllFlow.Selection?)
        -> EnableAllResultOwner
    {
        owners = owners.filter { $0.value.flow != nil }
        if let held = owners[ObjectIdentifier(flow)], held.flow === flow { return held.owner }
        let made = EnableAllResultOwner(flow: flow, current: current)
        owners[ObjectIdentifier(flow)] = Held(flow: flow, owner: made)
        return made
    }
}

struct V4EnableAllShown: Equatable {
    let phase: EnableAllFlow.Phase

    static func make(phase: EnableAllFlow.Phase, owner: EnableAllFlow.Selection?, current: EnableAllFlow.Selection?)
        -> Self
    {
        if case .idle = phase { return Self(phase: .idle) }
        guard let owner, owner == current else { return Self(phase: .idle) }
        return Self(phase: phase)
    }

    var running: Bool {
        switch phase {
        case .enabling, .asking: true
        default: false
        }
    }
    var statusUnavailable: EnableAllFlow.StatusUnavailable? {
        if case .statusUnavailable(let failure) = phase { return failure }
        return nil
    }
    var canContinue: Bool {
        if case .done(let result) = phase { return result.canContinue }
        return statusUnavailable != nil
    }
}

struct V4SettingsToolbar: ToolbarContent {
    let root: ProductRoot
    let entry: V4SettingsEntry

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { V4SettingsTitleItem(root: root, entry: entry) }.productToolbarBackground()
        if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
        ToolbarItem(placement: .primaryAction) {
            DoppelConversationButton(root: root, origin: .settings)
                .font(V4PanelLook.navigationFont).buttonStyle(.plain)
                .frame(width: RelayMetrics.Size.toolbarIcon, height: RelayMetrics.Size.toolbarIcon)
                .padding(.trailing, RelayMetrics.Spacing.xl)
        }.productToolbarBackground()
    }
}

struct V4SettingsEnableAllButtons: View {
    @ObservedObject var flow: EnableAllFlow
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var owner: EnableAllResultOwner

    init(root: ProductRoot) {
        flow = root.enableAll
        pairings = root.pairings
        owner = EnableAllResultOwner.for(root)
    }

    var body: some View {
        let shown = V4EnableAllShown.make(
            phase: flow.phase, owner: owner.owner, current: EnableAllFlow.selection(pairings.main))
        HStack(spacing: RelayMetrics.Spacing.m) {
            if shown.canContinue {
                Button(V4EnableAllWords.continueTitle(shown)) { Task { await flow.run(continuing: true) } }
                    .buttonStyle(RelayActionButtonStyle())
            }
            Button(shown.running ? L10n.render("진행 중") : L10n.render("모두 켜고 권한 요청")) { Task { await flow.run() } }
                .buttonStyle(RelayActionButtonStyle(prominent: true))
                .disabled(flow.running)
                .help(L10n.render("이 폰의 기능을 모두 켜고, 빠진 권한을 차례로 요청해요"))
        }
    }
}

struct V4SettingsTitleItem: View {
    let root: ProductRoot
    let entry: V4SettingsEntry

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: entry.systemImage).font(.system(size: RelayMetrics.Size.symbolSmall, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: RelayMetrics.Size.toolbarIcon, height: RelayMetrics.Size.toolbarIcon)
                .accessibilityHidden(true)
            Text(entry.sidebarTitle).font(.relayPageTitle).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
            if entry.relatedPages.count > 1 && entry != .messages && entry != .calls {
                RelayViewChoice(
                    title: entry.sidebarTitle, choices: entry.relatedPages,
                    selection: Binding(
                        get: { entry }, set: { SettingsSelectionState.shared.select($0.location) })
                ) { $0.title }
            }
        }
        .padding(.leading, RelayMetrics.Spacing.m)
        .help(entry.subtitle)
        .accessibilityElement(children: .contain)
    }
}

struct V4SettingsStatusItem: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var flow: EnableAllFlow
    @ObservedObject private var notifications: RelayUserNotifications

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
        service = root.service
        pairings = root.pairings
        flow = root.enableAll
        notifications = root.localStatusNotifications
    }

    var body: some View {
        let count = EnableAllFlow.available(
            prefs: prefs, service: service, macNotificationsReady: notifications.bannersReady,
            unavailable: root.unavailableSetupFeatures)
        let shown = V4EnableAllShown.make(
            phase: flow.phase, owner: EnableAllResultOwner.for(root).owner,
            current: EnableAllFlow.selection(pairings.main))
        if let failure = shown.statusUnavailable {
            Label(V4EnableAllWords.unavailable(failure), systemImage: "exclamationmark.triangle").labelStyle(
                .titleAndIcon
            )
            .font(.callout).foregroundStyle(RelayStatusColor.warning).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: 240).help(V4EnableAllWords.unavailable(failure))
        } else if let progress = EnableAllFlow.progress(shown.phase) {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                ProgressView().controlSize(.small)
                Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: 220).help(progress)
        } else if case .done(let result) = shown.phase, count.on < count.total,
            let failed = V4EnableAllWords.failed(result)
        {
            Text(failed).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 220).help(failed)
        } else {
            Text(V4EnableAllWords.availability(count, connected: service.isConnected)).font(.callout.weight(.semibold))
                .foregroundStyle(
                    service.isConnected && count.on == count.total ? RelayStatusColor.success : Color.secondary
                )
                .lineLimit(1).fixedSize()
        }
    }

}

struct V4EnableAllHomeRow: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var flow: EnableAllFlow

    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var owner: EnableAllResultOwner
    @ObservedObject private var notifications: RelayUserNotifications

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
        service = root.service
        flow = root.enableAll
        pairings = root.pairings
        owner = EnableAllResultOwner.for(root)
        notifications = root.localStatusNotifications
    }

    var body: some View {
        let setup = root.setupCount(lastKnown: true)
        let unavailable = root.unavailableSetupFeatures
        let count = EnableAllFlow.available(
            prefs: prefs, service: service, macNotificationsReady: notifications.bannersReady,
            unavailable: unavailable)
        let shown = V4EnableAllShown.make(
            phase: flow.phase, owner: owner.owner, current: EnableAllFlow.selection(pairings.main))
        let failure = shown.statusUnavailable
        let away = !service.isConnected && !shown.running && failure == nil
        if (service.status?.connected == true && setup.on < setup.total) || shown.running || failure != nil {
            HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
                Image(systemName: failure == nil ? "checklist" : "exclamationmark.triangle")
                    .frame(width: RelayMetrics.Size.iconSmall)
                    .foregroundStyle(
                        away ? Color.secondary : failure == nil ? Color.accentColor : RelayStatusColor.warning
                    ).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("확인 필요")).font(.headline).foregroundStyle(away ? .secondary : .primary)
                    if let failure {
                        Text(V4EnableAllWords.unavailable(failure)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(V4EnableAllWords.availability(count, connected: service.isConnected)).font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: RelayMetrics.Spacing.m)
                V4EnableAllControl(root: root, showsStatusFailure: false).disabled(away)
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.xl)
            .relayCard()
        }
        if let reason = V4EnableAllWords.limitations(unavailable) {
            Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, RelayMetrics.Spacing.m)
        }
    }
}

enum V4EnableAllWords {
    static func limitations(_ features: Set<ProductFeature>) -> String? {
        var reasons: [String] = []
        if features.contains(.notifications) { reasons.append(L10n.render("Mac 알림이 꺼져 있어 새 알림 배너가 뜨지 않아요.")) }
        if features.contains(.clipboard) { reasons.append(L10n.render("클립보드는 기본 Mac에서만 쓸 수 있어요.")) }
        return reasons.isEmpty ? nil : reasons.joined(separator: " ")
    }

    static func availability(_ count: (on: Int, total: Int), connected: Bool) -> String {
        guard connected else { return L10n.render("폰 연결 후 사용 가능") }
        return count.on == count.total
            ? L10n.render("\(count.total)개 모두 설정됨")
            : L10n.render("기능 \(count.total)개 중 \(count.on)개 사용 가능")
    }

    static func unavailable(_ failure: EnableAllFlow.StatusUnavailable) -> String {
        let head = L10n.render("폰 상태를 확인하지 못했어요. 다시 확인해 주세요.")
        let failed = failure.phoneEnableFailures.map(\.title).sorted()
        guard let first = failed.first else { return head }
        let names = failed.count == 1 ? first : L10n.render("\(first) 외 \(failed.count - 1)개")
        return head + " " + L10n.render("폰에서 \(names) 기능을 켜지 못했어요")
    }

    static func continueTitle(_ shown: V4EnableAllShown) -> String {
        shown.statusUnavailable != nil ? L10n.render("다시 확인") : L10n.render("이어서 허용")
    }

    static func line(_ result: EnableAllFlow.Result) -> String {
        failed(result).map { result.line + ", " + $0 } ?? result.line
    }

    static func failed(_ result: EnableAllFlow.Result) -> String? {
        if result.primaryMacRequired { return L10n.render("폰 기능은 기본 Mac에서 켤 수 있어요") }
        let failed = result.phoneEnableFailures.map(\.title).sorted()
        guard let first = failed.first else { return nil }
        let names = failed.count == 1 ? first : L10n.render("\(first) 외 \(failed.count - 1)개")
        return L10n.render("폰에서 \(names) 기능을 켜지 못했어요")
    }
}
