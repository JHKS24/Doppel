import AndroidRelayCore
import AppKit
import SwiftUI

@MainActor final class DoppActivityWindow: NSObject, NSWindowDelegate {
    static let shared = DoppActivityWindow()
    nonisolated static let shortcut: KeyEquivalent = "d"
    nonisolated static let shortcutModifiers: EventModifiers = [.command, .shift]
    nonisolated static let shortcutDisplay = "⇧⌘D"
    private var window: NSWindow?

    func open(_ root: ProductRoot, page: DoppPage = .auto, notice: UUID? = nil) {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if window.attachedSheet == nil {
                root.doppAgent.page = page
                root.doppAgent.openNotice = notice
            }
            return
        }
        root.doppAgent.page = page
        root.doppAgent.openNotice = notice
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
    @State private var search = ""

    init(root: ProductRoot, agent: DoppAgent? = nil) {
        self.root = root
        self.agent = agent ?? root.doppAgent
        service = root.service
        _observation = StateObject(wrappedValue: NotificationPageObservation(root.collections))
    }

    var body: some View {
        let blocked =
            agent.book?.items.isEmpty == false && (agent.waitingForPhone || !service.allows(.notifications))
            && agent.items.isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker(L10n.render("보기"), selection: $agent.page) {
                    Text(L10n.render("챙긴 일")).tag(DoppPage.auto)
                    Text(L10n.render("분류")).tag(DoppPage.sorted)
                    Text(L10n.render("규칙")).tag(DoppPage.rules)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if agent.page == .rules {
                    if !blocked && agent.book?.items.isEmpty == false {
                        TextField(L10n.render("모아둔 알림 검색"), text: $search).textFieldStyle(.roundedBorder).frame(
                            maxWidth: 220)
                    }
                    Button {
                        editor = DoppRule()
                    } label: {
                        Label(L10n.render("규칙 추가"), systemImage: "plus")
                    }
                    .disabled(agent.book == nil)
                }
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
            } else if agent.waitingForPhone && agent.page == .rules && !blocked {
                HStack {
                    Label(L10n.render("폰 연결과 알림 권한을 확인한 뒤 예약한 작업을 계속합니다."), systemImage: "clock")
                    Spacer()
                }.foregroundStyle(.secondary).padding(14)
                Divider()
            }
            if let book = agent.book {
                switch agent.page {
                case .auto:
                    DoppAutoPage(
                        agent: agent, settings: agent.autoSettings,
                        onPhone: { source in
                            root.collections.notifications.contains { DoppNotice.fingerprint($0) == source }
                        }, collections: root.collections, accent: service.preferences.policy.accentColor)
                case .sorted:
                    DoppSortedPage(
                        agent: agent, settings: agent.autoSettings, collections: root.collections,
                        accent: service.preferences.policy.accentColor)
                case .rules:
                    DoppRulesPage(
                        root: root, agent: agent, book: book, search: search, blocked: blocked,
                        revision: observation.state.revision, accent: service.preferences.policy.accentColor,
                        editor: $editor, removing: $removing, plan: $plan)
                }
            } else if service.mainDeviceID == nil {
                DoppNote(text: L10n.render("폰을 연결해 주세요.")) {
                    Button(L10n.render("연결 설정")) { SettingsNavigator.open(.connection) }
                }
            } else if agent.issue == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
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
        .onChange(of: agent.book?.device) { _, _ in
            editor = nil
            plan = nil
            removing = nil
            search = ""
            agent.openNotice = nil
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
                HStack(spacing: 12) {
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
