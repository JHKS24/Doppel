import AndroidRelayCore
import Foundation
import os

actor HelperRetryBudget {
    private var used = false
    func take() -> Bool {
        if used { return false }
        used = true
        return true
    }
}
final class HelperDelegatedRequestBudget: @unchecked Sendable {
    let runID: String, requestOrdinal: Int64, allowance: Int64
    private let lock = NSLock()
    private var used: Int64 = 0
    private let supportsContinuation: Bool
    init(_ value: HelperJSON, supportsContinuation: Bool = false) {
        self.supportsContinuation = supportsContinuation
        runID = value["runID"].string!
        requestOrdinal = value["requestOrdinal"].int!
        allowance = value["attemptAllowance"].int!
    }
    var attemptsUsed: Int64 { lock.withLock { used } }
    func check() throws -> Bool { try lock.withLock { try checkLocked() } }
    private func checkLocked() throws -> Bool {
        guard used < allowance else { throw HelperError.autoSlotsExhausted }
        return !supportsContinuation && used + 1 == allowance
    }
    func start() throws {
        try lock.withLock {
            _ = try checkLocked()
            try Task.checkCancellation()
            used += 1
        }
    }
}
struct HelperInferenceResult: Sendable {
    let terminal: HelperJSON, body: HelperJSON, effort: String?, outputCeiling: Int64?
    let refused: Bool
}

struct HelperInference: Sendable {
    let credentials: HelperCredentials
    let workers: HelperInferenceWorkers
    private let store: HelperStore, rules: HelperRules, http: any HelperHTTPTransport, clock: HelperClock
    private let keyModel: @Sendable (String) async throws -> HelperModel
    private let planModel: @Sendable (String) async throws -> HelperPlanModel
    init(
        store: HelperStore, rules: HelperRules, keys: any HelperKeyProviding, plan: any HelperPlanProviding,
        http: any HelperHTTPTransport, clock: HelperClock,
        keyModel: @escaping @Sendable (String) async throws -> HelperModel,
        planModel: @escaping @Sendable (String) async throws -> HelperPlanModel,
        workers: HelperInferenceWorkers = .init()
    ) {
        self.store = store
        self.rules = rules
        self.http = http
        self.clock = clock
        self.keyModel = keyModel
        self.planModel = planModel
        self.workers = workers
        credentials = HelperCredentials(keys: keys, plan: plan, clock: clock)
    }
    func model(_ route: HelperBilling, id: String) async throws -> HelperRouteModel {
        if let error = await credentials.failure(route) { throw error }
        if route == .chatgptPlan { return .chatgptPlan(try await planModel(id)) }
        let value = try await keyModel(id)
        guard value.available else { throw HelperError.modelUnavailable }
        return .apiKey(value)
    }
    func choose(
        _ q: HelperQuestion, shared: Bool, starting: Bool = false, only: HelperBilling? = nil,
        preferred: HelperBilling? = nil, previousInput: Int64? = nil, previousTextEstimate: Int64? = nil,
        previousRoute: HelperBilling? = nil, output: Int64 = 12000, largerThan: Int64? = nil, finalOnly: Bool = false,
        replay: HelperReplay = .init(), historyReasoning: Int64 = 0, fullAuthority: Bool = false,
        executionDevice: String = "mac", includePeerActions: Bool = false, profile: HelperRequestProfile? = nil,
        webSearchEnabled: Bool? = nil, isolation: isolated (any Actor)? = #isolation,
        selected: (HelperBilling?, HelperError?) -> Void = { _, _ in },
        items: (HelperRouteModel) throws -> (history: [HelperJSON], reasoning: Int64)
    ) async throws -> HelperRouteModel {
        try HelperInferenceWorkers.current?.check()
        try Task.checkCancellation()
        await credentials.refresh(startingQuestion: starting)
        let ownFirst = await store.firstAccount()
        let searchEnabled = await effectiveWebSearch(webSearchEnabled)
        let first = preferred ?? ownFirst
        let routes = only.map { [$0] } ?? [first, first == .apiKey ? .chatgptPlan : .apiKey]
        var errors = [String: HelperJSON]()
        var admissionFailure: HelperRouteFailure?
        var waiting = routes.map { (route: $0, exact: routes.count > 1, known: HelperRouteModel?.none) }
        var closest: HelperBilling?
        while !waiting.isEmpty {
            let (route, exact, known) = waiting.removeFirst()
            do {
                let model = if let known { known } else { try await model(route, id: q.model) }
                let effort = model.effort(q.effort)
                if exact, let effort, effort != q.effort {
                    errors[route.rawValue] = .string(HelperError.modelUnavailable.rawValue)
                    closest = closest ?? route
                    waiting.append((route: route, exact: false, known: model))
                    continue
                }
                let values = try items(model)
                let fitted = try HelperRequestBuilder(
                    rules: rules, actions: Set(rules.actions.compactMap { $0["id"].string }),
                    fullAuthority: fullAuthority, executionDevice: executionDevice,
                    includePeerActions: includePeerActions, profile: profile, webSearchEnabled: searchEnabled
                ).fitted(
                    model: model, effort: effort, history: values.history, reasoning: values.reasoning,
                    historyReasoning: previousRoute == route ? historyReasoning : 0,
                    previousInput: previousRoute == route ? previousInput : nil,
                    previousTextEstimate: previousRoute == route ? previousTextEstimate : nil, output: output,
                    finalOnly: finalOnly, replay: replay)
                let input = fitted.input
                if case .apiKey(let priced) = model {
                    _ = try await store.estimate(
                        .init(
                            question: q, model: priced, input: input, shared: shared, outputCeiling: output,
                            largerThan: largerThan, webSearchEnabled: HelperHostedWebSearch.enabled(in: fitted.body)))
                }
                let reason = admissionFailure?.code ?? (closest == nil ? nil : .modelUnavailable)
                if route == routes.first || reason == nil { selected(nil, nil) } else { selected(routes.first, reason) }
                return model
            } catch {
                try Task.checkCancellation()
                let failure = HelperFailureClassification.unexpected(error, eventType: "inferenceChoose")
                let code = failure.code
                errors[route.rawValue] = .string(code.rawValue)
                let routed = Self.choiceFailure(failure, routes: errors)
                if fullAuthority && code == .questionLimit, !waiting.contains(where: { !$0.exact }) { throw routed }
                if admissionFailure == nil, await credentials.configured(route) || only != nil {
                    admissionFailure = failure
                }
                if !HelperCredentials.canFallBack(code, from: route), !waiting.contains(where: { !$0.exact }) {
                    throw routed
                }
            }
        }
        if await credentials.nothingConfigured() {
            throw HelperRouteFailure(code: .credentialRequired, detail: .object(["routes": .object(errors)]))
        }
        throw Self.choiceFailure(
            admissionFailure ?? HelperRouteFailure(code: .credentialRequired, detail: .null), routes: errors)
    }
    func snapshot(_ q: HelperQuestion?, shared: Bool) async -> HelperJSON {
        await credentials.refresh()
        let first = await store.firstAccount()
        var value = await credentials.snapshot(order: first == .apiKey ? "apiKey" : "plan")
        guard let q else { return value.setting("next", .null).setting("blocked", .null) }
        do {
            let selected = try await choose(q, shared: shared, items: { _ in ([], 0) })
            value = value.setting("next", .string(selected.billing.rawValue)).setting("blocked", .null)
        } catch {
            let failure = HelperFailureClassification.unexpected(error, eventType: "inferenceSnapshot")
            value = value.setting("next", .null).setting("blocked", .string(failure.code.rawValue))
        }
        return value
    }
    private static func choiceFailure(_ failure: HelperRouteFailure, routes: [String: HelperJSON]) -> HelperRouteFailure
    {
        var detail = failure.detail.object ?? [:]
        if failure.detail != .null, failure.detail.object == nil { detail["detail"] = failure.detail }
        detail["routes"] = .object(routes)
        return HelperRouteFailure(code: failure.code, detail: .object(detail))
    }
    func usableStatus() async -> HelperJSON {
        await credentials.refresh()
        return .object([
            "accepts": .bool(true), "apiKey": .bool(await credentials.failure(.apiKey) == nil),
            "plan": .bool(await credentials.failure(.chatgptPlan) == nil),
        ])
    }
    func perform(
        _ q: HelperQuestion, model: HelperRouteModel, history: [HelperJSON], effort initial: String?, shared: Bool,
        retries: HelperRetryBudget,
        reasoning: Int64 = 0, previousInput: Int64? = nil, previousTextEstimate: Int64? = nil, output: Int64 = 12000,
        largerThan: Int64? = nil, finalOnly: Bool = false, askedBy: String? = nil, runID: String? = nil,
        replay: HelperReplay = .init(), historyReasoning: Int64 = 0, fullAuthority: Bool = false,
        executionDevice: String = "mac", includePeerActions: Bool = false,
        requestBudget: HelperDelegatedRequestBudget? = nil, profile: HelperRequestProfile? = nil,
        webSearchEnabled: Bool? = nil,
        allowance: @Sendable (String, HelperRunOperation.Kind) async throws -> Void = { _, _ in
            throw HelperError.autoSlotsExhausted
        },
        isolation: isolated (any Actor)? = #isolation,
        onRequest: (HelperJSON, String?) async throws -> Void = { _, _ in }, emit: (HelperEvent) async -> Void
    ) async throws -> HelperInferenceResult {
        var effort = initial
        var renewed = false
        var forceFinalOnly = finalOnly
        while true {
            try HelperInferenceWorkers.current?.check()
            try Task.checkCancellation()
            if let requestBudget { forceFinalOnly = try requestBudget.check() || forceFinalOnly }
            if let runID {
                var run = try await store.checkRun(runID)
                if run.effectiveMode == .fullAuthority {
                    if run.count(.request) >= run.requestAllowance {
                        try await allowance(runID, .request)
                        run = try await store.checkRun(runID)
                    }
                    guard run.count(.request) < run.requestAllowance else { throw HelperError.autoSlotsExhausted }
                }
            }
            let builder = HelperRequestBuilder(
                rules: rules, actions: Set(rules.actions.compactMap { $0["id"].string }), fullAuthority: fullAuthority,
                executionDevice: executionDevice, includePeerActions: includePeerActions, profile: profile,
                webSearchEnabled: await effectiveWebSearch(webSearchEnabled))
            let fitted = try builder.fitted(
                model: model, effort: effort, history: history, reasoning: reasoning,
                historyReasoning: historyReasoning, previousInput: previousInput,
                previousTextEstimate: previousTextEstimate, output: output, finalOnly: forceFinalOnly, replay: replay)
            let body = fitted.body
            let input = fitted.input
            let authorization = try await credentials.authorization(model.billing)
            let operationID = UUID().uuidString.lowercased()
            if let runID { _ = try await store.prepareRunOperation(runID, operationID: operationID, kind: .request) }
            let reservation: HelperReservation
            let actual: HelperJSON
            let backgroundEnabled: Bool
            var reserved: HelperReservation?
            do {
                switch model {
                case .apiKey(let priced):
                    var current = priced
                    current.price = try await keyModel(q.model).price
                    let sentQuestion = HelperQuestion(
                        id: q.id, conversationID: q.conversationID, purpose: q.purpose, text: q.text, model: q.model,
                        effort: effort ?? "", invocation: q.invocation, capNanoUSD: q.capNanoUSD,
                        excludedContext: q.excludedContext, attachmentIDs: q.attachmentIDs)
                    guard
                        let admitted = try await store.reserveForInference(
                            .init(
                                question: sentQuestion, model: current, input: input, shared: shared,
                                outputCeiling: output, largerThan: largerThan, askedBy: askedBy,
                                webSearchEnabled: HelperHostedWebSearch.enabled(in: body)), allowTools: !forceFinalOnly)
                    else {
                        if let runID {
                            try await store.cancelRunOperation(
                                runID, operationID: operationID, reason: "finalOnlyRefit")
                        }
                        forceFinalOnly = true
                        continue
                    }
                    reservation = admitted
                    backgroundEnabled = http.supportsBackgroundResponses
                    let pricedBody = body.setting("max_output_tokens", .int(reservation.output))
                    actual = backgroundEnabled ? pricedBody.setting("background", .bool(true)) : pricedBody
                case .chatgptPlan:
                    backgroundEnabled = false
                    reservation = try await store.reservePlan(q, input: input, effort: effort, askedBy: askedBy)
                    actual = body
                }
                reserved = reservation
                try await onRequest(actual, effort)
                await emit(.init(.cost, await store.questionCost(q.id)))
            } catch {
                if let runID {
                    try await store.cancelRunOperation(runID, operationID: operationID, reason: "admissionFailed")
                }
                if let reserved {
                    try await settle(
                        reserved, model: model, response: nil, outcome: "rejectedBeforeGeneration", rejected: true)
                }
                throw error
            }
            var stream: HelperHTTPStream?
            var backgroundResponseID: String?
            var responseFinished = false
            var transportAttempted = false
            let notSent = OSAllocatedUnfairLock(initialState: false)
            var observedSearchCalls: Int64 = 0
            var observedWebSearch = false
            var rejectedWebSearch = false
            do {
                try HelperInferenceWorkers.current?.check()
                try Task.checkCancellation()
                let providerBody = HelperAttachmentReference.providerCopy(actual)
                let request = HelperHTTPRequest(
                    url: URL(string: "https://api.openai.com/v1/responses")!, method: "POST",
                    body: try providerBody.data(), authorization: authorization,
                    notSent: { notSent.withLock { $0 = true } })
                let opened: HelperHTTPStream
                if let runID {
                    let transport = http
                    let work = try await store.commitRunOperation(runID, operationID: operationID) {
                        Task { try await transport.open(request) }
                    }
                    opened = try await withTaskCancellationHandler(
                        operation: { try await work.value }, onCancel: { work.cancel() })
                } else {
                    if let requestBudget { try requestBudget.start() }
                    transportAttempted = true
                    opened = try await http.open(request)
                }
                stream = opened
                HelperInferenceWorkers.current?.attach { opened.cancel() }
                if (300...499).contains(opened.status) {
                    try await settle(
                        reservation, model: model, response: nil, outcome: "rejectedBeforeGeneration", rejected: true)
                }
                try HelperInferenceWorkers.current?.check()
                try Task.checkCancellation()
                var terminal: HelperJSON?
                var refused = false
                var errorBody: HelperJSON = .null
                var status = opened.status
                if status != 200 {
                    var bytes = Data()
                    for try await chunk in opened.bytes {
                        bytes.append(chunk)
                        if bytes.count > 65536 { throw HelperError.responseTooLarge }
                    }
                    responseFinished = true
                    if !bytes.isEmpty {
                        do { errorBody = try HelperJSON.decodeProvider(bytes) } catch let known as HelperError {
                            throw known
                        } catch let known as HelperRouteFailure { throw known } catch {
                            throw HelperFailureClassification.unreadableProvider(error, eventType: "httpError")
                        }
                    }
                } else {
                    var response = HelperResponseAccumulator()
                    var lastSequence: Int64?
                    var resumeAttempts = 0
                    var lastConnectionError: Error?
                    while response.terminal == nil {
                        if let current = stream {
                            var decoder = HelperSSEDecoder()
                            do {
                                try await withTaskCancellationHandler {
                                    for try await chunk in current.bytes {
                                        try Task.checkCancellation()
                                        let events: [(String, String)]
                                        do { events = try decoder.feed(chunk) } catch let known as HelperError
                                            where known != .protocolMismatch
                                        { throw known } catch let known as HelperRouteFailure { throw known } catch {
                                            throw HelperFailureClassification.unreadableProvider(
                                                error, eventType: "sse")
                                        }
                                        for (event, data) in events where data != "[DONE]" {
                                            let value: HelperJSON
                                            do { value = try HelperJSON.decodeProvider(Data(data.utf8)) } catch let
                                                known as HelperError
                                            { throw known } catch let known as HelperRouteFailure { throw known } catch
                                            {
                                                throw HelperFailureClassification.unreadableProvider(
                                                    error, eventType: event)
                                            }
                                            if value["type"].string == "response.failed"
                                                || value["type"].string == "error"
                                            {
                                                let providerError =
                                                    value["type"].string == "error"
                                                    ? HelperJSON.object([
                                                        "error": value["error"].object == nil ? value : value["error"]
                                                    ]) : value["response"]
                                                rejectedWebSearch = HelperHostedWebSearch.rejected(
                                                    status: Self.status(providerError["error"]["code"].string),
                                                    error: providerError, request: actual)
                                            }
                                            if value["type"].string == "response.created" {
                                                backgroundResponseID =
                                                    value["response"]["id"].string ?? backgroundResponseID
                                            }
                                            if value["type"].string != "keepalive",
                                                let sequence = value["sequence_number"].int
                                            {
                                                lastSequence = max(lastSequence ?? sequence, sequence)
                                            }
                                            do {
                                                try response.consume(value)
                                                observedSearchCalls = response.webSearchCalls
                                                observedWebSearch = response.webSearchObserved
                                            } catch {
                                                if error as? HelperError == .responseTooLarge,
                                                    let terminal = response.terminal
                                                {
                                                    try await settle(
                                                        reservation, model: model, response: terminal,
                                                        outcome: response.refused
                                                            ? "refused" : terminal["status"].string ?? "failed")
                                                    await emit(.init(.cost, await store.questionCost(q.id)))
                                                }
                                                throw error
                                            }
                                        }
                                        await emit(.init(.text, .string(response.text)))
                                        if response.terminal != nil { break }
                                    }
                                } onCancel: {
                                    current.cancel()
                                }
                            } catch {
                                lastConnectionError = error
                                if response.terminal != nil { throw error }
                            }
                            current.cancel()
                            stream = nil
                        }
                        if response.terminal != nil { break }
                        guard backgroundEnabled, let responseID = backgroundResponseID, let sequence = lastSequence,
                            resumeAttempts < 3
                        else {
                            throw lastConnectionError ?? HelperError.serverUnavailable
                        }
                        try Task.checkCancellation()
                        resumeAttempts += 1
                        await emit(
                            .init(
                                .retrying,
                                .object([
                                    "code": .string(HelperError.serverUnavailable.rawValue),
                                    "reason": .string("backgroundResume"), "attempt": .int(Int64(resumeAttempts)),
                                    "retryAtUtcMs": .null,
                                ])))
                        try await clock.sleep(1000)
                        var components = URLComponents()
                        components.scheme = "https"
                        components.host = "api.openai.com"
                        components.path = "/v1/responses/\(responseID)"
                        components.queryItems = [
                            .init(name: "stream", value: "true"),
                            .init(name: "starting_after", value: String(sequence)),
                        ]
                        do {
                            guard let resumeURL = components.url else { throw HelperError.invalid }
                            let resumed = try await http.open(
                                .init(url: resumeURL, method: "GET", authorization: authorization))
                            guard resumed.status == 200 else {
                                resumed.cancel()
                                throw HelperError.serverUnavailable
                            }
                            stream = resumed
                            HelperInferenceWorkers.current?.attach { resumed.cancel() }
                            lastConnectionError = nil
                        } catch { lastConnectionError = error }
                    }
                    guard let value = response.terminal else { throw HelperError.serverUnavailable }
                    responseFinished = true
                    terminal = value
                    refused = response.refused
                    if value["status"].string == "failed" {
                        try await settle(reservation, model: model, response: value, outcome: "failed")
                        errorBody = value
                        status = Self.status(value["error"]["code"].string)
                    } else {
                        try await settle(
                            reservation, model: model, response: value,
                            outcome: refused ? "refused" : value["status"].string ?? "incomplete")
                    }
                }
                stream?.cancel()
                opened.cancel()
                await emit(.init(.cost, await store.questionCost(q.id)))
                if let runID {
                    var receipt = HelperJSON.object([
                        "operationID": .string(operationID), "state": .string("finished"),
                        "route": .string(model.billing.rawValue), "status": .int(Int64(status)),
                        "attemptID": .string(reservation.id),
                    ])
                    if observedWebSearch { receipt = receipt.setting("webSearchCalls", .int(observedSearchCalls)) }
                    try await store.finishRunOperation(runID, operationID: operationID, receipt: receipt)
                }
                if status != 200 {
                    let (code, eligible) =
                        model.billing == .chatgptPlan
                        ? HelperRequestBuilder.planFailure(status: status, error: errorBody)
                        : HelperRequestBuilder.failure(status: status, error: errorBody)
                    if model.billing == .chatgptPlan, status == 401, !renewed {
                        renewed = true
                        if await credentials.unauthorizedPlan() {
                            await emit(
                                .init(
                                    .retrying,
                                    .object([
                                        "code": .string(code.rawValue),
                                        "effort": effort.map(HelperJSON.string) ?? .null, "retryAtUtcMs": .null,
                                    ])))
                            continue
                        }
                    }
                    try await credentials.failed(code, route: model.billing, authorization: authorization)
                    let retryAt =
                        code == .planUsageLimit
                        ? nil : HelperRequestBuilder.retryAt(opened.headers["retry-after"], now: clock.utc())
                    var detail = HelperJSON.object([
                        "code": .string(code.rawValue), "retryAtUtcMs": retryAt.map { .string(String($0)) } ?? .null,
                        "effort": effort.map(HelperJSON.string) ?? .null,
                    ])
                    if [.requestInvalid, .forbidden].contains(code),
                        rejectedWebSearch
                            || HelperHostedWebSearch.rejected(status: status, error: errorBody, request: actual)
                    {
                        detail = detail.setting("reason", .string(HelperHostedWebSearch.rejectionReason))
                    } else if code == .requestInvalid, let param = errorBody["error"]["param"].string {
                        detail = detail.setting("param", .string(param))
                    }
                    if eligible, await retries.take() {
                        if code == .unsupportedEffort {
                            effort = model.defaultEffort != effort ? model.defaultEffort : nil
                        }
                        detail = detail.setting("effort", effort.map(HelperJSON.string) ?? .null)
                        let delay =
                            code == .unsupportedEffort
                            ? 0
                            : HelperRequestBuilder.retryDelay(
                                opened.headers["retry-after"], now: clock.utc(), jitter: Int64.random(in: 0...250))
                        await emit(.init(.retrying, detail))
                        if delay > 0 { try await clock.sleep(delay) }
                        continue
                    }
                    throw HelperRouteFailure(code: code, detail: detail)
                }
                try HelperInferenceWorkers.current?.check()
                try Task.checkCancellation()
                guard let terminal else { throw HelperError.protocolMismatch }
                return HelperInferenceResult(
                    terminal: terminal, body: actual, effort: effort,
                    outputCeiling: model.billing == .apiKey ? reservation.output : nil, refused: refused)
            } catch {
                stream?.cancel()
                if backgroundEnabled, let backgroundResponseID {
                    cancelBackgroundResponse(backgroundResponseID, authorization: authorization)
                }
                let failure: HelperRouteFailure
                if Task.isCancelled {
                    failure = HelperRouteFailure(code: .cancelled, detail: .null)
                } else if let url = error as? URLError {
                    failure = HelperRouteFailure(
                        code: HelperURLTransport.failure(url, beforeResponse: stream == nil), detail: .null)
                } else {
                    failure = HelperFailureClassification.unexpected(error, eventType: "inferenceRequest")
                }
                let failedToStart = notSent.withLock { $0 }
                if failedToStart { responseFinished = true }
                var rejectedBeforeGeneration = runID == nil && !transportAttempted
                if let runID {
                    if let operation = await store.run(runID)?.operations.first(where: { $0.operationID == operationID }
                    ), operation.state == .ready {
                        try await store.cancelRunOperation(runID, operationID: operationID, reason: "cancelled")
                    } else {
                        var receipt = HelperJSON.object([
                            "operationID": .string(operationID),
                            "state": .string(responseFinished ? "finished" : "unknown"),
                            "route": .string(model.billing.rawValue),
                            "attemptID": .string(reservation.id), "reason": .string(failure.code.rawValue),
                        ])
                        if observedWebSearch { receipt = receipt.setting("webSearchCalls", .int(observedSearchCalls)) }
                        if failure.detail != .null { receipt = receipt.setting("detail", failure.detail) }
                        try await store.finishRunOperation(
                            runID, operationID: operationID, receipt: receipt, unknown: !responseFinished)
                    }
                    rejectedBeforeGeneration =
                        await store.run(runID)?.operations.first(where: { $0.operationID == operationID })?.state
                        == .cancelledBeforeStart
                }
                if (rejectedBeforeGeneration || failedToStart) && !observedWebSearch {
                    try await settle(
                        reservation, model: model, response: nil, outcome: "rejectedBeforeGeneration", rejected: true)
                    await emit(.init(.cost, await store.questionCost(q.id)))
                }
                try Task.checkCancellation()
                let code = failure.code
                let ownsBackgroundResponse = backgroundEnabled && backgroundResponseID != nil
                if !ownsBackgroundResponse,
                    (code == .providerDataUnreadable || (code == .serverUnavailable && !(error is HelperRouteFailure))),
                    await retries.take()
                {
                    var detail = HelperJSON.object([
                        "code": .string(code.rawValue), "retryAtUtcMs": .null,
                        "effort": effort.map(HelperJSON.string) ?? .null,
                    ])
                    for (key, value) in failure.detail.object ?? [:] { detail = detail.setting(key, value) }
                    await emit(.init(.retrying, detail))
                    try await clock.sleep(1000)
                    continue
                }
                if failure.detail != .null { throw failure }
                throw code
            }
        }
    }
    private func cancelBackgroundResponse(_ responseID: String, authorization: String) {
        guard http.supportsBackgroundResponses else { return }
        let transport = http
        Task.detached(priority: .utility) {
            guard let url = URL(string: "https://api.openai.com/v1/responses/\(responseID)/cancel") else { return }
            do {
                let response = try await transport.open(
                    .init(url: url, method: "POST", authorization: authorization, idleTimeout: 30))
                response.cancel()
            } catch {}
        }
    }
    private func effectiveWebSearch(_ override: Bool?) async -> Bool {
        if let override { return override }
        return await store.setting("webSearchEnabled").bool ?? true
    }
    private func settle(
        _ reservation: HelperReservation, model: HelperRouteModel, response: HelperJSON?, outcome: String,
        rejected: Bool = false
    ) async throws {
        if let response { try validateProviderTerminal(response, model: model) }
        if case .apiKey(let m) = model {
            let missingFailedUsage =
                if let response, response["status"].string == "failed" {
                    (try? HelperMoney.usage(response["usage"], explicitCache: m.explicitCache)) == nil
                } else { false }
            if missingFailedUsage, let response,
                HelperHostedWebSearch.calls(in: response) > 0 || response["web_search_observed"].bool == true
            {
                return
            }
            try await store.settle(
                reservation.id, response: response, outcome: missingFailedUsage ? "rejectedBeforeGeneration" : outcome,
                model: m, rejected: rejected || missingFailedUsage)
        } else {
            try await store.settlePlan(reservation.id, response: response, outcome: outcome)
        }
    }
    private func validateProviderTerminal(_ response: HelperJSON, model: HelperRouteModel) throws {
        let explicitCache = if case .apiKey(let value) = model { value.explicitCache } else { false }
        do { try Self.validateProviderTerminal(response, explicitCache: explicitCache) } catch {
            throw HelperFailureClassification.unreadableProvider(error, eventType: "terminalUsage")
        }
    }
    private struct UsageCodingKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
        init(_ value: String) { stringValue = value }
    }
    private static func validateProviderTerminal(_ response: HelperJSON, explicitCache: Bool) throws {
        guard let status = response["status"].string, ["completed", "incomplete", "failed"].contains(status) else {
            throw DecodingError.typeMismatch(
                String.self,
                .init(codingPath: [UsageCodingKey("status")], debugDescription: "Provider terminal status is invalid"))
        }
        if response["tool_usage"]["web_search"].object?["num_requests"] != nil {
            guard let count = response["tool_usage"]["web_search"]["num_requests"].int, count >= 0 else {
                throw DecodingError.typeMismatch(
                    Int64.self,
                    .init(
                        codingPath: ["tool_usage", "web_search", "num_requests"].map(UsageCodingKey.init),
                        debugDescription: "Billable searches must be a nonnegative integer"))
            }
        }
        if status == "failed" { return }
        let required =
            [
                ["usage", "input_tokens"], ["usage", "output_tokens"],
                ["usage", "input_tokens_details", "cached_tokens"],
                ["usage", "output_tokens_details", "reasoning_tokens"],
            ]
            + (explicitCache ? [["usage", "input_tokens_details", "cache_write_tokens"]] : [])
        let optional = [
            ["usage", "input_tokens_details", "cache_write_tokens"],
            ["usage", "input_tokens_details", "cache_write_tokens_details", "ttl_30m_tokens"],
            ["usage", "input_tokens_details", "cache_write_tokens_details", "ttl_12h_tokens"],
        ]
        func value(_ path: [String]) -> HelperJSON { path.reduce(response) { $0[$1] } }
        func reject(_ path: [String]) throws -> Never {
            throw DecodingError.typeMismatch(
                Int64.self,
                .init(codingPath: path.map(UsageCodingKey.init), debugDescription: "Provider usage must be an integer"))
        }
        for path in required where value(path).int == nil { try reject(path) }
        for path in optional {
            let item = value(path)
            if item != .null, item.int == nil { try reject(path) }
        }
    }
    static func status(_ code: String?) -> Int {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return 429
        case "subscription_sharing_invalid_user": return 401
        case "subscription_sharing_unsupported_capability": return 400
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable", "server_error":
            return 503
        case "rate_limit_exceeded": return 429
        default: return 403
        }
    }
}
