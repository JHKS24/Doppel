import CryptoKit
import Darwin
import Foundation

public enum HelperLimits {
    public static let inputTokens: Int64 = 200_000
    public static let answerBytes = 256 * 1024
    public static let answerStringBytes = 128 * 1024
}

public struct HelperRules: Sendable {
    public let actions: [HelperJSON], tools: HelperJSON, answerSchema: HelperJSON, prices: [HelperPrice]
    public let rulesHash: String
    public let authority: HelperAuthority
    public let authorityPolicyHash: String, shellPolicyHash: String, macShellPolicyHash: String
    public let probes: HelperProbeCatalog
    public let probesHash: String
    public let redaction: HelperJSON, knowledge: String, aliases: [String: String]
    public let dictionary: HelperKnowledge
    public let webSearchPrice: HelperWebSearchPrice
    public static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "HelperResources") else {
            throw HelperError.storeError
        }
        return try Data(contentsOf: url)
    }
    public init(load: (String) throws -> Data = HelperRules.resource) throws {
        rulesHash = try HelperJSON.decode(load("manifest.json"))["rulesHash"].string!
        actions = try HelperJSON.decode(load("allowlist.json"))["actions"].array ?? []
        let authorityBytes = try load("authority.json")
        let shellBytes = try load("shell-policy.json")
        let macShellBytes = try load("mac-shell.sb")
        authority = try HelperAuthority(HelperAuthority.decodeTable(authorityBytes), actions: actions)
        try HelperAuthority.validateShellTable(HelperAuthority.decodeTable(shellBytes))
        authorityPolicyHash = SHA256.hash(data: authorityBytes).map { String(format: "%02x", $0) }.joined()
        shellPolicyHash = SHA256.hash(data: shellBytes).map { String(format: "%02x", $0) }.joined()
        macShellPolicyHash = SHA256.hash(data: macShellBytes).map { String(format: "%02x", $0) }.joined()
        let probeBytes = try load("probes.json")
        probes = try HelperProbeCatalog(HelperAuthority.decodeTable(probeBytes))
        probesHash = SHA256.hash(data: probeBytes).map { String(format: "%02x", $0) }.joined()
        tools = try HelperJSON.decode(load("tools.json"))
        answerSchema = try HelperJSON.decode(load("answer.schema.json"))
        let priceTable = try HelperJSON.decode(load("prices.json"))
        webSearchPrice = try priceTable["webSearch"].decoded(HelperWebSearchPrice.self)
        prices = try (priceTable["models"].array ?? []).map { try $0.decoded(HelperPrice.self) }
        redaction = try HelperJSON.decode(load("redaction.json"))
        dictionary = try HelperKnowledge(data: load("doppel_knowledge.json"))
        knowledge = String(decoding: try load("knowledge-rules.md"), as: UTF8.self) + "\n" + dictionary.document
        aliases = try JSONDecoder().decode([String: String].self, from: load("aliases.json"))
    }
    public static let legacyToolNames: Set<String> = ["read_events", "get_settings", "run_check", "peer_status"]
    public func offeredTools(device: String, fullAuthority: Bool, includePeerActions: Bool = false) -> HelperJSON {
        let selected = (tools.array ?? []).compactMap { tool -> HelperJSON? in
            let name = tool["name"].string ?? ""
            if Self.legacyToolNames.contains(name) { return tool }
            guard fullAuthority else { return nil }
            guard name == "run_probe" || name == "do_action" else {
                return name == "ask_user" || name == "run_shell" ? tool : nil
            }
            let key = name == "run_probe" ? "probe" : "action"
            let ids =
                name == "run_probe"
                ? Set(probes.definitions.values.filter { $0.devices.contains(device) }.map(\.id))
                : Set(
                    actions.filter {
                        (includePeerActions || $0["owner"].string == device)
                            && authority.recovery(action: $0["id"].string!) != nil
                    }.compactMap { $0["id"].string })
            var nested = tool["parameters"]["properties"][key]
            guard let options = nested["anyOf"].array else { return nil }
            nested = nested.setting(
                "anyOf",
                .array(options.filter { ids.contains($0["properties"]["id"]["enum"].array?.first?.string ?? "") }))
            return tool.setting(
                "parameters",
                tool["parameters"].setting("properties", tool["parameters"]["properties"].setting(key, nested)))
        }
        return .array(selected)
    }

    public func canonical(_ id: String) -> String { aliases[id] ?? id }
    public func action(_ id: String) throws -> HelperJSON {
        guard let row = actions.first(where: { $0["id"].string == canonical(id) }) else {
            throw HelperError.unsupported
        }
        return row
    }
    public func validate(action id: String, value: HelperJSON) throws {
        try Self.validate(value, schema: action(id)["valueSchema"])
    }
    public static func digest(_ value: HelperJSON) throws -> String {
        SHA256.hash(data: try value.data()).map { String(format: "%02x", $0) }.joined()
    }
    public static func validate(_ value: HelperJSON, schema: HelperJSON, root: HelperJSON? = nil) throws {
        let root = root ?? schema
        if let ref = schema["$ref"].string {
            let parts = ref.split(separator: "/").dropFirst()
            var resolved = root
            for part in parts { resolved = resolved[String(part)] }
            guard resolved != .null else { throw HelperError.invalid }
            return try validate(value, schema: resolved, root: root)
        }
        if let options = schema["anyOf"].array {
            guard options.contains(where: { (try? validate(value, schema: $0, root: root)) != nil }) else {
                throw HelperError.invalid
            }
            return
        }
        let types = schema["type"].array?.compactMap(\.string) ?? [schema["type"].string ?? ""]
        let typeMatches: Bool
        switch value {
        case .null: typeMatches = types.contains("null")
        case .bool: typeMatches = types.contains("boolean")
        case .int: typeMatches = types.contains("integer") || types.contains("number")
        case .number: typeMatches = types.contains("number") || (value.isIntegerNumber && types.contains("integer"))
        case .string: typeMatches = types.contains("string")
        case .array: typeMatches = types.contains("array")
        case .object: typeMatches = types.contains("object")
        }
        guard typeMatches else { throw HelperError.invalid }
        if let options = schema["enum"].array, !options.contains(value) { throw HelperError.invalid }
        if value.int != nil || value.number != nil {
            if let min = schema["minimum"].int, value.compareNumber(to: min) == .orderedAscending {
                throw HelperError.invalid
            }
            if let max = schema["maximum"].int, value.compareNumber(to: max) == .orderedDescending {
                throw HelperError.invalid
            }
        }
        if let array = value.array {
            if array.count < (schema["minItems"].int ?? 0) || array.count > (schema["maxItems"].int ?? Int64.max) {
                throw HelperError.invalid
            }
            for item in array { try validate(item, schema: schema["items"], root: root) }
        }
        if let object = value.object {
            let properties = schema["properties"].object ?? [:]
            guard Set(schema["required"].array?.compactMap(\.string) ?? []).isSubset(of: Set(object.keys)),
                schema["additionalProperties"].bool == false, Set(object.keys).isSubset(of: Set(properties.keys))
            else { throw HelperError.invalid }
            for (key, v) in object { try validate(v, schema: properties[key]!, root: root) }
        }
    }
    public func validateAnswer(_ value: HelperJSON, evidence: Set<String>) throws -> Bool {
        guard try value.data().count <= HelperLimits.answerBytes else { throw HelperError.responseTooLarge }
        let compatible = value["knowledge_ids"] == .null ? value.setting("knowledge_ids", .array([])) : value
        try Self.validate(compatible, schema: answerSchema)
        func textBounds(_ item: HelperJSON) throws {
            if let s = item.string, s.utf8.count > HelperLimits.answerStringBytes { throw HelperError.responseTooLarge }
            for v in item.array ?? [] { try textBounds(v) }
            for v in item.object?.values ?? [:].values { try textBounds(v) }
        }
        try textBounds(value)
        return (value["causes"].array ?? []).flatMap { $0["evidence"].array ?? [] }.allSatisfy {
            evidence.contains($0.string ?? "")
        }
    }
    public func validateCompleteAnswer(_ terminal: HelperJSON, refused: Bool = false) throws {
        try HelperResponseAccumulator.validateOutput(terminal)
        let output = terminal["output"].array ?? []
        let content = output.flatMap { $0["content"].array ?? [] }
        guard terminal["status"].string == "completed", !refused,
            !content.contains(where: { $0["type"].string == "refusal" }),
            !output.contains(where: { $0["type"].string == "function_call" })
        else { return }
        let text = content.filter { $0["type"].string == "output_text" }.compactMap { $0["text"].string }.joined()
        _ = try validateAnswer(HelperJSON.decode(Data(text.utf8)), evidence: [])
    }
}

public enum HelperMoney {
    private static let countsAllowed = Int64(0)...10_000_000
    public static func decimal(_ text: String) throws -> Decimal {
        guard text.range(of: #"^(0|[1-9][0-9]*)(\.[0-9]+)?$"#, options: .regularExpression) != nil,
            let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN
        else { throw HelperError.priceUnknown }
        return value
    }
    public static func nano(_ value: Decimal) throws -> Int64 {
        var original = value * 1_000_000_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &original, 0, .up)
        guard !rounded.isNaN, rounded >= 0, rounded <= Decimal(Int64.max) else { throw HelperError.priceUnknown }
        return NSDecimalNumber(decimal: rounded).int64Value
    }
    public static func rates(_ price: HelperPrice, input: Int64) throws -> [Decimal?] {
        let mult = input > (price.longThreshold ?? Int64.max) ? try decimal(price.longInputMultiplier) : 1
        let out = input > (price.longThreshold ?? Int64.max) ? try decimal(price.longOutputMultiplier) : 1
        return try [Optional(price.input), price.cached, price.write30m, price.write12h, Optional(price.output)]
            .enumerated().map { index, s in
                guard let s else { return nil }
                let d = try decimal(s)
                guard d < 1000 else { throw HelperError.priceUnknown }
                return d * (index == 4 ? out : mult)
            }
    }
    public static func cost(_ usage: HelperUsage, price: HelperPrice) throws -> Int64 {
        let counts = [
            usage.input, usage.cached, usage.write30m, usage.write12h, usage.output, usage.reasoning,
            usage.webSearchCalls,
        ]
        guard counts.allSatisfy(countsAllowed.contains),
            usage.cached + usage.write30m + usage.write12h <= usage.input, usage.reasoning <= usage.output
        else { throw HelperError.uncertainCost }
        let rates = try rates(price, input: usage.input)
        let tokens = [
            usage.input - usage.cached - usage.write30m - usage.write12h, usage.cached, usage.write30m, usage.write12h,
            usage.output,
        ]
        var total = Decimal()
        for i in tokens.indices where tokens[i] > 0 {
            guard let rate = rates[i] else { throw HelperError.priceUnknown }
            total += Decimal(tokens[i]) * rate / 1_000_000
        }
        if usage.webSearchCalls > 0 {
            guard let rate = price.webSearchUSDPerCall else { throw HelperError.priceUnknown }
            total += Decimal(usage.webSearchCalls) * (try decimal(rate))
        }
        return try nano(total)
    }
    public static func usage(
        _ value: HelperJSON, explicitCache: Bool, single30m: Bool = true, webSearchCalls: Int64 = 0
    ) throws -> HelperUsage {
        guard let input = value["input_tokens"].int, let output = value["output_tokens"].int,
            let cached = value["input_tokens_details"]["cached_tokens"].int,
            let reasoning = value["output_tokens_details"]["reasoning_tokens"].int
        else { throw HelperError.uncertainCost }
        let d = value["input_tokens_details"]
        let writes = d["cache_write_tokens"].int
        guard writes != nil || !explicitCache else { throw HelperError.uncertainCost }
        let w = writes ?? 0
        let split = d["cache_write_tokens_details"]
        let w30 = split["ttl_30m_tokens"].int ?? (single30m ? w : -1)
        let w12 = split["ttl_12h_tokens"].int ?? (single30m ? 0 : -1)
        guard countsAllowed.contains(w30), countsAllowed.contains(w12), w30 + w12 == w else {
            throw HelperError.uncertainCost
        }
        let u = HelperUsage(
            input: input, cached: cached, write30m: w30, write12h: w12, output: output, reasoning: reasoning,
            webSearchCalls: webSearchCalls)
        guard countsAllowed.contains(cached), cached + w <= input, reasoning >= 0, reasoning <= output else {
            throw HelperError.uncertainCost
        }
        return u
    }
    public static func reservation(input: Int64, model: HelperModel, available: Int64, outputCeiling: Int64 = 12000)
        throws -> (output: Int64, amount: Int64)
    {
        guard (0...HelperLimits.inputTokens).contains(input), input <= model.maxInput, input <= model.context - 4000
        else { throw HelperError.inputLimit }
        let r = try rates(model.price, input: input)
        let inRate = max(r[0]!, r[2] ?? r[0]!)
        let outRate = r[4]!
        let inputCost = Decimal(input) * inRate / 1_000_000
        let remainder = Decimal(available) / 1_000_000_000 - inputCost
        guard remainder >= 0 else { throw HelperError.questionLimit }
        let affordable: Int64 =
            outRate == 0 ? outputCeiling : NSDecimalNumber(decimal: remainder * 1_000_000 / outRate).int64Value
        let output = min(outputCeiling, model.maxOutput, model.context - input, affordable)
        guard output >= 4000 else { throw HelperError.questionLimit }
        return (output, try nano(inputCost + Decimal(output) * outRate / 1_000_000))
    }
}

public struct HelperRedactor: Sendable {
    public var correspondence: [String: String]
    public var counts: [String: Int] = [:]
    public var source: String?
    private var networks: [String: String] = [:]
    public init(correspondence: [String: String] = [:], source: String? = nil) {
        self.correspondence = correspondence
        self.source = source
    }
    private mutating func placeholder(_ raw: String, canonical: String, category: String) -> String {
        counts[category, default: 0] += 1
        let key = category + ":" + canonical
        if let found = correspondence[key] { return found }
        let number = correspondence.keys.filter { $0.hasPrefix(category + ":") }.count + 1
        let marker = "[\(source.map { $0+":" } ?? "")\(category)\(number)]"
        correspondence[key] = marker
        correspondence["inverse:" + marker] = raw
        return marker
    }
    private mutating func replace(_ text: String, pattern: String, transform: (inout Self, String) -> String) -> String
    {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let generated = #"\[(?:(?:폰|맥):)?(?:전화|이메일|BT|IP|공인IP|앱|기기|창|Mac|폰|Wi-Fi)[0-9]+\]|\[비밀값 지움\]|망[A-Z]+\.[0-9]+"#
        let exact = correspondence.keys.filter { $0.hasPrefix("inverse:") }.map {
            NSRegularExpression.escapedPattern(for: String($0.dropFirst(8)))
        }
        let protected = (try! NSRegularExpression(pattern: ([generated] + exact).joined(separator: "|"))).matches(
            in: text, range: NSRange(text.startIndex..., in: text)
        ).map(\.range)
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).filter { m in
            !protected.contains { NSIntersectionRange($0, m.range).length > 0 }
        }
        var result = ""
        var last = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            result += text[last..<range.lowerBound]
            result += transform(&self, String(text[range]))
            last = range.upperBound
        }
        result += text[last...]
        return result
    }
    public mutating func redact(_ text: String, known: [String: String] = [:]) -> String {
        let masked = Self.maskSecrets(text)
        counts["비밀값", default: 0] += masked.count
        var result = redactNames(masked.text, known: known)
        result = replace(result, pattern: #"(?i)\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\b"#) { s, v in
            s.placeholder(v, canonical: v.lowercased(), category: "BT")
        }
        result = replace(result, pattern: #"(?<![0-9])(?:\+82[ -]?10|010)[ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])"#) {
            s, v in
            var key = v.filter(\.isNumber)
            if key.hasPrefix("82") { key = "0" + key.dropFirst(2) }
            return s.placeholder(v, canonical: key, category: "전화")
        }
        result = replace(result, pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#) { s, v in
            s.placeholder(v, canonical: v.lowercased(), category: "이메일")
        }
        result = replace(result, pattern: #"(?<![0-9.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9.])"#) { s, v in
            let parts = v.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, parts.allSatisfy({ $0 < 256 }) else { return v }
            if parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1]))
                || (parts[0] == 192 && parts[1] == 168)
            {
                let key = parts.prefix(3).map(String.init).joined(separator: ".")
                if s.correspondence["network:" + key] == nil {
                    s.correspondence["network:" + key] =
                        "망"
                        + String(
                            UnicodeScalar(65 + s.correspondence.keys.filter { $0.hasPrefix("network:") }.count % 26)!)
                }
                s.counts["IP", default: 0] += 1
                let marker = s.correspondence["network:" + key]! + "." + String(parts[3])
                s.correspondence["inverse:" + marker] = v
                return marker
            }
            return s.placeholder(v, canonical: parts.map(String.init).joined(separator: "."), category: "공인IP")
        }
        result = replace(
            result, pattern: #"(?i)(?<![a-z0-9:])(?:[0-9a-f]{0,4}:){2,}[0-9a-f]{0,4}(?:%[a-z0-9]+)?(?![a-z0-9:])"#
        ) { s, v in
            var address = in6_addr()
            let raw = String(v.split(separator: "%", omittingEmptySubsequences: false)[0])
            guard inet_pton(AF_INET6, raw, &address) == 1 else { return v }
            let key = withUnsafeBytes(of: &address) { $0.map { String(format: "%02x", $0) }.joined() }
            return s.placeholder(v, canonical: key, category: "IP")
        }
        result = replace(result, pattern: #"/(?:Users|home)/[^/\s]+/"#) { s, _ in
            s.counts["경로", default: 0] += 1
            return "~/"
        }
        result = replace(result, pattern: #"\b(?:com|org|net|io|local)\.[A-Za-z0-9_]+(?:\.[A-Za-z0-9_$]+)+\b"#) {
            s, v in
            if v.hasPrefix("local.androidrelay.") || v.hasPrefix("com.android.") { return v }
            return s.placeholder(v, canonical: v, category: "앱")
        }
        return result
    }
    private mutating func redactNames(_ text: String, known: [String: String]) -> String {
        var result = text
        for (raw, category) in known.sorted(by: {
            $0.key.count == $1.key.count ? $0.key < $1.key : $0.key.count > $1.key.count
        }) where !raw.isEmpty {
            result = replace(result, pattern: NSRegularExpression.escapedPattern(for: raw)) { s, v in
                s.placeholder(v, canonical: v, category: category)
            }
        }
        return result
    }
    private mutating func redactNames(_ value: HelperJSON, known: [String: String]) -> HelperJSON {
        switch value {
        case .string(let s): return .string(redactNames(s, known: known))
        case .array(let a): return .array(a.map { redactNames($0, known: known) })
        case .object(let o): return .object(o.mapValues { redactNames($0, known: known) })
        default: return value
        }
    }
    public mutating func redactShellResult(_ value: HelperJSON, known: [String: String] = [:]) -> HelperJSON {
        let output = value["result"]
        let receipt = value["receipt"]
        let recorded = receipt["result"]
        var rest = value
        if output.object != nil { rest = rest.setting("result", .null) }
        if recorded.object != nil { rest = rest.setting("receipt", receipt.setting("result", .null)) }
        var safe = redact(rest, known: known)
        if output.object != nil { safe = safe.setting("result", redactNames(output, known: known)) }
        if recorded.object != nil {
            safe = safe.setting("receipt", safe["receipt"].setting("result", redactNames(recorded, known: known)))
        }
        return safe
    }
    public mutating func redact(_ value: HelperJSON, known: [String: String] = [:]) -> HelperJSON {
        switch value {
        case .string(let s): return .string(redact(s, known: known))
        case .array(let a): return .array(a.map { redact($0, known: known) })
        case .object(let o):
            return .object(
                o.mapValues { $0 }.reduce(into: [:]) { result, pair in
                    if Self.secretFields.contains(pair.key.lowercased()) { return }
                    result[pair.key] = redact(pair.value, known: known)
                })
        default: return value
        }
    }
    public mutating func redactProviderInput(_ value: HelperJSON, known: [String: String] = [:]) -> HelperJSON {
        if let fields = value.object, let type = fields["type"]?.string,
            type == "input_image" || type == "input_file"
        {
            let opaque = type == "input_image" ? "image_url" : "file_data"
            return .object(
                fields.reduce(into: [:]) { result, pair in
                    result[pair.key] = pair.key == opaque ? pair.value : redactProviderInput(pair.value, known: known)
                })
        }
        switch value {
        case .string(let text): return .string(redact(text, known: known))
        case .array(let values): return .array(values.map { redactProviderInput($0, known: known) })
        case .object(let fields):
            return .object(
                fields.reduce(into: [:]) { result, pair in
                    if !Self.secretFields.contains(pair.key.lowercased()) {
                        result[pair.key] = redactProviderInput(pair.value, known: known)
                    }
                })
        default: return value
        }
    }
    public func display(_ text: String) -> String {
        correspondence.filter { $0.key.hasPrefix("inverse:") }.sorted { $0.key.count > $1.key.count }.reduce(text) {
            $0.replacingOccurrences(of: String($1.key.dropFirst(8)), with: $1.value)
        }
    }
    static let secretFields: Set<String> = [
        "authorizationtoken", "encryptionkey", "pairingkey", "pairingtoken", "refreshtoken", "accesstoken", "idtoken",
        "password", "encrypted_content",
    ]
    private static let pathRoot =
        "(?:Applications|Library|System|Users|Volumes|apex|bin|data|dev|etc|home|mnt|opt|private|proc|sbin|sdcard|storage|system|tmp|usr|var|vendor)"
    private static let pathPart = "/(?![A-Za-z0-9_-]{32})(?:[A-Za-z_-]+[0-9]*|[0-9]+)"
    static let opaqueSecret =
        "(?<![A-Za-z0-9+/_=-])(?=[A-Za-z/_-]*[0-9+=])"
        + "(?!/\(pathRoot)(?:\(pathPart)){2,}+/?(?![A-Za-z0-9+/_=-]))[A-Za-z0-9+/_-]{33,}={0,2}(?![A-Za-z0-9+/_=-])"
    static let secretPatterns: [NSRegularExpression] = [
        #"(?i)Authorization[ \t]*:[ \t]*Bearer[ \t]+[^\s\"'<>]+"#,
        #"(?i)\b(?:authorizationToken|encryptionKey|pairingKey|pairingToken)\b[ \t]*[\"']?[ \t]*[:=][ \t]*[\"']?[^\s\"',}\]]+"#,
        #"(?i)sk-[A-Za-z0-9_-]{8,}"#,
        opaqueSecret,
        #"(?s)-----BEGIN ([A-Z0-9 ]*(?:PRIVATE KEY|CERTIFICATE))-----.*?-----END \1-----"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    private static let longLetters = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9+/_-])[A-Za-z]{32,}+(?![A-Za-z0-9+/_-])"#)

    static func maskSecrets(_ text: String) -> (text: String, count: Int) {
        let result = NSMutableString(string: text)
        let replacement = "[비밀값 지움]"
        var count = 0
        for regex in secretPatterns {
            count += regex.replaceMatches(
                in: result, range: NSRange(location: 0, length: result.length), withTemplate: replacement)
        }
        if result.length >= 32 {
            let words = longLetters.matches(in: result as String, range: NSRange(location: 0, length: result.length))
            for word in words.reversed() {
                var upper = 0
                var changes = 0
                var previous: Bool?
                for letter in result.substring(with: word.range) {
                    let capital = letter.isUppercase
                    if capital { upper += 1 }
                    if let previous, previous != capital { changes += 1 }
                    previous = capital
                }
                let length = word.range.length
                guard min(upper, length - upper) * 3 >= length, changes * 3 >= length else { continue }
                result.replaceCharacters(in: word.range, with: replacement)
                count += 1
            }
        }
        return (result as String, count)
    }
}

public enum HelperSecretRedaction {
    public static func preservingFactIDs(
        _ raw: HelperJSON, in masked: HelperJSON, tool: String? = nil, evidenceIDs: Set<String> = []
    ) -> HelperJSON {
        func uuid(_ key: String, _ source: HelperJSON, _ safe: HelperJSON) -> HelperJSON {
            guard let value = source[key].string, UUID(uuidString: value) != nil else { return safe }
            return safe.setting(key, .string(value))
        }
        func proposalID(_ source: HelperJSON, _ safe: HelperJSON) -> HelperJSON {
            guard let id = source["proposalID"].string else { return safe }
            let parts = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, UUID(uuidString: String(first)) != nil,
                parts.count == 1 || (!parts[1].isEmpty && parts[1].utf8.allSatisfy({ (48...57).contains($0) }))
            else { return safe }
            return safe.setting("proposalID", .string(id))
        }
        func receiptIDs(_ source: HelperJSON, _ safe: HelperJSON) -> HelperJSON {
            var value = proposalID(source, uuid("operationID", source, safe))
            if source["schemaVersion"].int == 3, (try? HelperWire.receiptV3(source)) != nil {
                value = uuid("runID", source, value).setting("observationIDs", source["observationIDs"])
                if let rows = source["restore"].array, let maskedRows = value["restore"].array,
                    rows.count == maskedRows.count
                {
                    value = value.setting(
                        "restore", .array(zip(rows, maskedRows).map { uuid("operationID", $0.0, $0.1) }))
                }
            }
            return value
        }
        func receipts(_ source: HelperJSON, _ safe: HelperJSON) -> HelperJSON {
            guard let originals = source.array, let values = safe.array, originals.count == values.count else {
                return safe
            }
            return .array(zip(originals, values).map { receiptIDs($0.0, $0.1) })
        }
        var value = uuid("observationID", raw, masked)
        if tool == "do_action" {
            value = proposalID(raw, value)
            if raw["proposal"].object != nil {
                value = value.setting("proposal", uuid("id", raw["proposal"], value["proposal"]))
            }
        }
        if tool == "peer_status", let rows = raw["recentChanges"].array, let safe = value["recentChanges"].array {
            value = value.setting("recentChanges", .array(zip(rows, safe).map { uuid("operationID", $0.0, $0.1) }))
        }
        if !evidenceIDs.isEmpty, let causes = raw["causes"].array, let safe = value["causes"].array {
            value = value.setting(
                "causes",
                .array(
                    zip(causes, safe).map { source, maskedCause in
                        guard let original = source["evidence"].array, let ids = maskedCause["evidence"].array else {
                            return maskedCause
                        }
                        return maskedCause.setting(
                            "evidence",
                            .array(
                                zip(original, ids).map { id, maskedID in
                                    guard let text = id.string, evidenceIDs.contains(text),
                                        UUID(uuidString: text) != nil
                                    else { return maskedID }
                                    return id
                                }))
                    }))
        }
        if let ids = raw["observationIDs"].array, ids.allSatisfy({ $0.string.flatMap(UUID.init(uuidString:)) != nil }) {
            value = value.setting("observationIDs", .array(ids))
        }
        if raw["receipt"].object != nil {
            value = value.setting("receipt", receiptIDs(raw["receipt"], value["receipt"]))
        }
        if raw["restore"].array != nil { value = value.setting("restore", receipts(raw["restore"], value["restore"])) }
        if raw["run_summary"].object != nil {
            var summary = uuid("runID", raw["run_summary"], value["run_summary"])
            for bucket in ["done", "failed", "notVerified", "notDone"] {
                summary = summary.setting(bucket, receipts(raw["run_summary"][bucket], summary[bucket]))
            }
            if let rows = raw["run_summary"]["steps"].array, let safe = summary["steps"].array {
                summary = summary.setting(
                    "steps",
                    .array(
                        zip(rows, safe).map { step, maskedStep in
                            let entry = uuid("operationID", step, maskedStep)
                            guard step["receipt"].object != nil else { return entry }
                            return entry.setting("receipt", receiptIDs(step["receipt"], entry["receipt"]))
                        }))
            }
            value = value.setting("run_summary", summary)
        }
        return value
    }
    public static func apply(_ value: HelperJSON) -> HelperJSON {
        switch value {
        case .string(let text):
            return .string(HelperRedactor.maskSecrets(text).text)
        case .array(let values): return .array(values.map(apply))
        case .object(let fields):
            return .object(
                fields.reduce(into: [:]) { out, pair in
                    if HelperRedactor.secretFields.contains(pair.key.lowercased()) { return }
                    out[pair.key] = apply(pair.value)
                })
        default: return value
        }
    }
    public static func applyProviderInput(_ value: HelperJSON) -> HelperJSON {
        if let fields = value.object, let type = fields["type"]?.string,
            type == "input_image" || type == "input_file"
        {
            let opaque = type == "input_image" ? "image_url" : "file_data"
            return .object(
                fields.reduce(into: [:]) { result, pair in
                    result[pair.key] = pair.key == opaque ? pair.value : applyProviderInput(pair.value)
                })
        }
        switch value {
        case .string(let text):
            return .string(HelperRedactor.maskSecrets(text).text)
        case .array(let values): return .array(values.map(applyProviderInput))
        case .object(let fields):
            return .object(
                fields.reduce(into: [:]) { out, pair in
                    if !HelperRedactor.secretFields.contains(pair.key.lowercased()) {
                        out[pair.key] = applyProviderInput(pair.value)
                    }
                })
        default: return value
        }
    }
}

public struct HelperSSEDecoder: Sendable {
    private var buffer = Data(), lines = [String](), event = "message", total = 0
    public init() {}
    public mutating func feed(_ bytes: Data) throws -> [(String, String)] {
        total += bytes.count
        guard total <= 4 * 1024 * 1024 else { throw HelperError.responseTooLarge }
        buffer.append(bytes)
        var result = [(String, String)]()
        while let newline = buffer.firstIndex(of: 10) {
            var line = buffer.prefix(upTo: newline)
            if line.last == 13 { line = line.dropLast() }
            guard let text = String(data: line, encoding: .utf8) else { throw HelperError.protocolMismatch }
            buffer.removeSubrange(...newline)
            if text.isEmpty {
                if !lines.isEmpty { result.append((event, lines.joined(separator: "\n"))) }
                lines = []
                event = "message"
            } else if text.hasPrefix("data:") {
                var v = String(text.dropFirst(5))
                if v.first == " " { v.removeFirst() }
                lines.append(v)
            } else if text.hasPrefix("event:") {
                event = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }
}
public struct HelperResponseAccumulator: Sendable {
    public private(set) var text = "", terminal: HelperJSON?, refused = false
    public private(set) var arguments: [String: String] = [:]
    public private(set) var webSources = [HelperWebSource]()
    public var webSearchCalls: Int64 { billedSearchCalls ?? Int64(searchIDs.count) }
    public private(set) var webSearchObserved = false
    private var searchIDs = Set<String>(), billedSearchCalls: Int64?
    private var rawTerminal: HelperJSON?
    public init() {}
    private mutating func observe(_ item: HelperJSON, fallback: String) {
        if item["type"].string == "web_search_call" {
            webSearchObserved = true
            if item["action"]["type"].string == "search" { searchIDs.insert(item["id"].string ?? fallback) }
        }
        for part in item["content"].array ?? [] where part["type"].string == "output_text" {
            for source in (part["annotations"].array ?? []).compactMap(HelperWebSource.citation)
            where !webSources.contains(source) {
                webSources.append(source)
                webSearchObserved = true
            }
        }
    }
    public mutating func consume(_ json: HelperJSON) throws {
        switch json["type"].string {
        case "response.output_text.delta": text += json["delta"].string ?? ""
        case "response.refusal.delta":
            refused = true
            text += json["delta"].string ?? ""
        case "response.function_call_arguments.delta":
            guard let id = json["item_id"].string else { throw HelperError.protocolMismatch }
            arguments[id, default: ""] += json["delta"].string ?? ""
        case "response.output_item.added", "response.output_item.done":
            observe(json["item"], fallback: "output:\(json["output_index"].int ?? -1)")
        case "response.web_search_call.in_progress", "response.web_search_call.searching",
            "response.web_search_call.completed":
            webSearchObserved = true
        case "response.output_text.annotation.added":
            if let source = HelperWebSource.citation(json["annotation"]), !webSources.contains(source) {
                webSources.append(source)
                webSearchObserved = true
            }
        case "response.completed", "response.incomplete", "response.failed":
            guard json["response"].object != nil else { throw HelperError.protocolMismatch }
            if let rawTerminal, rawTerminal != json["response"] { throw HelperError.protocolMismatch }
            rawTerminal = json["response"]
            terminal = rawTerminal
        case "error":
            let error = json["error"].object == nil ? json : json["error"]
            terminal = .object(["status": .string("failed"), "output": .array([]), "error": error])
        default: break
        }
        if let value = terminal {
            for (index, item) in (value["output"].array ?? []).enumerated() {
                observe(item, fallback: "output:\(index)")
            }
            if let billed = value["tool_usage"]["web_search"]["num_requests"].int, billed >= 0 {
                billedSearchCalls = billed
            } else if let observed = value["web_search_calls"].int, observed >= 0 {
                billedSearchCalls = observed
            }
            for source in HelperHostedWebSearch.sources(in: value) where !webSources.contains(source) {
                webSources.append(source)
                webSearchObserved = true
            }
            if webSearchObserved || webSearchCalls > 0 || !webSources.isEmpty {
                terminal = value.setting("web_search_calls", .int(webSearchCalls)).setting(
                    "web_sources", .array(webSources.map(\.json)))
            }
            if webSearchObserved { terminal = terminal?.setting("web_search_observed", .bool(true)) }
        }
        if let value = terminal, value["error"] != .null {
            terminal = value.setting(
                "error", .object(["code": value["error"]["code"], "param": value["error"]["param"]]))
        }
        if let terminal,
            (terminal["output"].array ?? []).flatMap({ $0["content"].array ?? [] }).contains(where: {
                $0["type"].string == "refusal"
            })
        {
            refused = true
        }
        guard text.utf8.count <= HelperLimits.answerBytes else { throw HelperError.responseTooLarge }
        if let terminal {
            try Self.validateOutput(terminal)
        }
    }
    public static func validateOutput(_ terminal: HelperJSON) throws {
        let bytes = (terminal["output"].array ?? []).flatMap { $0["content"].array ?? [] }
            .reduce(0) { $0 + ($1["text"].string ?? $1["refusal"].string ?? "").utf8.count }
        guard bytes <= HelperLimits.answerBytes else { throw HelperError.responseTooLarge }
    }
}
