import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

protocol HelperFileIO: Sendable {
    func read(_ name: String) throws -> Data?
    func append(_ data: Data, to name: String) throws
    func replace(_ data: Data, at name: String) throws
    func truncate(_ name: String, to length: Int) throws
    func remove(_ name: String) throws
    func names(in directory: String) throws -> [String]
    func modifiedAt(_ name: String) -> Int64?
    func move(_ name: String, to destination: String) throws
}
extension HelperFileIO {
    func modifiedAt(_ name: String) -> Int64? { nil }
}
struct HelperDisk: HelperFileIO {
    let root: URL
    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func modifiedAt(_ name: String) -> Int64? {
        guard
            let date = try? root.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
        else { return nil }
        return Int64(date.timeIntervalSince1970 * 1000)
    }
    func read(_ name: String) throws -> Data? {
        let path = root.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: path.path) ? try Data(contentsOf: path) : nil
    }
    func append(_ data: Data, to name: String) throws {
        let path = root.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: path.path) {
            guard FileManager.default.createFile(atPath: path.path, contents: nil) else { throw HelperError.storeError }
        }
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: data)
        try file.synchronize()
    }
    func replace(_ data: Data, at name: String) throws {
        let path = root.appendingPathComponent(name)
        let temporary = path.appendingPathExtension("tmp")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: temporary)
        let file = try FileHandle(forWritingTo: temporary)
        try file.synchronize()
        try file.close()
        guard rename(temporary.path, path.path) == 0 else { throw HelperError.storeError }
    }
    func truncate(_ name: String, to length: Int) throws {
        let file = try FileHandle(forWritingTo: root.appendingPathComponent(name))
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(length))
        try file.synchronize()
    }
    func names(in directory: String) throws -> [String] {
        let path = root.appendingPathComponent(directory)
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path.path).sorted()
    }
    func remove(_ name: String) throws {
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
            try FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }
    func move(_ name: String, to destination: String) throws {
        try FileManager.default.moveItem(
            at: root.appendingPathComponent(name), to: root.appendingPathComponent(destination))
    }
}
struct HelperAttemptPlan: Sendable {
    let question: HelperQuestion
    let model: HelperModel
    let input: Int64
    let shared: Bool
    var outputCeiling: Int64 = 12000
    var largerThan: Int64? = nil
    var askedBy: String? = nil
    var webSearchEnabled = false
}
struct HelperReservation: Sendable {
    let id: String
    let event: HelperJSON
    var output: Int64 { event["maxOutputTokens"].int! }
}
actor HelperStore {
    nonisolated let installationID: String
    private let files: any HelperFileIO
    private let io = DispatchQueue(label: "doppel.helper.files")
    private let clock: HelperClock
    private let uuid: @Sendable () -> String
    private var ledger = [String: HelperJSON]()
    private var journal = [String: HelperJSON]()
    private var peerAdmissions = [String: (request: HelperJSON, deadline: Int64)]()
    private var settings: HelperJSON
    private var highWater: Int64 = 0
    private var failed = false
    private var approvalState = HelperApprovalState()
    private var runHistory = HelperRunHistory()
    private let runLimits: HelperRunLimits
    private var runEvidence = [String: HelperProbeEvidenceStore]()
    private let authorityPolicyHash: String, shellPolicyHash: String
    private let webSearchPrice: HelperWebSearchPrice
    private var resetNoticePending = false
    init(
        files: any HelperFileIO, rules: HelperRules, clock: HelperClock = .init(),
        uuid: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) throws {
        self.files = files
        self.clock = clock
        self.uuid = uuid
        webSearchPrice = rules.webSearchPrice
        authorityPolicyHash = rules.authorityPolicyHash
        shellPolicyHash = rules.shellPolicyHash
        runLimits = rules.authority.limits
        let existing = try files.read("settings.json").map(HelperJSON.decode)
        let identity = existing?["installationID"].string ?? uuid()
        installationID = identity
        if let existing {
            settings = existing
        } else {
            func field(_ value: HelperJSON) -> HelperJSON {
                .object([
                    "stamp": .object(["counter": .string("0"), "writer": .string(identity)]), "value": value,
                    "editedAtUtcMs": .string(String(clock.utc())),
                ])
            }
            settings = .object([
                "version": .int(1), "installationID": .string(installationID),
                "shared": .object([
                    "monthlyLimit": field(.string("100000000000")), "perQuestionCap": field(.string("1000000000")),
                    "applyMode": field(.string("suggestOnly")),
                    "defaultModelEffort": field(
                        .object(["model": .string("gpt-6.1-sol"), "effort": .string("medium")])),
                    "logWindow": field(.string("30m")), "credentialOrder": field(.string("plan")),
                ]), "exchanges": .object([:]),
            ])
            try files.replace(settings.data(), at: "settings.json")
        }
        if settings["shared"]["credentialOrder"] == .null {
            let field = HelperJSON.object([
                "stamp": .object(["counter": .string("0"), "writer": .string(installationID)]),
                "value": .string("plan"), "editedAtUtcMs": .string(String(clock.utc())),
            ])
            settings = settings.setting("shared", settings["shared"].setting("credentialOrder", field))
            try files.replace(settings.data(), at: "settings.json")
        }
        if settings["shared"]["webSearchEnabled"] == .null {
            let field = HelperJSON.object([
                "stamp": .object(["counter": .string("0"), "writer": .string(installationID)]), "value": .bool(true),
                "editedAtUtcMs": .string(String(clock.utc())),
            ])
            settings = settings.setting("shared", settings["shared"].setting("webSearchEnabled", field))
            try files.replace(settings.data(), at: "settings.json")
        }
        highWater = settings["issuedHighWater"].uint ?? 0
        var sequences = [String: String]()
        for raw in try Self.lines(files, "ledger.jsonl") {
            let (row, other) = try Self.normalizedLedger(raw, in: ledger)
            let id = row["event"]["id"].string!
            if let previous = ledger[id], !Self.sameLedger(previous, row) { throw HelperError.corruptStore }
            if let holder = sequences.updateValue(
                id, forKey: "\(row["event"]["issuer"].string!):\(row["sequence"].uint!)"), holder != id
            {
                throw HelperError.corruptStore
            }
            if let other {
                try Self.validatePair(row["event"], other["event"])
                ledger[other["event"]["id"].string!] = other
            }
            ledger[id] = row
            if row["event"]["issuer"].string == installationID { highWater = max(highWater, row["sequence"].uint!) }
        }
        for row in try Self.lines(files, "journal.jsonl") {
            try Self.validateChange(row, previous: journal[row["operationID"].string ?? ""])
            let id = row["operationID"].string!
            journal[id] = row
        }
        try Self.validateSettings(settings["shared"])
        var previousAuthorityBytes: Data?
        do {
            previousAuthorityBytes = try files.read(HelperApprovalState.fileName)
            approvalState = try HelperApprovalState.read(
                previousAuthorityBytes, installation: installationID, now: clock.utc())
        } catch {
            do {
                try files.move(HelperApprovalState.fileName, to: "local-authority.unreadable-\(clock.utc()).json")
                approvalState = HelperApprovalState()
                previousAuthorityBytes = try HelperJSON.from(approvalState).data()
                try files.replace(previousAuthorityBytes!, at: HelperApprovalState.fileName)
                resetNoticePending = true
            } catch { throw HelperError.storeError }
        }
        let previousHistoryBytes = try files.read(HelperRunHistory.fileName)
        runHistory = try HelperRunHistory.read(previousHistoryBytes, installation: installationID, now: clock.utc())
        let archivedIDs = Set(runHistory.runs.map(\.runID))
        approvalState.runs.removeAll { archivedIDs.contains($0.runID) }
        let archivedUses = Set(runHistory.runs.flatMap(\.authorizationReceipts).map(\.authorizationID))
        approvalState.uses.removeAll { archivedUses.contains($0.authorizationID) }
        for index in approvalState.uses.indices where approvalState.uses[index].state == .pending {
            approvalState.uses[index].state = .expired
        }
        for index in approvalState.runs.indices where approvalState.runs[index].state != .closed {
            for operation in approvalState.runs[index].operations
            where operation.kind == .shell && operation.state == .started {
                guard let saved = operation.executionIdentity, let pid = saved.pid.flatMap(Int32.init(exactly:)),
                    let group = saved.pgid.flatMap(Int32.init(exactly:)),
                    let session = saved.sid.flatMap(Int32.init(exactly:)),
                    let started = saved.processStartedAt.flatMap(UInt64.init)
                else { continue }
                _ = HelperMacShellExecutor.recover(
                    .init(
                        bootID: saved.bootID, pid: pid, processGroupID: group,
                        sessionID: session, started: started))
            }
            approvalState.closeRun(at: index, reason: "appRestart", now: clock.utc(), restarted: true)
        }
        approvalState.retainRunReceipts(now: clock.utc())
        runHistory = runHistory.archiving(
            approvalState.runs.filter { $0.state == .closed }, limit: runLimits.closedRuns)
        approvalState.runs.removeAll { $0.state == .closed }
        let restoredHistoryBytes = try HelperJSON.from(runHistory).data()
        if (!runHistory.runs.isEmpty || previousHistoryBytes != nil), restoredHistoryBytes != previousHistoryBytes {
            try files.replace(restoredHistoryBytes, at: HelperRunHistory.fileName)
        }
        let restoredAuthorityBytes = try HelperJSON.from(approvalState).data()
        if restoredAuthorityBytes != previousAuthorityBytes {
            try files.replace(restoredAuthorityBytes, at: HelperApprovalState.fileName)
        }
    }
    private static func lines(_ files: any HelperFileIO, _ name: String) throws -> [HelperJSON] {
        guard let data = try files.read(name), !data.isEmpty else { return [] }
        let end = data.lastIndex(of: 10).map { data.distance(from: data.startIndex, to: $0) + 1 } ?? 0
        var rows = [HelperJSON]()
        for line in data.prefix(end).split(separator: 10, omittingEmptySubsequences: false).dropLast() {
            do { rows.append(try HelperJSON.decode(Data(line))) } catch { throw HelperError.corruptStore }
        }
        if end < data.count { try files.truncate(name, to: end) }
        return rows
    }
    static func billing(_ event: HelperJSON) -> String { event["billing"].string ?? "apiKey" }
    static func askedBy(_ event: HelperJSON) -> String { event["askedBy"].string ?? event["issuer"].string ?? "" }
    private static func normalizedLedger(_ raw: HelperJSON, in ledger: [String: HelperJSON]) throws -> (
        HelperJSON, HelperJSON?
    ) {
        try validateLedgerFields(raw)
        let event = raw["event"]
        let reserve = event["reservedNanoUSD"] != .null
        let other = ledger[event["attemptID"].string! + (reserve ? ":settle" : ":reserve")]
        let rate = (reserve ? event : other?["event"] ?? .null)["rateSnapshot"]
        let version = rate == .null ? nil : try HelperRules.digest(rate)
        func normalize(_ row: HelperJSON) throws -> HelperJSON {
            guard let version, row["event"]["rateVersion"].string != version else { return row }
            let escaped = try rate.text().replacingOccurrences(of: "/", with: "\\/")
            let legacy = SHA256.hash(data: Data(escaped.utf8)).map { String(format: "%02x", $0) }.joined()
            guard row["event"]["rateVersion"].string == legacy else { throw HelperError.corruptStore }
            return row.setting("event", row["event"].setting("rateVersion", .string(version)))
        }
        let row = try normalize(raw)
        let matched = try other.map(normalize)
        return (row, matched)
    }
    private static func validateLedgerFields(_ row: HelperJSON) throws {
        do {
            try HelperWire.closed(row, ["sequence", "event"])
            guard let sequence = row["sequence"].uint, sequence > 0 else { throw HelperError.invalid }
            let e = row["event"]
            try HelperWire.uuid(e["attemptID"])
            try HelperWire.uuid(e["issuer"])
            try HelperWire.month(e["month"])
            guard e["v"].int == 1, let id = e["id"].string, let attempt = e["attemptID"].string,
                ["apiKey", "chatgptPlan"].contains(billing(e))
            else { throw HelperError.invalid }
            if e.object?["billing"] != nil { guard e["billing"].string != nil else { throw HelperError.invalid } }
            if e.object?["askedBy"] != nil { try HelperWire.uuid(e["askedBy"]) }
            let additions = ["billing", "askedBy"].filter { e.object?[$0] != nil }
            let plan = billing(e) == "chatgptPlan"
            try HelperWire.bounded(e["rateVersion"])
            if id == attempt + ":reserve" {
                try HelperWire.closed(
                    e,
                    [
                        "v", "id", "attemptID", "issuer", "month", "questionID", "conversationID", "purpose",
                        "admittedAtUtcMs", "model", "effort", "tier", "rateVersion", "rateSnapshot", "maxOutputTokens",
                        "inputBound", "inputBoundProven", "reservedNanoUSD",
                    ] + additions)
                try HelperWire.uuid(e["questionID"])
                try HelperWire.uuid(e["conversationID"])
                try HelperWire.bounded(e["model"])
                if e["effort"] != .null { try HelperWire.bounded(e["effort"]) }
                guard HelperQuestion.purposes.contains(e["purpose"].string ?? ""), e["admittedAtUtcMs"].uint != nil,
                    e["reservedNanoUSD"].uint != nil,
                    let input = e["inputBound"].int, (0...HelperLimits.inputTokens).contains(input),
                    e["inputBoundProven"].bool != nil
                else { throw HelperError.invalid }
                if plan {
                    guard e["reservedNanoUSD"].uint == 0, e["maxOutputTokens"] == .null, e["tier"] == .null,
                        e["rateSnapshot"] == .null, e["rateVersion"].string == "chatgptPlan"
                    else { throw HelperError.invalid }
                } else {
                    guard e["tier"].string == "default", let output = e["maxOutputTokens"].int, output >= 4000 else {
                        throw HelperError.invalid
                    }
                    let rate = try e["rateSnapshot"].decoded(HelperPrice.self)
                    _ = try HelperMoney.rates(rate, input: input)
                    guard rate.id == e["model"].string, rate.tier == "default" else { throw HelperError.invalid }
                }
            } else if id == attempt + ":settle" {
                try HelperWire.closed(
                    e,
                    [
                        "v", "id", "attemptID", "issuer", "month", "responseID", "finishedAtUtcMs", "outcome",
                        "responseModel", "responseTier", "usage", "chargedNanoUSD", "rateVersion",
                    ] + additions + (e.object?["purpose"] == nil ? [] : ["purpose"]))
                if e.object?["purpose"] != nil, !HelperQuestion.purposes.contains(e["purpose"].string ?? "") {
                    throw HelperError.invalid
                }
                guard e["chargedNanoUSD"].uint != nil, e["finishedAtUtcMs"].uint != nil,
                    ["completed", "incomplete", "refused", "failed", "rejectedBeforeGeneration"].contains(
                        e["outcome"].string ?? "")
                else { throw HelperError.invalid }
                if plan && e["chargedNanoUSD"].uint != 0 { throw HelperError.invalid }
                for k in ["responseID", "responseModel", "responseTier"] where e[k] != .null {
                    try HelperWire.bounded(e[k])
                }
                if e["usage"] == .null {
                    guard plan || (e["outcome"].string == "rejectedBeforeGeneration" && e["chargedNanoUSD"].uint == 0)
                    else { throw HelperError.invalid }
                } else {
                    try HelperWire.closed(
                        e["usage"],
                        ["input", "cached", "write30m", "write12h", "output", "reasoning"]
                            + (e["usage"].object?["webSearchCalls"] == nil ? [] : ["webSearchCalls"]))
                    let u = try e["usage"].decoded(HelperUsage.self)
                    guard
                        [u.input, u.cached, u.write30m, u.write12h, u.output, u.reasoning, u.webSearchCalls].allSatisfy(
                            { (0...10_000_000).contains($0) }), u.cached + u.write30m + u.write12h <= u.input,
                        u.reasoning <= u.output
                    else { throw HelperError.invalid }
                }
            } else {
                throw HelperError.invalid
            }
        } catch { throw HelperError.corruptStore }
    }
    private static func validatePair(_ a: HelperJSON, _ b: HelperJSON) throws {
        guard a["issuer"] == b["issuer"], a["month"] == b["month"], a["rateVersion"] == b["rateVersion"],
            billing(a) == billing(b), (a["askedBy"] == .null || b["askedBy"] == .null || askedBy(a) == askedBy(b))
        else { throw HelperError.corruptStore }
        let reserve = a["reservedNanoUSD"] != .null ? a : b
        let settle = a["chargedNanoUSD"] != .null ? a : b
        if settle["purpose"] != .null, settle["purpose"] != reserve["purpose"] { throw HelperError.corruptStore }
        if billing(a) == "chatgptPlan" {
            guard reserve["reservedNanoUSD"].uint == 0, settle["chargedNanoUSD"].uint == 0 else {
                throw HelperError.corruptStore
            }
            return
        }
        if settle["usage"] != .null {
            let price = try reserve["rateSnapshot"].decoded(HelperPrice.self)
            let usage = try settle["usage"].decoded(HelperUsage.self)
            guard settle["responseTier"].string == "default",
                try HelperMoney.cost(usage, price: price) == settle["chargedNanoUSD"].uint
            else { throw HelperError.corruptStore }
        }
    }
    private static func validateChange(_ row: HelperJSON, previous: HelperJSON?) throws {
        do {
            let required = [
                "v", "operationID", "originInstallationID", "targetInstallationID", "peerBinding", "target", "request",
                "conversationID", "answerID", "proposalID", "mode", "autoSlot", "actionID", "canonicalGroups", "value",
                "before", "observedAfter", "state", "completion", "verification", "acceptedAtUtcMs", "startedAtUtcMs",
                "resultAtUtcMs", "rollback", "undoOf", "errorCode",
            ]
            guard let object = row.object, required.allSatisfy({ object[$0] != nil }), row["v"].int == 1,
                row["request"].object != nil, row["acceptedAtUtcMs"].uint != nil,
                ["manual", "auto", "undo", "autoUndo"].contains(row["mode"].string ?? ""),
                let groups = row["canonicalGroups"].array, !groups.isEmpty, groups.allSatisfy({ $0.string != nil })
            else { throw HelperError.invalid }
            for key in ["operationID", "originInstallationID", "targetInstallationID"] { try HelperWire.uuid(row[key]) }
            for key in ["conversationID", "answerID", "undoOf", "undoneBy"] where row[key] != .null {
                try HelperWire.uuid(row[key])
            }
            let target = try row["target"].decoded(HelperTarget.self)
            guard target.installation == row["targetInstallationID"].string,
                target.peerBinding == row["peerBinding"].string
            else { throw HelperError.invalid }
            if row["autoSlot"] != .null {
                guard let slot = row["autoSlot"].int, (0...2).contains(slot) else { throw HelperError.invalid }
            }
            for key in ["startedAtUtcMs", "appliedAtUtcMs", "resultAtUtcMs"] where row[key] != .null {
                guard row[key].uint != nil else { throw HelperError.invalid }
            }
            for key in ["before", "intendedAfter", "observedAfter"] where row[key] != .null {
                let bundle = try row[key].decoded(SettingBundle.self)
                guard bundle.schemaVersion == 1, bundle.values.object != nil, !bundle.groupID.isEmpty else {
                    throw HelperError.invalid
                }
            }
            if row["rollback"] != .null {
                let rollback = row["rollback"]
                guard rollback.object != nil, rollback["eligible"].bool != nil, rollback["connectedBefore"].bool != nil,
                    rollback["peerBinding"].string != nil,
                    rollback["bootID"].string != nil, rollback["deadlineUtcMs"].uint != nil,
                    rollback["monotonicDeadlineMs"].uint != nil, rollback["state"].string != nil
                else { throw HelperError.invalid }
            }
            var receipt = HelperJSON.object(
                Dictionary(
                    uniqueKeysWithValues: [
                        "operationID", "state", "completion", "verification", "actionID", "resultAtUtcMs", "errorCode",
                    ].map { ($0, row[$0]) }))
            receipt = receipt.setting("observedAfter", .null).setting("undoAvailable", .bool(false)).setting(
                "rollbackState", row["rollback"]["state"])
            if row["peerRunID"] != .null {
                if ["refusedBeforeStart", "cancelledBeforeStart", "cancelling", "needsUser"].contains(
                    receipt["state"].string ?? "")
                {
                    receipt = receipt.setting("state", .string("failed"))
                }
                try HelperWire.uuid(row["peerRunID"])
            }
            try HelperWire.receipt(receipt)
            if let previous {
                for key in [
                    "originInstallationID", "targetInstallationID", "peerBinding", "target", "actionID", "mode",
                    "undoOf",
                ] where previous[key] != row[key] { throw HelperError.corruptStore }
            }
        } catch { throw HelperError.corruptStore }
    }
    private func recover() throws {
        guard failed else { return }
        try rewrite(
            ledger.values.sorted { ($0["sequence"].uint ?? 0) < ($1["sequence"].uint ?? 0) }, file: "ledger.jsonl")
        try rewrite(changes().reversed(), file: "journal.jsonl")
        failed = false
    }
    private func append(_ row: HelperJSON, file: String) throws {
        try recover()
        do {
            var bytes = try row.data()
            bytes.append(10)
            try io.sync { try files.append(bytes, to: file) }
        } catch {
            failed = true
            throw HelperError.storeError
        }
    }
    private func saveSettings(_ value: HelperJSON) throws {
        try recover()
        do {
            try io.sync { try files.replace(value.data(), at: "settings.json") }
            settings = value
        } catch {
            failed = true
            throw HelperError.storeError
        }
    }
    private func saveAuthority(_ value: HelperApprovalState) throws {
        try recover()
        var next = value
        for index in next.runs.indices where next.runs[index].admitsWork && next.runs[index].epochs != next.epochs {
            next.closeRun(
                at: index, reason: next.runs[index].stopEpoch != next.epochs.stopEpoch ? "stopped" : "epochChanged",
                now: clock.utc())
        }
        next.retainRunReceipts(now: clock.utc())
        let closed = next.runs.filter { $0.state == .closed }
        let nextHistory = closed.isEmpty ? runHistory : runHistory.archiving(closed, limit: runLimits.closedRuns)
        next.runs.removeAll { $0.state == .closed }
        do {
            try io.sync {
                if !closed.isEmpty, nextHistory != runHistory {
                    try files.replace(HelperJSON.from(nextHistory).data(), at: HelperRunHistory.fileName)
                }
                try files.replace(HelperJSON.from(next).data(), at: HelperApprovalState.fileName)
            }
            approvalState = next
            runHistory = nextHistory
            for id in Array(runEvidence.keys) where !next.runs.contains(where: { $0.runID == id && $0.admitsWork }) {
                runEvidence.removeValue(forKey: id)?.close()
            }
        } catch {
            failed = true
            throw HelperError.storeError
        }
    }
    func localAuthority() -> HelperLocalAuthority {
        approvalState.snapshot(
            applyMode: setting("applyMode").string ?? "suggestOnly", resetNoticePending: resetNoticePending)
    }
    func acknowledgeAuthorityReset() { resetNoticePending = false }
    func selectMode(_ mode: HelperEffectiveMode) throws {
        if mode == .fullAuthority {
            try setFullAuthority(true)
        } else {
            try editSetting("applyMode", value: .string(mode.rawValue))
        }
    }
    func setFullAuthority(_ enabled: Bool) throws {
        guard approvalState.fullAuthority != enabled else { return }
        var next = approvalState
        next.setSwitch(authority: enabled)
        try saveAuthority(next)
    }
    func setShellEnabled(_ enabled: Bool) throws {
        guard approvalState.shellEnabled != enabled else { return }
        var next = approvalState
        next.setSwitch(shell: enabled)
        try saveAuthority(next)
    }
    func setApprovalMode(_ mode: HelperApprovalMode) throws {
        var next = approvalState
        try next.setApproval(mode: mode)
        try saveAuthority(next)
    }
    func setJudge(model: String?, effort: String?) throws {
        var next = approvalState
        try next.setApproval(
            mode: model == nil ? .askEachTime : nil, model: .some(model), effort: .some(model == nil ? nil : effort))
        try saveAuthority(next)
    }
    func authorityEvent(_ event: HelperAuthorityEvent) throws {
        var next = approvalState
        next.event(event)
        try saveAuthority(next)
    }
    func standingGrants() -> [HelperGrantListItem] {
        approvalState.grants.filter { $0.revokedAtUtcMs == nil }.map {
            .init(
                grant: $0, display: approvalState.grantDisplays[$0.grantID]!,
                matchesCurrentPolicies: $0.authorityPolicyHash == authorityPolicyHash
                    && $0.shellPolicyHash == shellPolicyHash)
        }
    }
    func authorizationUses() -> [AuthorizationUse] { approvalState.uses }
    func createStandingGrant(
        context: HelperApprovalContext, redactedLabel: String, display: HelperGrantDisplay,
        expectedEpochs: HelperEpochs? = nil
    ) throws -> StandingGrant {
        try context.validate(installation: installationID)
        if let expectedEpochs, expectedEpochs != approvalState.epochs { throw HelperError.cancelled }
        var next = approvalState
        let grant = try next.createGrant(
            context: context, label: redactedLabel, display: display, id: uuid(), now: clock.utc())
        try saveAuthority(next)
        return grant
    }
    func revokeStandingGrant(_ id: String) throws {
        var next = approvalState
        next.revoke([id], now: clock.utc())
        try saveAuthority(next)
    }
    func revokeAllStandingGrants() throws {
        var next = approvalState
        next.revoke(Set(next.grants.map(\.grantID)), now: clock.utc())
        try saveAuthority(next)
    }
    func matchingStandingGrant(context: HelperApprovalContext) throws -> StandingGrant? {
        try context.validate(installation: installationID)
        return try approvalState.matchingGrant(context)
    }
    func authorize(
        _ request: HelperAuthorizationRequest, grantID: String? = nil, redactedLabel: String,
        expectedEpochs: HelperEpochs? = nil
    ) throws -> AuthorizationUse {
        try request.context.validate(installation: installationID)
        try request.validate()
        do { _ = try liveRun(request.runID) } catch {
            throw error as? HelperError == .storeError ? HelperError.storeError : HelperError.forbidden
        }
        if let expectedEpochs, expectedEpochs != approvalState.epochs { throw HelperError.cancelled }
        var next = approvalState
        let use = try next.authorize(request, grantID: grantID, label: redactedLabel, id: uuid(), now: clock.utc())
        if let index = next.runs.firstIndex(where: { $0.runID == request.runID }) {
            next.runs[index].state = .waitingApproval
            next.runs[index].progressRevision += 1
        }
        try saveAuthority(next)
        return use
    }
    func consumeAuthorization(_ id: String, request: HelperAuthorizationRequest) throws -> AuthorizationUse {
        try prepareRunOperation(
            request.runID, operationID: request.operationID, kind: .shell, authorizationID: id, request: request
        ).authorizationUse!
    }
    func sharedSettings(minor: Int = 1) -> HelperJSON {
        .object(
            (settings["shared"].object ?? [:]).filter {
                minor >= 1 || !["credentialOrder", "webSearchEnabled"].contains($0.key)
            })
    }
    func setting(_ key: String) -> HelperJSON { settings["shared"][key]["value"] }
    func defaultAccount() -> HelperBilling? { settings["defaultAccount"].string.flatMap(HelperBilling.init(rawValue:)) }
    func firstAccount() -> HelperBilling {
        defaultAccount() ?? (setting("credentialOrder").string == "apiKey" ? .apiKey : .chatgptPlan)
    }
    func defaultModelSelection() -> HelperDefaultModelSelection {
        let value = setting("defaultModelEffort")
        return .init(model: value["model"].string!, effort: value["effort"].string!, account: defaultAccount())
    }
    func setDefaultModel(model: String, effort: String, account: HelperBilling?) throws {
        let shared = try editingSetting(
            "defaultModelEffort", value: .object(["model": .string(model), "effort": .string(effort)]))
        try saveSettings(
            settingsApplying(shared)
                .setting("defaultAccount", account.map { .string($0.rawValue) } ?? .null)
                .setting(
                    "defaultAccountEditedAtUtcMs",
                    account == nil ? .null : shared["defaultModelEffort"]["editedAtUtcMs"]))
    }
    static func validateSettings(_ shared: HelperJSON) throws {
        let keys = Set(shared.object?.keys ?? [:].keys)
        let legacy: Set<String> = ["monthlyLimit", "perQuestionCap", "applyMode", "defaultModelEffort", "logWindow"]
        guard legacy.isSubset(of: keys), keys.isSubset(of: legacy.union(["credentialOrder", "webSearchEnabled"])) else {
            throw HelperError.invalid
        }
        if shared["credentialOrder"] != .null,
            !(["plan", "apiKey"].contains(shared["credentialOrder"]["value"].string ?? ""))
        {
            throw HelperError.invalid
        }
        if shared["webSearchEnabled"] != .null, shared["webSearchEnabled"]["value"].bool == nil {
            throw HelperError.invalid
        }
        for field in shared.object!.values {
            try HelperWire.closed(field, ["stamp", "value", "editedAtUtcMs"])
            try HelperWire.closed(field["stamp"], ["counter", "writer"])
            try HelperWire.uuid(field["stamp"]["writer"])
            guard field["stamp"]["counter"].uint != nil, field["stamp"]["writer"].string != nil,
                field["editedAtUtcMs"].uint != nil
            else { throw HelperError.invalid }
        }
        try HelperWire.closed(shared["defaultModelEffort"]["value"], ["model", "effort"])
        guard shared["monthlyLimit"]["value"].uint != nil, shared["perQuestionCap"]["value"].uint != nil,
            ["suggestOnly", "auto"].contains(shared["applyMode"]["value"].string ?? ""),
            ["30m", "2h", "today"].contains(shared["logWindow"]["value"].string ?? ""),
            let model = shared["defaultModelEffort"]["value"]["model"].string, model.utf8.count <= 128,
            let effort = shared["defaultModelEffort"]["value"]["effort"].string, effort.utf8.count <= 128
        else { throw HelperError.invalid }
    }
    func editSetting(_ key: String, value: HelperJSON) throws {
        let shared = try editingSetting(key, value: value)
        if key == "applyMode" { try setFullAuthority(false) }
        try saveSettings(settingsApplying(shared))
    }
    private func editingSetting(_ key: String, value: HelperJSON) throws -> HelperJSON {
        guard settings["shared"][key].object != nil else { throw HelperError.invalid }
        let maximum = settings["shared"].object!.values.compactMap { $0["stamp"]["counter"].uint }.max() ?? 0
        let field = HelperJSON.object([
            "stamp": .object(["counter": .string(String(maximum + 1)), "writer": .string(installationID)]),
            "value": value, "editedAtUtcMs": .string(String(clock.utc())),
        ])
        let shared = settings["shared"].setting(key, field)
        try Self.validateSettings(shared)
        return shared
    }
    func mergeSettings(_ peer: HelperJSON) throws {
        try Self.validateSettings(peer)
        var shared = settings["shared"]
        for (key, remote) in peer.object! {
            let local = shared[key]
            let a = remote["stamp"]["counter"].uint!
            let b = local["stamp"]["counter"].uint!
            if a > b || (a == b && remote["stamp"]["writer"].string! > local["stamp"]["writer"].string!) {
                shared = shared.setting(key, remote)
            }
        }
        if shared != settings["shared"] { try saveSettings(settingsApplying(shared)) }
    }
    private func settingsApplying(_ shared: HelperJSON) -> HelperJSON {
        let cap = shared["perQuestionCap"]["value"].uint!
        let caps = (settings["questionCaps"].object ?? [:]).mapValues { HelperJSON.string(String(min($0.uint!, cap))) }
        let next = settings.setting("shared", shared).setting("questionCaps", .object(caps))
        guard defaultAccount() != nil else { return next }
        let selectedAt =
            settings["defaultAccountEditedAtUtcMs"].uint ?? settings["shared"]["defaultModelEffort"]["editedAtUtcMs"]
            .uint!
        let order = shared["credentialOrder"]
        let stamp = order["stamp"]
        if stamp["counter"].uint != 0, stamp != settings["shared"]["credentialOrder"]["stamp"],
            let orderedAt = order["editedAtUtcMs"].uint,
            stamp["writer"].string == installationID || orderedAt > selectedAt
                || (orderedAt == selectedAt && order["value"].string == "plan")
        {
            return next.setting("defaultAccount", .null).setting("defaultAccountEditedAtUtcMs", .null)
        }
        return next.setting("defaultAccountEditedAtUtcMs", .string(String(selectedAt)))
    }
    private func contribution(_ event: HelperJSON) -> Int64 {
        guard Self.billing(event) == "apiKey", let reserved = event["reservedNanoUSD"].uint else { return 0 }
        let settlement = ledger[(event["attemptID"].string ?? "") + ":settle"]?["event"]
        return settlement?["chargedNanoUSD"].uint ?? reserved
    }
    func contributions(month: String? = nil, issuer: String? = nil, question: String? = nil) -> Int64 {
        ledger.values.reduce(0) { sum, row in
            let e = row["event"]
            guard (month == nil || e["month"].string == month), (issuer == nil || e["issuer"].string == issuer),
                (question == nil || e["questionID"].string == question)
            else { return sum }
            return sum + contribution(e)
        }
    }
    func remaining(month: String, shared: Bool) -> Int64 {
        let limit = setting("monthlyLimit").uint!
        if shared { return limit - contributions(month: month) }
        let exchange = settings["exchanges"][month]
        return (limit - (exchange["total"].uint ?? 0)) / 2
            - (contributions(month: month, issuer: installationID) - (exchange["own"].uint ?? 0))
    }
    func finishExchange(month: String) throws {
        let baseline = HelperJSON.object([
            "total": .string(String(contributions(month: month))),
            "own": .string(String(contributions(month: month, issuer: installationID))),
            "atUtcMs": .string(String(clock.utc())),
        ])
        try saveSettings(settings.setting("exchanges", settings["exchanges"].setting(month, baseline)))
    }
    private func questionCap(_ plan: HelperAttemptPlan) -> Int64 {
        min(
            Int64(plan.question.capNanoUSD) ?? 0, setting("perQuestionCap").uint!,
            settings["questionCaps"][plan.question.id].uint ?? Int64.max)
    }
    func sampleCost(model: HelperModel, output: Int64) throws -> HelperJSON {
        let searches = setting("webSearchEnabled").bool == false ? 0 : webSearchPrice.estimatedCallsPerRequest
        let usage = HelperUsage(
            input: 30000 + searches * webSearchPrice.estimatedContentTokensPerCall, cached: 15000,
            write30m: model.explicitCache ? 5000 : 0, output: output, webSearchCalls: searches)
        var price = model.price
        if searches > 0 { price.webSearchUSDPerCall = webSearchPrice.callUSD }
        return .object([
            "nanoUSD": .string(String(try HelperMoney.cost(usage, price: price))), "usage": try HelperJSON.from(usage),
            "estimated": .bool(true),
        ])
    }
    func estimate(_ plan: HelperAttemptPlan) throws -> (output: Int64, amount: Int64) {
        let budget = remaining(month: HelperClock.month(clock.utc()), shared: plan.shared)
        let questionLeft = questionCap(plan) - contributions(question: plan.question.id)
        let computed: (output: Int64, amount: Int64)
        do {
            let searches = plan.webSearchEnabled ? webSearchPrice.estimatedCallsPerRequest : 0
            let toolCost = try HelperMoney.nano(Decimal(searches) * HelperMoney.decimal(webSearchPrice.callUSD))
            let tokens = plan.input + searches * webSearchPrice.estimatedContentTokensPerCall
            let reserved = try HelperMoney.reservation(
                input: tokens, model: plan.model, available: min(budget, questionLeft) - toolCost,
                outputCeiling: plan.outputCeiling)
            computed = (reserved.output, reserved.amount + toolCost)
        } catch HelperError.questionLimit {
            throw budget <= questionLeft ? HelperError.monthlyLimit : HelperError.questionLimit
        }
        if let previous = plan.largerThan, computed.output <= previous { throw HelperError.unavailable }
        return computed
    }
    func reserveForInference(_ plan: HelperAttemptPlan, allowTools: Bool) throws -> HelperReservation? {
        let current = try estimate(plan)
        if allowTools {
            let questionLeft = questionCap(plan) - contributions(question: plan.question.id)
            do {
                _ = try HelperMoney.reservation(
                    input: plan.input, model: plan.model, available: questionLeft - current.amount, outputCeiling: 4000)
            } catch HelperError.questionLimit { return nil }
        }
        return try reserve(plan)
    }
    func reserve(_ plan: HelperAttemptPlan) throws -> HelperReservation {
        guard HelperQuestion.purposes.contains(plan.question.purpose) else { throw HelperError.invalid }
        let now = clock.utc()
        let month = HelperClock.month(now)
        let cap = questionCap(plan)
        if settings["questionCaps"][plan.question.id].uint != cap {
            try saveSettings(
                settings.setting(
                    "questionCaps", settings["questionCaps"].setting(plan.question.id, .string(String(cap)))))
        }
        let computed = try estimate(plan)
        var snapshot = plan.model.price
        if plan.webSearchEnabled { snapshot.webSearchUSDPerCall = webSearchPrice.callUSD }
        let id = uuid()
        let rate = try HelperJSON.from(snapshot)
        let event = HelperJSON.object([
            "v": .int(1), "id": .string(id + ":reserve"), "attemptID": .string(id), "issuer": .string(installationID),
            "month": .string(month),
            "billing": .string("apiKey"), "askedBy": .string(plan.askedBy ?? installationID),
            "questionID": .string(plan.question.id), "conversationID": .string(plan.question.conversationID),
            "purpose": .string(plan.question.purpose), "admittedAtUtcMs": .string(String(now)),
            "model": .string(plan.model.id),
            "effort": plan.question.effort.isEmpty || plan.model.efforts.isEmpty
                ? .null : .string(plan.question.effort), "tier": .string("default"),
            "rateVersion": .string(try HelperRules.digest(rate)), "rateSnapshot": rate,
            "maxOutputTokens": .int(computed.output), "inputBound": .int(plan.input), "inputBoundProven": .bool(false),
            "reservedNanoUSD": .string(String(computed.amount)),
        ])
        try issue(event)
        return HelperReservation(id: id, event: event)
    }
    func reservePlan(_ question: HelperQuestion, input: Int64, effort: String?, askedBy: String? = nil) throws
        -> HelperReservation
    {
        guard HelperQuestion.purposes.contains(question.purpose), (0...HelperLimits.inputTokens).contains(input) else {
            throw HelperError.invalid
        }
        let id = uuid()
        let now = clock.utc()
        let event = HelperJSON.object([
            "v": .int(1), "id": .string(id + ":reserve"), "attemptID": .string(id), "issuer": .string(installationID),
            "month": .string(HelperClock.month(now)),
            "billing": .string("chatgptPlan"), "askedBy": .string(askedBy ?? installationID),
            "questionID": .string(question.id), "conversationID": .string(question.conversationID),
            "purpose": .string(question.purpose),
            "admittedAtUtcMs": .string(String(now)), "model": .string(question.model),
            "effort": effort.map(HelperJSON.string) ?? .null, "tier": .null, "rateVersion": .string("chatgptPlan"),
            "rateSnapshot": .null,
            "maxOutputTokens": .null, "inputBound": .int(input), "inputBoundProven": .bool(false),
            "reservedNanoUSD": .string("0"),
        ])
        try issue(event)
        return .init(id: id, event: event)
    }
    func settlePlan(_ id: String, response: HelperJSON?, outcome: String) throws {
        guard let reserve = ledger[id + ":reserve"]?["event"], Self.billing(reserve) == "chatgptPlan" else {
            throw HelperError.notFound
        }
        let usage: HelperUsage?
        if response?["status"].string == "failed" {
            usage = response.flatMap {
                try? HelperMoney.usage(
                    $0["usage"], explicitCache: false, webSearchCalls: HelperHostedWebSearch.calls(in: $0))
            }
        } else {
            usage = try response.map {
                try HelperMoney.usage(
                    $0["usage"], explicitCache: false, webSearchCalls: HelperHostedWebSearch.calls(in: $0))
            }
        }
        let event = HelperJSON.object([
            "v": .int(1), "id": .string(id + ":settle"), "attemptID": .string(id), "issuer": .string(installationID),
            "month": reserve["month"],
            "billing": .string("chatgptPlan"), "askedBy": .string(Self.askedBy(reserve)), "purpose": reserve["purpose"],
            "responseID": response?["id"] ?? .null, "finishedAtUtcMs": .string(String(clock.utc())),
            "outcome": .string(outcome),
            "responseModel": response?["model"] ?? .null, "responseTier": response?["service_tier"] ?? .null,
            "usage": try usage.map(HelperJSON.from) ?? .null, "chargedNanoUSD": .string("0"),
            "rateVersion": reserve["rateVersion"],
        ])
        if let previous = ledger[id + ":settle"]?["event"] {
            guard previous["usage"] == event["usage"], previous["responseID"] == event["responseID"] else {
                throw HelperError.corruptStore
            }
            return
        }
        try issue(event)
    }
    private func issue(_ event: HelperJSON) throws {
        let row = HelperJSON.object(["sequence": .string(String(highWater + 1)), "event": event])
        try append(row, file: "ledger.jsonl")
        highWater += 1
        ledger[event["id"].string!] = row
    }
    func settle(_ id: String, response: HelperJSON?, outcome: String, model: HelperModel, rejected: Bool = false) throws
    {
        guard let reserve = ledger[id + ":reserve"]?["event"] else { throw HelperError.notFound }
        let usage: HelperUsage?
        let cost: Int64
        if rejected {
            usage = nil
            cost = 0
        } else {
            guard let response, let actual = response["model"].string, ([model.id] + model.snapshots).contains(actual),
                response["service_tier"].string == "default"
            else { throw HelperError.priceUnknown }
            usage = try HelperMoney.usage(
                response["usage"], explicitCache: model.explicitCache,
                webSearchCalls: HelperHostedWebSearch.calls(in: response))
            cost = try HelperMoney.cost(usage!, price: reserve["rateSnapshot"].decoded(HelperPrice.self))
        }
        let event = HelperJSON.object([
            "v": .int(1), "id": .string(id + ":settle"), "attemptID": .string(id), "issuer": .string(installationID),
            "month": reserve["month"],
            "billing": .string(Self.billing(reserve)), "askedBy": .string(Self.askedBy(reserve)),
            "purpose": reserve["purpose"], "responseID": response?["id"] ?? .null,
            "finishedAtUtcMs": .string(String(clock.utc())), "outcome": .string(outcome),
            "responseModel": response?["model"] ?? .null,
            "responseTier": response?["service_tier"] ?? .null, "usage": try usage.map(HelperJSON.from) ?? .null,
            "chargedNanoUSD": .string(String(cost)), "rateVersion": reserve["rateVersion"],
        ])
        if let prior = ledger[id + ":settle"]?["event"] {
            guard prior["usage"] == event["usage"], prior["chargedNanoUSD"] == event["chargedNanoUSD"],
                prior["responseID"] == event["responseID"]
            else { throw HelperError.corruptStore }
            return
        }
        try issue(event)
    }
    func merge(_ rows: [HelperJSON], issuer: String, month: String) throws {
        guard rows.count <= 32 else { throw HelperError.tooLarge }
        for raw in rows {
            let (row, other) = try Self.normalizedLedger(raw, in: ledger)
            let e = row["event"]
            guard e["issuer"].string == issuer, e["month"].string == month else { throw HelperError.wrongPeer }
            let id = e["id"].string!
            if let previous = ledger[id] {
                guard Self.sameLedger(previous, row) else { throw HelperError.corruptStore }
                let enriched = previous.setting(
                    "event", .object(previous["event"].object!.merging(e.object!) { old, _ in old }))
                if let other { try Self.validatePair(enriched["event"], other["event"]) }
                if enriched != previous {
                    try append(enriched, file: "ledger.jsonl")
                    ledger[id] = enriched
                }
                continue
            }
            if let other { try Self.validatePair(e, other["event"]) }
            if ledger.values.contains(where: {
                $0["event"]["issuer"] == e["issuer"] && $0["sequence"] == row["sequence"]
            }) {
                throw HelperError.corruptStore
            }
            try append(row, file: "ledger.jsonl")
            ledger[id] = row
            if let other { ledger[other["event"]["id"].string!] = other }
        }
    }
    private static func projectLedger(_ row: HelperJSON, minor: Int) -> HelperJSON {
        guard minor == 0 else { return row }
        let event = row["event"]
        let removed: Set<String> =
            event["reservedNanoUSD"] == .null ? ["billing", "askedBy", "purpose"] : ["billing", "askedBy"]
        return row.setting("event", .object(event.object!.filter { !removed.contains($0.key) }))
    }
    private static func withoutUnusedSearches(_ event: HelperJSON) -> HelperJSON {
        guard event["usage"]["webSearchCalls"].int == 0, let usage = event["usage"].object else { return event }
        return event.setting("usage", .object(usage.filter { $0.key != "webSearchCalls" }))
    }
    private static func sameLedger(_ a: HelperJSON, _ b: HelperJSON) -> Bool {
        guard billing(a["event"]) == billing(b["event"]) else { return false }
        var left = a["event"]
        var right = b["event"]
        for key in ["billing", "askedBy", "purpose"] {
            if left[key] == .null { left = left.setting(key, right[key]) }
            if right[key] == .null { right = right.setting(key, left[key]) }
        }
        left = withoutUnusedSearches(left)
        right = withoutUnusedSearches(right)
        return a.setting("event", left) == b.setting("event", right)
    }
    func page(month: String, after: Int64, limit: Int = 32, minor: Int = 1) -> [HelperJSON] {
        let rows = ledger.values.filter {
            (minor >= 1 || Self.billing($0["event"]) == "apiKey") && $0["event"]["issuer"].string == installationID
                && $0["event"]["month"].string == month && $0["sequence"].uint! > after
        }.sorted { $0["sequence"].uint! < $1["sequence"].uint! }
        var result = [HelperJSON]()
        for raw in rows.prefix(limit) {
            let row = Self.projectLedger(raw, minor: minor)
            if (try? HelperJSON.array(result + [row]).data().count) ?? Int.max > 40 * 1024 { break }
            result.append(row)
        }
        return result
    }
    func openReservationMonths(issuer: String) -> Set<String> {
        Set(
            ledger.values.map { $0["event"] }.filter {
                $0["reservedNanoUSD"] != .null && $0["issuer"].string == issuer
                    && ledger[($0["attemptID"].string ?? "") + ":settle"] == nil
            }.compactMap { $0["month"].string })
    }
    func months() -> [String] { Set(ledger.values.compactMap { $0["event"]["month"].string }).sorted() }
    func entries() -> [HelperJSON] {
        ledger.values.sorted { $0["sequence"].uint! < $1["sequence"].uint! }.map { row in
            row.setting(
                "event",
                row["event"].setting("billing", .string(Self.billing(row["event"]))).setting(
                    "askedBy", .string(Self.askedBy(row["event"]))))
        }
    }
    func changes() -> [HelperJSON] {
        journal.values.sorted { ($0["acceptedAtUtcMs"].uint ?? 0) > ($1["acceptedAtUtcMs"].uint ?? 0) }
    }
    func change(_ id: String) -> HelperJSON? { journal[id] }
    func changeSnapshot() -> (rows: [HelperJSON], byID: [String: HelperJSON]) { (changes(), journal) }
    func recordChange(_ value: HelperJSON) throws {
        let id = value["operationID"].string ?? ""
        let previous = journal[id]
        try Self.validateChange(value, previous: previous)
        do { try append(value, file: "journal.jsonl") } catch {
            if let previous {
                let owner = previous["targetInstallationID"].string == installationID
                let peerWork = owner && previous["peerRunID"] != .null && previous["peerFinished"].bool != true
                if ["accepted", "prepared", "applying"].contains(previous["state"].string ?? "")
                    || previous["verification"].string == "pending" || peerWork
                {
                    var closed = unconfirmed(previous, code: .storeError)
                    if owner, previous["startedAtUtcMs"] == .null {
                        closed = closed.setting("state", .string(peerWork ? "refusedBeforeStart" : "failed"))
                            .setting("completion", .string("confirmed")).setting("rollback", .null).setting(
                                "autoSlot", .null)
                    }
                    if peerWork { closed = closed.setting("peerFinished", .bool(true)) }
                    journal[id] = closed
                }
            }
            throw error
        }
        journal[id] = value
    }
    private func unconfirmed(_ row: HelperJSON, code: HelperError) -> HelperJSON {
        let ended = HelperJSON.string(String(clock.utc()))
        func unknown(_ value: HelperJSON) -> HelperJSON {
            value.setting("state", .string("unknown")).setting("completion", .string("unknown")).setting(
                "verification", .string("unavailable")
            )
            .setting("errorCode", .string(code.rawValue)).setting("resultAtUtcMs", ended)
        }
        return row["receipt"] == .null ? unknown(row) : unknown(row).setting("receipt", unknown(row["receipt"]))
    }
    func unconfirmedUndo(_ id: String) throws -> HelperJSON {
        guard let row = journal[id] else { throw HelperError.notFound }
        guard ["accepted", "prepared", "applying"].contains(row["state"].string ?? "") else { return row["receipt"] }
        let ended = unconfirmed(row, code: .unavailable)
        try recordChange(ended)
        return ended["receipt"]
    }
    func beginPeerCancellation(operationID: String) throws -> HelperJSON? {
        guard let current = journal[operationID] else { throw HelperError.notFound }
        guard current["peerTerminal"].bool != true, current["receipt"]["cancellationAcknowledged"].bool != true else {
            return nil
        }
        let base =
            current["receipt"].object != nil
            ? current["receipt"]
            : .object([
                "schemaVersion": .int(3), "operationID": current["operationID"], "runID": current["peerRunID"],
                "actionID": current["actionID"],
                "verification": .string("notRequested"), "observedAfter": .null, "undoAvailable": .bool(false),
                "rollbackState": .null,
                "errorCode": .string("cancelled"), "restore": .array([]), "observationIDs": .array([]),
                "verificationReason": .null, "cancellationAcknowledged": .bool(false),
            ])
        let receipt = base.setting("state", .string("cancelling")).setting("completion", .null).setting(
            "resultAtUtcMs", .null)
        let row = current.setting("cancelRequested", .bool(true)).setting("state", .string("cancelling")).setting(
            "receipt", receipt)
        try recordChange(row)
        return row
    }
    func preparePeerRequest(operationID: String) throws -> HelperJSON {
        try Task.checkCancellation()
        guard let current = journal[operationID], let runID = current["peerRunID"].string else {
            throw HelperError.notFound
        }
        _ = try liveRun(runID)
        let body = current["wireRequest"]
        try recordChange(current.setting("wireRequest", body))
        return body
    }
    func importPeerReceipt(_ receipt: HelperJSON, operationID: String, unknownOutcome: Bool = false) throws
        -> HelperJSON
    {
        try HelperWire.receiptV3(receipt)
        guard let current = journal[operationID], receipt["operationID"] == current["operationID"],
            receipt["actionID"] == current["actionID"], receipt["runID"] == current["peerRunID"]
        else { throw HelperError.invalid }
        let terminal =
            !["accepted", "prepared", "applying", "cancelling"].contains(receipt["state"].string ?? "")
            && receipt["verification"].string != "pending"
        let acknowledged =
            current["receipt"]["cancellationAcknowledged"].bool == true
            || receipt["cancellationAcknowledged"].bool == true
        let preserveTerminal =
            current["peerTerminal"].bool == true && (!terminal || current["receipt"]["state"] != receipt["state"])
        var effective = (preserveTerminal ? current["receipt"] : receipt).setting(
            "cancellationAcknowledged", .bool(acknowledged))
        if acknowledged, effective["state"].string == "cancelling" {
            let previous = current["receipt"]["state"].string ?? ""
            effective = effective.setting(
                "state", .string(["accepted", "prepared", "applying"].contains(previous) ? previous : "applying"))
        }
        if !terminal, current["state"].string == "applying",
            ["accepted", "prepared"].contains(effective["state"].string ?? "")
        {
            effective = effective.setting("state", .string("applying"))
        }
        let cancelling = current["cancelRequested"].bool == true && !acknowledged && !terminal && !preserveTerminal
        if cancelling { effective = effective.setting("state", .string("cancelling")) }
        var row = current.setting("receipt", effective).setting("state", effective["state"]).setting(
            "verification", effective["verification"]
        )
        .setting("completion", effective["completion"]).setting("resultAtUtcMs", effective["resultAtUtcMs"])
        if terminal && !preserveTerminal { row = row.setting("peerTerminal", .bool(!unknownOutcome)) }
        if unknownOutcome && !preserveTerminal { row = row.setting("unknownOutcome", .bool(true)) }
        try recordChange(row)
        if terminal && !preserveTerminal {
            try finishPeerRunOperation(
                current["peerRunID"].string!, operationID: operationID, receipt: effective,
                target: current["target"].decoded(HelperTarget.self))
        }
        return effective
    }
    private func readConversation(_ id: String) throws -> HelperJSON? {
        guard UUID(uuidString: id) != nil else { throw HelperError.invalid }
        return try io.sync { try files.read("conversations/\(id).json").map(HelperJSON.decodeProvider) }
    }
    private func displayAnswer(_ answer: HelperJSON, questionID: String?, known: [String: String] = [:]) -> HelperJSON {
        var display = HelperRedactor()
        let masked = display.redact(answer, known: known)
        guard let runID = answer["run_summary"]["runID"].string else { return masked }
        let record = run(runID)
        let ids: Set<String> = record?.questionID == questionID ? Set(record?.observationIDs ?? []) : []
        return HelperSecretRedaction.preservingFactIDs(answer, in: masked, evidenceIDs: ids)
    }
    func conversation(_ id: String) throws -> HelperJSON? {
        guard let value = try readConversation(id) else { return nil }
        guard value["answer"] != .null else { return value }
        return value.setting("answer", displayAnswer(value["answer"], questionID: value["questionID"].string))
    }
    func conversationTurns(_ id: String, known: [String: String]) throws -> [HelperJSON] {
        let turns = try readConversation(id)?["turns"].array ?? []
        return try turns.map { turn in
            let items = turn["items"].array ?? []
            let user = items.first { $0["role"].string == "user" }
            let assistant = try items.last(where: { $0["role"].string == "assistant" }).map { message -> HelperJSON in
                let parts = message["content"].array ?? []
                let content = try parts.filter { $0["type"].string == "output_text" }.map { part -> HelperJSON in
                    let decoded = part["text"].string.flatMap { try? HelperJSON.decodeProvider(Data($0.utf8)) }
                    let raw = decoded?.object.map(HelperJSON.object) ?? part["text"]
                    let safe = displayAnswer(raw, questionID: turn["questionID"].string, known: known)
                    return .object(["type": .string("output_text"), "text": .string(try safe.string ?? safe.text())])
                }
                return .object(["role": .string("assistant"), "content": .array(content)])
            }
            return turn.setting("items", .array([user, assistant].compactMap { $0 }))
        }
    }
    func conversationID(new: Bool = false) throws -> String {
        if !new, let id = settings["conversationID"].string, ((try? conversation(id)) ?? nil) != nil,
            (try? correspondence(id)) != nil
        {
            return id
        }
        let id = UUID().uuidString.lowercased()
        try selectConversation(id)
        return id
    }
    func selectConversation(_ id: String) throws {
        try saveSettings(settings.setting("conversationID", .string(id)))
    }
    func saveConversation(_ id: String, value: HelperJSON) throws {
        guard UUID(uuidString: id) != nil else { throw HelperError.invalid }
        let stored = HelperAttachmentReference.storageCopy(value)
        try io.sync { try files.replace(stored.data(), at: "conversations/\(id).json") }
    }
    func conversationAttachmentReferences() throws -> [String: Set<String>?] {
        func references(_ value: HelperJSON) -> Set<String> {
            if let object = value.object {
                var result = Set<String>()
                if let id = object[HelperAttachmentReference.idKey]?.string { result.insert(id) }
                for item in object.values { result.formUnion(references(item)) }
                return result
            }
            if let array = value.array { return array.reduce(into: Set<String>()) { $0.formUnion(references($1)) } }
            return []
        }
        return try io.sync {
            var result = [String: Set<String>?]()
            for name in try files.names(in: "conversations")
            where name.hasSuffix(".json") && !name.hasSuffix(".map.json") {
                let id = String(name.dropLast(5))
                guard UUID(uuidString: id) != nil, let bytes = try files.read("conversations/" + name) else { continue }
                result.updateValue((try? HelperJSON.decodeProvider(bytes)).map(references), forKey: id)
            }
            return result
        }
    }
    func peerInstallation(binding: String) -> String? { settings["peers"][binding].string }
    func learnPeer(installation: String, binding: String) throws {
        try HelperWire.uuid(.string(installation))
        if settings["peers"][binding].string != installation {
            try saveSettings(settings.setting("peers", settings["peers"].setting(binding, .string(installation))))
        }
    }
    func cursor(issuer: String, month: String, direction: String, minor: Int = 0) -> Int64 {
        settings["syncCursors"][(minor >= 1 ? "minor1:" : "") + direction + ":" + issuer + ":" + month].uint ?? 0
    }
    func acknowledge(issuer: String, month: String, sequence: Int64, direction: String, minor: Int = 0) throws {
        let key = (minor >= 1 ? "minor1:" : "") + direction + ":" + issuer + ":" + month
        let current = settings["syncCursors"][key].uint ?? 0
        if direction == "sent", sequence > highWater { throw HelperError.invalid }
        if direction == "sent" ? sequence != current : sequence > current {
            try saveSettings(
                settings.setting("syncCursors", settings["syncCursors"].setting(key, .string(String(sequence)))))
        }
    }
    func acceptChange(_ row: HelperJSON) throws -> HelperJSON {
        let id = row["operationID"].string!
        if let prior = journal[id] {
            guard prior["request"] == row["request"] else { throw HelperError.conflict }
            return prior
        }
        try recordChange(row)
        return row
    }
    func peerCancellation(_ operationID: String) -> HelperJSON? {
        settings["peerCancellations"][operationID].object.map(HelperJSON.object)
    }
    func cancelPeerAdmission(operationID: String, runID: String, actionID: String, sender: String, binding: String)
        throws
    {
        let value = HelperJSON.object([
            "runID": .string(runID), "actionID": .string(actionID), "sender": .string(sender),
            "binding": .string(binding),
        ])
        if let previous = peerCancellation(operationID) {
            guard value.object!.allSatisfy({ previous[$0.key] == $0.value }) else { throw HelperError.wrongPeer }
            return
        }
        if let row = journal[operationID] {
            guard row["originInstallationID"].string == sender, row["peerRunID"].string == runID,
                row["actionID"].string == actionID, row["peerBinding"].string == binding
            else { throw HelperError.wrongPeer }
        }
        let cancellations = HelperJSON.object(settings["peerCancellations"].object ?? [:])
        let saved = value.setting("authorityEpoch", .int(approvalState.epochs.authorityEpoch))
        try saveSettings(settings.setting("peerCancellations", cancellations.setting(operationID, saved)))
        _ = try finishPeerAdmission(operationID: operationID, code: .cancelled)
    }
    func finishPeerAdmission(operationID: String, code: HelperError) throws -> HelperJSON? {
        guard let current = journal[operationID] else { return nil }
        guard current["startedAtUtcMs"] == .null, current["peerFinished"].bool != true else { return current }
        let row = current.setting("state", .string(code == .cancelled ? "cancelledBeforeStart" : "refusedBeforeStart"))
            .setting("completion", .string("confirmed")).setting("verification", .string("notRequested"))
            .setting("errorCode", .string(code.rawValue)).setting("peerFinished", .bool(true)).setting(
                "resultAtUtcMs", .string(String(clock.utc())))
        try recordChange(row)
        return row
    }
    func registerPeerAdmission(operationID: String, admission: HelperJSON, receivedAtMonotonicMs: Int64) throws {
        if let previous = peerAdmissions[operationID] {
            guard previous.request == admission else { throw HelperError.conflict }
            return
        }
        guard let remaining = admission["remainingMs"].uint, (0...600_000).contains(remaining) else {
            throw HelperError.invalid
        }
        peerAdmissions[operationID] = (admission, receivedAtMonotonicMs + remaining)
    }
    func checkPeerAdmission(operationID: String, admission: HelperJSON, epochs: HelperEpochs) throws {
        try Task.checkCancellation()
        guard !failed else { throw HelperError.storeError }
        guard peerCancellation(operationID) == nil else { throw HelperError.cancelled }
        guard localAuthority().effectiveMode == .fullAuthority,
            admission["authorityEpoch"].int == approvalState.epochs.authorityEpoch,
            epochs == approvalState.epochs
        else { throw HelperError.forbidden }
        guard let local = peerAdmissions[operationID], local.request == admission, local.deadline > clock.monotonic()
        else { throw HelperError.deadline }
    }
    func acceptPeerChange(_ row: HelperJSON, admission: HelperJSON, epochs: HelperEpochs) throws -> HelperJSON {
        try checkPeerAdmission(operationID: row["operationID"].string!, admission: admission, epochs: epochs)
        return try acceptChange(row)
    }
    func preparePeerChange(_ row: HelperJSON, admission: HelperJSON, epochs: HelperEpochs) throws {
        try checkPeerAdmission(operationID: row["operationID"].string!, admission: admission, epochs: epochs)
        try recordChange(row)
    }
    func commitPeerMutation<T: Sendable>(
        change: HelperJSON, admission: HelperJSON, epochs: HelperEpochs, minimumRemainingMs: Int64 = 0,
        launch: @Sendable () -> Task<T, Error>
    ) throws -> Task<T, Error> {
        try checkPeerAdmission(operationID: change["operationID"].string!, admission: admission, epochs: epochs)
        guard (peerAdmissions[change["operationID"].string!]?.deadline ?? 0) - clock.monotonic() >= minimumRemainingMs
        else { throw HelperError.deadline }
        try recordChange(change)
        return launch()
    }
    func correspondence(_ id: String) throws -> [String: String] {
        guard UUID(uuidString: id) != nil else { throw HelperError.invalid }
        return try io.sync {
            try files.read("conversations/\(id).map.json").map {
                try JSONDecoder().decode([String: String].self, from: $0)
            } ?? [:]
        }
    }
    func saveCorrespondence(_ id: String, map: [String: String]) throws {
        guard UUID(uuidString: id) != nil else { throw HelperError.invalid }
        try io.sync { try files.replace(JSONEncoder().encode(map), at: "conversations/\(id).map.json") }
    }
    func questionUsage() -> [HelperJSON] {
        let reservations = ledger.values.map { $0["event"] }.filter { $0["reservedNanoUSD"] != .null }
        return Dictionary(grouping: reservations, by: { $0["questionID"].string! }).map { id, attempts in
            func summary(_ rows: [HelperJSON]) -> HelperJSON {
                var charged: Int64 = 0
                var reserved: Int64 = 0
                var usage = [String: Int64]()
                var known = true
                for attempt in rows {
                    if let settlement = ledger[attempt["attemptID"].string! + ":settle"]?["event"] {
                        charged += settlement["chargedNanoUSD"].uint ?? 0
                        for key in ["input", "cached", "write30m", "write12h", "output", "reasoning", "webSearchCalls"]
                        { usage[key, default: 0] += settlement["usage"][key].int ?? 0 }
                    } else {
                        reserved += attempt["reservedNanoUSD"].uint ?? 0
                        known = false
                    }
                }
                return .object([
                    "attempts": .int(Int64(rows.count)), "chargedNanoUSD": .string(String(charged)),
                    "reservedNanoUSD": .string(String(reserved)), "usageKnown": .bool(known),
                    "usage": .object(usage.mapValues(HelperJSON.int)),
                ])
            }
            let total = summary(attempts)
            let helper = attempts.filter { $0["purpose"].string != "judge" }
            let judge = attempts.filter { $0["purpose"].string == "judge" }
            let primary = helper.first ?? attempts[0]
            return .object([
                "questionID": .string(id), "purpose": primary["purpose"],
                "billings": .array(Set(attempts.map(Self.billing)).sorted().map(HelperJSON.string)),
                "askedBy": .string(Self.askedBy(primary)), "model": primary["model"], "effort": primary["effort"],
                "attempts": total["attempts"],
                "admittedAtUtcMs": .string(String(attempts.compactMap { $0["admittedAtUtcMs"].uint }.min() ?? 0)),
                "chargedNanoUSD": total["chargedNanoUSD"], "reservedNanoUSD": total["reservedNanoUSD"],
                "usageKnown": total["usageKnown"], "usage": total["usage"],
                "usageByPurpose": .object(["helper": summary(helper), "judge": summary(judge)]),
            ])
        }.sorted { ($0["admittedAtUtcMs"].uint ?? 0) > ($1["admittedAtUtcMs"].uint ?? 0) }
    }
    private var lastExchangeResult: (month: String, completed: Bool)?
    func noteExchangeResult(_ completed: Bool) { lastExchangeResult = (HelperClock.month(clock.utc()), completed) }
    func exchangeCompleted(in currentMonth: String? = nil) -> Bool {
        let month = currentMonth ?? HelperClock.month(clock.utc())
        return settings["exchanges"][month] != .null && lastExchangeResult?.month == month
            && lastExchangeResult?.completed == true
    }
    func spendSummary(peerConnected: Bool = false, peerSupportsSync: Bool = false) -> HelperJSON {
        let month = HelperClock.month(clock.utc())
        let finished = exchangeCompleted(in: month)
        let mode =
            peerConnected && !peerSupportsSync
            ? "peerOutdated" : (peerConnected && peerSupportsSync && finished ? "shared" : "offline")
        let pending = ledger.values.filter {
            $0["event"]["reservedNanoUSD"] != .null
                && ledger[($0["event"]["attemptID"].string ?? "") + ":settle"] == nil
        }
        let monthReserved = pending.filter { $0["event"]["month"].string == month }.reduce(Int64(0)) {
            $0 + ($1["event"]["reservedNanoUSD"].uint ?? 0)
        }
        let lifetimeReserved = pending.reduce(Int64(0)) { $0 + ($1["event"]["reservedNanoUSD"].uint ?? 0) }
        return .object([
            "month": .string(month),
            "planQuestionsThisMonth": .int(
                Int64(
                    Set(
                        ledger.values.map { $0["event"] }.filter {
                            $0["reservedNanoUSD"] != .null && Self.billing($0) == "chatgptPlan"
                                && $0["month"].string == month
                        }.compactMap { $0["questionID"].string }
                    ).count)), "budgetMode": .string(mode),
            "budgetRemainingNanoUSD": .string(String(remaining(month: month, shared: mode == "shared"))),
            "chargedNanoUSD": .string(String(contributions(month: month) - monthReserved)),
            "reservedNanoUSD": .string(String(monthReserved)),
            "appChargedNanoUSD": .string(String(lifetimeContribution() - lifetimeReserved)),
            "appReservedNanoUSD": .string(String(lifetimeReserved)),
        ])
    }
    func questionCost(_ id: String) -> HelperJSON {
        let row = questionUsage().first { $0["questionID"].string == id } ?? .null
        let charged = row["chargedNanoUSD"].uint ?? 0
        let reserved = row["reservedNanoUSD"].uint ?? 0
        return .object([
            "spentNanoUSD": .string(String(charged)), "reservedNanoUSD": .string(String(reserved)),
            "certainty": .string(reserved > 0 ? "reserved" : "settled"),
        ])
    }
    func issuedHead() -> Int64 { highWater }
    func lifetimeContribution() -> Int64 {
        let present = Set(
            ledger.values.map { ($0["event"]["issuer"].string ?? "") + ":" + ($0["event"]["month"].string ?? "") })
        return contributions()
            + (settings["retiredContributions"].object ?? [:]).reduce(0) {
                $0 + (present.contains($1.key) ? 0 : ($1.value.uint ?? 0))
            }
    }
    func prune(starting: Bool = false) throws -> [String] {
        var deletedConversations = [String]()
        let now = clock.utc()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let cutoff = HelperClock.month(
            Int64(
                calendar.date(byAdding: .month, value: -13, to: Date(timeIntervalSince1970: Double(now) / 1000))!
                    .timeIntervalSince1970 * 1000))
        var totals: [String: [String: Int64]] = [:]
        var unresolved = Set<String>()
        for row in ledger.values {
            let event = row["event"]
            let month = event["month"].string!
            guard month < cutoff, !unresolved.contains(month) else { continue }
            let id = event["attemptID"].string!
            guard ledger[id + ":reserve"] != nil && ledger[id + ":settle"] != nil else {
                unresolved.insert(month)
                totals[month] = nil
                continue
            }
            totals[month, default: [:]][event["issuer"].string!, default: 0] += contribution(event)
        }
        if !totals.isEmpty {
            var retired = settings["retiredContributions"].object ?? [:]
            for (month, issuers) in totals {
                for (issuer, amount) in issuers { retired[issuer + ":" + month] = .string(String(amount)) }
            }
            try saveSettings(
                settings.setting("issuedHighWater", .string(String(highWater))).setting(
                    "retiredContributions", .object(retired)))
            let retained = ledger.values.filter { totals[$0["event"]["month"].string!] == nil }.sorted {
                $0["sequence"].uint! < $1["sequence"].uint!
            }
            try rewrite(retained, file: "ledger.jsonl")
            ledger = Dictionary(uniqueKeysWithValues: retained.map { ($0["event"]["id"].string!, $0) })
        }
        let questions = Set(ledger.values.compactMap { $0["event"]["questionID"].string })
        let caps = HelperJSON.object((settings["questionCaps"].object ?? [:]).filter { questions.contains($0.key) })
        if caps != settings["questionCaps"], settings["questionCaps"] != .null {
            try saveSettings(settings.setting("questionCaps", caps))
        }
        let expired = Set(
            journal.values.filter { ($0["acceptedAtUtcMs"].uint ?? 0) < now - 90 * 86_400_000 }.compactMap {
                $0["operationID"].string
            })
        if let cancellations = settings["peerCancellations"].object {
            let retained = cancellations.filter { id, value in
                guard journal[id] == nil || expired.contains(id),
                    let epoch = value["authorityEpoch"].int ?? journal[id]?["wireRequest"]["authorityEpoch"].int
                else { return true }
                return epoch >= approvalState.epochs.authorityEpoch
            }
            if retained.count != cancellations.count {
                try saveSettings(settings.setting("peerCancellations", .object(retained)))
            }
        }
        if !expired.isEmpty {
            let retained = try io.sync {
                try Self.lines(files, "journal.jsonl").filter { !expired.contains($0["operationID"].string ?? "") }
            }
            try rewrite(retained, file: "journal.jsonl")
            for id in expired { journal.removeValue(forKey: id) }
        }
        try io.sync {
            let names = try files.names(in: "conversations")
            let existing = starting ? Set(names) : []
            for name in names
            where starting && name.hasSuffix(".map.json") && !existing.contains(name.dropLast(9) + ".json") {
                try files.remove("conversations/" + name)
            }
            for name in names where name.hasSuffix(".json") && !name.hasSuffix(".map.json") {
                guard let data = try files.read("conversations/" + name),
                    let at = (try? HelperJSON.decodeProvider(data))?["updatedAtUtcMs"].uint
                        ?? files.modifiedAt("conversations/" + name)
                else { continue }
                if at < now - 30 * 86_400_000 {
                    try files.remove("conversations/" + name)
                    try files.remove("conversations/" + name.replacingOccurrences(of: ".json", with: ".map.json"))
                    deletedConversations.append(String(name.dropLast(5)))
                }
            }
        }
        return deletedConversations
    }
    func eraseConversations() throws {
        try io.sync { for name in try files.names(in: "conversations") { try files.remove("conversations/" + name) } }
    }
    private func rewrite(_ rows: [HelperJSON], file: String) throws {
        do {
            var data = Data()
            for row in rows {
                data.append(try row.data())
                data.append(10)
            }
            try io.sync { try files.replace(data, at: file) }
        } catch {
            failed = true
            throw HelperError.storeError
        }
    }
    func catalog() throws -> HelperJSON? { try io.sync { try files.read("catalog.json").map(HelperJSON.decode) } }
    func saveCatalog(_ value: HelperJSON) throws { try io.sync { try files.replace(value.data(), at: "catalog.json") } }
}

extension HelperStore {
    func runs() -> [HelperRunRecord] { approvalState.runs + runHistory.runs }
    func run(_ id: String) -> HelperRunRecord? {
        approvalState.runs.first { $0.runID == id } ?? runHistory.runs.first { $0.runID == id }
    }
    func runForQuestion(_ id: String) -> HelperRunRecord? {
        approvalState.runs.first { $0.questionID == id } ?? runHistory.runs.first { $0.questionID == id }
    }

    func beginRun(questionID: String, peerBinding: String, runID: String? = nil) throws -> HelperRunRecord {
        try Task.checkCancellation()
        guard !questionID.isEmpty else { throw HelperError.invalid }
        if let existing = runForQuestion(questionID) {
            guard existing.peerBinding == peerBinding else {
                try closeRun(existing.runID, reason: "pairingChanged")
                throw HelperError.wrongPeer
            }
            return try liveRun(existing.runID)
        }
        let id = runID ?? uuid()
        guard !id.isEmpty, run(id) == nil else { throw HelperError.conflict }
        let epochs = approvalState.epochs
        let mode = localAuthority().effectiveMode
        let record = HelperRunRecord(
            runID: id, questionID: questionID, executionInstallationID: installationID, effectiveMode: mode,
            bootID: clock.bootID(),
            requestAllowance: runLimits.requestAttempts, mutationAllowance: runLimits.mutations,
            shellAllowance: runLimits.shellRuns,
            authorityEpoch: epochs.authorityEpoch, stopEpoch: epochs.stopEpoch, credentialEpoch: epochs.credentialEpoch,
            peerBinding: peerBinding)
        var next = approvalState
        next.runs.append(record)
        try saveAuthority(next)
        return record
    }
    private func liveRun(_ id: String) throws -> HelperRunRecord {
        guard !failed else { throw HelperError.storeError }
        guard let record = run(id) else { throw HelperError.notFound }
        guard record.admitsWork, record.epochs == approvalState.epochs else { throw HelperError.cancelled }
        return record
    }
    func checkRun(_ id: String) throws -> HelperRunRecord { try liveRun(id) }
    func waitForApproval(_ id: String) throws {
        _ = try liveRun(id)
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].state = .waitingApproval
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
    }
    func resumeAfterApproval(_ id: String) throws {
        let run = try liveRun(id)
        guard run.state == .waitingApproval else { return }
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].state = .running
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
    }
    func allowanceStatus(_ id: String, kind: HelperRunOperation.Kind) throws -> HelperRunAllowanceStatus {
        let run = try liveRun(id)
        let increment: Int64
        switch kind {
        case .request: increment = runLimits.requestAttempts
        case .mutation: increment = runLimits.mutations
        case .shell: increment = runLimits.shellRuns
        case .restore: throw HelperError.invalid
        }
        let reserved: Int64 =
            kind == .request
            ? run.requestAttemptsReserved : kind == .mutation ? run.mutationSlotsReserved : run.shellSlotsReserved
        let used: Int64 =
            kind == .request ? run.requestAttemptsUsed : kind == .mutation ? run.mutationSlotsUsed : run.shellSlotsUsed
        return .init(
            runID: id, questionID: run.questionID, kind: kind, used: used, reserved: reserved,
            allowance: run.allowance(kind), increment: increment)
    }
    func waitForAllowance(_ id: String, kind: HelperRunOperation.Kind) throws -> HelperRunAllowanceStatus {
        let status = try allowanceStatus(id, kind: kind)
        guard status.needsMore else { return status }
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].state = .waitingAllowance
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
        return status
    }
    func extendRunAllowance(_ id: String, kind: HelperRunOperation.Kind) throws -> HelperRunAllowanceStatus {
        let before = try allowanceStatus(id, kind: kind)
        guard before.needsMore else { return before }
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        guard next.runs[index].state == .waitingAllowance else { throw HelperError.cancelled }
        try next.runs[index].extendAllowance(kind, by: before.increment)
        next.runs[index].state = .running
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
        return try allowanceStatus(id, kind: kind)
    }

    func prepareRunOperation(
        _ id: String, operationID: String, kind: HelperRunOperation.Kind,
        authorizationID: String? = nil, request: HelperAuthorizationRequest? = nil
    ) throws -> HelperRunOperation {
        try Task.checkCancellation()
        if let request {
            try request.validate()
            try request.context.validate(installation: installationID)
        }
        let record: HelperRunRecord
        do { record = try liveRun(id) } catch {
            if authorizationID != nil {
                throw error as? HelperError == .storeError ? HelperError.storeError : HelperError.forbidden
            }
            throw error
        }
        guard !operationID.isEmpty else { throw HelperError.invalid }
        guard !record.operations.contains(where: { $0.operationID == operationID }) else {
            throw authorizationID != nil || kind == .shell ? HelperError.forbidden : HelperError.conflict
        }
        guard kind != .restore else { throw HelperError.forbidden }
        guard record.count(kind) < record.allowance(kind) else { throw HelperError.autoSlotsExhausted }
        if kind == .mutation, record.effectiveMode == .fullAuthority, record.mutationBlock != nil {
            throw HelperError.unavailable
        }
        var next = approvalState
        var use: AuthorizationUse?
        if let authorizationID {
            guard let request, request.runID == id, request.operationID == operationID else {
                throw HelperError.forbidden
            }
            use = try next.consume(authorizationID, request: request, now: clock.utc())
        } else if kind == .shell || request != nil {
            throw HelperError.forbidden
        }
        let operation = HelperRunOperation(
            operationID: operationID, kind: kind, state: .ready,
            authorizationUse: use, preparedAtUtcMs: clock.utc())
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].state = .running
        next.runs[index].reserve(kind, 1)
        next.runs[index].operations.append(operation)
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
        return operation
    }

    func commitRunOperation<T: Sendable>(
        _ id: String, operationID: String,
        identity: HelperExecutionIdentity? = nil, change: HelperJSON? = nil,
        launch: @Sendable () -> Task<T, Error>
    ) throws -> Task<T, Error> {
        do {
            try Task.checkCancellation()
            _ = try liveRun(id)
        } catch {
            try cancelRunOperation(
                id, operationID: operationID, reason: (error as? HelperError)?.rawValue ?? "cancelled")
            throw error
        }
        var next = approvalState
        guard let index = next.runs.firstIndex(where: { $0.runID == id }),
            let operation = next.runs[index].operations.firstIndex(where: { $0.operationID == operationID }),
            next.runs[index].operations[operation].state == .ready
        else { throw HelperError.forbidden }
        if next.runs[index].effectiveMode == .fullAuthority, next.runs[index].operations[operation].kind == .mutation {
            var earlier = next.runs[index]
            earlier.operations.removeAll { $0.operationID == operationID }
            guard earlier.mutationBlock == nil else { throw HelperError.unavailable }
        }
        next.runs[index].use(next.runs[index].operations[operation].kind)
        next.runs[index].operations[operation].state = .started
        next.runs[index].operations[operation].startedAtUtcMs = clock.utc()
        next.runs[index].operations[operation].executionIdentity = identity ?? .init(bootID: clock.bootID())
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
        if let change { try recordChange(change) }
        return launch()
    }
    func commitLegacyMutation<T: Sendable>(
        epochs: HelperEpochs?, change: HelperJSON? = nil, launch: @Sendable () -> Task<T, Error>
    ) throws -> Task<T, Error> {
        try Task.checkCancellation()
        guard !failed else { throw HelperError.storeError }
        if let epochs, epochs != approvalState.epochs { throw HelperError.cancelled }
        if let change { try recordChange(change) }
        return launch()
    }
    func beginRunRestore(_ id: String, operationID: String) throws {
        guard !failed else { throw HelperError.storeError }
        var next = approvalState
        guard let index = next.runs.firstIndex(where: { $0.runID == id }),
            next.runs[index].operations.contains(where: { $0.kind == .mutation && $0.state == .started }),
            !next.runs[index].operations.contains(where: { $0.operationID == operationID })
        else { throw HelperError.conflict }
        next.runs[index].operations.append(
            .init(
                operationID: operationID, kind: .restore, state: .started,
                preparedAtUtcMs: clock.utc(), startedAtUtcMs: clock.utc()))
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
    }

    func recordOwnerObservation(_ id: String, operationID: String, facts: HelperJSON) throws -> String? {
        guard let record = run(id), record.admitsWork else { return nil }
        _ = try liveRun(id)
        let observationID = uuid()
        let observation = HelperProbeObservation(
            observationID: observationID, probeID: "action.verification",
            target: .init(device: "mac", installationID: installationID), scope: operationID, source: ["actionOwner"],
            observedAtUtcMs: clock.utc(), fields: ["facts": .read(facts)])
        try evidence(forRun: id).publish(observation)
        try recordRunObservations(id, observationIDs: [observationID])
        return observationID
    }
    func finishPeerRunOperation(_ id: String, operationID: String, receipt: HelperJSON, target: HelperTarget) throws {
        guard receipt.object != nil, receipt["operationID"].string == operationID else { throw HelperError.invalid }
        guard let record = run(id), let operation = record.operations.first(where: { $0.operationID == operationID }),
            !operation.terminal
        else { return }
        let state = receipt["state"].string ?? "unknown"
        let notStarted = ["refusedBeforeStart", "cancelledBeforeStart", "needsUser"].contains(state)
        if notStarted {
            var next = approvalState
            guard let index = next.runs.firstIndex(where: { $0.runID == id }),
                let item = next.runs[index].operations.firstIndex(where: { $0.operationID == operationID })
            else { return }
            if next.runs[index].operations[item].state == .ready {
                next.runs[index].mutationSlotsReserved -= 1
            } else if next.runs[index].operations[item].startedAtUtcMs != nil {
                next.runs[index].mutationSlotsUsed -= 1
            }
            next.runs[index].operations[item].state = state == "cancelledBeforeStart" ? .cancelledBeforeStart : .denied
            next.runs[index].operations[item].startedAtUtcMs = nil
            next.runs[index].operations[item].executionIdentity = nil
            next.runs[index].operations[item].finishedAtUtcMs = clock.utc()
            next.runs[index].operations[item].receipt = receipt
            next.runs[index].operations[item].terminationReason = state
            if !next.runs[index].receiptIDs.contains(operationID) { next.runs[index].receiptIDs.append(operationID) }
            next.runs[index].progressRevision += 1
            next.runs[index].operations[item].receiptRevision = next.runs[index].progressRevision
            next.runs[index].finishClosing(now: clock.utc())
            try saveAuthority(next)
        } else {
            let restores = receipt["restore"].array ?? []
            let unknown =
                state == "unknown" || receipt["completion"].string == "unknown"
                || restores.contains { $0["state"].string == "unknown" || $0["completion"].string == "unknown" }
            var next = approvalState
            guard let index = next.runs.firstIndex(where: { $0.runID == id }),
                let item = next.runs[index].operations.firstIndex(where: { $0.operationID == operationID }),
                next.runs[index].operations[item].state == .started
            else { throw HelperError.conflict }
            let now = clock.utc()
            let revision = next.runs[index].progressRevision + 1
            next.runs[index].operations[item].state = unknown ? .unknown : .finished
            next.runs[index].operations[item].finishedAtUtcMs = now
            next.runs[index].operations[item].receipt = receipt
            next.runs[index].operations[item].receiptRevision = revision
            if !next.runs[index].receiptIDs.contains(operationID) { next.runs[index].receiptIDs.append(operationID) }
            var known = Set(next.runs[index].operations.map(\.operationID))
            for restore in restores {
                let restoreID = restore["operationID"].string!
                guard known.insert(restoreID).inserted else { continue }
                let restoreUnknown = restore["state"].string == "unknown" || restore["completion"].string == "unknown"
                next.runs[index].operations.append(
                    .init(
                        operationID: restoreID, kind: .restore, state: restoreUnknown ? .unknown : .finished,
                        preparedAtUtcMs: now, startedAtUtcMs: now, finishedAtUtcMs: now, receipt: restore,
                        terminationReason: restore["state"].string, receiptRevision: revision))
                next.runs[index].receiptIDs.append(restoreID)
            }
            next.runs[index].progressRevision = revision
            next.runs[index].finishClosing(now: now)
            try saveAuthority(next)
        }
        guard run(id)?.admitsWork == true else { return }
        let evidence = try evidence(forRun: id)
        var observations = [String]()
        for value in receipt["observationIDs"].array ?? [] {
            guard let observationID = value.string, evidence.observation(observationID) == nil else { continue }
            let observation = HelperProbeObservation(
                observationID: observationID, probeID: "action.verification",
                target: .init(
                    device: receipt["actionID"].string?.hasPrefix("phone.") == true ? "phone" : "mac",
                    installationID: target.installation),
                scope: operationID, source: ["peerActionOwner"], observedAtUtcMs: clock.utc(),
                fields: [
                    "facts": .read(
                        .object(["observedAfter": receipt["observedAfter"], "verification": receipt["verification"]]))
                ])
            try evidence.publish(observation)
            observations.append(observationID)
        }
        if !observations.isEmpty { try recordRunObservations(id, observationIDs: observations) }
    }

    func cancelRunOperation(_ id: String, operationID: String, reason: String) throws {
        var next = approvalState
        guard let index = next.runs.firstIndex(where: { $0.runID == id }),
            let operation = next.runs[index].operations.firstIndex(where: { $0.operationID == operationID }),
            next.runs[index].operations[operation].state == .ready
        else { return }
        next.runs[index].reserve(next.runs[index].operations[operation].kind, -1)
        next.runs[index].operations[operation].state = .cancelledBeforeStart
        next.runs[index].operations[operation].terminationReason = reason
        next.runs[index].operations[operation].finishedAtUtcMs = clock.utc()
        next.runs[index].operations[operation].receipt = .object([
            "operationID": .string(operationID), "state": .string("cancelledBeforeStart"), "reason": .string(reason),
        ])
        next.runs[index].receiptIDs.append(operationID)
        next.runs[index].progressRevision += 1
        next.runs[index].operations[operation].receiptRevision = next.runs[index].progressRevision
        next.runs[index].finishClosing(now: clock.utc())
        try saveAuthority(next)
    }
    func finishRunOperation(_ id: String, operationID: String, receipt: HelperJSON, unknown: Bool = false) throws {
        guard receipt.object != nil, receipt["operationID"].string == operationID else { throw HelperError.invalid }
        if let closed = runHistory.runs.first(where: { $0.runID == id }),
            closed.operations.contains(where: { $0.operationID == operationID && $0.terminal })
        {
            return
        }
        var next = approvalState
        guard let index = next.runs.firstIndex(where: { $0.runID == id }),
            let operation = next.runs[index].operations.firstIndex(where: { $0.operationID == operationID })
        else { throw HelperError.notFound }
        guard next.runs[index].operations[operation].state == .started else {
            if next.runs[index].operations[operation].terminal { return }
            throw HelperError.conflict
        }
        next.runs[index].operations[operation].state = unknown ? .unknown : .finished
        next.runs[index].operations[operation].finishedAtUtcMs = clock.utc()
        next.runs[index].operations[operation].receipt = receipt
        next.runs[index].receiptIDs.append(operationID)
        next.runs[index].progressRevision += 1
        next.runs[index].operations[operation].receiptRevision = next.runs[index].progressRevision
        next.runs[index].finishClosing(now: clock.utc())
        try saveAuthority(next)
    }
    func recordRunDeniedAction(_ id: String, actionID: String, reason: String) throws -> HelperJSON {
        let run = try liveRun(id)
        guard run.effectiveMode == .fullAuthority else { throw HelperError.forbidden }
        let operationID = uuid()
        let receipt: HelperJSON = .object([
            "operationID": .string(operationID), "actionID": .string(actionID),
            "state": .string("denied"), "verification": .string("notRequested"), "errorCode": .string(reason),
            "observedAfter": .null,
        ])
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].progressRevision += 1
        next.runs[index].operations.append(
            .init(
                operationID: operationID, kind: .mutation, state: .denied,
                preparedAtUtcMs: clock.utc(), finishedAtUtcMs: clock.utc(), receipt: receipt, terminationReason: reason,
                receiptRevision: next.runs[index].progressRevision))
        next.runs[index].receiptIDs.append(operationID)
        try saveAuthority(next)
        return receipt
    }
    func recordRunShellDenial(_ id: String, operationID: String, receipt: HelperJSON) throws {
        let run = try liveRun(id)
        guard receipt["operationID"].string == operationID,
            !run.operations.contains(where: { $0.operationID == operationID })
        else { throw HelperError.invalid }
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].progressRevision += 1
        next.runs[index].operations.append(
            .init(
                operationID: operationID, kind: .shell, state: .denied,
                preparedAtUtcMs: clock.utc(), finishedAtUtcMs: clock.utc(), receipt: receipt,
                terminationReason: receipt["errorCode"].string, receiptRevision: next.runs[index].progressRevision))
        next.runs[index].receiptIDs.append(operationID)
        try saveAuthority(next)
    }

    func recordRunNoOp(_ id: String, operationID: String, receipt: HelperJSON) throws {
        guard receipt.object != nil, receipt["operationID"].string == operationID else { throw HelperError.invalid }
        let record = try liveRun(id)
        guard !record.operations.contains(where: { $0.operationID == operationID }) else { throw HelperError.conflict }
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].operations.append(
            .init(
                operationID: operationID, kind: .mutation, state: .finished,
                preparedAtUtcMs: clock.utc(), finishedAtUtcMs: clock.utc(), receipt: receipt, terminationReason: "noOp")
        )
        next.runs[index].receiptIDs.append(operationID)
        next.runs[index].progressRevision += 1
        next.runs[index].operations[next.runs[index].operations.count - 1].receiptRevision =
            next.runs[index].progressRevision
        try saveAuthority(next)
    }
    func closeRun(_ id: String, reason: String) throws {
        var next = approvalState
        guard let index = next.runs.firstIndex(where: { $0.runID == id }), next.runs[index].admitsWork else { return }
        next.closeRun(at: index, reason: reason, now: clock.utc())
        try saveAuthority(next)
    }
    func waitForLonger(_ id: String) throws {
        _ = try liveRun(id)
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].state = .waitingLonger
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
    }
    func finishRunAnswer(_ id: String, conversationID: String, value: HelperJSON, publish: @Sendable () -> Void) throws
    {
        try Task.checkCancellation()
        _ = try liveRun(id)
        try saveConversation(conversationID, value: value)
        try closeRun(id, reason: "askUser")
        publish()
    }

    func startRunTool<T: Sendable>(_ id: String, launch: @Sendable () -> Task<T, Error>) throws -> Task<T, Error> {
        try Task.checkCancellation()
        _ = try liveRun(id)
        return launch()
    }

    func recordRunTool(_ id: String) throws -> Int {
        _ = try liveRun(id)
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].toolCallsUsed += 1
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
        return Int(next.runs[index].toolCallsUsed)
    }
    func recordRunPathSwitch(_ id: String, from: String, to: String, reason: String) throws {
        _ = try liveRun(id)
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        next.runs[index].pathSwitches.append(.init(from: from, to: to, reason: reason, atUtcMs: clock.utc()))
        next.runs[index].progressRevision += 1
        try saveAuthority(next)
    }
    @discardableResult func pairingChanged(_ binding: String) throws -> Bool {
        var next = approvalState
        let indices = next.runs.indices.filter { next.runs[$0].admitsWork && next.runs[$0].peerBinding != binding }
        guard !indices.isEmpty else { return false }
        for index in indices { next.closeRun(at: index, reason: "pairingChanged", now: clock.utc()) }
        try saveAuthority(next)
        return true
    }
    func evidence(forRun id: String) throws -> HelperProbeEvidenceStore {
        _ = try liveRun(id)
        if let evidence = runEvidence[id] { return evidence }
        let evidence = HelperProbeEvidenceStore()
        runEvidence[id] = evidence
        return evidence
    }
    func recordRunObservations(_ id: String, observationIDs: [String]) throws {
        _ = try liveRun(id)
        guard let evidence = runEvidence[id], observationIDs.allSatisfy({ evidence.observation($0) != nil }) else {
            throw HelperError.invalid
        }
        var next = approvalState
        let index = next.runs.firstIndex { $0.runID == id }!
        for observation in observationIDs where !next.runs[index].observationIDs.contains(observation) {
            next.runs[index].observationIDs.append(observation)
        }
        next.runs[index].progressRevision += 1
        next.runs[index].lastObservationRevision = next.runs[index].progressRevision
        try saveAuthority(next)
    }
}
