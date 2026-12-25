import AndroidRelayCore
import SwiftUI

struct MirrorChromeLookSettings: View {
    @ObservedObject private var model: MirrorChromeModel

    init(hub: RelayUIControlsHub) { model = hub.chrome }

    private var settings: MirrorChromeSettings { model.settings }
    @Environment(\.settingsV4) private var v4Window

    var body: some View {
        if v4Window { v4Sections } else { classic }
    }

    @ViewBuilder private var v4Sections: some View {
        Section {
            LabeledContent(L10n.render("모양|window")) {
                Picker(L10n.render("화면 창 모양"), selection: Binding(get: { settings.style }, set: { model.setStyle($0) }))
                {
                    ForEach([MirrorChromeStyle.v4, .toolbar, .edge, .deviceFrame], id: \.self) {
                        Text(MirrorChromePresentation.title($0)).tag($0)
                    }
                }.labelsHidden().fixedSize()
                    .help(MirrorChromePresentation.detail(settings.style))
            }.settingsSegmentedPicker()
            switch settings.style {
            case .toolbar: toolbarRows
            case .edge: edgeRows
            case .deviceFrame: deviceRows
            case .v4: EmptyView()
            }
            if settings.style != .v4 { drawerPicker }
        } header: {
            Text(L10n.render("화면 창 모양"))
        }.settingsSearchTarget("mirror-chrome")
        if settings.style == .v4 { MirrorV4LookSections(model: model, drawer: drawerPicker) }
        Section {
            LabeledContent(L10n.render("화면 창 설정")) {
                Button(L10n.render("기본값 복원")) { model.reset() }
                    .help(L10n.render("창 모양을 처음 상태로 되돌려요. 버튼 구성은 그대로예요."))
            }
        }
    }

    private var drawerPicker: some View {
        Picker(
            L10n.render("사이드 패널 위치"), selection: Binding(get: { settings.drawerSide }, set: { model.setDrawerSide($0) })
        ) {
            ForEach(MirrorDrawerSide.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.settingsPopUp().help(L10n.render("자동은 오른쪽에 도구 막대가 있을 때 서랍을 왼쪽에 열어요."))
    }

    private var classic: some View {
        Section {
            Picker(L10n.render("모양"), selection: Binding(get: { settings.style }, set: { model.setStyle($0) })) {
                ForEach(MirrorChromeStyle.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
            }.pickerStyle(.segmented)
            Text(MirrorChromePresentation.detail(settings.style)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch settings.style {
            case .toolbar: toolbarRows
            case .edge: edgeRows
            case .deviceFrame: deviceRows
            case .v4: MirrorV4LookRows(model: model)
            }
            Picker(
                L10n.render("사이드 패널 위치"),
                selection: Binding(get: { settings.drawerSide }, set: { model.setDrawerSide($0) })
            ) {
                ForEach(MirrorDrawerSide.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
            }.settingsPopUp().help(L10n.render("자동은 오른쪽에 도구 막대가 있을 때 서랍을 왼쪽에 열어요."))
            Button(L10n.render("기본값 복원")) { model.reset() }
                .help(L10n.render("창 모양을 처음 상태로 되돌려요. 버튼 구성은 그대로예요.")).settingsTrailing()
        } header: {
            Text(L10n.render("화면 창 모양"))
        }.settingsSearchTarget("mirror-chrome")
    }

    @ViewBuilder private var toolbarRows: some View {
        placementPicker(
            L10n.render("도구 막대 위치"), selection: Binding(get: { settings.placement }, set: { model.setPlacement($0) }))
        Toggle(
            L10n.render("가로 화면은 따로 정하기"),
            isOn: Binding(
                get: { settings.landscapePlacement != nil }, set: { model.setSeparateLandscape($0) }))
        if let landscape = settings.landscapePlacement {
            placementPicker(
                L10n.render("가로 화면 위치"),
                selection: Binding(get: { landscape }, set: { model.setLandscapePlacement($0) }))
        }
        Text(L10n.render("창이 좁으면 버튼 일부가 ‘더 보기’ 메뉴로 옮겨져요."))
            .font(.caption).foregroundStyle(.secondary)
    }

    private func placementPicker(_ title: String, selection: Binding<MirrorToolbarPlacement>) -> some View {
        Picker(title, selection: selection) {
            ForEach(MirrorToolbarPlacement.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.settingsPopUp()
    }

    @ViewBuilder private var edgeRows: some View {
        Toggle(
            L10n.render("평소에 숨기기"),
            isOn: Binding(get: { settings.edgeBar.autoHide }, set: { model.setEdgeAutoHide($0) }))
        Picker(L10n.render("펼칠 가장자리"), selection: Binding(get: { settings.edgeBar.edge }, set: { model.setEdge($0) })) {
            ForEach(MirrorEdgeBarEdge.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.settingsPopUp()
        Picker(
            L10n.render("펼치기 전 기다리는 시간"),
            selection: Binding(
                get: {
                    MirrorChromePresentation.delayChoices.min {
                        abs($0 - settings.edgeBar.delay) < abs($1 - settings.edgeBar.delay)
                    } ?? 0.2
                },
                set: { model.setEdgeDelay($0) })
        ) {
            ForEach(MirrorChromePresentation.delayChoices, id: \.self) {
                Text(L10n.render("\(String(format: "%g", $0))초")).tag($0)
            }
        }.settingsPopUp().disabled(!settings.edgeBar.autoHide)
        Text(L10n.render("창에서 Command K를 누르면 모든 명령을 검색해서 실행할 수 있어요."))
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var deviceRows: some View {
        Picker(
            L10n.render("탐색 버튼"),
            selection: Binding(get: { settings.deviceFrame.navigation }, set: { model.setNavigation($0) })
        ) {
            ForEach(MirrorDeviceNavigation.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.settingsPopUp()
        Toggle(
            L10n.render("옆면 버튼"),
            isOn: Binding(get: { settings.deviceFrame.sideButtons }, set: { model.setSideButtons($0) }))
        Picker(
            L10n.render("카메라 구멍"),
            selection: Binding(get: { settings.deviceFrame.camera }, set: { model.setCamera($0) })
        ) {
            ForEach(MirrorCameraHole.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.settingsPopUp()
        Picker(
            L10n.render("테두리 색"), selection: Binding(get: { settings.deviceFrame.bezel }, set: { model.setBezel($0) })
        ) {
            ForEach(MirrorBezelColor.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.settingsPopUp()
        Text(L10n.render("옆면 버튼은 전원, 음량 올리기, 음량 내리기예요. 탐색 버튼은 뒤로, 홈, 최근 앱 동작을 보내요."))
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct MirrorV4LookRows: View {
    @ObservedObject var model: MirrorChromeModel
    @State private var customizing = false

    private var look: MirrorV4Look { model.settings.v4 }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(MirrorChromePresentation.title(MirrorV4Look.Bar.title)).font(.headline)
            ForEach(look.title, id: \.item) { entry in
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Toggle(
                        name(.title, entry.item),
                        isOn: Binding(get: { entry.shown }, set: { model.setV4Shown(.title, entry.item, $0) })
                    )
                    .settingsSwitch()
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    modePicker(.title, entry)
                }
            }
            Text(L10n.render("FPS를 켜면 연결 표시 옆에 지금 화면의 초당 화면 수를 보여 줘요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .settingsSearchTarget("mirror-v4-title")
        Picker(L10n.render("위 막대 버튼 폭"), selection: Binding(get: { look.top }, set: { model.setV4TopWidth($0) })) {
            ForEach(MirrorV4Look.Width.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.pickerStyle(.segmented)
        Picker(L10n.render("아래 줄 버튼 폭"), selection: Binding(get: { look.bottom }, set: { model.setV4BottomWidth($0) }))
        {
            ForEach(MirrorV4Look.Width.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }.pickerStyle(.segmented)
        Toggle(L10n.render("⌘K 안내"), isOn: Binding(get: { look.hint }, set: { model.setV4Hint($0) }))
        Button(L10n.render("막대 꾸미기")) { customizing = true }
            .help(L10n.render("버튼마다 보이기, 아이콘과 글자, 이름, 순서를 정해요."))
            .sheet(isPresented: $customizing) { MirrorV4CustomizeSheet(model: model) }
        Text(L10n.render("창이 좁으면 이름이 먼저 줄고, 그다음 덜 쓰는 버튼이 ⋮ 메뉴로 옮겨져요. 가리기와 ⋮는 늘 보여요."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func name(_ bar: MirrorV4Look.Bar, _ item: String) -> String {
        model.settings.v4Labels[MirrorV4Look.labelKey(bar, item)] ?? MirrorChromePresentation.v4Title(bar, item)
    }

    private func modePicker(_ bar: MirrorV4Look.Bar, _ entry: MirrorV4Look.Entry) -> some View {
        Picker(
            L10n.render("표시 방식"), selection: Binding(get: { entry.mode }, set: { model.setV4Mode(bar, entry.item, $0) })
        ) {
            ForEach(MirrorV4Look.Mode.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }
        .labelsHidden().fixedSize()
        .accessibilityLabel(L10n.render("\(name(bar, entry.item)) 표시 방식"))
    }
}

struct MirrorV4LookSections<Drawer: View>: View {
    @ObservedObject var model: MirrorChromeModel
    let drawer: Drawer
    @State private var customizing = false

    private var look: MirrorV4Look { model.settings.v4 }

    var body: some View {
        Section {
            ForEach(look.title, id: \.item) { entry in
                LabeledContent(name(.title, entry.item)) {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        if entry.shown { modePicker(.title, entry) }
                        Toggle(
                            name(.title, entry.item),
                            isOn: Binding(get: { entry.shown }, set: { model.setV4Shown(.title, entry.item, $0) })
                        )
                        .labelsHidden().settingsSwitch()
                    }
                }
            }
        } header: {
            Text(MirrorChromePresentation.title(MirrorV4Look.Bar.title))
        }
        .settingsSearchTarget("mirror-v4-title")
        Section(L10n.render("버튼 폭")) {
            widthPicker(L10n.render("위 막대"), selection: Binding(get: { look.top }, set: { model.setV4TopWidth($0) }))
            widthPicker(
                L10n.render("아래 줄"), selection: Binding(get: { look.bottom }, set: { model.setV4BottomWidth($0) }))
        }
        Section {
            LabeledContent(L10n.render("도구 버튼")) {
                Button(L10n.render("편집")) { customizing = true }
                    .help(L10n.render("버튼마다 보이기, 아이콘과 글자, 이름, 순서를 정해요."))
                    .sheet(isPresented: $customizing) { MirrorV4CustomizeSheet(model: model) }
            }
            drawer
            Toggle(L10n.render("⌘K 단축키 표시"), isOn: Binding(get: { look.hint }, set: { model.setV4Hint($0) }))
                .settingsSwitch()
        } header: {
            Text(L10n.render("버튼과 패널"))
        }
    }

    private func widthPicker(_ title: String, selection: Binding<MirrorV4Look.Width>) -> some View {
        LabeledContent(title) {
            Picker(title, selection: selection) {
                ForEach(MirrorV4Look.Width.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        }
    }

    private func name(_ bar: MirrorV4Look.Bar, _ item: String) -> String {
        model.settings.v4Labels[MirrorV4Look.labelKey(bar, item)] ?? MirrorChromePresentation.v4Title(bar, item)
    }

    private func modePicker(_ bar: MirrorV4Look.Bar, _ entry: MirrorV4Look.Entry) -> some View {
        Picker(
            L10n.render("표시 방식"), selection: Binding(get: { entry.mode }, set: { model.setV4Mode(bar, entry.item, $0) })
        ) {
            ForEach(MirrorV4Look.Mode.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
        }
        .labelsHidden().fixedSize()
        .accessibilityLabel(L10n.render("\(name(bar, entry.item)) 표시 방식"))
    }
}

struct MirrorV4CustomizeSheet: View {
    @ObservedObject var model: MirrorChromeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            Form {
                ForEach(MirrorV4Look.Bar.allCases, id: \.self) { bar in
                    Section(MirrorChromePresentation.title(bar)) {
                        let entries = model.settings.v4.entries(bar)
                        ForEach(Array(entries.enumerated()), id: \.element.item) { index, entry in
                            row(bar, entry, index: index, count: entries.count)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button(L10n.render("기본값 복원")) { model.resetV4() }
                Spacer()
                EscapeCloseButton { dismiss() }
                Button(L10n.render("완료")) { dismiss() }.relayDefaultAction()
            }
            .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.bottom, RelayMetrics.Spacing.l)
        }
        .frame(minWidth: 560, minHeight: 520)
    }

    private func row(_ bar: MirrorV4Look.Bar, _ entry: MirrorV4Look.Entry, index: Int, count: Int) -> some View {
        let standard = MirrorChromePresentation.v4Title(bar, entry.item)
        return HStack(spacing: RelayMetrics.Spacing.m) {
            Toggle(standard, isOn: Binding(get: { entry.shown }, set: { model.setV4Shown(bar, entry.item, $0) }))
                .disabled(MirrorV4Look.isRequired(bar, entry.item))
                .frame(width: 130, alignment: .leading)
            Picker(
                L10n.render("표시 방식"),
                selection: Binding(get: { entry.mode }, set: { model.setV4Mode(bar, entry.item, $0) })
            ) {
                ForEach(MirrorV4Look.Mode.allCases, id: \.self) { Text(MirrorChromePresentation.title($0)).tag($0) }
            }.labelsHidden().fixedSize()
            MirrorV4NameField(model: model, bar: bar, item: entry.item, placeholder: standard)
            Button {
                model.moveV4(bar, entry.item, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0).accessibilityLabel(L10n.render("\(standard) 앞으로 이동"))
            Button {
                model.moveV4(bar, entry.item, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index + 1 >= count).accessibilityLabel(L10n.render("\(standard) 뒤로 이동"))
        }
    }
}

private struct MirrorV4NameField: View {
    @ObservedObject var model: MirrorChromeModel
    let bar: MirrorV4Look.Bar
    let item: String
    let placeholder: String
    @State private var draft = MirrorV4LabelDraft()
    private var stored: String { model.settings.v4Labels[MirrorV4Look.labelKey(bar, item)] ?? "" }

    var body: some View {
        TextField(L10n.render("이름"), text: $draft.text, prompt: Text(placeholder))
            .frame(width: 140)
            .onSubmit { if let value = draft.commit(at: model.resetRevision) { model.setV4Label(bar, item, value) } }
            .onAppear { draft.load(stored, revision: model.resetRevision) }
            .onChange(of: stored) { _, value in draft.load(value, revision: model.resetRevision) }
            .onChange(of: model.resetRevision) { _, revision in draft.load(stored, revision: revision) }
            .onDisappear { if let value = draft.commit(at: model.resetRevision) { model.setV4Label(bar, item, value) } }
            .accessibilityLabel(L10n.render("\(placeholder) 이름 바꾸기"))
    }
}

struct MirrorV4LabelDraft: Equatable {
    var text = ""
    private(set) var stored = ""
    private(set) var revision = 0
    mutating func load(_ value: String, revision: Int = 0) {
        text = value
        stored = value
        self.revision = revision
    }
    mutating func commit(at revision: Int) -> String? {
        guard revision == self.revision else { return nil }
        return commit()
    }
    mutating func commit() -> String? {
        guard text != stored else { return nil }
        stored = text
        return text
    }
}
