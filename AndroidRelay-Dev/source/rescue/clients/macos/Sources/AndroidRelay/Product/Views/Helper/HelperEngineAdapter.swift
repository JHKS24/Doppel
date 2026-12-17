import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor final class HelperEngineAdapter: HelperScreenActions {
    private static var waiting: AnyCancellable?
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
        }
    }

    private weak var root: ProductRoot?
    private let engine: HelperController
    private let model = HelperScreenModel.shared
    private var subscriptions = Set<AnyCancellable>()

    private var liveTurn: String?
    private var starting = false
    private var questionRoute: HelperRoute = .apiKey
    private var liveAnswer: HelperJSON = .null
    private var turnProposals: [String: [HelperProposal]] = [:]
    private var answerTasks: [String: Task<Void, Never>] = [:]
    private var sentPreviews: [String: HelperJSON] = [:]
    private var questionTexts: [String: String] = [:]
    private var knownQuestions = Set<String>()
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
    private var undoStates: [String: HelperUndoState] = [:]
    private var routeRows: [HelperRoute: [HelperJSON]] = [:]
    private var routeRowsCatalog: HelperJSON = .null

    private init(root: ProductRoot, engine: HelperController) {
        self.root = root
        self.engine = engine
        knownQuestions = Set(engine.usageQuestions.compactMap { $0["questionID"].string })
        engine.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.render() }.store(
            in: &subscriptions)
        model.allowlist = Self.allowlist()
        model.menuHidden = Self.loadMenuHidden()
    }

    private var localInstallation: String { engine.store.installationID }

    func render() {
        var settings = HelperEngineMapping.settings(
            shared: engine.sharedSettings, summary: engine.budgetSummary,
            entries: engine.usage, reopensAtUtcMs: engine.monthReopensAtUtcMs, catalog: engine.catalogState,
            key: keyStatus,
            refreshing: refreshing, localInstallation: localInstallation, budgetMode: budgetMode)
        HelperEngineMapping.applyCredentials(credentials, summary: engine.budgetSummary, to: &settings)
        HelperEngineMapping.applySignIn(
            engine.signIn, startProblem: signInStartProblem, cancelledHere: cancelledSignInHere,
            signOutUnconfirmed: signOutUnconfirmed, to: &settings.plan)
        if engine.localAuthority?.effectiveMode == .fullAuthority { settings.applyMode = .fullAuthority }
        settings.webSearch = webSearchShown ?? engine.webSearchEnabled
        if model.settings != settings { model.settings = settings }
        let authority = HelperEngineMapping.authority(engine.localAuthority)
        if model.authority != authority { model.authority = authority }
        let judges = HelperEngineMapping.judgeChoices(engine.catalogState)
        if model.judgeChoices != judges { model.judgeChoices = judges }
        let grants = HelperEngineMapping.grants(engine.standingGrants)
        if model.grants != grants { model.grants = grants }
        followSignInPage()
        let notice = engine.planNoticePending && !planNoticeRead
        if model.planNoticePending != notice { model.planNoticePending = notice }
        renderModels()
        learnQuestionID()
        renderLiveTurn(settings)
        refreshProposalStates()
        let block = self.block(settings)
        if model.block != block { model.block = block }
        let usage = HelperEngineMapping.usageRows(
            engine.usageQuestions, entries: engine.usage,
            localInstallation: localInstallation, localDevice: .mac, texts: questionTexts)
        if model.usage != usage { model.usage = usage }
        let journal = HelperEngineMapping.journalRows(
            engine.journal, localInstallation: localInstallation, localDevice: .mac)
        if model.journal != journal { model.journal = journal }
        let prices = HelperEngineMapping.priceChanges(engine.catalogState)
        if model.priceChanges != prices { model.priceChanges = prices }
        let attachments = composing.map(HelperEngineMapping.attachment)
        if model.attachments != attachments { model.attachments = attachments }
        renderRun()
    }

    private func renderRun() {
        guard let id = runTurn, !starting, let index = model.turns.firstIndex(where: { $0.id == id }) else { return }
        var run = HelperEngineMapping.run(
            state: engine.currentRunState, endReason: engine.currentRunEndReason,
            steps: engine.runSteps.filter { !staleSteps.contains($0.id) }, command: engine.pendingShellApproval,
            reviewing: engine.judgeReviewInProgress, pause: engine.pendingRunAllowance)
        run.undoHere = run.state == .closed && liveTurn == nil
        run.undo = undoStates[id]
        let value: HelperRunView? = run.isEmpty ? nil : run
        if model.turns[index].run != value { model.turns[index].run = value }
    }

    private func moveRun(to turnID: String) {
        if let previous = runTurn, let index = model.turns.firstIndex(where: { $0.id == previous }) {
            model.turns[index].run = model.turns[index].run?.settled
        }
        runTurn = turnID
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

    func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty, model.canAttach else { return }
        model.attachmentProblem = nil
        model.attachmentsAdding += urls.count
        queueAttachmentWork(release: true) { [self] in
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                do { try await engine.addAttachment(fileURL: url) } catch {
                    model.attachmentProblem = HelperEngineMapping.attachmentProblem(error, name: url.lastPathComponent)
                }
                if access { url.stopAccessingSecurityScopedResource() }
                model.attachmentsAdding -= 1
                render()
            }
        }
    }

    func addImages(_ images: [HelperImageSource]) {
        guard !images.isEmpty, model.canAttach else { return }
        model.attachmentProblem = nil
        model.attachmentsAdding += images.count
        queueAttachmentWork(release: true) { [self] in
            for image in images {
                do {
                    guard let data = try? await image.load() else {
                        throw HelperAttachmentFailure(
                            code: HelperAttachmentFailure.unreadable.code, reason: "사진을 읽지 못했어요.")
                    }
                    try await engine.addAttachment(imageData: data, name: image.name)
                } catch {
                    model.attachmentProblem = HelperEngineMapping.attachmentProblem(error, name: image.name)
                }
                model.attachmentsAdding -= 1
                render()
            }
        }
    }

    func removeAttachment(_ id: String) {
        guard !model.isWorking else { return }
        model.attachmentProblem = nil
        model.attachments.removeAll { $0.id == id }
        queueAttachmentWork(release: false) { [self] in
            do { try await engine.removeAttachment(id) } catch {
                model.attachmentProblem = HelperEngineMapping.attachmentProblem(error, name: nil)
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
        let models = HelperEngineMapping.models(engine.catalogState, costs: sampleCosts.costs(at: effort))
        if model.models != models { model.models = models }
        if model.selectedModelID != selected { model.selectedModelID = selected }
        if model.effort != effort { model.effort = effort }
        let accounts = Self.accounts(
            models, states: engine.modelAccounts, unoffered: HelperEngineMapping.unoffered(engine.catalogState))
        if model.accounts != accounts { model.accounts = accounts }
        let account = engine.defaultModelSelection?.account.flatMap { HelperRoute(rawValue: $0.rawValue) }
        if model.selectedAccount != account { model.selectedAccount = account }
        readRouteRows()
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
        guard engine.catalogState != routeRowsCatalog else { return }
        routeRowsCatalog = engine.catalogState
        Task { [weak self] in
            guard let self else { return }
            var rows: [HelperRoute: [HelperJSON]] = [:]
            for route in HelperRoute.allCases {
                guard let billing = HelperBilling(rawValue: route.rawValue) else { continue }
                rows[route] = (try? await engine.models(for: billing)) ?? []
            }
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

    private func learnQuestionID() {
        let mine = HelperEngineMapping.localQuestions(engine.usage, localInstallation: localInstallation)
        for row in engine.usageQuestions {
            guard let id = row["questionID"].string, !knownQuestions.contains(id) else { continue }
            knownQuestions.insert(id)
            if mine.contains(id), let turn = liveTurn, let text = model.turns.first(where: { $0.id == turn })?.question
            {
                questionTexts[id] = text
            }
        }
    }

    private func renderLiveTurn(_ settings: HelperSettingsState) {
        guard let id = liveTurn, let index = model.turns.firstIndex(where: { $0.id == id }) else { return }
        if starting {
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
                    cases: HelperEngineMapping.similarCases(engine.similarCases),
                    sources: HelperEngineMapping.webSources(engine.webSources))
            }
        case .blocked(let error) where working && (error == .incomplete || error == .refused):
            let interruption: HelperInterruption = error == .refused ? .refused : .outputLimit(longerCost: nil)
            finish()
            let summary = HelperEngineMapping.partialSummary(engine.partialAnswer)
            mapAnswer(
                turnID: id, answer: .object(["summary": .string(summary), "verdict": .string("unclear")]),
                interruption: interruption)
        case .blocked(let error) where working:
            finish()
            let retryAt = HelperEngineMapping.date(engine.failureDetail?["retryAtUtcMs"] ?? .null)
            let spentBefore = requestWentOut ? HelperEngineMapping.dollars(engine.spendNanoUSD) : nil
            setBody(
                .failed(
                    HelperEngineMapping.failure(error, settings: settings, retryAt: retryAt, spentBefore: spentBefore)),
                at: index)
        case .ready where working:
            finish()
            setBody(.failed(.stopped), at: index)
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

    private var requestWentOut: Bool {
        engine.reservedNanoUSD != "0" || engine.spendNanoUSD != "0" || !engine.partialAnswer.isEmpty
            || !engine.checks.isEmpty
    }

    private func progress() -> HelperProgress {
        let switched = HelperEngineMapping.route(engine.retrying?["route"].string)
        if let switched { questionRoute = switched }
        let repairAsked = engine.retrying?["reason"].string == "modelRepair"
        let sent = requestWentOut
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
                        state: result == nil ? .running : .done))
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
        let shared = engine.sharedSettings["defaultModelEffort"]["value"]
        let meta = engine.answerMeta
        let modelID =
            meta?["model"].string ?? engine.selectedModel ?? shared["model"].string
            ?? HelperEngineMapping.defaultModelID
        let requested =
            HelperEffort(
                rawValue: meta?["requestedEffort"].string ?? engine.selectedEffort ?? shared["effort"].string ?? "")
            ?? .medium
        let sent = meta.map { HelperEffort(rawValue: $0["sentEffort"].string ?? "") }
        let fallback = sent.flatMap { $0 == requested ? nil : HelperEffortFallback(asked: requested, sent: $0) }
        let effort = sent.flatMap { $0 } ?? requested
        let cost =
            HelperEngineMapping.dollars(engine.spendNanoUSD) + HelperEngineMapping.dollars(engine.reservedNanoUSD)
        let settled = engine.costCertainty == "settled"
        let (paid, moved) = HelperEngineMapping.answerRoute(meta)
        answerTasks[turnID] = Task { [weak self] in
            guard let self else { return }
            var interruption = interruption
            if case .outputLimit = interruption, let estimate = try? await engine.longerEstimate(),
                estimate["available"].bool == true
            {
                interruption = .outputLimit(longerCost: HelperEngineMapping.dollars(estimate["nanoUSD"]))
            }
            let frozen = HelperEngineMapping.SentContext(request: preview["request"], readResults: results)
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
            let askBack = await show(answer["ask_back"].string)
            let mapped = HelperAnswer(
                verdict: HelperEngineMapping.verdict(answer["verdict"].string),
                summary: await show(answer["summary"].string),
                scopeNote: frozen.peerUnreachable ? L10n.render("폰과 끊겨서 Mac 기록만 보냈어요") : nil,
                causes: causes, userSteps: steps,
                proposals: interruption == nil && !proposals.isEmpty
                    ? proposalItems(proposals, journal: Self.rowsByProposal(engine.journal)) : [],
                logDigest: digest.isEmpty ? nil : digest, askBack: askBack.isEmpty ? nil : askBack,
                interruption: interruption,
                modelName: HelperEngineMapping.modelName(modelID), effort: effort, effortFallback: fallback, cost: cost,
                costSettled: settled, route: paid, fallback: moved, similarCases: cases, webSources: sources)
            guard !Task.isCancelled, let index = model.turns.firstIndex(where: { $0.id == turnID }) else { return }
            setBody(.answer(mapped), at: index)
        }
    }

    static func rowsByProposal(_ journal: [HelperJSON]) -> [String: HelperJSON] {
        var rows: [String: HelperJSON] = [:]
        for row in journal {
            if let id = row["proposalID"].string, rows[id] == nil { rows[id] = row }
        }
        return rows
    }

    private func proposalItems(_ proposals: [HelperProposal], journal: [String: HelperJSON]) -> [HelperProposalItem] {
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
                    problem: applyProblems[proposal.id], action: action, value: value))
        }
    }

    private func refreshProposalStates() {
        guard !turnProposals.isEmpty else { return }
        let journal = Self.rowsByProposal(engine.journal)
        var turns = model.turns
        var changed = false
        for index in turns.indices {
            guard let proposals = turnProposals[turns[index].id], case .answer(var answer) = turns[index].body,
                answer.interruption == nil
            else { continue }
            let items = proposalItems(proposals, journal: journal)
            if answer.proposals != items {
                answer.proposals = items
                turns[index].body = .answer(answer)
                changed = true
            }
        }
        if changed { model.turns = turns }
    }

    func opened(from origin: HelperOrigin) {
        self.origin = origin
        let (screen, trigger, error) = Self.invocation(origin)
        if case .problem = origin, model.draft.isEmpty, !model.isWorking {
            model.draft = HelperWords.quickTitle(.whyNot)
        }
        engine.excludedContext = []
        Task {
            await engine.open(screenID: screen, trigger: trigger, errorCode: error)
            render()
        }
        model.chips = Self.chips(origin, range: model.settings.logRange, peer: budgetMode == .shared)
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
        model.attachmentProblem = nil
        model.draft = ""
        model.preview = nil
        liveTurn = id
        liveAnswer = .null
        starting = true
        engine.draft = text
        let enginePurpose = HelperEngineMapping.purpose(purpose, answered: hasAnswer)
        turnPurposes[id] = enginePurpose
        engine.purpose = enginePurpose
        begin(id) { [weak self] engine in
            await self?.attachmentWork?.value
            if release { await self?.releaseAskedAttachments() }
            self?.noteCarried(turnID: id)
            await engine.send()
        }
    }

    private func begin(_ turnID: String, _ start: @escaping (HelperController) async -> Void) {
        questionRoute = model.settings.nextRoute ?? .apiKey
        moveRun(to: turnID)
        let phaseBefore = engine.phase
        let answerBefore = engine.answer
        Task {
            await start(engine)
            starting = false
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

    func stop() { engine.stop() }

    func newConversation() {
        guard !model.isWorking else { return }
        model.turns = []
        turnProposals = [:]
        liveTurn = nil
        liveAnswer = .null
        runTurn = nil
        staleSteps = []
        undoStates = [:]
        applyProblems = [:]
        sentPreviews = [:]
        askedAttachmentTurn = nil
        turnAttachmentSource = [:]
        model.attachmentProblem = nil
        Task {
            await engine.open(screenID: "helper.panel", trigger: "newConversation", newConversation: true)
            render()
        }
    }

    func removeChip(_ id: String) {
        model.chips.removeAll { $0.id == id }
        if id == "error" {
            let (screen, trigger, _) = Self.invocation(origin)
            Task {
                await engine.open(screenID: screen, trigger: trigger, errorCode: nil)
                if model.preview != nil { preparePreview(for: model.draft) }
            }
            return
        }
        switch id {
        case "screen": engine.excludedContext.insert("invocation")
        case "logs": engine.excludedContext.formUnion(["events", "aggregate", "coverage"])
        case "peer": engine.excludedContext.insert("peer")
        default: engine.excludedContext.insert(id)
        }
        if model.preview != nil { preparePreview(for: model.draft) }
    }

    func setApplyMode(_ mode: HelperApplyChoice) {
        let value: HelperEffectiveMode
        switch mode {
        case .proposeOnly: value = .suggestOnly
        case .autoApply: value = .auto
        case .fullAuthority: value = .fullAuthority
        }
        authorityChange { try await $0.selectMode(value) }
    }

    private func authorityChange(_ change: @escaping (HelperController) async throws -> Void) {
        model.authorityProblem = false
        Task {
            do { try await change(engine) } catch { model.authorityProblem = true }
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
        guard turnID == runTurn, undoStates[turnID] != .working else { return }
        undoStates[turnID] = .working
        render()
        Task {
            do {
                let result = try await engine.undoQuestionChanges()
                undoStates[turnID] = .done(reverted: result.revertedCount, failed: result.failedCount)
            } catch {
                undoStates[turnID] = .failed
            }
            render()
        }
    }

    func revokeGrant(_ id: String) { authorityChange { try await $0.revokeStandingGrant(id) } }

    func revokeAllGrants() { authorityChange { try await $0.revokeAllStandingGrants() } }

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
            try? await engine.chooseModel(model: id, effort: effort.rawValue, account: billing)
            render()
        }
    }

    func setMenuShown(_ id: String, account: HelperRoute, shown: Bool) {
        var hidden = model.menuHidden[account] ?? []
        if shown { hidden.remove(id) } else { hidden.insert(id) }
        model.menuHidden[account] = hidden
        Self.saveMenuHidden(model.menuHidden)
    }

    func chooseEffort(_ effort: HelperEffort) {
        let current = engine.sharedSettings["defaultModelEffort"]["value"]
        guard let id = current["model"].string else { return }
        edit("defaultModelEffort", .object(["model": .string(id), "effort": .string(effort.rawValue)]))
    }

    func preparePreview(for text: String) {
        model.previewLoading = true
        engine.draft = text
        engine.purpose = HelperEngineMapping.purpose(.free, answered: hasAnswer)
        Task {
            await attachmentWork?.value
            if composing.isEmpty && !engine.attachments.isEmpty { await releaseAskedAttachments() }
            await engine.preparePreview()
            model.preview = HelperEngineMapping.preview(
                engine.preview, sent: false,
                attachments: composing.map(HelperEngineMapping.attachment))
            model.previewLoading = false
        }
    }

    func showSentPreview(turnID: String) {
        model.preview = HelperEngineMapping.preview(
            sentPreviews[turnID] ?? engine.preview, sent: true,
            attachments: model.turns.first { $0.id == turnID }?.attachments ?? [])
    }

    func apply(proposalID: String) {
        applying.insert(proposalID)
        applyProblems.removeValue(forKey: proposalID)
        render()
        Task {
            do {
                _ = try await engine.apply(proposalID)
            } catch {
                applyProblems[proposalID] = HelperEngineMapping.applyProblem(error as? HelperError ?? .unavailable)
            }
            applying.remove(proposalID)
            render()
        }
    }

    func undo(operationID: String) {
        Task {
            if let current = try? await engine.reviewUndo(operationID) {
                _ = try? await engine.undo(operationID, reviewedCurrent: current)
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
        model.attachmentProblem = nil
        liveTurn = turnID
        liveAnswer = .null
        starting = true
        engine.draft = model.turns[index].question
        engine.purpose = turnPurposes[turnID] ?? "diagnosis"
        begin(turnID) { [weak self] engine in
            await self?.attachmentWork?.value
            if release { await self?.releaseAskedAttachments() }
            self?.noteCarried(turnID: turnID)
            await engine.retry()
        }
    }

    func retryLonger(turnID: String) {
        guard !model.isWorking, model.attachments.isEmpty, model.attachmentsAdding == 0,
            let index = model.turns.firstIndex(where: { $0.id == turnID })
        else { return }
        model.turns[index].body = .working(
            HelperProgress(steps: [HelperStep(id: "collect", kind: .collecting, state: .running)], spentSoFar: 0))
        liveTurn = turnID
        liveAnswer = .null
        starting = true
        engine.purpose = turnPurposes[turnID] ?? "diagnosis"
        begin(turnID) { await $0.longerAnswer() }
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
            sampleCosts.clear()
            render()
        }
    }

    func acceptPrices(_ id: String) {
        Task {
            try? await engine.acceptPrices(id)
            sampleCosts.clear()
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
            try? await engine.editSetting(HelperEngineMapping.webSearchSetting, value: .bool(on))
            if flip == webSearchFlips { webSearchShown = nil }
            render()
        }
    }

    func setMonthlyLimit(_ value: Decimal) { edit("monthlyLimit", .string(HelperEngineMapping.nano(value))) }

    func setPerQuestionCap(_ value: Decimal) { edit("perQuestionCap", .string(HelperEngineMapping.nano(value))) }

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
        Task {
            try? await engine.editSetting(name, value: value)
            render()
        }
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

    static func chips(_ origin: HelperOrigin, range: HelperLogRange, peer: Bool) -> [HelperContextChip] {
        var chips = [HelperContextChip(id: "screen", kind: .screen, text: HelperWords.originChip(origin))]
        if case .problem(let text) = origin {
            chips.append(HelperContextChip(id: "error", kind: .error, text: L10n.render("오류: \(text)")))
        }
        chips.append(HelperContextChip(id: "logs", kind: .logs, text: HelperWords.logs(.mac, range)))
        if peer { chips.append(HelperContextChip(id: "peer", kind: .logs, text: L10n.render("폰 상태"))) }
        return chips
    }

    static func allowlist() -> [HelperAllowRow] {
        HelperActionWords.actions.map {
            HelperAllowRow(
                id: $0, title: HelperActionWords.title($0), device: HelperActionWords.device($0), automatic: true)
        }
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
