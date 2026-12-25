import Foundation

public struct HelperWireRequest: Codable, Equatable, Sendable {
    public let value: HelperJSON
    public init(_ value: HelperJSON) throws {
        try HelperWire.request(value)
        try HelperWire.encodedRequestCap(value)
        self.value = value
    }
    public init(from decoder: Decoder) throws { try self.init(HelperWireJSON(from: decoder).value) }
    public func encode(to encoder: Encoder) throws { try HelperWireJSON(value).encode(to: encoder) }
}
public struct HelperWireReply: Codable, Equatable, Sendable {
    public let value: HelperJSON
    public init(_ value: HelperJSON) throws {
        try HelperWire.reply(value)
        try HelperWire.encodedReplyCap(value)
        self.value = value
    }
    public init(from decoder: Decoder) throws { try self.init(HelperWireJSON(from: decoder).value) }
    public func encode(to encoder: Encoder) throws { try HelperWireJSON(value).encode(to: encoder) }
}

private struct HelperWireJSON: Codable {
    private static let marker = "\u{001e}doppel.helper.number.4f70e52c-v1:"
    private static let escaped = "\u{001e}doppel.helper.string.4f70e52c-v1:"
    let value: HelperJSON
    init(_ value: HelperJSON) { self.value = value }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            value = .null
        } else if let decoded = try? c.decode(Bool.self) {
            value = .bool(decoded)
        } else if let decoded = try? c.decode(Int64.self) {
            value = .int(decoded)
        } else if let decoded = try? c.decode(UInt64.self) {
            value = .number(String(decoded))
        } else if let decoded = try? c.decode(Decimal.self), !decoded.isNaN {
            value = try HelperJSON.decodeProvider(Data(NSDecimalNumber(decimal: decoded).stringValue.utf8))
        } else if let decoded = try? c.decode(String.self) {
            if decoded.hasPrefix(Self.marker) {
                let raw = String(decoded.dropFirst(Self.marker.count))
                let number = try HelperJSON.decodeProvider(Data(raw.utf8))
                guard number.number != nil else {
                    throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid tagged helper number")
                }
                value = number
            } else if decoded.hasPrefix(Self.escaped),
                let bytes = Data(base64Encoded: String(decoded.dropFirst(Self.escaped.count))),
                let original = String(data: bytes, encoding: .utf8)
            {
                value = .string(original)
            } else {
                value = .string(decoded)
            }
        } else if let decoded = try? c.decode([HelperWireJSON].self) {
            value = .array(decoded.map(\.value))
        } else {
            value = .object(try c.decode([String: HelperWireJSON].self).mapValues(\.value))
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        case .null: try c.encodeNil()
        case .bool(let decoded): try c.encode(decoded)
        case .int(let decoded): try c.encode(decoded)
        case .number(let raw):
            let number = try HelperJSON.decodeProvider(Data(raw.utf8))
            guard number.number != nil else {
                throw EncodingError.invalidValue(
                    raw, .init(codingPath: encoder.codingPath, debugDescription: "Invalid helper number"))
            }
            try c.encode(Self.marker + raw)
        case .string(let decoded):
            if decoded.hasPrefix(Self.marker) || decoded.hasPrefix(Self.escaped) {
                try c.encode(Self.escaped + Data(decoded.utf8).base64EncodedString())
            } else {
                try c.encode(decoded)
            }
        case .array(let decoded): try c.encode(decoded.map(HelperWireJSON.init))
        case .object(let decoded): try c.encode(decoded.mapValues(HelperWireJSON.init))
        }
    }
}
public enum HelperWire {
    private static let shapes = try! HelperJSON.decode(
        Data(
            #"{"state":{"type":"object","properties":{"source":{"type":"string","enum":["mac","phone"]},"observedAtUtcMs":{"type":"string"},"appVersion":{"type":"string"},"osVersion":{"anyOf":[{"type":"string"},{"type":"null"}]},"connectionPhase":{"anyOf":[{"type":"string"},{"type":"null"}]},"activeRoutes":{"type":"array","items":{"type":"string"},"maxItems":8},"peerLive":{"type":"boolean"},"connectionIntended":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"pausedUntilUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"offUntilUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"debugging":{"anyOf":[{"type":"object","properties":{"usb":{"type":"boolean"},"wireless":{"type":"boolean"},"requestedUSB":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"requestedWireless":{"anyOf":[{"type":"boolean"},{"type":"null"}]}},"required":["usb","wireless","requestedUSB","requestedWireless"],"additionalProperties":false},{"type":"null"}]},"permissions":{"type":"object","properties":{"developerMode":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"debugWriteGranted":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"paired":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"notificationAccess":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"notificationFeatureEnabled":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"screenGuardGranted":{"anyOf":[{"type":"boolean"},{"type":"null"}]}},"required":["developerMode","debugWriteGranted","paired","notificationAccess","notificationFeatureEnabled","screenGuardGranted"],"additionalProperties":false},"readiness":{"type":"object","properties":{"shellReady":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"notificationsConnected":{"anyOf":[{"type":"boolean"},{"type":"null"}]}},"required":["shellReady","notificationsConnected"],"additionalProperties":false},"screen":{"anyOf":[{"type":"object","properties":{"requested":{"type":"boolean"},"firstFrame":{"type":"boolean"},"preparationStage":{"anyOf":[{"type":"string"},{"type":"null"}]},"errorCode":{"anyOf":[{"type":"string"},{"type":"null"}]}},"required":["requested","firstFrame","preparationStage","errorCode"],"additionalProperties":false},{"type":"null"}]}},"required":["source","observedAtUtcMs","appVersion","osVersion","connectionPhase","activeRoutes","peerLive","connectionIntended","pausedUntilUtcMs","offUntilUtcMs","debugging","permissions","readiness","screen"],"additionalProperties":false},"event":{"type":"object","properties":{"id":{"type":"string"},"source":{"type":"string","enum":["mac","phone"]},"segment":{"type":"integer"},"code":{"type":"integer"},"firstUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"lastUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"count":{"type":"integer","minimum":1},"timeQuality":{"type":"string","enum":["anchored","uncertain"]}},"required":["id","source","segment","code","firstUtcMs","lastUtcMs","count","timeQuality"],"additionalProperties":false},"coverage":{"type":"object","properties":{"requestedStart":{"type":"string"},"requestedEnd":{"type":"string"},"oldestKnownUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"overwrittenCount":{"type":"integer","minimum":0},"timeQuality":{"type":"string","enum":["anchored","uncertain"]},"truncated":{"type":"boolean"}},"required":["requestedStart","requestedEnd","oldestKnownUtcMs","overwrittenCount","timeQuality","truncated"],"additionalProperties":false},"change":{"type":"object","properties":{"operationID":{"type":"string"},"actionID":{"type":"string"},"startedAtUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"state":{"type":"string","enum":["accepted","prepared","applying","applied","noOp","conflict","failed","unknown","reverted"]},"verification":{"type":"string","enum":["notRequested","pending","passed","timedOut","unavailable"]}},"required":["operationID","actionID","startedAtUtcMs","state","verification"],"additionalProperties":false},"groups":{"mac.routing":{"type":"object","properties":{"automaticTransport":{"type":"boolean"},"connectionMode":{"type":"string","enum":["local","mobileData"]}},"required":["automaticTransport","connectionMode"],"additionalProperties":false},"mac.screenRoute":{"anyOf":[{"type":"object","properties":{"network":{"type":"string"},"present":{"type":"boolean"},"transport":{"anyOf":[{"type":"string","enum":["automatic","realtime","directStream","relay"]},{"type":"null"}]}},"required":["network","present","transport"],"additionalProperties":false},{"type":"object","properties":{"transport":{"type":"string","enum":["automatic","realtime","directStream","relay"]},"choices":{"type":"array","items":{"type":"object","properties":{"network":{"type":"string"},"transport":{"type":"string","enum":["automatic","realtime","directStream","relay"]}},"required":["network","transport"],"additionalProperties":false},"maxItems":32}},"required":["transport","choices"],"additionalProperties":false}]},"mac.internetQuality":{"type":"object","properties":{"profile":{"type":"string","enum":["automatic","saver","balanced","responsive","quality","custom"]},"size":{"type":"integer"},"bitrate":{"type":"integer"},"fps":{"type":"integer"},"codec":{"type":"string","enum":["h264","h265"]}},"required":["profile","size","bitrate","fps","codec"],"additionalProperties":false},"mac.localQuality":{"type":"object","properties":{"size":{"type":"integer"},"bitrate":{"type":"integer"},"fps":{"type":"integer"},"codec":{"type":"string","enum":["h264","h265"]}},"required":["size","bitrate","fps","codec"],"additionalProperties":false},"mac.clipboard":{"type":"object","properties":{"automatic":{"type":"boolean"},"macToPhone":{"type":"boolean"},"phoneToMac":{"type":"boolean"}},"required":["automatic","macToPhone","phoneToMac"],"additionalProperties":false},"mac.developerScreenMode":{"type":"object","properties":{"value":{"type":"string","enum":["automatic","wirelessADB"]}},"required":["value"],"additionalProperties":false},"mac.idleSleep":{"type":"object","properties":{"value":{"type":"integer"}},"required":["value"],"additionalProperties":false},"mac.loginItem":{"type":"object","properties":{"requestedEnabled":{"type":"boolean"},"status":{"type":"string","enum":["checking","enabled","disabled","requiresApproval","unavailable","failed"]}},"required":["requestedEnabled","status"],"additionalProperties":false},"phone.debugging":{"type":"object","properties":{"usb":{"type":"boolean"},"wireless":{"type":"boolean"},"managed":{"type":"boolean"},"managedValue":{"type":"boolean"},"requestedUSB":{"type":"boolean"},"requestedWireless":{"type":"boolean"},"beforeStop":{"anyOf":[{"type":"string"},{"type":"null"}]}},"required":["usb","wireless","managed","managedValue","requestedUSB","requestedWireless","beforeStop"],"additionalProperties":false},"phone.contentSync":{"type":"object","properties":{"automatic":{"type":"boolean"},"cellular":{"type":"boolean"},"metered":{"type":"boolean"}},"required":["automatic","cellular","metered"],"additionalProperties":false},"phone.wirelessRestoreOnBoot":{"type":"object","properties":{"pairingID":{"type":"string"},"consent":{"type":"boolean"},"boot":{"type":"integer"},"armed":{"type":"boolean"},"pending":{"type":"boolean"},"wifiInterrupted":{"type":"boolean"},"blockedThisBoot":{"type":"boolean"}},"required":["pairingID","consent","boot","armed","pending","wifiInterrupted","blockedThisBoot"],"additionalProperties":false},"mac.autoReconnect":{"type":"object","properties":{"value":{"type":"boolean"}},"required":["value"],"additionalProperties":false},"phone.mobileData":{"type":"object","properties":{"value":{"type":"boolean"}},"required":["value"],"additionalProperties":false},"phone.pauseNotificationsOnCellular":{"type":"object","properties":{"value":{"type":"boolean"}},"required":["value"],"additionalProperties":false}}}"#
                .utf8))
    public static func selectedState(_ payload: HelperJSON) -> HelperJSON {
        let s = payload["state"]
        let h = payload["header"]
        let routes =
            s["activeRoutes"].array
            ?? [s["controlRoute"], s["bulkRoute"], s["screenRoute"]].filter { $0.string != nil }
        let debug: HelperJSON =
            s["usbDebugging"].bool == nil || s["wirelessDebugging"].bool == nil
            ? .null
            : .object([
                "usb": s["usbDebugging"], "wireless": s["wirelessDebugging"], "requestedUSB": s["requestedUSB"],
                "requestedWireless": s["requestedWireless"],
            ])
        return .object([
            "source": h["source"],
            "observedAtUtcMs": h["observedAtUtcMs"].string == nil ? .string("0") : h["observedAtUtcMs"],
            "appVersion": h["appVersion"], "osVersion": h["osVersion"], "connectionPhase": s["phase"],
            "activeRoutes": .array(Array(Set(routes.compactMap(\.string))).sorted().map(HelperJSON.string)),
            "peerLive": s["peerLive"], "connectionIntended": s["connectionIntended"],
            "pausedUntilUtcMs": s["pausedUntilUtcMs"], "offUntilUtcMs": s["offUntilUtcMs"], "debugging": debug,
            "permissions": .object(
                Dictionary(
                    uniqueKeysWithValues: [
                        "developerMode", "debugWriteGranted", "paired", "notificationAccess",
                        "notificationFeatureEnabled", "screenGuardGranted",
                    ].map { ($0, s[$0]) })),
            "readiness": .object(["shellReady": s["shellReady"], "notificationsConnected": s["notificationsConnected"]]
            ),
            "screen": s["screenRequested"].bool == nil
                ? .null
                : .object([
                    "requested": s["screenRequested"], "firstFrame": s["firstFrame"],
                    "preparationStage": s["preparationStage"], "errorCode": s["screenErrorCode"],
                ]),
        ])
    }
    private static func contextDetails(_ b: HelperJSON) throws {
        try HelperRules.validate(b["state"], schema: shapes["state"])
        try HelperRules.validate(b["coverage"], schema: shapes["coverage"])
        for key in ["requestedStart", "requestedEnd", "oldestKnownUtcMs"] where b["coverage"][key] != .null {
            guard b["coverage"][key].uint != nil else { throw HelperError.invalid }
        }
        for e in b["events"].array! {
            try HelperRules.validate(e, schema: shapes["event"])
            try bounded(e["id"])
            for key in ["firstUtcMs", "lastUtcMs"] where e[key] != .null {
                guard e[key].uint != nil else { throw HelperError.invalid }
            }
        }
        for e in b["recentChanges"].array! {
            try HelperRules.validate(e, schema: shapes["change"])
            try uuid(e["operationID"])
            try bounded(e["actionID"])
            if e["startedAtUtcMs"] != .null && e["startedAtUtcMs"].uint == nil { throw HelperError.invalid }
        }
    }
    public static let capability = "helperSyncV1"
    public static let minorCapability = "helperSyncV1Minor1"
    public static let authorityCapability = "helperSyncV1Minor2"
    public static let judgeCapability = "helperSyncV1Minor3"
    public static let productRequestTimeout: TimeInterval = 25
    public static let inferenceBytes = 393216
    public static let inferenceKinds: Set<String> = ["inference", "inferenceResult", "inferenceCancel"]
    public static let actions: Set<String> = [
        "helperSync", "helperContext", "helperApply", "helperInference", "helperInferenceResult",
        "helperInferenceCancel",
    ]
    public static func action(_ kind: String) -> String { "helper" + kind.prefix(1).uppercased() + kind.dropFirst() }
    static func encodedRequestCap(_ value: HelperJSON) throws {
        let inference = inferenceKinds.contains(value["kind"].string ?? "")
        try encodedCap(value, maximum: inference ? inferenceBytes : 65536, failure: inference ? .inputLimit : .tooLarge)
    }
    static func encodedReplyCap(_ value: HelperJSON) throws {
        let inference = value["body"]["inference"] != .null
        try encodedCap(
            value, maximum: inference ? inferenceBytes : 65536, failure: inference ? .responseTooLarge : .tooLarge)
    }
    private static func encodedCap(_ value: HelperJSON, maximum: Int, failure: HelperError) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard try encoder.encode(HelperWireJSON(value)).count <= maximum else { throw failure }
    }
    public static func closed(_ value: HelperJSON, _ keys: [String]) throws {
        guard Set(value.object?.keys ?? [:].keys) == Set(keys) else { throw HelperError.invalid }
    }
    public static func uuid(_ value: HelperJSON) throws {
        guard let s = value.string, UUID(uuidString: s)?.uuidString.lowercased() == s else { throw HelperError.invalid }
    }
    public static func bounded(_ value: HelperJSON, _ max: Int = 128) throws {
        guard let s = value.string, !s.isEmpty, s.utf8.count <= max else { throw HelperError.invalid }
    }
    public static func cap(_ value: HelperJSON, _ maximum: Int, failure: HelperError = .tooLarge) throws {
        guard try value.data().count <= maximum else { throw failure }
    }
    public static func month(_ value: HelperJSON) throws {
        guard let s = value.string, s.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil
        else { throw HelperError.invalid }
    }
    public static func expectation(_ value: HelperJSON) throws {
        try closed(value, ["groupID", "sha256", "subjectHash"])
        try bounded(value["groupID"])
        for k in ["sha256", "subjectHash"] where k == "sha256" || value[k] != .null {
            guard value[k].string?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
                throw HelperError.invalid
            }
        }
    }
    public static func acknowledgement(_ value: HelperJSON) throws {
        if value == .null { return }
        try closed(value, ["issuer", "month", "sequence"])
        try uuid(value["issuer"])
        try month(value["month"])
        guard value["sequence"].uint != nil else { throw HelperError.invalid }
    }
    public static func request(_ v: HelperJSON) throws {
        let inference = inferenceKinds.contains(v["kind"].string ?? "")
        try cap(v, inference ? inferenceBytes : 65536, failure: inference ? .inputLimit : .tooLarge)
        try closed(v, ["protocol", "minor", "requestID", "sender", "recipient", "kind", "body"])
        guard v["protocol"].int == 1, [0, 1, 2, 3].contains(v["minor"].int ?? -1) else { throw HelperError.unsupported }
        for k in ["requestID", "sender", "recipient"] { try uuid(v[k]) }
        let b = v["body"]
        if inferenceKinds.contains(v["kind"].string ?? ""), (v["minor"].int ?? 0) < 1 { throw HelperError.unsupported }
        switch v["kind"].string {
        case "inference": try Self.inference(b, minor: Int(v["minor"].int!))
        case "inferenceResult":
            try closed(b, ["questionID", "attempt"])
            try uuid(b["questionID"])
            try uuid(b["attempt"])
        case "inferenceCancel":
            try closed(b, ["questionID"])
            try uuid(b["questionID"])

        case "sync":
            try cap(b, 49152)
            try closed(
                b,
                [
                    "ruleVersion", "settings", "ledger", "more", "receivedThrough", "wantMonth", "wantAfter",
                    "wantOperations",
                ] + (b["registration"] != .null ? ["registration"] : []))
            if b["registration"] != .null {
                guard (v["minor"].int ?? 0) >= 1 else { throw HelperError.unsupported }
                try registration(b["registration"])
            }
            guard b["ruleVersion"].int == 1 else { throw HelperError.unsupported }
            if v["minor"].int == 0, b["settings"]["credentialOrder"] != .null { throw HelperError.unsupported }
            try month(b["wantMonth"])
            try acknowledgement(b["receivedThrough"])
            guard b["wantAfter"].uint != nil, b["more"].bool != nil, let ledger = b["ledger"].array, ledger.count <= 32,
                let ops = b["wantOperations"].array, ops.count <= 16, b["settings"].object != nil
            else { throw HelperError.invalid }
            for op in ops { try uuid(op) }
            for row in ledger {
                try closed(row, ["sequence", "event"])
                guard row["sequence"].uint != nil, row["event"].object != nil else { throw HelperError.invalid }
            }
        case "context":
            try closed(b, ["ruleVersion", "windowStartUtcMs", "windowEndUtcMs", "maxEvents", "groups"])
            guard b["ruleVersion"].int == 1 else { throw HelperError.unsupported }
            guard let start = b["windowStartUtcMs"].uint, let end = b["windowEndUtcMs"].uint, start <= end,
                let n = b["maxEvents"].int, (0...256).contains(n), let groups = b["groups"].array, groups.count <= 40
            else { throw HelperError.invalid }
            for g in groups { try bounded(g) }
        case "apply":
            try cap(b, 8192)
            try uuid(b["operationID"])
            switch b["operation"].string {
            case "submitV3":
                guard (v["minor"].int ?? 0) >= 2 else { throw HelperError.unsupported }
                try closed(
                    b,
                    [
                        "operation", "operationID", "runID", "questionID", "conversationID", "actionID", "value",
                        "authorityEpoch", "expectedBefore", "remainingMs",
                    ])
                for key in ["runID", "questionID", "conversationID"] { try uuid(b[key]) }
                try bounded(b["actionID"])
                try expectation(b["expectedBefore"])
                guard let epoch = b["authorityEpoch"].int, epoch >= 0, let remaining = b["remainingMs"].uint,
                    remaining <= 600000
                else { throw HelperError.invalid }
            case "cancelV3", "statusV3":
                guard (v["minor"].int ?? 0) >= 2 else { throw HelperError.unsupported }
                try closed(b, ["operation", "operationID", "runID", "actionID"])
                try uuid(b["runID"])
                try bounded(b["actionID"])
            case "status": try closed(b, ["operation", "operationID"])
            case "revert":
                try closed(b, ["operation", "operationID", "undoOf", "expectedCurrent"])
                try uuid(b["undoOf"])
                try expectation(b["expectedCurrent"])
            case "submit":
                try closed(
                    b,
                    [
                        "operation", "operationID", "ruleVersion", "answerID", "proposalID", "conversationID", "mode",
                        "autoSlot", "actionID", "value", "expectedBefore",
                    ])
                guard b["ruleVersion"].int == 1 else { throw HelperError.unsupported }
                for k in ["answerID", "conversationID"] { try uuid(b[k]) }
                for k in ["proposalID", "actionID"] { try bounded(b[k]) }
                guard ["manual", "auto"].contains(b["mode"].string ?? "") else { throw HelperError.invalid }
                if b["mode"].string == "auto" {
                    guard let slot = b["autoSlot"].int, (0...2).contains(slot) else { throw HelperError.invalid }
                } else {
                    guard b["autoSlot"] == .null else { throw HelperError.invalid }
                }
                if b["expectedBefore"] != .null { try expectation(b["expectedBefore"]) }
            default: throw HelperError.unsupported
            }
        default: throw HelperError.unsupported
        }
    }
    public static func inference(_ b: HelperJSON, minor: Int = 1) throws {
        if b["attachmentChunk"] != .null {
            guard minor >= 2 else { throw HelperError.unsupported }
            try closed(b, ["attachmentChunk"])
            let a = b["attachmentChunk"]
            try closed(
                a,
                [
                    "questionID", "attempt", "attachmentID", "kind", "filename", "mimeType", "sha256", "size",
                    "chunkIndex", "chunkCount", "data",
                ])
            for key in ["questionID", "attempt", "attachmentID"] { try uuid(a[key]) }
            try bounded(a["filename"], 180)
            try bounded(a["mimeType"], 128)
            guard ["image", "file", "text"].contains(a["kind"].string ?? ""),
                a["sha256"].string?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
                let size = a["size"].int, (1...40 * 1024 * 1024).contains(size),
                let index = a["chunkIndex"].int, let count = a["chunkCount"].int,
                (1...256).contains(count), (0..<count).contains(index),
                let encoded = a["data"].string, !encoded.isEmpty, encoded.utf8.count <= 300_000,
                Data(base64Encoded: encoded) != nil
            else { throw HelperError.invalid }
            return
        }
        let budget = b["requestBudget"] != .null
        try closed(
            b,
            [
                "questionID", "conversationID", "attempt", "purpose", "model", "effort", "finalOnly", "capNanoUSD",
                "rulesHash", "items", "outputCeiling",
            ] + (budget ? ["requestBudget"] : []) + (b.object?["webSearchEnabled"] == nil ? [] : ["webSearchEnabled"]))
        if b.object?["webSearchEnabled"] != nil, b["webSearchEnabled"].bool == nil { throw HelperError.invalid }
        if budget {
            guard minor >= 2 else { throw HelperError.unsupported }
            try requestBudget(b["requestBudget"], minor: minor)
        }
        for key in ["questionID", "conversationID", "attempt"] { try uuid(b[key]) }
        try bounded(b["model"])
        if b["effort"] != .null { try bounded(b["effort"]) }
        if b["outputCeiling"] != .null { guard b["outputCeiling"].int != nil else { throw HelperError.invalid } }
        guard HelperQuestion.purposes.contains(b["purpose"].string ?? ""),
            (b["purpose"].string != "judge" || minor >= 3), b["finalOnly"].bool != nil, b["capNanoUSD"].uint != nil,
            b["rulesHash"].string?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
            let items = b["items"].array,
            items.allSatisfy({
                $0.object != nil && !["developer", "system"].contains($0["role"].string ?? "")
                    && $0["type"].string != "additional_tools"
            })
        else { throw HelperError.invalid }
    }
    public static func requestBudget(_ b: HelperJSON, minor: Int = 2) throws {
        let legacyRemaining = b["remainingMs"] != .null
        try closed(b, ["runID", "requestOrdinal", "attemptAllowance"] + (legacyRemaining ? ["remainingMs"] : []))
        try uuid(b["runID"])
        guard let ordinal = b["requestOrdinal"].int, let allowance = b["attemptAllowance"].int else {
            throw HelperError.invalid
        }
        if minor >= 3 {
            guard ordinal >= 1, (1...24).contains(allowance),
                !ordinal.addingReportingOverflow(allowance - 1).overflow
            else { throw HelperError.invalid }
        } else {
            guard (1...16).contains(ordinal), (1...16).contains(allowance), ordinal + allowance <= 17 else {
                throw HelperError.invalid
            }
        }
        if legacyRemaining {
            guard let remaining = b["remainingMs"].uint, remaining <= 600000 else { throw HelperError.invalid }
        }
    }
    public static func inferenceReply(_ b: HelperJSON, minor: Int = 1) throws {
        let budget = b["attemptsUsed"] != .null
        try closed(b, ["inference", "result"] + (budget ? ["attemptsUsed"] : []))
        if budget {
            let maximum: Int64 = minor >= 3 ? 24 : 16
            guard minor >= 2, let used = b["attemptsUsed"].int, (0...maximum).contains(used) else {
                throw HelperError.invalid
            }
        }
        guard ["accepted", "pending", "cancelled", "done"].contains(b["inference"].string ?? "") else {
            throw HelperError.invalid
        }
        if b["inference"].string != "done" {
            guard b["result"] == .null else { throw HelperError.invalid }
            return
        }
        let r = b["result"]
        let optional = ["outputCeiling", "incompleteReason", "web_search_calls", "web_sources"].filter {
            r.object?[$0] != nil
        }
        try closed(
            r, ["route", "fellBackFrom", "fellBackReason", "status", "output", "usage", "sentEffort"] + optional)
        if r["outputCeiling"] != .null { guard r["outputCeiling"].int != nil else { throw HelperError.invalid } }
        if r["incompleteReason"] != .null { try bounded(r["incompleteReason"]) }
        if r.object?["web_search_calls"] != nil {
            guard let count = r["web_search_calls"].int, count >= 0 else { throw HelperError.invalid }
        }
        if r.object?["web_sources"] != nil {
            guard let sources = r["web_sources"].array else { throw HelperError.invalid }
            for source in sources { _ = try source.decoded(HelperWebSource.self) }
        }
        guard ["apiKey", "chatgptPlan"].contains(r["route"].string ?? ""),
            ["completed", "incomplete", "failed", "refused"].contains(r["status"].string ?? ""),
            r["output"].array != nil,
            r["usage"] == .null || r["usage"].object != nil
        else { throw HelperError.invalid }
        if r["fellBackFrom"] != .null {
            guard ["apiKey", "chatgptPlan"].contains(r["fellBackFrom"].string ?? "") else { throw HelperError.invalid }
        }
        if r["fellBackReason"] != .null {
            guard HelperError(rawValue: r["fellBackReason"].string ?? "") != nil else { throw HelperError.invalid }
        }
        if r["sentEffort"] != .null { try bounded(r["sentEffort"]) }
    }
    public static func observation(_ v: HelperJSON) throws {
        try closed(v, ["schemaVersion", "groupID", "redactedValues", "expectation"])
        guard let id = v["groupID"].string, shapes["groups"][id] != .null else { throw HelperError.invalid }
        try HelperRules.validate(v["redactedValues"], schema: shapes["groups"][id])
        guard v["schemaVersion"].int == 1, v["redactedValues"].object != nil,
            v["groupID"] == v["expectation"]["groupID"]
        else { throw HelperError.invalid }
        try expectation(v["expectation"])
    }
    public static func receipt(_ v: HelperJSON, v3: Bool = false) throws {
        try cap(v, 8192)
        try closed(
            v,
            [
                "operationID", "state", "completion", "verification", "actionID", "observedAfter", "undoAvailable",
                "rollbackState", "resultAtUtcMs", "errorCode",
            ]
                + (v3
                    ? [
                        "schemaVersion", "runID", "restore", "observationIDs", "verificationReason",
                        "cancellationAcknowledged",
                    ] : []))
        try uuid(v["operationID"])
        try bounded(v["actionID"])
        guard
            (["accepted", "prepared", "applying", "applied", "noOp", "conflict", "failed", "unknown", "reverted"]
                + (v3 ? ["refusedBeforeStart", "cancelledBeforeStart", "cancelling", "needsUser"] : [])).contains(
                    v["state"].string ?? ""),
            ["notRequested", "pending", "passed", "timedOut", "unavailable"].contains(v["verification"].string ?? ""),
            v["undoAvailable"].bool != nil
        else { throw HelperError.invalid }
        for (key, options) in [
            ("completion", ["confirmed", "pendingExternal", "partial", "unknown"]),
            ("rollbackState", ["armed", "cancelled", "recovered", "undone", "conflict"]),
        ] {
            if v[key] != .null && !options.contains(v[key].string ?? "") { throw HelperError.invalid }
        }
        if v["observedAfter"] != .null { try observation(v["observedAfter"]) }
        if v["resultAtUtcMs"] != .null && v["resultAtUtcMs"].uint == nil { throw HelperError.invalid }
        if v["errorCode"] != .null { try bounded(v["errorCode"]) }
        if v3 {
            guard v["schemaVersion"].int == 3, v["cancellationAcknowledged"].bool != nil,
                let restores = v["restore"].array, let observations = v["observationIDs"].array
            else { throw HelperError.invalid }
            try uuid(v["runID"])
            for row in restores { try receipt(row) }
            for id in observations { try uuid(id) }
            guard
                v["verificationReason"] == .null
                    || [
                        "ownerError", "connectionLost", "screenNotRecovered", "timeout", "conflict", "unavailable",
                        "appRestart",
                    ].contains(v["verificationReason"].string ?? "")
            else { throw HelperError.invalid }
        }
    }
    public static func receiptV3(_ v: HelperJSON) throws { try receipt(v, v3: true) }
    public static func peerAuthority(_ v: HelperJSON) throws {
        try closed(v, ["fullAuthority", "authorityEpoch", "stateDigest"])
        guard v["fullAuthority"].bool != nil, let epoch = v["authorityEpoch"].int, epoch >= 0,
            v["stateDigest"].string?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
        else { throw HelperError.invalid }
    }
    public static func reply(_ v: HelperJSON) throws {
        let inference = v["body"]["inference"] != .null
        try cap(v, inference ? inferenceBytes : 65536, failure: inference ? .responseTooLarge : .tooLarge)
        try closed(v, ["protocol", "minor", "requestID", "sender", "ok", "error", "body"])
        guard v["protocol"].int == 1, [0, 1, 2, 3].contains(v["minor"].int ?? -1) else { throw HelperError.unsupported }
        try uuid(v["requestID"])
        try uuid(v["sender"])
        guard let ok = v["ok"].bool else { throw HelperError.invalid }
        if !ok {
            guard
                ((v["minor"].int ?? 0) >= 1
                    ? HelperError(rawValue: v["error"].string ?? "") != nil
                    : ["unsupported", "invalid", "tooLarge", "wrongPeer", "busy", "storeError", "notFound"].contains(
                        v["error"].string ?? ""))
            else { throw HelperError.invalid }
            if v["body"] != .null {
                let minor = Int(v["minor"].int ?? 0)
                let maximum: Int64 = minor >= 3 ? 24 : 16
                try closed(v["body"], ["attemptsUsed", "reason"])
                let webSearchRejection =
                    v["body"]["reason"].string == HelperHostedWebSearch.rejectionReason
                    && ["requestInvalid", "forbidden"].contains(v["error"].string ?? "")
                guard let used = v["body"]["attemptsUsed"].int, (0...maximum).contains(used),
                    minor >= 2 || (minor == 1 && webSearchRejection && used == 0),
                    v["body"]["reason"] == .null || webSearchRejection
                        || (v["error"].string == "unsupported" && v["body"]["reason"].string == "versionMismatch")
                else { throw HelperError.invalid }
            }
            return
        }
        guard v["error"] == .null, v["body"].object != nil else { throw HelperError.invalid }
        let b = v["body"]
        if b["inference"] != .null {
            guard (v["minor"].int ?? 0) >= 1 else { throw HelperError.unsupported }
            try inferenceReply(b, minor: Int(v["minor"].int!))
        } else if b["operationID"] != .null {
            if b["schemaVersion"] != .null {
                guard (v["minor"].int ?? 0) >= 2 else { throw HelperError.unsupported }
                try receiptV3(b)
            } else {
                try receipt(b)
            }
        } else if b["ledger"] != .null {
            try cap(b, 49152)
            try closed(
                b,
                ["ruleVersion", "settings", "ledger", "receivedThrough", "nextAfter", "more", "operations"]
                    + (b["registration"] != .null ? ["registration"] : []))
            if b["registration"] != .null {
                guard (v["minor"].int ?? 0) >= 1 else { throw HelperError.unsupported }
                try registration(b["registration"])
            }
            guard b["ruleVersion"].int == 1, b["settings"].object != nil, let rows = b["ledger"].array,
                rows.count <= 32, b["nextAfter"].uint != nil, b["more"].bool != nil, let ops = b["operations"].array,
                ops.count <= 16
            else { throw HelperError.invalid }
            try acknowledgement(b["receivedThrough"])
            for op in ops { try receipt(op) }
        } else {
            try cap(b, 32768)
            try closed(
                b,
                [
                    "ruleVersion", "installation", "appVersion", "observedAtUtcMs", "available", "ageMs", "state",
                    "settings", "events", "coverage", "supportedActions", "recentChanges",
                ] + ((v["minor"].int ?? 0) >= 2 ? ["peerAuthority"] : []))
            if (v["minor"].int ?? 0) >= 2 { try peerAuthority(b["peerAuthority"]) }
            try uuid(b["installation"])
            try bounded(b["appVersion"])
            guard b["ruleVersion"].int == 1, b["observedAtUtcMs"].uint != nil, b["available"].bool != nil,
                b["ageMs"] == .null || b["ageMs"].uint != nil,
                b["state"].object != nil, b["coverage"].object != nil, let groups = b["settings"].array,
                groups.count <= 40, let events = b["events"].array, events.count <= 256,
                let actions = b["supportedActions"].array, actions.count <= 40, let changes = b["recentChanges"].array,
                changes.count <= 24
            else { throw HelperError.invalid }
            for group in groups { try observation(group) }
            for a in actions { try bounded(a) }
            try contextDetails(b)
        }
    }
    private static func registration(_ value: HelperJSON) throws {
        try closed(value, ["clientID", "email", "sub"])
        guard let id = value["clientID"].string, id.hasPrefix("oaiapp_"), id.utf8.count <= 256,
            let email = value["email"].string, !email.isEmpty, email.utf8.count <= 320,
            let sub = value["sub"].string, !sub.isEmpty, sub.utf8.count <= 512
        else { throw HelperError.invalid }
    }
}
