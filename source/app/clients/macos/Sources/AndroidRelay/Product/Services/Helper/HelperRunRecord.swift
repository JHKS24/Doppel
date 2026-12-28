import AndroidRelayCore
import Foundation

enum HelperRunScope {
    @TaskLocal static var runID: String?
}

struct HelperProcessIdentity: Codable, Equatable, Sendable {
    let bootID: String
    var pid: Int64?, pgid: Int64?, sid: Int64?, processStartedAt: String?
}

struct HelperExecutionIdentity: Codable, Equatable, Sendable {
    let bootID: String
    var pid: Int64?, pgid: Int64?, sid: Int64?, processStartedAt: String?
    var watcher: HelperProcessIdentity?
}

struct HelperRunOperation: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case request, mutation, shell, restore }
    enum State: String, Codable, Sendable {
        case ready, started, finished, cancelledBeforeStart, unknown, expired, denied
    }
    let operationID: String, kind: Kind
    var state: State
    var authorizationUse: AuthorizationUse?
    let preparedAtUtcMs: Int64
    var startedAtUtcMs: Int64?, finishedAtUtcMs: Int64?
    var executionIdentity: HelperExecutionIdentity?
    var receipt: HelperJSON = .null
    var terminationReason: String?
    var receiptRevision: Int64?
    var terminal: Bool { state != .ready && state != .started }

    static func shellExitState(exitCode: Int64?, observedSignal: Int64?) -> String {
        if observedSignal != nil { return "failed" }
        guard let exitCode else { return "unknown" }
        return exitCode == 0 ? "applied" : "failed"
    }

    func receiptState(_ receipt: HelperJSON) -> String {
        let state = receipt["state"].string ?? ""
        guard kind == .shell, state == "applied" else { return state }
        let result = receipt["result"]
        return Self.shellExitState(exitCode: result["exitCode"].int, observedSignal: result["observedSignal"].int)
    }
}

struct HelperRunPathSwitch: Codable, Equatable, Sendable {
    let from: String, to: String, reason: String, atUtcMs: Int64
}

struct HelperRunAllowanceStatus: Equatable, Sendable {
    let runID: String
    let questionID: String
    let kind: HelperRunOperation.Kind
    let used: Int64
    let reserved: Int64
    let allowance: Int64
    let increment: Int64
    var needsMore: Bool { used + reserved >= allowance }
}

struct HelperRunStep: Equatable, Sendable, Identifiable {
    enum State: String, Sendable {
        case waitingApproval, waitingAllowance, refused, expired, prepared
        case cancelledBeforeStart, running, timedOut, cleaning, finished, unknown, failed
    }
    let id: String
    let kind: HelperRunOperation.Kind
    let state: State
    let label: String?
    let classification: String?
    let approvedBy: String?
    let explanation: HelperJudgeExplanation?
    let receipt: HelperJSON
    let undoAvailable: Bool
    let preparedAtUtcMs: Int64?
    let startedAtUtcMs: Int64?
    let finishedAtUtcMs: Int64?

    init(operation: HelperRunOperation, receipt replacement: HelperJSON? = nil) {
        let receipt = replacement ?? operation.receipt
        id = operation.operationID
        kind = operation.kind
        state = Self.project(operation: operation, receipt: receipt)
        label = receipt["label"].string
        classification = receipt["classification"].string
        approvedBy = receipt["approvedBy"].string
        explanation = try? receipt["explanation"].decoded(HelperJudgeExplanation.self)
        self.receipt = receipt
        undoAvailable = receipt["undoAvailable"].bool == true
        preparedAtUtcMs = operation.preparedAtUtcMs
        startedAtUtcMs = operation.startedAtUtcMs
        finishedAtUtcMs = operation.finishedAtUtcMs
    }

    init(
        id: String, kind: HelperRunOperation.Kind, state: State, label: String? = nil,
        classification: String? = nil, receipt: HelperJSON = .null
    ) {
        self.id = id
        self.kind = kind
        self.state = state
        self.label = label
        self.classification = classification
        approvedBy = nil
        explanation = nil
        self.receipt = receipt
        undoAvailable = false
        preparedAtUtcMs = nil
        startedAtUtcMs = nil
        finishedAtUtcMs = nil
    }

    private static func project(operation: HelperRunOperation, receipt: HelperJSON) -> State {
        if receipt["state"].string == "cleaning" { return .cleaning }
        if operation.kind == .shell {
            let result = receipt["result"]
            if result["timedOut"].bool == true || result["state"].string == "timedOut" { return .timedOut }
            switch result["state"].string {
            case "cancelledBeforeStart": return .cancelledBeforeStart
            case "refused": return .refused
            case "expired": return .expired
            case "unknown": return .unknown
            default: break
            }
        }
        switch operation.state {
        case .ready: return .prepared
        case .started:
            if operation.kind == .mutation || operation.kind == .restore {
                if receipt["state"].string == "unknown" { return .unknown }
                if receipt["state"].string == "failed" { return .failed }
            }
            return .running
        case .cancelledBeforeStart: return .cancelledBeforeStart
        case .expired: return .expired
        case .denied: return .refused
        case .unknown, .finished:
            if operation.state == .unknown {
                guard operation.kind == .mutation || operation.kind == .restore,
                    receipt["completion"].string == "confirmed", receipt["verification"].string != "pending",
                    receipt["restore"].array?.contains(where: {
                        $0["state"].string == "unknown" || $0["completion"].string == "unknown"
                    }) != true
                else { return .unknown }
            }
            switch operation.receiptState(receipt) {
            case "unknown": return .unknown
            case "cancelledBeforeStart": return .cancelledBeforeStart
            case "denied", "refused", "refusedBeforeStart", "needsUser": return .refused
            case "expired": return .expired
            case "failed", "conflict": return .failed
            case "noOp" where receipt["completion"].string == "partial": return .failed
            default: return .finished
            }
        }
    }

    static func undoableOperationIDs(_ steps: [Self]) -> [String] {
        steps.reversed().filter { $0.kind == .mutation && $0.undoAvailable }.map(\.id)
    }
}

struct HelperRunRecord: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case running, waitingApproval, waitingAllowance, waitingLonger, closing, closed
    }
    var schemaVersion = 2
    let runID: String, questionID: String, executionInstallationID: String
    let effectiveMode: HelperEffectiveMode
    var state: State = .running
    let bootID: String
    var requestAttemptsUsed: Int64 = 0, requestAttemptsReserved: Int64 = 0
    var mutationSlotsUsed: Int64 = 0, mutationSlotsReserved: Int64 = 0
    var shellSlotsUsed: Int64 = 0, shellSlotsReserved: Int64 = 0
    var requestAllowance: Int64 = 16, mutationAllowance: Int64 = 3, shellAllowance: Int64 = 6
    let authorityEpoch: Int64, stopEpoch: Int64, credentialEpoch: Int64, peerBinding: String
    var progressRevision: Int64 = 0
    var lastObservationRevision: Int64 = 0
    var observationIDs = [String](), receiptIDs = [String]()
    var endReason: String?, closedAtUtcMs: Int64?
    var toolCallsUsed: Int64 = 0
    var pathSwitches = [HelperRunPathSwitch]()
    var operations = [HelperRunOperation]()
    var authorizationReceipts = [AuthorizationUse]()

    var mutationBlock: String? {
        let changes = operations.filter {
            ($0.kind == .mutation || $0.kind == .restore)
                && ($0.state == .ready || $0.startedAtUtcMs != nil || $0.terminationReason == "noOp")
        }
        if changes.contains(where: {
            $0.state == .unknown || $0.receipt["state"].string == "unknown"
                || $0.receipt["completion"].string == "unknown"
        }) {
            return "unknownOutcome"
        }
        if changes.contains(where: {
            !$0.terminal || ["accepted", "prepared", "applying", "pending"].contains($0.receipt["state"].string ?? "")
        }) {
            return "awaitingReceipt"
        }
        if changes.contains(where: { lastObservationRevision <= ($0.receiptRevision ?? progressRevision) }) {
            return "awaitingObservation"
        }
        return nil
    }

    var epochs: HelperEpochs {
        .init(authorityEpoch: authorityEpoch, stopEpoch: stopEpoch, credentialEpoch: credentialEpoch)
    }
    var admitsWork: Bool {
        state == .running || state == .waitingApproval || state == .waitingAllowance || state == .waitingLonger
    }
    func count(_ kind: HelperRunOperation.Kind) -> Int64 {
        switch kind {
        case .request: requestAttemptsUsed + requestAttemptsReserved
        case .mutation: mutationSlotsUsed + mutationSlotsReserved
        case .shell: shellSlotsUsed + shellSlotsReserved
        case .restore: 0
        }
    }
    func allowance(_ kind: HelperRunOperation.Kind) -> Int64 {
        switch kind {
        case .request: requestAllowance
        case .mutation: mutationAllowance
        case .shell: shellAllowance
        case .restore: 0
        }
    }
    mutating func extendAllowance(_ kind: HelperRunOperation.Kind, by amount: Int64) throws {
        guard amount > 0 else { throw HelperError.invalid }
        switch kind {
        case .request:
            let result = requestAllowance.addingReportingOverflow(amount)
            guard !result.overflow else { throw HelperError.invalid }
            requestAllowance = result.partialValue
        case .mutation:
            let result = mutationAllowance.addingReportingOverflow(amount)
            guard !result.overflow else { throw HelperError.invalid }
            mutationAllowance = result.partialValue
        case .shell:
            let result = shellAllowance.addingReportingOverflow(amount)
            guard !result.overflow else { throw HelperError.invalid }
            shellAllowance = result.partialValue
        case .restore: throw HelperError.invalid
        }
    }
    mutating func reserve(_ kind: HelperRunOperation.Kind, _ delta: Int64) {
        switch kind {
        case .request: requestAttemptsReserved += delta
        case .mutation: mutationSlotsReserved += delta
        case .shell: shellSlotsReserved += delta
        case .restore: break
        }
    }
    mutating func use(_ kind: HelperRunOperation.Kind) {
        reserve(kind, -1)
        switch kind {
        case .request: requestAttemptsUsed += 1
        case .mutation: mutationSlotsUsed += 1
        case .shell: shellSlotsUsed += 1
        case .restore: break
        }
    }
    mutating func finishClosing(now: Int64) {
        if state == .closing && !operations.contains(where: { $0.state == .started }) {
            for operation in operations {
                for id in operation.receipt["observationIDs"].array?.compactMap(\.string) ?? []
                where !observationIDs.contains(id) {
                    observationIDs.append(id)
                }
            }
            state = .closed
            closedAtUtcMs = now
        }
    }
    mutating func cancelReady(reason: String, now: Int64) {
        for index in operations.indices where operations[index].state == .ready {
            reserve(operations[index].kind, -1)
            operations[index].state = .cancelledBeforeStart
            operations[index].terminationReason = reason
            operations[index].finishedAtUtcMs = now
            operations[index].receipt = .object([
                "operationID": .string(operations[index].operationID), "state": .string("cancelledBeforeStart"),
                "reason": .string(reason),
            ])
            if !receiptIDs.contains(operations[index].operationID) { receiptIDs.append(operations[index].operationID) }
        }
    }
    static func read(_ legacy: HelperJSON) throws -> Self {
        var value = legacy
        guard let storedVersion = value["schemaVersion"].int, [1, 2].contains(storedVersion) else {
            throw HelperError.corruptStore
        }
        if value.object?["effectiveMode"] == nil { value = value.setting("effectiveMode", .string("suggestOnly")) }
        if value.object?["lastObservationRevision"] == nil { value = value.setting("lastObservationRevision", .int(0)) }
        if storedVersion == 1 {
            value = value.setting("schemaVersion", .int(2)).setting("requestAllowance", .int(16))
                .setting("mutationAllowance", .int(3)).setting("shellAllowance", .int(6))
        }
        let required = [
            "schemaVersion", "runID", "questionID", "executionInstallationID", "effectiveMode",
            "lastObservationRevision", "state", "bootID", "requestAttemptsUsed", "requestAttemptsReserved",
            "mutationSlotsUsed", "mutationSlotsReserved", "shellSlotsUsed", "shellSlotsReserved", "requestAllowance",
            "mutationAllowance", "shellAllowance", "authorityEpoch", "stopEpoch", "credentialEpoch", "peerBinding",
            "progressRevision", "observationIDs", "receiptIDs", "toolCallsUsed", "pathSwitches", "operations",
            "authorizationReceipts",
        ]
        let legacy = ["deadlineUtcMs", "monotonicDeadlineMs"].filter { value.object?[$0] != nil }
        try HelperWire.closed(
            value, required + legacy + ["endReason", "closedAtUtcMs"].filter { value.object?[$0] != nil })
        guard value["schemaVersion"].int == 2 else { throw HelperError.corruptStore }
        func identity(_ row: HelperJSON, watcher: Bool) throws {
            try HelperWire.closed(
                row,
                ["bootID"] + ["pid", "pgid", "sid", "processStartedAt"].filter { row.object?[$0] != nil }
                    + (watcher && row.object?["watcher"] != nil ? ["watcher"] : []))
            guard row["bootID"].string != nil else { throw HelperError.corruptStore }
            for key in ["pid", "pgid", "sid"] where row.object?[key] != nil {
                guard let n = row[key].int, n > 0 else { throw HelperError.corruptStore }
            }
            if row.object?["processStartedAt"] != nil {
                guard let start = row["processStartedAt"].string, !start.isEmpty else { throw HelperError.corruptStore }
            }
            if watcher && row.object?["watcher"] != nil { try identity(row["watcher"], watcher: false) }
        }
        for operation in value["operations"].array ?? [] {
            try HelperWire.closed(
                operation,
                ["operationID", "kind", "state", "preparedAtUtcMs", "receipt"]
                    + [
                        "authorizationUse", "startedAtUtcMs", "finishedAtUtcMs", "executionIdentity",
                        "terminationReason", "receiptRevision",
                    ].filter { operation.object?[$0] != nil })
            if operation.object?["executionIdentity"] != nil {
                try identity(operation["executionIdentity"], watcher: true)
            }
            if operation.object?["authorizationUse"] != nil {
                try AuthorizationUse.validateJSON(operation["authorizationUse"])
            }
        }
        for use in value["authorizationReceipts"].array ?? [] { try AuthorizationUse.validateJSON(use) }
        for path in value["pathSwitches"].array ?? [] {
            try HelperWire.closed(path, ["from", "to", "reason", "atUtcMs"])
        }
        let run = try value.decoded(Self.self)
        for operation in run.operations {
            if operation.terminal {
                guard operation.receipt["operationID"].string == operation.operationID else {
                    throw HelperError.corruptStore
                }
            }
            switch operation.state {
            case .ready:
                guard operation.startedAtUtcMs == nil, operation.finishedAtUtcMs == nil, operation.receipt == .null
                else { throw HelperError.corruptStore }
            case .started:
                guard operation.startedAtUtcMs != nil, operation.finishedAtUtcMs == nil, operation.receipt == .null
                else { throw HelperError.corruptStore }
            case .cancelledBeforeStart, .expired, .denied:
                guard operation.startedAtUtcMs == nil, operation.finishedAtUtcMs != nil, operation.receipt.object != nil
                else { throw HelperError.corruptStore }
            case .finished:
                guard operation.finishedAtUtcMs != nil, operation.receipt.object != nil,
                    operation.startedAtUtcMs != nil
                        || (operation.kind == .mutation && operation.terminationReason == "noOp")
                else { throw HelperError.corruptStore }
            case .unknown:
                guard operation.startedAtUtcMs != nil, operation.finishedAtUtcMs != nil, operation.receipt.object != nil
                else { throw HelperError.corruptStore }
            }
        }
        guard !run.runID.isEmpty, !run.questionID.isEmpty, !run.executionInstallationID.isEmpty,
            [
                run.requestAttemptsUsed, run.requestAttemptsReserved, run.mutationSlotsUsed, run.mutationSlotsReserved,
                run.shellSlotsUsed, run.shellSlotsReserved, run.authorityEpoch, run.stopEpoch, run.credentialEpoch,
                run.progressRevision, run.lastObservationRevision, run.toolCallsUsed,
            ].allSatisfy({ $0 >= 0 }),
            Set(run.operations.map(\.operationID)).count == run.operations.count,
            Set(run.receiptIDs).count == run.receiptIDs.count,
            Set(run.observationIDs).count == run.observationIDs.count,
            Set(run.authorizationReceipts.map(\.authorizationID)).count == run.authorizationReceipts.count,
            run.pathSwitches.allSatisfy({ !$0.from.isEmpty && !$0.to.isEmpty && !$0.reason.isEmpty && $0.atUtcMs >= 0 }
            ),
            Set(run.receiptIDs) == Set(run.operations.filter { $0.terminal && $0.receipt != .null }.map(\.operationID)),
            run.endReason == "unreadable"
                || (run.requestAllowance >= run.requestAttemptsUsed + run.requestAttemptsReserved
                    && run.mutationAllowance >= run.mutationSlotsUsed + run.mutationSlotsReserved
                    && run.shellAllowance >= run.shellSlotsUsed + run.shellSlotsReserved),
            run.state != .closed
                || (run.closedAtUtcMs != nil && run.endReason != nil && run.operations.allSatisfy(\.terminal)),
            run.operations.allSatisfy({
                !$0.operationID.isEmpty && $0.preparedAtUtcMs >= 0 && ($0.startedAtUtcMs.map { $0 >= 0 } ?? true)
                    && ($0.finishedAtUtcMs.map { $0 >= 0 } ?? true)
            })
        else { throw HelperError.corruptStore }
        if run.state == .closed && run.endReason == "unreadable" {
            guard run.operations.isEmpty, run.receiptIDs.isEmpty, run.authorizationReceipts.isEmpty,
                run.requestAttemptsReserved == 0,
                run.mutationSlotsReserved == 0, run.shellSlotsReserved == 0
            else { throw HelperError.corruptStore }
            return run
        }
        for kind in [HelperRunOperation.Kind.request, .mutation, .shell] {
            let reserved =
                kind == .request
                ? run.requestAttemptsReserved : kind == .mutation ? run.mutationSlotsReserved : run.shellSlotsReserved
            let used =
                kind == .request
                ? run.requestAttemptsUsed : kind == .mutation ? run.mutationSlotsUsed : run.shellSlotsUsed
            guard reserved == Int64(run.operations.filter { $0.kind == kind && $0.state == .ready }.count),
                used == Int64(run.operations.filter { $0.kind == kind && $0.startedAtUtcMs != nil }.count)
            else { throw HelperError.corruptStore }
        }
        return run
    }
    static func unreadable(_ value: HelperJSON, installation: String, now: Int64, id: String) -> Self {
        func number(_ key: String) -> Int64 { value[key].int.flatMap { $0 >= 0 ? $0 : nil } ?? 0 }
        func used(_ key: String, _ reserved: String) -> Int64 {
            let (total, overflow) = number(key).addingReportingOverflow(number(reserved))
            return overflow ? Int64.max : total
        }
        func string(_ key: String, fallback: String) -> String {
            value[key].string.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        let runID = value["runID"].string.flatMap { $0.isEmpty ? nil : $0 } ?? id
        return .init(
            runID: runID, questionID: string("questionID", fallback: runID),
            executionInstallationID: string("executionInstallationID", fallback: installation),
            effectiveMode: .suggestOnly,
            state: .closed, bootID: string("bootID", fallback: "unknown"),
            requestAttemptsUsed: used("requestAttemptsUsed", "requestAttemptsReserved"),
            mutationSlotsUsed: used("mutationSlotsUsed", "mutationSlotsReserved"),
            shellSlotsUsed: used("shellSlotsUsed", "shellSlotsReserved"), authorityEpoch: number("authorityEpoch"),
            stopEpoch: number("stopEpoch"), credentialEpoch: number("credentialEpoch"),
            peerBinding: value["peerBinding"].string ?? "", progressRevision: number("progressRevision"),
            endReason: "unreadable", closedAtUtcMs: now, toolCallsUsed: number("toolCallsUsed"))
    }
}

extension HelperApprovalState {
    mutating func closeRun(at index: Int, reason: String, now: Int64, restarted: Bool = false) {
        guard runs[index].state != .closed else { return }
        runs[index].state = .closing
        runs[index].endReason = reason
        runs[index].cancelReady(reason: reason, now: now)
        if restarted {
            for operation in runs[index].operations.indices where runs[index].operations[operation].state == .started {
                runs[index].operations[operation].state = .unknown
                runs[index].operations[operation].finishedAtUtcMs = now
                runs[index].operations[operation].terminationReason = "appRestart"
                let id = runs[index].operations[operation].operationID
                runs[index].operations[operation].receipt = .object([
                    "operationID": .string(id), "state": .string("unknown"), "reason": .string("appRestart"),
                ])
                if !runs[index].receiptIDs.contains(id) { runs[index].receiptIDs.append(id) }
            }
        }
        for use in uses.indices where uses[use].runID == runs[index].runID && uses[use].state == .pending {
            uses[use].state = restarted ? .expired : .invalidated
        }
        runs[index].progressRevision += 1
        runs[index].finishClosing(now: now)
    }

    mutating func retainRunReceipts(now: Int64) {
        guard !uses.isEmpty else { return }
        var pending = Dictionary(grouping: uses, by: \.runID)
        for index in runs.indices where runs[index].state == .closed && runs[index].endReason != "unreadable" {
            let runID = runs[index].runID
            guard let group = pending.removeValue(forKey: runID) else { continue }
            var receipts = Set(runs[index].authorizationReceipts.map(\.authorizationID))
            var operations = Set(runs[index].operations.map(\.operationID))
            for use in group {
                if receipts.insert(use.authorizationID).inserted { runs[index].authorizationReceipts.append(use) }
                if operations.insert(use.operationID).inserted {
                    let receipt = HelperJSON.object([
                        "operationID": .string(use.operationID), "state": .string("expired"),
                        "reason": .string(runs[index].endReason ?? "closed"),
                    ])
                    runs[index].operations.append(
                        .init(
                            operationID: use.operationID, kind: .shell, state: .expired,
                            authorizationUse: use, preparedAtUtcMs: now, finishedAtUtcMs: now, receipt: receipt,
                            terminationReason: runs[index].endReason))
                    runs[index].receiptIDs.append(use.operationID)
                }
            }
        }
        uses.removeAll { pending[$0.runID] == nil }
    }
}

struct HelperRunHistory: Codable, Equatable, Sendable {
    static let fileName = "run-history.json"
    var schemaVersion = 1
    var runs = [HelperRunRecord]()

    static func read(_ data: Data?, installation: String, now: Int64) throws -> Self {
        guard let data else { return Self() }
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(envelope.keys) == ["schemaVersion", "runs"],
            let rows = envelope["runs"]
        else { throw HelperError.corruptStore }
        let version = try HelperJSON.decode(
            JSONSerialization.data(withJSONObject: ["schemaVersion": envelope["schemaVersion"]!]))
        guard version["schemaVersion"].int == 1 else { throw HelperError.corruptStore }
        let runs = try HelperApprovalState.readRuns(rows, installation: installation, now: now).map { run in
            run.state == .closed
                ? run
                : HelperRunRecord.unreadable(
                    try HelperJSON.from(run), installation: installation, now: now, id: run.runID)
        }
        return .init(runs: runs)
    }
    func archiving(_ closed: [HelperRunRecord], limit: Int64) -> Self {
        var merged = Dictionary(uniqueKeysWithValues: closed.map { ($0.runID, $0) })
        for run in runs { merged[run.runID] = run }
        let ordered = merged.values.sorted {
            if $0.closedAtUtcMs != $1.closedAtUtcMs { return ($0.closedAtUtcMs ?? 0) > ($1.closedAtUtcMs ?? 0) }
            return $0.runID > $1.runID
        }
        return .init(runs: Array(ordered.prefix(Int(limit))))
    }
}
