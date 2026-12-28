import AndroidRelayCore
import Foundation

actor HelperEngine {
    typealias ShellRunner = @Sendable (HelperQuestion, String, String, HelperJSON, String, String) async -> HelperJSON
    private enum ModelViolation: String, Sendable {
        case invalidFinalJSON, answerValidation, extraCalls, forbiddenCall, wrongNamespace, unknownActionID
    }
    let store: HelperStore
    private let rules: HelperRules
    nonisolated func knowledgeEntries(for ids: [String]) -> [HelperKnowledgeEntry] {
        rules.dictionary.entries(for: ids)
    }
    let inference: HelperInference
    private var activeMeta: HelperJSON = .null
    private let keys: any HelperKeyProviding
    private let http: any HelperHTTPTransport
    private let backend: any HelperContextProviding
    private let clock: HelperClock
    private let loopActions: HelperActions?
    private var peerActions: HelperSync?
    private var shellService: HelperMacShellService?
    private var shellRunner: ShellRunner?
    private var shellApprovals: HelperShellApprovals?
    let runAllowances: HelperRunAllowances
    private let probeSource: (any HelperProbeSource)?
    private let attachmentParts: @Sendable (String, [String], String) async throws -> [HelperJSON]
    private let resolveModel: @Sendable (String) async throws -> HelperModel
    private var sync: @Sendable () async -> Bool = { false }
    private var applyProposal: (@Sendable (HelperProposal, HelperApplyIntent) async throws -> OperationReceipt)?
    private var undoOperation: (@Sendable (String, SettingBundle) async throws -> OperationReceipt)?
    private var active: String?
    private var activeRun: String?
    private var sharedBudget = false
    private var task: Task<Void, Never>?
    private var proposals = [String: HelperProposal]()
    private var runProposals = [String: [HelperProposal]]()
    private struct Prepared {
        let question: HelperQuestion, context: HelperContext, turns: [HelperJSON], window: HelperLogWindow
        var user: HelperJSON
        var redactor: HelperRedactor
    }
    private struct Longer {
        let runID: String
        let frozen: Prepared, history: [HelperJSON], turns: [HelperJSON], activeStart: Int, rounds: Int,
            turnReasoning: Int64, repairsUsed: Int
        let previousOutput: Int64, input: Int64, textEstimate: Int64, effort: String?, shared: Bool
        let route: HelperBilling, replay: HelperReplay
        let webSources: [HelperWebSource]
        let work: HelperInferenceWorkers.Work
        let emit: @Sendable (HelperEvent) async -> Void
    }
    private var prepared: Prepared?
    private var longer: Longer?
    init(
        store: HelperStore, rules: HelperRules, keys: any HelperKeyProviding, http: any HelperHTTPTransport,
        backend: any HelperContextProviding, clock: HelperClock = .init(), actions: HelperActions? = nil,
        probeSource: (any HelperProbeSource)? = nil, plan: any HelperPlanProviding = HelperNoPlanProvider(),
        resolvePlanModel: @escaping @Sendable (String) async throws -> HelperPlanModel = { _ in
            throw HelperError.modelUnavailable
        },
        workers: HelperInferenceWorkers = .init(),
        runAllowances: HelperRunAllowances? = nil,
        attachmentParts: @escaping @Sendable (String, [String], String) async throws -> [HelperJSON] = { _, _, _ in []
        },
        resolveModel: @escaping @Sendable (String) async throws -> HelperModel
    ) {
        self.store = store
        self.rules = rules
        self.keys = keys
        self.http = http
        self.backend = backend
        self.clock = clock
        self.resolveModel = resolveModel
        self.loopActions = actions
        self.probeSource = probeSource
        self.attachmentParts = attachmentParts
        self.runAllowances = runAllowances ?? HelperRunAllowances(store: store)
        inference = HelperInference(
            store: store, rules: rules, keys: keys, plan: plan, http: http, clock: clock, keyModel: resolveModel,
            planModel: resolvePlanModel, workers: workers)
    }
    func connect(
        sync: @escaping @Sendable () async -> Bool,
        apply: @escaping @Sendable (HelperProposal, HelperApplyIntent) async throws -> OperationReceipt,
        undo: @escaping @Sendable (String, SettingBundle) async throws -> OperationReceipt, peer: HelperSync? = nil
    ) {
        self.sync = sync
        applyProposal = apply
        undoOperation = undo
        peerActions = peer
    }
    func connectShell(service: HelperMacShellService, approvals: HelperShellApprovals) {
        shellService = service
        shellRunner = { question, runID, callID, args, reason, expected in
            await service.run(
                question: question, runID: runID, callID: callID, args: args,
                maskedReason: reason, maskedExpected: expected)
        }
        shellApprovals = approvals
    }
    func connectShell(run: @escaping ShellRunner) { shellRunner = run }
    func evaluateJudge(_ request: HelperJudgeRequest, model: String, effort: String?) async throws -> HelperJudgeResult
    {
        try await HelperJudgeInference(inference: inference, store: store).evaluate(
            request, modelID: model, effort: effort, runID: activeRun, shared: sharedBudget,
            allowance: { [runAllowances] id, kind in try await runAllowances.ensure(id, kind: kind) })
    }
    func pendingShellApproval() async -> HelperPendingShellApproval? { await shellApprovals?.pending() }
    func judgeReviewInProgress() async -> Bool { await shellApprovals?.judgeReviewInProgress() ?? false }
    func approveShell(_ id: String, remember: Bool) async -> Bool {
        await shellApprovals?.approve(id: id, remember: remember) ?? false
    }
    func declineShell(_ id: String) async -> Bool { await shellApprovals?.decline(id: id) ?? false }
    func pendingRunAllowance() async -> HelperPendingRunAllowance? { await runAllowances.pending() }
    func continueRun(_ id: String) async -> Bool { await runAllowances.goOn(id: id) }
    private func peerActionsAvailable() async -> Bool { (await peerActions?.currentPeer())?.minor ?? 0 >= 2 }
    func credentials(_ question: HelperQuestion? = nil, shared: Bool = false) async -> HelperJSON {
        await inference.snapshot(question, shared: shared)
    }
    func retryPlan() async { await inference.credentials.retryPlan() }
    func preview(_ question: HelperQuestion, shared: Bool = false) async throws -> HelperJSON {
        guard HelperQuestion.purposes.contains(question.purpose) else { throw HelperError.invalid }
        guard active == nil || active == question.id else { throw HelperError.busy }
        let window = HelperLogWindow(rawValue: await store.setting("logWindow").string ?? "30m") ?? .thirtyMinutes
        var context = try await backend.collect(question.invocation, window: window)
        if let peer = await store.peerInstallation(binding: question.invocation.target.peerBinding) {
            context.knownLiterals[peer] = "기기"
        }
        let saved = try await store.conversationTurns(question.conversationID, known: context.knownLiterals)
        let correspondence = try await store.correspondence(question.conversationID)
        var redactor = HelperRedactor(
            correspondence: correspondence, source: context.payload["header"]["source"].string == "phone" ? "폰" : "맥")
        var selected = HelperJSON.object(
            (context.payload.object ?? [:]).filter { !question.excludedContext.contains($0.key) })
        if !question.excludedContext.contains("recentChanges") {
            let changes = await store.changes().filter { ($0["acceptedAtUtcMs"].uint ?? 0) >= clock.utc() - 86_400_000 }
                .prefix(24).map { row in
                    HelperJSON.object(
                        Dictionary(
                            uniqueKeysWithValues: [
                                "actionID", "mode", "value", "state", "verification", "acceptedAtUtcMs",
                            ].map { ($0, row[$0]) }))
                }
            selected = selected.setting("recentChanges", .array(Array(changes)))
        }
        let existingMode = await store.runForQuestion(question.id)?.effectiveMode
        let prospectiveMode = await store.localAuthority().effectiveMode
        let runMode = existingMode ?? prospectiveMode
        let includePeerActions = await peerActionsAvailable()
        var request: HelperJSON = .object(["purpose": .string(question.purpose)])
        if runMode == .fullAuthority {
            request = request.setting("effectiveMode", .string("fullAuthority")).setting(
                "executionDevice", .string("mac"))
        }
        let redacted = redactor.redact(selected, known: context.knownLiterals).setting("request", request)
        let attached =
            HelperAttachmentReference.redactedProviderInput(
                .array(try await attachmentParts(question.conversationID, question.attachmentIDs, question.model)),
                redactor: &redactor, known: context.knownLiterals
            ).array ?? []
        let user = HelperJSON.object([
            "role": .string("user"),
            "content": .array(
                [
                    .object(["type": .string("input_text"), "text": .string(try redacted.text())])
                ] + attached + [
                    .object([
                        "type": .string("input_text"),
                        "text": .string(redactor.redact(question.text, known: context.knownLiterals)),
                    ])
                ]),
        ])
        let allTurns = try await materializeAttachments(
            saved, conversationID: question.conversationID, model: question.model)
        let replay = HelperReplay(displayedAnswers: HelperHistory.answers(allTurns))
        let model = try await inference.choose(
            question, shared: shared, replay: replay, fullAuthority: runMode == .fullAuthority,
            includePeerActions: includePeerActions
        ) { model in
            let value = try Self.fitted(
                question, turns: allTurns, user: user, model: model, rules: self.rules,
                local: self.store.installationID, replay: replay, fullAuthority: runMode == .fullAuthority,
                includePeerActions: includePeerActions)
            return (value.history, value.reasoning)
        }
        let fitted = try Self.fitted(
            question, turns: allTurns, user: user, model: model, rules: rules, local: store.installationID,
            replay: replay, fullAuthority: runMode == .fullAuthority, includePeerActions: includePeerActions)
        let turns = fitted.turns
        let body = try model.body(
            HelperRequestBuilder(
                rules: rules, actions: Set(rules.actions.compactMap { $0["id"].string }),
                fullAuthority: runMode == .fullAuthority, includePeerActions: includePeerActions,
                webSearchEnabled: await store.setting("webSearchEnabled").bool ?? true),
            effort: model.effort(question.effort), history: fitted.history, replay: replay)
        try Task.checkCancellation()
        prepared = Prepared(
            question: question, context: context, turns: turns, window: window, user: user, redactor: redactor)
        return .object([
            "request": Self.previewCopy(
                body, redactor: redactor, known: context.knownLiterals, answers: replay.displayedAnswers),
            "maskedCounts": .object(redactor.counts.mapValues { .int(Int64($0)) }),
            "maximumNanoUSD": .string(question.capNanoUSD), "retainedTurns": .int(Int64(turns.count)),
        ])
    }

    private func materializeAttachments(_ values: [HelperJSON], conversationID: String, model: String) async throws
        -> [HelperJSON]
    {
        var result = [HelperJSON]()
        result.reserveCapacity(values.count)
        for value in values {
            result.append(try await materializeAttachment(value, conversationID: conversationID, model: model))
        }
        return result
    }
    private func materializeAttachment(_ value: HelperJSON, conversationID: String, model: String) async throws
        -> HelperJSON
    {
        if let object = value.object, let id = object[HelperAttachmentReference.idKey]?.string {
            do {
                guard let part = try await attachmentParts(conversationID, [id], model).first else {
                    throw HelperAttachmentFailure.notFound
                }
                return part
            } catch is HelperAttachmentFailure {
                let text = Self.missingAttachment + L10n.render("이전 첨부를 보내지 못함")
                return HelperAttachmentReference.annotated(
                    .object(["type": .string("input_text"), "text": .string(text)]), id: id)
            }
        }
        if let object = value.object {
            var result = [String: HelperJSON]()
            result.reserveCapacity(object.count)
            for (key, item) in object {
                result[key] = try await materializeAttachment(item, conversationID: conversationID, model: model)
            }
            return .object(result)
        }
        if let array = value.array {
            return .array(try await materializeAttachments(array, conversationID: conversationID, model: model))
        }
        return value
    }

    func longerEstimate(questionID: String) async throws -> HelperJSON {
        guard active == nil, let next = longer, next.frozen.question.id == questionID, !next.work.cancelled else {
            return .object(["available": .bool(false), "nanoUSD": .string("0")])
        }
        do {
            _ = try await store.checkRun(next.runID)
        } catch let error as HelperError where [.cancelled, .notFound].contains(error) {
            return .object(["available": .bool(false), "nanoUSD": .string("0")])
        }
        let run = try await store.checkRun(next.runID)
        let fullAuthority = run.effectiveMode == .fullAuthority
        let includePeerActions = await peerActionsAvailable()
        let model = try await resolveModel(next.frozen.question.model)
        let ceiling = min(next.previousOutput * 2, model.maxOutput)
        do {
            let fitted = try HelperRequestBuilder(
                rules: rules, actions: Set(rules.actions.compactMap { $0["id"].string }), fullAuthority: fullAuthority,
                includePeerActions: includePeerActions,
                webSearchEnabled: await store.setting("webSearchEnabled").bool ?? true
            ).fitted(
                model: .apiKey(model), effort: next.effort, history: next.history, historyReasoning: next.turnReasoning,
                previousInput: next.input, previousTextEstimate: next.textEstimate, output: ceiling,
                finalOnly: fullAuthority ? false : next.rounds == 4, replay: next.replay)
            let input = fitted.input
            let value = try await store.estimate(
                .init(
                    question: next.frozen.question, model: model, input: input, shared: next.shared,
                    outputCeiling: ceiling, largerThan: next.previousOutput,
                    webSearchEnabled: HelperHostedWebSearch.enabled(in: fitted.body)))
            guard !next.work.cancelled else { return .object(["available": .bool(false), "nanoUSD": .string("0")]) }
            return .object(["available": .bool(true), "nanoUSD": .string(String(value.amount))])
        } catch let error as HelperError
            where [.questionLimit, .monthlyLimit, .inputLimit, .unavailable].contains(error)
        { return .object(["available": .bool(false), "nanoUSD": .string("0")]) }
    }
    func ask(
        _ question: HelperQuestion, longerAnswer: Bool = false,
        onDeferredEvent: @escaping @Sendable (HelperEvent) async -> Void = { _ in }
    ) throws -> AsyncStream<HelperEvent> {
        try Task.checkCancellation()
        guard active == nil else { throw HelperError.busy }
        let next = longerAnswer ? longer : nil
        if longerAnswer { guard next?.frozen.question == question else { throw HelperError.unavailable } }
        let work = try inference.workers.register()
        if next?.work.cancelled == true {
            work.finish()
            throw HelperError.cancelled
        }
        let discarded = longerAnswer ? nil : longer?.runID
        longer = nil
        active = question.id
        return AsyncStream { continuation in
            let acceptedTask = Task {
                defer { work.finish() }
                await HelperInferenceWorkers.$current.withValue(work) {
                    await self.run(
                        question, continuing: next, discarding: discarded, events: continuation,
                        onDeferredEvent: onDeferredEvent)
                }
            }
            task = acceptedTask
            work.attach { acceptedTask.cancel() }
        }
    }
    func cancel(questionID: String) async {
        await shellApprovals?.cancel()
        await runAllowances.cancel()
        if active == questionID { task?.cancel() }
        if let longer, longer.frozen.question.id == questionID {
            try? await store.closeRun(longer.runID, reason: "cancelled")
            self.longer = nil
        }
        if let run = await store.runForQuestion(questionID) {
            try? await store.closeRun(run.runID, reason: "cancelled")
            await peerActions?.cancelPending(runID: run.runID)
        }
    }
    func pairingChanged(_ binding: String) async throws {
        if try await store.pairingChanged(binding) { await authorityChanged() }
    }
    func authorityChanged() async {
        await shellApprovals?.cancel()
        await runAllowances.cancel()
        if let activeRun, await store.run(activeRun)?.admitsWork != true {
            task?.cancel()
            await peerActions?.cancelPending(runID: activeRun)
        }
        if let longer, await store.run(longer.runID)?.admitsWork != true {
            self.longer = nil
            await peerActions?.cancelPending(runID: longer.runID)
        }
    }
    func proposal(_ id: String) throws -> HelperProposal {
        guard let p = proposals[id] else { throw HelperError.notFound }
        return p
    }
    func apply(_ proposalID: String, intent: HelperApplyIntent) async throws -> OperationReceipt {
        guard let proposal = proposals[proposalID], let applyProposal else { throw HelperError.notFound }
        return try await applyProposal(proposal, intent)
    }
    func revert(_ operationID: String, expectedCurrent: SettingBundle) async throws -> OperationReceipt {
        guard let undoOperation else { throw HelperError.unavailable }
        return try await undoOperation(operationID, expectedCurrent)
    }
    private func run(
        _ q: HelperQuestion, continuing next: Longer?, discarding discarded: String?,
        events: AsyncStream<HelperEvent>.Continuation,
        onDeferredEvent: @escaping @Sendable (HelperEvent) async -> Void
    ) async {
        var executionID: String?
        var endReason = "completed"
        var fullAuthority = false
        defer {
            if let executionID, let shellService { Task { @MainActor in shellService.close(runID: executionID) } }
            active = nil
            activeRun = nil
            task = nil
            events.finish()
        }
        var failureDetail: HelperJSON = .null
        do {
            guard HelperQuestion.purposes.contains(q.purpose) else { throw HelperError.invalid }
            if let discarded { try await store.closeRun(discarded, reason: "newQuestion") }
            let execution: HelperRunRecord
            if let next {
                execution = try await store.checkRun(next.runID)
            } else {
                execution = try await store.beginRun(questionID: q.id, peerBinding: q.invocation.target.peerBinding)
            }
            executionID = execution.runID
            activeRun = execution.runID
            fullAuthority = execution.effectiveMode == .fullAuthority
            try Task.checkCancellation()
            let shared = await sync()
            sharedBudget = shared
            await inference.credentials.refresh(startingQuestion: true)
            events.yield(.init(.collecting))
            if next == nil, prepared?.question == q, let window = prepared?.window,
                await store.setting("logWindow").string != window.rawValue
            {
                prepared = nil
            }
            if next == nil && prepared?.question != q {
                events.yield(.init(.preview, try await preview(q, shared: shared)))
            }
            guard var frozen = next?.frozen ?? prepared else { throw HelperError.invalid }
            prepared = nil
            frozen.user = try Self.executionUser(frozen.user, fullAuthority: fullAuthority)
            var redactor = frozen.redactor
            var completeTurns = next?.turns ?? frozen.turns
            let carried = fullAuthority ? next.map { $0.replay.carriedToolFacts($0.history) } ?? [] : []
            let earlier = HelperReplay(displayedAnswers: HelperHistory.answers(completeTurns))
            var selectionReplay = next?.replay ?? earlier
            selectionReplay.appendAppFacts(carried)
            let includePeerActions = await peerActionsAvailable()
            var admissionFrom: HelperBilling?
            var admissionReason: HelperError?
            var rounds = Int(execution.toolCallsUsed)
            var largerThan = next?.previousOutput
            let outputCeiling = next.map { $0.previousOutput * 2 } ?? 12000
            var model = try await inference.choose(
                q, shared: shared, previousInput: next?.input, previousTextEstimate: next?.textEstimate,
                previousRoute: next?.route, output: outputCeiling, largerThan: largerThan,
                finalOnly: !fullAuthority && rounds == 4,
                replay: selectionReplay, historyReasoning: next?.turnReasoning ?? 0, fullAuthority: fullAuthority,
                includePeerActions: includePeerActions,
                selected: {
                    admissionFrom = $0
                    admissionReason = $1
                }
            ) { model in
                if let next, next.route == model.billing { return (next.history, 0) }
                let value = try Self.fitted(
                    q, turns: completeTurns, user: frozen.user, model: model, rules: self.rules,
                    local: self.store.installationID, replay: earlier, fullAuthority: fullAuthority,
                    includePeerActions: includePeerActions)
                return (value.history + carried, value.reasoning)
            }
            if let from = next?.route, from != model.billing {
                try await store.recordRunPathSwitch(
                    execution.runID, from: from.rawValue, to: model.billing.rawValue,
                    reason: admissionReason?.rawValue ?? "routeSelection")
            } else if let from = admissionFrom {
                try await store.recordRunPathSwitch(
                    execution.runID, from: from.rawValue, to: model.billing.rawValue,
                    reason: admissionReason?.rawValue ?? "routeSelection")
            }
            var fitted = try Self.fitted(
                q, turns: completeTurns, user: frozen.user, model: model, rules: rules, local: store.installationID,
                replay: earlier, fullAuthority: fullAuthority, includePeerActions: includePeerActions)
            let continuing = next.flatMap { $0.route == model.billing ? $0 : nil }
            var history = continuing?.history ?? (fitted.history + carried)
            var replay = continuing?.replay ?? earlier
            if fullAuthority, continuing == nil { replay.appendAppFacts(carried) }
            var activeStart = continuing?.activeStart ?? fitted.history.count - 1
            var turnReasoning: Int64 = continuing?.turnReasoning ?? 0
            var webSources = next?.webSources ?? []
            var sent = [HelperJSON]()
            var effort: String? = continuing == nil ? model.effort(q.effort) : continuing!.effort
            var reasoning: Int64 = continuing == nil ? fitted.reasoning : 0
            var previousInput: Int64? = continuing?.input
            var previousTextEstimate: Int64? = continuing?.textEstimate
            let retries = HelperRetryBudget()
            var fellBack = false
            var repairsUsed = next?.repairsUsed ?? 0
            var repairing = false
            var repairViolation: ModelViolation?
            activeMeta = .object([
                "route": .string(model.billing.rawValue), "viaPeer": .bool(false),
                "fellBackFrom": admissionFrom.map { .string($0.rawValue) } ?? .null,
                "fellBackReason": admissionReason.map { .string($0.rawValue) } ?? .null,
            ])
            while true {
                failureDetail = .null
                try Task.checkCancellation()
                do {
                    let result = try await inference.perform(
                        q, model: model, history: history, effort: effort, shared: shared, retries: retries,
                        reasoning: reasoning, previousInput: previousInput, previousTextEstimate: previousTextEstimate,
                        output: outputCeiling, largerThan: largerThan, finalOnly: !fullAuthority && rounds == 4,
                        runID: execution.runID, replay: replay, historyReasoning: turnReasoning,
                        fullAuthority: fullAuthority, includePeerActions: await peerActionsAvailable(),
                        allowance: { [runAllowances] id, kind in try await runAllowances.ensure(id, kind: kind) },
                        onRequest: { actual, sentEffort in
                            if rounds == 0 {
                                events.yield(
                                    .init(
                                        .preview,
                                        .object([
                                            "request": Self.previewCopy(
                                                actual, redactor: redactor, known: frozen.context.knownLiterals,
                                                answers: earlier.displayedAnswers),
                                            "maskedCounts": .object(redactor.counts.mapValues { .int(Int64($0)) }),
                                            "maximumNanoUSD": .string(q.capNanoUSD),
                                            "retainedTurns": .int(Int64(completeTurns.count)),
                                        ])))
                            }
                            sent = [actual]
                            try await self.save(
                                q, history: history, sent: sent, redactor: redactor, turns: completeTurns,
                                sentEffort: sentEffort, known: frozen.context.knownLiterals)
                        },
                        emit: { event in
                            if event.kind == .retrying,
                                event.value["code"].string == HelperError.unsupportedEffort.rawValue
                            {
                                activeMeta = activeMeta.setting("effortRejected", .bool(true))
                            }
                            events.yield(
                                .init(
                                    event.kind,
                                    Self.redactedCopy(
                                        event.value, redactor: redactor, known: frozen.context.knownLiterals),
                                    error: event.error))
                        })
                    effort = result.effort
                    let terminal = result.terminal
                    let actual = result.body
                    let status = terminal["status"].string ?? "failed"
                    for source in HelperHostedWebSearch.sources(in: terminal) where !webSources.contains(source) {
                        webSources.append(source)
                    }
                    try HelperInferenceWorkers.current?.check()
                    try Task.checkCancellation()
                    events.yield(.init(.answerMeta, metadata(q, effort: effort)))
                    if status != "completed" || result.refused {
                        try await save(
                            q, history: history, sent: sent, redactor: redactor, turns: completeTurns,
                            sentEffort: effort, terminal: terminal, known: frozen.context.knownLiterals)
                        _ = try await store.checkRun(execution.runID)
                        let canContinue = true
                        if canContinue, status == "incomplete",
                            terminal["incomplete_details"]["reason"].string == "max_output_tokens", !result.refused,
                            let ceiling = result.outputCeiling,
                            let measuredInput = terminal["usage"]["input_tokens"].int
                        {
                            guard let work = HelperInferenceWorkers.current else { throw HelperError.cancelled }
                            var retained = frozen
                            retained.redactor = redactor
                            try await store.waitForLonger(execution.runID)
                            longer = Longer(
                                runID: execution.runID, frozen: retained, history: history, turns: completeTurns,
                                activeStart: activeStart, rounds: rounds, turnReasoning: turnReasoning,
                                repairsUsed: repairsUsed, previousOutput: ceiling, input: measuredInput,
                                textEstimate: try HelperRequestBuilder.textualEstimate(actual), effort: effort,
                                shared: shared, route: model.billing, replay: replay, webSources: webSources,
                                work: work, emit: onDeferredEvent)
                        }
                        let partial = (terminal["output"].array ?? []).flatMap { $0["content"].array ?? [] }.compactMap
                        { $0["text"].string ?? $0["refusal"].string }.joined()
                        events.yield(
                            .init(
                                .partial,
                                Self.redactedCopy(
                                    .string(partial), redactor: redactor, known: frozen.context.knownLiterals)))
                        throw result.refused ? HelperError.refused : HelperError.incomplete
                    }
                    let output = terminal["output"].array ?? []
                    let calls = output.filter { $0["type"].string == "function_call" }
                    let content = output.flatMap { $0["content"].array ?? [] }
                    guard !content.contains(where: { $0["type"].string == "refusal" }) else {
                        throw HelperError.refused
                    }
                    var violation: ModelViolation?
                    var violationCode = HelperError.protocolMismatch
                    var rawAnswer: HelperJSON?
                    var evidence = false
                    var observedIDs = Set<String>()
                    if terminal["output"].array == nil {
                        violation = .invalidFinalJSON
                    } else if calls.count > 1 {
                        violation = .extraCalls
                    } else if model.billing == .chatgptPlan && !calls.allSatisfy({ $0["namespace"].string == "doppel" })
                    {
                        violation = .wrongNamespace
                    } else if let call = calls.first {
                        if let name = call["name"].string, let arguments = call["arguments"].string,
                            call["call_id"].string != nil
                        {
                            let offered =
                                rules.offeredTools(
                                    device: "mac", fullAuthority: fullAuthority,
                                    includePeerActions: await peerActionsAvailable()
                                ).array ?? []
                            if actual["tool_choice"].string == "none" || (!fullAuthority && rounds >= 4)
                                || !offered.contains(where: { $0["name"].string == name })
                                || rules.tools.array?.contains(where: { $0["name"].string == name }) != true
                            {
                                violation = .forbiddenCall
                            } else if (try? HelperJSON.decode(Data(arguments.utf8))) == nil {
                                violation = .forbiddenCall
                            } else if name == "do_action",
                                let args = try? HelperAuthority.decodeTable(Data(arguments.utf8)),
                                let id = args["action"]["id"].string, (try? rules.action(id)) == nil
                            {
                                violation = .unknownActionID
                                violationCode = .unsupported
                            }
                        } else {
                            violation = .forbiddenCall
                        }
                    } else {
                        let text = content.filter { $0["type"].string == "output_text" }.compactMap {
                            $0["text"].string
                        }.joined()
                        do { rawAnswer = try HelperJSON.decode(Data(text.utf8)) } catch is DecodingError {
                            violation = .invalidFinalJSON
                            violationCode = .protocolMismatch
                        } catch { throw HelperFailureClassification.unexpected(error, eventType: "finalAnswerDecode") }
                        if let rawAnswer, violation == nil {
                            if (rawAnswer["proposals"].array ?? []).contains(where: { row in
                                guard let id = row["action_id"].string else { return false }
                                return (try? rules.action(id)) == nil
                            }) {
                                violation = .unknownActionID
                                violationCode = .unsupported
                            } else {
                                do {
                                    if fullAuthority {
                                        observedIDs = Set(await store.run(execution.runID)?.observationIDs ?? [])
                                    }
                                    evidence = try rules.validateAnswer(
                                        rawAnswer, evidence: frozen.context.evidenceIDs.union(observedIDs))
                                } catch let known as HelperError {
                                    violation = .answerValidation
                                    violationCode = known
                                } catch {
                                    throw HelperFailureClassification.unexpected(error, eventType: "answerValidation")
                                }
                            }
                        }
                    }
                    if let violation {
                        guard !repairing, repairsUsed < 2 else {
                            throw HelperRouteFailure(
                                code: violationCode, detail: .object(["violation": .string(violation.rawValue)]))
                        }
                        let note = Self.repairNote(violation)
                        let repairHistory = history + [note]
                        let measuredInput = terminal["usage"]["input_tokens"].int
                        let measuredText = try HelperRequestBuilder.textualEstimate(actual)
                        try await admitRepair(
                            q, model: model, history: repairHistory, effort: effort, shared: shared,
                            runID: execution.runID, replay: replay, turnReasoning: turnReasoning,
                            previousInput: measuredInput, previousTextEstimate: measuredText, output: outputCeiling,
                            largerThan: largerThan, fullAuthority: fullAuthority, rounds: rounds,
                            includePeerActions: await peerActionsAvailable())
                        history = repairHistory
                        repairsUsed += 1
                        repairing = true
                        repairViolation = violation
                        previousInput = measuredInput
                        previousTextEstimate = measuredText
                        reasoning = 0
                        events.yield(
                            .init(
                                .retrying,
                                .object(["reason": .string("modelRepair"), "violation": .string(violation.rawValue)])))
                        continue
                    }
                    try await save(
                        q, history: history, sent: sent, redactor: redactor, turns: completeTurns, sentEffort: effort,
                        terminal: terminal, known: frozen.context.knownLiterals)
                    replay.appendProviderOutput(output)
                    history += output
                    previousInput = terminal["usage"]["input_tokens"].int
                    previousTextEstimate = try HelperRequestBuilder.textualEstimate(actual)
                    reasoning =
                        terminal["usage"]["output_tokens_details"]["reasoning_tokens"].int ?? terminal["usage"][
                            "output_tokens"
                        ].int ?? 0
                    turnReasoning += reasoning
                    largerThan = nil
                    repairing = false
                    repairViolation = nil
                    if let call = calls.first {
                        let callID = call["call_id"].string!
                        let name = call["name"].string!
                        let arguments = call["arguments"].string!
                        rounds = try await store.recordRunTool(execution.runID)
                        let result: ToolResult
                        do {
                            let args =
                                try
                                (fullAuthority && !HelperRules.legacyToolNames.contains(name)
                                ? HelperAuthority.decodeTable(Data(arguments.utf8))
                                : HelperJSON.decode(Data(arguments.utf8)))
                            guard
                                rules.offeredTools(
                                    device: "mac", fullAuthority: fullAuthority,
                                    includePeerActions: await peerActionsAvailable()
                                ).array?.contains(where: { $0["name"].string == name }) == true,
                                let tool = rules.tools.array?.first(where: { $0["name"].string == name })
                            else { throw HelperError.unsupported }
                            try HelperRules.validate(args, schema: tool["parameters"])
                            events.yield(.init(.checking, .string(name)))
                            if fullAuthority {
                                result = try await loopTool(
                                    name: name, callID: callID, args: args, question: q, runID: execution.runID,
                                    redactor: &redactor, events: events)
                            } else {
                                let call = ValidatedReadCall(
                                    name: name, callID: callID, arguments: args,
                                    timeoutMs: name == "peer_status" ? 10_000 : 2_000)
                                result = await boundedRead(call, target: q.invocation.target)
                            }
                        } catch let known as HelperError {
                            result = .object(["ok": .bool(false), "reason": .string(known.rawValue)])
                        } catch {
                            throw HelperFailureClassification.unexpected(error, eventType: "toolExecution")
                        }
                        let displayResult =
                            name == "run_shell"
                            ? redactor.redactShellResult(result, known: frozen.context.knownLiterals)
                            : redactor.redact(result, known: frozen.context.knownLiterals)
                        let masked =
                            fullAuthority
                            ? HelperSecretRedaction.preservingFactIDs(result, in: displayResult, tool: name)
                            : displayResult
                        let bounded: HelperJSON =
                            (try masked.data().count)
                                <= (["peer_status", "run_shell"].contains(name) ? 32 * 1024 : 16 * 1024)
                            ? masked : .object(["ok": .bool(false), "reason": .string("tooLarge")])
                        let item = HelperJSON.object([
                            "type": .string("function_call_output"), "call_id": .string(callID),
                            "output": .string(try bounded.text()),
                        ])
                        if fullAuthority { replay.appendAppFacts([item]) }
                        events.yield(.init(.readResult, .object(["name": .string(name), "result": bounded])))
                        history.append(item)
                        try await save(
                            q, history: history, sent: sent, redactor: redactor, turns: completeTurns,
                            sentEffort: effort, known: frozen.context.knownLiterals)
                        if fullAuthority, name == "ask_user", bounded["ok"].bool == true {
                            endReason = "askUser"
                            let summary = await appAnswer(runID: execution.runID, reason: endReason)
                            let answer = Self.redactedCopy(
                                summary, redactor: redactor, known: frozen.context.knownLiterals
                            ).setting("ask_user", bounded["ask_user"]).setting(
                                "ask_back", bounded["ask_user"]["question"])
                            completeTurns.append(
                                try appTurn(q, user: frozen.user, answer: answer, route: model.billing.rawValue))
                            try await save(
                                q, history: history, sent: sent, redactor: redactor, turns: completeTurns,
                                sentEffort: effort, answer: answer, known: frozen.context.knownLiterals,
                                publish: { events.yield(.init(.answer, answer)) })
                            break
                        }
                        continue
                    }
                    let validatedAnswer = rawAnswer!
                    let references = HelperAnswerReferences(answer: validatedAnswer)
                    var enriched = validatedAnswer.setting(
                        "knowledge_ids",
                        .array(rules.dictionary.entries(for: references.knowledgeIDs).map { .string($0.id) }))
                    enriched = HelperAnswerReferences.enriched(
                        enriched,
                        from: terminal.setting("web_sources", .array(webSources.map(\.json))).setting(
                            "output", .array(Array(history.dropFirst(activeStart)))))
                    if fullAuthority {
                        enriched = enriched.setting(
                            "run_summary", await appAnswer(runID: execution.runID, reason: "completed")["run_summary"])
                    }
                    let historyAnswer = Self.redactedCopy(
                        enriched, redactor: redactor, known: frozen.context.knownLiterals, evidenceIDs: observedIDs)
                    let answer = historyAnswer.setting("knowledge_ids", enriched["knowledge_ids"]).setting(
                        "web_sources", enriched["web_sources"])
                    let answerID = UUID().uuidString.lowercased()
                    var accepted = [HelperProposal]()
                    for (index, row) in (validatedAnswer["proposals"].array ?? []).enumerated() {
                        let action = try rules.action(row["action_id"].string ?? "")
                        let group = action["groups"].array?.first?.string ?? ""
                        let peer = frozen.context.payload["peer"]
                        let remote = action["owner"] != frozen.context.payload["header"]["source"]
                        let clear = action["id"].string == "mac.clearScreenNetworkChoice"
                        let observation = peer["settings"].array?.first {
                            $0["groupID"].string == group
                                && (group != "mac.screenRoute"
                                    || ($0["redactedValues"]["present"].bool != nil) == clear)
                        }
                        let target =
                            remote
                            ? HelperTarget(
                                installation: peer["installation"].string ?? "", device: q.invocation.target.device,
                                peerBinding: q.invocation.target.peerBinding)
                            : (clear
                                ? HelperTarget(
                                    installation: q.invocation.target.installation, device: q.invocation.target.device,
                                    peerBinding: q.invocation.target.peerBinding,
                                    subject: frozen.context.bundles[group + ".current"]?.values["network"].string)
                                : q.invocation.target)
                        let expected =
                            remote
                            ? observation.map { SettingBundle(groupID: group, values: $0["redactedValues"]) }
                            : frozen.context.bundles[clear ? group + ".current" : group]
                        let reason = Self.redactedCopy(
                            row["reason"], redactor: redactor, known: frozen.context.knownLiterals
                        ).string!
                        let p = HelperProposal(
                            id: answerID + ":" + String(index), answerID: answerID, conversationID: q.conversationID,
                            reason: reason,
                            change: .init(actionID: action["id"].string!, value: row["value"], target: target),
                            expected: expected, evidenceValid: evidence,
                            remoteExpectation: remote ? observation?["expectation"] : nil)
                        proposals[p.id] = p
                        accepted.append(p)
                    }
                    completeTurns.append(
                        try appTurn(q, user: frozen.user, answer: historyAnswer, route: model.billing.rawValue))
                    try await save(
                        q, history: history, sent: sent, redactor: redactor, turns: completeTurns, sentEffort: effort,
                        answer: answer, proposals: accepted, known: frozen.context.knownLiterals)
                    try HelperInferenceWorkers.current?.check()
                    try Task.checkCancellation()
                    events.yield(.init(.answer, answer))
                    for p in accepted { events.yield(.init(.proposal, try HelperJSON.from(p))) }
                    if !fullAuthority, await store.setting("applyMode").string == "auto", let applyProposal {
                        for p in accepted {
                            try HelperInferenceWorkers.current?.check()
                            try Task.checkCancellation()
                            do {
                                let receipt = try await HelperRunScope.$runID.withValue(execution.runID) {
                                    try await applyProposal(p, .auto)
                                }
                                events.yield(.init(.operation, receipt))
                                if receipt["state"].string == "unknown" { break }
                            } catch {
                                try HelperInferenceWorkers.current?.check()
                                try Task.checkCancellation()
                                let failure = HelperFailureClassification.unexpected(error, eventType: "autoApply")
                                let detail = failure.detail.setting("proposalID", .string(p.id)).setting(
                                    "code", .string(failure.code.rawValue))
                                events.yield(.init(.error, detail, error: failure.code))
                            }
                        }
                    }
                    break
                } catch {
                    try Task.checkCancellation()
                    let failure = HelperFailureClassification.unexpected(error, eventType: "engineTurn")
                    let code = failure.code
                    if failure.detail["reason"].string == HelperHostedWebSearch.rejectionReason {
                        try await save(
                            q, history: history, sent: sent, redactor: redactor, turns: completeTurns,
                            sentEffort: effort,
                            terminal: HelperHostedWebSearch.rejectionTerminal(code: code),
                            known: frozen.context.knownLiterals)
                        events.yield(.init(.answerMeta, metadata(q, effort: effort)))
                    }
                    if fullAuthority && code == .questionLimit { throw error }
                    if !fellBack, HelperCredentials.canFallBack(code, from: model.billing) {
                        let other: HelperBilling = model.billing == .apiKey ? .chatgptPlan : .apiKey
                        let carried = fullAuthority ? replay.carriedToolFacts(history) : []
                        let repairItems = repairViolation.map { [Self.repairNote($0)] } ?? []
                        var switchedReplay = earlier
                        switchedReplay.appendAppFacts(carried)
                        if let replacement = try? await inference.choose(
                            q, shared: shared, only: other, output: outputCeiling, largerThan: largerThan,
                            finalOnly: !fullAuthority && rounds == 4, replay: switchedReplay,
                            fullAuthority: fullAuthority, includePeerActions: includePeerActions,
                            items: { candidate in
                                let value = try Self.fitted(
                                    q, turns: frozen.turns, user: frozen.user, model: candidate, rules: self.rules,
                                    local: self.store.installationID, replay: earlier, fullAuthority: fullAuthority,
                                    includePeerActions: includePeerActions)
                                return (value.history + carried + repairItems, value.reasoning)
                            })
                        {
                            activeMeta = .object([
                                "route": .string(other.rawValue), "viaPeer": .bool(false),
                                "fellBackFrom": .string(model.billing.rawValue),
                                "fellBackReason": .string(code.rawValue),
                            ])
                            try await store.recordRunPathSwitch(
                                execution.runID, from: model.billing.rawValue, to: other.rawValue, reason: code.rawValue
                            )
                            model = replacement
                            fellBack = true
                            effort = model.effort(q.effort)
                            fitted = try Self.fitted(
                                q, turns: frozen.turns, user: frozen.user, model: model, rules: rules,
                                local: store.installationID, replay: earlier, fullAuthority: fullAuthority,
                                includePeerActions: includePeerActions)
                            completeTurns = fitted.turns
                            history = fitted.history + carried + repairItems
                            replay = switchedReplay
                            activeStart = fitted.history.count - 1
                            turnReasoning = 0
                            reasoning = fitted.reasoning
                            previousInput = nil
                            previousTextEstimate = nil
                            events.yield(
                                .init(
                                    .retrying,
                                    .object(["reason": .string(code.rawValue), "route": .string(other.rawValue)])))
                            events.yield(.init(.text, .string("")))
                            continue
                        }
                    }
                    throw error
                }
            }
        } catch {
            let failure =
                Task.isCancelled
                ? HelperRouteFailure(code: .cancelled, detail: .null)
                : HelperFailureClassification.unexpected(error, eventType: "engineRun")
            let code = failure.code
            endReason = code.rawValue
            failureDetail = failure.detail
            if failureDetail["reason"].string == HelperHostedWebSearch.rejectionReason {
                events.yield(.init(.partial, .string(HelperHostedWebSearch.rejectionMessage)))
                events.yield(.init(.error, failureDetail.setting("code", .string(code.rawValue)), error: .refused))
            } else if fullAuthority, let executionID,
                [HelperError.questionLimit, .monthlyLimit, .inputLimit, .responseTooLarge, .peerRouteLost].contains(
                    code)
            {
                longer = nil
                let answer = Self.redactedCopy(
                    await appAnswer(runID: executionID, reason: endReason), redactor: HelperRedactor(), known: [:])
                do {
                    let value = try await appAnswerValue(q, answer: answer)
                    if value["sent"].array?.isEmpty == true { events.yield(.init(.preview, .null)) }
                    try await store.saveConversation(q.conversationID, value: value)
                } catch { events.yield(.init(.error, error: .storeError)) }
                events.yield(.init(.answer, answer))
            } else {
                events.yield(
                    .init(
                        .error,
                        Self.redactedCopy(
                            failureDetail == .null ? .null : failureDetail.setting("code", .string(code.rawValue)),
                            redactor: HelperRedactor(), known: [:]), error: code))
            }
        }
        if let executionID, longer?.runID != executionID {
            await peerActions?.cancelPending(runID: executionID)
            do {
                try await store.closeRun(executionID, reason: endReason)
                runProposals.removeValue(forKey: executionID)
            } catch { events.yield(.init(.error, error: .storeError)) }
        }
        events.yield(.init(.stopped))
    }
    private func appTurn(_ q: HelperQuestion, user: HelperJSON, answer: HelperJSON, route: String?) throws -> HelperJSON
    {
        .object([
            "questionID": .string(q.id), "items": .array(try HelperHistory.completed(user: user, answer: answer)),
            "reasoningAllowance": .string("0"), "route": route.map(HelperJSON.string) ?? .null,
            "payer": .string(store.installationID),
        ])
    }
    private func appAnswerValue(_ q: HelperQuestion, answer: HelperJSON, user: HelperJSON? = nil, route: String? = nil)
        async throws -> HelperJSON
    {
        let saved =
            try await store.conversation(q.conversationID) ?? .object(["version": .int(1), "turns": .array([])])
        let sameQuestion = saved["questionID"].string == q.id
        var redactor = HelperRedactor(correspondence: try await store.correspondence(q.conversationID))
        let original =
            user ?? (sameQuestion ? saved["history"].array?.last { $0["role"].string == "user" } : nil)
            ?? .object([
                "role": .string("user"),
                "content": .array([.object(["type": .string("input_text"), "text": .string(redactor.redact(q.text))])]),
            ])
        var turns = (saved["turns"].array ?? []).filter { $0["questionID"].string != q.id }
        turns.append(
            try appTurn(
                q, user: original, answer: answer,
                route: route ?? (sameQuestion ? saved["answerMeta"]["route"].string : nil)
            )
            .setting("answerMeta", sameQuestion ? saved["answerMeta"] : .null))
        let current = sameQuestion ? saved : .object(["version": .int(1), "sent": .array([])])
        return current.setting("questionID", .string(q.id)).setting("updatedAtUtcMs", .string(String(clock.utc())))
            .setting("model", .string(q.model)).setting("effort", .string(q.effort))
            .setting("history", sameQuestion ? saved["history"] : .array(HelperHistory.plain([original])))
            .setting("turns", .array(turns)).setting("answer", answer)
    }
    private static let missingAttachment = "Doppel attachment: \n"

    private nonisolated static func earlierInput(_ item: HelperJSON) -> HelperJSON {
        guard item["role"].string == "user", var parts = item["content"].array else { return item }
        for i in parts.indices where parts[i][HelperAttachmentReference.idKey].string != nil {
            if let text = parts[i]["text"].string, text.hasPrefix(missingAttachment) {
                parts[i] = .object([
                    "type": .string("input_text"), "text": .string(String(text.dropFirst(missingAttachment.count))),
                ])
            }
        }
        return item.setting("content", .array(parts))
    }

    private nonisolated static func fitted(
        _ q: HelperQuestion, turns: [HelperJSON], user: HelperJSON, model: HelperRouteModel, rules: HelperRules,
        local: String, replay: HelperReplay, fullAuthority: Bool = false, includePeerActions: Bool = false
    ) throws -> (turns: [HelperJSON], history: [HelperJSON], reasoning: Int64) {
        var kept = turns
        let builder = HelperRequestBuilder(
            rules: rules, actions: Set(rules.actions.compactMap { $0["id"].string }), fullAuthority: fullAuthority,
            includePeerActions: includePeerActions)
        while true {
            let history =
                HelperHistory.replay(
                    kept, route: model.billing, payer: local, local: local, messages: HelperHistory.displayed
                ).map(earlierInput) + [user]
            let reasoning: Int64 = 0
            let body = try model.body(builder, effort: model.effort(q.effort), history: history, replay: replay)
            if try HelperRequestBuilder.estimate(body, reasoning: reasoning) <= model.inputLimit {
                return (kept, history, reasoning)
            }
            guard !kept.isEmpty else { throw HelperError.inputLimit }
            kept.removeFirst()
        }
    }
    private static func executionUser(_ user: HelperJSON, fullAuthority: Bool) throws -> HelperJSON {
        guard var content = user["content"].array, let first = content.first, let text = first["text"].string else {
            throw HelperError.invalid
        }
        var context = try HelperJSON.decode(Data(text.utf8))
        var request = context["request"].object ?? [:]
        request.removeValue(forKey: "effectiveMode")
        request.removeValue(forKey: "executionDevice")
        if fullAuthority {
            request["effectiveMode"] = .string("fullAuthority")
            request["executionDevice"] = .string("mac")
        }
        context = context.setting("request", .object(request))
        content[0] = first.setting("text", .string(try context.text()))
        return user.setting("content", .array(content))
    }

    private func loopTool(
        name: String, callID: String, args: HelperJSON, question: HelperQuestion, runID: String,
        redactor: inout HelperRedactor, events: AsyncStream<HelperEvent>.Continuation
    ) async throws -> HelperJSON {
        try Task.checkCancellation()
        switch name {
        case "run_probe":
            try HelperWire.closed(args, ["probe"])
            try HelperWire.closed(args["probe"], ["id", "args"])
            guard let id = args["probe"]["id"].string, let source = probeSource else { throw HelperError.unavailable }
            let definition = try rules.probes.validate(id: id, device: "mac", arguments: args["probe"]["args"])
            let evidence = try await store.evidence(forRun: runID)
            let runner = try await HelperProbeRunner(
                catalog: rules.probes, device: "mac", installationID: store.installationID, source: source,
                evidence: evidence, clock: clock)
            let inputRedactor = redactor
            let work = try await store.startRunTool(runID) {
                Task {
                    try await runner.run(
                        id, arguments: args["probe"]["args"], redactor: inputRedactor,
                        deadline: clock.monotonic() + definition.timeoutMs)
                }
            }
            let result = try await withTaskCancellationHandler(
                operation: { try await work.value }, onCancel: { work.cancel() })
            redactor = result.redactor
            if result.observation["ok"].bool == true, let observation = result.observation["observationID"].string {
                try await store.recordRunObservations(runID, observationIDs: [observation])
            }
            return result.observation
        case "do_action":
            try await runAllowances.ensure(runID, kind: .mutation)
            try HelperWire.closed(args, ["action"])
            try HelperWire.closed(args["action"], ["id", "args"])
            guard let id = args["action"]["id"].string, let loopActions else { throw HelperError.unavailable }
            let result: HelperJSON
            if try rules.action(id)["owner"].string != "mac", let peerActions {
                result = try await peerActions.loopAction(
                    id: id, args: args["action"]["args"], runID: runID, conversationID: question.conversationID)
            } else {
                result = try await loopActions.loopAction(
                    id: id, args: args["action"]["args"], target: question.invocation.target, runID: runID,
                    conversationID: question.conversationID)
            }
            if result["proposal"].object != nil {
                let proposal = try result["proposal"].decoded(HelperProposal.self)
                proposals[proposal.id] = proposal
                runProposals[runID, default: []].append(proposal)
                events.yield(.init(.proposal, try HelperJSON.from(proposal)))
            }
            if result["receipt"].object != nil { events.yield(.init(.operation, result["receipt"])) }
            for receipt in result["restore"].array ?? [] { events.yield(.init(.operation, receipt)) }
            return result
        case "ask_user":
            return .object(["ok": .bool(true), "ask_user": args])
        case "run_shell":
            guard let shellRunner, let reason = args["reason"].string, let expected = args["expected"].string else {
                throw HelperError.unavailable
            }
            let maskedReason = redactor.redact(reason)
            let maskedExpected = redactor.redact(expected)
            let result = await shellRunner(question, runID, callID, args, maskedReason, maskedExpected)
            if result["receipt"].object != nil { events.yield(.init(.operation, result["receipt"])) }
            return result
        default:
            guard HelperRules.legacyToolNames.contains(name) else { throw HelperError.unsupported }
            let work = try await store.startRunTool(runID) {
                Task<HelperJSON, Error> {
                    await self.boundedRead(
                        .init(name: name, callID: callID, arguments: args, timeoutMs: 10_000),
                        target: question.invocation.target)
                }
            }
            let result = try await withTaskCancellationHandler(
                operation: { try await work.value }, onCancel: { work.cancel() })
            if result["ok"].bool == true,
                let id = try await store.recordOwnerObservation(runID, operationID: callID, facts: result)
            {
                return result.setting("observationID", .string(id))
            }
            return result
        }
    }

    func appAnswer(runID: String, reason: String) async -> HelperJSON {
        let run = await store.run(runID)
        var groups: [String: [HelperJSON]] = ["done": [], "failed": [], "notVerified": [], "notDone": []]
        for operation in run?.operations ?? [] where [.mutation, .restore, .shell].contains(operation.kind) {
            let receipt = HelperActions.loopReceipt(operation.receipt)
            let state = operation.receiptState(receipt)
            let bucket = operation.terminal ? HelperActions.resultGroup(receipt, state: state) : "notDone"
            groups[bucket, default: []].append(receipt)
        }
        let summary = HelperJSON.object([
            "runID": .string(runID), "endReason": .string(reason),
            "done": .array(groups["done"]!), "failed": .array(groups["failed"]!),
            "notVerified": .array(groups["notVerified"]!), "notDone": .array(groups["notDone"]!),
            "steps": .array(
                (run?.operations ?? []).map { operation in
                    .object([
                        "operationID": .string(operation.operationID), "kind": .string(operation.kind.rawValue),
                        "state": .string(operation.state.rawValue), "receipt": operation.receipt,
                    ])
                }),
        ])
        let answer: HelperJSON = .object([
            "summary": .string(
                "실행을 마쳤어요. 완료 \(groups["done"]!.count), 실패 \(groups["failed"]!.count), 확인 못 함 \(groups["notVerified"]!.count), 실행하지 않음 \(groups["notDone"]!.count)"
            ),
            "verdict": .string("unclear"), "causes": .array([]), "user_steps": .array([]), "proposals": .array([]),
            "log_digest": .null, "ask_back": .null, "run_summary": summary,
        ])
        return HelperSecretRedaction.preservingFactIDs(answer, in: HelperSecretRedaction.apply(answer))
    }

    private func boundedRead(_ call: ValidatedReadCall, target: HelperTarget) async -> ToolResult {
        await withTaskGroup(of: HelperJSON.self) { group in
            group.addTask { await self.backend.read(call, boundTo: target) }
            group.addTask {
                do { try await Task.sleep(until: call.deadline, clock: .continuous) } catch {}
                return .object(["ok": .bool(false), "reason": .string("unavailable")])
            }
            let result = await group.next() ?? .object(["ok": .bool(false), "reason": .string("unavailable")])
            group.cancelAll()
            return result
        }
    }
    private static func repairNote(_ violation: ModelViolation) -> HelperJSON {
        HelperHistory.modelRepairNote(violation.rawValue)!
    }
    private func admitRepair(
        _ q: HelperQuestion, model: HelperRouteModel, history: [HelperJSON], effort: String?, shared: Bool,
        runID: String,
        replay: HelperReplay, turnReasoning: Int64, previousInput: Int64?, previousTextEstimate: Int64?, output: Int64,
        largerThan: Int64?, fullAuthority: Bool, rounds: Int, includePeerActions: Bool
    ) async throws {
        try HelperInferenceWorkers.current?.check()
        try Task.checkCancellation()
        var finalOnly = !fullAuthority && rounds == 4
        let run = try await store.checkRun(runID)
        if fullAuthority {
            if run.count(.request) >= run.requestAllowance { try await runAllowances.ensure(runID, kind: .request) }
            finalOnly = false
        }
        let builder = HelperRequestBuilder(
            rules: rules, actions: Set(rules.actions.compactMap { $0["id"].string }), fullAuthority: fullAuthority,
            includePeerActions: includePeerActions,
            webSearchEnabled: await store.setting("webSearchEnabled").bool ?? true)
        let fitted = try builder.fitted(
            model: model, effort: effort, history: history, historyReasoning: turnReasoning,
            previousInput: previousInput, previousTextEstimate: previousTextEstimate, output: output,
            finalOnly: finalOnly, replay: replay)
        if case .apiKey(var priced) = model {
            priced.price = try await resolveModel(q.model).price
            _ = try await store.estimate(
                .init(
                    question: q, model: priced, input: fitted.input, shared: shared, outputCeiling: output,
                    largerThan: largerThan, webSearchEnabled: HelperHostedWebSearch.enabled(in: fitted.body)))
        }
    }
    private func metadata(_ q: HelperQuestion, effort: String?) -> HelperJSON {
        activeMeta.setting("effortRejected", .bool(activeMeta["effortRejected"].bool == true)).setting(
            "model", .string(q.model)
        ).setting("requestedEffort", .string(q.effort)).setting("sentEffort", effort.map(HelperJSON.string) ?? .null)
    }
    private nonisolated static func redactedCopy(
        _ value: HelperJSON, redactor: HelperRedactor, known: [String: String], evidenceIDs: Set<String> = []
    ) -> HelperJSON {
        var display = redactor
        let masked = HelperAttachmentReference.redactedProviderInput(value, redactor: &display, known: known)
        return value["run_summary"].object != nil
            ? HelperSecretRedaction.preservingFactIDs(value, in: masked, evidenceIDs: evidenceIDs) : masked
    }
    private nonisolated static func savedCopies(
        history: [HelperJSON], sent: [HelperJSON], answers: [HelperJSON], redactor: HelperRedactor,
        known: [String: String]
    ) -> (history: [HelperJSON], sent: [HelperJSON]) {
        var copy = redactor
        let mask: (HelperJSON) -> HelperJSON = {
            HelperAttachmentReference.redactedProviderInput($0, redactor: &copy, known: known)
        }
        return (
            HelperHistory.redacted(history, answers: answers, mask: mask),
            sent.map { HelperHistory.redactedRequest($0, answers: answers, mask: mask) }
        )
    }
    private nonisolated static func previewCopy(
        _ value: HelperJSON, redactor: HelperRedactor, known: [String: String], answers: [HelperJSON]
    ) -> HelperJSON {
        func scrub(_ item: HelperJSON) -> HelperJSON {
            if let fields = item.object, let type = fields["type"]?.string,
                type == "input_image" || type == "input_file"
            {
                let opaque = type == "input_image" ? "image_url" : "file_data"
                return .object(
                    fields.reduce(into: [:]) { result, pair in
                        guard pair.key != HelperAttachmentReference.idKey,
                            pair.key != HelperAttachmentReference.estimatedTokensKey
                        else { return }
                        result[pair.key] = pair.key == opaque ? .string("[첨부 바이트는 첨부 목록에서 확인]") : scrub(pair.value)
                    })
            }
            if let fields = item.object { return .object(fields.mapValues(scrub)) }
            if let values = item.array { return .array(values.map(scrub)) }
            return item
        }
        var display = redactor
        var preview = scrub(
            HelperHistory.redactedRequest(value, answers: answers) {
                HelperAttachmentReference.redactedProviderInput($0, redactor: &display, known: known)
            })
        if let developer = value["input"].array?.first, developer["role"].string == "developer",
            let input = preview["input"].array, !input.isEmpty
        {
            preview = preview.setting("input", .array([developer] + input.dropFirst()))
        }
        return preview
    }
    private func save(
        _ q: HelperQuestion, history: [HelperJSON], sent: [HelperJSON], redactor: HelperRedactor, turns: [HelperJSON],
        sentEffort: String?,
        terminal: HelperJSON = .null, answer: HelperJSON = .null, proposals: [HelperProposal] = [],
        known: [String: String], publish: (@Sendable () -> Void)? = nil
    ) async throws {
        try await store.saveCorrespondence(q.conversationID, map: redactor.correspondence)
        func display(_ value: HelperJSON) -> HelperJSON { Self.redactedCopy(value, redactor: redactor, known: known) }
        let copies = Self.savedCopies(
            history: history, sent: sent, answers: HelperHistory.answers(turns), redactor: redactor, known: known)
        let savedTurns = turns.map { turn in
            let current = turn["questionID"].string == q.id
            let items = turn["items"].array ?? []
            let user = HelperHistory.plain(items.filter { $0["role"].string == "user" })
            let saved = HelperJSON.array(user.map(display) + items.filter { $0["role"].string == "assistant" })
            return turn.setting("items", saved).setting("reasoningAllowance", .string("0"))
                .setting("answerMeta", current ? metadata(q, effort: sentEffort) : turn["answerMeta"])
        }
        let pending = activeRun.flatMap { runProposals[$0] } ?? []
        let cards = proposals + pending.filter { pending in !proposals.contains { $0.id == pending.id } }
        var savedAnswer = answer
        if answer.object != nil {
            let refs = HelperAnswerReferences(answer: answer)
            savedAnswer = savedAnswer.setting(
                "knowledge_ids", .array(rules.dictionary.entries(for: refs.knowledgeIDs).map { .string($0.id) })
            )
            .setting("web_sources", .array(refs.webSources.map(\.json)))
        }
        let value: HelperJSON = .object([
            "version": .int(1), "updatedAtUtcMs": .string(String(clock.utc())), "questionID": .string(q.id),
            "model": .string(q.model), "effort": .string(q.effort),
            "history": .array(copies.history), "sent": .array(copies.sent),
            "turns": .array(savedTurns), "answerMeta": metadata(q, effort: sentEffort),
            "terminal": display(terminal), "answer": savedAnswer, "proposals": try HelperJSON.from(cards),
        ])
        if let publish, let activeRun {
            try await store.finishRunAnswer(activeRun, conversationID: q.conversationID, value: value, publish: publish)
        } else {
            try await store.saveConversation(q.conversationID, value: value)
        }
    }
}
