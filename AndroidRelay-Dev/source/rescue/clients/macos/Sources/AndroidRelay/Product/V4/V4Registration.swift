import AndroidRelayCore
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
    let chrome: MirrorChromeModel
    @ObservedObject private var selection = SettingsSelectionState.shared
    @State private var search = ""
    @State private var resultID: String?
    @State private var results: [SettingsSearchItem] = []

    private struct Request: Equatable {
        let query: String
        let language: AppLanguage
        let developer: Bool
    }

    var body: some View {
        Group {
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                List {
                    row(.dashboard).listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    ForEach(V4SettingsEntry.Group.allCases, id: \.self) { group in
                        Section(V4SettingsEntry.title(group)) {
                            ForEach(
                                V4SettingsEntry.allCases.filter { $0.group == group && $0.relatedPages.first == $0 }
                            ) { entry in
                                row(entry).listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            } else {
                List(selection: $resultID) {
                    ForEach(results) { item in
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            Text(verbatim: item.label)
                            Text(V4SettingsEntry.searchTitle(item)).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(item.id)
                        .accessibilityElement(children: .combine)
                    }
                    if results.isEmpty { Text(L10n.render("검색 결과 없음")).foregroundStyle(.secondary) }
                }
                .listStyle(.sidebar)
                .onChange(of: resultID) { _, value in
                    if let item = SettingsSearchIndex.item(value) {
                        selection.select(
                            V4SettingsEntry.searchLocation(
                                item, profile: prefs.policy.mobileScreenProfile,
                                style: chrome.settings.style))
                    }
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: L10n.render("설정 검색"))
        .onChange(of: Request(query: search, language: L10n.language, developer: prefs.policy.developer), initial: true)
        { _, request in
            results = SettingsSearchIndex.snapshot(for: request.language).search(request.query).filter {
                request.developer || !["screen-capture-route", "mac-away", "screen-recovery"].contains($0.id)
            }
            if let resultID, !results.contains(where: { $0.id == resultID }) { self.resultID = nil }
        }
        .onChange(of: selection.externalRequestID) { _, _ in
            search = ""
            resultID = nil
        }
        .relaySidebarColumn(.settings)
        .background { NativeMaterial(material: .sidebar).ignoresSafeArea() }
    }

    private func state(_ entry: V4SettingsEntry) -> V4FeatureState? {
        let ready = EnableAllFlow.setupReadiness(
            prefs: prefs, service: service,
            macNotificationsReady: notifications.authorization == .enabled)
        return V4FeatureState.of(entry.relatedPages.flatMap(\.features).map { ready[$0] ?? .pending })
    }

    private func row(_ entry: V4SettingsEntry) -> some View {
        let selected = entry.relatedPages.contains(
            V4SettingsEntry.selected(selection.location, preferAppearance: false))
        return Button {
            selection.select(entry.location)
        } label: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Image(systemName: entry.systemImage).foregroundStyle(
                    selected ? Color.primary : RelayStatusColor.supporting
                )
                .frame(width: RelayMetrics.Size.control / 2).accessibilityHidden(true)
                Text(entry.sidebarTitle).fontWeight(selected ? .semibold : .regular).foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let state = state(entry), state == .check {
                    Circle().fill(V4SettingsSidebarLook.dot(state))
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.primary.opacity(0.12) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.sidebarTitle)
        .accessibilityValue(state(entry)?.title ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum V4SettingsSidebarLook {
    static func dot(_ state: V4FeatureState) -> Color {
        switch state {
        case .on: RelayStatusColor.success
        case .check: RelayStatusColor.warning
        case .off: Color.secondary.opacity(0.6)
        }
    }
}
