import AndroidRelayCore
import SwiftUI

struct MirrorToolbarSettings: View {
  @ObservedObject private var model: MirrorToolbarModel
  @ObservedObject private var chrome: MirrorChromeModel
  @ObservedObject private var controls: RelayControlSurfaceModel
  @AccessibilityFocusState private var focused: MirrorToolbarItem?

  private let hub: RelayUIControlsHub

  init(hub: RelayUIControlsHub) { self.hub = hub; model = hub.toolbar; chrome = hub.chrome; controls = hub.controls }


  var body: some View {
    MirrorChromeLookSettings(hub: hub)
    Section(L10n.render("화면 도구 막대")) {
      if let note = Self.unusedNote(chrome.settings.style) {
        SettingsAdaptiveRow {
          SettingsExplanation(title: note.title, detail: note.detail)
        } trailing: {
          Button(L10n.render("화면 창 모양 보기")) {
            SettingsSelectionState.shared.select(SettingsLocation(page: .screen, itemID: "mirror-chrome"))
          }
        }
      }
      ForEach(MirrorToolbarSide.allCases, id: \.self) { side in
        sideRows(side)
      }
      hiddenRows
      if let rejection = model.rejection {
        Text(Self.message(rejection)).font(.caption).foregroundStyle(RelayStatusColor.warning)
      }
      Button(L10n.render("기본값 복원")) { model.reset() }
        .help(L10n.render("도구 모음 버튼을 처음 상태로 되돌려요.")).settingsTrailing()
    }.settingsSearchTarget("mirror-toolbar")
  }

  @ViewBuilder private func sideRows(_ side: MirrorToolbarSide) -> some View {
    let entries = model.layout.entries(on: side)
    Text(MirrorChromePresentation.groupTitle(side, placement: chrome.settings.style == .toolbar ? chrome.settings.placement : .top))
      .font(.subheadline.weight(.semibold))
      .accessibilityAddTraits(.isHeader)
    if entries.isEmpty {
      Text(L10n.render("버튼 없음")).font(.caption).foregroundStyle(.secondary)
    }
    ForEach(entries, id: \.item) { entry in row(entry, count: entries.count) }
  }

  private func row(_ entry: MirrorToolbarEntry, count: Int) -> some View {
    let item = entry.item
    let title = RelayControlPresentation.title(item)
    let position = model.layout.entries(on: entry.side).firstIndex { $0.item == item } ?? 0
    return HStack(spacing: RelayMetrics.Spacing.m) {
      Label(title, systemImage: RelayControlPresentation.symbol(item))
      if let note = unavailableNote(item) { Text(note).font(.caption).foregroundStyle(.secondary) }
      Spacer(minLength: RelayMetrics.Spacing.s)
      Button { model.move(item, by: -1); focused = item } label: { Image(systemName: "chevron.up") }
        .disabled(position == 0).help(L10n.render("앞으로 이동") + ", " + title)
        .accessibilityLabel(L10n.render("\(title) 앞으로 이동"))
      Button { model.move(item, by: 1); focused = item } label: { Image(systemName: "chevron.down") }
        .disabled(position + 1 >= count).help(L10n.render("뒤로 이동") + ", " + title)
        .accessibilityLabel(L10n.render("\(title) 뒤로 이동"))
      Button { model.place(item, on: entry.side == .left ? .right : .left); focused = item } label: {
        Image(systemName: entry.side == .left ? "arrow.right.to.line" : "arrow.left.to.line")
      }
        .help(entry.side == .left ? L10n.render("오른쪽으로 옮기기") : L10n.render("왼쪽으로 옮기기"))
        .accessibilityLabel(entry.side == .left ? L10n.render("\(title) 오른쪽으로 옮기기") : L10n.render("\(title) 왼쪽으로 옮기기"))
      Button { model.remove(item) } label: { Image(systemName: "minus.circle") }
        .disabled(item.isRequired).help(L10n.render("제거") + ", " + title)
        .accessibilityLabel(L10n.render("\(title) 제거"))
    }
    .buttonStyle(.borderless).controlSize(.small)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(title)
    .accessibilityFocused($focused, equals: item)
  }

  @ViewBuilder private var hiddenRows: some View {
    let hidden = model.layout.hiddenItems
    Text(L10n.render("숨긴 버튼")).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
    if hidden.isEmpty { Text(L10n.render("숨긴 버튼 없음")).font(.caption).foregroundStyle(.secondary) }
    ForEach(hidden, id: \.self) { item in
      let title = RelayControlPresentation.title(item)
      HStack(spacing: RelayMetrics.Spacing.m) {
        Label(title, systemImage: RelayControlPresentation.symbol(item))
        if let note = unavailableNote(item) { Text(note).font(.caption).foregroundStyle(.secondary) }
        Spacer(minLength: RelayMetrics.Spacing.s)
        ForEach(MirrorToolbarSide.allCases, id: \.self) { side in
          Button(L10n.render("\(RelayControlPresentation.title(side))에 추가")) { model.add(item, side: side); focused = item }
            .accessibilityLabel(L10n.render("\(title) \(RelayControlPresentation.title(side))에 추가"))
        }
      }.buttonStyle(.borderless).controlSize(.small)
    }
  }

  private func unavailableNote(_ item: MirrorToolbarItem) -> String? {
    let states = item.commands.map { controls.state(of: $0).availability }
    guard !states.isEmpty, states.allSatisfy({ $0 == .unsupported }) else { return nil }
    return RelayControlPresentation.message(.unsupported)
  }

  static func unusedNote(_ style: MirrorChromeStyle) -> (title: String, detail: String)? {
    switch style {
    case .toolbar, .edge: nil
    case .v4: (L10n.render("V4 기본 모양은 이 버튼 구성을 쓰지 않아요"),
               L10n.render("V4 기본 창의 버튼은 위 ‘화면 창 모양’에서 바꿔요. 이 구성은 도구 막대나 가장자리 막대 모양에서 쓰여요."))
    case .deviceFrame: (L10n.render("폰 모양은 이 버튼 구성을 쓰지 않아요"),
               L10n.render("폰 모양 창은 테두리의 탐색 버튼과 옆면 버튼을 써요. 이 구성은 도구 막대나 가장자리 막대 모양에서 쓰여요."))
    }
  }

  private static func message(_ error: MirrorToolbarEditError) -> String {
    switch error {
    case .duplicate: L10n.render("이미 도구 모음에 있는 버튼이에요.")
    case .required: L10n.render("‘더 보기’는 설정에 필요해서 숨길 수 없어요.")
    case .notPresent: L10n.render("도구 모음에 없는 버튼이에요.")
    }
  }
}

extension MirrorToolbarSide: CaseIterable { public static let allCases: [MirrorToolbarSide] = [.left, .right] }
