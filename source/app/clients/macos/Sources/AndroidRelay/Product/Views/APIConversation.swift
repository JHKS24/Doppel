import AndroidRelayCore
import AppKit
import SwiftUI

struct APIConversation: View {
    @ObservedObject var accounts: AIConnections
    @FocusState private var focused: Bool
    @State private var scope = false
    @State private var sharing = false
    @State private var memory = false
    @State private var usage: AIConnection?
    @State private var plan: DoppPlan?
    @State private var feedback: String?
    let settings: () -> Void
    private var root: ProductRoot? { APIManagerWindow.shared.root }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Image(systemName: "sparkle").foregroundStyle(.secondary)
                Text("Dopp").font(.title3.bold())
                Spacer()
                if let root {
                    Button {
                        DoppActivityWindow.shared.open(root)
                    } label: {
                        Label(L10n.render("Dopp 알림"), systemImage: "tray.full")
                    }.help(L10n.render("Dopp 알림"))
                }
                Button {
                    if accounts.clearChat() {
                        feedback = nil
                        focused = true
                    }
                } label: {
                    Label(L10n.render("새 대화"), systemImage: "square.and.pencil")
                }.disabled(accounts.messages.isEmpty && accounts.draft.isEmpty && !accounts.running).help(
                    L10n.render("새 대화"))
                Button(action: settings) { Label(L10n.render("API 관리"), systemImage: "gearshape") }.help(
                    L10n.render("API 관리"))
            }.buttonStyle(RelayToolbarIconStyle())
                .frame(height: 52).padding(.horizontal, RelayMetrics.Spacing.xxl).background(.bar)
            Divider()
            if let item = accounts.selected {
                if accounts.messages.isEmpty {
                    VStack(spacing: RelayMetrics.Spacing.xl) {
                        Text(L10n.render("무엇을 도와드릴까요?")).font(.title2.bold())
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            Button(L10n.render("연결 문제")) {
                                if accounts.draft.isEmpty { accounts.draft = L10n.render("폰 연결이 자꾸 끊겨요.") }
                                scope = true
                            }
                            Button(L10n.render("알림 정리")) {
                                if let root { DoppActivityWindow.shared.open(root, page: .rules) }
                            }
                            Button(L10n.render("일정 추가"), systemImage: "plus") { startPlan(event: true) }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    transcript
                }
                if let issue = accounts.notice {
                    Label(issue, systemImage: "exclamationmark.triangle.fill").font(.callout)
                        .foregroundStyle(RelayStatusColor.danger).padding(.horizontal, RelayMetrics.Spacing.xxl)
                }
                if let receipt = accounts.reminderReceipt {
                    DoppReminderReceipt(
                        text: receipt.text, undo: receipt.id.map { id in { undoReminder(id, device: receipt.device) } }
                    ).padding(.horizontal, RelayMetrics.Spacing.xxl)
                } else if let feedback {
                    DoppReminderReceipt(text: feedback, undo: nil).padding(.horizontal, RelayMetrics.Spacing.xxl)
                }
                composer(item).padding(RelayMetrics.Spacing.xl)
            } else {
                Button(L10n.render("API 관리"), action: settings).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 406, idealWidth: 540, minHeight: 414, idealHeight: 620)
        .sheet(item: $plan) { draft in
            DoppPlanReview(plan: draft) { added in
                accounts.reminderReceipt = nil
                feedback = added.isEvent ? L10n.render("캘린더에 추가됨") : L10n.render("미리 알림에 추가됨")
            }
        }
        .sheet(item: $usage) { item in DoppUsagePanel(account: item, accounts: accounts) }
        .task(id: accounts.selectedID) {
            if let item = accounts.selected, item.provider.publicModels, accounts.catalogues[item.id] == nil {
                await accounts.refresh(item)
            }
        }
        .onChange(of: accounts.selectedID) { _, _ in
            feedback = nil
            focused = true
        }
        .onChange(of: accounts.reminderRequest) { _, _ in feedback = nil }
        .onChange(of: accounts.running, initial: true) { _, busy in if !busy { focused = true } }
    }

    private var transcript: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                    ForEach(accounts.messages) { line in
                        Text(verbatim: line.text)
                            .textSelection(.enabled).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                            .padding(line.isUser ? 12 : 0)
                            .background(
                                line.isUser ? Color.primary.opacity(0.085) : .clear,
                                in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card)
                            )
                            .padding(line.isUser ? .leading : .trailing, 28)
                            .frame(maxWidth: .infinity, alignment: line.isUser ? .trailing : .leading)
                            .contextMenu {
                                Button(L10n.render("복사")) {
                                    Task {
                                        let copied = await ClipboardPrivacy.writeReceivedText(
                                            line.text, oneTimeSensitive: true)
                                        accounts.reminderReceipt = nil
                                        feedback = copied ? L10n.render("복사했어요.") : L10n.render("복사하지 못했어요.")
                                    }
                                }
                                Button(L10n.render("일정 추가"), systemImage: "plus") {
                                    startPlan(event: true, text: line.text)
                                }
                                Button(L10n.render("미리 알림 추가"), systemImage: "plus") {
                                    startPlan(event: false, text: line.text)
                                }
                            }
                    }
                    if accounts.running {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(accounts.compressing ? L10n.render("이전 대화를 요약하는 중") : L10n.render("답변을 기다리는 중"))
                        }.foregroundStyle(.secondary).font(.callout)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(RelayMetrics.Spacing.xxl)
            }
            .onChange(of: accounts.messages.last?.id, initial: true) { _, _ in scroll.scrollTo("end", anchor: .bottom) }
        }
    }

    private var attached: [String] {
        var context: [String] = []
        if accounts.includeScreenName {
            context.append(L10n.render("화면 이름") + "  " + ShellNavigation.shared.selection.title)
        }
        if accounts.includePhoneState, let root {
            context.append(L10n.render("폰 연결 상태") + "  " + root.connectionLine())
        }
        if let diagnostics = accounts.diagnosticsAttachment { context.append(diagnostics) }
        return context
    }

    private func composer(_ item: AIConnection) -> some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            HStack {
                Button {
                    scope = true
                } label: {
                    let labels = [
                        accounts.includeManual ? L10n.render("사용 안내") : nil,
                        accounts.includeScreenName ? L10n.render("화면 이름") : nil,
                        accounts.includePhoneState ? L10n.render("폰 상태") : nil,
                        accounts.diagnosticsAttachment != nil ? L10n.render("진단 요약") : nil,
                    ].compactMap { $0 }
                    Label(
                        labels.isEmpty ? L10n.render("대화만") : labels.joined(separator: ", "), systemImage: "paperclip"
                    )
                    .lineLimit(1).truncationMode(.tail)
                }.disabled(accounts.running).popover(isPresented: $scope) {
                    if let root { DoppAttachments(accounts: accounts, root: root) }
                }
                Spacer(minLength: RelayMetrics.Spacing.m)
                Button {
                    memory = true
                } label: {
                    Label(
                        accounts.context.through == 0 ? L10n.render("대화 맥락") : L10n.render("이전 대화 요약"),
                        systemImage: "text.alignleft")
                }.popover(isPresented: $memory) { DoppMemoryPanel(accounts: accounts) }
            }.buttonStyle(RelayActionButtonStyle())
            VStack(spacing: RelayMetrics.Spacing.m) {
                TextField(L10n.render("Dopp에 질문하기"), text: $accounts.draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(2...7).focused($focused).disabled(!accounts.canEditDraft)
                    .onSubmit { submit() }
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Menu {
                        Button(L10n.render("일정 추가"), systemImage: "plus") { startPlan(event: true) }
                        Button(L10n.render("미리 알림 추가"), systemImage: "plus") { startPlan(event: false) }
                        if let root {
                            Button(L10n.render("규칙 관리")) { DoppActivityWindow.shared.open(root, page: .rules) }
                            Divider()
                            Button(L10n.render("대화 이어가기")) { sharing = true }
                        }
                    } label: {
                        Label(L10n.render("작업 추가"), systemImage: "plus").labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L10n.render("작업 추가"))
                    .popover(isPresented: $sharing) {
                        if let root {
                            DoppSharingControl(root: root).padding(RelayMetrics.Spacing.xxl).frame(width: 270)
                        }
                    }
                    if let fraction = accounts.lastChatUsage?.cacheFraction {
                        let value = fraction.formatted(.percent.precision(.fractionLength(0...1)))
                        Button(L10n.render("캐시 \(value)")) { usage = item }
                            .buttonStyle(RelayActionButtonStyle()).fixedSize()
                            .help(L10n.render("직전 답변에 사용한 입력 토큰 중 캐시에서 읽은 비율입니다."))
                    }
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(accounts.connected) { value in
                            Button(value.title + "  " + value.model) { accounts.select(value.id) }
                                .disabled(value.id == item.id || value.model.isEmpty)
                        }
                        Divider()
                        Button(L10n.render("사용량과 한도")) { usage = item }
                        Button(L10n.render("API 관리"), action: settings)
                    } label: {
                        Text(item.title + "  /  " + String(item.model.split(separator: "/").last ?? "")).lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 300, alignment: .trailing).help(item.model).disabled(accounts.running)
                    Button {
                        if accounts.running { accounts.stop() } else { submit() }
                    } label: {
                        Label(
                            accounts.running ? L10n.render("중지") : L10n.render("보내기"),
                            systemImage: accounts.running ? "stop.fill" : "arrow.up"
                        ).labelStyle(.iconOnly)
                    }.buttonStyle(RelayActionButtonStyle(prominent: true)).buttonBorderShape(.circle)
                        .disabled(
                            !accounts.running
                                && (accounts.reminderRequest != nil
                                    || accounts.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        )
                }
            }.padding(RelayMetrics.Spacing.xl).background(
                Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
        }
    }

    private func submit() {
        guard accounts.reminderRequest == nil, !accounts.running,
            !accounts.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        feedback = nil
        let draft = accounts.draft
        if let root, let request = DoppChatShortcut.request(draft) {
            accounts.addReminder(request, agent: root.doppAgent, for: root.doppAgent.selected, sent: draft)
            return
        }
        accounts.reminderReceipt = nil
        accounts.send(extra: attached.isEmpty ? nil : attached.joined(separator: "\n"))
    }

    private func undoReminder(_ id: UUID, device: String?) {
        Task {
            let result = await DoppChatShortcut.undo(id, agent: root?.doppAgent, for: device)
            if accounts.reminderReceipt?.id == id { accounts.reminderReceipt = result }
        }
    }

    private func startPlan(event: Bool, text: String? = nil) {
        let draft = accounts.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = text ?? (draft.isEmpty ? accounts.messages.last(where: \.isUser)?.text ?? "" : draft)
        let title =
            source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first {
                !$0.isEmpty
            } ?? ""
        plan = DoppPlan(text: source, title: String(title.prefix(80)), isEvent: event)
    }
}

@MainActor final class APIChatWindow {
    static let shared = APIChatWindow()
    private var window: NSWindow?

    func close() { window?.orderOut(nil) }

    func open() {
        if AIConnections.shared.selected?.model.isEmpty == true {
            APIManagerWindow.shared.open()
            return
        }
        if window == nil {
            let view = APIConversation(accounts: .shared) {
                APIManagerWindow.shared.open()
            }
            let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
            panel.title = "Dopp"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.minSize = .init(width: 432, height: 460)
            panel.setContentSize(.init(width: 540, height: 620))
            panel.center()
            panel.setFrameAutosaveName("Doppel.APIChat")
            window = panel
            CloseCoordinator.shared.register(panel, as: .window)
        }
        SettingsNavigator.activateForNavigation { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }
}

struct DoppelConversationButton: View {
    let root: ProductRoot
    let origin: HelperOrigin
    @ObservedObject private var accounts = AIConnections.shared

    var body: some View {
        if accounts.selected != nil {
            Button {
                APIChatWindow.shared.open()
            } label: {
                Image(systemName: "sparkle")
            }.help(L10n.render("API 대화 열기")).accessibilityLabel(L10n.render("API 대화 열기"))
        } else {
            HelperOpenButton(root: root, origin: origin)
        }
    }
}
