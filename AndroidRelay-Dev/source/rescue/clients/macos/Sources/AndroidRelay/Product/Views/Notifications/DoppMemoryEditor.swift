import AndroidRelayCore
import SwiftUI

struct DoppMemorySummary: View {
    @ObservedObject var agent: DoppAgent
    @State private var editing = false

    var body: some View {
        let memory = agent.auto.memory
        LabeledContent {
            Button(L10n.render("편집")) { editing = true }.disabled(agent.book == nil)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.render("Dopp가 알아둘 것"))
                Text(L10n.render("나를 부르는 말 \(memory.mine.count)개, 사람 \(memory.people.count)명"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $editing) { DoppMemoryEditor(agent: agent, memory: memory) }
    }
}

struct DoppMemoryEditor: View {
    @ObservedObject var agent: DoppAgent
    @State var memory: DoppMemory
    @State private var roles: [String: String] = [:]
    @Environment(\.dismiss) private var dismiss

    static func split(_ text: String) -> [String] {
        var seen = [String]()
        for part in text.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
            let name = part.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    static func cleaned(_ memory: DoppMemory) -> DoppMemory {
        var out = memory
        out.mine = split(memory.mine.joined(separator: ","))
        out.people = memory.people.compactMap { p in
            var p = p
            p.names = split(p.names.joined(separator: ","))
            p.role = p.role.trimmingCharacters(in: .whitespaces)
            return p.names.isEmpty ? nil : p
        }
        return out
    }

    private var mineText: Binding<String> {
        Binding(get: { memory.mine.joined(separator: ", ") }, set: { memory.mine = [$0] })
    }

    private func names(_ i: Int) -> Binding<String> {
        Binding(get: { memory.people[i].names.joined(separator: ", ") }, set: { memory.people[i].names = [$0] })
    }

    var body: some View {
        let often = memory.often(now: agent.clock())
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(text: mineText, prompt: Text(L10n.render("나를 부르는 말"))) { Text(L10n.render("나를 부르는 말")) }
                        .labelsHidden().multilineTextAlignment(.leading)
                } header: {
                    Text(L10n.render("나를 부르는 말"))
                } footer: {
                    Text(L10n.render("쉼표로 나눠 여러 개를 적을 수 있어요.")).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(memory.people.indices, id: \.self) { i in
                        HStack(spacing: 8) {
                            TextField(text: names(i), prompt: Text(L10n.render("이름"))) { Text(L10n.render("이름")) }
                                .labelsHidden().multilineTextAlignment(.leading).frame(minWidth: 120)
                            TextField(text: $memory.people[i].role, prompt: Text(L10n.render("누구인지"))) {
                                Text(L10n.render("누구인지"))
                            }
                            .labelsHidden().multilineTextAlignment(.leading).frame(minWidth: 100)
                            Toggle(L10n.render("중요"), isOn: $memory.people[i].important).toggleStyle(.checkbox)
                            Button {
                                memory.people.remove(at: i)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless).help(L10n.render("지우기")).accessibilityLabel(L10n.render("지우기"))
                        }
                    }
                    Button {
                        memory.people.append(DoppPerson(names: []))
                    } label: {
                        Label(L10n.render("사람 추가"), systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text(L10n.render("사람"))
                } footer: {
                    Text(L10n.render("한 사람에 이름을 여러 개 적을 수 있어요. 중요한 사람의 일정과 질문은 나를 찾는 것에 모여요."))
                        .foregroundStyle(.secondary)
                }
                if !often.isEmpty {
                    Section(L10n.render("자주 보이는 사람")) {
                        ForEach(often.prefix(12), id: \.name) { s in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: s.name)
                                    Text(L10n.render("지난 7일 \(s.count)번")).font(.callout).foregroundStyle(.secondary)
                                }.frame(minWidth: 120, alignment: .leading)
                                TextField(
                                    text: Binding(get: { roles[s.name] ?? "" }, set: { roles[s.name] = $0 }),
                                    prompt: Text(L10n.render("누구인지"))
                                ) { Text(L10n.render("누구인지")) }
                                .labelsHidden().multilineTextAlignment(.leading)
                                Button(L10n.render("추가")) {
                                    memory.people.append(DoppPerson(names: [s.name], role: roles[s.name] ?? ""))
                                    roles[s.name] = nil
                                }
                            }
                        }
                    }
                }
                Section {
                    Text(L10n.render("이 Mac에만 두고, AI 서버로 보내지 않아요.")).font(.callout).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.render("저장")) {
                    let saved = Self.cleaned(memory)
                    Task { await agent.setMemory(saved) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }.padding(16)
        }.frame(minWidth: 560, idealWidth: 600, minHeight: 440, idealHeight: 520)
    }
}
