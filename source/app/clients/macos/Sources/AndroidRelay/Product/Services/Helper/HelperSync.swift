import AndroidRelayCore
import Foundation

struct HelperPeer: Sendable {
    let installation: String, target: HelperTarget
    var minor: Int = 0
    func matches(_ change: HelperJSON) -> Bool {
        installation == change["targetInstallationID"].string && target.peerBinding == change["peerBinding"].string
    }
}
actor HelperSync {
    typealias Send = @Sendable (HelperWireRequest) async throws -> HelperWireReply
    private let store: HelperStore, rules: HelperRules, actions: HelperActions, backend: any HelperActionBackend,
        collectLocal: @Sendable (HelperInvocation, Int64, Int64) async throws -> HelperContext, clock: HelperClock
    private let localTarget: @Sendable () async throws -> HelperTarget
    private let peer: @Sendable () async -> HelperPeer?
    private let send: Send
    private let plan: HelperMacChatGPTProvider?
    private var inferenceHandler:
        (@Sendable (String, HelperJSON, String, Int, @escaping @Sendable () -> Bool) async throws -> HelperJSON)?
    private var inferenceTask: @Sendable () async -> Task<Void, Never>? = { nil }
    func setInference(
        task: @escaping @Sendable () async -> Task<Void, Never>? = { nil },
        _ handler:
            @escaping @Sendable (String, HelperJSON, String, Int, @escaping @Sendable () -> Bool) async throws ->
            HelperJSON
    ) {
        inferenceHandler = handler
        inferenceTask = task
    }
    func currentPeer() async -> HelperPeer? { await peer() }
    private var exchanging: Task<Bool, Never>?
    private var settledMonths = Set<String>()
    private var queued = Set<String>()
    private var peerQueued = [String: Task<Void, Never>]()
    private var peerAdmissions = [String: (body: HelperJSON, sender: String, task: Task<HelperJSON, Error>)]()
    private var lastPeerContext: HelperJSON?
    private var lastPeerBinding: String?
    init(
        store: HelperStore, rules: HelperRules, actions: HelperActions, backend: any HelperActionBackend,
        collectLocal: @escaping @Sendable (HelperInvocation, Int64, Int64) async throws -> HelperContext,
        clock: HelperClock = .init(), localTarget: @escaping @Sendable () async throws -> HelperTarget,
        peer: @escaping @Sendable () async -> HelperPeer?, send: @escaping Send,
        plan: HelperMacChatGPTProvider? = nil
    ) {
        self.store = store
        self.rules = rules
        self.actions = actions
        self.backend = backend
        self.collectLocal = collectLocal
        self.clock = clock
        self.localTarget = localTarget
        self.peer = peer
        self.send = send
        self.plan = plan
    }
    @discardableResult func learnPeer(installation: String, binding: String) async throws -> Bool {
        guard !binding.isEmpty, binding == (try await localTarget()).peerBinding, UUID(uuidString: installation) != nil
        else { return false }
        guard await store.peerInstallation(binding: binding) != installation else { return false }
        try await store.learnPeer(installation: installation, binding: binding)
        lastPeerContext = nil
        lastPeerBinding = nil
        return true
    }
    static func expectation(_ bundle: SettingBundle, target: HelperTarget) throws -> HelperJSON {
        .object([
            "groupID": .string(bundle.groupID), "sha256": .string(try HelperRules.digest(bundle.values)),
            "subjectHash": try target.subject.map { .string(try HelperRules.digest(.string($0))) } ?? .null,
        ])
    }
    static func observation(_ bundle: SettingBundle, target: HelperTarget, known: [String: String] = [:]) throws
        -> HelperJSON
    {
        var redactor = HelperRedactor(source: bundle.groupID.hasPrefix("mac.") ? "맥" : "폰")
        var literals = known
        if let subject = target.subject { literals[subject] = "Wi-Fi" }
        for choice in bundle.values["choices"].array ?? [] {
            if let key = choice["network"].string { literals[key] = "Wi-Fi" }
        }
        return .object([
            "schemaVersion": .int(1), "groupID": .string(bundle.groupID),
            "redactedValues": redactor.redact(bundle.values, known: literals),
            "expectation": try expectation(bundle, target: target),
        ])
    }
    static func stateExpectation(_ payload: HelperJSON) throws -> HelperJSON {
        let state = HelperWire.selectedState(payload)
        let fields = ["source", "peerLive", "connectionIntended", "pausedUntilUtcMs", "offUntilUtcMs", "permissions"]
        let before = HelperJSON.object(Dictionary(uniqueKeysWithValues: fields.map { ($0, state[$0]) }))
        return .object([
            "groupID": .string("state"), "sha256": .string(try HelperRules.digest(before)), "subjectHash": .null,
        ])
    }
    private func localStateExpectation(_ target: HelperTarget) async throws -> HelperJSON {
        let now = clock.utc()
        let invocation = HelperInvocation(
            screenID: "peer", trigger: "helperSettings", atUtcMs: String(now), target: target)
        return try Self.stateExpectation(await collectLocal(invocation, now, now).payload)
    }
    private func wireReceipt(_ row: HelperJSON, v3: Bool = false) async throws -> HelperJSON {
        let base = await actions.receipt(row)
        var receipt = HelperJSON.object((base.object ?? [:]).filter { $0.key != "verificationDetails" })
        let observedAfter =
            v3 && row.object?["peerObservedAfter"] != nil ? row["peerObservedAfter"] : row["observedAfter"]
        receipt = receipt.setting("observedAfter", .null)
        if observedAfter != .null {
            receipt = receipt.setting(
                "observedAfter",
                try Self.observation(
                    observedAfter.decoded(SettingBundle.self), target: row["target"].decoded(HelperTarget.self)))
        }
        if v3 {
            let restoring = await store.changes().filter {
                $0["undoOf"] == row["operationID"] && $0["mode"].string == "autoUndo"
            }
            var restores = [HelperJSON]()
            for restore in restoring { restores.append(try await wireReceipt(restore)) }
            if row["peerFinished"].bool != true
                && !["accepted", "prepared", "refusedBeforeStart", "cancelledBeforeStart", "needsUser"].contains(
                    receipt["state"].string ?? "")
            {
                receipt = receipt.setting("state", .string("applying")).setting("completion", .null).setting(
                    "verification", .string("pending")
                ).setting("resultAtUtcMs", .null)
            }
            let reasons: Set<String> = [
                "ownerError", "connectionLost", "screenNotRecovered", "timeout", "conflict", "unavailable",
                "appRestart",
            ]
            receipt = receipt.setting("schemaVersion", .int(3)).setting("runID", row["peerRunID"])
                .setting("restore", .array(restores)).setting(
                    "observationIDs", row["peerObservationIDs"].array.map(HelperJSON.array) ?? .array([])
                )
                .setting(
                    "verificationReason", reasons.contains(row["errorCode"].string ?? "") ? row["errorCode"] : .null
                )
                .setting(
                    "cancellationAcknowledged", .bool(await store.peerCancellation(row["operationID"].string!) != nil))
            try HelperWire.receiptV3(receipt)
        } else {
            try HelperWire.receipt(receipt)
        }
        return receipt
    }
    func receive(_ request: HelperWireRequest, authorized: @escaping @Sendable () -> Bool) async throws
        -> HelperWireReply
    {
        let v = request.value
        let result: HelperJSON
        do {
            guard authorized(), v["recipient"].string == store.installationID else { throw HelperError.wrongPeer }
            if v["kind"].string == "apply", v["body"]["operation"].string == "submitV3" {
                let id = v["body"]["operationID"].string!
                if let pending = peerAdmissions[id] {
                    guard pending.body == v["body"], pending.sender == v["sender"].string else {
                        throw HelperError.conflict
                    }
                    result = try await pending.task.value
                } else {
                    let receivedAt = clock.monotonic()
                    let task = Task {
                        do {
                            return try await self.receiveBody(v, authorized: authorized, receivedAt: receivedAt)
                        } catch is CancellationError {
                            if let cancelled = await store.peerCancellation(id), cancelled["sender"] == v["sender"],
                                cancelled["runID"] == v["body"]["runID"], cancelled["actionID"] == v["body"]["actionID"]
                            {
                                return try notStartedPeerReceipt(v["body"], code: .cancelled, acknowledged: true)
                            }
                            throw CancellationError()
                        }
                    }
                    peerAdmissions[id] = (v["body"], v["sender"].string!, task)
                    defer { peerAdmissions.removeValue(forKey: id) }
                    result = try await withTaskCancellationHandler(
                        operation: { try await task.value }, onCancel: { task.cancel() })
                }
            } else {
                result = try await receiveBody(v, authorized: authorized, receivedAt: clock.monotonic())
            }
            guard authorized() else { throw HelperError.wrongPeer }
        } catch {
            let local = HelperFailureClassification.unexpected(error, eventType: "peerRequest").code
            let code: HelperError = local == .responseTooLarge ? .tooLarge : local
            let allowed: Set<HelperError> = [
                .unsupported, .invalid, .tooLarge, .wrongPeer, .busy, .storeError, .notFound,
            ]
            let routeDetail = (error as? HelperRouteFailure)?.detail ?? .null
            let detailKeys = Set(routeDetail.object?.keys.map { $0 } ?? [])
            let legacyInferenceDetail = detailKeys == Set(["attemptsUsed", "reason"])
            let webSearchRejection =
                routeDetail["reason"].string == HelperHostedWebSearch.rejectionReason
                && [.requestInvalid, .forbidden].contains(code)
            let detail =
                ((v["minor"].int ?? 0) >= 2
                    || (v["minor"].int == 1 && webSearchRejection && routeDetail["attemptsUsed"].int == 0))
                    && HelperWire.inferenceKinds.contains(v["kind"].string ?? "") && legacyInferenceDetail
                ? routeDetail : .null
            return try HelperWireReply(
                .object([
                    "protocol": .int(1), "minor": v["minor"], "requestID": v["requestID"],
                    "sender": .string(store.installationID), "ok": .bool(false),
                    "error": .string(Self.peerWireCode(code, minor: Int(v["minor"].int ?? 0), allowed: allowed)),
                    "body": detail,
                ]))
        }
        return try HelperWireReply(
            .object([
                "protocol": .int(1), "minor": v["minor"], "requestID": v["requestID"],
                "sender": .string(store.installationID), "ok": .bool(true), "error": .null, "body": result,
            ]))
    }
    private func receiveBody(_ v: HelperJSON, authorized: @escaping @Sendable () -> Bool, receivedAt: Int64)
        async throws -> HelperJSON
    {
        let target = try await localTarget()
        guard let remote = await peer(), v["sender"].string == remote.installation else { throw HelperError.wrongPeer }
        guard (v["minor"].int ?? 0) <= remote.minor else { throw HelperError.unsupported }
        switch v["kind"].string {
        case "inference", "inferenceResult", "inferenceCancel":
            guard let inferenceHandler else { throw HelperError.unsupported }
            return try await inferenceHandler(
                v["kind"].string!, v["body"], remote.installation, Int(v["minor"].int!), authorized)
        case "sync": return try await receivePage(v["body"], sender: remote.installation, minor: Int(v["minor"].int!))
        case "context": return try await contextReply(v["body"], target: target, minor: Int(v["minor"].int!))
        case "apply":
            return try await receiveApply(
                v["body"], sender: remote.installation, target: target, receivedAt: receivedAt)
        default: throw HelperError.unsupported
        }
    }
    private func ack(issuer: String, month: String, sequence: Int64) -> HelperJSON {
        .object(["issuer": .string(issuer), "month": .string(month), "sequence": .string(String(sequence))])
    }
    private func importPage(_ rows: [HelperJSON], sender: String, month: String, minor: Int) async throws -> Int64 {
        let ordered = rows.compactMap { $0["sequence"].uint }
        guard ordered == ordered.sorted(), Set(ordered).count == ordered.count else { throw HelperError.invalid }
        try await store.merge(rows, issuer: sender, month: month)
        let cursor = max(
            await store.cursor(issuer: sender, month: month, direction: "received", minor: minor), ordered.last ?? 0)
        try await store.acknowledge(issuer: sender, month: month, sequence: cursor, direction: "received", minor: minor)
        return cursor
    }
    private func receivePage(_ b: HelperJSON, sender: String, minor: Int) async throws -> HelperJSON {
        if minor >= 1 { try await plan?.learnPeerRegistration(b["registration"].object?.compactMapValues(\.string)) }
        let month = b["wantMonth"].string!
        let rows = b["ledger"].array!
        try await store.mergeSettings(b["settings"])
        let received = try await importPage(rows, sender: sender, month: month, minor: minor)
        let acknowledgment = b["receivedThrough"]
        if acknowledgment != .null {
            guard acknowledgment["issuer"].string == store.installationID, acknowledgment["month"].string == month
            else { throw HelperError.invalid }
            try await store.acknowledge(
                issuer: sender, month: month, sequence: acknowledgment["sequence"].uint!, direction: "sent",
                minor: minor)
        }
        let page = await store.page(month: month, after: b["wantAfter"].uint!, minor: minor)
        let next = page.last?["sequence"].uint ?? b["wantAfter"].uint!
        var operations = [HelperJSON]()
        for id in b["wantOperations"].array! {
            if let row = await store.change(id.string!), row["originInstallationID"].string == sender,
                row["peerRunID"] == .null
            {
                operations.append(try await wireReceipt(row))
            }
        }
        var result = HelperJSON.object([
            "ruleVersion": .int(1), "settings": await store.sharedSettings(minor: minor), "ledger": .array(page),
            "receivedThrough": ack(issuer: sender, month: month, sequence: received),
            "nextAfter": .string(String(next)),
            "more": .bool(!(await store.page(month: month, after: next, limit: 1, minor: minor)).isEmpty),
            "operations": .array(operations),
        ])
        if minor >= 1, let registration = await plan?.registration() {
            result = result.setting("registration", .object(registration.mapValues(HelperJSON.string)))
        }
        return result
    }
    private func contextReply(_ b: HelperJSON, target: HelperTarget, minor: Int) async throws -> HelperJSON {
        let start = b["windowStartUtcMs"].uint!
        let end = b["windowEndUtcMs"].uint!
        let maximum = Int(b["maxEvents"].int!)
        let invocation = HelperInvocation(
            screenID: "peer", trigger: maximum == 0 ? "helperSettings" : "helperContext", atUtcMs: String(clock.utc()),
            target: target)
        let c = try await collectLocal(invocation, start, end)
        var redactor = HelperRedactor()
        let events = (c.payload["events"].array ?? []).filter { HelperDiagnosticSnapshot.overlaps($0, start...end) }
        let observations = try b["groups"].array!.flatMap { group -> [HelperJSON] in
            guard let bundle = c.bundles[group.string!] else { return [] }
            var values = [try Self.observation(bundle, target: target, known: c.knownLiterals)]
            if let entry = c.bundles[group.string! + ".current"] {
                values.append(
                    try Self.observation(
                        entry,
                        target: .init(
                            installation: target.installation, device: target.device, peerBinding: target.peerBinding,
                            subject: entry.values["network"].string), known: c.knownLiterals))
            }
            return values
        }
        let owner = c.payload["header"]["source"].string
        let supported = rules.actions.filter { $0["owner"].string == owner }.compactMap { $0["id"].string }.sorted()
        let changes: [HelperJSON] =
            maximum == 0
            ? []
            : await store.changes().filter {
                $0["peerRunID"] == .null && ($0["acceptedAtUtcMs"].uint ?? 0) >= clock.utc() - 86_400_000
            }.prefix(24).map { row in
                HelperJSON.object([
                    "operationID": row["operationID"], "actionID": row["actionID"],
                    "startedAtUtcMs": row["startedAtUtcMs"], "state": row["state"], "verification": row["verification"],
                ])
            }
        let projected = events.suffix(maximum).map { row in
            HelperJSON.object(
                Dictionary(
                    uniqueKeysWithValues: [
                        "id", "source", "segment", "code", "firstUtcMs", "lastUtcMs", "count", "timeQuality",
                    ].map { ($0, row[$0]) }))
        }
        var result = HelperJSON.object([
            "ruleVersion": .int(1), "installation": .string(store.installationID),
            "appVersion": c.payload["header"]["appVersion"], "observedAtUtcMs": .string(String(clock.utc())),
            "available": .bool(true), "ageMs": .string("0"),
            "state": redactor.redact(HelperWire.selectedState(c.payload), known: c.knownLiterals),
            "settings": .array(observations), "events": .array(Array(projected)),
            "coverage": c.payload["coverage"].setting("requestedStart", b["windowStartUtcMs"]).setting(
                "requestedEnd", b["windowEndUtcMs"]
            ).setting("truncated", .bool(events.count > maximum || c.payload["coverage"]["truncated"].bool == true)),
            "supportedActions": .array(supported.map(HelperJSON.string)), "recentChanges": .array(Array(changes)),
        ])
        if minor >= 2 {
            let authority = await store.localAuthority()
            result = result.setting(
                "peerAuthority",
                .object([
                    "fullAuthority": .bool(authority.effectiveMode == .fullAuthority),
                    "authorityEpoch": .int(authority.epochs.authorityEpoch),
                    "stateDigest": try Self.stateExpectation(c.payload)["sha256"],
                ]))
        }
        return result
    }
    private func receiveApply(_ b: HelperJSON, sender: String, target initialTarget: HelperTarget, receivedAt: Int64)
        async throws -> HelperJSON
    {
        if ["submitV3", "cancelV3", "statusV3"].contains(b["operation"].string ?? "") {
            return try await receivePeerApply(b, sender: sender, target: initialTarget, receivedAt: receivedAt)
        }
        try await actions.recover()
        var target = initialTarget
        let id = b["operationID"].string!
        if let previous = await store.change(id) {
            guard previous["originInstallationID"].string == sender else { throw HelperError.wrongPeer }
            if b["operation"].string != "status", previous["wireRequest"] != b { throw HelperError.invalid }
            return try await wireReceipt(previous)
        }
        guard b["operation"].string != "status" else { throw HelperError.notFound }
        let proposal: HelperProposal?
        let expected: SettingBundle?
        let action: HelperJSON
        if b["operation"].string == "submit" {
            action = try rules.action(b["actionID"].string!)
            guard action["owner"].string == "mac" else { throw HelperError.unsupported }
            try rules.validate(action: b["actionID"].string!, value: b["value"])
            if action["kind"].string == "setting" {
                let group = action["groups"].array!.first!.string!
                let clear = action["id"].string == "mac.clearScreenNetworkChoice"
                expected = try await backend.snapshot(group: clear ? group + ".current" : group, target: target)
                if clear {
                    target = HelperTarget(
                        installation: target.installation, device: target.device, peerBinding: target.peerBinding,
                        subject: expected!.values["network"].string)
                }
                guard try Self.expectation(expected!, target: target) == b["expectedBefore"] else {
                    throw HelperError.conflict
                }
            } else {
                guard b["expectedBefore"] == .null else { throw HelperError.invalid }
                expected = nil
            }
            proposal = HelperProposal(
                id: b["proposalID"].string!, answerID: b["answerID"].string!,
                conversationID: b["conversationID"].string!, reason: "",
                change: .init(actionID: b["actionID"].string!, value: b["value"], target: target), expected: expected,
                evidenceValid: true)
        } else {
            guard let old = await store.change(b["undoOf"].string!), old["originInstallationID"].string == sender,
                old["before"] != .null
            else { throw HelperError.notFound }
            target = try old["target"].decoded(HelperTarget.self)
            action = try rules.action(old["actionID"].string!)
            expected = try await backend.snapshot(group: old["before"]["groupID"].string!, target: target)
            guard try Self.expectation(expected!, target: target) == b["expectedCurrent"] else {
                throw HelperError.conflict
            }
            proposal = nil
        }
        let row = HelperJSON.object([
            "v": .int(1), "operationID": .string(id), "originInstallationID": .string(sender),
            "targetInstallationID": .string(store.installationID), "peerBinding": .string(target.peerBinding),
            "target": try HelperJSON.from(target), "request": try proposal.map(HelperJSON.from) ?? b, "wireRequest": b,
            "conversationID": b["conversationID"], "answerID": b["answerID"], "proposalID": b["proposalID"],
            "mode": b["mode"].string.map(HelperJSON.string) ?? .string("undo"), "autoSlot": b["autoSlot"],
            "actionID": action["id"], "canonicalGroups": action["groups"], "value": b["value"],
            "before": try expected.map(HelperJSON.from) ?? .null, "intendedAfter": .null, "observedAfter": .null,
            "state": .string("accepted"), "completion": .null, "verification": .string("notRequested"),
            "acceptedAtUtcMs": .string(String(clock.utc())), "startedAtUtcMs": .null, "appliedAtUtcMs": .null,
            "resultAtUtcMs": .null, "rollback": .null, "undoOf": b["undoOf"], "errorCode": .null,
        ])
        let accepted = try await store.acceptChange(row)
        if queued.insert(id).inserted {
            Task {
                do {
                    if let proposal {
                        _ = try await actions.submit(
                            proposal, intent: HelperApplyIntent(rawValue: b["mode"].string!)!, operationID: id,
                            origin: sender, slot: b["autoSlot"].int.map(Int.init), accepted: true)
                    } else {
                        _ = try await actions.revert(b["undoOf"].string!, expectedCurrent: expected!, operationID: id)
                    }
                } catch {
                    if let current = await store.change(id),
                        ["accepted", "prepared"].contains(current["state"].string ?? "")
                    {
                        try? await store.recordChange(
                            accepted.setting(
                                "state", .string(error as? HelperError == .conflict ? "conflict" : "failed")
                            )
                            .setting("errorCode", .string((error as? HelperError)?.rawValue ?? "unavailable")).setting(
                                "resultAtUtcMs", .string(String(clock.utc()))))
                    }
                }
                queued.remove(id)
            }
        }
        return try await wireReceipt(accepted)
    }
    private func notStartedPeerReceipt(_ b: HelperJSON, code: HelperError, acknowledged: Bool = false) throws
        -> HelperJSON
    {
        let receipt = HelperJSON.object([
            "schemaVersion": .int(3), "operationID": b["operationID"], "runID": b["runID"], "actionID": b["actionID"],
            "state": .string(code == .cancelled ? "cancelledBeforeStart" : "refusedBeforeStart"),
            "completion": .string("confirmed"), "verification": .string("notRequested"),
            "observedAfter": .null, "undoAvailable": .bool(false), "rollbackState": .null,
            "resultAtUtcMs": .string(String(clock.utc())), "errorCode": .string(code.rawValue),
            "restore": .array([]), "observationIDs": .array([]), "verificationReason": .null,
            "cancellationAcknowledged": .bool(acknowledged),
        ])
        try HelperWire.receiptV3(receipt)
        return receipt
    }
    private func receivePeerApply(
        _ b: HelperJSON, sender: String, target initialTarget: HelperTarget, receivedAt: Int64
    ) async throws -> HelperJSON {
        let id = b["operationID"].string!
        let runID = b["runID"].string!
        let actionID = b["actionID"].string!
        let previous = await store.change(id)
        if let previous {
            guard previous["originInstallationID"].string == sender, previous["peerRunID"].string == runID,
                previous["actionID"].string == actionID, previous["peerBinding"].string == initialTarget.peerBinding
            else { throw HelperError.wrongPeer }
            if b["operation"].string == "submitV3", previous["wireRequest"] != b { throw HelperError.conflict }
        }
        if b["operation"].string == "cancelV3" {
            try await store.cancelPeerAdmission(
                operationID: id, runID: runID, actionID: actionID, sender: sender, binding: initialTarget.peerBinding)
            peerAdmissions[id]?.task.cancel()
            peerQueued[id]?.cancel()
            if let row = await store.change(id) { return try await wireReceipt(row, v3: true) }
            return try notStartedPeerReceipt(b, code: .cancelled, acknowledged: true)
        }
        if let previous { return try await wireReceipt(previous, v3: true) }
        if b["operation"].string == "submitV3" {
            try await store.registerPeerAdmission(operationID: id, admission: b, receivedAtMonotonicMs: receivedAt)
        }
        if let cancelled = await store.peerCancellation(id) {
            guard cancelled["sender"].string == sender, cancelled["runID"].string == runID,
                cancelled["actionID"].string == actionID, cancelled["binding"].string == initialTarget.peerBinding
            else { throw HelperError.wrongPeer }
            if let current = await store.change(id) { return try await wireReceipt(current, v3: true) }
            return try notStartedPeerReceipt(b, code: .cancelled, acknowledged: true)
        }
        guard b["operation"].string == "submitV3" else { throw HelperError.notFound }
        do {
            let action = try rules.action(actionID)
            try rules.validate(action: actionID, value: b["value"])
            try await actions.recover()
            let epochs = await store.localAuthority().epochs
            try await store.checkPeerAdmission(operationID: id, admission: b, epochs: epochs)
            guard action["owner"].string == "mac", rules.authority.recovery(action: actionID) != nil else {
                throw HelperError.forbidden
            }
            var target = initialTarget
            let before: SettingBundle?
            if action["kind"].string == "setting" {
                let group = action["groups"].array!.first!.string!
                let clear = actionID == "mac.clearScreenNetworkChoice"
                before = try await backend.snapshot(group: clear ? group + ".current" : group, target: target)
                try Task.checkCancellation()
                if clear {
                    target = .init(
                        installation: target.installation, device: target.device, peerBinding: target.peerBinding,
                        subject: before!.values["network"].string)
                }
                guard try Self.expectation(before!, target: target) == b["expectedBefore"] else {
                    throw HelperError.conflict
                }
            } else {
                before = nil
                let observed = try await localStateExpectation(target)
                try Task.checkCancellation()
                guard observed == b["expectedBefore"] else { throw HelperError.conflict }
            }
            let change = ValidatedChange(actionID: actionID, value: b["value"], target: target)
            let intended = try await backend.intended(change, before: before)
            let values = try HelperActions.authorityValues(actionID, before: before, after: intended)
            let decision = try rules.authority.classify(action: actionID, before: values.0, after: values.1)
            guard decision != .never else { throw HelperError.forbidden }
            let proposal = HelperProposal(
                id: id, answerID: b["questionID"].string!, conversationID: b["conversationID"].string!, reason: "",
                change: change, expected: before, evidenceValid: true)
            let needsUser = decision == .askEachTime
            let row = HelperJSON.object([
                "v": .int(1), "operationID": .string(id), "originInstallationID": .string(sender),
                "targetInstallationID": .string(store.installationID), "peerBinding": .string(target.peerBinding),
                "target": try HelperJSON.from(target), "request": try HelperJSON.from(proposal), "wireRequest": b,
                "conversationID": b["conversationID"], "answerID": b["questionID"], "proposalID": .string(id),
                "mode": .string("auto"), "autoSlot": .null, "actionID": action["id"],
                "canonicalGroups": action["groups"], "value": b["value"],
                "before": try before.map(HelperJSON.from) ?? .null,
                "intendedAfter": try intended.map(HelperJSON.from) ?? .null, "observedAfter": .null,
                "state": .string(needsUser ? "needsUser" : "accepted"),
                "completion": needsUser ? .string("confirmed") : .null, "verification": .string("notRequested"),
                "acceptedAtUtcMs": .string(String(clock.utc())), "startedAtUtcMs": .null, "appliedAtUtcMs": .null,
                "resultAtUtcMs": needsUser ? .string(String(clock.utc())) : .null, "rollback": .null, "undoOf": .null,
                "errorCode": needsUser ? .string("needsUser") : .null,
                "peerRunID": b["runID"], "peerAdmission": b, "peerEpochs": try HelperJSON.from(epochs),
                "peerFinished": .bool(needsUser),
            ])
            let accepted = try await store.acceptPeerChange(row, admission: b, epochs: epochs)
            if !needsUser, peerQueued[id] == nil {
                let target = target
                peerQueued[id] = Task {
                    do {
                        _ = try await actions.submit(
                            proposal, intent: .auto, operationID: id, origin: sender, accepted: true, peerAdmission: b,
                            peerEpochs: epochs,
                            peerState: { try await self.localStateExpectation(target) })
                    } catch {
                        let code =
                            error is CancellationError ? HelperError.cancelled : (error as? HelperError ?? .unavailable)
                        if let current = try? await store.finishPeerAdmission(operationID: id, code: code),
                            current["peerFinished"].bool != true
                        {
                            let failed = current.setting("state", .string("unknown")).setting(
                                "completion", .string("unknown")
                            ).setting("verification", .string("unavailable")).setting("peerFinished", .bool(true))
                                .setting("errorCode", .string(code.rawValue)).setting(
                                    "resultAtUtcMs", .string(String(clock.utc())))
                            try? await store.recordChange(failed)
                        }
                    }
                    peerQueued.removeValue(forKey: id)
                }
            }
            return try await wireReceipt(accepted, v3: true)
        } catch {
            let code = error is CancellationError ? HelperError.cancelled : (error as? HelperError ?? .unavailable)
            guard ![HelperError.invalid, .wrongPeer].contains(code) else { throw error }
            if let current = await store.change(id) { return try await wireReceipt(current, v3: true) }
            return try notStartedPeerReceipt(b, code: code, acknowledged: await store.peerCancellation(id) != nil)
        }
    }
    private func reply(kind: String, body: HelperJSON, to peer: HelperPeer) async throws -> HelperJSON {
        if HelperWire.inferenceKinds.contains(kind), peer.minor < 1 { throw HelperError.unsupported }
        let id = UUID().uuidString.lowercased()
        let request = try HelperWireRequest(
            .object([
                "protocol": .int(1), "minor": .int(Int64(peer.minor)), "requestID": .string(id),
                "sender": .string(store.installationID), "recipient": .string(peer.installation), "kind": .string(kind),
                "body": body,
            ]))
        let reply = try await send(request).value
        guard reply["requestID"].string == id, reply["sender"].string == peer.installation,
            reply["minor"].int == Int64(peer.minor)
        else { throw HelperError.wrongPeer }
        return reply
    }
    func request(kind: String, body: HelperJSON, change: HelperJSON? = nil) async throws -> HelperJSON {
        guard let peer = await peer() else { throw HelperError.unavailable }
        if let change, !peer.matches(change) { throw HelperError.wrongPeer }
        let reply = try await reply(kind: kind, body: body, to: peer)
        guard reply["ok"].bool == true else {
            let code = HelperError(rawValue: reply["error"].string ?? "") ?? .unexpectedLocalFailure
            if reply["body"] != .null { throw HelperRouteFailure(code: code, detail: reply["body"]) }
            throw code
        }
        return reply["body"]
    }
    static func peerWireCode(
        _ code: HelperError, minor: Int,
        allowed: Set<HelperError> = [.unsupported, .invalid, .tooLarge, .wrongPeer, .busy, .storeError, .notFound]
    ) -> String {
        if minor >= 1 || allowed.contains(code) { return code.rawValue }
        return code == .protocolMismatch ? HelperError.invalid.rawValue : HelperError.storeError.rawValue
    }
    func exchange(onDeferredCompletion: @escaping @Sendable () async -> Void = {}) async -> Bool {
        let active = await inferenceTask()
        let work: Task<Bool, Never>
        if let exchanging {
            work = exchanging
        } else {
            work = Task {
                if let active {
                    await active.value
                    while let next = await inferenceTask() { await next.value }
                }
                let result = await self.performExchange()
                await store.noteExchangeResult(result)
                exchanging = nil
                if active != nil { await onDeferredCompletion() }
                return result
            }
            exchanging = work
        }
        if active != nil { return await store.exchangeCompleted() }
        return await work.value
    }
    func settleExchange() async { _ = await exchanging?.value }
    private func performExchange() async -> Bool {
        guard let remote = await peer() else { return false }
        do {
            let current = HelperClock.month(clock.utc())
            let open = await store.openReservationMonths(issuer: remote.installation)
            var months = [String]()
            for month in Set(await store.months() + [current]).sorted(by: {
                $0 == current || ($1 != current && $0 > $1)
            }) {
                if month != current, !open.contains(month), settledMonths.contains(settledMonthKey(remote, month)),
                    await store.page(
                        month: month,
                        after: store.cursor(
                            issuer: remote.installation, month: month, direction: "sent", minor: remote.minor),
                        limit: 1, minor: remote.minor
                    ).isEmpty
                {
                    continue
                }
                months.append(month)
            }
            for month in months {
                var sent = await store.cursor(
                    issuer: remote.installation, month: month, direction: "sent", minor: remote.minor)
                var received = await store.cursor(
                    issuer: remote.installation, month: month, direction: "received", minor: remote.minor)
                var confirmCursor = true
                while true {
                    let page = confirmCursor ? [] : await store.page(month: month, after: sent, minor: remote.minor)
                    let last = page.last?["sequence"].uint ?? sent
                    let more = !(await store.page(month: month, after: last, limit: 1, minor: remote.minor)).isEmpty
                    let waiting = await store.changes().filter {
                        $0["peerRunID"] == .null && $0["originInstallationID"].string == store.installationID
                            && $0["targetInstallationID"].string == remote.installation
                            && (["accepted", "prepared", "applying", "unknown"].contains($0["state"].string ?? "")
                                || $0["verification"].string == "pending"
                                || $0["receipt"]["rollbackState"].string == "armed")
                    }
                    var body = HelperJSON.object([
                        "ruleVersion": .int(1), "settings": await store.sharedSettings(minor: remote.minor),
                        "ledger": .array(page), "more": .bool(more),
                        "receivedThrough": ack(issuer: remote.installation, month: month, sequence: received),
                        "wantMonth": .string(month), "wantAfter": .string(String(received)),
                        "wantOperations": .array(Array(waiting.prefix(16)).map { $0["operationID"] }),
                    ])
                    if remote.minor >= 1, let registration = await plan?.registration() {
                        body = body.setting("registration", .object(registration.mapValues(HelperJSON.string)))
                    }
                    let result = try await request(kind: "sync", body: body)
                    if remote.minor >= 1 {
                        try await plan?.learnPeerRegistration(result["registration"].object?.compactMapValues(\.string))
                    }
                    try await store.mergeSettings(result["settings"])
                    for receipt in result["operations"].array ?? [] {
                        if let row = await store.change(receipt["operationID"].string!),
                            row["targetInstallationID"].string == remote.installation
                        {
                            _ = try await importReceipt(receipt, into: row)
                        }
                    }
                    received = try await importPage(
                        result["ledger"].array!, sender: remote.installation, month: month, minor: remote.minor)
                    guard result["nextAfter"].uint == received,
                        result["receivedThrough"]["issuer"].string == store.installationID,
                        result["receivedThrough"]["month"].string == month,
                        let acked = result["receivedThrough"]["sequence"].uint, confirmCursor || acked >= last
                    else { throw HelperError.invalid }
                    confirmCursor = false
                    sent = acked
                    try await store.acknowledge(
                        issuer: remote.installation, month: month, sequence: sent, direction: "sent",
                        minor: remote.minor)
                    if !more, result["more"].bool == false,
                        (await store.page(month: month, after: sent, limit: 1, minor: remote.minor)).isEmpty
                    {
                        break
                    }
                }
                try await store.finishExchange(month: month)
                if month < HelperClock.month(clock.utc() - 86_400_000) {
                    settledMonths.insert(settledMonthKey(remote, month))
                }
            }
            if remote.minor >= 2 {
                for row in await store.changes()
                where row["peerRunID"] != .null && row["originInstallationID"].string == store.installationID
                    && row["targetInstallationID"].string == remote.installation && row["peerTerminal"].bool != true
                {
                    if row["cancelRequested"].bool == true && row["receipt"]["cancellationAcknowledged"].bool != true {
                        try? await cancelPeerOperation(row)
                    } else {
                        _ = try? await refreshOperation(row["operationID"].string!)
                    }
                }
            }
            return true
        } catch {
            RelayRuntimeMetrics.shared.record("dopp.exchangeFailed")
            return false
        }
    }
    private func settledMonthKey(_ remote: HelperPeer, _ month: String) -> String {
        "\(remote.installation):\(remote.minor):\(month)"
    }
    private func changeContext(group: HelperJSON) async throws -> HelperJSON {
        let now = HelperJSON.string(String(clock.utc()))
        return try await request(
            kind: "context",
            body: .object([
                "ruleVersion": .int(1), "windowStartUtcMs": now, "windowEndUtcMs": now,
                "maxEvents": .int(0), "groups": .array([group]),
            ]))
    }
    func peerContext(start: Int64? = nil, end: Int64? = nil, timeoutMs: Int64 = 2_000) async -> HelperJSON {
        let now = clock.utc()
        do {
            let result = try await withThrowingTaskGroup(of: HelperJSON.self) { group in
                group.addTask { [rules] in
                    try await self.request(
                        kind: "context",
                        body: .object([
                            "ruleVersion": .int(1), "windowStartUtcMs": .string(String(start ?? (now - 1_800_000))),
                            "windowEndUtcMs": .string(String(end ?? now)), "maxEvents": .int(128),
                            "groups": .array(
                                Array(Set(rules.actions.flatMap { $0["groups"].array?.compactMap(\.string) ?? [] }))
                                    .sorted().map(HelperJSON.string)),
                        ]))
                }
                group.addTask {
                    try await Task.sleep(for: .milliseconds(timeoutMs))
                    throw HelperError.unavailable
                }
                let value = try await group.next()!
                group.cancelAll()
                return value
            }
            lastPeerContext = result
            lastPeerBinding = try await localTarget().peerBinding
            return result
        } catch {
            if let old = lastPeerContext, lastPeerBinding == (try? await localTarget().peerBinding) {
                return old.setting("available", .bool(false)).setting(
                    "ageMs", .string(String(max(0, now - (old["observedAtUtcMs"].uint ?? now))))
                ).setting("settings", .array([]))
            }
            return .object(["available": .bool(false), "ageMs": .null, "observedAtUtcMs": .string(String(now))])
        }
    }
    func apply(_ p: HelperProposal, intent: HelperApplyIntent) async throws -> HelperJSON {
        if p.change.target.installation == store.installationID { return try await actions.submit(p, intent: intent) }
        guard let remote = await peer() else { throw HelperError.unavailable }
        guard remote.installation == p.change.target.installation,
            remote.target.peerBinding == p.change.target.peerBinding
        else { throw HelperError.wrongPeer }
        if intent == .auto {
            guard p.evidenceValid, await store.setting("applyMode").string == "auto" else {
                throw HelperError.unavailable
            }
        }
        let used = Set(
            await store.changes().filter {
                $0["answerID"].string == p.answerID && $0["originInstallationID"].string == store.installationID
            }.compactMap { $0["autoSlot"].int })
        let slot = intent == .auto ? (0..<3).first { !used.contains(Int64($0)) } : nil
        if intent == .auto && slot == nil { throw HelperError.autoSlotsExhausted }
        let id = UUID().uuidString.lowercased()
        let action = try rules.action(p.change.actionID)
        let body = HelperJSON.object([
            "operation": .string("submit"), "operationID": .string(id), "ruleVersion": .int(1),
            "answerID": .string(p.answerID), "proposalID": .string(p.id), "conversationID": .string(p.conversationID),
            "mode": .string(intent.rawValue), "autoSlot": slot.map { .int(Int64($0)) } ?? .null,
            "actionID": .string(p.change.actionID), "value": p.change.value,
            "expectedBefore": p.remoteExpectation ?? .null,
        ])
        let row = HelperJSON.object([
            "v": .int(1), "operationID": .string(id), "originInstallationID": .string(store.installationID),
            "targetInstallationID": .string(remote.installation), "peerBinding": .string(p.change.target.peerBinding),
            "target": try HelperJSON.from(p.change.target), "request": try HelperJSON.from(p), "wireRequest": body,
            "conversationID": .string(p.conversationID), "answerID": .string(p.answerID), "proposalID": .string(p.id),
            "mode": .string(intent.rawValue), "autoSlot": slot.map { .int(Int64($0)) } ?? .null,
            "actionID": action["id"], "canonicalGroups": action["groups"], "value": p.change.value,
            "before": try p.expected.map(HelperJSON.from) ?? .null, "observedAfter": .null,
            "state": .string("accepted"), "completion": .null, "verification": .string("notRequested"),
            "acceptedAtUtcMs": .string(String(clock.utc())), "startedAtUtcMs": .null, "resultAtUtcMs": .null,
            "rollback": .null, "undoOf": .null, "errorCode": .null,
        ])
        return try await submitChange(row)
    }
    private func submitChange(_ row: HelperJSON) async throws -> HelperJSON {
        try await store.recordChange(row)
        let remote = await peer()
        let changed = remote?.matches(row) == false
        var code: HelperError = changed ? .wrongPeer : .unavailable
        if let remote, !changed {
            let response: HelperJSON?
            do { response = try await reply(kind: "apply", body: row["wireRequest"], to: remote) } catch {
                response = nil
                if error as? HelperError == .wrongPeer { code = .wrongPeer }
            }
            if let response {
                if response["ok"].bool == true { return try await importReceipt(response["body"], into: row) }
                code = response["error"].string.flatMap(HelperError.init(rawValue:)) ?? .unavailable
            }
        }
        let refused: [HelperError] = [.conflict, .forbidden, .unsupported, .notFound]
        let known = remote == nil || changed || refused.contains(code)
        let state = known ? (code == .conflict ? "conflict" : "failed") : "unknown"
        let result = row.setting("state", .string(state)).setting(
            "errorCode", .string(known || code == .wrongPeer ? code.rawValue : "unavailable")
        )
        .setting("completion", .string(known ? "confirmed" : "unknown")).setting(
            "resultAtUtcMs", .string(String(clock.utc())))
        try await store.recordChange(result)
        return actions.receipt(result)
    }
    func loopAction(id: String, args: HelperJSON, runID: String, conversationID: String) async throws -> HelperJSON {
        try HelperWire.closed(args, ["value"])
        let action = try rules.action(id)
        try rules.validate(action: id, value: args["value"])
        func denied(_ reason: String) async throws -> HelperJSON {
            .object([
                "ok": .bool(false), "reason": .string(reason),
                "receipt": try await store.recordRunDeniedAction(runID, actionID: id, reason: reason),
            ])
        }
        guard let remote = await peer(), remote.minor >= 2, action["owner"].string != "mac",
            rules.authority.recovery(action: id) != nil
        else { return try await denied("otherDevice") }
        var run = try await store.checkRun(runID)
        guard run.effectiveMode == .fullAuthority, run.peerBinding == remote.target.peerBinding else {
            throw HelperError.forbidden
        }
        if let reason = run.mutationBlock { return try await denied(reason) }
        guard let context = try? await changeContext(group: action["groups"].array!.first!),
            context["available"].bool == true, context["installation"].string == remote.installation,
            context["supportedActions"].array?.contains(.string(id)) == true
        else { return try await denied("unavailable") }
        guard context["peerAuthority"]["fullAuthority"].bool == true else { return try await denied("needsUserOnPeer") }
        let expectation: HelperJSON
        let before: SettingBundle?
        if action["kind"].string == "setting" {
            let group = action["groups"].array!.first!.string!
            guard let observation = context["settings"].array?.first(where: { $0["groupID"].string == group }) else {
                return try await denied("unavailable")
            }
            expectation = observation["expectation"]
            before = .init(groupID: group, values: observation["redactedValues"])
        } else {
            expectation = .object([
                "groupID": .string("state"), "sha256": context["peerAuthority"]["stateDigest"], "subjectHash": .null,
            ])
            before = nil
        }
        _ = try await store.recordOwnerObservation(runID, operationID: UUID().uuidString.lowercased(), facts: context)
        run = try await store.checkRun(runID)
        let operationTimeout = rules.authority.recovery(action: id)!["timeoutMs"].int!
        let operationID = UUID().uuidString.lowercased()
        let proposal = HelperProposal(
            id: operationID, answerID: run.questionID, conversationID: conversationID, reason: "",
            change: .init(actionID: id, value: args["value"], target: remote.target), expected: before,
            evidenceValid: true, remoteExpectation: expectation)
        let body = HelperJSON.object([
            "operation": .string("submitV3"), "operationID": .string(operationID), "runID": .string(runID),
            "questionID": .string(run.questionID), "conversationID": .string(conversationID), "actionID": .string(id),
            "value": args["value"],
            "authorityEpoch": context["peerAuthority"]["authorityEpoch"], "expectedBefore": expectation,
            "remainingMs": .string(String(operationTimeout)),
        ])
        let row = HelperJSON.object([
            "v": .int(1), "operationID": .string(operationID), "originInstallationID": .string(store.installationID),
            "targetInstallationID": .string(remote.installation), "peerBinding": .string(remote.target.peerBinding),
            "target": try HelperJSON.from(remote.target), "request": try HelperJSON.from(proposal), "wireRequest": body,
            "conversationID": .string(conversationID), "answerID": .string(run.questionID),
            "proposalID": .string(operationID), "mode": .string("auto"), "autoSlot": .null, "actionID": .string(id),
            "canonicalGroups": action["groups"], "value": args["value"],
            "before": try before.map(HelperJSON.from) ?? .null, "observedAfter": .null, "state": .string("accepted"),
            "completion": .null, "verification": .string("notRequested"),
            "acceptedAtUtcMs": .string(String(clock.utc())), "startedAtUtcMs": .null, "resultAtUtcMs": .null,
            "rollback": .null, "undoOf": .null, "errorCode": .null, "peerRunID": .string(runID),
            "peerTerminal": .bool(false),
        ])
        _ = try await store.prepareRunOperation(runID, operationID: operationID, kind: .mutation)
        try await store.recordChange(row)
        do {
            let work = try await store.commitRunOperation(runID, operationID: operationID) {
                Task {
                    let request = try await self.store.preparePeerRequest(operationID: operationID)
                    return try await self.request(kind: "apply", body: request, change: row)
                }
            }
            var receipt = try await withTaskCancellationHandler(
                operation: { try await work.value }, onCancel: { work.cancel() })
            receipt = try await importReceipt(receipt, into: row)
            while !Self.terminalPeerReceipt(receipt) {
                _ = try await store.checkRun(runID)
                try await clock.sleep(1000)
                try Task.checkCancellation()
                receipt = try await refreshOperation(operationID)
            }
            let applied =
                HelperActions.resultGroup(HelperActions.loopReceipt(receipt)) == "done"
                && receipt["restore"].array?.isEmpty != false
            var result = HelperJSON.object([
                "ok": .bool(applied), "receipt": receipt, "restore": receipt["restore"],
                "observationIDs": receipt["observationIDs"],
            ])
            if receipt["state"].string == "needsUser" { result = result.setting("reason", .string("needsUserOnPeer")) }
            return result
        } catch {
            let current = await store.change(operationID) ?? row
            let runOpen = await store.run(runID)?.admitsWork == true
            if Task.isCancelled || !runOpen {
                await cancelPending(runID: runID)
                throw HelperError.cancelled
            }
            let code = (error as? HelperRouteFailure)?.code ?? error as? HelperError ?? .unavailable
            let operation = await store.run(runID)?.operations.first { $0.operationID == operationID }
            let definitelyNotSent = operation?.state == .ready || operation?.state == .cancelledBeforeStart
            let state = definitelyNotSent ? "cancelledBeforeStart" : "unknown"
            let receipt = try peerFailureReceipt(current, state: state, code: code)
            _ = try await importReceipt(receipt, into: current, unknownOutcome: state == "unknown")
            return .object([
                "ok": .bool(false), "reason": .string(code.rawValue), "receipt": receipt, "restore": .array([]),
                "observationIDs": .array([]),
            ])
        }
    }
    private static func terminalPeerReceipt(_ receipt: HelperJSON) -> Bool {
        !["accepted", "prepared", "applying", "cancelling"].contains(receipt["state"].string ?? "")
            && receipt["verification"].string != "pending"
    }
    private func peerFailureReceipt(_ row: HelperJSON, state: String, code: HelperError) throws -> HelperJSON {
        let result = HelperJSON.object([
            "schemaVersion": .int(3), "operationID": row["operationID"], "runID": row["peerRunID"],
            "actionID": row["actionID"], "state": .string(state),
            "completion": .string(state == "unknown" ? "unknown" : "confirmed"),
            "verification": .string("notRequested"), "observedAfter": .null, "undoAvailable": .bool(false),
            "rollbackState": .null, "resultAtUtcMs": .string(String(clock.utc())), "errorCode": .string(code.rawValue),
            "restore": .array([]), "observationIDs": .array([]), "verificationReason": .null,
            "cancellationAcknowledged": .bool(false),
        ])
        try HelperWire.receiptV3(result)
        return result
    }
    func cancelPending(runID: String) async {
        let work = Task { await self.cancelPendingWork(runID: runID) }
        await work.value
    }
    private func cancelPendingWork(runID: String) async {
        for row in await store.changes()
        where row["originInstallationID"].string == store.installationID && row["peerRunID"].string == runID
            && row["peerTerminal"].bool != true
        {
            try? await cancelPeerOperation(row)
        }
    }
    private func cancelPeerOperation(_ row: HelperJSON) async throws {
        let id = row["operationID"].string!
        guard let cancelling = try await store.beginPeerCancellation(operationID: id) else { return }
        guard let remote = await peer(), remote.minor >= 2, remote.installation == row["targetInstallationID"].string,
            remote.target.peerBinding == row["peerBinding"].string
        else { return }
        let body = HelperJSON.object([
            "operation": .string("cancelV3"), "operationID": row["operationID"], "runID": row["peerRunID"],
            "actionID": row["actionID"],
        ])
        _ = try await importReceipt(request(kind: "apply", body: body, change: cancelling), into: cancelling)
    }
    private func importReceipt(_ receipt: HelperJSON, into row: HelperJSON, unknownOutcome: Bool = false) async throws
        -> HelperJSON
    {
        if row["peerRunID"] != .null {
            return try await store.importPeerReceipt(
                receipt, operationID: row["operationID"].string!, unknownOutcome: unknownOutcome)
        }
        try HelperWire.receipt(receipt)
        guard receipt["operationID"] == row["operationID"], receipt["actionID"] == row["actionID"] else {
            throw HelperError.invalid
        }
        var result = row.setting("receipt", receipt).setting("state", receipt["state"]).setting(
            "verification", receipt["verification"]
        ).setting("completion", receipt["completion"]).setting("resultAtUtcMs", receipt["resultAtUtcMs"])
        if receipt["state"].string == "noOp" { result = result.setting("autoSlot", .null) }
        try await store.recordChange(result)
        if receipt["state"].string == "reverted", let id = row["undoOf"].string, let original = await store.change(id) {
            try await store.recordChange(
                original.setting("undoneBy", row["operationID"]).setting(
                    "receipt", original["receipt"].setting("undoAvailable", .bool(false))))
        }
        if row["request"]["change"]["actionID"].string == "mac.liftPhoneHold", receipt["state"].string == "applied",
            receipt["completion"].string == "confirmed", row["aliasFollowup"] == .null
        {
            result = result.setting("aliasFollowup", .string("started"))
            try await store.recordChange(result)
            do {
                _ = try await backend.apply(
                    .init(actionID: "mac.reconnect", value: .null, target: try await localTarget()), expected: nil,
                    operationID: row["operationID"].string!)
                result = result.setting("aliasFollowup", .string("finished"))
            } catch { result = result.setting("aliasFollowup", .string("unknown")) }
            try await store.recordChange(result)
        }
        return receipt
    }
    func refreshOperation(_ id: String) async throws -> HelperJSON {
        guard let row = await store.change(id) else { throw HelperError.notFound }
        if row["targetInstallationID"].string == store.installationID { return await actions.receipt(row) }
        guard let remote = await peer(), remote.matches(row) else { throw HelperError.wrongPeer }
        if row["peerRunID"] != .null {
            guard remote.minor >= 2 else { throw HelperError.unsupported }
            return try await importReceipt(
                request(
                    kind: "apply",
                    body: .object([
                        "operation": .string("statusV3"), "operationID": .string(id), "runID": row["peerRunID"],
                        "actionID": row["actionID"],
                    ]), change: row), into: row)
        }
        return try await importReceipt(
            request(
                kind: "apply", body: .object(["operation": .string("status"), "operationID": .string(id)]), change: row),
            into: row)
    }
    func retryOperation(_ id: String) async throws -> HelperJSON {
        do { return try await refreshOperation(id) } catch HelperError.notFound {
            guard let row = await store.change(id) else { throw HelperError.notFound }
            if let runID = row["peerRunID"].string {
                guard row["peerTerminal"].bool != true, row["state"].string != "unknown",
                    row["unknownOutcome"].bool != true, row["cancelRequested"].bool != true,
                    !["cancelling", "cancelledBeforeStart"].contains(row["state"].string ?? ""),
                    await store.run(runID)?.admitsWork == true
                else { throw HelperError.notFound }
            }
            return try await importReceipt(request(kind: "apply", body: row["wireRequest"], change: row), into: row)
        }
    }
    private var undoReviews = [String: HelperJSON]()
    func reviewUndo(_ id: String) async throws -> SettingBundle {
        guard let row = await store.change(id), row["before"] != .null else { throw HelperError.unavailable }
        let target = try row["target"].decoded(HelperTarget.self)
        let group = row["before"]["groupID"].string!
        if target.installation == store.installationID {
            return try await backend.snapshot(group: group, target: target)
        }
        guard target.installation == (await peer())?.installation else { throw HelperError.wrongPeer }
        let context = try await changeContext(group: .string(group))
        let subject = row["wireRequest"]["expectedBefore"]["subjectHash"]
        guard context["available"].bool == true,
            let value = context["settings"].array?.first(where: {
                $0["groupID"].string == group && $0["expectation"]["subjectHash"] == subject
            })
        else { throw HelperError.unavailable }
        guard value["expectation"] == row["receipt"]["observedAfter"]["expectation"] else { throw HelperError.conflict }
        undoReviews[id] = value
        return SettingBundle(groupID: group, values: value["redactedValues"])
    }
    func undo(_ id: String, expected: SettingBundle) async throws -> HelperJSON {
        let preview = undoReviews.removeValue(forKey: id)
        guard let row = await store.change(id) else { throw HelperError.notFound }
        if row["targetInstallationID"].string == store.installationID {
            return try await actions.revert(id, expectedCurrent: expected)
        }
        guard let remote = await peer(), remote.matches(row) else { throw HelperError.unavailable }
        let review = preview ?? row["receipt"]["observedAfter"]
        guard review["redactedValues"] == expected.values, let expectation = review["expectation"].object else {
            throw HelperError.conflict
        }
        let operation = UUID().uuidString.lowercased()
        let body = HelperJSON.object([
            "operation": .string("revert"), "operationID": .string(operation), "undoOf": .string(id),
            "expectedCurrent": .object(expectation),
        ])
        let undo = HelperActions.independentUndoRecord(row).setting("operationID", .string(operation)).setting(
            "undoOf", .string(id)
        ).setting("mode", .string("undo")).setting("autoSlot", .null).setting("state", .string("accepted")).setting(
            "wireRequest", body
        ).setting("acceptedAtUtcMs", .string(String(clock.utc())))
        let receipt = try await submitChange(undo)
        guard ["accepted", "prepared", "applying"].contains(receipt["state"].string ?? "") else { return receipt }
        let end = clock.monotonic() + 30_000
        repeat {
            do {
                let result = try await refreshOperation(operation)
                if !["accepted", "prepared", "applying"].contains(result["state"].string ?? "") { return result }
            } catch HelperError.storeError { break } catch {}
            do { try await clock.sleep(1000) } catch { break }
        } while clock.monotonic() < end
        return try await store.unconfirmedUndo(operation)
    }
    func dirty() async throws -> String {
        let settings = await store.sharedSettings()
        let head = await store.issuedHead()
        let results = await store.changes().map {
            .object([
                "id": $0["operationID"], "state": $0["state"], "verification": $0["verification"],
                "rollback": $0["rollback"]["state"],
            ]) as HelperJSON
        }
        return "1:"
            + (try HelperRules.digest(
                .object([
                    "stamps": .object((settings.object ?? [:]).mapValues { $0["stamp"] }),
                    "head": .string(String(head)), "operations": .array(results),
                ])))
    }
}
