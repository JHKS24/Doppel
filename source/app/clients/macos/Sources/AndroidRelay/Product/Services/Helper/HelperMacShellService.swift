import AndroidRelayCore
import AppKit
import Darwin
import Foundation

@MainActor final class HelperMacShellService {
    private let rules: HelperRules
    private let store: HelperStore
    private let approvals: HelperShellApprovals
    private let shell: HelperShell
    private let source: MacHelperShellExecutionSource
    private let runAllowances: HelperRunAllowances
    private var workingDirectories = [String: URL]()
    private var earlier = [String: String]()

    init(
        rules: HelperRules, store: HelperStore, approvals: HelperShellApprovals,
        shell: HelperShell, source: MacHelperShellExecutionSource, runAllowances: HelperRunAllowances
    ) {
        self.rules = rules
        self.store = store
        self.approvals = approvals
        self.shell = shell
        self.source = source
        self.runAllowances = runAllowances
    }

    func run(
        question: HelperQuestion, runID: String, callID: String, args: HelperJSON,
        maskedReason: String, maskedExpected: String
    ) async -> HelperJSON {
        guard let command = args["command"].string, let timeout = args["timeout_ms"].int,
            !command.isEmpty, command.utf8.count <= 4096, (100...900_000).contains(timeout)
        else {
            return .object(["ok": .bool(false), "reason": .string("invalidCommand")])
        }
        let operationID = UUID().uuidString.lowercased()
        let preflight = HelperShellContentPolicy.preflight(command, phone: false)
        if preflight.disposition == .refuse {
            let reason = preflight.reason ?? "protectedContent"
            let receipt: HelperJSON = .object([
                "operationID": .string(operationID), "kind": .string("shell"),
                "state": .string("denied"), "errorCode": .string(reason), "classification": .string("unverified"),
                "approvedBy": .null,
            ])
            try? await store.recordRunShellDenial(runID, operationID: operationID, receipt: receipt)
            return .object(["ok": .bool(false), "reason": .string(reason), "receipt": receipt])
        }
        let authority = await store.localAuthority()
        guard authority.effectiveShellEnabled else {
            return .object(["ok": .bool(false), "reason": .string("shellDisabled")])
        }
        do {
            try await runAllowances.ensure(runID, kind: .shell)
            let localBindings = source.localBindings()
            let phoneBindings = (try? source.phoneBindings()) ?? .init()
            let work = try workingDirectory(runID)
            let configuration = try await source.configuration(
                rules: rules, timeoutSeconds: Double(timeout) / 1000,
                workingDirectory: work)
            let plan = try shell.mac(
                command, bindings: localBindings, adbBindings: phoneBindings, adbPath: source.adbPath(),
                refusalProvider: configuration.refusalProvider)
            let adb =
                plan.route == .macADB
                ? try await source.adbContext(
                    configuration: configuration,
                    bindings: { @MainActor [weak source] in
                        guard let source else { throw HelperError.unavailable }
                        return try source.phoneBindings()
                    }) : nil
            let executor = HelperMacShellExecutor(shell: shell, configuration: configuration)
            let prepared = try await executor.prepare(plan: plan, originalCommand: command, adb: adb)
            let targetBinding = adb?.target.binding ?? "mac:\(store.installationID):\(HelperClock.systemBootID())"
            let context = HelperApprovalContext(
                executionInstallationID: store.installationID, actualUID: Int64(getuid()),
                shellPath: plan.shellPath, executablePaths: plan.executablePaths,
                sandboxPolicyHash: plan.route == .macSandbox ? rules.macShellPolicyHash : nil,
                workingDirectory: configuration.workingDirectory.path, environmentVersion: "mac-shell-v2",
                targetBinding: targetBinding, originalCommandDigest: plan.originalCommandDigest,
                executionPlanDigest: plan.executionPlanDigest, authorityPolicyHash: rules.authorityPolicyHash,
                shellPolicyHash: rules.shellPolicyHash, timeoutCeilingMs: timeout, outputLimits: .init(),
                standingTarget: adb?.target.standingBinding ?? "mac:\(store.installationID)")
            let request = HelperAuthorizationRequest(
                context: context, runID: runID, stepID: callID, operationID: operationID,
                deadline: Int64.max, expiresAt: Int64.max)
            let ownerRequired = plan.ownerRequired || preflight.disposition == .askOwner
            let judgeRequest =
                ownerRequired
                ? nil
                : HelperJudgeRequest(
                    device: plan.route == .macADB ? "phone-via-mac" : "mac",
                    command: command, commandDigest: plan.originalCommandDigest, classification: plan.classification,
                    ownerQuestion: question.text, helperReason: maskedReason, helperExpectation: maskedExpected,
                    earlierOutput: earlier[runID], question: question)
            let prompt = HelperShellApprovalPrompt.mac(
                request: request, originalCommand: command,
                executionCommand: plan.canonicalText ?? command, classification: plan.classification,
                redactedLabel: plan.redactedCommandLabel,
                display: .init(
                    executionInstallationID: store.installationID,
                    redactedDeviceLabel: plan.route == .macADB ? "이 폰" : "이 Mac", redactedTargetLabel: nil),
                maskedReason: maskedReason, maskedExpected: maskedExpected,
                connectionTarget: plan.route == .macADB ? "연결된 폰" : nil, judgeRequest: judgeRequest,
                ownerRequired: ownerRequired)
            let use: AuthorizationUse
            do { use = try await approvals.authorize(prompt) } catch {
                prepared.cancelBeforeStart()
                let failure = Self.failure(error)
                let record = await approvals.takeApprovalRecord(operationID)
                let explanation = record?.explanation?.persisted(command: command)
                let receipt: HelperJSON = .object([
                    "operationID": .string(operationID), "kind": .string("shell"), "state": .string("denied"),
                    "errorCode": .string(failure.code.rawValue),
                    "classification": .string(plan.classification.rawValue),
                    "approvedBy": failure.approvedBy.map(HelperJSON.string) ?? .null,
                    "judgeModel": record?.judgeModel.map(HelperJSON.string) ?? .null,
                    "judgeEffort": record?.judgeEffort.map(HelperJSON.string) ?? .null,
                    "judgeDecision": record?.decision.map { .string($0.rawValue) } ?? .null,
                    "explanation": explanation?.json ?? .null,
                ])
                try? await store.recordRunShellDenial(runID, operationID: operationID, receipt: receipt)
                return .object([
                    "ok": .bool(false), "reason": .string(explanation?.why ?? failure.reason), "receipt": receipt,
                ])
            }
            let record =
                await approvals.takeApprovalRecord(use.authorizationID)
                ?? .init(actor: use.grantID == nil ? "owner" : "standingGrant")
            _ = try await store.prepareRunOperation(
                runID, operationID: operationID, kind: .shell,
                authorizationID: use.authorizationID, request: request)
            let identity = HelperExecutionIdentity(
                bootID: prepared.identity.bootID, pid: Int64(prepared.identity.pid),
                pgid: Int64(prepared.identity.processGroupID), sid: Int64(prepared.identity.sessionID),
                processStartedAt: String(prepared.identity.started), watcher: nil)
            let task = try await store.commitRunOperation(runID, operationID: operationID, identity: identity) {
                Task { try await prepared.commit() }
            }
            let result: HelperShellResult
            do { result = try await task.value } catch {
                let explanation = record.explanation?.persisted(command: command)
                let receipt: HelperJSON = .object([
                    "operationID": .string(operationID), "kind": .string("shell"),
                    "state": .string("failed"), "classification": .string(plan.classification.rawValue),
                    "route": .string(plan.route.rawValue), "label": .string(plan.redactedCommandLabel),
                    "approvedBy": .string(record.actor),
                    "judgeModel": record.judgeModel.map(HelperJSON.string) ?? .null,
                    "judgeEffort": record.judgeEffort.map(HelperJSON.string) ?? .null,
                    "judgeDecision": record.decision.map { .string($0.rawValue) } ?? .null,
                    "explanation": explanation?.json ?? .null,
                    "errorCode": .string(Self.failureCode(error)),
                ])
                try? await store.finishRunOperation(runID, operationID: operationID, receipt: receipt)
                return .object([
                    "ok": .bool(false), "reason": .string(receipt["errorCode"].string!), "receipt": receipt,
                ])
            }
            let storedExplanation = record.explanation?.persisted(command: command)
            let state: String
            switch result.metadata.state {
            case .finished:
                state = HelperRunOperation.shellExitState(
                    exitCode: result.metadata.exitCode, observedSignal: result.metadata.observedSignal)
            case .unknown: state = "unknown"
            default: state = "failed"
            }
            let receipt: HelperJSON = .object([
                "operationID": .string(operationID), "kind": .string("shell"), "state": .string(state),
                "classification": .string(plan.classification.rawValue), "route": .string(plan.route.rawValue),
                "label": .string(plan.redactedCommandLabel), "approvedBy": .string(record.actor),
                "judgeModel": record.judgeModel.map(HelperJSON.string) ?? .null,
                "judgeEffort": record.judgeEffort.map(HelperJSON.string) ?? .null,
                "judgeDecision": record.decision.map { .string($0.rawValue) } ?? .null,
                "explanation": storedExplanation?.json ?? .null, "result": result.json,
            ])
            try await store.finishRunOperation(
                runID, operationID: operationID, receipt: receipt,
                unknown: state == "unknown")
            earlier[runID] = (try? result.json.text()).map { String($0.prefix(16_384)) }
            let reason = result.metadata.state == .finished ? state : result.metadata.state.rawValue
            return .object([
                "ok": .bool(state == "applied"),
                "reason": state == "applied" ? .null : .string(reason),
                "receipt": receipt,
            ])
        } catch let error as HelperShellRejection {
            return .object(["ok": .bool(false), "reason": .string(error.reason.rawValue), "hint": .string(error.hint)])
        } catch let error as HelperRouteFailure {
            return .object(["ok": .bool(false), "reason": .string(error.code.rawValue), "hint": error.detail["reason"]])
        } catch {
            return .object(["ok": .bool(false), "reason": .string(Self.failureCode(error))])
        }
    }

    nonisolated static func failureCode(_ error: Error) -> String {
        if let route = error as? HelperRouteFailure { return route.code.rawValue }
        if let known = error as? HelperError { return known.rawValue }
        switch error as? HelperMacShellExecutionError {
        case .targetChanged, .adbUnavailable: return HelperError.peerRouteLost.rawValue
        default: return "runnerUnavailable"
        }
    }

    func close(runID: String) {
        earlier.removeValue(forKey: runID)
        guard let directory = workingDirectories.removeValue(forKey: runID) else { return }
        let root = FileManager.default.temporaryDirectory.standardizedFileURL.path
        guard directory.standardizedFileURL.path.hasPrefix(root + "/"),
            directory.lastPathComponent.hasPrefix(RelayIdentity.current.bundleIdentifier + "-helper-shell-")
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    private func workingDirectory(_ runID: String) throws -> URL {
        if let existing = workingDirectories[runID] { return existing }
        let value = try source.makeWorkingDirectory()
        workingDirectories[runID] = value
        return value
    }
    private static func failure(_ error: Error) -> (code: HelperError, reason: String, approvedBy: String?) {
        if let route = error as? HelperRouteFailure {
            return (route.code, route.detail["reason"].string ?? route.code.rawValue, route.detail["approvedBy"].string)
        }
        let code = error as? HelperError ?? .unexpectedLocalFailure
        return (code, code.rawValue, nil)
    }
}
