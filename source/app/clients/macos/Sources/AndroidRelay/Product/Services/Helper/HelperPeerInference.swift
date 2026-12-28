import AndroidRelayCore
import CryptoKit
import Foundation

actor HelperPeerInference {
    private struct UploadKey: Hashable { let sender: String, question: String, attempt: String, id: String }
    private struct Upload {
        let kind: String, filename: String, mimeType: String, sha256: String, size: Int, count: Int
        var chunks: [Int: Data]
    }
    private struct Slot {
        let question: String, attempt: String, sender: String, fingerprint: String
        let work: HelperInferenceWorkers.Work
        let budget: HelperDelegatedRequestBudget?
        var task: Task<Void, Never>?, result: HelperJSON?, error: HelperError?, reason: String?
    }
    private struct RunKey: Hashable { let sender: String, run: String }
    private struct ServedRequest {
        let question: String, attempt: String, fingerprint: String, budget: HelperDelegatedRequestBudget
    }
    private let store: HelperStore, rules: HelperRules, inference: HelperInference, clock: HelperClock
    private var slot: Slot?
    private var activeRun: RunKey?
    private var lastOrdinal = [RunKey: Int64]()
    private var servedRequests = [Int64: ServedRequest]()
    private var uploads = [UploadKey: Upload]()
    private struct QuestionRoute {
        let id: String, route: HelperBilling, retries: HelperRetryBudget
        let fellBackFrom: HelperBilling?, fellBackReason: HelperError?, restarted: Bool
        let input: Int64?, textEstimate: Int64, reasoning: Int64, historyReasoning: Int64, longerOutput: Int64?
        let replay: HelperReplay
    }
    private var questionRoute: QuestionRoute?
    init(store: HelperStore, rules: HelperRules, inference: HelperInference, clock: HelperClock = .init()) {
        self.store = store
        self.rules = rules
        self.inference = inference
        self.clock = clock
    }
    func currentTask() -> Task<Void, Never>? { slot?.task }
    private static func reply(_ state: String, result: HelperJSON? = nil, budget: HelperDelegatedRequestBudget? = nil)
        -> HelperJSON
    {
        let value = HelperJSON.object(["inference": .string(state), "result": result ?? .null])
        return budget.map { value.setting("attemptsUsed", .int($0.attemptsUsed)) } ?? value
    }
    static func failure(_ code: HelperError, budget: HelperDelegatedRequestBudget? = nil, reason: String? = nil)
        -> any Error
    {
        guard budget != nil || reason != nil else { return code }
        return HelperRouteFailure(
            code: code,
            detail: .object([
                "attemptsUsed": .int(budget?.attemptsUsed ?? 0), "reason": reason.map(HelperJSON.string) ?? .null,
            ]))
    }
    func receive(
        kind: String, body: HelperJSON, sender: String, minor: Int = 1, authorized: @escaping @Sendable () -> Bool
    ) async throws -> HelperJSON {
        guard authorized() else { throw HelperError.wrongPeer }
        if kind == "inferenceCancel" {
            if let question = body["questionID"].string {
                uploads = uploads.filter { $0.key.sender != sender || $0.key.question != question }
            }
            if let current = slot, current.sender == sender, current.question == body["questionID"].string {
                slot?.error = .cancelled
                current.task?.cancel()
                return Self.reply("cancelled", budget: current.budget)
            }
            return Self.reply("cancelled")
        }
        if kind == "inferenceResult" {
            guard let current = slot, current.sender == sender, current.question == body["questionID"].string,
                current.attempt == body["attempt"].string
            else {
                let previous = servedRequests.values.first {
                    activeRun?.sender == sender && $0.question == body["questionID"].string
                        && $0.attempt == body["attempt"].string
                }
                throw Self.failure(.notFound, budget: previous?.budget)
            }
            if current.work.cancelled { throw Self.failure(.cancelled, budget: current.budget) }
            if let error = current.error { throw Self.failure(error, budget: current.budget, reason: current.reason) }
            return Self.reply(
                current.result == nil ? "pending" : "done", result: current.result, budget: current.budget)
        }
        guard kind == "inference" else { throw HelperError.unsupported }
        try HelperWire.inference(body, minor: minor)
        if body["attachmentChunk"] != .null { return try acceptAttachment(body["attachmentChunk"], sender: sender) }
        let fullAuthority = Self.fullAuthority(body["items"].array ?? [])
        let judge = body["purpose"].string == "judge"
        guard !judge || minor >= 3 else { throw Self.failure(.unsupported, reason: "versionMismatch") }
        guard !(fullAuthority || judge) || minor >= 2 && body["requestBudget"] != .null else {
            throw Self.failure(.unsupported, reason: "versionMismatch")
        }
        guard body["rulesHash"].string == rules.rulesHash else {
            uploads = uploads.filter {
                $0.key.sender != sender || $0.key.question != body["questionID"].string
                    || $0.key.attempt != body["attempt"].string
            }
            throw Self.failure(.unsupported, reason: minor >= 2 ? "versionMismatch" : nil)
        }
        try HelperWire.cap(body, HelperWire.inferenceBytes, failure: .inputLimit)
        let question = body["questionID"].string!
        let attempt = body["attempt"].string!
        let fingerprint = try HelperRules.digest(body)
        let budget =
            body["requestBudget"] == .null
            ? nil
            : HelperDelegatedRequestBudget(
                body["requestBudget"], supportsContinuation: minor >= 3 && fullAuthority && !judge)
        guard budget == nil || fullAuthority || judge else { throw Self.failure(.invalid, budget: budget) }
        let run = budget.map { RunKey(sender: sender, run: $0.runID) }
        if let run, let budget, budget.requestOrdinal <= lastOrdinal[run, default: 0] {
            guard run == activeRun, let previous = servedRequests[budget.requestOrdinal] else {
                throw HelperError.notFound
            }
            guard previous.fingerprint == fingerprint else { throw Self.failure(.invalid, budget: previous.budget) }
            guard slot?.sender == sender, slot?.question == question, slot?.attempt == attempt else {
                throw Self.failure(.notFound, budget: previous.budget)
            }
        }
        if let current = slot, current.sender == sender, current.question == question,
            current.work.cancelled || current.error == .cancelled
        {
            throw Self.failure(.cancelled, budget: current.attempt == attempt ? current.budget : budget)
        }
        if let current = slot, current.question == question, current.attempt == attempt, current.sender == sender {
            guard current.fingerprint == fingerprint else { throw Self.failure(.invalid, budget: current.budget) }
            if let error = current.error { throw Self.failure(error, budget: current.budget, reason: current.reason) }
            return Self.reply(
                current.result == nil ? "accepted" : "done", result: current.result, budget: current.budget)
        }
        if slot?.task != nil { throw Self.failure(.busy, budget: budget) }
        let work: HelperInferenceWorkers.Work
        do { work = try inference.workers.register() } catch {
            throw Self.failure(
                HelperFailureClassification.unexpected(error, eventType: "peerAdmission").code, budget: budget)
        }
        slot = Slot(
            question: question, attempt: attempt, sender: sender, fingerprint: fingerprint, work: work, budget: budget)
        uploads = uploads.filter { $0.key.sender != sender || $0.key.question == question && $0.key.attempt == attempt }
        if activeRun != run {
            servedRequests.removeAll()
            activeRun = run
        }
        if let run, let budget {
            lastOrdinal[run] = budget.requestOrdinal
            servedRequests[budget.requestOrdinal] = ServedRequest(
                question: question, attempt: attempt, fingerprint: fingerprint, budget: budget)
        }
        let task = Task {
            defer { work.finish() }
            await HelperInferenceWorkers.$current.withValue(work) {
                await self.run(body, sender: sender, budget: budget, authorized: authorized)
            }
        }
        slot?.task = task
        work.attach { task.cancel() }
        return Self.reply("accepted", budget: budget)
    }
    private func acceptAttachment(_ value: HelperJSON, sender: String) throws -> HelperJSON {
        let question = value["questionID"].string!
        let attempt = value["attempt"].string!
        let id = value["attachmentID"].string!
        let key = UploadKey(sender: sender, question: question, attempt: attempt, id: id)
        let size = Int(value["size"].int!)
        let count = Int(value["chunkCount"].int!)
        let index = Int(value["chunkIndex"].int!)
        guard let data = Data(base64Encoded: value["data"].string!) else { throw HelperError.invalid }
        if index == 0 {
            uploads = uploads.filter {
                $0.key.sender != sender || $0.key.question == question && $0.key.attempt == attempt
            }
        }
        let declared = uploads.filter {
            $0.key.sender == sender && $0.key.question == question && $0.key.attempt == attempt && $0.key != key
        }
        .values.reduce(size) { $0 + $1.size }
        guard declared <= 40 * 1024 * 1024 else { throw HelperError.inputLimit }
        var upload =
            uploads[key]
            ?? Upload(
                kind: value["kind"].string!, filename: value["filename"].string!, mimeType: value["mimeType"].string!,
                sha256: value["sha256"].string!, size: size, count: count, chunks: [:])
        guard upload.kind == value["kind"].string, upload.filename == value["filename"].string,
            upload.mimeType == value["mimeType"].string,
            upload.sha256 == value["sha256"].string, upload.size == size, upload.count == count
        else { throw HelperError.invalid }
        if let prior = upload.chunks[index] {
            guard prior == data else { throw HelperError.invalid }
        } else {
            upload.chunks[index] = data
        }
        guard upload.chunks.values.reduce(0, { $0 + $1.count }) <= size else { throw HelperError.invalid }
        uploads[key] = upload
        return Self.reply("accepted")
    }
    private func takeAttachments(_ items: [HelperJSON], sender: String, question: String, attempt: String) throws
        -> [HelperJSON]
    {
        var used = Set<UploadKey>()
        let result = try items.map { item -> HelperJSON in
            guard let content = item["content"].array else { return item }
            return item.setting(
                "content",
                .array(
                    try content.map { part in
                        guard part["type"].string == "doppel_attachment" else { return part }
                        try HelperWire.closed(part, ["type", "attachment_id"])
                        let key = UploadKey(
                            sender: sender, question: question, attempt: attempt, id: part["attachment_id"].string ?? ""
                        )
                        guard UUID(uuidString: key.id)?.uuidString.lowercased() == key.id, let upload = uploads[key],
                            upload.chunks.count == upload.count
                        else { throw HelperError.inputLimit }
                        var data = Data()
                        for index in 0..<upload.count {
                            guard let chunk = upload.chunks[index] else { throw HelperError.inputLimit }
                            data.append(chunk)
                        }
                        guard data.count == upload.size,
                            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == upload.sha256
                        else { throw HelperError.invalid }
                        used.insert(key)
                        if upload.kind == "text" {
                            guard let text = String(data: data, encoding: .utf8) else { throw HelperError.invalid }
                            return .object([
                                "type": .string("input_text"),
                                "text": .string("Doppel attachment: \(upload.filename)\n\(text)"),
                            ])
                        }
                        let encoded = data.base64EncodedString()
                        if upload.kind == "image" {
                            return .object([
                                "type": .string("input_image"), "detail": .string("high"),
                                "image_url": .string("data:\(upload.mimeType);base64,\(encoded)"),
                            ])
                        }
                        var part = HelperJSON.object([
                            "type": .string("input_file"), "filename": .string(upload.filename),
                            "file_data": .string("data:\(upload.mimeType);base64,\(encoded)"),
                        ])
                        if upload.mimeType == "application/pdf" { part = part.setting("detail", .string("high")) }
                        return part
                    }))
        }
        let matching = Set(
            uploads.keys.filter { $0.sender == sender && $0.question == question && $0.attempt == attempt })
        guard matching == used else { throw HelperError.invalid }
        for key in matching { uploads.removeValue(forKey: key) }
        return result
    }
    private func run(
        _ body: HelperJSON, sender: String, budget: HelperDelegatedRequestBudget?,
        authorized: @escaping @Sendable () -> Bool
    ) async {
        let question = body["questionID"].string!
        let attempt = body["attempt"].string!
        let watch = Task {
            while !Task.isCancelled {
                if !authorized() {
                    self.slot?.task?.cancel()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        defer {
            watch.cancel()
            uploads = uploads.filter {
                $0.key.sender != sender || $0.key.question != question || $0.key.attempt != attempt
            }
            if slot?.attempt == attempt { slot?.task = nil }
        }
        do {
            try HelperInferenceWorkers.current?.check()
            try Task.checkCancellation()
            guard authorized() else { throw HelperError.peerRouteLost }
            let budgetFinalOnly = try budget?.check() ?? false
            let target = HelperTarget(installation: store.installationID, device: "phone", peerBinding: sender)
            let q = HelperQuestion(
                id: question, conversationID: body["conversationID"].string!, purpose: body["purpose"].string!,
                text: "", model: body["model"].string!, effort: body["effort"].string ?? "",
                invocation: .init(
                    screenID: "peer", trigger: "helperInference", atUtcMs: String(clock.utc()), target: target),
                capNanoUSD: body["capNanoUSD"].string!)
            let fullAuthority = Self.fullAuthority(body["items"].array ?? [])
            let judge = body["purpose"].string == "judge"
            let previous = judge ? nil : (questionRoute?.id == question ? questionRoute : nil)
            var history = try takeAttachments(
                body["items"].array!, sender: sender, question: question, attempt: attempt)
            var fellBackFrom = previous?.fellBackFrom
            var fellBackReason = previous?.fellBackReason
            let finalOnly = body["finalOnly"].bool! || budgetFinalOnly
            history = Self.developerRepair(history, continuing: previous != nil)
            var replay = previous?.replay ?? Self.phoneHistory(history)
            for index in history.indices {
                let item = history[index]
                if ["reasoning", "function_call", "message", "web_search_call"].contains(item["type"].string ?? "") {
                    guard replay.containsProviderOutput(item) else { throw HelperError.protocolMismatch }
                } else if item["type"].string == "function_call_output" {
                    guard let id = item["call_id"].string, let name = replay.toolName(for: id) else {
                        throw HelperError.protocolMismatch
                    }
                    if fullAuthority, let output = item["output"].string,
                        let facts = try? HelperJSON.decode(Data(output.utf8))
                    {
                        let safe = HelperSecretRedaction.preservingFactIDs(
                            facts, in: HelperSecretRedaction.apply(facts), tool: name)
                        history[index] = item.setting("output", .string(try safe.text()))
                        replay.appendAppFacts([history[index]])
                    }
                }
            }
            let carried = fullAuthority ? replay.carriedToolFacts(history) : []
            replay.appendAppFacts(carried)
            let initialRoute = previous?.route
            let output = body["outputCeiling"].int ?? 12000
            let largerThan = body["outputCeiling"] == .null ? nil : previous?.longerOutput
            let profile = judge ? HelperJudgeInference.profile : nil
            var model = try await inference.choose(
                q, shared: true, starting: initialRoute == nil, preferred: initialRoute, previousInput: previous?.input,
                previousTextEstimate: previous?.textEstimate, previousRoute: initialRoute, output: output,
                largerThan: largerThan, finalOnly: finalOnly, replay: replay,
                historyReasoning: previous?.historyReasoning ?? 0, fullAuthority: fullAuthority,
                executionDevice: "phone", includePeerActions: fullAuthority && budget != nil, profile: profile,
                webSearchEnabled: body["webSearchEnabled"].bool,
                selected: {
                    if let from = $0 {
                        fellBackFrom = from
                        fellBackReason = $1
                    }
                },
                items: { candidate in
                    (
                        initialRoute != nil && candidate.billing != initialRoute
                            ? Self.restart(history, fullAuthority: fullAuthority, replay: replay) : history,
                        candidate.billing == initialRoute ? previous?.reasoning ?? 0 : 0
                    )
                })
            if let initialRoute, initialRoute != model.billing {
                history = Self.restart(history, fullAuthority: fullAuthority, replay: replay)
                replay = HelperReplay(displayedAnswers: replay.displayedAnswers)
                replay.appendAppFacts(carried)
            }
            var effort = model.effort(body["effort"].string)
            var previousInput = model.billing == initialRoute ? previous?.input : nil
            var previousTextEstimate = model.billing == initialRoute ? previous?.textEstimate : nil
            var reasoning = model.billing == initialRoute ? previous?.reasoning ?? 0 : 0
            let retries = largerThan == nil ? previous?.retries ?? HelperRetryBudget() : HelperRetryBudget()
            var restarted = previous?.restarted ?? false
            while true {
                do {
                    let result = try await inference.perform(
                        q, model: model, history: history, effort: effort, shared: true, retries: retries,
                        reasoning: reasoning, previousInput: previousInput, previousTextEstimate: previousTextEstimate,
                        output: output, largerThan: largerThan, finalOnly: finalOnly, askedBy: sender, replay: replay,
                        historyReasoning: model.billing == initialRoute ? previous?.historyReasoning ?? 0 : 0,
                        fullAuthority: fullAuthority, executionDevice: "phone",
                        includePeerActions: fullAuthority && budget != nil, requestBudget: budget, profile: profile,
                        webSearchEnabled: body["webSearchEnabled"].bool, emit: { _ in })
                    let terminal = result.terminal
                    let value = HelperJSON.object([
                        "route": .string(model.billing.rawValue),
                        "fellBackFrom": fellBackFrom.map { .string($0.rawValue) } ?? .null,
                        "fellBackReason": fellBackReason.map { .string($0.rawValue) } ?? .null,
                        "status": .string(result.refused ? "refused" : terminal["status"].string ?? "failed"),
                        "output": terminal["output"], "usage": Self.wireUsage(terminal["usage"]),
                        "sentEffort": result.effort.map(HelperJSON.string) ?? .null,
                        "outputCeiling": result.outputCeiling.map(HelperJSON.int) ?? .null,
                        "incompleteReason": terminal["incomplete_details"]["reason"],
                        "web_search_calls": .int(HelperHostedWebSearch.calls(in: terminal)),
                        "web_sources": .array(HelperHostedWebSearch.sources(in: terminal).map(\.json)),
                    ])
                    try HelperWire.cap(
                        Self.reply("done", result: value, budget: budget), HelperWire.inferenceBytes - 256,
                        failure: .responseTooLarge)
                    try HelperInferenceWorkers.current?.check()
                    try Task.checkCancellation()
                    replay.appendProviderOutput(terminal["output"].array ?? [])
                    if slot?.attempt == attempt, slot?.error == nil { slot?.result = value }
                    if !judge {
                        questionRoute = QuestionRoute(
                            id: question, route: model.billing, retries: retries, fellBackFrom: fellBackFrom,
                            fellBackReason: fellBackReason, restarted: restarted,
                            input: terminal["usage"]["input_tokens"].int,
                            textEstimate: try HelperRequestBuilder.textualEstimate(result.body),
                            reasoning: terminal["status"].string == "incomplete"
                                ? 0
                                : terminal["usage"]["output_tokens_details"]["reasoning_tokens"].int ?? terminal[
                                    "usage"]["output_tokens"].int ?? 0,
                            historyReasoning: (model.billing == initialRoute ? previous?.historyReasoning ?? 0 : 0)
                                + (terminal["status"].string == "incomplete"
                                    ? 0
                                    : terminal["usage"]["output_tokens_details"]["reasoning_tokens"].int ?? terminal[
                                        "usage"]["output_tokens"].int ?? 0),
                            longerOutput: terminal["status"].string == "incomplete"
                                && terminal["incomplete_details"]["reason"].string == "max_output_tokens"
                                ? result.outputCeiling : nil, replay: replay)
                    }
                    return
                } catch {
                    try Task.checkCancellation()
                    let code = HelperFailureClassification.unexpected(error, eventType: "peerInferenceTurn").code
                    if fullAuthority && code == .questionLimit { throw error }
                    if !restarted, HelperCredentials.canFallBack(code, from: model.billing) {
                        if let budget { _ = try budget.check() }
                        let other: HelperBilling = model.billing == .apiKey ? .chatgptPlan : .apiKey
                        let restartedHistory = Self.restart(history, fullAuthority: fullAuthority, replay: replay)
                        var switchedReplay = HelperReplay(displayedAnswers: replay.displayedAnswers)
                        switchedReplay.appendAppFacts(carried)
                        if let replacement = try? await inference.choose(
                            q, shared: true, only: other, output: output, largerThan: largerThan, finalOnly: finalOnly,
                            replay: switchedReplay, fullAuthority: fullAuthority, executionDevice: "phone",
                            includePeerActions: fullAuthority && budget != nil, profile: profile,
                            webSearchEnabled: body["webSearchEnabled"].bool, items: { _ in (restartedHistory, 0) })
                        {
                            fellBackFrom = model.billing
                            fellBackReason = code
                            restarted = true
                            model = replacement
                            history = restartedHistory
                            replay = switchedReplay
                            previousInput = nil
                            previousTextEstimate = nil
                            reasoning = 0
                            effort = model.effort(body["effort"].string)
                            continue
                        }
                    }
                    throw error
                }
            }
        } catch {
            let failure: HelperRouteFailure
            if Task.isCancelled {
                failure = HelperRouteFailure(code: authorized() ? .cancelled : .peerRouteLost, detail: .null)
            } else {
                failure = HelperFailureClassification.unexpected(error, eventType: "peerInferenceRun")
            }
            if let current = slot, current.attempt == attempt {
                let cancelled = current.work.cancelled || current.error == .cancelled
                slot?.error = cancelled ? .cancelled : failure.code
                slot?.reason =
                    !cancelled && failure.detail["reason"].string == HelperHostedWebSearch.rejectionReason
                    ? HelperHostedWebSearch.rejectionReason : nil
            }
        }
    }
    static func wireUsage(_ value: HelperJSON) -> HelperJSON {
        switch value {
        case .number:
            return value.int.map(HelperJSON.int) ?? value
        case .array(let values):
            return .array(values.map(Self.wireUsage))
        case .object(let values):
            return .object(values.mapValues(Self.wireUsage))
        default: return value
        }
    }
    static func fullAuthority(_ items: [HelperJSON]) -> Bool {
        for item in items.reversed() where item["role"].string == "user" {
            guard let first = item["content"].array?.first, first["type"].string == "input_text",
                let text = first["text"].string,
                let context = try? HelperJSON.decode(Data(text.utf8)), context["header"].object != nil,
                context["request"].object != nil
            else { continue }
            return context["request"]["effectiveMode"].string == "fullAuthority"
                && context["request"]["executionDevice"].string == "phone"
        }
        return false
    }
    private static func phoneHistory(_ items: [HelperJSON]) -> HelperReplay {
        var answers = [HelperJSON]()
        let current = items.lastIndex { $0["role"].string == "user" } ?? items.startIndex
        for item in items[..<current] where item["role"].string == "assistant" {
            guard let text = item["content"].array?.first?["text"].string,
                let answer = try? HelperJSON.decodeProvider(Data(text.utf8)),
                answer["run_summary"]["runID"].string != nil
            else { continue }
            let causes = answer["causes"].array ?? []
            let ids = Set(causes.flatMap { $0["evidence"].array ?? [] }.compactMap(\.string))
            let facts = HelperJSON.object(["causes": answer["causes"], "run_summary": answer["run_summary"]])
            let safe = HelperSecretRedaction.preservingFactIDs(
                facts, in: HelperSecretRedaction.apply(answer), evidenceIDs: ids)
            guard safe == answer else { continue }
            answers.append(
                .object([
                    "role": .string("assistant"),
                    "content": .array([.object(["type": .string("output_text"), "text": .string(text)])]),
                ]))
        }
        return HelperReplay(displayedAnswers: answers)
    }
    private static func developerRepair(_ items: [HelperJSON], continuing: Bool) -> [HelperJSON] {
        guard continuing, let last = items.last, HelperHistory.modelRepairViolation(last, role: "user") != nil else {
            return items
        }
        var result = items
        result[result.count - 1] = last.setting("role", .string("developer"))
        return result
    }
    private static func restart(_ items: [HelperJSON], fullAuthority: Bool = false, replay: HelperReplay)
        -> [HelperJSON]
    {
        guard let user = items.lastIndex(where: { $0["role"].string == "user" }) else { return items }
        let repair =
            items.last.flatMap { HelperHistory.modelRepairViolation($0, role: "developer") == nil ? nil : $0 }.map {
                [$0]
            } ?? []
        return Array(items.prefix(user + 1))
            + (fullAuthority ? replay.carriedToolFacts(Array(items.dropFirst(user + 1))) : []) + repair
    }
}
