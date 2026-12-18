import AndroidRelayCore
import SwiftUI

struct DoppRulesPage: View {
    let root: ProductRoot
    @ObservedObject var agent: DoppAgent
    let book: DoppRuleBook
    let search: String
    let blocked: Bool
    let revision: UInt64
    var accent: ProductAccentColor = .blue
    @Binding var editor: DoppRule?
    @Binding var removing: DoppRule?
    @Binding var plan: DoppPlan?
    @State private var whole = false
    @State private var summarizing: UUID?
    @State private var empty = false

    static func found(_ items: [DoppNotice], rules: [DoppRule], search: String) -> [DoppNotice] {
        let names = Dictionary(rules.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            query.isEmpty
                || [item.app, item.title, item.body, item.summary ?? "", names[item.ruleID] ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { $0.date > $1.date }
    }

    static func newest(_ items: [DoppNotice], rule: UUID) -> UUID? {
        items.filter { $0.ruleID == rule }.max { $0.date < $1.date }?.id
    }

    static func isEmpty(_ book: DoppRuleBook) -> Bool { book.rules.isEmpty && book.items.isEmpty }

    static func shown(_ rows: [DoppNotice], whole: Bool, open: UUID?) -> [DoppNotice] {
        let limit = DoppSortedPage.shown
        guard !whole, rows.count > limit else { return rows }
        let head = Array(rows.prefix(limit))
        guard let open, !head.contains(where: { $0.id == open }), let extra = rows.first(where: { $0.id == open })
        else { return head }
        return head + [extra]
    }

    static var noRules: String { L10n.render("규칙이 없어요. 예를 들어 메일에 \"일정 변경\"이 있으면 바로 알리게 할 수 있어요.") }

    var body: some View {
        Group {
            if Self.isEmpty(book) {
                Form {
                    Section { Text(verbatim: Self.noRules).foregroundStyle(.secondary) }
                }.formStyle(.grouped)
            } else {
                Form {
                    collected
                    rulesSection
                    keepSection
                }.formStyle(.grouped)
            }
        }
        .onChange(of: agent.openNotice, initial: true) { _, id in see(id) }
        .onChange(of: agent.book?.device) { _, _ in
            whole = false
            summarizing = nil
            empty = false
        }
    }

    private func see(_ id: UUID?) {
        guard let id, agent.items.contains(where: { $0.id == id && !$0.seen }) else { return }
        Task {
            await agent.update { book in
                if let index = book.items.firstIndex(where: { $0.id == id }) { book.items[index].seen = true }
            }
        }
    }

    @ViewBuilder private var collected: some View {
        let rows = Self.found(agent.items, rules: book.rules, search: search)
        let _ = revision
        Section {
            if blocked {
                HStack(spacing: 12) {
                    Text(
                        agent.waitingForPhone
                            ? L10n.render("연결과 권한을 확인하면 남은 예약 작업을 계속합니다.")
                            : L10n.render("폰 연결과 알림 권한을 확인해 주세요.")
                    ).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(root.service.isConnected ? L10n.render("알림 설정") : L10n.render("연결 설정")) {
                        SettingsNavigator.open(root.service.isConnected ? .notifications : .connection)
                    }
                }
            } else if rows.isEmpty {
                Text(
                    search.isEmpty || book.items.isEmpty
                        ? L10n.render("규칙에 맞는 알림이 여기에 모여요.") : L10n.render("검색 결과가 없어요.")
                )
                .foregroundStyle(.secondary)
            } else {
                ForEach(Self.shown(rows, whole: whole, open: agent.openNotice)) { item in noticeRow(item) }
                if rows.count > DoppSortedPage.shown && !whole {
                    Button(L10n.render("모두 보기")) { whole = true }.buttonStyle(.borderless)
                }
            }
        } header: {
            Text(verbatim: L10n.render("모아둔 알림") + (blocked || rows.isEmpty ? "" : " " + String(rows.count)))
        }
    }

    private var rulesSection: some View {
        Section {
            if book.rules.isEmpty {
                Text(verbatim: Self.noRules).foregroundStyle(.secondary)
            }
            ForEach(book.rules) { rule in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.name).font(.headline)
                        Text(rule.description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Toggle(
                        rule.name,
                        isOn: Binding(
                            get: { rule.enabled },
                            set: { on in
                                Task {
                                    await agent.update { value in
                                        if let i = value.rules.firstIndex(where: { $0.id == rule.id }) {
                                            value.rules[i].enabled = on
                                        }
                                        if !on {
                                            for i in value.items.indices where value.items[i].ruleID == rule.id {
                                                value.items[i].due = nil
                                            }
                                        }
                                    }
                                }
                            })
                    ).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    Button(L10n.render("편집")) { editor = rule }
                    Button(role: .destructive) {
                        removing = rule
                    } label: {
                        Label(L10n.render("규칙 삭제"), systemImage: "trash").labelStyle(.iconOnly).foregroundStyle(
                            RelayStatusColor.danger)
                    }.buttonStyle(.borderless).help(L10n.render("규칙 삭제"))
                }.padding(.vertical, 4)
            }
        } header: {
            Text(L10n.render("규칙"))
        } footer: {
            Text(L10n.render("Mac에서 Doppel이 실행 중일 때 새로 받은 알림에 적용합니다."))
        }
    }

    private var keepSection: some View {
        Section {
            Picker(
                L10n.render("Mac에 보관할 기간"),
                selection: Binding(
                    get: { book.keepDays },
                    set: { days in
                        Task { await agent.update { $0.keepDays = days } }
                    })
            ) {
                ForEach([1, 7, 30, 90], id: \.self) { days in Text(L10n.render("\(days)일")).tag(days) }
            }
            HStack {
                Text(L10n.render("모아둔 알림"))
                Spacer()
                Button(L10n.render("비우기"), role: .destructive) { empty = true }
                    .disabled(book.items.isEmpty)
            }.confirmationDialog(
                L10n.render("이 Mac에서 모아둔 알림을 모두 지울까요?"),
                isPresented: $empty, titleVisibility: .visible
            ) {
                Button(L10n.render("모두 지우기"), role: .destructive) { Task { await agent.update { $0.items = [] } } }
            } message: {
                Text(L10n.render("폰에 있는 알림과 규칙은 그대로 둡니다."))
            }
        }
    }

    private func noticeRow(_ item: DoppNotice) -> some View {
        let open = agent.openNotice == item.id
        let calendar = agent.calendar
        let now = agent.clock()
        let first = item.title.isEmpty ? item.body : item.title
        let second = item.summary ?? item.body
        let time =
            calendar.isDate(item.date, inSameDayAs: now)
            ? DoppAutoWords.time(item.date, calendar: calendar)
            : DoppAutoWords.when(item.date, hasTime: false, calendar: calendar)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                agent.openNotice = open ? nil : item.id
            } label: {
                HStack(alignment: .top, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        if !item.seen {
                            Circle().fill(DoppColors.normal(accent)).frame(width: 8, height: 8).padding(.top, 10)
                                .accessibilityLabel(L10n.render("읽지 않음"))
                        }
                    }.frame(width: 12, alignment: .topLeading)
                    DoppSourceIcon(package: item.package, app: item.app, collections: root.collections, edge: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: first).fontWeight(item.seen ? .regular : .medium).lineLimit(open ? nil : 2)
                        if !open && second != first {
                            Text(verbatim: second).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    Text(verbatim: time).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                        .padding(.leading, 8)
                }
                .padding(.vertical, 8)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? L10n.render("펼침") : L10n.render("접힘"))
            if open {
                detail(item).padding(.leading, 52).padding(.trailing, 8).padding(.bottom, 12)
            }
        }
    }

    private func detail(_ item: DoppNotice) -> some View {
        let rule = book.rules.first { $0.id == item.ruleID }
        let source = root.collections.notifications.first { DoppNotice.fingerprint($0) == item.source }
        let canSummarize = item.summary == nil && (item.due == nil || rule?.action != .brief)
        let adds: [DoppRule.Action] =
            item.savedAs == nil ? [.reminder, .event].filter { $0 != rule?.action || item.due != nil } : []
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let rule { Text(verbatim: rule.name) }
                Text(verbatim: DoppAutoWords.when(item.date, hasTime: true, calendar: agent.calendar))
            }.font(.callout).foregroundStyle(.secondary)
            if let summary = item.summary {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        item.summarizedOnMac == true
                            ? L10n.render("Mac에서 요약")
                            : item.summarizedOnMac == false ? L10n.render("API로 요약") : L10n.render("Dopp 요약"),
                        systemImage: "sparkle"
                    ).font(.headline)
                    Text(verbatim: summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text(verbatim: item.body).textSelection(.enabled).lineSpacing(4).fixedSize(
                horizontal: false, vertical: true)
            if let due = item.due {
                HStack(spacing: 4) {
                    Text(L10n.render("처리 예정"))
                    Text(due, style: .relative)
                }.foregroundStyle(.secondary)
            }
            if item.due == nil, rule?.action == .event || rule?.action == .reminder, item.savedAs == nil {
                let event = rule?.action == .event
                HStack {
                    Label(
                        event ? L10n.render("일정 초안") : L10n.render("미리 알림 초안"),
                        systemImage: event ? "calendar" : "checklist"
                    )
                    .fontWeight(.medium)
                    Spacer()
                    Button(L10n.render("검토")) { plan = proposal(item, event: event) }.buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if item.cleared { Text(L10n.render("폰에서 지운 알림")).foregroundStyle(.secondary) }
            if let saved = item.savedAs {
                Text(saved == .event ? L10n.render("캘린더에 추가됨") : L10n.render("미리 알림에 추가됨")).fontWeight(.medium)
            }
            if source != nil || canSummarize || !adds.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        reading(item, source: source, canSummarize: canSummarize)
                        saving(item, rule: rule, adds: adds)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) { reading(item, source: source, canSummarize: canSummarize) }
                        HStack(spacing: 8) { saving(item, rule: rule, adds: adds) }
                    }
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    @ViewBuilder private func reading(_ item: DoppNotice, source: AndroidNotificationSnapshot?, canSummarize: Bool)
        -> some View
    {
        if let source {
            Button(L10n.render("원문 열기")) { root.collections.openNotification(source) }
        }
        if canSummarize {
            if summarizing == item.id {
                ProgressView().controlSize(.small)
            } else {
                Button(L10n.render("Mac에서 요약")) {
                    summarizing = item.id
                    Task {
                        await agent.summarizeOnMac(item.id)
                        summarizing = nil
                    }
                }
                .disabled(agent.working || DoppSummaryMethod.deviceIssue != nil)
                .help(DoppSummaryMethod.deviceIssue ?? L10n.render("이 알림만 Apple Intelligence로 요약합니다."))
            }
        }
    }

    @ViewBuilder private func saving(_ item: DoppNotice, rule: DoppRule?, adds: [DoppRule.Action]) -> some View {
        ForEach(adds, id: \.self) { action in
            Button(action == .event ? L10n.render("일정 추가") : L10n.render("미리 알림 추가")) {
                plan = proposal(item, event: action == .event)
            }.tint(rule?.action == action ? Color.accentColor : nil)
        }
    }

    private func proposal(_ item: DoppNotice, event: Bool) -> DoppPlan {
        DoppPlan(
            text: item.title + "\n" + item.body, title: item.title.isEmpty ? item.app : item.title, isEvent: event,
            sourceID: item.id)
    }
}
