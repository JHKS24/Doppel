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
  public init(root: ProductRoot, showMainWindow: @escaping () -> Void) { self.root = root; self.showMainWindow = showMainWindow }
  public var body: some View { V4MenuPopover(root: root, showMainWindow: showMainWindow) }
}

struct V4SettingsSidebar: View {
  @ObservedObject var prefs: ProductPreferences
  @ObservedObject var service: ProductService
  @ObservedObject var notifications: RelayUserNotifications
  @ObservedObject private var selection = SettingsSelectionState.shared
  @State private var search = ""
  @State private var resultID: String?
  @State private var results: [SettingsSearchItem] = []

  private struct Request: Equatable {
    let query: String
    let language: AppLanguage
  }

  var body: some View {
    Group {
      if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        List {
          ForEach(V4SettingsEntry.Group.allCases, id: \.self) { group in
            Section(V4SettingsEntry.title(group)) {
              ForEach(V4SettingsEntry.allCases.filter { $0.group == group }) { entry in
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
          if let item = SettingsSearchIndex.item(value) { selection.select(V4SettingsEntry.searchLocation(item)) }
        }
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: L10n.render("설정 검색"))
    .onChange(of: Request(query: search, language: L10n.language), initial: true) { _, request in
      results = SettingsSearchIndex.snapshot(for: request.language).search(request.query)
      if let resultID, !results.contains(where: { $0.id == resultID }) { self.resultID = nil }
    }
    .onChange(of: selection.externalRequestID) { _, _ in search = ""; resultID = nil }
    .relaySidebarColumn(.settings)
    .background { NativeMaterial(material: .sidebar).ignoresSafeArea() }
  }

  private func state(_ entry: V4SettingsEntry) -> V4FeatureState? {
    let ready = EnableAllFlow.setupReadiness(prefs: prefs, service: service,
      macNotificationsReady: notifications.authorization == .enabled)
    return V4FeatureState.of(entry.features.map { ready[$0] ?? .pending })
  }

  private func row(_ entry: V4SettingsEntry) -> some View {
    let selected = V4SettingsEntry.selected(selection.location, preferAppearance: false) == entry
    let ink = V4MacColors.onFill(prefs.policy.accentColor)
    return Button { selection.select(entry.location) } label: {
      HStack(spacing: RelayMetrics.Spacing.m) {
        Image(systemName: entry.systemImage).foregroundStyle(selected ? ink : Color.accentColor)
          .frame(width: RelayMetrics.Size.control / 2).accessibilityHidden(true)
        Text(entry.title).foregroundStyle(selected ? ink : Color.primary).lineLimit(1)
        Spacer(minLength: 0)
        if let state = state(entry) {
          Circle().fill(V4SettingsSidebarLook.dot(state))
            .overlay(Circle().stroke(selected ? ink.opacity(0.7) : Color.clear, lineWidth: 1))
            .frame(width: 7, height: 7).accessibilityHidden(true)
        }
      }
      .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, 5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 7).fill(selected ? V4MacColors.fill(prefs.policy.accentColor) : Color.clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(entry.title)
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
