import AndroidRelayCore
import SwiftUI

struct MirrorToolbarSettings: View {
    @ObservedObject private var model: MirrorToolbarModel
    @ObservedObject private var chrome: MirrorChromeModel
    @ObservedObject private var controls: RelayControlSurfaceModel
    @AccessibilityFocusState private var focused: MirrorToolbarItem?

    private let hub: RelayUIControlsHub

    private let developer: Bool

    init(hub: RelayUIControlsHub, developer: Bool) {
        self.developer = developer
        self.hub = hub
        model = hub.toolbar
        chrome = hub.chrome
        controls = hub.controls
    }

    var body: some View {
        MirrorChromeLookSettings(hub: hub)
        if Self.usesToolbar(chrome.settings.style) {
            Section(L10n.render("화면 도구 막대")) {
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
    }

    static func usesToolbar(_ style: MirrorChromeStyle) -> Bool { style == .toolbar || style == .edge }

    @ViewBuilder private func sideRows(_ side: MirrorToolbarSide) -> some View {
        let entries = model.layout.entries(on: side).filter { developer || unavailableNote($0.item) == nil }
        if !entries.isEmpty {
            Text(
                MirrorChromePresentation.groupTitle(
                    side, placement: chrome.settings.style == .toolbar ? chrome.settings.placement : .top)
            )
            .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(Array(entries.enumerated()), id: \.element.item) { index, entry in
                row(entry, index: index, entries: entries)
            }
        }
    }

    private func row(_ entry: MirrorToolbarEntry, index: Int, entries: [MirrorToolbarEntry]) -> some View {
        let item = entry.item
        let title = RelayControlPresentation.title(item)
        return HStack(spacing: RelayMetrics.Spacing.m) {
            Label(title, systemImage: RelayControlPresentation.symbol(item))
            if developer, let note = unavailableNote(item) { Text(note).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: RelayMetrics.Spacing.s)
            Button {
                model.swap(item, with: entries[index - 1].item)
                focused = item
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0).help(L10n.render("앞으로 이동") + ", " + title)
            .accessibilityLabel(L10n.render("\(title) 앞으로 이동"))
            Button {
                model.swap(item, with: entries[index + 1].item)
                focused = item
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index + 1 >= entries.count).help(L10n.render("뒤로 이동") + ", " + title)
            .accessibilityLabel(L10n.render("\(title) 뒤로 이동"))
            Button {
                model.place(item, on: entry.side == .left ? .right : .left)
                focused = item
            } label: {
                Image(systemName: entry.side == .left ? "arrow.right.to.line" : "arrow.left.to.line")
            }
            .help(entry.side == .left ? L10n.render("오른쪽으로 옮기기") : L10n.render("왼쪽으로 옮기기"))
            .accessibilityLabel(
                entry.side == .left ? L10n.render("\(title) 오른쪽으로 옮기기") : L10n.render("\(title) 왼쪽으로 옮기기"))
            Button {
                model.remove(item)
            } label: {
                Image(systemName: "minus.circle")
            }
            .disabled(item.isRequired).help(L10n.render("제거") + ", " + title)
            .accessibilityLabel(L10n.render("\(title) 제거"))
        }
        .buttonStyle(.borderless).controlSize(.small)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityFocused($focused, equals: item)
    }

    @ViewBuilder private var hiddenRows: some View {
        let hidden = model.layout.hiddenItems.filter { developer || unavailableNote($0) == nil }
        if !hidden.isEmpty {
            Text(L10n.render("숨긴 버튼")).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        }
        ForEach(hidden, id: \.self) { item in
            let title = RelayControlPresentation.title(item)
            HStack(spacing: RelayMetrics.Spacing.m) {
                Label(title, systemImage: RelayControlPresentation.symbol(item))
                if developer, let note = unavailableNote(item) { Text(note).font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: RelayMetrics.Spacing.s)
                ForEach(MirrorToolbarSide.allCases, id: \.self) { side in
                    Button(L10n.render("\(RelayControlPresentation.title(side))에 추가")) {
                        model.add(item, side: side)
                        focused = item
                    }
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

    private static func message(_ error: MirrorToolbarEditError) -> String {
        switch error {
        case .duplicate: L10n.render("이미 도구 모음에 있는 버튼이에요.")
        case .required: L10n.render("‘더 보기’는 설정에 필요해서 숨길 수 없어요.")
        case .notPresent: L10n.render("도구 모음에 없는 버튼이에요.")
        }
    }
}

extension MirrorToolbarSide: CaseIterable { public static let allCases: [MirrorToolbarSide] = [.left, .right] }
