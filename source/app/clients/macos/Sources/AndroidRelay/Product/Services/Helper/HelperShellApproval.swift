import AndroidRelayCore
import Foundation

enum HelperJudgeDecision: String, Codable, Sendable { case allow, ask, refuse }
enum HelperJudgeRisk: String, Codable, Sendable { case low, medium, high, critical }

struct HelperJudgeExplanation: Codable, Equatable, Sendable {
    let what: String
    let reads: String
    let changes: String
    let undo: String
    let connects: String
    let risk: HelperJudgeRisk
    let why: String

    var json: HelperJSON {
        .object([
            "what": .string(what), "reads": .string(reads), "changes": .string(changes),
            "undo": .string(undo), "connects": .string(connects), "risk": .string(risk.rawValue), "why": .string(why),
        ])
    }
    func persisted(command: String) -> Self {
        let pieces =
            ([command]
            + command.components(separatedBy: CharacterSet.whitespacesAndNewlines).filter {
                $0.contains(where: { "/=@".contains($0) })
            })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`")) }.filter { $0.utf8.count >= 3 }
            .sorted { $0.utf8.count > $1.utf8.count }
        func scrub(_ value: String) -> String {
            var result = value
            for piece in pieces {
                result = result.replacingOccurrences(of: piece, with: "[명령 인자]", options: .caseInsensitive)
            }
            return String(result.prefix(600))
        }
        return .init(
            what: scrub(what), reads: scrub(reads), changes: scrub(changes), undo: scrub(undo),
            connects: scrub(connects), risk: risk, why: scrub(why))
    }
}

struct HelperJudgeRequest: Sendable {
    let device: String
    let command: String
    let commandDigest: String
    let classification: HelperShellClass
    let ownerQuestion: String
    let helperReason: String
    let helperExpectation: String
    let earlierOutput: String?
    let question: HelperQuestion
}

struct HelperJudgeResult: Sendable {
    let commandDigest: String
    let decision: HelperJudgeDecision
    let explanation: HelperJudgeExplanation
    let model: String
    let effort: String?
}

struct HelperApprovalRecord: Sendable {
    let actor: String
    let judgeModel: String?
    let judgeEffort: String?
    let decision: HelperJudgeDecision?
    let explanation: HelperJudgeExplanation?

    init(
        actor: String, judgeModel: String? = nil, judgeEffort: String? = nil,
        decision: HelperJudgeDecision? = nil, explanation: HelperJudgeExplanation? = nil
    ) {
        self.actor = actor
        self.judgeModel = judgeModel
        self.judgeEffort = judgeEffort
        self.decision = decision
        self.explanation = explanation
    }
}

struct HelperPendingShellApproval: Sendable, Equatable {
    let id: String
    let command: String
    let executionCommand: String?
    let classification: HelperShellClass
    let maskedReason: String
    let maskedExpected: String
    let connectionTarget: String?
    let timeoutMs: Int64
    let grantEligible: Bool
    let explanation: HelperJudgeExplanation?
    let judgeDecision: HelperJudgeDecision?
    let judgeModel: String?
    let judgeEffort: String?
}

struct HelperShellApprovalPrompt: Sendable {
    let card: HelperPendingShellApproval
    let request: HelperAuthorizationRequest
    let redactedLabel: String
    let display: HelperGrantDisplay
    let judgeRequest: HelperJudgeRequest?
    let ownerRequired: Bool

    static func mac(
        request: HelperAuthorizationRequest, originalCommand: String, executionCommand: String,
        classification: HelperShellClass, redactedLabel: String, display: HelperGrantDisplay,
        maskedReason: String, maskedExpected: String, connectionTarget: String? = nil,
        judgeRequest: HelperJudgeRequest? = nil, ownerRequired: Bool = false
    ) -> Self {
        let visible = visibleCommand(originalCommand)
        let execution = visibleCommand(executionCommand)
        return .init(
            card: .init(
                id: request.operationID, command: visible,
                executionCommand: execution == visible ? nil : execution, classification: classification,
                maskedReason: maskedReason, maskedExpected: maskedExpected, connectionTarget: connectionTarget,
                timeoutMs: request.context.timeoutCeilingMs,
                grantEligible: !ownerRequired && (classification == .read || classification == .connectivity),
                explanation: nil, judgeDecision: nil, judgeModel: nil, judgeEffort: nil),
            request: request, redactedLabel: redactedLabel, display: display,
            judgeRequest: judgeRequest, ownerRequired: ownerRequired)
    }

    private static func visibleCommand(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if scalar.value == 9 {
                result += "\\t"
            } else if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.illegalCharacters.contains(scalar)
            {
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

private final class HelperJudgeOneShot: @unchecked Sendable {
    enum Outcome: Sendable { case result(HelperJudgeResult), failed, timedOut, cancelled }
    private let lock = NSLock()
    private var outcome: Outcome?
    private var continuation: CheckedContinuation<Outcome, Never>?

    func resolve(_ candidate: Outcome) {
        let pending: CheckedContinuation<Outcome, Never>? = lock.withLock {
            guard outcome == nil else { return nil }
            outcome = candidate
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: candidate)
    }

    func value() async -> Outcome {
        await withCheckedContinuation { next in
            let immediate: Outcome? = lock.withLock {
                if let outcome { return outcome }
                precondition(continuation == nil)
                continuation = next
                return nil
            }
            if let immediate { next.resume(returning: immediate) }
        }
    }
}

actor HelperShellApprovals {
    private enum Decision: Sendable { case run(remember: Bool), decline, cancel }
    private struct Waiting {
        let card: HelperPendingShellApproval
        let continuation: CheckedContinuation<Decision, Never>
    }
    private let store: HelperStore
    private let judge: @Sendable (HelperJudgeRequest, String, String?) async throws -> HelperJudgeResult
    private let judgeTimeout: Duration
    private var waiting: Waiting?
    private var reviewingJudge = false
    private var records = [String: HelperApprovalRecord]()
    private var changed: @Sendable () async -> Void = {}

    init(
        store: HelperStore,
        judgeTimeout: Duration = .seconds(120),
        judge: @escaping @Sendable (HelperJudgeRequest, String, String?) async throws -> HelperJudgeResult = {
            _, _, _ in throw HelperError.unavailable
        }
    ) {
        self.store = store
        self.judgeTimeout = judgeTimeout
        self.judge = judge
    }

    func pending() -> HelperPendingShellApproval? { waiting?.card }
    func judgeReviewInProgress() -> Bool { reviewingJudge }
    func setChanged(_ value: @escaping @Sendable () async -> Void) { changed = value }
    func takeApprovalRecord(_ id: String) -> HelperApprovalRecord? { records.removeValue(forKey: id) }

    func authorize(_ prompt: HelperShellApprovalPrompt) async throws -> AuthorizationUse {
        let start = await store.localAuthority()
        if !prompt.ownerRequired, let grant = try await store.matchingStandingGrant(context: prompt.request.context) {
            let use = try await store.authorize(
                prompt.request, grantID: grant.grantID,
                redactedLabel: prompt.redactedLabel, expectedEpochs: start.epochs)
            records[use.authorizationID] = .init(actor: "standingGrant")
            return use
        }
        try await store.waitForApproval(prompt.request.runID)
        do {
            let analysis: HelperJudgeResult?
            if !prompt.ownerRequired, let model = start.judgeModel, let request = prompt.judgeRequest,
                !HelperShellContentPolicy.requiresOwnerReviewForJudge(
                    command: request.command, reason: request.helperReason,
                    expectation: request.helperExpectation, earlierOutput: request.earlierOutput)
            {
                analysis = try await review(request, model: model, effort: start.judgeEffort)
            } else {
                analysis = nil
            }
            let matching = analysis.flatMap { result in
                prompt.judgeRequest?.commandDigest == result.commandDigest ? result : nil
            }
            if start.approvalMode == .judge, let matching {
                switch matching.decision {
                case .allow:
                    let use = try await store.authorize(
                        prompt.request, redactedLabel: prompt.redactedLabel, expectedEpochs: start.epochs)
                    records[use.authorizationID] = .init(
                        actor: "judge", judgeModel: matching.model, judgeEffort: matching.effort,
                        decision: matching.decision, explanation: matching.explanation)
                    return use
                case .refuse:
                    records[prompt.request.operationID] = .init(
                        actor: "judge", judgeModel: matching.model, judgeEffort: matching.effort,
                        decision: matching.decision, explanation: matching.explanation)
                    throw HelperRouteFailure(
                        code: .refused,
                        detail: .object([
                            "reason": .string(matching.explanation.why), "approvedBy": .string("judge"),
                        ]))
                case .ask: break
                }
            }
            let card = HelperPendingShellApproval(
                id: prompt.card.id, command: prompt.card.command,
                executionCommand: prompt.card.executionCommand, classification: prompt.card.classification,
                maskedReason: prompt.card.maskedReason, maskedExpected: prompt.card.maskedExpected,
                connectionTarget: prompt.card.connectionTarget, timeoutMs: prompt.card.timeoutMs,
                grantEligible: prompt.card.grantEligible, explanation: matching?.explanation,
                judgeDecision: matching?.decision, judgeModel: matching?.model, judgeEffort: matching?.effort)
            switch await decision(for: card) {
            case .run(let remember):
                let grant: StandingGrant?
                if remember {
                    guard card.grantEligible else { throw HelperError.forbidden }
                    grant = try await store.createStandingGrant(
                        context: prompt.request.context,
                        redactedLabel: prompt.redactedLabel, display: prompt.display, expectedEpochs: start.epochs)
                    await changed()
                } else {
                    grant = nil
                }
                let use = try await store.authorize(
                    prompt.request, grantID: grant?.grantID,
                    redactedLabel: prompt.redactedLabel, expectedEpochs: start.epochs)
                records[use.authorizationID] = .init(
                    actor: "owner", judgeModel: matching?.model, judgeEffort: matching?.effort,
                    decision: matching?.decision, explanation: matching?.explanation)
                return use
            case .decline:
                records[prompt.request.operationID] = .init(
                    actor: "owner", judgeModel: matching?.model, judgeEffort: matching?.effort,
                    decision: matching?.decision, explanation: matching?.explanation)
                throw HelperError.refused
            case .cancel: throw HelperError.cancelled
            }
        } catch {
            try? await store.resumeAfterApproval(prompt.request.runID)
            throw error
        }
    }

    private func review(_ request: HelperJudgeRequest, model: String, effort: String?) async throws
        -> HelperJudgeResult?
    {
        reviewingJudge = true
        await changed()
        let judge = self.judge
        let timeout = judgeTimeout
        let oneShot = HelperJudgeOneShot()
        let judgeTask = Task {
            do { oneShot.resolve(.result(try await judge(request, model, effort))) } catch { oneShot.resolve(.failed) }
        }
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
                oneShot.resolve(.timedOut)
            } catch {}
        }
        let outcome = await withTaskCancellationHandler {
            await oneShot.value()
        } onCancel: {
            oneShot.resolve(.cancelled)
        }
        judgeTask.cancel()
        timeoutTask.cancel()
        reviewingJudge = false
        await changed()
        try Task.checkCancellation()
        switch outcome {
        case .result(let result): return result
        case .failed, .timedOut: return nil
        case .cancelled: throw CancellationError()
        }
    }

    func approve(id: String, remember: Bool) -> Bool {
        guard let current = waiting, current.card.id == id, (!remember || current.card.grantEligible) else {
            return false
        }
        waiting = nil
        current.continuation.resume(returning: .run(remember: remember))
        Task { await changed() }
        return true
    }
    func decline(id: String) -> Bool {
        guard let current = waiting, current.card.id == id else { return false }
        waiting = nil
        current.continuation.resume(returning: .decline)
        Task { await changed() }
        return true
    }
    func cancel() {
        guard let current = waiting else { return }
        waiting = nil
        current.continuation.resume(returning: .cancel)
        Task { await changed() }
    }
    private func cancel(id: String) {
        guard let current = waiting, current.card.id == id else { return }
        waiting = nil
        current.continuation.resume(returning: .cancel)
        Task { await changed() }
    }
    private func decision(for card: HelperPendingShellApproval) async -> Decision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard waiting == nil else {
                    continuation.resume(returning: .cancel)
                    return
                }
                waiting = .init(card: card, continuation: continuation)
                Task { await changed() }
            }
        } onCancel: {
            Task { await self.cancel(id: card.id) }
        }
    }
}

struct HelperPendingRunAllowance: Sendable, Equatable {
    let id: String
    let runID: String
    let questionID: String
    let kind: HelperRunOperation.Kind
    let used: Int64
    let reserved: Int64
    let allowance: Int64
    let nextAllowance: Int64
    let spentNanoUSD: String
    let reservedNanoUSD: String
}

actor HelperRunAllowances {
    private struct Waiting {
        let card: HelperPendingRunAllowance
        let continuation: CheckedContinuation<Bool, Never>
    }
    private let store: HelperStore
    private var waiting: Waiting?
    private var changed: @Sendable () async -> Void = {}

    init(store: HelperStore) { self.store = store }
    func pending() -> HelperPendingRunAllowance? { waiting?.card }
    func setChanged(_ value: @escaping @Sendable () async -> Void) { changed = value }

    func ensure(_ runID: String, kind: HelperRunOperation.Kind) async throws {
        var status = try await store.allowanceStatus(runID, kind: kind)
        guard status.needsMore else { return }
        status = try await store.waitForAllowance(runID, kind: kind)
        let cost = await store.questionCost(status.questionID)
        let next = status.allowance.addingReportingOverflow(status.increment)
        guard !next.overflow else { throw HelperError.invalid }
        let card = HelperPendingRunAllowance(
            id: "\(runID):\(kind.rawValue):\(status.allowance)", runID: runID,
            questionID: status.questionID, kind: kind, used: status.used, reserved: status.reserved,
            allowance: status.allowance, nextAllowance: next.partialValue,
            spentNanoUSD: cost["spentNanoUSD"].string ?? "0", reservedNanoUSD: cost["reservedNanoUSD"].string ?? "0")
        guard await decision(for: card) else { throw HelperError.cancelled }
        _ = try await store.extendRunAllowance(runID, kind: kind)
    }
    func goOn(id: String) -> Bool { respond(id: id, value: true) }
    func cancel() {
        guard let current = waiting else { return }
        waiting = nil
        current.continuation.resume(returning: false)
        Task { await changed() }
    }
    private func respond(id: String, value: Bool) -> Bool {
        guard let current = waiting, current.card.id == id else { return false }
        waiting = nil
        current.continuation.resume(returning: value)
        Task { await changed() }
        return true
    }
    private func cancel(id: String) { if waiting?.card.id == id { cancel() } }
    private func decision(for card: HelperPendingRunAllowance) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard waiting == nil else {
                    continuation.resume(returning: false)
                    return
                }
                waiting = .init(card: card, continuation: continuation)
                Task { await changed() }
            }
        } onCancel: {
            Task { await self.cancel(id: card.id) }
        }
    }
}
