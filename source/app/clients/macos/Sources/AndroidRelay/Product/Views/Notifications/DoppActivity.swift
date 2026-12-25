import AndroidRelayCore
import AppKit
import SwiftUI

@MainActor final class DoppActivityWindow: NSObject, NSWindowDelegate {
    static let shared = DoppActivityWindow()
    nonisolated static let shortcut: KeyEquivalent = "d"
    nonisolated static let shortcutModifiers: EventModifiers = [.command, .shift]
    nonisolated static let shortcutDisplay = "⇧⌘D"
    private var window: NSWindow?
    private var afterSheet: (() -> Void)?

    fileprivate func refreshTitle() { window?.title = L10n.render("Dopp 알림") }

    func open(_ root: ProductRoot, page: DoppPage = .auto, notice: UUID? = nil) {
        let epoch = root.service.identityEpoch
        let navigate = { [weak root] in
            guard let root, root.service.identityEpoch == epoch else { return }
            root.doppAgent.page = page
            root.doppAgent.openNotice = notice
        }
        if window?.attachedSheet != nil { afterSheet = navigate } else { navigate() }
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSWindow(contentViewController: NSHostingController(rootView: DoppActivity(root: root)))
        panel.minSize = NSSize(width: 660, height: 462)
        panel.setContentSize(.init(width: 780, height: 542))
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        panel.setFrameAutosaveName("Doppel.DoppActivity")
        window = panel
        refreshTitle()
        CloseCoordinator.shared.register(panel, as: .doppWindow)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
    func windowDidEndSheet(_ notification: Notification) {
        let navigate = afterSheet
        afterSheet = nil
        navigate?()
    }
    func windowWillClose(_ notification: Notification) {
        afterSheet = nil
        window = nil
    }
}

struct DoppActivity: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var agent: DoppAgent
    @StateObject private var phone: DoppServiceObservation
    @StateObject private var observation: NotificationPageObservation
    @State private var editor: DoppRule?
    @State private var removing: DoppRule?
    @State private var plan: DoppPlan?
    @Kept private var search: String
    @AppStorage("dopp.week") private var week = false

    init(root: ProductRoot, agent: DoppAgent? = nil) {
        self.root = root
        prefs = root.preferences
        self.agent = agent ?? root.doppAgent
        _phone = StateObject(wrappedValue: DoppServiceObservation(root.service, root.collections))
        _search = Kept(wrappedValue: "", "dopp.search", in: root.keptPlaces)
        _observation = StateObject(wrappedValue: NotificationPageObservation(root.collections))
    }

    var body: some View {
        styledBody.labeledContentStyle(RelaySettingsRowStyle())
            .productAppearance(prefs.policy.appearance, accent: prefs.policy.accentColor)
            .productLocalization()
            .onChange(of: L10n.language) { _, _ in DoppActivityWindow.shared.refreshTitle() }
    }

    @ViewBuilder private var styledBody: some View {
        let blocked =
            agent.book?.items.isEmpty == false && (agent.waitingForPhone || phone.state.rows == .hidden)
            && agent.items.isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                Picker(L10n.render("보기"), selection: $agent.page) {
                    Text(L10n.render("챙긴 일")).tag(DoppPage.auto)
                    Text(L10n.render("분류")).tag(DoppPage.sorted)
                    Text(L10n.render("규칙")).tag(DoppPage.rules)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if agent.page == .sorted {
                    Picker(L10n.render("기간"), selection: $week) {
                        Text(L10n.render("오늘")).tag(false)
                        Text(L10n.render("지난 7일")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                } else if agent.page == .rules {
                    Button {
                        editor = DoppRule()
                    } label: {
                        Label(L10n.render("규칙 추가"), systemImage: "plus")
                    }
                    .buttonStyle(RelayActionButtonStyle()).help(L10n.render("규칙 추가")).disabled(agent.book == nil)
                    if !blocked && agent.book?.items.isEmpty == false {
                        RelaySearchField(text: $search, prompt: L10n.render("모아둔 알림 검색"))
                            .frame(width: RelayMetrics.Size.workspaceSearch)
                    }
                }
            }.relayFormBar().frame(height: 54)
            Divider()
            if let app = agent.excludedApp {
                HStack {
                    Text(L10n.render("\(app.source.appName) 앱을 제외했어요."))
                    Spacer()
                    Button(L10n.render("취소")) { Task { await agent.cancelExclusion() } }
                    Button {
                        agent.excludedApp = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(RelayActionButtonStyle(iconOnly: true)).accessibilityLabel(L10n.render("닫기"))
                }.relayFormBar().padding(.vertical, RelayMetrics.Spacing.m)
                Divider()
            }
            if let issue = agent.issue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                    Spacer()
                    Button(L10n.render("다시 시도")) { Task { await agent.retry() } }
                }.relayFormBar().padding(.vertical, RelayMetrics.Spacing.xl)
                Divider()
            }
            if let message = agent.deliveryIssue {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                    Spacer()
                    Button(L10n.render("닫기")) { agent.deliveryIssue = nil }
                }.relayFormBar().padding(.vertical, RelayMetrics.Spacing.xl)
                Divider()
            } else if agent.waitingForPhone && agent.page == .rules && !blocked {
                HStack {
                    Label(L10n.render("폰 연결과 알림 권한을 확인한 뒤 예약한 작업을 계속합니다."), systemImage: "clock")
                    Spacer()
                }.foregroundStyle(.secondary).relayFormBar().padding(.vertical, RelayMetrics.Spacing.xl)
                Divider()
            }
            if let book = agent.book {
                switch agent.page {
                case .auto:
                    DoppAutoPage(
                        agent: agent, settings: agent.autoSettings, onPhone: { root.collections.doppNotice($0) != nil },
                        collections: root.collections, accent: phone.state.accent)
                case .sorted:
                    DoppSortedPage(
                        agent: agent, settings: agent.autoSettings, collections: root.collections,
                        accent: phone.state.accent, week: week)
                case .rules:
                    DoppRulesPage(
                        root: root, agent: agent, book: book, search: search, blocked: blocked,
                        live: phone.state.rows == .live, away: phone.state.away,
                        revision: observation.state.revision, accent: phone.state.accent,
                        editor: $editor, removing: $removing, plan: $plan)
                }
            } else if phone.state.device == nil {
                DoppNote(text: L10n.render("폰을 연결해 주세요.")) {
                    Button(L10n.render("연결 설정")) { SettingsNavigator.open(.connection) }
                }
            } else if agent.issue == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(RelayActionButtonStyle())
        .environment(\.settingsV4, true)
        .frame(
            minWidth: 640, idealWidth: 780, maxWidth: .infinity, minHeight: 400, idealHeight: 542, maxHeight: .infinity,
            alignment: .top
        )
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
        .onReceive(agent.$openNotice) { id in
            if let id, !search.isEmpty, let item = agent.items.first(where: { $0.id == id }),
                DoppRulesPage.found([item], rules: agent.book?.rules ?? [], search: search).isEmpty
            {
                search = ""
            }
        }
        .onChange(of: agent.book?.device) { _, _ in
            editor = nil
            plan = nil
            removing = nil
            search = ""
        }
        .onChange(of: observation.state.revision) { _, _ in
            if let source = plan?.sourceID, !agent.items.contains(where: { $0.id == source }) { plan = nil }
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
            }
        } message: { _ in
            Text(L10n.render("이미 모아둔 알림은 보관 기간까지 남습니다."))
        }
    }
}

struct DoppNote<Action: View>: View {
    let text: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        Form {
            Section {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    Text(verbatim: text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    action()
                }
            }
        }.formStyle(.grouped).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension DoppNote where Action == EmptyView {
    init(text: String) { self.init(text: text) { EmptyView() } }
}
