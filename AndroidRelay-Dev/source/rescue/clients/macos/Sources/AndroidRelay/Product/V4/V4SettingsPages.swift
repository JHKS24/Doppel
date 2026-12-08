import AndroidRelayCore
import SwiftUI

struct V4SettingsDetail<Shared: View>: View {
  let root: ProductRoot
  let location: SettingsLocation
  let windowVisible: Bool
  @ViewBuilder let shared: (SettingsPage) -> Shared
  @ObservedObject private var prefs: ProductPreferences
  @State private var detailWidth: CGFloat = 0

  init(root: ProductRoot, location: SettingsLocation, windowVisible: Bool,
    @ViewBuilder shared: @escaping (SettingsPage) -> Shared) {
    self.root = root; self.location = location; self.windowVisible = windowVisible; self.shared = shared
    prefs = root.preferences
  }

  var body: some View {
    let entry = V4SettingsEntry.selected(location, preferAppearance: false)
    page(entry)
      .formStyle(.grouped)
      .toggleStyle(V4SwitchToggleStyle())
      .environment(\.settingsV4, true)
      .environment(\.settingsPageTop, entry.features.isEmpty ? nil
        : AnyView(V4FeatureTopCard(root: root, entry: entry)))
      .navigationTitle(entry.title)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
      .toolbar { V4SettingsToolbar(root: root, entry: entry, width: detailWidth) }
  }

  @ViewBuilder private func page(_ entry: V4SettingsEntry) -> some View {
    switch entry {
    case .appearance: V4AppearancePage(prefs: prefs)
    case .connection:
      SettingsConnectionPreferences(root: root, isVisible: windowVisible,
        leading: AnyView(V4ConnectionTop(root: root)), trailing: AnyView(V4ConnectionBottom(root: root)))
    case .messages: V4MessagesPage()
    case .helper: HelperSettingsPage(model: .shared, prefs: prefs)
    default: shared(location.page)
    }
  }
}

struct V4FeatureTopCard: View {
  let root: ProductRoot
  let entry: V4SettingsEntry
  @ObservedObject private var prefs: ProductPreferences
  @ObservedObject private var service: ProductService
  @ObservedObject private var pairings: PairedDeviceStore

  init(root: ProductRoot, entry: V4SettingsEntry) {
    self.root = root; self.entry = entry; prefs = root.preferences; service = root.service; pairings = root.pairings
  }

  private var phoneName: String? { pairings.main?.name ?? (service.deviceName.isEmpty ? nil : service.deviceName) }

  var body: some View {
    HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
      Image(systemName: entry.systemImage).font(.title3).foregroundStyle(.secondary)
        .frame(width: 36, height: 36)
        .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(V4SettingsLook.iconTile))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
        ForEach(entry.features, id: \.rawValue) { feature in
          let mac = prefs.policy.permits(feature)
          let phone = V4FeatureLine.phone(connected: service.isConnected, policy: service.status?.policy, feature: feature)
          HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
              FeatureTitle(title: L10n.render("\(feature.title) 사용"), beta: feature.isBeta).font(.headline)
              Text(line(mac: mac, phone: phone)).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: RelayMetrics.Spacing.m)
            Toggle(L10n.render("\(feature.title) 사용"), isOn: Binding(get: { prefs.policy.permits(feature) },
              set: { prefs.set(feature, enabled: $0) }))
              .labelsHidden().toggleStyle(V4SwitchToggleStyle())
              .disabled(!prefs.isAuthority)
              .settingsSearchTarget(V4SettingsEntry.featureTarget(feature))
          }
        }
        if entry.features.count > 1 {
          Text(L10n.render("두 기기에서 모두 켜야 동작해요")).font(.callout).foregroundStyle(.secondary)
        }
      }
    }
    .padding(RelayMetrics.Spacing.l)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.card).fill(V4SettingsLook.cardFill))
    .foregroundStyle(Color.primary)
    .textCase(nil)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.render("\(entry.title) 기능 스위치"))
  }

  private func line(mac: Bool, phone: V4FeatureLine.Phone) -> String {
    let status = V4FeatureLine.status(mac: mac, phone: phone, phoneName: phoneName)
    return entry.features.count > 1 ? status : status + ". " + L10n.render("두 기기에서 모두 켜야 동작해요")
  }
}

enum V4SettingsLook {
  static let cardFill = Color(nsColor: .quaternarySystemFill)
  static let iconTile = Color(nsColor: RelayStatusColor.nsColor(light: 0xECECEC, dark: 0x343436))
  static let rowHeight: CGFloat = 40
}

struct V4MessagesPage: View {
  var body: some View {
    Form {
      SettingsPageTopSection()
      Section(L10n.render("문자")) {
        LabeledContent(L10n.render("받은 문자")) {
          Text(L10n.render("홈과 문자에서 보여요")).foregroundStyle(.secondary)
        }
        LabeledContent(L10n.render("Mac에서 보내기")) {
          Text(L10n.render("폰이 대신 보내요")).foregroundStyle(.secondary)
        }
      }
    }.formStyle(.grouped)
  }
}

struct V4ConnectionTop: View {
  let root: ProductRoot
  var body: some View {
    Section(L10n.render("이 폰")) {
      V4DeviceCardView(root: root).settingsSearchTarget("connection-status")
    }
  }
}

struct V4ConnectionBottom: View {
  let root: ProductRoot
  @ObservedObject private var prefs: ProductPreferences
  @ObservedObject private var service: ProductService
  @AppStorage("macFindEnabled") private var macFindEnabled = true
  @AppStorage("macFindSoundEnabled") private var macFindSoundEnabled = true
  @Environment(\.macScreenSharingFeature) private var macScreenSharing

  init(root: ProductRoot) { self.root = root; prefs = root.preferences; service = root.service }

  var body: some View {
    Section(L10n.render("기능")) {
      ForEach(V4SettingsEntry.allCases.filter { !$0.features.isEmpty }) { entry in
        Button { SettingsSelectionState.shared.select(entry.location) } label: {
          LabeledContent(entry.title) {
            Text(summary(entry)).foregroundStyle(.secondary).lineLimit(1)
          }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }.settingsSearchTarget(V4SettingsEntry.featureListTarget)
    Section {
      Toggle(L10n.render("폰에서 찾기 허용"), isOn: $macFindEnabled).disabled(!prefs.isAuthority)
      Toggle(L10n.render("찾기 알림 소리"), isOn: $macFindSoundEnabled).disabled(!prefs.isAuthority || !macFindEnabled)
    } header: {
      Text(L10n.render("폰이 이 Mac에 할 수 있는 일"))
    } footer: {
      Text(L10n.render("Mac의 알림과 집중 모드 설정을 따라요.")).font(.callout).foregroundStyle(.secondary)
    }.settingsSearchTarget("mac-find")
    if !root.isPhone, MacScreenViewing.offered, let macScreenSharing {
      MacScreenSharingSettings(root: root, feature: macScreenSharing).settingsSearchTarget("mac-screen-sharing")
    }
    MacMediaPermissionSection(enabled: prefs.isAuthority, controller: root.macControlServices.media)
      .settingsSearchTarget("mac-media-control")
    if prefs.policy.developer {
      MacNotificationPermissionSection(enabled: prefs.isAuthority, pairings: root.pairings,
        controller: root.macControlServices.notifications.controller, producer: root.localStatusNotifications,
        operationalProducer: root.operationalStatusProducer, bannerSource: root.macControlServices.notifications.bannerSource)
    }
    if !root.isPhone {
      PermissionRequestSettings(inbox: root.macPermissionRequests, outgoing: root.phonePermissionRequests,
        pairings: root.pairings, service: root.service, enabled: prefs.isAuthority)
    }
  }

  private func summary(_ entry: V4SettingsEntry) -> String {
    let lines = entry.features.map { feature in
      (mac: prefs.policy.permits(feature),
       phone: V4FeatureLine.phone(connected: service.isConnected, policy: service.status?.policy, feature: feature))
    }
    if lines.count == 1, let line = lines.first { return V4FeatureLine.text(mac: line.0, phone: line.1) }
    return V4FeatureLine.summary(lines)
  }
}

struct V4AppearancePage: View {
  @ObservedObject var prefs: ProductPreferences

  var body: some View {
    Form {
      Section(L10n.render("화면 모드")) {
        LabeledContent(L10n.render("밝게, 어둡게")) {
          Picker(L10n.render("화면 모드"), selection: Binding(get: { prefs.policy.appearance }, set: { prefs.setAppearance($0) })) {
            Text(L10n.render("시스템")).tag("system")
            Text(L10n.render("밝게")).tag("light")
            Text(L10n.render("어둡게")).tag("dark")
          }
          .labelsHidden().pickerStyle(.segmented).fixedSize()
          .disabled(!prefs.isAuthority)
        }
        .settingsSearchTarget("appearance")
      }
      Section(L10n.render("강조 색")) {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
          ForEach(V4AppearanceChoices.accents(current: prefs.policy.accentColor), id: \.self) { color in
            let selected = prefs.policy.accentColor == color
            Button { prefs.setAccentColor(color) } label: {
              VStack(spacing: RelayMetrics.Spacing.xs) {
                V4AccentSwatch(color: color)
                  .overlay(Circle().stroke(selected ? Color.primary : Color.secondary.opacity(0.35), lineWidth: selected ? 2 : 1).padding(-4))
                Text(color.title).font(.callout).fontWeight(selected ? .bold : .regular).lineLimit(1).fixedSize()
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!prefs.isAuthority)
            .accessibilityLabel(color.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
          Spacer(minLength: 0)
        }
        .padding(.vertical, RelayMetrics.Spacing.m)
        .settingsSearchTarget("accent")
        SettingsExplanation(title: L10n.render("시스템을 고르면 macOS 설정의 강조 색을 따라요"), detail: "")
      }
      Section(L10n.render("미리 보기")) {
        V4AppearancePreview(prefs: prefs)
      }
      MediaCardSettingsSection()
    }
    .formStyle(.grouped)
  }
}

enum V4AppearanceChoices {
  static let offered: [ProductAccentColor] = [.system, .blue, .purple, .pink, .red, .orange, .green, .teal]
  static func accents(current: ProductAccentColor) -> [ProductAccentColor] {
    offered.contains(current) ? offered : offered + [current]
  }
}

struct V4AccentSwatch: View {
  let color: ProductAccentColor
  var body: some View {
    Group {
      if color == .system {
        Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
      } else {
        Circle().fill(color.color)
      }
    }
    .frame(width: 28, height: 28)
  }
}

struct V4AppearancePreview: View {
  @ObservedObject var prefs: ProductPreferences
  @Environment(\.colorScheme) private var windowScheme

  private var scheme: ColorScheme? {
    switch prefs.policy.appearance {
    case "light": .light
    case "dark": .dark
    default: nil
    }
  }

  var body: some View {
    let fill = V4MacColors.fill(prefs.policy.accentColor)
    HStack(spacing: RelayMetrics.Spacing.l) {
      Text(L10n.render("폰 화면 열기")).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
        .padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.m)
        .background(Capsule().fill(fill))
      Toggle("", isOn: .constant(true)).labelsHidden().toggleStyle(V4SwitchToggleStyle()).tint(fill).allowsHitTesting(false)
      Text(L10n.render("선택됨")).font(.callout.weight(.semibold)).foregroundStyle(fill)
        .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
        .background(Capsule().fill(fill.opacity(0.14)))
      Label(L10n.render("알림"), systemImage: "bell").font(.callout).foregroundStyle(fill)
        .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
        .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).fill(fill.opacity(0.14)))
      Spacer(minLength: 0)
    }
    .padding(.vertical, RelayMetrics.Spacing.m)
    .environment(\.colorScheme, scheme ?? windowScheme)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.render("모양 미리 보기"))
  }
}
