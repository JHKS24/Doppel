import AndroidRelayCore
import AppKit
import SwiftUI

@MainActor final class DoppActivityWindow: NSObject, NSWindowDelegate {
    static let shared = DoppActivityWindow()
    private var window: NSWindow?

    func open(_ root: ProductRoot, rules: Bool = false, filter: UUID? = nil) {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if window.attachedSheet == nil {
                root.doppAgent.showRules = rules
                root.doppAgent.filter = filter
            }
            return
        }
        root.doppAgent.showRules = rules
        root.doppAgent.filter = filter
        let panel = NSWindow(contentViewController: NSHostingController(rootView: DoppActivity(root: root)))
        panel.title = L10n.render("Dopp 알림")
        panel.minSize = NSSize(width: 660, height: 462)
        panel.setContentSize(.init(width: 780, height: 542))
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        panel.setFrameAutosaveName("Doppel.DoppActivity")
        window = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { window = nil }
}

struct DoppActivity: View {
    let root: ProductRoot
    @ObservedObject private var agent: DoppAgent
    @ObservedObject private var service: ProductService
    @StateObject private var observation: NotificationPageObservation
    @State private var editor: DoppRule?
    @State private var removing: DoppRule?
    @State private var plan: DoppPlan?
    @State private var selection: UUID?
    @State private var summarizing: UUID?
    @State private var search = ""
    @State private var empty = false

    init(root: ProductRoot) {
        self.root = root
        agent = root.doppAgent
        service = root.service
        _observation = StateObject(wrappedValue: NotificationPageObservation(root.collections))
    }

    private var items: [DoppNotice] {
        agent.items.filter { item in
            (agent.filter == nil || item.ruleID == agent.filter)
                && (search.isEmpty
                    || [item.app, item.title, item.body, item.summary ?? ""].contains {
                        $0.localizedCaseInsensitiveContains(search)
                    })
        }
    }

    private var add: some View {
        Button {
            editor = DoppRule()
        } label: {
            Label(L10n.render("규칙 추가"), systemImage: "plus")
        }
        .disabled(agent.book == nil)
    }

    var body: some View {
        let blocked =
            agent.book?.items.isEmpty == false && (agent.waitingForPhone || !service.allows(.notifications))
            && agent.items.isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker(L10n.render("보기"), selection: $agent.showRules) {
                    Text(L10n.render("모아보기")).tag(false)
                    Text(L10n.render("알림 규칙")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if !agent.showRules && !blocked {
                    TextField(L10n.render("모아둔 알림 검색"), text: $search).textFieldStyle(.roundedBorder).frame(
                        maxWidth: 220)
                }
                add
            }.padding(.horizontal, 20).frame(height: 54)
            Divider()
            if let issue = agent.issue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                    Spacer()
                    Button(L10n.render("다시 시도")) { Task { await agent.retry() } }
                }.padding(14)
                Divider()
            }
            if let message = agent.deliveryIssue {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                    Spacer()
                    Button(L10n.render("닫기")) { agent.deliveryIssue = nil }
                }.padding(14)
                Divider()
            } else if agent.waitingForPhone && (agent.showRules || !blocked) {
                HStack {
                    Label(L10n.render("폰 연결과 알림 권한을 확인한 뒤 예약한 작업을 계속합니다."), systemImage: "clock")
                    Spacer()
                }.foregroundStyle(.secondary).padding(14)
                Divider()
            }
            if let book = agent.book {
                if agent.showRules {
                    rules(book)
                } else if blocked {
                    ContentUnavailableView {
                        Label(
                            service.isConnected ? L10n.render("알림 권한 확인 필요") : L10n.render("폰 연결 대기 중"),
                            systemImage: "iphone")
                    } description: {
                        if agent.waitingForPhone { Text(L10n.render("연결과 권한을 확인하면 남은 예약 작업을 계속합니다.")) }
                    } actions: {
                        Button(service.isConnected ? L10n.render("알림 설정") : L10n.render("연결 설정")) {
                            SettingsNavigator.open(service.isConnected ? .notifications : .connection)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    inbox(book)
                }
            } else if service.mainDeviceID == nil {
                ContentUnavailableView(L10n.render("폰을 연결해 주세요"), systemImage: "iphone")
            } else if agent.issue == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .frame(minWidth: 640, idealWidth: 780, minHeight: 400, idealHeight: 542)
        .sheet(item: $editor) { rule in DoppRuleEditor(rule: rule, agent: agent, collections: root.collections) }
        .sheet(item: $plan) { draft in
            DoppPlanReview(plan: draft) { added in
                Task {
                    await agent.update { book in
                        if let index = book.items.firstIndex(where: { $0.id == added.sourceID }) {
                            book.items[index].savedAs = added.isEvent ? .event : .reminder
                        }
                    }
                }
            }
        }
        .onChange(of: agent.book?.device) { _, _ in
            editor = nil
            plan = nil
            selection = nil
            removing = nil
            search = ""
            empty = false
            agent.filter = nil
        }
        .onChange(of: observation.state.revision) { _, _ in
            if let source = plan?.sourceID, !items.contains(where: { $0.id == source }) { plan = nil }
        }
        .onChange(of: selection) { _, id in
            guard let id, items.contains(where: { $0.id == id && !$0.seen }) else { return }
            Task {
                await agent.update { book in
                    if let index = book.items.firstIndex(where: { $0.id == id }) { book.items[index].seen = true }
                }
            }
        }
        .confirmationDialog(
            L10n.render("알림 규칙을 삭제할까요?"),
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible,
            presenting: removing
        ) { rule in
            Button(L10n.render("규칙 삭제"), role: .destructive) {
                Task {
                    await agent.update { value in
                        value.rules.removeAll { $0.id == rule.id }
                        for i in value.items.indices where value.items[i].ruleID == rule.id { value.items[i].due = nil }
                    }
                }
                if agent.filter == rule.id { agent.filter = nil }
            }
        } message: { _ in
            Text(L10n.render("이미 모아둔 알림은 보관 기간까지 남습니다."))
        }
    }

    @ViewBuilder private func rules(_ book: DoppRuleBook) -> some View {
        if book.rules.isEmpty && book.items.isEmpty {
            ContentUnavailableView {
                Label(L10n.render("아직 알림 규칙이 없어요"), systemImage: "bell.badge")
            } description: {
                Text(L10n.render("예를 들어 메일에 ‘일정 변경’이 있으면 바로 알려주도록 설정할 수 있어요."))
            }
        } else {
            Form {
                Section {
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
                                                    for i in value.items.indices where value.items[i].ruleID == rule.id
                                                    { value.items[i].due = nil }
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
                } footer: {
                    Text(L10n.render("Mac에서 Doppel이 실행 중일 때 새로 받은 알림에 적용합니다."))
                }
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
                        Button(L10n.render("모아보기 비우기"), role: .destructive) { empty = true }
                            .disabled(book.items.isEmpty)
                    }.confirmationDialog(
                        L10n.render("이 Mac에서 모아둔 알림을 모두 지울까요?"),
                        isPresented: $empty, titleVisibility: .visible
                    ) {
                        Button(L10n.render("모두 지우기"), role: .destructive) {
                            Task { await agent.update { $0.items = [] } }
                        }
                    } message: {
                        Text(L10n.render("폰에 있는 알림과 규칙은 그대로 둡니다."))
                    }
                }
            }.formStyle(.grouped)
        }
    }

    private func inbox(_ book: DoppRuleBook) -> some View {
        let rows = items
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                Picker(L10n.render("규칙"), selection: $agent.filter) {
                    Text(L10n.render("모든 규칙")).tag(nil as UUID?)
                    ForEach(book.rules) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().padding(12)
                Divider()
                List(rows, selection: $selection) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            if !row.seen { Circle().fill(.tint).frame(width: 7, height: 7) }
                            Text(row.app).lineLimit(1)
                            Spacer()
                            Text(row.date, style: Calendar.current.isDateInToday(row.date) ? .time : .date)
                        }.foregroundStyle(.secondary).font(.caption)
                        Text(row.title.isEmpty ? row.body : row.title).font(.body.weight(.medium)).lineLimit(1)
                        Text(row.summary ?? row.body).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }.padding(.vertical, 6).tag(row.id)
                }.listStyle(.sidebar)
            }.frame(minWidth: 236, idealWidth: 272, maxWidth: 300)
            Divider()
            if let item = rows.first(where: { $0.id == selection }) {
                detail(item, book)
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label(search.isEmpty ? L10n.render("모아둔 알림이 없어요") : L10n.render("검색 결과가 없어요"), systemImage: "tray")
                } description: {
                    if book.rules.isEmpty {
                        Text(L10n.render("어떤 알림을 모을지 규칙을 정해 주세요."))
                    } else if !service.allows(.notifications) {
                        Text(L10n.render("폰 연결과 알림 권한을 확인해 주세요."))
                    }
                }
            } else {
                ContentUnavailableView(L10n.render("알림을 선택해 주세요"), systemImage: "text.bubble")
            }
        }
    }

    private func detail(_ item: DoppNotice, _ book: DoppRuleBook) -> some View {
        let rule = book.rules.first { $0.id == item.ruleID }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(item.app).fontWeight(.medium)
                        Text(item.date, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                        Spacer()
                        if let rule { Text(rule.name).foregroundStyle(.secondary) }
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: item.title).font(.title2.bold()).textSelection(.enabled)
                        Spacer()
                        if item.summary == nil, item.due == nil || rule?.action != .brief {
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
                    if let summary = item.summary {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                item.summarizedOnMac == true
                                    ? L10n.render("Mac에서 요약")
                                    : item.summarizedOnMac == false ? L10n.render("API로 요약") : L10n.render("Dopp 요약"),
                                systemImage: "sparkle"
                            ).font(.headline)
                            Text(verbatim: summary).textSelection(.enabled)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                    Text(verbatim: item.body).textSelection(.enabled).lineSpacing(4)
                    if let due = item.due {
                        HStack {
                            Text(L10n.render("처리 예정"))
                            Text(due, style: .relative)
                        }.foregroundStyle(.secondary)
                    }
                    if item.due == nil, rule?.action == .event || rule?.action == .reminder, item.savedAs == nil {
                        let event = rule?.action == .event
                        let proposal = DoppPlan(
                            text: item.title + "\n" + item.body, title: item.title.isEmpty ? item.app : item.title,
                            isEvent: event, sourceID: item.id)
                        HStack {
                            Label(
                                event ? L10n.render("일정 초안") : L10n.render("미리 알림 초안"),
                                systemImage: event ? "calendar" : "checklist"
                            )
                            .fontWeight(.medium)
                            Spacer()
                            Button(L10n.render("검토")) { plan = proposal }.buttonStyle(.borderedProminent)
                        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                    if item.cleared { Text(L10n.render("폰에서 지운 알림")).foregroundStyle(.secondary) }
                    if let saved = item.savedAs {
                        Text(saved == .event ? L10n.render("캘린더에 추가됨") : L10n.render("미리 알림에 추가됨")).fontWeight(.medium)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
            Divider()
            HStack(spacing: 8) {
                if let source = root.collections.notifications.first(where: {
                    DoppNotice.fingerprint($0) == item.source
                }) {
                    Button(L10n.render("원문 열기")) { root.collections.openNotification(source) }
                }
                Spacer()
                if item.savedAs == nil {
                    ForEach(
                        [DoppRule.Action.reminder, .event].filter { $0 != rule?.action || item.due != nil }, id: \.self
                    ) { action in
                        Button(action == .event ? L10n.render("일정 추가") : L10n.render("미리 알림 추가")) {
                            plan = DoppPlan(
                                text: item.title + "\n" + item.body, title: item.title.isEmpty ? item.app : item.title,
                                isEvent: action == .event, sourceID: item.id)
                        }.tint(rule?.action == action ? Color.accentColor : nil)
                    }
                }
            }.padding(16)
        }.frame(maxWidth: .infinity)
    }
}
