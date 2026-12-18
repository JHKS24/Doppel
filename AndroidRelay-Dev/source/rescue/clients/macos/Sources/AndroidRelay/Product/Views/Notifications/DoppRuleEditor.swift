import AndroidRelayCore
import SwiftUI

struct DoppRuleEditor: View {
    @State var rule: DoppRule
    @ObservedObject var agent: DoppAgent
    @ObservedObject var collections: ProductCollections
    @ObservedObject private var accounts = AIConnections.shared
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var confirm = false
    @State private var sample = ""
    @State private var testDate = Date()
    @State private var pickerOpen = false
    @State private var query = ""

    private var previous: DoppRule? { agent.book?.rules.first { $0.id == rule.id } }
    private var apps: [String: String] {
        var list = Dictionary(
            collections.applications.map { ($0.packageName, $0.name) }, uniquingKeysWith: { a, _ in a })
        for n in collections.notificationSources { list[n.packageName] = n.appName }
        for n in collections.notifications { list[n.packageName] = n.appName }
        return list
    }
    private var allDay: Binding<Bool> {
        Binding(
            get: { rule.start == rule.end },
            set: { on in
                rule.start = on ? 0 : 9 * 60
                rule.end = on ? 0 : 18 * 60
            })
    }

    private func clock(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes.wrappedValue * 60))
            },
            set: { date in
                let calendar = Calendar.current
                minutes.wrappedValue =
                    calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(previous == nil ? L10n.render("알림 규칙 추가") : L10n.render("알림 규칙 편집")).font(.title3.bold())
                Spacer()
                Toggle(L10n.render("사용"), isOn: $rule.enabled).toggleStyle(.switch).controlSize(.small)
            }.padding(20)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                Form {
                    Section(L10n.render("알림 조건")) {
                        TextField(L10n.render("이름"), text: $rule.name, prompt: Text(L10n.render("회의 일정 변경")))
                        LabeledContent(L10n.render("앱")) {
                            Button(rule.package.map { apps[$0] ?? $0 } ?? L10n.render("모든 앱")) { pickerOpen = true }
                                .popover(isPresented: $pickerOpen) { appList }
                        }
                        TextField(L10n.render("포함할 단어"), text: $rule.include, prompt: Text(L10n.render("하나라도 포함하면 선택")))
                        TextField(L10n.render("제외할 단어"), text: $rule.exclude, prompt: Text(L10n.render("쉼표로 구분")))
                    }
                    Section(L10n.render("받는 시간")) {
                        LabeledContent(L10n.render("요일")) {
                            let names = Calendar.current.veryShortStandaloneWeekdaySymbols
                            HStack(spacing: 4) {
                                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                                    Toggle(
                                        names[day - 1],
                                        isOn: Binding(
                                            get: { rule.weekdays.contains(day) },
                                            set: { on in
                                                if on { rule.weekdays.insert(day) } else { rule.weekdays.remove(day) }
                                            })
                                    ).toggleStyle(.button).accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                                }
                            }
                        }
                        Toggle(L10n.render("하루 종일"), isOn: allDay)
                        if !allDay.wrappedValue {
                            DatePicker(
                                L10n.render("시작"), selection: clock($rule.start), displayedComponents: .hourAndMinute)
                            DatePicker(
                                rule.end < rule.start ? L10n.render("다음 날 종료") : L10n.render("종료"),
                                selection: clock($rule.end), displayedComponents: .hourAndMinute)
                        }
                    }
                }
                Divider()
                Form {
                    Section(L10n.render("처리 방법")) {
                        Picker(L10n.render("동작"), selection: $rule.action) {
                            ForEach(DoppRule.Action.allCases, id: \.self) { action in Text(action.title).tag(action) }
                        }
                        if rule.action == .brief { summary }
                        if rule.action == .event || rule.action == .reminder {
                            Text(L10n.render("모아둔 알림에서 초안을 확인한 뒤 추가할 수 있어요.")).font(.callout).foregroundStyle(
                                .secondary)
                        }
                        if rule.action != .collect || rule.dismissAfterSaving {
                            Picker(L10n.render("처리 시각"), selection: $rule.cadence) {
                                Text(L10n.render("도착 즉시")).tag(DoppRule.Cadence.now)
                                Text(L10n.render("매시 정각")).tag(DoppRule.Cadence.hourly)
                                Text(L10n.render("하루 한 번")).tag(DoppRule.Cadence.daily)
                            }
                            if rule.cadence == .daily {
                                DatePicker(
                                    L10n.render("매일"), selection: clock($rule.minuteOfDay),
                                    displayedComponents: .hourAndMinute)
                            }
                        }
                        if rule.action != .collect {
                            Picker(L10n.render("같은 규칙의 알림 간격"), selection: $rule.interval) {
                                Text(L10n.render("매번 알림")).tag(0)
                                ForEach([5, 15, 30, 60], id: \.self) { minutes in
                                    Text(L10n.render("\(minutes)분")).tag(minutes)
                                }
                            }
                        }
                        Toggle(L10n.render("모아둔 뒤 폰에서도 지우기"), isOn: $rule.dismissAfterSaving)
                        if rule.dismissAfterSaving && rule.package == nil
                            && rule.include.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        {
                            Text(L10n.render("지울 알림의 앱이나 포함할 단어를 지정해 주세요.")).foregroundStyle(RelayStatusColor.warning)
                        }
                    }
                    Section(L10n.render("규칙 시험")) {
                        TextField(
                            L10n.render("예시 알림"), text: $sample, prompt: Text(L10n.render("조건을 시험할 문장")),
                            axis: .vertical
                        )
                        .lineLimit(1...3).textFieldStyle(.roundedBorder)
                        DatePicker(
                            L10n.render("받은 시각"), selection: $testDate, displayedComponents: [.date, .hourAndMinute])
                        if !sample.isEmpty {
                            let probe = AndroidNotificationSnapshot(
                                id: "preview", packageName: rule.package ?? "sample.mail", appName: "",
                                title: sample, body: "",
                                postedAtEpochMilliseconds: Int64(testDate.timeIntervalSince1970 * 1000),
                                isClearable: true)
                            let match =
                                DoppNotice.eligible(probe)
                                && rule.matches(app: probe.packageName, text: sample, at: testDate)
                            Text(match ? L10n.render("조건에 맞아요.") : L10n.render("선택한 조건에서 제외됩니다."))
                                .font(.callout.weight(.medium)).foregroundStyle(
                                    match ? Color.accentColor : Color.secondary)
                        }
                    }
                }
            }.formStyle(.grouped).textFieldStyle(.roundedBorder).toggleStyle(.switch).controlSize(.regular)
            if let error = agent.issue {
                Text(error).font(.callout).foregroundStyle(RelayStatusColor.danger).padding(12)
            }
            Divider()
            HStack {
                Text(L10n.render("규칙 시험은 알림을 지우거나 외부로 보내지 않습니다.")).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.render("저장")) {
                    if rule.dismissAfterSaving || (rule.action == .brief && rule.summaryAccount != nil) {
                        confirm = true
                    } else {
                        save()
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(!rule.isConfigured || (rule.action == .brief && !canSummarize))
            }.padding(16)
        }
        .disabled(saving).interactiveDismissDisabled(saving)
        .frame(width: 804, height: 584)
        .confirmationDialog(L10n.render("이 조건으로 규칙을 저장할까요?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(L10n.render("규칙 저장"), role: rule.dismissAfterSaving ? .destructive : nil) { save() }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(
                [
                    rule.action == .brief ? disclosure : nil,
                    rule.dismissAfterSaving ? L10n.render("새로 온 알림을 Mac에 보관하면 폰에서도 지웁니다. 지운 알림은 복원할 수 없어요.") : nil,
                ]
                .compactMap { $0 }.joined(separator: "\n"))
        }
    }

    private var appList: some View {
        VStack {
            TextField(L10n.render("앱 검색"), text: $query)
            List {
                Button(L10n.render("모든 앱")) {
                    rule.package = nil
                    pickerOpen = false
                }
                ForEach(
                    apps.filter {
                        query.isEmpty || $0.value.localizedCaseInsensitiveContains(query)
                            || $0.key.localizedCaseInsensitiveContains(query)
                    }
                    .sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }, id: \.key
                ) { key, name in
                    Button {
                        rule.package = key
                        pickerOpen = false
                    } label: {
                        VStack(alignment: .leading) {
                            Text(name)
                            Text(key).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                }
            }.buttonStyle(.plain)
        }.padding(12).frame(width: 304, height: 324)
            .task { if collections.applications.isEmpty { await collections.apps(loadIcons: false) } }
    }

    private var canSummarize: Bool {
        if let id = rule.summaryAccount { return accounts.connected.contains { $0.id == id && !$0.model.isEmpty } }
        return DoppSummaryMethod.deviceIssue == nil
    }

    private var disclosure: String {
        if rule.summaryAccount == nil {
            return DoppSummaryMethod.deviceIssue
                ?? L10n.render("Apple Intelligence가 이 Mac에서 처리합니다. 알림을 외부 API로 보내지 않아요.")
        }
        guard let account = accounts.connected.first(where: { $0.id == rule.summaryAccount }) else {
            return L10n.render("요약에 사용할 API 연결을 선택해 주세요.")
        }
        return L10n.render("앱 이름, 받은 시각, 제목과 본문 일부를 \(account.title)에 보냅니다. 사용료가 발생할 수 있어요.")
    }

    @ViewBuilder private var summary: some View {
        Picker(L10n.render("요약 서비스"), selection: $rule.summaryAccount) {
            Text(L10n.render("Mac에서 요약")).tag(nil as UUID?)
            ForEach(accounts.connected.filter { !$0.model.isEmpty }) { item in
                Text(item.title + "  /  " + item.model).tag(Optional(item.id))
            }
        }
        if accounts.connected.isEmpty {
            HStack {
                Spacer()
                Button(L10n.render("API 관리")) { APIManagerWindow.shared.open() }
            }
        }
        TextField(
            L10n.render("요약 방식"), text: $rule.instructions, prompt: Text(L10n.render("바뀐 시간과 할 일만 두 줄로")),
            axis: .vertical
        ).lineLimit(1...4)
        Text(disclosure).font(.callout).foregroundStyle(.secondary)
    }

    private func save() {
        saving = true
        rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if rule.action != .brief { rule.summaryAccount = nil }
        Task {
            let ok = await agent.update { book in
                if let index = book.rules.firstIndex(where: { $0.id == rule.id }) {
                    book.rules[index] = rule
                    for i in book.items.indices where book.items[i].ruleID == rule.id { book.items[i].due = nil }
                } else {
                    book.rules.append(rule)
                }
            }
            saving = false
            if ok { dismiss() }
        }
    }
}
