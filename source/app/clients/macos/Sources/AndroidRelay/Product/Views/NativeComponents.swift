import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

struct WindowChromeConfigurator: NSViewRepresentable {
    var opaqueToolbar = false
    var mainRoot: ProductRoot?
    var settingsNavigation: SettingsWindowContent?
    func makeNSView(context: Context) -> WindowChromeProbe {
        let view = WindowChromeProbe()
        view.opaqueToolbar = opaqueToolbar
        let navigation: AnyView? =
            if let mainRoot { AnyView(MainWindowNavigation(root: mainRoot)) } else if let settingsNavigation {
                AnyView(SettingsWindowNavigation(content: settingsNavigation))
            } else { nil }
        if let navigation {
            let host = NSHostingView(rootView: navigation)
            host.frame.size = host.fittingSize
            let navigation = NSTitlebarAccessoryViewController()
            navigation.layoutAttribute = .left
            navigation.view = host
            view.navigation = navigation
        }
        return view
    }
    func updateNSView(_ view: WindowChromeProbe, context: Context) {
        view.opaqueToolbar = opaqueToolbar
        view.applyWindowChrome()
    }
}

final class WindowChromeProbe: NSView {
    var opaqueToolbar = false
    private weak var sidebarSplit: NSSplitView?
    var navigation: NSTitlebarAccessoryViewController?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let navigation, let window, let i = window.titlebarAccessoryViewControllers.firstIndex(of: navigation) {
            window.removeTitlebarAccessoryViewController(at: i)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let navigation { window?.addTitlebarAccessoryViewController(navigation) }
        sidebarSplit = nil
        applyWindowChrome()
        DispatchQueue.main.async { [weak self] in self?.applyWindowChrome() }
    }

    override func layout() {
        super.layout()
        applyWindowChrome()
    }

    func applyWindowChrome() {
        guard let window else { return }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        if window.titlebarAppearsTransparent == opaqueToolbar { window.titlebarAppearsTransparent = !opaqueToolbar }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        let separator: NSTitlebarSeparatorStyle = opaqueToolbar ? .line : .none
        if window.titlebarSeparatorStyle != separator { window.titlebarSeparatorStyle = separator }
        if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
        if sidebarSplit?.window !== window, let rootView = window.contentView?.superview {
            sidebarSplit = ShellSidebarLookup.find(in: rootView)
        }
        if let controller = sidebarSplit?.delegate as? NSSplitViewController,
            let sidebar = controller.splitViewItems.first, !sidebar.canCollapse
        {
            sidebar.canCollapse = true
        }
    }
}

@MainActor enum ShellSidebarLookup {
    static func find(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView,
            split.identifier?.rawValue.localizedCaseInsensitiveContains("SidebarNavigationSplitView") == true,
            let controller = split.delegate as? NSSplitViewController, !controller.splitViewItems.isEmpty
        {
            return split
        }
        for child in view.subviews {
            if let split = find(in: child) { return split }
        }
        return nil
    }
}

struct TitlebarBand: View {
    var body: some View {
        VStack(spacing: 0) { Divider() }
            .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea(edges: .top) }
    }
}

struct NativeMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var state = NSVisualEffectView.State.followsWindowActiveState
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = state
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if let cell = field.cell as? NSSearchFieldCell, cell.searchButtonCell != nil { cell.searchButtonCell = nil }
        if field.placeholderAttributedString?.string != prompt {
            field.placeholderAttributedString = NSAttributedString(
                string: prompt,
                attributes: [.foregroundColor: RelayStatusColor.nsColor(light: 0x53555C, dark: 0xC5C8CE)])
        }
        context.coordinator.show(text, in: field)
    }
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    @MainActor final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        private var sent: String?
        private var applying = false

        func show(_ value: String, in field: NSSearchField) {
            guard field.stringValue != value else { return }
            let editor = field.currentEditor() as? NSTextView
            let composing = editor?.hasMarkedText() == true
            if composing, value == sent ?? value { return }
            applying = true
            defer { applying = false }
            if composing {
                editor?.inputContext?.discardMarkedText()
                editor?.unmarkText()
            }
            field.stringValue = value
            sent = value
        }

        @objc func changed(_ field: NSSearchField) {
            guard !applying else { return }
            sent = field.stringValue
            text.wrappedValue = field.stringValue
        }
    }
}

extension RelayMetrics.Size {
    static let workspaceSearch: CGFloat = 240
    static let workspaceSearchCompact: CGFloat = 160
    static let workspaceSearchMinimum: CGFloat = 104
}

extension Font {
    static let relayPageTitle = Font.title3.weight(.semibold)
}

struct WorkspaceToolbar<Controls: View>: ViewModifier {
    let title: String
    @Binding var text: String
    let prompt: String
    let minimumWidth: CGFloat
    var compactWidth: CGFloat = 0
    var menuWidth: CGFloat = 0
    @ViewBuilder let controls: (Bool) -> Controls
    @State private var width: CGFloat = 0
    @State private var leading: CGFloat = 0

    func body(content: Content) -> some View {
        let compact = width < max(minimumWidth, compactWidth)
        let inMenu = width < menuWidth
        let search = WorkspaceSearchWidth.value(page: width, leading: leading, compact: compact)
        let textWidth = search - RelayMetrics.Spacing.l - 2 * RelayMetrics.Size.iconLarge
        let promptWidth = (prompt as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)
        ]).width
        VStack(spacing: 0) {
            content.buttonStyle(RelayActionButtonStyle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: compact ? RelayMetrics.Spacing.m : RelayMetrics.Spacing.l) {
                    Text(title).font(.relayPageTitle).fixedSize().accessibilityAddTraits(.isHeader)
                    HStack(spacing: compact ? RelayMetrics.Spacing.xs : RelayMetrics.Spacing.m) {
                        controls(compact)
                    }.buttonStyle(RelayToolbarIconStyle()).tint(.primary).fixedSize()
                        .environment(\.workspaceChoicesInMenu, inMenu)
                }.relayPageTitleInset()
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: {
                        leading = $0
                    }
                    .id([compact, inMenu])
            }.productToolbarBackground()
            if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
            ToolbarItem {
                RelaySearchField(text: $text, prompt: promptWidth <= textWidth ? prompt : L10n.render("검색"))
                    .accessibilityLabel(prompt).help(prompt)
                    .frame(minWidth: RelayMetrics.Size.workspaceSearchMinimum, idealWidth: search, maxWidth: search)
                    .padding(.trailing, RelayMetrics.Spacing.xxl - RelayMetrics.Size.toolbarItemInset)
            }.productToolbarBackground()
        }
    }
}

enum WorkspaceSearchWidth {
    static func value(page: CGFloat, leading: CGFloat, compact: Bool) -> CGFloat {
        let wanted = compact ? RelayMetrics.Size.workspaceSearchCompact : RelayMetrics.Size.workspaceSearch
        guard page > 0, leading > 0 else { return wanted }
        let margins = RelayMetrics.Spacing.xxl + 4 * RelayMetrics.Size.toolbarItemInset + RelayMetrics.Spacing.l
        return min(wanted, max(RelayMetrics.Size.workspaceSearchMinimum, (page - leading - margins).rounded(.down)))
    }
}

struct WorkspaceToggle: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool
    let iconOnly: Bool

    var body: some View {
        if iconOnly {
            Toggle(isOn: $isOn) { Label(title, systemImage: systemImage) }
                .toggleStyle(.button).buttonStyle(RelayToolbarIconStyle()).accessibilityLabel(title)
        } else {
            Toggle(isOn: $isOn) { Label(title, systemImage: systemImage).labelStyle(.titleAndIcon) }
                .toggleStyle(.button).buttonStyle(RelayActionButtonStyle(selected: isOn)).fixedSize()
        }
    }
}

struct WorkspaceCount: View {
    let text: String

    var body: some View {
        Text(text).font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
    }
}

struct WorkspaceChoiceMenu<Choice: Hashable>: View {
    let title: String
    let choices: [Choice]
    @Binding var selection: Choice
    var closedLabel: ((Choice) -> String)?
    let label: (Choice) -> String

    var body: some View {
        let current = label(selection)
        Menu {
            Picker(title, selection: $selection) {
                ForEach(choices, id: \.self) { Text(label($0)).tag($0) }
            }.pickerStyle(.inline)
        } label: {
            WorkspaceMenuLabel(title: closedLabel?(selection) ?? current)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle()).fixedSize()
        .help(current).accessibilityLabel(title).accessibilityValue(current)
    }
}

extension EnvironmentValues {
    @Entry var workspaceChoicesInMenu = false
}

struct WorkspaceViewChoice<Choice: Hashable>: View {
    let title: String
    let choices: [Choice]
    @Binding var selection: Choice
    var closedLabel: ((Choice) -> String)?
    let label: (Choice) -> String
    @Environment(\.workspaceChoicesInMenu) private var inMenu

    var body: some View {
        if inMenu {
            WorkspaceChoiceMenu(
                title: title, choices: choices, selection: $selection, closedLabel: closedLabel, label: label)
        } else {
            RelayViewChoice(title: title, choices: choices, selection: $selection, label: label)
        }
    }
}

private struct ScrollRoomLayout: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(
            width: proposal.width ?? ideal.width, height: min(ideal.height, maximum, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct ScrollsWhenTall<Content: View>: View {
    var maximum: CGFloat = .infinity
    @ViewBuilder let content: Content

    var body: some View {
        ScrollRoomLayout(maximum: maximum) {
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct WorkspaceMoreMenu<Items: View>: View {
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayToolbarIconStyle()).fixedSize()
        .help(L10n.render("더 보기")).accessibilityLabel(L10n.render("더 보기"))
    }
}

struct MacSidebarRow: View {
    let title: String
    let systemImage: String
    let color: Color
    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            Image(systemName: systemImage)
                .symbolRenderingMode(.monochrome).foregroundStyle(RelayStatusColor.supporting)
                .font(.title3).frame(width: RelayMetrics.Size.iconLarge).accessibilityHidden(true)
            Text(title).font(.body.weight(.medium)).foregroundStyle(Color.primary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct NativeHelp: View {
    let title: String
    let text: String
    @State private var open = false
    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "questionmark")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
        }
        .buttonStyle(.plain)
        .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
        .contentShape(Circle())
        .help(title)
        .accessibilityLabel(title + L10n.render(" 도움말"))
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Button(L10n.render("닫기")) { open = false }.relayCancelAction()
                }
                Text(text).fixedSize(horizontal: false, vertical: true)
            }.buttonStyle(RelayActionButtonStyle()).padding(RelayMetrics.Spacing.xxl).frame(
                minWidth: RelayMetrics.Size.shellPopoverMinimum, idealWidth: RelayMetrics.Size.shellPopoverIdeal,
                maxWidth: RelayMetrics.Size.shellPopoverMaximum
            ).background(NativeMaterial(material: .popover))
        }
    }
}

struct ToolbarRefreshRun: Equatable, Sendable {
    private(set) var running = false
    mutating func begin(busy: Bool) -> Bool {
        guard !busy, !running else { return false }
        running = true
        return true
    }
    mutating func end() { running = false }
}

enum ToolbarRefreshBusy {
    static func messages(_ threads: MessageLoadingState) -> Bool { threads == .loading }
    static func calls(calls: CallListLoadState, contacts: CallListLoadState) -> Bool {
        calls == .loading || contacts == .loading
    }
    static func apps(refreshing: Bool, canBrowse: Bool) -> Bool { refreshing || !canBrowse }
    static func recent(showsSaved: Bool, savedLoading: Bool, phoneBusy: Bool) -> Bool {
        showsSaved ? savedLoading : phoneBusy
    }
}

struct ToolbarRefreshButton: View {
    let label: String
    var busy = false
    let refresh: @MainActor () async -> Void
    @State private var run = ToolbarRefreshRun()

    var body: some View {
        Button {
            guard run.begin(busy: busy) else { return }
            Task {
                await refresh()
                run.end()
            }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(RelayToolbarIconStyle())
        .disabled(busy || run.running)
        .keyboardShortcut("r", modifiers: .command)
        .help(L10n.render("새로고침") + " (⌘R)")
        .accessibilityLabel(label)
    }
}
public enum ProductAppearanceCoordinator {
    @MainActor public static func applyStored(from root: ProductRoot) {
        apply(root.preferences.policy.appearance)
    }

    @MainActor static func apply(_ name: String) {
        guard let app = NSApp else { return }
        let target: NSAppearance? =
            switch name {
            case "dark": NSAppearance(named: .darkAqua)
            case "light": NSAppearance(named: .aqua)
            default: nil
            }
        if app.appearance?.name != target?.name { app.appearance = target }
    }
}
extension View {
    func productAppearance(_ name: String, accent: ProductAccentColor = .blue) -> some View {
        preferredColorScheme(name == "dark" ? .dark : name == "light" ? .light : nil)
            .accentColor(accent.color)
            .environment(\.relayActionFill, V4MacColors.fill(accent))
            .task(id: name) { await ProductAppearanceCoordinator.apply(name) }
    }
}
extension ProductAccentColor {
    var color: Color {
        guard rgb(dark: false) != nil else { return Color(nsColor: .controlAccentColor) }
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let value = rgb(dark: dark) ?? 0x3B7CFF
                return NSColor(
                    srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                    blue: CGFloat(value & 0xFF) / 255, alpha: 1)
            })
    }
}
extension ToolbarContent {
    @ToolbarContentBuilder func productToolbarBackground() -> some ToolbarContent {
        if #available(macOS 26.0, *) { sharedBackgroundVisibility(.hidden) } else { self }
    }
}

struct WorkspaceMenuLabel: View {
    let title: String
    var compactIcon: String?

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            if let compactIcon { Image(systemName: compactIcon) } else { Text(title).fixedSize() }
            Image(systemName: "chevron.down").font(.caption)
        }
    }
}

struct RelayViewChoice<Choice: Hashable>: View {
    let title: String
    let choices: [Choice]
    @Binding var selection: Choice
    let label: (Choice) -> String
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let compact = controlSize == .small
        ViewThatFits(in: .horizontal) {
            segments(compact: false).fixedSize()
            if compact {
                segments(compact: true).fixedSize()
                segments(compact: true).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(RelayMetrics.Spacing.xxs)
        .background(RelayStatusColor.actionFill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func segments(compact: Bool) -> some View {
        HStack(spacing: RelayMetrics.Spacing.xxs) {
            ForEach(choices, id: \.self) { choice in
                let name = label(choice)
                let active = selection == choice
                Button {
                    selection = choice
                } label: {
                    Text(name).font((compact ? Font.caption : .body).weight(active ? .semibold : .medium))
                        .lineLimit(compact ? 2 : 1).multilineTextAlignment(.center)
                        .foregroundStyle(active ? Color.primary : RelayStatusColor.supporting)
                        .padding(.horizontal, compact ? RelayMetrics.Spacing.xs : RelayMetrics.Spacing.l)
                        .frame(minWidth: compact ? nil : 56, minHeight: 26)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .background(
                        active ? RelayStatusColor.choiceFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
                    )
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}
