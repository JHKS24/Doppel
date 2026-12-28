import AndroidRelayCore
import Foundation

@MainActor protocol HelperSettingAdapter: AnyObject {
    var groupID: String { get }
    func snapshot(target: HelperTarget) throws -> SettingBundle
    func apply(_ change: ValidatedChange, expecting: SettingBundle, operationID: UUID) async throws -> ObservedChange
    func restore(_ before: SettingBundle, expecting: SettingBundle, operationID: UUID) async throws -> ObservedChange
}
struct HelperRecoveryObservation: Sendable {
    enum State: Equatable, Sendable { case pending, passed, notVerified, failed(String) }
    let state: State
    var details: HelperJSON = .null
}
@MainActor protocol HelperActionBackend: AnyObject, Sendable {
    func noteAction(_ id: String, at: Int64)
    func snapshot(group: String, target: HelperTarget) throws -> SettingBundle
    func intended(_ change: ValidatedChange, before: SettingBundle?) throws -> SettingBundle?
    func apply(_ change: ValidatedChange, expected: SettingBundle?, operationID: String) async throws -> ObservedChange
    func restore(
        _ before: SettingBundle, expected: SettingBundle, target: HelperTarget, operationID: String,
        connectionRollback: Bool
    ) async throws -> ObservedChange
    func liveness(_ target: HelperTarget) -> HelperPeerLiveness
    func verificationAvailable(_ check: String, target: HelperTarget) -> Bool
    func verify(_ check: String, target: HelperTarget) -> Bool
    func beginRecoveryVerification(_ change: ValidatedChange, operationID: String)
    func recoveryObservation(_ check: String, change: ValidatedChange, operationID: String) async
        -> HelperRecoveryObservation
    func endRecoveryVerification(operationID: String)
}
extension HelperActionBackend {
    func verificationAvailable(_ check: String, target: HelperTarget) -> Bool { true }
    func beginRecoveryVerification(_ change: ValidatedChange, operationID: String) {}
    func recoveryObservation(_ check: String, change: ValidatedChange, operationID: String) async
        -> HelperRecoveryObservation
    {
        if check == "firstFrame15", !verificationAvailable(check, target: change.target) {
            return .init(state: .notVerified)
        }
        return .init(state: check == "setting" || verify(check, target: change.target) ? .passed : .pending)
    }
    func endRecoveryVerification(operationID: String) {}
}
actor HelperActions {
    private let store: HelperStore, rules: HelperRules, backend: any HelperActionBackend, clock: HelperClock
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    private var occupied = false, waiters = [Waiter]()
    private var cooldownUntil = [String: Int64]()
    private var recovered = false
    private var watches = [String: Task<Void, Never>]()
    var changed: (@Sendable (HelperJSON) async -> Void)?
    init(store: HelperStore, rules: HelperRules, backend: any HelperActionBackend, clock: HelperClock = .init()) {
        self.store = store
        self.rules = rules
        self.backend = backend
        self.clock = clock
    }
    func setChanged(_ listener: @escaping @Sendable (HelperJSON) async -> Void) { changed = listener }
    private func remaining(_ row: HelperJSON) -> Int64 {
        let rollback = row["rollback"]
        return clock.bootID() != "unknown" && rollback["bootID"].string == clock.bootID()
            ? (rollback["monotonicDeadlineMs"].uint ?? 0) - clock.monotonic()
            : (rollback["deadlineUtcMs"].uint ?? 0) - clock.utc()
    }
    func reconcileWatches() async throws {
        for row in await store.changes()
        where row["targetInstallationID"].string == store.installationID && row["rollback"]["state"].string == "armed" {
            if (1...45000).contains(remaining(row)) {
                arm(row)
            } else {
                try await evaluateRollback(row["operationID"].string!)
            }
        }
    }
    private func acquire() async throws {
        try Task.checkCancellation()
        guard occupied else {
            occupied = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters.append(.init(id: id, continuation: $0)) }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        do { try Task.checkCancellation() } catch {
            release()
            throw error
        }
    }
    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
    private func cooling(_ row: HelperJSON) -> Bool {
        guard let id = row["operationID"].string, let started = row["startedAtUtcMs"].uint else { return false }
        if cooldownUntil[id] == nil {
            cooldownUntil[id] = clock.monotonic() + max(0, min(1_800_000, 1_800_000 - (clock.utc() - started)))
        }
        return clock.monotonic() < cooldownUntil[id]!
    }
    private func release() {
        if waiters.isEmpty { occupied = false } else { waiters.removeFirst().continuation.resume() }
    }
    func submit(
        _ proposal: HelperProposal, intent: HelperApplyIntent, operationID: String = UUID().uuidString.lowercased(),
        origin: String? = nil, slot: Int? = nil, accepted: Bool = false,
        runID explicitRunID: String? = nil, authorizationID: String? = nil,
        authorizationRequest: HelperAuthorizationRequest? = nil,
        peerAdmission: HelperJSON? = nil, peerEpochs: HelperEpochs? = nil,
        peerState: (@Sendable () async throws -> HelperJSON)? = nil
    ) async throws -> OperationReceipt {
        let runID = explicitRunID ?? (origin == nil ? HelperRunScope.runID : nil)
        let epochs = await store.localAuthority().epochs
        if !recovered { try await recover() }
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        var loop = peerAdmission != nil
        if let peerAdmission {
            guard let peerEpochs else { throw HelperError.forbidden }
            try await store.checkPeerAdmission(operationID: operationID, admission: peerAdmission, epochs: peerEpochs)
        }
        if let runID {
            let run = try await store.checkRun(runID)
            loop = run.effectiveMode == .fullAuthority && intent == .auto
            guard run.peerBinding == proposal.change.target.peerBinding,
                proposal.change.target.installation == store.installationID
            else { throw HelperError.wrongPeer }
        }
        let action = try rules.action(proposal.change.actionID)
        let id = action["id"].string!
        let groups = action["groups"].array!.compactMap(\.string)
        try rules.validate(action: id, value: proposal.change.value)
        let payload = try HelperJSON.from(proposal)
        if let previous = await store.change(operationID) {
            guard previous["request"] == payload else { throw HelperError.conflict }
            if !accepted || previous["state"].string != "accepted" { return receipt(previous) }
        }
        let owner = origin ?? store.installationID
        let live = await backend.liveness(proposal.change.target)
        guard live.binding == proposal.change.target.peerBinding else { throw HelperError.wrongPeer }
        if intent == .auto {
            let automaticMode = await store.setting("applyMode").string == "auto"
            guard (loop || automaticMode), proposal.evidenceValid else { throw HelperError.unavailable }
        }
        let current: SettingBundle? =
            action["kind"].string == "setting"
            ? try await backend.snapshot(group: groups[0], target: proposal.change.target) : nil
        guard current == proposal.expected else { throw HelperError.conflict }
        let intended = try await backend.intended(proposal.change, before: current)
        if loop {
            guard action["owner"].string == "mac", rules.authority.recovery(action: id) != nil else {
                throw HelperError.forbidden
            }
            let values = try Self.authorityValues(id, before: current, after: intended)
            try rules.authority.requireAutomatic(action: id, before: values.0, after: values.1)
            if let runID {
                guard try await store.checkRun(runID).mutationBlock == nil else { throw HelperError.unavailable }
            }
        }
        let noOp = current != nil && current == intended
        let now = clock.utc()
        let suppression = try HelperRules.digest(
            .object([
                "target": .string(proposal.change.target.peerBinding), "groups": .array(groups.map(HelperJSON.string)),
                "value": intended?.values ?? proposal.change.value,
            ]))
        var autoSlot: Int? = nil
        if intent == .auto && !noOp {
            let changes = await store.changes()
            if changes.contains(where: {
                $0["conversationID"].string == proposal.conversationID && $0["mode"].string == "undo"
                    && $0["suppression"].string == suppression
            }) {
                throw HelperError.userUndone
            }
            if !loop
                && changes.contains(where: { row in
                    row["mode"].string == "auto" && row["startedAtUtcMs"].uint != nil
                        && row["targetInstallationID"].string == proposal.change.target.installation
                        && !Set(row["canonicalGroups"].array?.compactMap(\.string) ?? []).isDisjoint(with: groups)
                        && cooling(row)
                })
            {
                throw HelperError.cooldown
            }
            if runID == nil && peerAdmission == nil {
                let used = Set(
                    changes.filter {
                        $0["operationID"].string != operationID && $0["answerID"].string == proposal.answerID
                            && $0["originInstallationID"].string == owner
                    }.compactMap { $0["autoSlot"].int })
                autoSlot = slot ?? (0..<3).first { !used.contains(Int64($0)) }
                guard let autoSlot, (0..<3).contains(autoSlot), !used.contains(Int64(autoSlot)) else {
                    throw HelperError.autoSlotsExhausted
                }
            }
        }
        var record = HelperJSON.object([
            "v": .int(1), "operationID": .string(operationID), "originInstallationID": .string(owner),
            "targetInstallationID": .string(proposal.change.target.installation),
            "peerBinding": .string(proposal.change.target.peerBinding),
            "target": try HelperJSON.from(proposal.change.target), "conversationID": .string(proposal.conversationID),
            "answerID": .string(proposal.answerID), "proposalID": .string(proposal.id),
            "mode": .string(intent.rawValue), "autoSlot": autoSlot.map { .int(Int64($0)) } ?? .null,
            "actionID": .string(id), "canonicalGroups": .array(groups.map(HelperJSON.string)),
            "value": proposal.change.value,
            "before": try current.map(HelperJSON.from) ?? .null,
            "intendedAfter": try intended.map(HelperJSON.from) ?? .null, "observedAfter": .null,
            "state": .string("accepted"), "completion": .null, "verification": .string("notRequested"),
            "acceptedAtUtcMs": .string(String(now)), "startedAtUtcMs": .null, "appliedAtUtcMs": .null,
            "resultAtUtcMs": .null, "rollback": .null, "undoOf": .null, "errorCode": .null, "request": payload,
            "suppression": .string(suppression),
        ])
        if let wire = await store.change(operationID)?["wireRequest"] { record = record.setting("wireRequest", wire) }
        if let peerAdmission {
            record = record.setting("peerRunID", peerAdmission["runID"]).setting("peerAdmission", peerAdmission)
                .setting("peerEpochs", try peerEpochs.map(HelperJSON.from) ?? .null).setting(
                    "peerFinished", .bool(false))
        }
        if let peerAdmission, let peerEpochs {
            try await store.preparePeerChange(record, admission: peerAdmission, epochs: peerEpochs)
        } else {
            try await store.recordChange(record)
        }
        if noOp {
            record = record.setting("state", .string("noOp")).setting("completion", .string("confirmed")).setting(
                "observedAfter", try current.map(HelperJSON.from) ?? .null)
            if peerAdmission != nil {
                record = record.setting("peerFinished", .bool(true)).setting(
                    "peerObservationIDs", .array([.string(UUID().uuidString.lowercased())])
                ).setting("resultAtUtcMs", .string(String(clock.utc())))
            }
            if let peerAdmission, let peerEpochs {
                try await store.preparePeerChange(record, admission: peerAdmission, epochs: peerEpochs)
            } else {
                try await store.recordChange(record)
            }
            if let runID {
                try await store.recordRunNoOp(runID, operationID: operationID, receipt: receipt(record))
                if loop {
                    let reread = try await backend.snapshot(group: groups[0], target: proposal.change.target)
                    _ = try await store.recordOwnerObservation(
                        runID, operationID: operationID, facts: .object(["observedAfter": try HelperJSON.from(reread)]))
                }
            }
            return receipt(record)
        }
        if !loop, intent == .auto, action["rollback"].string == "connectionLoss", live.live, live.intended {
            record = record.setting(
                "rollback",
                .object([
                    "eligible": .bool(true), "connectedBefore": .bool(true), "peerBinding": .string(live.binding),
                    "deadlineUtcMs": .string(String(now + 45000)), "bootID": .string(clock.bootID()),
                    "monotonicDeadlineMs": .string(String(clock.monotonic() + 45000)), "state": .string("armed"),
                ]))
        }
        let work: Task<OperationReceipt, Error>
        do {
            if let runID {
                _ = try await store.prepareRunOperation(
                    runID, operationID: operationID, kind: .mutation, authorizationID: authorizationID,
                    request: authorizationRequest)
            }
            record = record.setting("state", .string("prepared"))
            if let peerAdmission, let peerEpochs {
                try await store.preparePeerChange(record, admission: peerAdmission, epochs: peerEpochs)
            } else {
                try await store.recordChange(record)
            }
            try Task.checkCancellation()
            let ready = record.setting("state", .string("applying")).setting(
                "startedAtUtcMs", .string(String(clock.utc())))
            let isLoop = loop
            let ownerAvailable =
                loop
                ? await backend.verificationAvailable(
                    rules.authority.recovery(action: id)!["verification"].string!, target: proposal.change.target)
                : false
            let checkAvailable =
                ownerAvailable
                && !(current != nil && rules.authority.recovery(action: id)?["verification"].string == "connected30"
                    && !live.live)
            if let peerAdmission {
                let observed: HelperJSON
                if let current {
                    observed = try HelperSync.expectation(
                        try await backend.snapshot(group: current.groupID, target: proposal.change.target),
                        target: proposal.change.target)
                } else {
                    guard let peerState else { throw HelperError.invalid }
                    observed = try await peerState()
                }
                guard observed == peerAdmission["expectedBefore"] else { throw HelperError.conflict }
            }
            let launch: @Sendable () -> Task<OperationReceipt, Error> = {
                Task {
                    try await self.performMutation(
                        proposal, intent: intent, record: ready, action: action, groups: groups, current: current,
                        runID: runID, loop: isLoop, checkAvailable: checkAvailable)
                }
            }
            if let runID {
                work = try await store.commitRunOperation(
                    runID, operationID: operationID, change: ready, launch: launch)
            } else if let peerAdmission, let peerEpochs {
                work = try await store.commitPeerMutation(
                    change: ready, admission: peerAdmission, epochs: peerEpochs,
                    minimumRemainingMs: rules.authority.recovery(action: id)!["timeoutMs"].int!, launch: launch)
            } else {
                work = try await store.commitLegacyMutation(epochs: epochs, change: ready, launch: launch)
            }
        } catch {
            if let runID { try await store.cancelRunOperation(runID, operationID: operationID, reason: "cancelled") }
            if origin == nil { try await failBeforeStart(record, error: error) }
            throw error
        }
        return try await work.value
    }
    private func failBeforeStart(_ row: HelperJSON, error: Error) async throws {
        let failed = row.setting("state", .string("failed")).setting("completion", .string("confirmed"))
            .setting("rollback", .null).setting("autoSlot", .null).setting("startedAtUtcMs", .null)
            .setting("resultAtUtcMs", .string(String(clock.utc()))).setting(
                "errorCode", .string((error as? HelperError)?.rawValue ?? "cancelled"))
        try await store.recordChange(failed)
        await changed?(receipt(failed))
    }
    private func performMutation(
        _ proposal: HelperProposal, intent: HelperApplyIntent, record initial: HelperJSON,
        action: HelperJSON, groups: [String], current: SettingBundle?, runID: String?, loop: Bool, checkAvailable: Bool
    ) async throws -> OperationReceipt {
        var record = initial
        let operationID = record["operationID"].string!
        if intent == .auto { cooldownUntil[operationID] = clock.monotonic() + 1_800_000 }
        if loop { await backend.beginRecoveryVerification(proposal.change, operationID: operationID) }
        do {
            do {
                let observed = try await backend.apply(proposal.change, expected: current, operationID: operationID)
                record = record.setting("state", .string(observed.changed ? "applied" : "noOp")).setting(
                    "observedAfter", try observed.observedBundle.map(HelperJSON.from) ?? .null
                )
                .setting("completion", .string(observed.completion)).setting(
                    "appliedAtUtcMs", .string(String(clock.utc())))
                if observed.completion == "unknown" { record = record.setting("state", .string("unknown")) }
                if !observed.changed && observed.completion == "confirmed" {
                    record = record.setting("autoSlot", .null).setting("rollback", .null)
                    if record["peerRunID"] == .null { record = record.setting("startedAtUtcMs", .null) }
                }
                if action["check"].string != nil { record = record.setting("verification", .string("pending")) }
            } catch {
                let actual = try? await backend.snapshot(group: groups[0], target: proposal.change.target)
                let state =
                    (error as? HelperError == .conflict)
                    ? "conflict" : ((!loop || current != nil) && actual == current ? "failed" : "unknown")
                record = record.setting("state", .string(state)).setting(
                    "observedAfter", try actual.map(HelperJSON.from) ?? .null
                )
                .setting(
                    "completion",
                    .string(
                        loop
                            ? (state == "failed" || state == "conflict" ? "confirmed" : "unknown")
                            : (actual != nil && actual != current ? "partial" : "unknown"))
                ).setting("errorCode", .string((error as? HelperError)?.rawValue ?? "unavailable"))
            }
            record = record.setting("resultAtUtcMs", .string(String(clock.utc())))
            try await store.recordChange(record)
            if !loop, record["verification"].string == "pending", let check = action["check"].string {
                scheduleVerification(operationID, check: check, target: proposal.change.target)
            }
            if ["failed", "conflict", "noOp"].contains(record["state"].string ?? ""), record["rollback"].object != nil {
                record = record.setting("rollback", record["rollback"].setting("state", .string("cancelled")))
                try await store.recordChange(record)
            }
            if loop {
                let available =
                    current == nil
                    ? await backend.verificationAvailable(
                        rules.authority.recovery(action: proposal.change.actionID)!["verification"].string!,
                        target: proposal.change.target) : checkAvailable
                record = try await verifyLoop(
                    record, proposal: proposal, action: action, current: current, runID: runID, available: available)
                await backend.endRecoveryVerification(operationID: operationID)
            }
            let result = receipt(record)
            if let runID {
                try await store.finishRunOperation(
                    runID, operationID: operationID, receipt: result, unknown: record["state"].string == "unknown")
            }
            if loop, let runID {
                let after = try? await backend.snapshot(group: groups[0], target: proposal.change.target)
                _ = try await store.recordOwnerObservation(
                    runID, operationID: operationID,
                    facts: .object([
                        "observedAfter": try after.map(HelperJSON.from) ?? .null,
                        "verification": record["verification"],
                    ]))
            }
            if loop, record["peerRunID"] != .null {
                let after =
                    current == nil
                    ? nil : try? await backend.snapshot(group: current!.groupID, target: proposal.change.target)
                record = record.setting("peerFinished", .bool(true)).setting(
                    "peerObservationIDs", .array([.string(UUID().uuidString.lowercased())])
                )
                .setting("peerObservedAfter", try after.map(HelperJSON.from) ?? .null)
                try await store.recordChange(record)
            }
            arm(record)
            await changed?(result)
            return result
        } catch {
            if loop { await backend.endRecoveryVerification(operationID: operationID) }
            throw error
        }
    }
    func revert(
        _ id: String, expectedCurrent: SettingBundle, automatic: Bool = false,
        operationID: String = UUID().uuidString.lowercased()
    ) async throws -> OperationReceipt {
        let epochs = await store.localAuthority().epochs
        try await acquire()
        defer { release() }
        return try await restoreWithinLane(
            id, expectedCurrent: expectedCurrent, automatic: automatic, operationID: operationID, epochs: epochs)
    }
    private func restoreWithinLane(
        _ id: String, expectedCurrent: SettingBundle, automatic: Bool, operationID: String, epochs: HelperEpochs?,
        runID: String? = nil, loopRecovery: Bool = false
    ) async throws -> OperationReceipt {
        guard let original = await store.change(id), original["before"] != .null else { throw HelperError.unavailable }
        let before = try original["before"].decoded(SettingBundle.self)
        let target = try original["target"].decoded(HelperTarget.self)
        let current = try await backend.snapshot(group: before.groupID, target: target)
        guard current == expectedCurrent, original["observedAfter"] == (try HelperJSON.from(current)) else {
            throw HelperError.conflict
        }
        let operation = operationID
        let accepted = await store.change(operation)
        if let old = accepted, old["state"].string != "accepted" {
            guard old["undoOf"].string == id else { throw HelperError.conflict }
            return receipt(old)
        }
        var row = Self.independentUndoRecord(original).setting("operationID", .string(operation)).setting(
            "mode", .string(automatic ? "autoUndo" : "undo")
        ).setting("undoOf", .string(id))
            .setting("autoSlot", .null).setting("before", try HelperJSON.from(current)).setting(
                "intendedAfter", try HelperJSON.from(before)
            ).setting("rollback", .null)
            .setting("acceptedAtUtcMs", .string(String(clock.utc()))).setting("state", .string("prepared")).setting(
                "startedAtUtcMs", .null
            )
            .setting("observedAfter", .null).setting("completion", .null).setting(
                "verification", .string("notRequested")
            ).setting("appliedAtUtcMs", .null).setting("resultAtUtcMs", .null).setting("errorCode", .null)
            .setting("verificationDetails", .null)
        if let accepted {
            row = row.setting("request", accepted["request"]).setting("wireRequest", accepted["wireRequest"])
        }
        try await store.recordChange(row)
        let ready = row.setting("state", .string("applying")).setting("startedAtUtcMs", .string(String(clock.utc())))
        let work: Task<OperationReceipt, Error>
        do {
            if let runID { try await store.beginRunRestore(runID, operationID: operationID) }
            work = try await store.commitLegacyMutation(epochs: automatic ? nil : epochs, change: ready) {
                Task {
                    try await self.performRestore(
                        row: ready, before: before, current: current, target: target, automatic: automatic,
                        runID: runID, loopRecovery: loopRecovery)
                }
            }
        } catch {
            if accepted == nil { try await failBeforeStart(row, error: error) }
            throw error
        }
        return try await work.value
    }
    private func performRestore(
        row initial: HelperJSON, before: SettingBundle,
        current: SettingBundle, target: HelperTarget, automatic: Bool, runID: String?, loopRecovery: Bool
    ) async throws -> OperationReceipt {
        var row = initial
        let operation = row["operationID"].string!
        do {
            let result = try await backend.restore(
                before, expected: current, target: target, operationID: operation,
                connectionRollback: automatic && runID == nil && !loopRecovery)
            row = row.setting("state", .string(result.completion == "confirmed" ? "reverted" : "unknown")).setting(
                "completion", .string(result.completion)
            ).setting("observedAfter", try result.observedBundle.map(HelperJSON.from) ?? .null)
        } catch {
            row = row.setting(
                "state",
                .string(
                    automatic && runID == nil && error as? HelperError == .unavailable
                        ? "noOp" : error as? HelperError == .conflict ? "conflict" : "unknown")
            ).setting("errorCode", .string((error as? HelperError)?.rawValue ?? "unavailable"))
        }
        row = row.setting("resultAtUtcMs", .string(String(clock.utc())))
        try await store.recordChange(row)
        try await markRestored(row)
        if let runID {
            try await store.finishRunOperation(
                runID, operationID: operation, receipt: receipt(row), unknown: row["state"].string == "unknown")
        }
        await changed?(receipt(row))
        return receipt(row)
    }
    private func markRestored(_ row: HelperJSON) async throws {
        guard row["state"].string == "reverted", let id = row["undoOf"].string,
            var original = await store.change(id), original["undoneBy"] == .null
        else { return }
        original = original.setting("undoneBy", row["operationID"])
        if original["rollback"].object != nil {
            let state = row["mode"].string == "autoUndo" ? "undone" : "cancelled"
            original = original.setting("rollback", original["rollback"].setting("state", .string(state)))
        }
        try await store.recordChange(original)
    }
    static func authorityValues(_ id: String, before: SettingBundle?, after: SettingBundle?) throws -> (
        HelperJSON, HelperJSON
    ) {
        guard let before, let after else { return (.null, .null) }
        func value(_ bundle: SettingBundle) throws -> HelperJSON {
            let v = bundle.values
            switch id {
            case "mac.transportSelection":
                if v["automaticTransport"].bool == true { return .string("automaticStable") }
                return .string(v["connectionMode"].string == "mobileData" ? "directOnly" : "localOnly")
            case "mac.mobileScreenTransport": return v["transport"]
            case "mac.mobileScreenProfile": return v["profile"]
            case "mac.clearScreenNetworkChoice": return .null
            case "mac.internetScreenQuality": return .object((v.object ?? [:]).filter { $0.key != "profile" })
            case "mac.clipboardAuto", "mac.localScreenQuality": return v
            case "mac.loginItem": return v["requestedEnabled"]
            default: return v["value"]
            }
        }
        return (try value(before), try value(after))
    }

    func loopAction(id: String, args: HelperJSON, target: HelperTarget, runID: String, conversationID: String)
        async throws -> HelperJSON
    {
        try HelperWire.closed(args, ["value"])
        guard rules.actions.contains(where: { $0["id"].string == id }) else {
            return try await denyLoopAction(runID, actionID: id, reason: "never")
        }
        let action = try rules.action(id)
        try rules.validate(action: id, value: args["value"])
        guard action["owner"].string == "mac", target.installation == store.installationID else {
            return try await denyLoopAction(runID, actionID: id, reason: "otherDevice")
        }
        guard rules.authority.recovery(action: id) != nil else {
            return try await denyLoopAction(runID, actionID: id, reason: "recoveryUnavailable")
        }
        let run = try await store.checkRun(runID)
        guard run.effectiveMode == .fullAuthority else { throw HelperError.forbidden }
        if let reason = run.mutationBlock { return try await denyLoopAction(runID, actionID: id, reason: reason) }
        var localTarget = target
        let group = action["groups"].array!.first!.string!
        if id == "mac.clearScreenNetworkChoice" {
            let current = try await backend.snapshot(group: "mac.screenRoute.current", target: target)
            guard let subject = current.values["network"].string else { throw HelperError.unavailable }
            localTarget = .init(
                installation: target.installation, device: target.device, peerBinding: target.peerBinding,
                subject: subject)
        }
        let before =
            action["kind"].string == "setting" ? try await backend.snapshot(group: group, target: localTarget) : nil
        let change = ValidatedChange(actionID: id, value: args["value"], target: localTarget)
        let intended = try await backend.intended(change, before: before)
        let values = try Self.authorityValues(id, before: before, after: intended)
        let decision = try rules.authority.classify(action: id, before: values.0, after: values.1)
        let proposal = HelperProposal(
            id: UUID().uuidString.lowercased(), answerID: run.questionID, conversationID: conversationID,
            reason: "사용자 확인이 필요한 변경", change: change, expected: before, evidenceValid: true)
        if decision == .askEachTime {
            return try await denyLoopAction(runID, actionID: id, reason: "needsUser").setting(
                "proposal", HelperJSON.from(proposal))
        }
        guard decision == .automatic else { return try await denyLoopAction(runID, actionID: id, reason: "never") }
        let result: HelperJSON
        do { result = try await submit(proposal, intent: .auto, runID: runID) } catch let error as HelperError
            where [.cooldown, .userUndone, .autoSlotsExhausted, .conflict, .forbidden, .unavailable].contains(error)
        {
            return try await denyLoopAction(runID, actionID: id, reason: error.rawValue)
        }
        let finished = await store.run(runID)
        let restores =
            finished?.operations.filter { $0.kind == .restore && !run.receiptIDs.contains($0.operationID) }.map(
                \.receipt) ?? []
        let receipt = Self.loopReceipt(result)
        return .object([
            "ok": .bool(Self.resultGroup(receipt) == "done"), "receipt": receipt,
            "restore": .array(restores.map(Self.loopReceipt)),
            "observationIDs": .array(
                (finished?.observationIDs.filter { !run.observationIDs.contains($0) } ?? []).map(HelperJSON.string)),
        ])
    }

    private func denyLoopAction(_ runID: String, actionID: String, reason: String) async throws -> HelperJSON {
        let receipt = try await store.recordRunDeniedAction(runID, actionID: actionID, reason: reason)
        return .object(["ok": .bool(false), "reason": .string(reason), "receipt": receipt])
    }

    static func resultGroup(_ receipt: HelperJSON, state: String? = nil) -> String {
        let state = state ?? receipt["state"].string ?? ""
        let verification = receipt["verification"].string ?? ""
        if ["cancelledBeforeStart", "denied", "expired", "accepted", "prepared", "applying", "pending"].contains(state)
        {
            return "notDone"
        }
        if ["failed", "conflict"].contains(state) || verification == "failed" { return "failed" }
        if state == "unknown" || receipt["completion"].string == "unknown" || verification == "notVerified"
            || verification == "pending"
        {
            return "notVerified"
        }
        if state == "noOp" && receipt["completion"].string == "partial" { return "notDone" }
        return ["applied", "reverted", "noOp"].contains(state) ? "done" : "notDone"
    }

    static func loopReceipt(_ receipt: HelperJSON) -> HelperJSON {
        let verification = receipt["verification"].string
        return receipt.setting(
            "verification",
            verification == "unavailable"
                ? .string("notVerified") : verification == "timedOut" ? .string("failed") : receipt["verification"])
    }
    nonisolated static func independentUndoRecord(_ row: HelperJSON) -> HelperJSON {
        let peerKeys: Set<String> = [
            "peerRunID", "peerAdmission", "peerEpochs", "peerFinished", "peerTerminal", "peerObservedAfter",
            "peerObservationIDs", "cancelRequested", "unknownOutcome", "receipt",
        ]
        return .object((row.object ?? [:]).filter { !peerKeys.contains($0.key) })
    }

    private func verifyLoop(
        _ initial: HelperJSON, proposal: HelperProposal, action: HelperJSON, current: SettingBundle?, runID: String?,
        available: Bool
    ) async throws -> HelperJSON {
        var row = initial
        let recovery = rules.authority.recovery(action: proposal.change.actionID)!
        let check = recovery["verification"].string!
        if row["state"].string == "unknown" || row["state"].string == "conflict" {
            row = row.setting("verification", .string("unavailable"))
            try await store.recordChange(row)
            return row
        }
        var passed = false
        var verifiable = available
        var failure: String?
        if available {
            let end = clock.monotonic() + recovery["timeoutMs"].int!
            let watchConnection = current != nil && check == "connected30"
            repeat {
                let live = await backend.liveness(proposal.change.target)
                if row["errorCode"] != .null {
                    failure = "ownerError"
                    break
                }
                if current != nil, check != "setting", !watchConnection, !live.live {
                    failure = "connectionLost"
                    break
                }
                let actual =
                    current == nil
                    ? nil : try? await backend.snapshot(group: current!.groupID, target: proposal.change.target)
                let actualJSON = try actual.map(HelperJSON.from) ?? .null
                let settingMatches = current == nil || actualJSON == row["intendedAfter"]
                let observation = await backend.recoveryObservation(
                    check, change: proposal.change, operationID: row["operationID"].string!)
                if current != nil, check != "setting", !watchConnection,
                    !(await backend.liveness(proposal.change.target)).live
                {
                    failure = "connectionLost"
                    break
                }
                if observation.details != .null {
                    row = row.setting(
                        "verificationDetails",
                        observation.details.setting("settingSaved", .bool(settingMatches && current != nil)))
                }
                switch observation.state {
                case .failed(let reason): failure = reason
                case .notVerified: verifiable = false
                case .passed: passed = settingMatches
                case .pending: passed = false
                }
                if failure != nil || !verifiable || (passed && !watchConnection) { break }
                if clock.monotonic() >= end { break }
                try await clock.sleep(min(1000, max(0, end - clock.monotonic())))
            } while true
        }
        row = row.setting(
            "verification", .string(!verifiable ? "unavailable" : passed && failure == nil ? "passed" : "timedOut"))
        if verifiable && (!passed || failure != nil) {
            let live = await backend.liveness(proposal.change.target)
            let reason =
                failure
                ?? (row["errorCode"] != .null
                    ? "ownerError"
                    : !live.live ? "connectionLost" : check == "firstFrame15" ? "screenNotRecovered" : "timeout")
            row = row.setting("errorCode", .string(reason))
            try await store.recordChange(row)
            if recovery["failures"][reason].string == "restoreBefore", let current,
                let actual = try? await backend.snapshot(group: current.groupID, target: proposal.change.target),
                actual != current
            {
                do {
                    _ = try await restoreWithinLane(
                        row["operationID"].string!, expectedCurrent: actual, automatic: true,
                        operationID: UUID().uuidString.lowercased(), epochs: nil, runID: runID, loopRecovery: true)
                } catch let error as HelperError where error == .conflict || error == .unavailable {
                    row = row.setting("errorCode", .string(error.rawValue))
                }
            }
        }
        if let saved = await store.change(row["operationID"].string!), saved["undoneBy"] != .null {
            row = row.setting("undoneBy", saved["undoneBy"])
        }
        try await store.recordChange(row)
        return row
    }

    func recover() async throws {
        if recovered { return }
        try await acquire()
        if recovered {
            release()
            return
        }
        do {
            for var row in await store.changes() {
                if row["targetInstallationID"].string != store.installationID { continue }
                if row["peerRunID"] != .null, row["peerFinished"].bool != true {
                    let started = row["startedAtUtcMs"] != .null
                    if let before = try? row["before"].decoded(SettingBundle.self),
                        let target = try? row["target"].decoded(HelperTarget.self),
                        let actual = try? await backend.snapshot(group: before.groupID, target: target)
                    {
                        row = row.setting("observedAfter", try HelperJSON.from(actual))
                    }
                    row = row.setting("state", .string(started ? "unknown" : "cancelledBeforeStart")).setting(
                        "completion", .string(started ? "unknown" : "confirmed")
                    )
                    .setting("verification", .string(started ? "unavailable" : "notRequested")).setting(
                        "errorCode", .string("appRestart")
                    )
                    .setting("peerFinished", .bool(true)).setting("resultAtUtcMs", .string(String(clock.utc())))
                    try await store.recordChange(row)
                    continue
                }
                if ["prepared", "applying", "accepted"].contains(row["state"].string ?? "") {
                    if row["before"] == .null {
                        row = row.setting("state", .string(row["state"].string == "accepted" ? "failed" : "unknown"))
                    } else {
                        let before = try row["before"].decoded(SettingBundle.self)
                        let target = try row["target"].decoded(HelperTarget.self)
                        let actual = try? await backend.snapshot(group: before.groupID, target: target)
                        let value = try actual.map(HelperJSON.from) ?? .null
                        row = row.setting(
                            "state",
                            .string(
                                value == row["before"]
                                    ? "failed"
                                    : value == row["intendedAfter"]
                                        ? (["undo", "autoUndo"].contains(row["mode"].string ?? "")
                                            ? "reverted" : "applied") : "unknown")
                        ).setting("observedAfter", value)
                    }
                    row = row.setting(
                        "completion",
                        .string(["applied", "reverted"].contains(row["state"].string ?? "") ? "confirmed" : "unknown")
                    ).setting("resultAtUtcMs", .string(String(clock.utc())))
                    if row["state"].string == "applied",
                        let check = try rules.action(row["actionID"].string!)["check"].string
                    {
                        row = row.setting("verification", .string("pending"))
                        scheduleVerification(
                            row["operationID"].string!, check: check,
                            target: try row["target"].decoded(HelperTarget.self))
                    }
                    try await store.recordChange(row)
                }
                if row["state"].string == "failed", row["rollback"].object != nil {
                    row = row.setting("rollback", row["rollback"].setting("state", .string("cancelled")))
                    try await store.recordChange(row)
                }
                try await markRestored(row)
            }
            recovered = true
        } catch {
            release()
            throw error
        }
        release()
        try await reconcileWatches()
    }
    private func arm(_ row: HelperJSON) {
        guard row["rollback"]["state"].string == "armed", let id = row["operationID"].string else { return }
        let remaining = remaining(row)
        watches[id]?.cancel()
        watches[id] = Task { [clock] in
            do {
                try await clock.sleep((0...45000).contains(remaining) ? remaining : 0)
                try await self.evaluateRollback(id)
            } catch {}
        }
    }
    func evaluateRollback(_ id: String) async throws {
        try await acquire()
        defer { release() }
        guard var row = await store.change(id), row["rollback"]["state"].string == "armed" else { return }
        guard !(1...45000).contains(remaining(row)) else { return }
        let target = try row["target"].decoded(HelperTarget.self)
        let live = await backend.liveness(target)
        let state: String
        if live.binding != target.peerBinding || !live.intended {
            state = "cancelled"
        } else if live.live {
            state = "recovered"
        } else if let observed = try? row["observedAfter"].decoded(SettingBundle.self) {
            do {
                let result = try await restoreWithinLane(
                    id, expectedCurrent: observed, automatic: true, operationID: UUID().uuidString.lowercased(),
                    epochs: nil)
                state = result["state"].string == "reverted" ? "undone" : "conflict"
            } catch { state = "conflict" }
        } else {
            state = "conflict"
        }
        row = await store.change(id) ?? row
        guard row["rollback"]["state"].string == "armed" else { return }
        row = row.setting("rollback", row["rollback"].setting("state", .string(state)))
        try await store.recordChange(row)
        await changed?(receipt(row))
    }
    private func scheduleVerification(_ id: String, check: String, target: HelperTarget) {
        Task { [clock] in
            let seconds = check.hasSuffix("30") ? 30 : check.hasSuffix("20") ? 20 : 15
            let end = clock.monotonic() + Int64(seconds * 1000)
            var passed = false
            repeat {
                if await backend.verify(check, target: target) {
                    passed = true
                    break
                }
                do { try await clock.sleep(1000) } catch { return }
            } while clock.monotonic() < end
            if var row = await store.change(id) {
                row = row.setting("verification", .string(passed ? "passed" : "timedOut"))
                try? await store.recordChange(row)
                await changed?(receipt(row))
            }
        }
    }
    nonisolated func receipt(_ row: HelperJSON) -> OperationReceipt {
        let result = HelperJSON.object([
            "operationID": row["operationID"], "state": row["state"], "completion": row["completion"],
            "verification": row["verification"], "actionID": row["actionID"],
            "observedAfter": row["observedAfter"],
            "undoAvailable": .bool(
                row["undoneBy"] == .null && row["before"] != .null && row["observedAfter"] != .null
                    && ["applied", "unknown"].contains(row["state"].string ?? "")),
            "rollbackState": row["rollback"]["state"], "resultAtUtcMs": row["resultAtUtcMs"],
            "errorCode": row["errorCode"],
        ])
        return row["verificationDetails"] == .null
            ? result : result.setting("verificationDetails", row["verificationDetails"])
    }
}
