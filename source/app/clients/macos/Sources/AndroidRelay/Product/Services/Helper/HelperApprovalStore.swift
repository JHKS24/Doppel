import AndroidRelayCore
import CoreFoundation
import Foundation

enum HelperEffectiveMode: String, Codable, Sendable { case suggestOnly, auto, fullAuthority }
enum HelperApprovalMode: String, Codable, Sendable { case askEachTime, judge }
enum HelperAuthorityEvent: Sendable { case stop, signIn, signOut, accountChange, keySet, keyRemoval }
struct HelperEpochs: Codable, Equatable, Sendable {
    var authorityEpoch: Int64 = 0, stopEpoch: Int64 = 0, credentialEpoch: Int64 = 0
}
struct HelperOutputLimits: Codable, Equatable, Sendable {
    var collectedBytes: Int64 = 65_536, resultBytes: Int64 = 16_384
}
struct HelperApprovalContext: Codable, Equatable, Sendable {
    let executionInstallationID: String, actualUID: Int64, shellPath: String, executablePaths: [String]
    let sandboxPolicyHash: String?, workingDirectory: String, environmentVersion: String
    let targetBinding: String
    let originalCommandDigest: String, executionPlanDigest: String, authorityPolicyHash: String, shellPolicyHash: String
    let timeoutCeilingMs: Int64, outputLimits: HelperOutputLimits
    var standingTarget: String? = nil
    private enum CodingKeys: String, CodingKey {
        case executionInstallationID, actualUID, shellPath, executablePaths, sandboxPolicyHash, workingDirectory,
            environmentVersion
        case targetBinding, originalCommandDigest, executionPlanDigest, authorityPolicyHash, shellPolicyHash,
            timeoutCeilingMs, outputLimits
    }
    func stableContextDigest() throws -> String {
        var value = try HelperJSON.from(self).setting("targetBinding", .string(standingTarget ?? targetBinding))
            .setting("timeoutCeilingMs", .int(0))
        if environmentVersion == "mac-shell-v2" {
            value = value.setting("workingDirectory", .string("ephemeral:mac-shell-v2"))
        }
        return try HelperRules.digest(value)
    }
    func validate(installation: String) throws {
        guard executionInstallationID == installation, actualUID >= 0, !shellPath.isEmpty, !executablePaths.isEmpty,
            executablePaths.allSatisfy({ !$0.isEmpty }), !workingDirectory.isEmpty, !environmentVersion.isEmpty,
            !targetBinding.isEmpty, (1...900_000).contains(timeoutCeilingMs),
            (1...65_536).contains(outputLimits.collectedBytes), (1...16_384).contains(outputLimits.resultBytes)
        else { throw HelperError.invalid }
        for hash in [originalCommandDigest, executionPlanDigest, authorityPolicyHash, shellPolicyHash]
            + (sandboxPolicyHash.map { [$0] } ?? [])
        {
            guard hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
                throw HelperError.invalid
            }
        }
    }
}
struct HelperAuthorizationRequest: Sendable {
    let context: HelperApprovalContext
    let runID: String, stepID: String, operationID: String
    let deadline: Int64, expiresAt: Int64
    func validate() throws {
        guard !runID.isEmpty, !stepID.isEmpty, !operationID.isEmpty, deadline > 0, expiresAt > 0,
            expiresAt <= deadline
        else { throw HelperError.invalid }
    }
    func digest(epochs: HelperEpochs) throws -> String {
        try HelperRules.digest(
            .object([
                "context": .from(context), "runID": .string(runID), "stepID": .string(stepID),
                "operationID": .string(operationID), "deadline": .int(deadline), "expiresAt": .int(expiresAt),
                "epochs": .from(epochs),
            ]))
    }
}
struct AuthorizationUse: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case pending, consumed, invalidated, expired }
    let authorizationID: String, grantID: String?, grantRevision: Int64?
    let runID: String, stepID: String, operationID: String, executionContextDigest: String, targetBinding: String
    let actualUID: Int64, timeoutCeilingMs: Int64, outputLimits: HelperOutputLimits
    let deadline: Int64, expiresAt: Int64, authorityEpoch: Int64, stopEpoch: Int64, credentialEpoch: Int64
    let originalCommandDigest: String, executionPlanDigest: String, redactedCommandLabel: String
    var state: State
    var epochs: HelperEpochs {
        .init(authorityEpoch: authorityEpoch, stopEpoch: stopEpoch, credentialEpoch: credentialEpoch)
    }
    static func validateJSON(_ use: HelperJSON) throws {
        let required = [
            "authorizationID", "runID", "stepID", "operationID", "executionContextDigest", "targetBinding", "actualUID",
            "timeoutCeilingMs", "outputLimits", "deadline", "expiresAt", "authorityEpoch", "stopEpoch",
            "credentialEpoch", "originalCommandDigest", "executionPlanDigest", "redactedCommandLabel", "state",
        ]
        try HelperWire.closed(use, required + ["grantID", "grantRevision"].filter { use.object?[$0] != nil })
        try HelperWire.closed(use["outputLimits"], ["collectedBytes", "resultBytes"])
        _ = try use.decoded(Self.self)
    }
}
struct StandingGrant: Codable, Equatable, Sendable {
    let grantID: String
    var grantRevision: Int64
    let originalCommandDigest: String, executionPlanDigest: String, stableContextDigest: String
    let authorityPolicyHash: String, shellPolicyHash: String, createdAtUtcMs: Int64
    var revokedAtUtcMs: Int64?
    let redactedLabel: String
}
struct HelperGrantDisplay: Codable, Equatable, Sendable {
    let executionInstallationID: String, redactedDeviceLabel: String, redactedTargetLabel: String?
}
struct HelperGrantListItem: Sendable {
    let grant: StandingGrant, display: HelperGrantDisplay
    let matchesCurrentPolicies: Bool
}
struct HelperLocalAuthority: Sendable {
    let fullAuthority: Bool, shellEnabled: Bool, epochs: HelperEpochs, effectiveMode: HelperEffectiveMode
    let resetNoticePending: Bool
    let approvalMode: HelperApprovalMode, judgeModel: String?, judgeEffort: String?
    var effectiveShellEnabled: Bool { fullAuthority && shellEnabled }
}

struct HelperApprovalState: Codable, Sendable {
    var schemaVersion = 2
    var fullAuthority = false, shellEnabled = false
    var epochs = HelperEpochs()
    var approvalMode = HelperApprovalMode.askEachTime
    var judgeModel: String?, judgeEffort: String?
    var uses = [AuthorizationUse](), grants = [StandingGrant]()
    var grantDisplays = [String: HelperGrantDisplay]()
    var runs = [HelperRunRecord]()
    static let fileName = "local-authority.json"
    static func read(_ data: Data?, installation: String = "", now: Int64 = 0) throws -> Self {
        guard let data else { return Self() }
        guard var envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HelperError.corruptStore
        }
        let rawRuns = envelope.removeValue(forKey: "runs")
        let version = (envelope["schemaVersion"] as? NSNumber)?.intValue ?? -1
        guard (1...2).contains(version) else { throw HelperError.corruptStore }
        if version == 1 {
            envelope["schemaVersion"] = 2
            envelope["approvalMode"] = "askEachTime"
            envelope["judgeModel"] = NSNull()
            envelope["judgeEffort"] = NSNull()
        }
        let json = try HelperJSON.decode(JSONSerialization.data(withJSONObject: envelope))
        let required = [
            "schemaVersion", "fullAuthority", "shellEnabled", "epochs", "approvalMode", "uses", "grants",
            "grantDisplays",
        ]
        try HelperWire.closed(json, required + ["judgeModel", "judgeEffort"].filter { json.object?[$0] != nil })
        guard json["schemaVersion"].int == 2, HelperApprovalMode(rawValue: json["approvalMode"].string ?? "") != nil
        else { throw HelperError.corruptStore }
        try HelperWire.closed(json["epochs"], ["authorityEpoch", "stopEpoch", "credentialEpoch"])
        for use in json["uses"].array ?? [] {
            try AuthorizationUse.validateJSON(use)
        }
        for grant in json["grants"].array ?? [] {
            try HelperWire.closed(
                grant,
                [
                    "grantID", "grantRevision", "originalCommandDigest", "executionPlanDigest", "stableContextDigest",
                    "authorityPolicyHash", "shellPolicyHash", "createdAtUtcMs", "redactedLabel",
                ] + (grant.object?["revokedAtUtcMs"] == nil ? [] : ["revokedAtUtcMs"]))
        }
        for display in json["grantDisplays"].object?.values ?? [:].values {
            try HelperWire.closed(
                display,
                ["executionInstallationID", "redactedDeviceLabel"]
                    + (display.object?["redactedTargetLabel"] == nil ? [] : ["redactedTargetLabel"]))
        }
        var state = try json.setting("runs", .array([])).decoded(Self.self)
        if let rawRuns { state.runs = try readRuns(rawRuns, installation: installation, now: now) }
        guard state.epochs.authorityEpoch >= 0, state.epochs.stopEpoch >= 0, state.epochs.credentialEpoch >= 0,
            state.approvalMode != .judge || state.judgeModel != nil,
            Set(state.uses.map(\.authorizationID)).count == state.uses.count,
            Set(state.grants.map(\.grantID)).count == state.grants.count,
            Set(state.grantDisplays.keys) == Set(state.grants.map(\.grantID))
        else { throw HelperError.corruptStore }
        return state
    }
    static func readRuns(_ rawRuns: Any, installation: String, now: Int64) throws -> [HelperRunRecord] {
        var runs = [HelperRunRecord]()
        guard let rows = rawRuns as? [Any] else { throw HelperError.corruptStore }
        for raw in rows {
            let row: HelperJSON
            if let decoded = try? HelperJSON.decode(
                JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed]))
            {
                row = decoded
            } else {
                var fields = [String: HelperJSON]()
                for (key, value) in raw as? [String: Any] ?? [:] {
                    if let text = value as? String {
                        fields[key] = .string(text)
                    } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                        let integer = Int64(number.stringValue)
                    {
                        fields[key] = .int(integer)
                    }
                }
                fields["schemaVersion"] = .int(-1)
                row = .object(fields)
            }
            var run =
                (try? HelperRunRecord.read(row))
                ?? .unreadable(row, installation: installation, now: now, id: UUID().uuidString.lowercased())
            if let previous = runs.firstIndex(where: { $0.runID == run.runID }) {
                runs[previous] = .unreadable(
                    try .from(runs[previous]), installation: installation, now: now, id: runs[previous].runID)
                run = .unreadable(
                    row.setting("runID", .string(UUID().uuidString.lowercased())), installation: installation, now: now,
                    id: UUID().uuidString.lowercased())
            }
            runs.append(run)
        }
        return runs
    }
    func snapshot(applyMode: String, resetNoticePending: Bool = false) -> HelperLocalAuthority {
        .init(
            fullAuthority: fullAuthority, shellEnabled: shellEnabled, epochs: epochs,
            effectiveMode: fullAuthority ? .fullAuthority : (applyMode == "auto" ? .auto : .suggestOnly),
            resetNoticePending: resetNoticePending,
            approvalMode: approvalMode, judgeModel: judgeModel, judgeEffort: judgeEffort)
    }
    mutating func invalidatePending() {
        for index in uses.indices where uses[index].state == .pending { uses[index].state = .invalidated }
    }
    mutating func setSwitch(authority: Bool? = nil, shell: Bool? = nil) {
        if let authority, authority != fullAuthority {
            fullAuthority = authority
            epochs.authorityEpoch += 1
            if !authority { epochs.stopEpoch += 1 }
            invalidatePending()
        }
        if let shell, shell != shellEnabled {
            shellEnabled = shell
            epochs.authorityEpoch += 1
            if !shell { epochs.stopEpoch += 1 }
            invalidatePending()
        }
    }
    mutating func setApproval(mode: HelperApprovalMode? = nil, model: String?? = nil, effort: String?? = nil) throws {
        let nextMode = mode ?? approvalMode
        let nextModel = model ?? judgeModel
        let nextEffort = effort ?? judgeEffort
        guard nextModel?.isEmpty != true, nextModel?.utf8.count ?? 0 <= 128,
            nextEffort?.isEmpty != true, nextEffort?.utf8.count ?? 0 <= 64,
            nextMode != .judge || nextModel != nil
        else { throw HelperError.forbidden }
        guard nextMode != approvalMode || nextModel != judgeModel || nextEffort != judgeEffort else { return }
        approvalMode = nextMode
        judgeModel = nextModel
        judgeEffort = nextEffort
        epochs.authorityEpoch += 1
        invalidatePending()
    }
    mutating func event(_ event: HelperAuthorityEvent) {
        switch event {
        case .stop: epochs.stopEpoch += 1
        case .signOut, .keyRemoval:
            epochs.stopEpoch += 1
            epochs.credentialEpoch += 1
        case .signIn, .accountChange, .keySet: epochs.credentialEpoch += 1
        }
        invalidatePending()
    }
    mutating func createGrant(
        context: HelperApprovalContext, label: String, display: HelperGrantDisplay, id: String, now: Int64
    ) throws -> StandingGrant {
        guard display.executionInstallationID == context.executionInstallationID else { throw HelperError.invalid }
        guard fullAuthority && shellEnabled, !grants.contains(where: { $0.grantID == id }) else {
            throw HelperError.forbidden
        }
        guard try matchingGrant(context) == nil else { throw HelperError.forbidden }
        let grant = StandingGrant(
            grantID: id, grantRevision: 1, originalCommandDigest: context.originalCommandDigest,
            executionPlanDigest: context.executionPlanDigest, stableContextDigest: try context.stableContextDigest(),
            authorityPolicyHash: context.authorityPolicyHash, shellPolicyHash: context.shellPolicyHash,
            createdAtUtcMs: now, revokedAtUtcMs: nil, redactedLabel: label)
        grants.append(grant)
        grantDisplays[id] = display
        return grant
    }
    mutating func revoke(_ ids: Set<String>, now: Int64) {
        let affected = grants.indices.filter { ids.contains(grants[$0].grantID) && grants[$0].revokedAtUtcMs == nil }
        guard !affected.isEmpty else { return }
        for index in affected {
            grants[index].revokedAtUtcMs = now
            grants[index].grantRevision += 1
        }
        epochs.stopEpoch += 1
        invalidatePending()
    }
    func matchingGrant(_ context: HelperApprovalContext, id: String? = nil) throws -> StandingGrant? {
        let key = try context.stableContextDigest()
        return grants.first {
            (id == nil || $0.grantID == id) && $0.revokedAtUtcMs == nil && $0.stableContextDigest == key
                && $0.originalCommandDigest == context.originalCommandDigest
                && $0.executionPlanDigest == context.executionPlanDigest
                && $0.authorityPolicyHash == context.authorityPolicyHash
                && $0.shellPolicyHash == context.shellPolicyHash
        }
    }
    mutating func authorize(
        _ request: HelperAuthorizationRequest, grantID: String?, label: String, id: String, now: Int64
    ) throws -> AuthorizationUse {
        try request.validate()
        guard fullAuthority && shellEnabled,
            !uses.contains(where: { $0.authorizationID == id })
        else { throw HelperError.forbidden }
        let grant = try grantID.map { id -> StandingGrant in
            guard let grant = try matchingGrant(request.context, id: id) else { throw HelperError.forbidden }
            return grant
        }
        let c = request.context
        let use = AuthorizationUse(
            authorizationID: id, grantID: grant?.grantID, grantRevision: grant?.grantRevision,
            runID: request.runID, stepID: request.stepID, operationID: request.operationID,
            executionContextDigest: try request.digest(epochs: epochs),
            targetBinding: c.targetBinding, actualUID: c.actualUID, timeoutCeilingMs: c.timeoutCeilingMs,
            outputLimits: c.outputLimits,
            deadline: request.deadline, expiresAt: request.expiresAt, authorityEpoch: epochs.authorityEpoch,
            stopEpoch: epochs.stopEpoch,
            credentialEpoch: epochs.credentialEpoch, originalCommandDigest: c.originalCommandDigest,
            executionPlanDigest: c.executionPlanDigest,
            redactedCommandLabel: label, state: .pending)
        uses.append(use)
        return use
    }
    mutating func consume(_ id: String, request: HelperAuthorizationRequest, now: Int64) throws -> AuthorizationUse {
        try request.validate()
        guard fullAuthority && shellEnabled, let index = uses.firstIndex(where: { $0.authorizationID == id }) else {
            throw HelperError.forbidden
        }
        let use = uses[index]
        guard use.state == .pending, use.epochs == epochs,
            try use.executionContextDigest == request.digest(epochs: epochs)
        else { throw HelperError.forbidden }
        if let grantID = use.grantID {
            guard let grant = try matchingGrant(request.context, id: grantID), grant.grantRevision == use.grantRevision
            else { throw HelperError.forbidden }
        }
        uses[index].state = .consumed
        return uses[index]
    }
}
