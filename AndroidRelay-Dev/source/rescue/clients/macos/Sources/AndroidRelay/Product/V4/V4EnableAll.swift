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
    flow = root.enableAll; pairings = root.pairings; owner = EnableAllResultOwner.for(root)
    self.alignment = alignment; self.showsStatusFailure = showsStatusFailure
  }

  var body: some View {
    let shown = V4EnableAllShown.make(phase: flow.phase, owner: owner.owner, current: EnableAllFlow.selection(pairings.main))
    VStack(alignment: alignment, spacing: RelayMetrics.Spacing.xs) {
      HStack(spacing: RelayMetrics.Spacing.m) {
        if shown.canContinue {
          Button(V4EnableAllWords.continueTitle(shown)) { Task { await flow.run(continuing: true) } }
        }
        Button(shown.running ? L10n.render("진행 중") : L10n.render("모두 켜고 권한 요청")) { Task { await flow.run() } }
          .buttonStyle(.borderedProminent)
          .disabled(flow.running)
          .help(L10n.render("이 폰의 기능을 모두 켜고, 빠진 권한을 차례로 요청해요"))
      }
      if let progress = EnableAllFlow.progress(shown.phase) {
        HStack(spacing: RelayMetrics.Spacing.xs) {
          ProgressView().controlSize(.small)
          Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
      } else if showsStatusFailure, let failure = shown.statusUnavailable {
        Text(V4EnableAllWords.unavailable(failure)).font(.callout).foregroundStyle(RelayStatusColor.warning).lineLimit(3)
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
  private struct Held { weak var flow: EnableAllFlow?; let owner: EnableAllResultOwner }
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

  static func held(for flow: EnableAllFlow, current: @escaping @MainActor () -> EnableAllFlow.Selection?) -> EnableAllResultOwner {
    owners = owners.filter { $0.value.flow != nil }
    if let held = owners[ObjectIdentifier(flow)], held.flow === flow { return held.owner }
    let made = EnableAllResultOwner(flow: flow, current: current)
    owners[ObjectIdentifier(flow)] = Held(flow: flow, owner: made)
    return made
  }
}

struct V4EnableAllShown: Equatable {
  let phase: EnableAllFlow.Phase

  static func make(phase: EnableAllFlow.Phase, owner: EnableAllFlow.Selection?, current: EnableAllFlow.Selection?) -> Self {
    if case .idle = phase { return Self(phase: .idle) }
    guard let owner, owner == current else { return Self(phase: .idle) }
    return Self(phase: phase)
  }

  var running: Bool { switch phase { case .enabling, .asking: true; default: false } }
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
  let width: CGFloat

  var body: some ToolbarContent {
    let features = V4SettingsStatusItem.showsFeatures(entry)
    if #available(macOS 26.0, *) {
      ToolbarItem(placement: .navigation) { V4SettingsTitleItem(root: root, entry: entry) }
        .sharedBackgroundVisibility(.hidden)
      ToolbarSpacer(.flexible)
      ToolbarItem(placement: .primaryAction) { V4SettingsStatusItem(root: root, entry: entry, width: width) }
        .sharedBackgroundVisibility(.hidden)
      if features {
        ToolbarItem(placement: .primaryAction) { V4SettingsEnableAllButtons(root: root) }
          .sharedBackgroundVisibility(.hidden)
      }
      ToolbarItem(placement: .primaryAction) { HelperOpenButton(root: root, origin: .settings) }
    } else {
      ToolbarItem(placement: .navigation) { V4SettingsTitleItem(root: root, entry: entry) }
      ToolbarItem(placement: .primaryAction) { V4SettingsStatusItem(root: root, entry: entry, width: width) }
      if features {
        ToolbarItem(placement: .primaryAction) { V4SettingsEnableAllButtons(root: root) }
      }
      ToolbarItem(placement: .primaryAction) { HelperOpenButton(root: root, origin: .settings) }
    }
  }
}

struct V4SettingsEnableAllButtons: View {
  @ObservedObject var flow: EnableAllFlow
  @ObservedObject var prefs: ProductPreferences
  @ObservedObject private var pairings: PairedDeviceStore
  @ObservedObject private var owner: EnableAllResultOwner

  init(root: ProductRoot) {
    flow = root.enableAll; prefs = root.preferences; pairings = root.pairings; owner = EnableAllResultOwner.for(root)
  }

  var body: some View {
    let shown = V4EnableAllShown.make(phase: flow.phase, owner: owner.owner, current: EnableAllFlow.selection(pairings.main))
    HStack(spacing: RelayMetrics.Spacing.m) {
      if shown.canContinue {
        Button(V4EnableAllWords.continueTitle(shown)) { Task { await flow.run(continuing: true) } }
          .buttonStyle(V4TitleBarButtonStyle(fill: Color.primary.opacity(0.08), text: .primary))
      }
      Button(shown.running ? L10n.render("진행 중") : L10n.render("모두 켜고 권한 요청")) { Task { await flow.run() } }
        .buttonStyle(V4TitleBarButtonStyle(fill: V4MacColors.fill(prefs.policy.accentColor),
          text: V4MacColors.onFill(prefs.policy.accentColor)))
        .disabled(flow.running)
        .help(L10n.render("이 폰의 기능을 모두 켜고, 빠진 권한을 차례로 요청해요"))
    }
    .padding(.trailing, RelayMetrics.Spacing.m)
  }
}

struct V4TitleBarButtonStyle: ButtonStyle {
  let fill: Color
  let text: Color
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
      .foregroundStyle(text)
      .padding(.horizontal, 12).frame(height: 24)
      .background(Capsule().fill(fill))
      .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
      .contentShape(Capsule())
  }
}

struct V4SettingsTitleItem: View {
  let root: ProductRoot
  let entry: V4SettingsEntry
  @ObservedObject private var prefs: ProductPreferences

  init(root: ProductRoot, entry: V4SettingsEntry) { self.root = root; self.entry = entry; prefs = root.preferences }

  var body: some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
      Image(systemName: entry.systemImage).font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(V4SettingsLook.iconTile))
        .accessibilityHidden(true)
      Text(entry.title).font(.title3.weight(.bold)).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
    }
    .padding(.leading, RelayMetrics.Spacing.m)
    .help(entry.subtitle)
    .accessibilityElement(children: .combine)
  }
}

struct V4SettingsStatusItem: View {
  let root: ProductRoot
  let entry: V4SettingsEntry
  let width: CGFloat
  @ObservedObject private var prefs: ProductPreferences
  @ObservedObject private var service: ProductService
  @ObservedObject private var pairings: PairedDeviceStore
  @ObservedObject private var flow: EnableAllFlow
  @ObservedObject private var notifications: RelayUserNotifications

  init(root: ProductRoot, entry: V4SettingsEntry, width: CGFloat) {
    self.root = root; self.entry = entry; self.width = width
    prefs = root.preferences; service = root.service; pairings = root.pairings; flow = root.enableAll
    notifications = root.localStatusNotifications
  }

  static func showsFeatures(_ entry: V4SettingsEntry) -> Bool { entry.group == .features || entry == .connection }
  static let chipMinimumWidth: CGFloat = 600

  var body: some View {
    let features = Self.showsFeatures(entry)
    HStack(spacing: RelayMetrics.Spacing.m) {
      if !features || width == 0 || width >= Self.chipMinimumWidth { phoneChip }
      if features { status }
    }
    .padding(.trailing, RelayMetrics.Spacing.m)
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private var status: some View {
    let count = EnableAllFlow.count(prefs: prefs, service: service,
      macNotificationsReady: notifications.authorization == .enabled)
    let countLine = L10n.render("기능 \(count.total)개 중 \(count.on)개 켜짐")
    let shown = V4EnableAllShown.make(phase: flow.phase, owner: EnableAllResultOwner.for(root).owner,
      current: EnableAllFlow.selection(pairings.main))
    if let failure = shown.statusUnavailable {
      Label(V4EnableAllWords.unavailable(failure), systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon)
        .font(.callout).foregroundStyle(RelayStatusColor.warning).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: 240).help(V4EnableAllWords.unavailable(failure))
    } else if let progress = EnableAllFlow.progress(shown.phase) {
      HStack(spacing: RelayMetrics.Spacing.xs) {
        ProgressView().controlSize(.small)
        Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
      }
      .frame(maxWidth: 220).help(progress)
    } else if case .done(let result) = shown.phase, result.canContinue {
      Text(V4EnableAllWords.line(result)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: 220).help(V4EnableAllWords.line(result))
    } else {
      Text(countLine).font(.callout.weight(.semibold))
        .foregroundStyle(count.on == count.total ? RelayStatusColor.success : Color.secondary)
        .lineLimit(1).fixedSize()
    }
  }

  private var phoneChip: some View {
    let name = pairings.main?.name ?? (service.deviceName.isEmpty ? L10n.render("폰") : service.deviceName)
    let symbol = service.isConnected ? MirrorLinkPath.current(service).symbolName : "iphone.slash"
    return Label(name, systemImage: symbol).labelStyle(.titleAndIcon).font(.callout).lineLimit(1)
      .foregroundStyle(service.isConnected ? Color.primary : Color.secondary)
      .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
      .background(Capsule().fill(Color.primary.opacity(0.06)))
      .help(service.isConnected ? MirrorLinkPath.current(service).connectedSentence : L10n.render("연결 안 됨"))
      .fixedSize()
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
    self.root = root; prefs = root.preferences; service = root.service; flow = root.enableAll
    pairings = root.pairings; owner = EnableAllResultOwner.for(root); notifications = root.localStatusNotifications
  }

  var body: some View {
    let count = EnableAllFlow.count(prefs: prefs, service: service,
      macNotificationsReady: notifications.authorization == .enabled)
    let shown = V4EnableAllShown.make(phase: flow.phase, owner: owner.owner, current: EnableAllFlow.selection(pairings.main))
    let failure = shown.statusUnavailable
    if count.on < count.total || shown.running || failure != nil {
      HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
        Image(systemName: failure == nil ? "checklist" : "exclamationmark.triangle")
          .foregroundStyle(failure == nil ? Color.accentColor : RelayStatusColor.warning).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
          Text(L10n.render("확인 필요")).font(.headline)
          if let failure {
            Text(V4EnableAllWords.unavailable(failure)).font(.callout).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            Text(L10n.render("기능 \(count.total)개 중 \(count.on)개 켜짐")).font(.callout).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: RelayMetrics.Spacing.m)
        V4EnableAllControl(root: root, showsStatusFailure: false)
      }
      .padding(RelayMetrics.Spacing.l)
      .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(V4SettingsLook.cardFill))
    }
  }
}

enum V4EnableAllWords {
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
    let failed = result.phoneEnableFailures.map(\.title).sorted()
    guard let first = failed.first else { return result.line }
    let names = failed.count == 1 ? first : L10n.render("\(first) 외 \(failed.count - 1)개")
    return result.line + ", " + L10n.render("폰에서 \(names) 기능을 켜지 못했어요")
  }
}
