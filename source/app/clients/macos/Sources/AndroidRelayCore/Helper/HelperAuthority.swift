import Foundation

public enum HelperAuthorityDecision: String, Sendable { case automatic, askEachTime, never }

public struct HelperRunLimits: Equatable, Sendable {
    public let requestAttempts: Int64, mutations: Int64, shellRuns: Int64
    public let closedRuns: Int64
    public init(_ value: HelperJSON) throws {
        try HelperWire.closed(
            value,
            ["requestAttempts", "mutations", "shellRuns", "closedRuns"]
                + (value.object?["deadlineMs"] == nil ? [] : ["deadlineMs"]))
        func positive(_ key: String) throws -> Int64 {
            guard let number = value[key].int, number > 0 else { throw HelperError.invalid }
            return number
        }
        requestAttempts = try positive("requestAttempts")
        mutations = try positive("mutations")
        shellRuns = try positive("shellRuns")
        closedRuns = try positive("closedRuns")
    }
}

public struct HelperAuthority: Sendable {
    public static func decodeTable(_ data: Data) throws -> HelperJSON {
        func checkNumbers(_ value: Any) throws {
            if let number = value as? NSNumber {
                guard !["f", "d"].contains(String(cString: number.objCType)) else { throw HelperError.invalid }
            } else if let array = value as? [Any] {
                for item in array { try checkNumbers(item) }
            } else if let object = value as? [String: Any] {
                for item in object.values { try checkNumbers(item) }
            }
        }
        try checkNumbers(JSONSerialization.jsonObject(with: data))
        return try HelperJSON.decode(data)
    }
    private static let restorationEffects: Set<String> = [
        "refreshConnectionRoutes", "refreshDeviceStatus", "resumeConnection", "recoverScreenSessions",
        "resetScreenPreparation", "temporarilyReleaseScreenCover", "sendWakeKey", "offerWakeUndo", "applyScreenCover",
        "restartOwnedADBServer", "endOffPeriod", "restoreEnabledServices", "restoreRequestedDebugging",
        "recoverShellHelper", "recoverClipboardReader", "restoreConsentedWirelessDebugging",
        "rebindNotificationListener", "reconcileObservers",
    ]
    private let rows: [String: HelperJSON]
    private let schemas: [String: HelperJSON]
    public let limits: HelperRunLimits
    public init(_ table: HelperJSON, actions: [HelperJSON]) throws {
        try HelperWire.closed(table, ["schemaVersion", "limits", "unknownAction", "neverEffects", "actions"])
        guard table["schemaVersion"].int == 1, table["unknownAction"].string == "never",
            table["neverEffects"].array?.count == 5,
            Set(table["neverEffects"].array?.compactMap(\.string) ?? [])
                == Set([
                    "readSecrets", "collectPrivateBodies", "changeHelperAuthority", "shellDoppelManagement",
                    "simulatePermissionInput",
                ]),
            let entries = table["actions"].array
        else { throw HelperError.unsupported }
        limits = try HelperRunLimits(table["limits"])
        var rows = [String: HelperJSON]()
        var schemas = [String: HelperJSON]()
        for action in actions { schemas[action["id"].string!] = action["valueSchema"] }
        for row in entries {
            guard let id = row["id"].string, rows[id] == nil, let schema = schemas[id] else {
                throw HelperError.invalid
            }
            let effect = row["effect"]
            let kind = effect["kind"].string ?? ""
            let scope = ["scopeFlags", "scopeChoice"].contains(kind)
            try HelperWire.closed(
                row,
                ["id", "effect", "otherwise"] + (scope ? ["widening"] : [])
                    + (kind == "restoration" ? ["affects", "effects"] : [])
                    + (row.object?["recovery"] != nil ? ["recovery"] : []))
            guard row["otherwise"].string == "automatic", !scope || row["widening"].string == "askEachTime" else {
                throw HelperError.invalid
            }
            switch kind {
            case "restoration", "reversible":
                try HelperWire.closed(effect, ["kind"])
                guard (kind == "restoration") == (actions.first { $0["id"].string == id }?["kind"].string == "recovery")
                else { throw HelperError.invalid }
                if kind == "restoration" {
                    try Self.strings(row["effects"])
                    guard ["mac", "phone", "both"].contains(row["affects"].string ?? ""),
                        let effects = row["effects"].array, !effects.isEmpty,
                        Set(effects.compactMap(\.string)).isSubset(of: Self.restorationEffects)
                    else { throw HelperError.invalid }
                }
            case "scopeFlags":
                try HelperWire.closed(effect, ["kind", "fields", "wideningValue"])
                guard let fields = effect["fields"].array?.compactMap(\.string), !fields.isEmpty,
                    fields.count == effect["fields"].array?.count, Set(fields).count == fields.count,
                    effect["wideningValue"].bool != nil
                else { throw HelperError.invalid }
                if schema["type"].string == "boolean" {
                    guard fields == [""] else { throw HelperError.invalid }
                } else {
                    guard schema["type"].string == "object",
                        Set(fields) == Set(schema["properties"].object?.keys ?? [:].keys),
                        schema["properties"].object!.values.allSatisfy({ $0["type"].string == "boolean" })
                    else { throw HelperError.invalid }
                }
            case "scopeChoice":
                try HelperWire.closed(effect, ["kind", "scopes"])
                guard schema["type"].string == "string", let scopes = effect["scopes"].object,
                    Set(scopes.keys) == Set(schema["enum"].array!.compactMap(\.string))
                else { throw HelperError.invalid }
                for value in scopes.values { try Self.strings(value) }
            default: throw HelperError.unsupported
            }
            if row.object?["recovery"] != nil {
                let recovery = row["recovery"]
                try HelperWire.closed(recovery, ["verification", "timeoutMs", "failures"])
                let check = recovery["verification"].string ?? ""
                let windows: [String: Int64] = [
                    "setting": 10000, "connected30": 30000, "firstFrame15": 15000, "protected15": 15000, "adb20": 20000,
                    "shell20": 20000, "notifications15": 15000, "debugging20": 20000,
                ]
                guard recovery["timeoutMs"].int == windows[check], windows[check] != nil else {
                    throw HelperError.invalid
                }
                let actionKind = actions.first { $0["id"].string == id }?["kind"].string
                guard check != "setting" || actionKind == "setting",
                    check != "protected15" || actionKind == "recovery"
                else { throw HelperError.invalid }
                try HelperWire.closed(
                    recovery["failures"],
                    ["connectionLost", "screenNotRecovered", "timeout", "ownerError", "unavailable"])
                let failure = actionKind == "setting" ? "restoreBefore" : "report"
                guard
                    ["connectionLost", "screenNotRecovered", "timeout", "ownerError"].allSatisfy({
                        recovery["failures"][$0].string == failure
                    }),
                    recovery["failures"]["unavailable"].string == "notVerified"
                else { throw HelperError.invalid }
            }
            rows[id] = row
        }
        guard Set(rows.keys) == Set(schemas.keys) else { throw HelperError.invalid }
        self.rows = rows
        self.schemas = schemas
    }
    public func recovery(action: String) -> HelperJSON? {
        rows[action]?["recovery"].object == nil ? nil : rows[action]!["recovery"]
    }
    public func classify(action: String, before: HelperJSON, after: HelperJSON) throws -> HelperAuthorityDecision {
        guard let row = rows[action], let schema = schemas[action] else { return .never }
        try HelperRules.validate(before, schema: schema)
        try HelperRules.validate(after, schema: schema)
        let effect = row["effect"]
        switch effect["kind"].string {
        case "scopeFlags":
            let widening = effect["wideningValue"].bool!
            for field in effect["fields"].array!.compactMap(\.string) {
                let a = field.isEmpty ? before : before[field]
                let b = field.isEmpty ? after : after[field]
                if a != b, b.bool == widening { return .askEachTime }
            }
        case "scopeChoice":
            let a = Set(effect["scopes"][before.string!].array!.compactMap(\.string))
            let b = Set(effect["scopes"][after.string!].array!.compactMap(\.string))
            if !b.isSubset(of: a) { return .askEachTime }
        default: break
        }
        return .automatic
    }
    public func requireAutomatic(action: String, before: HelperJSON, after: HelperJSON) throws {
        guard try classify(action: action, before: before, after: after) == .automatic else {
            throw HelperError.forbidden
        }
    }
    private static func strings(_ value: HelperJSON) throws {
        guard let values = value.array, values.allSatisfy({ $0.string?.isEmpty == false }),
            Set(values.compactMap(\.string)).count == values.count
        else { throw HelperError.invalid }
    }
    public static func validateShellTable(_ table: HelperJSON) throws {
        try HelperWire.closed(
            table,
            [
                "schemaVersion", "grammar", "bindings", "matching", "macProfiles", "phoneProfiles", "stdinFilters",
                "phoneOmissions", "macImmediateRefusal",
            ])
        guard table["schemaVersion"].int == 2 else { throw HelperError.unsupported }
        let grammar = table["grammar"]
        try HelperWire.closed(
            grammar, ["maxCommandBytes", "maxPipelineCommands", "hiddenCodePointRanges", "reservedWords"])
        let reserved = [
            "if", "then", "else", "elif", "fi", "case", "esac", "for", "select", "while", "until",
            "do", "done", "in", "function", "time", "{", "}", "!", "[[", "]]", "coproc",
        ]
        guard grammar["reservedWords"] == .array(reserved.map(HelperJSON.string)) else { throw HelperError.invalid }
        let hidden: [[Int64]] = [
            [0x0000, 0x0008], [0x000B, 0x001F], [0x007F, 0x00A0], [0x00AD, 0x00AD],
            [0x034F, 0x034F], [0x061C, 0x061C], [0x115F, 0x115F], [0x1160, 0x1160],
            [0x17B4, 0x17B4], [0x17B5, 0x17B5], [0x180B, 0x180F], [0x1680, 0x1680],
            [0x2000, 0x200F], [0x2028, 0x202F], [0x205F, 0x206F], [0x3000, 0x3000],
            [0x3164, 0x3164], [0xFE00, 0xFE0F], [0xFEFF, 0xFEFF], [0xFFA0, 0xFFA0],
            [0xFFF9, 0xFFFB], [0x1BCA0, 0x1BCA3], [0x1D173, 0x1D17A],
            [0xE0000, 0xE007F], [0xE0100, 0xE01EF],
        ]
        guard grammar["maxCommandBytes"].int == 4096, grammar["maxPipelineCommands"].int == 4,
            grammar["hiddenCodePointRanges"] == .array(hidden.map { .array($0.map(HelperJSON.int)) })
        else { throw HelperError.invalid }
        @discardableResult func word(_ value: HelperJSON) throws -> String {
            guard let text = value.string, !text.isEmpty,
                !text.contains("\0"), !text.contains("\n"), !text.contains("\r")
            else { throw HelperError.invalid }
            return text
        }
        let bindings = ["P", "I", "E", "B", "package", "port", "url", "userId"]
        try HelperWire.closed(table["bindings"], bindings)
        for binding in bindings { try word(table["bindings"][binding]) }
        try HelperWire.closed(
            table["matching"], ["wholeCommand", "unknownOptions", "duplicateOptions", "extraOperands"])
        guard table["matching"]["wholeCommand"].bool == true,
            ["unknownOptions", "duplicateOptions", "extraOperands"].allSatisfy({ table["matching"][$0].bool == false })
        else { throw HelperError.invalid }
        var ids = Set<String>()
        let macPaths = [
            "sw_vers": "/usr/bin/sw_vers", "uname": "/usr/bin/uname", "sysctl": "/usr/sbin/sysctl",
            "ps": "/bin/ps", "lsof": "/usr/sbin/lsof", "ifconfig": "/sbin/ifconfig", "route": "/sbin/route",
            "netstat": "/usr/sbin/netstat", "pmset": "/usr/bin/pmset", "codesign": "/usr/bin/codesign",
            "spctl": "/usr/sbin/spctl", "ping": "/sbin/ping", "nc": "/usr/bin/nc", "curl": "/usr/bin/curl",
        ]
        for platform in ["mac", "phone"] {
            guard let profiles = table[platform + "Profiles"].array, !profiles.isEmpty else {
                throw HelperError.invalid
            }
            for row in profiles {
                try HelperWire.closed(
                    row, ["id", "command", "path", "classification", "grantEligible", "forms", "constraints"])
                let id = try word(row["id"])
                let command = try word(row["command"])
                let path = try word(row["path"])
                let expectedPath = platform == "phone" ? "/system/bin/" + command : macPaths[command]
                guard id.hasPrefix(platform + "."), ids.insert(id).inserted,
                    command.range(of: "^[a-z_]+$", options: .regularExpression) != nil, path == expectedPath,
                    let kind = row["classification"].string, ["read", "connectivity", "mutation"].contains(kind),
                    row["grantEligible"].bool == (kind != "mutation"), let forms = row["forms"].array, !forms.isEmpty
                else { throw HelperError.invalid }
                try strings(row["constraints"])
                let constraints: Set<String> = [
                    "numericOutput", "countAtMost10", "size56", "appBoundedInterval", "appBoundedDeadline",
                    "appKnownNumericEndpoint", "singleEndpoint", "httpsOnly", "headersOnly", "noRedirects",
                    "appFixedTimeout", "discardBody", "appFixedWriteOut", "appSelectedURL", "appBoundedWait",
                    "appFixedSize", "localPhoneOnly",
                ]
                guard Set(row["constraints"].array!.compactMap(\.string)).isSubset(of: constraints) else {
                    throw HelperError.invalid
                }
                for form in forms {
                    guard let tokens = form.array, !tokens.isEmpty else { throw HelperError.invalid }
                    for token in tokens {
                        if token.string != nil {
                            try word(token)
                        } else if token.object?["binding"] != nil {
                            try HelperWire.closed(token, ["binding"])
                            guard bindings.contains(try word(token["binding"])) else { throw HelperError.invalid }
                        } else if token.object?["insert"] != nil {
                            try HelperWire.closed(token, ["insert"])
                            let inserted = token["insert"]
                            if inserted.object?["literal"] != nil {
                                try HelperWire.closed(inserted, ["literal"])
                                try word(inserted["literal"])
                            } else {
                                try HelperWire.closed(inserted, ["binding"])
                                guard bindings.contains(try word(inserted["binding"])) else {
                                    throw HelperError.invalid
                                }
                            }
                        } else {
                            try HelperWire.closed(token, ["oneOf"])
                            try strings(token["oneOf"])
                            guard let alternatives = token["oneOf"].array, !alternatives.isEmpty else {
                                throw HelperError.invalid
                            }
                            for literal in alternatives { try word(literal) }
                        }
                    }
                }
            }
        }
        guard let filters = table["stdinFilters"].array, filters.count == 4 else { throw HelperError.invalid }
        var filterNames = Set<String>()
        for row in filters {
            try HelperWire.closed(row, ["id", "command", "paths", "forms", "valueOptions", "fileOperands"])
            guard let name = row["command"].string, ["grep", "head", "tail", "wc"].contains(name),
                filterNames.insert(name).inserted,
                row["id"].string == "filter." + name, row["fileOperands"].bool == false
            else { throw HelperError.invalid }
            try HelperWire.closed(row["paths"], ["mac", "phone"])
            guard row["paths"]["mac"].string == "/usr/bin/" + name,
                row["paths"]["phone"].string == "/system/bin/" + name
            else { throw HelperError.invalid }
            func subsets(_ options: [String]) -> [[String]] {
                options.reversed().reduce([[]]) { result, option in result + result.map { [option] + $0 } }
            }
            let forms =
                name == "grep"
                ? subsets(["-i", "-v", "-n", "-c"]).map { ["-F"] + $0 + ["-e"] }
                : (name == "wc" ? subsets(["-l", "-c", "-w"]) : [[], ["-n"], ["-c"]])
            let count = HelperJSON.object(["type": .string("decimal"), "minimum": .int(1), "maximum": .int(65536)])
            let values: HelperJSON =
                name == "grep"
                ? .object(["-e": .object(["type": .string("text")])])
                : (name == "wc" ? .object([:]) : .object(["-n": count, "-c": count]))
            guard row["forms"] == .array(forms.map { .array($0.map(HelperJSON.string)) }), row["valueOptions"] == values
            else { throw HelperError.invalid }
        }

        guard let omissions = table["phoneOmissions"].array else { throw HelperError.invalid }
        var commands = Set<String>()
        for row in omissions {
            try HelperWire.closed(row, ["command", "reason"])
            guard commands.insert(try word(row["command"])).inserted else { throw HelperError.invalid }
            try word(row["reason"])
        }
        let refusal = table["macImmediateRefusal"]
        try HelperWire.closed(refusal, ["commands", "contextual", "paths", "hints"])
        try strings(refusal["commands"])
        var reasons = [
            "sudo": "privilegeEscalation", "su": "privilegeEscalation", "security": "secretAccess",
            "pbpaste": "clipboardAccess", "pbcopy": "clipboardAccess", "screencapture": "screenCapture",
            "osascript": "automation", "open": "externalLaunch", "launchctl": "externalLaunch",
            "adb": "adbRouteRequired",
        ]
        guard Set(refusal["commands"].array!.compactMap(\.string)) == Set(reasons.keys),
            refusal["paths"] == .array([.string("doppelStorage")]), let contexts = refusal["contextual"].array,
            contexts.count == 7
        else { throw HelperError.invalid }
        let expectedContexts = Set(
            ["write", "delete", "import", "rename"].map { "defaults." + $0 + ".doppelPreferences" }
                + ["kill", "killall", "pkill"].map { $0 + ".signal.doppelProcess" })
        var seenContexts = Set<String>()
        for row in contexts {
            try HelperWire.closed(row, ["command", "operation", "target"])
            let context = try ["command", "operation", "target"].map { try word(row[$0]) }.joined(separator: ".")
            guard expectedContexts.contains(context), seenContexts.insert(context).inserted else {
                throw HelperError.invalid
            }
        }
        for key in ["doppelPreferences", "doppelProcess", "doppelStorage"] { reasons[key] = key }
        try HelperWire.closed(refusal["hints"], Array(reasons.keys))
        for (key, reason) in reasons {
            let hint = refusal["hints"][key]
            try HelperWire.closed(hint, ["reason", "hint"])
            guard hint["reason"].string == reason else { throw HelperError.invalid }
            try word(hint["hint"])
        }
    }
}
