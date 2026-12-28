import AndroidRelayCore
import SwiftUI

extension DoppPriority {
    var title: String {
        switch self {
        case .highest: L10n.render("매우 높음|priority")
        case .higher: L10n.render("높음")
        case .normal: L10n.render("보통|priority")
        case .lower: L10n.render("낮음")
        case .lowest: L10n.render("매우 낮음")
        case .excluded: L10n.render("이 앱 제외")
        }
    }
}

struct DoppPriorityPicker: View {
    let name: String
    @Binding var priority: DoppPriority

    var body: some View {
        ZStack(alignment: .trailing) {
            ForEach(DoppPriority.levels, id: \.self) { value in
                picker(.constant(value)).hidden().accessibilityHidden(true)
            }
            picker($priority)
        }
    }

    private func picker(_ value: Binding<DoppPriority>) -> some View {
        Picker(name, selection: value) {
            ForEach(DoppPriority.levels, id: \.self) { value in Text(value.title).tag(value) }
        }.labelsHidden().fixedSize()
    }
}

struct DoppMemorySummary: View {
    @ObservedObject var agent: DoppAgent
    let collections: ProductCollections
    let phone: ProductPhoneModel
    var priorities = false
    @State private var editing = false

    var body: some View {
        let memory = agent.auto.memory
        LabeledContent {
            Button(L10n.render("사람과 앱 설정")) { editing = true }.buttonStyle(RelayActionButtonStyle()).disabled(
                agent.book == nil)
        } label: {
            if priorities {
                let people = memory.people.filter { $0.priority != .normal }.count
                let apps = memory.apps.filter { $0.choice != nil }.count
                if people + apps == 0 {
                    Text(L10n.render("사람과 앱의 중요도를 조절해요."))
                } else {
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        Text(L10n.render("중요도"))
                        Text(L10n.render("사람 \(people)명, 앱 \(apps)개를 조절했어요")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("Dopp가 알아둘 것"))
                    Text(L10n.render("내 이름과 호칭 \(memory.mine.count)개, 사람 \(memory.people.count)명"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $editing) {
            DoppMemoryEditor(agent: agent, memory: memory, collections: collections, phone: phone)
        }
    }
}

struct DoppMemoryEditor: View {
    @ObservedObject var agent: DoppAgent
    let collections: ProductCollections?
    private let correspondents: DoppCorrespondents
    @State var memory: DoppMemory
    @State private var original: DoppMemory
    @State private var device: String?
    @State private var saving = false
    @State private var error: String?
    @State private var roles: [String: String] = [:]
    @FocusState private var focusedName: UUID?
    @Environment(\.dismiss) private var dismiss

    init(agent: DoppAgent, memory: DoppMemory, collections: ProductCollections? = nil, phone: ProductPhoneModel? = nil)
    {
        if let phone, let device = agent.book?.device, phone.messageContentDevice == device {
            func allowed(_ feature: ProductFeature) -> Bool {
                !phone.offlineDeniedFeatures.contains(feature)
                    && !phone.contentFeatureDenied(feature, status: phone.service.status)
            }
            correspondents = .init(
                threads: allowed(.messages) ? phone.threads : [], calls: allowed(.calls) ? phone.calls : [])
        } else {
            correspondents = .init()
        }
        self.agent = agent
        self.collections = collections
        var draft = Self.spaced(memory)
        for record in agent.auto.sorted
        where draft.appForNotice(record.package, record.profile, record.isCurrent) == nil {
            draft.observe(record.appSource)
        }
        for source in collections?.notificationSources ?? [] where source.activeCount > 0 { draft.observe(source) }
        if let profile = draft.currentProfile { draft.adoptApps(profile) }
        draft.apps.sort(by: DoppApp.ordered)
        _memory = State(initialValue: draft)
        _original = State(initialValue: memory)
        _device = State(initialValue: agent.book?.device)
    }

    static func spaced(_ memory: DoppMemory) -> DoppMemory {
        func spaced(_ names: [String]) -> [String] { names.prefix(1) + names.dropFirst().map { " " + $0 } }
        var out = memory
        out.mine = spaced(memory.mine)
        for i in out.people.indices { out.people[i].names = spaced(out.people[i].names) }
        return out
    }

    private static func trimmed(_ names: [String]) -> [String] {
        var seen = [String]()
        for part in names {
            let name = part.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    static func cleaned(_ memory: DoppMemory) -> DoppMemory {
        var out = memory
        out.mine = trimmed(memory.mine)
        out.people = memory.people.compactMap { p in
            var p = p
            p.names = trimmed(p.names)
            p.role = p.role.trimmingCharacters(in: .whitespaces)
            return p.names.isEmpty ? nil : p
        }
        return out
    }

    static func unnamed(_ draft: DoppMemory, original: DoppMemory) -> UUID? {
        draft.people.first { p in
            trimmed(p.names).isEmpty
                && (!p.role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || p.priority != .normal
                    || original.people.contains { $0.id == p.id })
        }?.id
    }

    static func names(_ list: Binding<[String]>) -> Binding<String> {
        Binding(
            get: { list.wrappedValue.joined(separator: ",") },
            set: { list.wrappedValue = $0.components(separatedBy: CharacterSet(charactersIn: ",\n")) })
    }

    private func header(_ title: String, priorities: Bool, beside control: CGFloat) -> some View {
        HStack {
            Text(title)
            Spacer()
            if priorities {
                Text(L10n.render("중요도")).font(.caption).foregroundStyle(.secondary)
                    .padding(.trailing, control + RelayMetrics.Spacing.m)
            }
        }
    }

    var body: some View {
        let often = Self.cleaned(memory).often(
            now: agent.clock(), records: agent.auto.sorted, notices: agent.book?.items ?? [],
            correspondents: correspondents)
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(text: Self.names($memory.mine), prompt: Text(L10n.render("내 이름과 호칭"))) {
                        Text(L10n.render("내 이름과 호칭"))
                    }
                    .labelsHidden().multilineTextAlignment(.leading)
                } header: {
                    Text(L10n.render("내 이름과 호칭"))
                } footer: {
                    Text(L10n.render("쉼표로 나눠 여러 개를 적을 수 있어요.")).foregroundStyle(.secondary)
                }
                Section {
                    ForEach($memory.people) { $person in
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            TextField(text: Self.names($person.names), prompt: Text(L10n.render("이름"))) {
                                Text(L10n.render("이름"))
                            }
                            .focused($focusedName, equals: person.id)
                            .labelsHidden().multilineTextAlignment(.leading).frame(
                                maxWidth: .infinity, alignment: .leading)
                            TextField(text: $person.role, prompt: Text(L10n.render("관계나 역할"))) {
                                Text(L10n.render("관계나 역할"))
                            }
                            .labelsHidden().multilineTextAlignment(.leading).frame(
                                maxWidth: .infinity, alignment: .leading)
                            DoppPriorityPicker(name: L10n.render("이 사람 중요도"), priority: $person.priority)
                            Button {
                                memory.people.removeAll { $0.id == person.id }
                            } label: {
                                Label(L10n.render("사람 삭제"), systemImage: "trash").foregroundStyle(
                                    RelayStatusColor.danger)
                            }.buttonStyle(RelayActionButtonStyle(iconOnly: true)).help(L10n.render("사람 삭제"))
                        }
                    }
                    Button {
                        memory.people.append(DoppPerson(names: []))
                    } label: {
                        Label(L10n.render("사람 추가"), systemImage: "plus")
                    }
                    .buttonStyle(RelayActionButtonStyle())
                } header: {
                    header(L10n.render("사람"), priorities: !memory.people.isEmpty, beside: RelayMetrics.Size.compactRow)
                } footer: {
                    Text(L10n.render("이름, 대화방, 전화번호를 쉼표로 나눠 적을 수 있어요."))
                        .foregroundStyle(.secondary)
                }
                Section {
                    if memory.apps.isEmpty { Text(L10n.render("알림을 보낸 앱이 여기에 보여요.")).foregroundStyle(.secondary) }
                    ForEach($memory.apps) { $app in
                        let name = app.source.appName
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            DoppSourceIcon(
                                package: app.package, app: name, profile: app.profile, isCurrent: app.current,
                                collections: collections, edge: 24)
                            Text(verbatim: name).lineLimit(1).help(name)
                            if let profile = app.profileLabel {
                                Text(L10n.text(profile)).font(.callout).foregroundStyle(.secondary).fixedSize()
                            }
                            Spacer()
                            if app.enabled {
                                DoppPriorityPicker(name: L10n.render("이 앱 중요도"), priority: $app.priority)
                            }
                            Toggle(L10n.render("\(name) 알림 읽기"), isOn: $app.enabled).settingsSwitchOnly()
                        }
                    }
                } header: {
                    header(
                        L10n.render("Dopp가 읽을 앱"), priorities: memory.apps.contains(where: \.enabled),
                        beside: V4SwitchLook.size.width)
                } footer: {
                    Text(
                        L10n.render(
                            "끈 앱은 분류하지 않고 미리 알림도 만들지 않아요. 알림 화면에는 그대로 보여요. 시계, 음악, 영상, 게임 앱과 기기 상태 알림은 처음부터 꺼져 있어요.")
                    ).foregroundStyle(.secondary)
                }
                if !often.isEmpty {
                    Section(L10n.render("자주 보이는 사람")) {
                        ForEach(often.prefix(12), id: \.name) { s in
                            HStack(spacing: RelayMetrics.Spacing.m) {
                                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                                    Text(verbatim: s.name)
                                    Text(L10n.render("\(s.count)회")).font(.callout).foregroundStyle(.secondary)
                                }.frame(minWidth: 120, alignment: .leading)
                                TextField(
                                    text: Binding(get: { roles[s.name] ?? "" }, set: { roles[s.name] = $0 }),
                                    prompt: Text(L10n.render("관계나 역할"))
                                ) { Text(L10n.render("관계나 역할")) }
                                .labelsHidden().multilineTextAlignment(.leading)
                                Button(L10n.render("추가"), systemImage: "plus") {
                                    memory.people.append(DoppPerson(names: [s.name], role: roles[s.name] ?? ""))
                                    roles[s.name] = nil
                                }
                            }
                        }
                    }
                }
                Section {
                    Text(L10n.render("사람 목록은 이 Mac에 저장해요. 폰에는 알림에 나온 사람의 이름과 관계, 앱 이름과 설정을 보내요.")).font(.callout)
                        .foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                if let error { Text(error).font(.callout).foregroundStyle(RelayStatusColor.warning) }
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.relayCancelAction()
                Button(L10n.render("저장")) {
                    if let id = Self.unnamed(memory, original: original) {
                        focusedName = id
                        error = L10n.render("이름을 적어 주세요.")
                        return
                    }
                    let saved = Self.cleaned(memory)
                    saving = true
                    Task {
                        if let device, await agent.setMemory(saved, for: device, original: original) {
                            dismiss()
                        } else {
                            error = agent.issue ?? ProductError.changedDevice.localizedDescription
                        }
                        saving = false
                    }
                }.relayDefaultAction()
            }.relayFormBar().padding(.vertical, RelayMetrics.Spacing.xl)
        }.disabled(saving).interactiveDismissDisabled(saving)
            .staysWhenChanged(memory, saving: saving)
            .onChange(of: agent.auto.memory.apps) { _, apps in
                guard agent.book?.device == device else { return }
                memory.refreshApps(apps)
            }
            .frame(minWidth: 560, idealWidth: 600, minHeight: 440, idealHeight: 520)
    }
}
