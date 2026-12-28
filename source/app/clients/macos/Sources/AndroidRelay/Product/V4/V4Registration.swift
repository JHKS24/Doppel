import AndroidRelayCore
import Combine
import SwiftUI

public struct RelayMainWindowContent: View {
    private let root: ProductRoot
    public init(root: ProductRoot) { self.root = root }
    public var body: some View { V4ParentView(root: root) }
}

public struct RelayMenuContent: View {
    private let root: ProductRoot
    private let showMainWindow: () -> Void
    public init(root: ProductRoot, showMainWindow: @escaping () -> Void) {
        self.root = root
        self.showMainWindow = showMainWindow
    }
    public var body: some View { V4MenuPopover(root: root, showMainWindow: showMainWindow) }
}

struct V4SettingsSidebar: View {
    @ObservedObject var prefs: ProductPreferences
    @ObservedObject var service: ProductService
    @ObservedObject var notifications: RelayUserNotifications
    let root: ProductRoot
    @ObservedObject private var selection = SettingsSelectionState.shared
    @State private var search = ""
    @State private var resultID: String?
    @State private var results: [SettingsSearchItem] = []
    @FocusState private var listFocused: Bool

    private struct Request: Equatable {
        let query: String
        let language: AppLanguage
        let developer: Bool
    }

    var body: some View {
        Group {
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                List {
                    row(.dashboard).listRowInsets(V4SettingsSidebarLook.rowInsets)
                    ForEach(V4SettingsEntry.Group.allCases, id: \.self) { group in
                        Section {
                            ForEach(V4SettingsEntry.rows(group)) { entry in
                                row(entry).listRowInsets(V4SettingsSidebarLook.rowInsets)
                            }
                        } header: {
                            Text(V4SettingsEntry.title(group)).foregroundStyle(RelayStatusColor.supporting)
                        }
                    }
                }
                .listStyle(.sidebar)
                .focusable().focused($listFocused).focusEffectDisabled()
                .onMoveCommand { direction in
                    let entries = [.dashboard] + V4SettingsEntry.Group.allCases.flatMap(V4SettingsEntry.rows)
                    let current = V4SettingsEntry.selected(selection.location, preferAppearance: false)
                    guard direction == .up || direction == .down,
                        let position = entries.firstIndex(where: { $0.relatedPages.contains(current) })
                    else { return }
                    selection.select(
                        entries[min(max(0, position + (direction == .up ? -1 : 1)), entries.count - 1)].location)
                }
            } else {
                List(selection: $resultID) {
                    ForEach(results) { item in
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            Text(verbatim: item.label)
                            Text(V4SettingsEntry.searchTitle(item)).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { if resultID == item.id { open(item) } })
                        .tag(item.id)
                        .accessibilityElement(children: .combine)
                    }
                    if results.isEmpty { Text(L10n.render("검색 결과 없음")).foregroundStyle(.secondary) }
                }
                .listStyle(.sidebar)
                .onChange(of: resultID) { _, value in
                    if let item = SettingsSearchIndex.item(value) { open(item) }
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: L10n.render("설정 검색"))
        .padding(.top, -RelayMetrics.Spacing.xs)
        .onChange(of: Request(query: search, language: L10n.language, developer: prefs.policy.developer), initial: true)
        { _, _ in
            updateResults(viewOnlyProjection: root.mirror.options.viewOnlyProjection)
        }
        .onReceive(root.mirror.$options.map(\.viewOnlyProjection).removeDuplicates().dropFirst()) { viewOnly in
            if !prefs.policy.developer && !search.isEmpty { updateResults(viewOnlyProjection: viewOnly) }
        }
        .onChange(of: selection.location.itemID) { _, item in
            if item == nil, SettingsSearchIndex.item(resultID)?.isAdvanced == true { resultID = nil }
        }
        .onChange(of: selection.externalRequestID) { _, _ in
            search = ""
            resultID = nil
        }
        .background { NativeMaterial(material: .sidebar).ignoresSafeArea() }
    }

    private func updateResults(viewOnlyProjection: Bool) {
        results =
            search.allSatisfy(\.isWhitespace)
            ? []
            : SettingsSearchIndex.snapshot(for: L10n.language).search(search).filter {
                V4SettingsEntry.showsSetting(
                    $0.id, developer: prefs.policy.developer, viewOnlyProjection: viewOnlyProjection)
            }
        if let resultID, !results.contains(where: { $0.id == resultID }) { self.resultID = nil }
    }

    private func open(_ item: SettingsSearchItem) {
        selection.select(root.settingsSearchLocation(item))
    }

    private func state(_ entry: V4SettingsEntry) -> V4FeatureState? {
        if entry.relatedPages.contains(.clipboard), service.clipboardDetection?.phoneLabel == .needed { return .check }
        let ready = EnableAllFlow.readiness(
            prefs: prefs, service: service,
            macNotificationsReady: notifications.bannersReady)
        return V4FeatureState.of(entry.relatedPages.flatMap(\.features).map { ready[$0] ?? .pending })
    }

    private func row(_ entry: V4SettingsEntry) -> some View {
        let selected = entry.relatedPages.contains(
            V4SettingsEntry.selected(selection.location, preferAppearance: false))
        return Button {
            selection.select(entry.location)
            listFocused = true
        } label: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Image(systemName: entry.systemImage).foregroundStyle(
                    selected ? Color.primary : RelayStatusColor.supporting
                )
                .frame(width: RelayMetrics.Size.control / 2).accessibilityHidden(true)
                Text(entry.sidebarTitle).fontWeight(selected ? .semibold : .regular).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let state = state(entry), state == .check {
                    Circle().fill(V4SettingsSidebarLook.dot(state))
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(
                    selected ? Color.primary.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.sidebarTitle)
        .accessibilityValue(state(entry)?.title ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum V4SettingsSidebarLook {
    static let rowInsets = EdgeInsets(top: 1, leading: -6, bottom: 1, trailing: -6)

    static func dot(_ state: V4FeatureState) -> Color {
        switch state {
        case .on: RelayStatusColor.success
        case .check: RelayStatusColor.warning
        case .partial, .off: Color.secondary.opacity(0.6)
        }
    }
}
