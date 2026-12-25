import AndroidRelayCore
import AppKit
import SwiftUI

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsHighlightedItem: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

private struct SettingsPageTopKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: AnyView? = nil
}
private struct DeviceCardAccessoryKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: AnyView? = nil
}
private struct SettingsV4Key: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var deviceCardAccessory: AnyView? {
        get { self[DeviceCardAccessoryKey.self] }
        set { self[DeviceCardAccessoryKey.self] = newValue }
    }
    var settingsPageTop: AnyView? {
        get { self[SettingsPageTopKey.self] }
        set { self[SettingsPageTopKey.self] = newValue }
    }
    var settingsV4: Bool {
        get { self[SettingsV4Key.self] }
        set { self[SettingsV4Key.self] = newValue }
    }
}

struct SettingsPageTopSection: View {
    @Environment(\.settingsPageTop) private var top
    var body: some View {
        if let top { Section { top } }
    }
}

struct FoundRowMark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).fill(Color.accentColor.opacity(0.12))
            .overlay {
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).strokeBorder(Color.accentColor, lineWidth: 1)
            }
            .padding(-RelayMetrics.Spacing.xs)
            .accessibilityHidden(true)
    }
}

private struct SettingsSearchTarget: ViewModifier {
    let id: String
    @Environment(\.settingsHighlightedItem) private var highlighted
    func body(content: Content) -> some View {
        content
            .id(id)
            .background {
                if highlighted == id { FoundRowMark() }
            }
            .accessibilityIdentifier("settings." + id)
    }
}

extension View {
    func settingsSearchTarget(_ id: String) -> some View { modifier(SettingsSearchTarget(id: id)) }
}

struct SettingsDetail<Content: View>: View {
    let title: String?
    let content: Content
    @ObservedObject private var selection = SettingsSelectionState.shared
    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(spacing: 0) {
            if let title {
                Text(title).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, RelayMetrics.Spacing.xxxl).padding(.vertical, RelayMetrics.Spacing.xl)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .accessibilityAddTraits(.isHeader)
                Divider()
            }
            ScrollViewReader { proxy in
                content
                    .environment(\.settingsHighlightedItem, selection.location.itemID)
                    .task(id: selection.selectionID) {
                        guard let item = selection.location.itemID else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(item, anchor: .center)
                    }
            }
        }
    }
}

extension View {
    func settingsPopUp() -> some View {
        padding(.trailing, -RelayMetrics.Spacing.xs)
            .frame(minHeight: RelayMetrics.Size.compactRow)
    }

    func settingsSegmentedPicker(compactLabel: String? = nil) -> some View {
        ViewThatFits(in: .horizontal) {
            pickerStyle(.segmented)
            pickerStyle(.segmented).controlSize(.small)
            if let compactLabel {
                LabeledContent(compactLabel) { pickerStyle(.menu).fixedSize().settingsPopUp() }
            } else {
                pickerStyle(.menu).settingsPopUp()
            }
        }
    }
}

struct SettingsSectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(title)
            Spacer(minLength: 0)
            trailing().fixedSize(horizontal: false, vertical: true)
                .frame(height: RelayMetrics.Size.settingsSectionTitle)
        }
    }
}

struct SettingsLoadingRow: View {
    let title: String

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            ProgressView().controlSize(.small)
            Text(title).foregroundStyle(.secondary)
        }
        .frame(minHeight: RelayMetrics.Size.compactRow)
        .accessibilityElement(children: .combine)
    }
}

struct SettingsExplanation: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if !title.isEmpty {
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsAdaptiveRow<Leading: View, Trailing: View>: View {
    let leadingWidth: CGFloat?
    let leading: Leading
    let trailing: Trailing
    init(
        leadingWidth: CGFloat? = RelayMetrics.Size.settingsExplanationMinWidth,
        @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) {
        self.leadingWidth = leadingWidth
        self.leading = leading()
        self.trailing = trailing()
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: RelayMetrics.Spacing.xl) {
                leading.frame(
                    minWidth: leadingWidth, idealWidth: leadingWidth, maxWidth: .infinity, alignment: .leading)
                trailing.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                leading
                trailing.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: RelayMetrics.Size.compactRow)
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum SettingsConnectionAction: Equatable {
    case reconnect, refresh
    static func connected(isConnected: Bool, hasProblem: Bool) -> Self? {
        guard isConnected else { return nil }
        return hasProblem ? .reconnect : .refresh
    }
    var title: String {
        switch self {
        case .reconnect: L10n.render("다시 연결")
        case .refresh: L10n.render("연결 상태 새로고침")
        }
    }
    enum Step: Equatable { case resumeConnection, refreshConnection, refreshInternet }
    func steps(internetEnabled: Bool, activeInternet: Bool) -> [Step] {
        switch self {
        case .reconnect: [.resumeConnection]
        case .refresh: activeInternet ? [.refreshInternet] : [.refreshConnection]
        }
    }
    @MainActor func perform(service: ProductService) async {
        let policy = service.preferences.policy
        for step in steps(
            internetEnabled: policy.automaticTransport || policy.connectionMode == .mobileData,
            activeInternet: service.activeTransport == .mobileData)
        {
            switch step {
            case .resumeConnection: await service.reconnect()
            case .refreshConnection: await service.refresh(force: true)
            case .refreshInternet: await service.mobileData?.refresh()
            }
        }
    }
}

struct SettingsConnectionButton: View {
    @ObservedObject var service: ProductService
    @ObservedObject var pairings: PairedDeviceStore
    var refreshTitle: String? = nil
    var alsoRefresh: @MainActor () async -> Void = {}
    @State private var working = false
    var body: some View {
        if let action = SettingsConnectionAction.connected(
            isConnected: service.isConnected, hasProblem: service.problem != nil)
        {
            connectedButton(action)
        } else {
            PhoneConnectButton(service: service, pairings: pairings)
        }
    }
    private func connectedButton(_ action: SettingsConnectionAction) -> some View {
        Button(action == .refresh ? refreshTitle ?? action.title : action.title) {
            working = true
            Task {
                await alsoRefresh()
                await action.perform(service: service)
                working = false
            }
        }
        .fixedSize()
        .disabled(working)
        .help(action.title)
    }
}

struct SettingsWindowSizing: NSViewRepresentable {
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var onOpenChange: (Bool) -> Void = { _ in }
    final class RegistrationView: NSView {
        var onVisibilityChange: (Bool) -> Void = { _ in }
        var onOpenChange: (Bool) -> Void = { _ in }
        private let defaults = UserDefaults.standard
        private var observations: [NSObjectProtocol] = []
        private var lastVisibility: Bool?
        private var placedThisShow = false
        private var userPlaced = false
        private var placing = false
        private var settlingUntil: Date?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            stopObserving()
            super.viewWillMove(toWindow: newWindow)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                reportVisibility()
                return
            }
            window.styleMask.insert(.resizable)
            CloseCoordinator.shared.register(window, as: .window)
            window.contentMinSize = NSSize(
                width: RelayMetrics.Size.settingsWindowMinWidth,
                height: RelayMetrics.Size.settingsWindowMinHeight)
            userPlaced = SettingsWindowPlacement.saved(in: defaults) != nil
            observe(NSWindow.didBecomeKeyNotification, of: window) {
                $0.onOpenChange(true)
                $0.placeOnOpen()
            }
            observe(NSWindow.didChangeOcclusionStateNotification, of: window) {
                if $0.window?.isVisible == true { $0.onOpenChange(true) }
                $0.placeOnOpen()
                $0.reportVisibility()
            }
            observe(NSWindow.willCloseNotification, of: window) {
                $0.saveIfUserPlaced()
                $0.placedThisShow = false
                $0.settlingUntil = nil
                $0.reportVisibility()
                $0.onOpenChange(false)
            }
            observe(NSWindow.willMoveNotification, of: window) { $0.noteUserFrameChange() }
            observe(NSWindow.willStartLiveResizeNotification, of: window) { $0.userPlaced = true }
            for name in [NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification] {
                observe(name, of: window) {
                    $0.noteUserFrameChange()
                    $0.saveIfUserPlaced()
                }
            }
            observe(NSWindow.didResizeNotification, of: window) { $0.windowResized() }
            DispatchQueue.main.async { [weak self] in self?.placeOnOpen() }
            reportVisibility()
        }
        func stopObserving() {
            observations.forEach(NotificationCenter.default.removeObserver)
            observations.removeAll()
        }
        private func observe(
            _ name: Notification.Name, of window: NSWindow,
            _ handler: @escaping @MainActor (RegistrationView) -> Void
        ) {
            observations.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in MainActor.assumeIsolated { if let self { handler(self) } }
                })
        }
        private func placeOnOpen() {
            guard let window, window.isVisible, !placedThisShow else { return }
            placedThisShow = true
            settlingUntil = Date().addingTimeInterval(SettingsWindowPlacement.settleTime)
            place(window, saved: SettingsWindowPlacement.saved(in: defaults))
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, self.placedThisShow, !window.inLiveResize else { return }
                self.place(window, saved: SettingsWindowPlacement.saved(in: self.defaults))
            }
        }
        private func noteUserFrameChange() {
            guard !placing, window?.isVisible == true, NSEvent.pressedMouseButtons != 0 else { return }
            userPlaced = true
        }
        private func saveIfUserPlaced() {
            guard let window, userPlaced, !placing, window.isVisible, !window.styleMask.contains(.fullScreen) else {
                return
            }
            SettingsWindowPlacement.save(window.frame, in: defaults)
        }
        private func windowResized() {
            guard let window, placedThisShow, !placing, !window.inLiveResize else { return }
            if SettingsWindowPlacement.recentresOnResize(
                userPlaced: userPlaced, settlingUntil: settlingUntil, now: Date())
            {
                place(window, saved: nil)
            } else {
                userPlaced = true
                saveIfUserPlaced()
            }
        }
        private func place(_ window: NSWindow, saved: CGRect?) {
            guard !window.styleMask.contains(.fullScreen) else { return }
            let anchor =
                NSApp.orderedWindows.first {
                    $0 !== window && $0.isVisible && $0.level == .normal && $0.styleMask.contains(.titled)
                        && !($0 is NSPanel)
                }?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: CGSize(width: 1, height: 1))
            guard
                let frame = SettingsWindowPlacement.frame(
                    size: window.frame.size, saved: saved, anchor: anchor,
                    screens: NSScreen.screens.map(\.visibleFrame)), frame != window.frame
            else { return }
            placing = true
            window.setFrame(frame, display: true)
            placing = false
        }
        private func reportVisibility() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let visible = window?.isVisible == true && window?.occlusionState.contains(.visible) == true
                guard visible != lastVisibility else { return }
                lastVisibility = visible
                onVisibilityChange(visible)
            }
        }
    }
    func makeNSView(context: Context) -> RegistrationView {
        let view = RegistrationView()
        view.onVisibilityChange = onVisibilityChange
        view.onOpenChange = onOpenChange
        return view
    }
    func updateNSView(_ view: RegistrationView, context: Context) {
        view.onVisibilityChange = onVisibilityChange
        view.onOpenChange = onOpenChange
    }
    static func dismantleNSView(_ view: RegistrationView, coordinator: ()) { view.stopObserving() }
}

extension View {
    func settingsTrailing() -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            self
        }
    }
}
