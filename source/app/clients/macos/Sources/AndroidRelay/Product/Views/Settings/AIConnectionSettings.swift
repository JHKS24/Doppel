import AndroidRelayCore
import SwiftUI

struct AIConnectionSettings: View {
    let root: ProductRoot
    @ObservedObject var accounts: AIConnections
    @ObservedObject var prefs: ProductPreferences
    @ObservedObject private var model = HelperScreenModel.shared
    @ObservedObject private var selection = SettingsSelectionState.shared
    @State private var advanced = false

    var body: some View {
        VStack(spacing: 0) {
            if advanced {
                HStack {
                    Button {
                        if inside { model.settingsRoute = .main } else { advanced = false }
                    } label: {
                        Label(inside ? L10n.render("OpenAI 도구와 권한") : "Dopp", systemImage: "chevron.left")
                    }.keyboardShortcut("[", modifiers: .command)
                    Spacer()
                    manage
                }.padding(.horizontal, RelayMetrics.Spacing.xxl).frame(height: 48)
                Divider()
                HelperSettingsPage(model: model, prefs: prefs)
            } else {
                Form {
                    Section(L10n.render("대화 서비스")) {
                        SettingsAdaptiveRow {
                            SettingsExplanation(
                                title: accounts.selected?.title ?? model.doppRouteTitle,
                                detail: accounts.selected.map { $0.model.isEmpty ? L10n.render("모델 선택") : $0.model }
                                    ?? model.doppSummary)
                        } trailing: {
                            HStack(spacing: RelayMetrics.Spacing.m) {
                                if accounts.selected != nil || model.settings.plan.signedIn || model.settings.keySaved {
                                    Button {
                                        APIManagerWindow.shared.openChat()
                                    } label: {
                                        Label(L10n.render("대화 열기"), systemImage: "message")
                                    }
                                }
                                if Self.signsIn(connected: !accounts.connected.isEmpty, settings: model.settings) {
                                    Button(L10n.render("로그인")) { APIManagerWindow.shared.open() }.buttonStyle(
                                        RelayActionButtonStyle())
                                } else {
                                    manage
                                }
                            }
                        }.settingsSearchTarget("helper-providers")
                    }
                    Section(L10n.render("대화 이어가기")) {
                        DoppSharingControl(root: root)
                    }
                    Section(L10n.render("알림")) {
                        DoppAutoSwitch(
                            settings: root.doppAgent.autoSettings, reminders: root.doppAgent.reminders,
                            collections: root.collections
                        )
                        .settingsSearchTarget("helper-notification-auto")
                        DoppPhoneSwitch(settings: root.doppAgent.autoSettings, phone: root.doppPhone)
                            .settingsSearchTarget("helper-notification-phone")
                        LabeledContent(L10n.render("Dopp 알림")) {
                            Button(L10n.render("열기")) { DoppActivityWindow.shared.open(root) }
                        }.settingsSearchTarget("helper-notification-rules")
                    }
                    Section {
                        DoppMemorySummary(agent: root.doppAgent, collections: root.collections, phone: root.phone)
                            .settingsSearchTarget("helper-dopp-memory")
                    }
                    Section {
                        Button {
                            advanced = true
                        } label: {
                            HStack {
                                Text(L10n.render("OpenAI 도구와 권한"))
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.frame(minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
                        }.buttonStyle(.plain).settingsSearchTarget("helper-tools")
                        Button {
                            model.settingsRoute = .usage
                            advanced = true
                        } label: {
                            HStack {
                                Text(L10n.render("사용 내역"))
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.frame(minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
                        }.buttonStyle(.plain).settingsSearchTarget("helper-usage")
                    }
                }
            }
        }
        .onChange(of: selection.selectionID, initial: true) { _, _ in
            guard let id = selection.location.itemID, id.hasPrefix("helper-") else { return }
            model.settingsRoute = id == "helper-usage" ? .usage : .main
            let place = Self.place(of: id)
            advanced = place == .tools
            guard place != .tools, place != .page, selection.opensWindow() else { return }
            if place == .rules {
                DoppActivityWindow.shared.open(root, page: .rules)
            } else {
                APIManagerWindow.shared.open()
            }
        }
        .onChange(of: model.settingsRoute, initial: true) { _, _ in
            if model.settingsRoute != .main { advanced = true }
        }
    }

    private var inside: Bool { Self.isInside(model.settingsRoute) }

    static func isInside(_ route: HelperSettingsRoute) -> Bool { ![.main, .key].contains(route) }

    static func signsIn(connected: Bool, settings: HelperSettingsState) -> Bool {
        !connected && !settings.plan.signedIn && !settings.hasKey
    }

    enum Place { case page, tools, rules, connections }

    static func place(of item: String) -> Place {
        switch item {
        case "helper-notification-auto", "helper-notification-phone", "helper-dopp-memory": .page
        case "helper-notification-rules": .rules
        case "helper-providers", "helper-chatgpt", "helper-key", "helper-model": .connections
        default: .tools
        }
    }

    private var manage: some View {
        Button(L10n.render("API 관리")) { APIManagerWindow.shared.open() }.buttonStyle(RelayActionButtonStyle())
    }
}

extension HelperScreenModel {
    var doppRoute: HelperRoute {
        if settings.hasKey && !settings.plan.signedIn { return .apiKey }
        if !settings.hasKey { return .chatgptPlan }
        return settings.nextRoute ?? settings.credentialOrder
    }
    var doppRouteTitle: String { doppRoute == .apiKey ? "OpenAI API" : "ChatGPT" }
    var doppSummary: String {
        if !settings.plan.signedIn && !settings.keySaved {
            return settings.hasKey ? HelperWords.keyStatus(settings.key) : L10n.render("로그인 필요")
        }
        return selectedModelName ?? L10n.render("모델과 추론")
    }
}

@MainActor final class APIManagerWindow {
    static let shared = APIManagerWindow()
    private var window: NSWindow?
    weak var root: ProductRoot?

    func openChat() {
        if AIConnections.shared.selected != nil {
            APIChatWindow.shared.open()
        } else if let root {
            HelperPanelPresenter.shared.open(root: root, from: .settings, near: window)
        }
    }

    func open() {
        if window?.isVisible != true && window?.isMiniaturized != true {
            window = nil
            let model = HelperScreenModel.shared
            let first =
                AIConnections.shared.connected.isEmpty && !model.settings.keySaved && !model.settings.plan.signedIn
            let view = APIManager(
                accounts: .shared, model: model,
                expand: { [weak self] in
                    guard let panel = self?.window, panel.frame.height < 392 else { return }
                    var frame = panel.frame
                    frame.origin.y = frame.maxY - 408
                    frame.size.height = 408
                    panel.setFrame(frame, display: true, animate: true)
                })
            let panel = NSWindow(contentViewController: NSHostingController(rootView: view.productLocalization()))
            panel.title = L10n.render("API 관리")
            panel.isReleasedWhenClosed = false
            panel.minSize = .init(width: 496, height: 194)
            panel.setContentSize(.init(width: 550, height: first ? 168 : 334))
            panel.center()
            panel.setFrameAutosaveName("DoppAPIManager")
            window = panel
            CloseCoordinator.shared.register(panel, as: .window)
        }
        SettingsNavigator.activateForNavigation { NSApp.activate(ignoringOtherApps: true) }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
}

struct APIManager: View {
    @ObservedObject var accounts: AIConnections
    @ObservedObject var model: HelperScreenModel
    var expand: () -> Void = {}
    @State private var editor: AIProvider?
    @State private var editing: AIConnection?
    @State private var removing: AIConnection?
    @State private var signingOut: AIConnection?
    @State private var nativeKey = false
    @State private var nativeUsage = false
    @State private var removeKey = false
    @State private var logout = false
    @State private var waitingForPlan = false
    @State private var waitingForKey = false
    @State private var pendingRoute: HelperRoute?
    @State private var issue: String?
    @State private var modelList = false
    @State private var usageItem: AIConnection?
    @State private var manualModel = ""

    private var active: AIConnection? { accounts.selected }
    private var route: HelperRoute { waitingForPlan ? .chatgptPlan : model.doppRoute }
    private var plan: HelperScreenPlan { model.settings.plan }
    private var nativeReady: Bool { plan.signedIn || model.settings.hasKey }
    private var otherNative: [HelperRoute] {
        HelperRoute.allCases.filter { item in
            (active != nil || item != route) && (item == .chatgptPlan ? plan.signedIn : model.settings.hasKey)
        }
    }
    private var others: [AIConnection] { accounts.connected.filter { $0.id != active?.id } }
    private var otherCount: Int { others.count + otherNative.count }
    private var needsSelection: Bool { active == nil && !nativeReady && !others.isEmpty && !waitingForPlan }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Dopp", systemImage: "sparkle").font(.title2.bold())
                Spacer()
                if otherCount > 0 && !needsSelection {
                    Menu {
                        ForEach(otherNative, id: \.rawValue) { entry in
                            Button(entry == .chatgptPlan ? "ChatGPT" : "OpenAI API") { useNative(entry) }
                        }
                        ForEach(others) { item in Button(item.title + "  " + item.model) { accounts.select(item.id) } }
                    } label: {
                        Text(L10n.render("연결 전환"))
                    }.fixedSize()
                }
                addMenu
            }.padding(.horizontal, RelayMetrics.Spacing.xxxl).frame(height: 56)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                    if waitingForPlan || plan.sign == .signingIn {
                        openAI
                    } else if let item = active {
                        current(item)
                    } else if nativeReady || others.isEmpty {
                        openAI
                    }
                    if let issue { warning(issue) }
                    if needsSelection {
                        Text(L10n.render("연결 선택")).font(.headline)
                        otherConnections
                    }
                }.padding(RelayMetrics.Spacing.xxxl)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 496, idealWidth: 550, minHeight: 160, idealHeight: 366)
        .sheet(item: $editor) { service in
            AIConnectionEditor(accounts: accounts, existing: nil, initial: service)
        }
        .sheet(item: $usageItem) { DoppUsagePanel(account: $0, accounts: accounts) }
        .sheet(item: $editing) { account in AIConnectionEditor(accounts: accounts, existing: account) }
        .sheet(isPresented: $nativeUsage) {
            if let engine = APIManagerWindow.shared.root?.helper {
                DoppOpenAIUsage(model: model, route: route, engine: engine)
            } else {
                Button(L10n.render("닫기")) { nativeUsage = false }.relayCancelAction().padding(RelayMetrics.Spacing.xl)
            }
        }
        .sheet(isPresented: $nativeKey) { DoppOpenAIKey(model: model) }
        .helperPlanNotice(model: model, place: .settings)
        .confirmationDialog(L10n.render("OpenAI API 키를 삭제할까요?"), isPresented: $removeKey, titleVisibility: .visible) {
            Button(L10n.render("삭제"), role: .destructive) { model.actions?.deleteKey() }
        }
        .confirmationDialog(L10n.render("ChatGPT에서 로그아웃할까요?"), isPresented: $logout, titleVisibility: .visible) {
            Button(L10n.render("로그아웃"), role: .destructive) { model.actions?.signOutChatGPT() }
        }
        .confirmationDialog(
            L10n.render("이 연결과 저장한 키를 지울까요?"),
            isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { item in
            Button(L10n.render("삭제"), role: .destructive) { Task { await disconnect(item, remove: true) } }
        } message: { item in
            if let note = stopNote(item) { Text(note) }
        }
        .confirmationDialog(
            L10n.render("이 Mac에서 로그아웃할까요?"),
            isPresented: .init(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
            titleVisibility: .visible, presenting: signingOut
        ) { item in
            Button(L10n.render("로그아웃"), role: .destructive) { Task { await disconnect(item, remove: false) } }
        } message: { item in
            Text(
                [
                    L10n.render("저장된 로그인 정보를 지웁니다. 서비스 계정의 권한은 유지됩니다."),
                    item.provider == .openRouter ? nil : L10n.render("이 연결에는 다시 로그인할 수 없어요."), stopNote(item),
                ].compactMap { $0 }.joined(separator: " "))
        }
        .task(id: active?.id) {
            issue = nil
            if let active {
                await accounts.refresh(active)
            } else if nativeReady && !model.settings.catalogRefreshing {
                model.actions?.refreshModels()
            }
        }
        .onChange(of: plan.sign) { _, sign in
            if waitingForPlan && sign == .signedIn {
                waitingForPlan = false
                useNative(.chatgptPlan)
            }
            if sign == .signedOut || sign == .signInRequired || sign == .scopeMissing {
                waitingForPlan = false
                if active != nil, let problem = plan.problem { issue = HelperWords.signInProblem(problem) }
            }
        }
        .onChange(of: model.accounts) { _, _ in
            if let pendingRoute { chooseNativeModel(pendingRoute) }
        }
        .onChange(of: model.keySave) { _, state in
            if state == .saved && waitingForKey {
                waitingForKey = false
                useNative(.apiKey)
            }
        }
        .onChange(of: nativeKey) { _, open in if !open { waitingForKey = false } }
        .onChange(of: accounts.selectedID) { _, id in
            manualModel = ""
            if id != nil { pendingRoute = nil }
        }
        .onChange(of: nativeReady || active != nil || plan.problem != nil) { _, ready in if ready { expand() } }
    }

    private var addMenu: some View {
        Menu {
            if !plan.signedIn && plan.sign != .signingIn {
                Button(L10n.render("ChatGPT로 로그인"), action: login).disabled(model.actions == nil)
                if plan.canSignOut { Button("ChatGPT  " + L10n.render("로그아웃")) { logout = true } }
            }
            if !model.settings.keySaved { Button(L10n.render("OpenAI API 키")) { openKey() } }
            ForEach(accounts.accounts.filter { !$0.isConnected }) { item in
                if item.isOAuth && item.provider != .openRouter {
                    Button(item.title + "  " + L10n.render("연결 삭제")) { removing = item }
                } else {
                    Button(item.title + "  " + L10n.render("다시 로그인")) { editing = item }
                }
            }
            Divider()
            ForEach(AIProvider.allCases) { service in Button(service.title) { editor = service } }
        } label: {
            Label(L10n.render("연결 추가"), systemImage: "plus")
        }.fixedSize().disabled(waitingForPlan)
    }

    private var otherConnections: some View {
        VStack(spacing: 0) {
            ForEach(otherNative, id: \.self) { entry in
                otherRow(
                    entry == .chatgptPlan ? "ChatGPT" : "OpenAI", entry == .chatgptPlan ? "OAuth" : L10n.render("API 키")
                ) {
                    useNative(entry)
                }
            }
            ForEach(others) { item in
                otherRow(item.title, item.provider.acceptsOAuth ? item.loginTitle + "  " + item.model : item.model) {
                    accounts.select(item.id)
                }
            }
        }
    }

    private func otherRow(_ name: String, _ detail: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(name).fontWeight(.medium)
            Text(detail).lineLimit(1).foregroundStyle(RelayStatusColor.supporting)
            Spacer()
            Button(L10n.render("사용"), action: action).buttonStyle(RelayActionButtonStyle())
        }.frame(minHeight: 44)
    }

    private func title(_ name: String, mode: String) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(name).font(.headline).lineLimit(1)
            Text(mode).font(.callout.weight(.medium)).foregroundStyle(RelayStatusColor.supporting)
            Spacer()
        }
    }

    private var openAI: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack {
                title(
                    route == .chatgptPlan ? "ChatGPT" : "OpenAI API",
                    mode: route == .chatgptPlan ? "OAuth" : L10n.render("API 키"))
                if nativeReady && !waitingForPlan {
                    Button(route == .chatgptPlan ? L10n.render("사용량") : L10n.render("사용량과 한도")) { nativeUsage = true }
                        .disabled(APIManagerWindow.shared.root?.helper == nil)
                }
                if !nativeReady && plan.sign != .signingIn {
                    if plan.canSignOut { Button(L10n.render("로그아웃")) { logout = true } }
                    Button(action: login) {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            Text(L10n.render("로그인")).font(.body.weight(.semibold))
                            Image(systemName: "arrow.up.right").font(.callout)
                        }
                        .padding(.horizontal, RelayMetrics.Spacing.xl).frame(height: 30).foregroundStyle(.white)
                        .background(
                            Color(red: 0.11, green: 0.36, blue: 0.77),
                            in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                    }.buttonStyle(.plain).disabled(model.actions == nil).accessibilityLabel(L10n.render("ChatGPT로 로그인"))
                }
            }
            if nativeReady && !waitingForPlan {
                if route == .chatgptPlan, let email = plan.email {
                    Text(email).foregroundStyle(RelayStatusColor.supporting)
                }
                if route == .apiKey {
                    Text(HelperWords.keyStatus(model.settings.key)).foregroundStyle(RelayStatusColor.supporting)
                }
                Divider()
                nativeModel
                if model.checkedAccount == route && !model.efforts.isEmpty {
                    HStack {
                        Text(L10n.render("추론 강도"))
                        Spacer()
                        DoppChoice(
                            title: HelperWords.effort(model.effort), options: model.efforts.map(\.effort),
                            label: { HelperWords.effort($0) }
                        ) { model.actions?.chooseEffort($0) }
                    }
                }
            }
            if let problem = plan.problem, plan.sign != .signingIn { warning(HelperWords.signInProblem(problem)) }
            if plan.notEligible || plan.sign == .scopeMissing { warning(L10n.render("이 계정에서는 ChatGPT 플랜을 사용할 수 없어요.")) }
            if let note = model.keyNote, !nativeKey { Text(HelperWords.keyNote(note)).font(.callout) }
            if plan.signOutUnconfirmed && !plan.signedIn { warning(HelperWords.signOutUnconfirmed) }
            if plan.sign == .signingIn {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    ProgressView().controlSize(.small)
                    Text(L10n.render("브라우저에서 로그인을 완료해 주세요."))
                    Spacer()
                    Button(L10n.render("취소")) {
                        model.actions?.cancelSignIn()
                        waitingForPlan = false
                    }
                }
            } else if nativeReady && !waitingForPlan {
                Divider()
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Spacer()
                    if route == .apiKey {
                        Button(role: .destructive) {
                            removeKey = true
                        } label: {
                            Label(L10n.render("삭제"), systemImage: "trash").foregroundStyle(RelayStatusColor.danger)
                        }.buttonStyle(RelayActionButtonStyle())
                        Button(L10n.render("키 변경"), action: openKey)
                    } else {
                        Button(L10n.render("로그아웃")) { logout = true }
                        Button(L10n.render("다시 로그인"), action: login)
                    }
                    Button(L10n.render("대화 열기")) { APIManagerWindow.shared.openChat() }.buttonStyle(
                        RelayActionButtonStyle(prominent: true))
                }
            }
        }.padding(RelayMetrics.Spacing.xxl).background(
            Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
    }

    private var nativeModel: some View {
        let choices = model.accounts.first { $0.route == route }?.models ?? []
        return HStack {
            Text(L10n.render("모델"))
            Spacer()
            DoppChoice(
                title: model.checkedAccount == route
                    ? (model.selectedModelName ?? L10n.render("모델 선택")) : L10n.render("모델 선택"),
                options: choices.map(\.id), label: { id in choices.first { $0.id == id }?.name ?? id },
                reload: { model.actions?.refreshModels() }
            ) { model.actions?.chooseModel($0, account: route) }
            .disabled(model.settings.catalogRefreshing)
        }
    }

    private func current(_ item: AIConnection) -> some View {
        let list = accounts.catalogues[item.id] ?? []
        let chosen = list.first { $0.id == item.model }
        let loading = accounts.loading.contains(item.id)
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack {
                title(item.title, mode: item.loginTitle)
                Button(L10n.render("사용량과 한도")) { usageItem = item }
            }
            Divider()
            HStack {
                Text(L10n.render("모델"))
                Spacer(minLength: 8)
                if loading && list.isEmpty {
                    ProgressView().controlSize(.small)
                    Text(L10n.render("목록 불러오는 중")).foregroundStyle(.secondary)
                } else if list.isEmpty && item.provider == .compatible {
                    TextField(item.model.isEmpty ? L10n.render("모델 ID") : item.model, text: $manualModel)
                        .textFieldStyle(.roundedBorder).frame(width: 196)
                    Button(L10n.render("사용")) {
                        let id = manualModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        accounts.changeModel(
                            item, to: AIModel(id: id, wire: item.provider.wire, efforts: [], reasoningSupported: nil),
                            effort: nil)
                        manualModel = ""
                    }.disabled(manualModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button {
                        modelList = true
                    } label: {
                        DoppChoiceLabel(title: item.model.isEmpty ? L10n.render("모델 선택") : item.model)
                    }.buttonStyle(.plain).disabled(list.isEmpty)
                        .popover(isPresented: $modelList) {
                            AIModelPicker(
                                options: list, selected: item.model,
                                refresh: {
                                    modelList = false
                                    Task { await accounts.refresh(item) }
                                }
                            ) { option in
                                accounts.changeModel(
                                    item, to: option, effort: option.id == item.model ? item.effort : nil)
                                modelList = false
                            }
                        }
                }
            }
            if chosen == nil, !list.isEmpty, !item.model.isEmpty { warning(L10n.render("목록에 없는 모델이에요")) }
            if let chosen {
                AIEffortChoice(
                    model: chosen,
                    effort: Binding(get: { item.effort }, set: { accounts.changeModel(item, to: chosen, effort: $0) }))
            }
            if let problem = accounts.catalogueIssue[item.id] {
                HStack {
                    warning(problem)
                    Spacer()
                    Button(L10n.render("다시 시도")) { Task { await accounts.refresh(item) } }.disabled(loading)
                }
            }
            Divider()
            HStack(spacing: RelayMetrics.Spacing.l) {
                Spacer()
                Button(role: .destructive) {
                    removing = item
                } label: {
                    Label(L10n.render("삭제"), systemImage: "trash").foregroundStyle(RelayStatusColor.danger)
                }.buttonStyle(RelayActionButtonStyle())
                if item.isOAuth { Button(L10n.render("로그아웃")) { signingOut = item } }
                Button(item.isOAuth ? L10n.render("다시 로그인") : L10n.render("키 변경")) { editing = item }
                Button(L10n.render("대화 열기")) { APIChatWindow.shared.open() }.buttonStyle(
                    RelayActionButtonStyle(prominent: true)
                ).disabled(item.model.isEmpty)
            }
        }.padding(RelayMetrics.Spacing.xxl).background(
            Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(RelayStatusColor.warning).fixedSize(horizontal: false, vertical: true)
    }

    private func stopNote(_ item: AIConnection) -> String? {
        AIConnections.stopNote(item.id, rules: APIManagerWindow.shared.root?.doppAgent.book?.rules ?? [])
    }

    private func openKey() {
        nativeKey = true
        waitingForKey = true
    }
    private func login() {
        issue = nil
        waitingForPlan = true
        model.signInStartedFrom = .settings
        model.actions?.signInWithChatGPT()
    }

    private func useNative(_ route: HelperRoute) {
        accounts.select(nil)
        model.actions?.setCredentialOrder(route)
        chooseNativeModel(route)
        if !model.settings.catalogRefreshing { model.actions?.refreshModels() }
    }

    private func chooseNativeModel(_ route: HelperRoute) {
        let options = model.accounts.first(where: { $0.route == route })?.models ?? []
        guard let option = options.first(where: { $0.id == model.selectedModelID }) ?? options.first else {
            pendingRoute = route
            return
        }
        pendingRoute = nil
        if model.checkedAccount != route || model.selectedModelID != option.id {
            model.actions?.chooseModel(option.id, account: route)
        }
    }

    private func disconnect(_ item: AIConnection, remove: Bool) async {
        do {
            if remove { try await accounts.delete(item) } else { try await accounts.logOut(item) }
        } catch { issue = AIConnections.message(for: error) }
    }
}
