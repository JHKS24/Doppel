import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor final class HelperEngineAdapter: HelperScreenActions {
    private static var waiting: AnyCancellable?
    private static var startFailure: AnyCancellable?
    private(set) static var current: HelperEngineAdapter?

    static func install(root: ProductRoot) {
        guard waiting == nil, current == nil else { return }
        waiting = root.$helper.compactMap { $0 }.first().sink { [weak root] controller in
            guard let root else { return }
            let adapter = HelperEngineAdapter(root: root, engine: controller)
            current = adapter
            HelperScreenModel.shared.actions = adapter
            adapter.render()
            waiting = nil
            startFailure = nil
        }
        HelperScreenModel.shared.restart = { [weak root] in Task { await root?.startHelper() } }
        startFailure = root.$helperFailure.sink { failure in
            guard current == nil else { return }
            HelperScreenModel.shared.block = failure == nil ? nil : .startFailed
        }
    }

    private weak var root: ProductRoot?
    private let engine: HelperController
    private let model: HelperScreenModel
    private var subscriptions = Set<AnyCancellable>()

    private var liveTurn: String?
    private var starting: Task<Void, Never>?
    private var runQuestionID: String?
    private var questionRoute: HelperRoute = .apiKey
    private var liveAnswer: HelperJSON = .null
    private var turnProposals: [String: [HelperProposal]] = [:]
    private var answerTasks: [String: Task<Void, Never>] = [:]
    private var sentPreviews: [String: HelperJSON] = [:]
    private var previewTask: Task<Void, Never>?
    @Published private var questionTexts: [String: String] = [:]
    private var monthQuestions = (total: 0, here: 0)
    private var turnPurposes: [String: String] = [:]
    private var applying = Set<String>()
    private var applyProblems: [String: HelperApplyProblem] = [:]
    private var sampleCosts = HelperSampleCosts()
    private var webSearchShown: Bool?
    private var webSearchFlips = 0
    private var refreshing = false
    private var openedSignInURL: URL?
    private var signInStarting = false
    private var cancelledSignInHere = false
    private var signInStartProblem: HelperSignInProblem?
    private var signOutUnconfirmed = false
    private var planNoticeRead = false
    private var keySaveCount = 0
    private var askedAttachmentTurn: String?
    private var turnAttachmentSource: [String: String] = [:]
    private var attachmentWork: Task<Void, Never>?
    private var runTurn: String?
    private var staleSteps = Set<String>()
    @Published private var operationUndos: [String: HelperOperationUndo] = [:]
    private var undoStates: [String: HelperUndoState] = [:]
    private var routeRows: [HelperRoute: [HelperJSON]] = [:]
    private var routeRowsCatalog: HelperJSON = .null

    init(root: ProductRoot?, engine: HelperController, model: HelperScreenModel = .shared) {
        self.root = root
        self.engine = engine
        self.model = model
        engine.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.render() }.store(
            in: &subscriptions)
        let local = engine.store.installationID
        engine.$invocation.compactMap { $0?.target }.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self, self.model.previewPresented, self.model.preview?.sent != true else { return }
            self.clearPreview()
        }.store(in: &subscriptions)
        let entries = engine.$usage.removeDuplicates()
        entries.combineLatest(engine.$budgetSummary.map { $0["month"].string }.removeDuplicates()).sink {
            [weak self] entries, month in
            self?.monthQuestions = HelperEngineMapping.questionCounts(entries, month: month, localInstallation: local)
        }.store(in: &subscriptions)
        let language = engine.objectWillChange.map { L10n.language }.prepend(L10n.language).removeDuplicates()
        engine.$usageQuestions.removeDuplicates().combineLatest(entries, $questionTexts, language).sink {
            [weak model] questions, entries, texts, _ in
            let usage = HelperEngineMapping.usageRows(
                questions, entries: entries, localInstallation: local, localDevice: .mac, texts: texts)
            if model?.usage != usage { model?.usage = usage }
        }.store(in: &subscriptions)
        engine.$failureDetail.sink { [weak self] detail in
            guard let self, let id = detail?["proposalID"].string,
                let code = detail?["code"].string.flatMap(HelperError.init(rawValue:))
            else { return }
            applyProblems[id] = HelperEngineMapping.applyProblem(code)
            refreshProposalStates(self.engine.journal, undos: operationUndos)
        }.store(in: &subscriptions)
        engine.$journal.combineLatest($operationUndos, language).sink { [weak self] rows, undos, _ in
            guard let self else { return }
            let journal = HelperEngineMapping.journalRows(
                rows, localInstallation: local, localDevice: .mac, undos: undos)
            if model.journal != journal { model.journal = journal }
            refreshProposalStates(rows, undos: undos)
        }.store(in: &subscriptions)
        model.allowlist = Self.allowlist()
        model.menuHidden = Self.loadMenuHidden()
    }

    func render() {
        var settings = HelperEngineMapping.settings(
            shared: engine.sharedSettings, summary: engine.budgetSummary,
            counts: monthQuestions, reopensAtUtcMs: engine.monthReopensAtUtcMs, catalog: engine.catalogState,
            key: keyStatus,
            refreshing: refreshing, budgetMode: budgetMode)
        HelperEngineMapping.applyCredentials(credentials, summary: engine.budgetSummary, to: &settings)
        HelperEngineMapping.applySignIn(
            engine.signIn, startProblem: signInStartProblem, cancelledHere: cancelledSignInHere,
            signOutUnconfirmed: signOutUnconfirmed, to: &settings.plan)
        if engine.localAuthority?.effectiveMode == .fullAuthority { settings.applyMode = .fullAuthority }
        settings.webSearch = webSearchShown ?? engine.webSearchEnabled
        if model.settings != settings { model.settings = settings }
        let authority = HelperEngineMapping.authority(engine.localAuthority)
        if model.authority != authority { model.authority = authority }
        let grants = HelperEngineMapping.grants(engine.standingGrants)
        if model.grants != grants { model.grants = grants }
        followSignInPage()
        let notice = engine.planNoticePending && !planNoticeRead
        if model.planNoticePending != notice { model.planNoticePending = notice }
        renderModels()
        renderLiveTurn(settings)
        let block = self.block(settings)
        if model.block != block { model.block = block }
        let attachments = composing.map(HelperEngineMapping.attachment)
        if model.attachments != attachments { model.attachments = attachments }
        renderChips()
        renderRun()
    }

    private func renderRun() {
        guard let id = runTurn, starting == nil, let index = model.turns.firstIndex(where: { $0.id == id }) else {
            return
        }
        var run = HelperEngineMapping.run(
            state: engine.currentRunState, endReason: engine.currentRunEndReason,
            steps: engine.runSteps.filter { !staleSteps.contains($0.id) }, command: engine.pendingShellApproval,
            reviewing: engine.judgeReviewInProgress, pause: engine.pendingRunAllowance)
        run.undoHere = run.state == .closed && runQuestionID != nil && engine.currentRunQuestionID == runQuestionID
        run.undo = undoStates[id]
        let value: HelperRunView? = run.isEmpty ? nil : run
        if model.turns[index].run != value { model.turns[index].run = value }
    }

    private func moveRun(to turnID: String) {
        if let previous = runTurn, let index = model.turns.firstIndex(where: { $0.id == previous }) {
            model.turns[index].run = model.turns[index].run?.settled
            if case .answer(var answer) = model.turns[index].body, case .outputLimit = answer.interruption {
                answer.interruption = .outputLimit(longerCost: nil)
                model.turns[index].body = .answer(answer)
            }
        }
        runTurn = turnID
        runQuestionID = nil
        staleSteps = Set(engine.runSteps.map(\.id))
        undoStates[turnID] = nil
        if let index = model.turns.firstIndex(where: { $0.id == turnID }) { model.turns[index].run = nil }
    }

    private var composing: [HelperAttachmentDescriptor] {
        engine.attachments.filter { $0.turnID != askedAttachmentTurn }
    }

    private func releaseAskedAttachments() async {
        guard let asked = askedAttachmentTurn, engine.attachments.contains(where: { $0.turnID == asked }) else {
            return
        }
        do { try await engine.startAttachmentTurn() } catch { askedAttachmentTurn = nil }
    }

    private func noteCarried(turnID: String) {
        let carried = engine.attachments
        if let source = carried.first?.turnID {
            askedAttachmentTurn = source
            turnAttachmentSource[turnID] = source
        }
        let items = carried.map(HelperEngineMapping.attachment)
        if let index = model.turns.firstIndex(where: { $0.id == turnID }), model.turns[index].attachments != items {
            model.turns[index].attachments = items
        }
        let left = composing.map(HelperEngineMapping.attachment)
        if model.attachments != left { model.attachments = left }
    }

    private func queueAttachmentWork(release: Bool, _ work: @escaping @MainActor () async -> Void) {
        let previous = attachmentWork
        attachmentWork = Task {
            await previous?.value
            if release { await releaseAskedAttachments() }
            await work()
            render()
        }
    }

    func addAttachments(_ sources: [HelperAttachmentSource]) {
        guard !sources.isEmpty, model.canAttach else { return }
        model.attachmentProblems = []
        model.attachmentsAdding += sources.count
        queueAttachmentWork(release: true) { [self] in
            for source in sources {
                var name: String?
                do {
                    switch source {
                    case .file(let load):
                        let url = try await load()
                        name = url.lastPathComponent
                        try await engine.addAttachment(fileURL: url)
                    case .image(let filename, let load):
                        name = filename
                        guard let data = try? await load() else {
                            throw HelperAttachmentFailure(
                                code: HelperAttachmentFailure.unreadable.code, reason: "사진을 읽지 못했어요.")
                        }
                        try await engine.addAttachment(imageData: data, name: filename)
                    }
                } catch {
                    model.attachmentProblems.append(HelperEngineMapping.attachmentProblem(error, name: name))
                }
                model.attachmentsAdding -= 1
                render()
            }
        }
    }

    func removeAttachment(_ id: String) {
        guard !model.isWorking else { return }
        model.attachmentProblems = []
        model.attachments.removeAll { $0.id == id }
        queueAttachmentWork(release: false) { [self] in
            do { try await engine.removeAttachment(id) } catch {
                model.attachmentProblems.append(HelperEngineMapping.attachmentProblem(error, name: nil))
            }
        }
    }

    private var credentials: HelperJSON { engine.credentials }

    private var hasAnswer: Bool {
        model.turns.contains { turn in
            if case .answer = turn.body { return true }
            return false
        }
    }

    private var keyStatus: HelperKeyStatus {
        let fallback: HelperKeyStatus
        switch engine.keyStatus {
        case .missing: fallback = .none
        case .available: fallback = .saved(suffix: "", checkedAt: nil)
        case .inaccessible: fallback = .unreadable
        }
        return HelperEngineMapping.keyStatus(credentials["apiKey"], fallback: fallback)
    }

    private var budgetMode: HelperBudgetMode {
        guard let root else { return .offline }
        if root.service.helperAvailable || root.mobileData.helperAvailable { return .shared }
        return root.service.status?.connected == true ? .peerOutdated : .offline
    }

    private func block(_ settings: HelperSettingsState) -> HelperBlock? {
        if credentials != .null {
            return model.isWorking ? nil : HelperEngineMapping.block(credentials["blocked"].string, settings: settings)
        }
        switch engine.keyStatus {
        case .missing: return .credentialRequired
        case .inaccessible: return .keyUnreadable
        case .available: break
        }
        if !model.isWorking, settings.monthlyLimit > 0, settings.monthLeft <= 0 {
            return .monthlyLimit(limit: settings.monthlyLimit, reopensAt: settings.monthResetsAt ?? Date())
        }
        return nil
    }

    private func renderModels() {
        sampleCosts.follow(webSearch: engine.webSearchEnabled)
        let shared = engine.sharedSettings["defaultModelEffort"]["value"]
        let selected = shared["model"].string
        let effort = HelperEffort(rawValue: shared["effort"].string ?? "") ?? .medium
        let catalogChanged = engine.catalogState != routeRowsCatalog
        if catalogChanged { readRouteRows() }
        let costs = sampleCosts.costs(at: effort)
        if catalogChanged || model.models.contains(where: { !$0.planOnly && $0.costPerQuestion != costs[$0.id] }) {
            let options = HelperEngineMapping.models(engine.catalogState, costs: costs)
            if model.models != options { model.models = options }
        }
        let models = model.models
        if model.selectedModelID != selected { model.selectedModelID = selected }
        if model.effort != effort { model.effort = effort }
        let accounts = Self.accounts(
            models, states: engine.modelAccounts, unoffered: HelperEngineMapping.unoffered(engine.catalogState))
        if model.accounts != accounts { model.accounts = accounts }
        let account = engine.defaultModelSelection?.account.flatMap { HelperRoute(rawValue: $0.rawValue) }
        if model.selectedAccount != account { model.selectedAccount = account }
        let routeRow = model.checkedAccount.flatMap { routeRows[$0]?.first { $0["id"].string == selected } }
        let row = routeRow ?? engine.catalogState["models"].array?.first { $0["id"].string == selected } ?? .null
        let efforts = HelperEngineMapping.efforts(of: row).map {
            HelperEffortOption(
                effort: $0, costPerQuestion: sampleCosts.values[HelperSampleCosts.key(selected ?? "", $0)])
        }
        if model.efforts != efforts { model.efforts = efforts }
        let source = HelperEngineMapping.effortSource(
            engine.catalogState, account: model.checkedAccount, model: selected)
        if model.effortSource != source { model.effortSource = source }
        if model.maxCost != model.settings.perQuestionCap { model.maxCost = model.settings.perQuestionCap }
        sample(models.filter { !$0.planOnly }.map(\.id), effort: effort)
        if let selected, models.first(where: { $0.id == selected })?.planOnly != true {
            sample([selected], efforts: efforts.map(\.effort))
        }
    }

    static func accounts(
        _ models: [HelperModelOption], states: [HelperModelAccount],
        unoffered: [HelperRoute: [HelperUnofferedModel]] = [:]
    ) -> [HelperAccountModels] {
        HelperRoute.allCases.map { route in
            let reason = states.first { $0.route.rawValue == route.rawValue }?.reason
            let offered = route == .chatgptPlan ? models.filter(\.onPlan) : models.filter { !$0.planOnly }
            return HelperAccountModels(
                route: route, problem: reason.map(HelperWords.accountProblem), models: offered,
                unoffered: unoffered[route] ?? [])
        }
    }

    private func readRouteRows() {
        routeRowsCatalog = engine.catalogState
        let prices = HelperEngineMapping.priceChanges(engine.catalogState)
        if model.priceChanges != prices { model.priceChanges = prices }
        sampleCosts.clear()
        Task { [weak self] in
            guard let self else { return }
            var rows: [HelperRoute: [HelperJSON]] = [:]
            for route in HelperRoute.allCases {
                guard let billing = HelperBilling(rawValue: route.rawValue) else { continue }
                rows[route] = (try? await engine.models(for: billing)) ?? []
            }
            let judges = HelperEngineMapping.judgeChoices(engine.catalogState, planRows: rows[.chatgptPlan] ?? [])
            if model.judgeChoices != judges { model.judgeChoices = judges }
            if rows != routeRows {
                routeRows = rows
                render()
            }
        }
    }

    private static let menuHiddenKey = "helper.menuHidden"

    static func loadMenuHidden(_ defaults: UserDefaults = .standard) -> [HelperRoute: Set<String>] {
        let stored = defaults.dictionary(forKey: menuHiddenKey) as? [String: [String]] ?? [:]
        return Dictionary(
            uniqueKeysWithValues: stored.compactMap { key, ids in HelperRoute(rawValue: key).map { ($0, Set(ids)) } })
    }

    static func saveMenuHidden(_ hidden: [HelperRoute: Set<String>], _ defaults: UserDefaults = .standard) {
        defaults.set(
            Dictionary(uniqueKeysWithValues: hidden.map { ($0.key.rawValue, $0.value.sorted()) }), forKey: menuHiddenKey
        )
    }

    private func sample(_ ids: [String], effort: HelperEffort) { sample(ids, efforts: [effort]) }

    private func sample(_ ids: [String], efforts: [HelperEffort]) {
        for id in ids {
            for effort in efforts {
                let key = HelperSampleCosts.key(id, effort)
                guard let ticket = sampleCosts.start(key) else { continue }
                Task { [weak self] in
                    guard let self else { return }
                    let value = try? await engine.sampleCost(
                        modelID: id, output: HelperEngineMapping.estimateOutput(effort))
                    if sampleCosts.finish(
                        key, ticket: ticket, value: value.map { HelperEngineMapping.dollars($0["nanoUSD"]) })
                    {
                        render()
                    }
                }
            }
        }
    }

    private func renderLiveTurn(_ settings: HelperSettingsState) {
        guard let id = liveTurn, let index = model.turns.firstIndex(where: { $0.id == id }) else { return }
        if starting != nil {
            setBody(
                .working(
                    HelperProgress(
                        steps: [HelperStep(id: "collect", kind: .collecting, state: .running)], spentSoFar: 0,
                        route: questionRoute)), at: index)
            return
        }
        let working: Bool
        if case .working = model.turns[index].body { working = true } else { working = false }
        switch engine.phase {
        case .collecting, .working:
            setBody(.working(progress()), at: index)
        case .answered:
            guard engine.answer != .null else { return }
            if liveAnswer != engine.answer || turnProposals[id]?.map(\.id) != engine.proposals.map(\.id) {
                liveAnswer = engine.answer
                turnProposals[id] = engine.proposals
                mapAnswer(
                    turnID: id, answer: engine.answer, interruption: nil,
                    cases: HelperEngineMapping.similarCases(engine.similarCases.map(\.id)),
                    sources: HelperEngineMapping.webSources(engine.webSources))
            }
        case .ready where working, .blocked(.cancelled) where working:
            answerTasks.removeValue(forKey: id)?.cancel()
            finish()
            setBody(.failed(.stopped), at: index)
        case .blocked(let error) where working && HelperEngineMapping.interruption(error, detail: nil) != nil:
            let interruption = HelperEngineMapping.interruption(error, detail: engine.failureDetail)
            finish()
            let summary = HelperEngineMapping.partialSummary(engine.partialAnswer)
            mapAnswer(
                turnID: id, answer: .object(["summary": .string(summary), "verdict": .string("unclear")]),
                interruption: interruption)
        case .blocked(let error) where working:
            finish()
            let retryAt = HelperEngineMapping.date(engine.failureDetail?["retryAtUtcMs"] ?? .null)
            let spent =
                HelperEngineMapping.dollars(engine.spendNanoUSD) + HelperEngineMapping.dollars(engine.reservedNanoUSD)
            let failure = HelperEngineMapping.failure(
                error, settings: settings, retryAt: retryAt, spentBefore: spent > 0 ? spent : nil)
            if failure == .planUsageLimit { model.planLimitTurnID = id }
            setBody(.failed(failure), at: index)
        default:
            break
        }
    }

    private func finish() {
        liveTurn = nil
        liveAnswer = .null
    }

    private func setBody(_ body: HelperTurnBody, at index: Int) {
        if model.turns[index].body != body { model.turns[index].body = body }
    }

    private func progress() -> HelperProgress {
        let switched = HelperEngineMapping.route(engine.retrying?["route"].string)
        if let switched { questionRoute = switched }
        let repairAsked = engine.retrying?["reason"].string == "modelRepair"
        let sent = engine.phase == .working
        var steps = [HelperStep(id: "collect", kind: .collecting, state: sent ? .done : .running)]
        if sent {
            let frozen = HelperEngineMapping.SentContext(request: engine.preview["request"])
            if frozen.logsSent {
                steps.append(HelperStep(id: "logs", kind: .readLogs(.mac, model.settings.logRange), state: .done))
            }
            if frozen.peerAvailable {
                steps.append(HelperStep(id: "peer", kind: .peerState(.phone), state: .done))
            }
            for (index, name) in engine.checks.enumerated() {
                let result = index < engine.readResults.count ? engine.readResults[index] : nil
                steps.append(
                    HelperStep(
                        id: "check\(index)", kind: checkKind(name, result: result),
                        state: result.map {
                            $0["result"]["ok"].bool == false || $0["result"]["available"].bool == false
                                ? .failed : .done
                        } ?? .running))
            }
            if let switched {
                steps.append(HelperStep(id: "switch", kind: .switching(switched), state: .running))
            } else if engine.retrying != nil, !repairAsked {
                steps.append(HelperStep(id: "retry", kind: .waitingRetry, state: .running))
            } else if engine.repairing {
                steps.append(HelperStep(id: "repair", kind: .repairing, state: .running))
            } else if engine.checks.count <= engine.readResults.count {
                steps.append(HelperStep(id: "write", kind: .writing, state: .running))
            }
        }
        return HelperProgress(
            steps: steps, spentSoFar: HelperEngineMapping.dollars(engine.spendNanoUSD), route: questionRoute)
    }

    private func checkKind(_ name: String, result: HelperJSON?) -> HelperStepKind {
        switch name {
        case "read_events": return .readingMore
        case "get_settings": return .settings
        case "peer_status": return .peerState(.phone)
        default: return .check(HelperWords.checkName(result?["result"]["check"].string))
        }
    }

    private func mapAnswer(
        turnID: String, answer: HelperJSON, interruption: HelperInterruption?,
        cases: [HelperSimilarCase] = [], sources: [HelperWebSourceItem] = []
    ) {
        answerTasks[turnID]?.cancel()
        let preview = engine.preview
        let results = engine.readResults
        let proposals = turnProposals[turnID] ?? []
        sentPreviews[turnID] = preview
        let meta = engine.answerMeta
        let cost =
            HelperEngineMapping.dollars(engine.spendNanoUSD) + HelperEngineMapping.dollars(engine.reservedNanoUSD)
        let settled = engine.costCertainty == "settled"
        answerTasks[turnID] = Task { [weak self] in
            guard let self else { return }
            var interruption = interruption
            if case .cutOff = interruption, let estimate = try? await engine.longerEstimate(),
                estimate["available"].bool == true
            {
                interruption = .outputLimit(longerCost: HelperEngineMapping.dollars(estimate["nanoUSD"]))
            }
            var mapped = await describe(
                answer, meta: meta, frozen: .init(request: preview["request"], readResults: results), cost: cost,
                settled: settled, interruption: interruption, proposals: proposals, cases: cases, sources: sources)
            guard !Task.isCancelled, let index = model.turns.firstIndex(where: { $0.id == turnID }) else { return }
            mapped.sentKept = preview["request"] != .null
            setBody(.answer(mapped), at: index)
            answerTasks[turnID] = nil
        }
    }

    private func describe(
        _ answer: HelperJSON, meta: HelperJSON?, frozen: HelperEngineMapping.SentContext, cost: Decimal, settled: Bool,
        interruption: HelperInterruption? = nil, proposals: [HelperProposal] = [], cases: [HelperSimilarCase] = [],
        sources: [HelperWebSourceItem] = []
    ) async -> HelperAnswer {
        let shared = engine.sharedSettings["defaultModelEffort"]["value"]
        let modelID =
            meta?["model"].string ?? engine.selectedModel ?? shared["model"].string
            ?? HelperEngineMapping.defaultModelID
        let requested =
            HelperEffort(
                rawValue: meta?["requestedEffort"].string ?? engine.selectedEffort ?? shared["effort"].string ?? "")
            ?? .medium
        let effort = HelperEngineMapping.answerEffort(meta, chosen: requested, catalog: engine.catalogState)
        let (paid, moved) = HelperEngineMapping.answerRoute(meta)
        func show(_ text: String?) async -> String {
            guard let text, !text.isEmpty else { return "" }
            return (try? await engine.displayText(text)) ?? text
        }
        var causes: [HelperCause] = []
        for (index, cause) in (answer["causes"].array ?? []).enumerated() {
            let lines = (cause["evidence"].array ?? []).compactMap(\.string).compactMap { id in
                frozen.events[id].map { HelperEngineMapping.evidenceLine($0, id: id) }
            }
            causes.append(
                HelperCause(
                    id: "cause\(index)", title: await show(cause["title"].string),
                    likelihood: HelperEngineMapping.likelihood(cause["likelihood"].string), evidence: lines))
        }
        var steps: [HelperUserStep] = []
        for (index, step) in (answer["user_steps"].array ?? []).enumerated() {
            steps.append(HelperUserStep(id: "step\(index)", text: await show(step["text"].string), systemPage: nil))
        }
        let digest = await show(answer["log_digest"].string)
        let askBack = await show(HelperEngineMapping.askBack(answer))
        return HelperAnswer(
            verdict: HelperEngineMapping.verdict(answer["verdict"].string),
            summary: await show(HelperEngineMapping.answerSummary(answer)),
            scopeNote: frozen.peerUnreachable ? L10n.render("폰과 끊겨서 Mac 기록만 보냈어요") : nil,
            causes: causes, userSteps: steps,
            proposals: interruption == nil && !proposals.isEmpty
                ? proposalItems(proposals, journal: Self.rowsByProposal(engine.journal), undos: operationUndos) : [],
            logDigest: digest.isEmpty ? nil : digest, askBack: askBack.isEmpty ? nil : askBack,
            interruption: interruption,
            modelName: HelperEngineMapping.modelName(modelID), effort: effort.sent, effortFallback: effort.fallback,
            cost: cost,
            costSettled: settled, route: paid, fallback: moved, similarCases: cases, webSources: sources)
    }

    static func rowsByProposal(_ journal: [HelperJSON]) -> [String: HelperJSON] {
        var rows: [String: HelperJSON] = [:]
        for row in journal where row["undoOf"] == .null {
            if let id = row["proposalID"].string, rows[id] == nil { rows[id] = row }
        }
        return rows
    }

    private func proposalItems(
        _ proposals: [HelperProposal], journal: [String: HelperJSON],
        undos: [String: HelperOperationUndo]
    ) -> [HelperProposalItem] {
        proposals.map { proposal in
            let action = proposal.change.actionID
            let value = proposal.change.value
            let row = journal[proposal.id]
            return HelperProposalItem(
                id: proposal.id, title: HelperActionWords.proposalTitle(action, value: value),
                device: HelperActionWords.device(action), impact: HelperActionWords.impact(action, value: value),
                change: HelperActionWords.preview(action, current: proposal.expected?.values ?? .null, next: value),
                state: HelperEngineMapping.proposalState(
                    row: row, applying: applying.contains(proposal.id),
                    problem: applyProblems[proposal.id], action: action, value: value,
                    undo: row?["operationID"].string.flatMap { undos[$0] }), action: action)
        }
    }

    private func refreshProposalStates(_ rows: [HelperJSON], undos: [String: HelperOperationUndo]) {
        guard turnProposals.values.contains(where: { !$0.isEmpty }) else { return }
        let journal = Self.rowsByProposal(rows)
        var turns = model.turns
        var changed = false
        for index in turns.indices {
            guard let proposals = turnProposals[turns[index].id], case .answer(var answer) = turns[index].body,
                answer.interruption == nil
            else { continue }
            let items = proposalItems(proposals, journal: journal, undos: undos)
            if answer.proposals != items {
                answer.proposals = items
                turns[index].body = .answer(answer)
                changed = true
            }
        }
        if changed { model.turns = turns }
    }

    func opened(from origin: HelperOrigin) {
        model.authorityProblem = nil
        resetContext(origin)
        let (screen, trigger, error) = Self.invocation(origin)
        if case .problem = origin, model.draft.isEmpty, !model.isWorking {
            model.draft = HelperWords.quickTitle(.whyNot)
        }
        if restoring == nil && model.turns.isEmpty { restoring = Task { await restore() } }
        queueAttachmentWork(release: false) { [engine] in
            await engine.open(screenID: screen, trigger: trigger, errorCode: error)
        }
    }

    private var restoring: Task<Void, Never>?

    private func restore() async {
        var turns: [HelperTurn] = []
        let savedTurns = await engine.savedTurns()
        for saved in savedTurns {
            let id = UUID().uuidString
            let usage = engine.usageQuestions.first { $0["questionID"] == saved["questionID"] }
            let asked = saved["question"].string ?? ""
            let references = HelperAnswerReferences(answer: saved["answer"])
            sentPreviews[id] = saved
            var answer = await describe(
                saved["answer"], meta: saved["answerMeta"], frozen: .init(request: saved["request"]),
                cost: HelperEngineMapping.dollars(usage?["chargedNanoUSD"] ?? .null)
                    + HelperEngineMapping.dollars(usage?["reservedNanoUSD"] ?? .null),
                settled: HelperEngineMapping.dollars(usage?["reservedNanoUSD"] ?? .null) == 0,
                cases: HelperEngineMapping.similarCases(references.knowledgeIDs),
                sources: HelperEngineMapping.webSources(references.webSources))
            answer.sentKept = saved["request"] != .null
            turns.append(
                HelperTurn(id: id, question: (try? await engine.displayText(asked)) ?? asked, body: .answer(answer)))
        }
        guard !Task.isCancelled else { return }
        model.turns.insert(contentsOf: turns, at: 0)
        if runTurn == nil, let question = engine.currentRunQuestionID,
            let index = savedTurns.lastIndex(where: { $0["questionID"].string == question })
        {
            runTurn = turns[index].id
            runQuestionID = question
            renderRun()
        }
    }

    private var origin: HelperOrigin = .mainWindow

    func ask(_ text: String, purpose: HelperPurpose) {
        guard !model.isWorking, !model.attachmentsHoldSending,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        let id = UUID().uuidString
        let carried = composing
        let release = carried.isEmpty && !engine.attachments.isEmpty
        if let source = carried.first?.turnID { askedAttachmentTurn = source }
        model.turns.append(
            HelperTurn(
                id: id, question: text,
                body: .working(
                    HelperProgress(
                        steps: [
                            HelperStep(id: "collect", kind: .collecting, state: .running)
                        ], spentSoFar: 0)),
                attachments: carried.map(HelperEngineMapping.attachment)))
        model.attachments = []
        model.attachmentProblems = []
        if model.draft == text { model.draft = "" }
        liveTurn = id
        liveAnswer = .null
        engine.draft = text
        let enginePurpose = HelperEngineMapping.purpose(purpose, answered: hasAnswer)
        turnPurposes[id] = enginePurpose
        engine.purpose = enginePurpose
        begin(id, release: release) { await $0.send() }
    }

    private func begin(
        _ turnID: String, release: Bool = false, continuing: Bool = false,
        _ start: @escaping (HelperController) async -> Void
    ) {
        clearPreview()
        questionRoute = model.settings.nextRoute ?? .apiKey
        if !continuing { moveRun(to: turnID) }
        let previousQuestion = engine.questionID
        let phaseBefore = engine.phase
        let answerBefore = engine.answer
        let pending = attachmentWork
        starting = Task {
            await pending?.value
            if release && !Task.isCancelled { await releaseAskedAttachments() }
            guard !Task.isCancelled else { return }
            if !continuing { noteCarried(turnID: turnID) }
            await start(engine)
            guard !Task.isCancelled else { return }
            starting = nil
            runQuestionID = engine.questionID
            if let runQuestionID, runQuestionID != previousQuestion {
                questionTexts[runQuestionID] = model.turns.first { $0.id == turnID }?.question
            }
            let idle = phaseBefore == .answered || phaseBefore == .ready
            if idle, engine.phase == phaseBefore, engine.answer == answerBefore, liveTurn == turnID,
                let index = model.turns.firstIndex(where: { $0.id == turnID })
            {
                finish()
                setBody(.failed(.busy), at: index)
            }
            render()
        }
    }

    func stop() {
        if let starting, let id = liveTurn, let index = model.turns.firstIndex(where: { $0.id == id }) {
            starting.cancel()
            self.starting = nil
            finish()
            setBody(.failed(.stopped), at: index)
        }
        let stopped = engine.stop()
        queueAttachmentWork(release: false) { await stopped.value }
    }

    func newConversation() {
        guard model.canStartConversation else { return }
        model.changingConversation = true
        queueAttachmentWork(release: false) { [self] in
            defer { model.changingConversation = false }
            do {
                try await engine.startNewConversation()
                clearShownConversation()
                model.settingsFailed = false
            } catch { model.settingsFailed = true }
        }
    }

    func eraseConversations() async throws {
        model.changingConversation = true
        defer { model.changingConversation = false }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queueAttachmentWork(release: false) { [self] in
                do {
                    try await engine.startNewConversation(erasing: true)
                    clearShownConversation()
                    questionTexts = [:]
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    private func clearShownConversation() {
        restoring?.cancel()
        model.clearConversation()
        resetContext(.mainWindow)
        turnPurposes = [:]
        turnProposals = [:]
        for task in answerTasks.values { task.cancel() }
        answerTasks = [:]
        liveTurn = nil
        liveAnswer = .null
        runTurn = nil
        runQuestionID = nil
        staleSteps = []
        undoStates = [:]
        applyProblems = [:]
        clearPreview()
        sentPreviews = [:]
        askedAttachmentTurn = engine.attachments.first?.turnID
        model.attachments = []
        turnAttachmentSource = [:]
        model.attachmentProblems = []
    }

    func removeChip(_ id: String) {
        model.chips.removeAll { $0.id == id }
        if id == "error" {
            let (screen, trigger, _) = Self.invocation(origin)
            origin = .mainWindow
            Task { await engine.open(screenID: screen, trigger: trigger, errorCode: nil) }
            return
        }
        switch id {
        case "screen": engine.excludedContext.insert("invocation")
        case "logs": engine.excludedContext.formUnion(["events", "aggregate", "coverage"])
        case "peer": engine.excludedContext.insert("peer")
        default: engine.excludedContext.insert(id)
        }
    }

    func setApplyMode(_ mode: HelperApplyChoice, from place: HelperAuthorityPlace) {
        let value: HelperEffectiveMode
        switch mode {
        case .proposeOnly: value = .suggestOnly
        case .autoApply: value = .auto
        case .fullAuthority: value = .fullAuthority
        }
        authorityChange(place) { try await $0.selectMode(value) }
    }

    private func authorityChange(
        _ place: HelperAuthorityPlace = .settings, _ change: @escaping (HelperController) async throws -> Void
    ) {
        model.authorityProblem = nil
        Task {
            do { try await change(engine) } catch { model.authorityProblem = place }
            render()
        }
    }

    func acknowledgeAuthorityReset() {
        Task {
            await engine.acknowledgeAuthorityReset()
            render()
        }
    }

    func setShellEnabled(_ on: Bool) { authorityChange { try await $0.setShellEnabled(on) } }

    func setApprovalMode(_ approval: HelperAuthorityState.Approval) {
        authorityChange { try await $0.setApprovalMode(approval == .judge ? .judge : .askEachTime) }
    }

    func setJudge(model id: String?, effort: HelperEffort?) {
        authorityChange { try await $0.setJudge(model: id, effort: id == nil ? nil : effort?.rawValue) }
    }

    func approveCommand(_ id: String, remember: Bool) {
        Task {
            _ = await engine.approveShell(id, remember: remember)
            render()
        }
    }

    func declineCommand(_ id: String) {
        Task {
            _ = await engine.declineShell(id)
            render()
        }
    }

    func continueRun(_ id: String) {
        Task {
            _ = await engine.continueRun(id)
            render()
        }
    }

    func undoQuestion(turnID: String) {
        guard turnID == runTurn, let runQuestionID, undoStates[turnID] != .working else { return }
        undoStates[turnID] = .working
        render()
        Task {
            do {
                let result = try await engine.undoQuestionChanges(questionID: runQuestionID)
                undoStates[turnID] = .done(reverted: result.revertedCount, failed: result.failedCount)
            } catch {
                undoStates[turnID] = .failed
            }
            render()
        }
    }

    func revokeGrant(_ id: String) { authorityChange(.grants) { try await $0.revokeStandingGrant(id) } }

    func revokeAllGrants() { authorityChange(.grants) { try await $0.revokeAllStandingGrants() } }

    func chooseModel(_ id: String, account: HelperRoute) {
        guard let billing = HelperBilling(rawValue: account.rawValue) else { return }
        let wanted =
            HelperEffort(rawValue: engine.sharedSettings["defaultModelEffort"]["value"]["effort"].string ?? "")
            ?? .medium
        Task {
            let row = (try? await engine.models(for: billing))?.first { $0["id"].string == id } ?? .null
            let efforts = HelperEngineMapping.efforts(of: row)
            let effort =
                efforts.contains(wanted) ? wanted : (efforts.contains(.medium) ? .medium : efforts.first ?? .medium)
            await settle { try await $0.chooseModel(model: id, effort: effort.rawValue, account: billing) }
        }
    }

    func setMenuShown(_ id: String, account: HelperRoute, shown: Bool) {
        var hidden = model.menuHidden[account] ?? []
        if shown { hidden.remove(id) } else { hidden.insert(id) }
        model.menuHidden[account] = hidden
        Self.saveMenuHidden(model.menuHidden)
    }

    func chooseEffort(_ effort: HelperEffort) {
        Task {
            await settle {
                try await $0.editSetting(
                    "defaultModelEffort", value: $0.defaultModelEffort().setting("effort", .string(effort.rawValue)))
            }
        }
    }

    func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        model.previewPresented = false
        model.preview = nil
        model.previewLoading = false
    }

    func preparePreview(for text: String) {
        clearPreview()
        model.previewLoading = true
        model.previewPresented = true
        engine.draft = text
        engine.purpose = HelperEngineMapping.purpose(.free, answered: hasAnswer)
        previewTask = Task {
            await attachmentWork?.value
            guard !Task.isCancelled else { return }
            let value = await engine.preparePreview()
            guard !Task.isCancelled else { return }
            model.preview = HelperEngineMapping.preview(
                value ?? .null, sent: false,
                attachments: composing.map(HelperEngineMapping.attachment))
            model.previewLoading = false
            previewTask = nil
        }
    }

    func showSentPreview(turnID: String) {
        clearPreview()
        model.preview = HelperEngineMapping.preview(
            sentPreviews[turnID] ?? .null, sent: true,
            attachments: model.turns.first { $0.id == turnID }?.attachments ?? [])
        model.previewPresented = true
    }

    func apply(proposalID: String) {
        guard applying.insert(proposalID).inserted else { return }
        applyProblems.removeValue(forKey: proposalID)
        refreshProposalStates(engine.journal, undos: operationUndos)
        Task {
            do {
                _ = try await engine.apply(proposalID)
            } catch {
                applyProblems[proposalID] = HelperEngineMapping.applyProblem(error as? HelperError ?? .unavailable)
            }
            applying.remove(proposalID)
            refreshProposalStates(engine.journal, undos: operationUndos)
        }
    }

    func undo(operationID: String) {
        guard operationUndos[operationID] != .working else { return }
        operationUndos[operationID] = .working
        render()
        Task {
            do {
                let current = try await engine.reviewUndo(operationID)
                let receipt = try await engine.undo(operationID, reviewedCurrent: current)
                operationUndos[operationID] = HelperOperationUndo(receipt: receipt)
            } catch {
                operationUndos[operationID] = .failed(
                    HelperEngineMapping.applyProblem(error as? HelperError ?? .storeError))
            }
            render()
        }
    }

    func retry(turnID: String) {
        guard !model.isWorking, !model.attachmentsHoldSending,
            let index = model.turns.firstIndex(where: { $0.id == turnID })
        else { return }
        let held = engine.attachments.first?.turnID
        let release = held != nil && held == askedAttachmentTurn && held != turnAttachmentSource[turnID]
        model.turns[index].body = .working(
            HelperProgress(steps: [HelperStep(id: "collect", kind: .collecting, state: .running)], spentSoFar: 0))
        model.attachmentProblems = []
        liveTurn = turnID
        liveAnswer = .null
        engine.draft = model.turns[index].question
        engine.purpose = turnPurposes[turnID] ?? "diagnosis"
        begin(turnID, release: release) { await $0.retry() }
    }

    func retryLonger(turnID: String) {
        guard !model.isWorking, model.attachments.isEmpty, !model.attachmentsHoldSending,
            turnID == runTurn, let runQuestionID, runQuestionID == engine.questionID,
            let index = model.turns.firstIndex(where: { $0.id == turnID })
        else { return }
        model.turns[index].body = .working(
            HelperProgress(steps: [HelperStep(id: "collect", kind: .collecting, state: .running)], spentSoFar: 0))
        liveTurn = turnID
        liveAnswer = .null
        engine.purpose = turnPurposes[turnID] ?? "diagnosis"
        begin(turnID, continuing: true) { await $0.longerAnswer(for: runQuestionID) }
    }

    func openSystemPage(_ page: HelperSystemPage) {}

    func saveKey(_ key: String, sendToPhone: Bool) {
        keySaveCount += 1
        let count = keySaveCount
        model.keySave = .checking
        model.keyNote = nil
        Task {
            let (save, note) = HelperEngineMapping.keySave(await engine.saveKey(key, offerToPhone: sendToPhone))
            if count == keySaveCount {
                if model.keySave == .checking { model.keySave = save }
                model.keyNote = note
            }
            render()
        }
    }

    func deleteKey() {
        keySaveCount += 1
        model.keySave = nil
        model.keyNote = nil
        Task {
            let result = await engine.deleteKey()
            model.keyNote = result == .deleted ? nil : .deleteFailed
            render()
        }
    }

    func sendKeyToPhone() {
        model.keyNote = nil
        Task { model.keyNote = await engine.offerKeyToPhone() == .pending ? .offerAsked : .offerNotSent }
    }

    func signInWithChatGPT() {
        guard !signInStarting else { return }
        signInStarting = true
        cancelledSignInHere = false
        signInStartProblem = nil
        signOutUnconfirmed = false
        openedSignInURL = nil
        render()
        Task {
            defer { signInStarting = false }
            do {
                openSignInPage(try await engine.signInWithChatGPT())
            } catch {
                signInStartProblem = (error as? HelperSignInFailure).map(HelperEngineMapping.signInProblem) ?? .failed
            }
            render()
        }
    }

    func cancelSignIn() {
        cancelledSignInHere = true
        engine.cancelSignIn()
    }

    func signOutChatGPT() {
        signInStartProblem = nil
        Task {
            signOutUnconfirmed = await engine.signOutChatGPT() == .unconfirmed
            render()
        }
    }

    private func openSignInPage(_ url: URL) {
        guard HelperEngineMapping.isSignInPage(url) else {
            signInStartProblem = .failed
            cancelledSignInHere = true
            engine.cancelSignIn()
            return
        }
        openedSignInURL = url
        NSWorkspace.shared.open(url)
    }

    private func followSignInPage() {
        switch engine.signIn {
        case .waiting:
            guard !signInStarting, let opened = openedSignInURL, let url = engine.signInURL, url != opened else {
                return
            }
            openSignInPage(url)
        case .finishing: break
        case .idle, .failed: if !signInStarting { openedSignInURL = nil }
        }
    }

    func retryPlan() {
        Task {
            await engine.retryPlan()
            render()
        }
    }

    func acknowledgePlanNotice() {
        planNoticeRead = true
        model.planNoticePending = false
        engine.acknowledgePlanNotice()
    }

    func setCredentialOrder(_ route: HelperRoute) {
        edit("credentialOrder", .string(HelperEngineMapping.routeToken(route)))
    }

    func refreshModels() {
        refreshing = true
        render()
        Task {
            try? await engine.refreshModels()
            refreshing = false
            render()
        }
    }

    func acceptPrices(_ id: String) {
        Task {
            try? await engine.acceptPrices(id)
            render()
        }
    }

    func setLogRange(_ range: HelperLogRange) { edit("logWindow", .string(HelperEngineMapping.logToken(range))) }

    func setWebSearch(_ on: Bool) {
        webSearchFlips += 1
        let flip = webSearchFlips
        webSearchShown = on
        render()
        Task {
            await settle { try await $0.editSetting(HelperEngineMapping.webSearchSetting, value: .bool(on)) }
            if flip == webSearchFlips { webSearchShown = nil }
            render()
        }
    }

    func setMonthlyLimit(_ value: Decimal) async throws {
        try await save("monthlyLimit", .string(HelperEngineMapping.nano(value)))
    }

    func setPerQuestionCap(_ value: Decimal) async throws {
        try await save("perQuestionCap", .string(HelperEngineMapping.nano(value)))
    }

    func openProvider(_ page: HelperProviderPage) {
        let address: String
        switch page {
        case .usage: address = "https://platform.openai.com/settings/organization/usage"
        case .keys: address = "https://platform.openai.com/settings/organization/api-keys"
        case .billing: address = "https://platform.openai.com/settings/organization/billing"
        case .limits: address = "https://platform.openai.com/settings/organization/limits"
        case .limitsGuide: address = "https://developers.openai.com/api/docs/guides/spend-limits"
        case .chatgptUsage: address = "https://chatgpt.com/settings/usage"
        }
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    func openWebSource(_ url: URL) {
        guard let page = HelperEngineMapping.webURL(url.absoluteString) else { return }
        NSWorkspace.shared.open(page)
    }

    private func edit(_ name: String, _ value: HelperJSON) {
        Task { await settle { try await $0.editSetting(name, value: value) } }
    }

    private func settle(_ change: (HelperController) async throws -> Void) async {
        do {
            try await change(engine)
            model.settingsFailed = false
        } catch { model.settingsFailed = true }
        render()
    }

    private func save(_ name: String, _ value: HelperJSON) async throws {
        defer { render() }
        try await engine.editSetting(name, value: value)
    }

    static func invocation(_ origin: HelperOrigin) -> (screen: String, trigger: String, error: String?) {
        switch origin {
        case .mainWindow: return ("mac.main", "toolbar", nil)
        case .settings: return ("mac.settings", "toolbar", nil)
        case .menuBar: return ("mac.menuBar", "popover", nil)
        case .mirror: return ("mac.mirror", "drawer", nil)
        case .shortcut: return ("mac.any", "shortcut", nil)
        case .problem(let text): return ("mac.main", "whyNot", String(text.prefix(200)))
        }
    }

    private func resetContext(_ origin: HelperOrigin) {
        self.origin = origin
        engine.excludedContext = []
        renderChips()
    }

    private func renderChips() {
        let excluded = engine.excludedContext
        var chips: [HelperContextChip] = []
        if !excluded.contains("invocation") {
            chips.append(HelperContextChip(id: "screen", kind: .screen, text: HelperWords.originChip(origin)))
        }
        if case .problem(let text) = origin {
            chips.append(HelperContextChip(id: "error", kind: .error, text: L10n.render("오류: \(text)")))
        }
        if !excluded.contains("events") {
            chips.append(
                HelperContextChip(id: "logs", kind: .logs, text: HelperWords.logs(.mac, model.settings.logRange)))
        }
        if engine.peerAvailable && !excluded.contains("peer") {
            chips.append(HelperContextChip(id: "peer", kind: .logs, text: L10n.render("폰 상태")))
        }
        if model.chips != chips { model.chips = chips }
    }

    static func allowlist() -> [HelperAllowRow] {
        HelperActionWords.actions.map { HelperAllowRow(id: $0, device: HelperActionWords.device($0), automatic: true) }
    }
}

struct HelperSampleCosts {
    private(set) var values: [String: Decimal] = [:]
    private var sampling = Set<String>()
    private var round = 0
    private var webSearch: Bool?

    static func key(_ model: String, _ effort: HelperEffort) -> String { model + ":" + effort.rawValue }

    func costs(at effort: HelperEffort) -> [String: Decimal] {
        let suffix = ":" + effort.rawValue
        return Dictionary(
            uniqueKeysWithValues: values.compactMap { key, value in
                key.hasSuffix(suffix) ? (String(key.dropLast(suffix.count)), value) : nil
            })
    }

    mutating func follow(webSearch value: Bool) {
        guard webSearch != value else { return }
        if webSearch != nil { clear() }
        webSearch = value
    }

    mutating func clear() {
        values = [:]
        sampling = []
        round += 1
    }

    mutating func start(_ key: String) -> Int? {
        guard values[key] == nil, !sampling.contains(key) else { return nil }
        sampling.insert(key)
        return round
    }

    @discardableResult mutating func finish(_ key: String, ticket: Int, value: Decimal?) -> Bool {
        guard ticket == round else { return false }
        sampling.remove(key)
        guard let value else { return false }
        values[key] = value
        return true
    }
}
