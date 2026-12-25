import Darwin
import Foundation

public enum HelperJSON: Codable, Sendable, Equatable {
    case null, bool(Bool), int(Int64), number(String), string(String), array([HelperJSON]), object([String: HelperJSON])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Int64.self) {
            self = .int(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([HelperJSON].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: HelperJSON].self))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .number(let v):
            throw EncodingError.invalidValue(
                v,
                .init(
                    codingPath: encoder.codingPath,
                    debugDescription: "Use HelperJSON.data() to preserve an arbitrary JSON number"))
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    public subscript(_ key: String) -> HelperJSON { object?[key] ?? .null }
    public var object: [String: HelperJSON]? { if case .object(let v) = self { v } else { nil } }
    public var array: [HelperJSON]? { if case .array(let v) = self { v } else { nil } }
    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var int: Int64? {
        switch self {
        case .int(let value): return value
        case .number(let raw): return Self.exactInt64(raw)
        default: return nil
        }
    }
    public var number: String? { if case .number(let v) = self { v } else { nil } }
    public var isIntegerNumber: Bool {
        switch self {
        case .int: return true
        case .number(let raw):
            guard HelperJSONParser.validNumber(raw) else { return false }
            let unsigned = raw.first == "-" ? raw.dropFirst() : raw[...]
            let exponentStart = unsigned.firstIndex(where: { $0 == "e" || $0 == "E" })
            let mantissa = exponentStart.map { unsigned[..<$0] } ?? unsigned
            let exponentText = exponentStart.map { unsigned[unsigned.index(after: $0)...] } ?? "0"[...]
            let decimal = mantissa.firstIndex(of: ".")
            let fractionCount =
                decimal.map { mantissa.distance(from: mantissa.index(after: $0), to: mantissa.endIndex) } ?? 0
            let digits = mantissa.filter(\.isNumber)
            if digits.allSatisfy({ $0 == "0" }) { return true }
            let trailingZeroes = digits.reversed().prefix(while: { $0 == "0" }).count
            return Self.boundedExponent(exponentText, limit: raw.utf8.count + 1) >= fractionCount - trailingZeroes
        default: return false
        }
    }
    public func compareNumber(to bound: Int64) -> ComparisonResult? {
        if let value = int {
            return value == bound ? .orderedSame : (value < bound ? .orderedAscending : .orderedDescending)
        }
        guard case .number(let raw) = self, HelperJSONParser.validNumber(raw) else { return nil }
        let negative = raw.first == "-"
        let unsigned = negative ? raw.dropFirst() : raw[...]
        let exponentStart = unsigned.firstIndex(where: { $0 == "e" || $0 == "E" })
        let mantissa = exponentStart.map { unsigned[..<$0] } ?? unsigned
        let exponentText = exponentStart.map { unsigned[unsigned.index(after: $0)...] } ?? "0"[...]
        let decimal = mantissa.firstIndex(of: ".")
        let fractionCount =
            decimal.map { mantissa.distance(from: mantissa.index(after: $0), to: mantissa.endIndex) } ?? 0
        let allDigits = mantissa.utf8.filter { (0x30...0x39).contains($0) }
        guard let firstDigit = allDigits.firstIndex(where: { $0 != 0x30 }) else {
            return bound == 0 ? .orderedSame : (bound < 0 ? .orderedDescending : .orderedAscending)
        }
        var digits = Array(allDigits[firstDigit...])
        var scale = Self.boundedExponent(exponentText, limit: raw.utf8.count + 32) - fractionCount
        while digits.last == 0x30 {
            digits.removeLast()
            scale += 1
        }
        let boundText = String(bound)
        let boundNegative = bound < 0
        if negative != boundNegative { return negative ? .orderedAscending : .orderedDescending }
        let allBoundDigits = Array((boundNegative ? boundText.dropFirst() : boundText[...]).utf8)
        guard let firstBoundDigit = allBoundDigits.firstIndex(where: { $0 != 0x30 }) else {
            return negative ? .orderedAscending : .orderedDescending
        }
        var boundDigits = Array(allBoundDigits[firstBoundDigit...])
        let order = digits.count + scale
        let boundOrder = boundDigits.count
        let magnitude: ComparisonResult
        if order != boundOrder {
            magnitude = order < boundOrder ? .orderedAscending : .orderedDescending
        } else {
            let width = max(digits.count, boundDigits.count)
            digits += Array(repeating: 0x30, count: width - digits.count)
            boundDigits += Array(repeating: 0x30, count: width - boundDigits.count)
            magnitude =
                digits == boundDigits
                ? .orderedSame
                : (digits.lexicographicallyPrecedes(boundDigits) ? .orderedAscending : .orderedDescending)
        }
        if !negative { return magnitude }
        return magnitude == .orderedAscending
            ? .orderedDescending : (magnitude == .orderedDescending ? .orderedAscending : .orderedSame)
    }
    public func numericallyEquals(_ other: HelperJSON) -> Bool {
        let left = int.map(String.init) ?? number
        let right = other.int.map(String.init) ?? other.number
        guard let left, let right else { return false }
        let limit = left.utf8.count + right.utf8.count + 64
        return Self.normalizedNumber(left, limit: limit) == Self.normalizedNumber(right, limit: limit)
    }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var uint: Int64? {
        guard let s = string,
            s == "0" || (s.first != "0" && !s.isEmpty && s.utf8.allSatisfy({ (48...57).contains($0) })),
            let n = Int64(s), n >= 0
        else { return nil }
        return n
    }
    public func data() throws -> Data {
        if containsProviderNumber {
            var result = Data()
            try appendJSON(to: &result)
            return result
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
    public func text() throws -> String { String(decoding: try data(), as: UTF8.self) }
    public static func decode(_ data: Data) throws -> Self {
        var parser = try HelperJSONParser(data)
        return try parser.decode()
    }
    public static func decodeProvider(_ data: Data) throws -> Self {
        var parser = try HelperJSONParser(data, preserveNumbers: true)
        return try parser.decode()
    }
    public static func from<T: Encodable>(_ value: T) throws -> Self { try decode(JSONEncoder().encode(value)) }
    public func decoded<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: data()) }
    public func setting(_ key: String, _ value: HelperJSON) -> Self {
        var o = object ?? [:]
        o[key] = value
        return .object(o)
    }
    private var containsProviderNumber: Bool {
        switch self {
        case .number: return true
        case .array(let values): return values.contains(where: \.containsProviderNumber)
        case .object(let values): return values.values.contains(where: \.containsProviderNumber)
        default: return false
        }
    }
    private func appendJSON(to data: inout Data) throws {
        func append(_ text: String) { data.append(contentsOf: text.utf8) }
        switch self {
        case .null: append("null")
        case .bool(let value): append(value ? "true" : "false")
        case .int(let value): append(String(value))
        case .number(let value):
            guard HelperJSONParser.validNumber(value) else {
                throw EncodingError.invalidValue(
                    value, .init(codingPath: [], debugDescription: "Invalid JSON number token"))
            }
            append(value)
        case .string(let value): data.append(try Self.quoted(value))
        case .array(let values):
            append("[")
            for (index, value) in values.enumerated() {
                if index > 0 { append(",") }
                try value.appendJSON(to: &data)
            }
            append("]")
        case .object(let values):
            append("{")
            for (index, key) in values.keys.sorted().enumerated() {
                if index > 0 { append(",") }
                data.append(try Self.quoted(key))
                append(":")
                try values[key]!.appendJSON(to: &data)
            }
            append("}")
        }
    }
    private static func quoted(_ value: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private static func boundedExponent(_ text: Substring, limit: Int) -> Int {
        let negative = text.first == "-"
        let unsigned = (negative || text.first == "+") ? text.dropFirst() : text
        let significant = unsigned.drop(while: { $0 == "0" })
        guard !significant.isEmpty else { return 0 }
        let limitText = String(limit)
        if significant.count > limitText.count
            || (significant.count == limitText.count && String(significant) > limitText)
        {
            return negative ? -limit : limit
        }
        let value = Int(significant) ?? limit
        return negative ? -value : value
    }
    private static func normalizedNumber(_ raw: String, limit: Int) -> String? {
        guard HelperJSONParser.validNumber(raw) else { return nil }
        let negative = raw.first == "-"
        let unsigned = negative ? raw.dropFirst() : raw[...]
        let exponentStart = unsigned.firstIndex(where: { $0 == "e" || $0 == "E" })
        let mantissa = exponentStart.map { unsigned[..<$0] } ?? unsigned
        let exponentText = exponentStart.map { unsigned[unsigned.index(after: $0)...] } ?? "0"[...]
        let decimal = mantissa.firstIndex(of: ".")
        let fractionCount =
            decimal.map { mantissa.distance(from: mantissa.index(after: $0), to: mantissa.endIndex) } ?? 0
        let allDigits = mantissa.utf8.filter { (0x30...0x39).contains($0) }
        guard let firstDigit = allDigits.firstIndex(where: { $0 != 0x30 }) else { return "0" }
        var digits = Array(allDigits[firstDigit...])
        var scale = boundedExponent(exponentText, limit: limit) - fractionCount
        while digits.last == 0x30 {
            digits.removeLast()
            scale += 1
        }
        return (negative ? "-" : "+") + String(decoding: digits, as: UTF8.self) + "e" + String(scale)
    }
    private static func exactInt64(_ raw: String) -> Int64? {
        guard let normalized = normalizedNumber(raw, limit: raw.utf8.count + 32) else { return nil }
        if normalized == "0" { return 0 }
        guard let exponentIndex = normalized.lastIndex(of: "e"),
            let scale = Int(normalized[normalized.index(after: exponentIndex)...]), scale >= 0
        else { return nil }
        let negative = normalized.first == "-"
        let digitsStart = normalized.index(after: normalized.startIndex)
        let digits = normalized[digitsStart..<exponentIndex]
        guard digits.count + scale <= 19 else { return nil }
        let magnitude = String(digits) + String(repeating: "0", count: scale)
        return Int64((negative ? "-" : "") + magnitude)
    }
}

private struct HelperJSONCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?
    init(_ value: String) {
        stringValue = value
        intValue = nil
    }
    init(_ value: Int) {
        stringValue = String(value)
        intValue = value
    }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { self.init(intValue) }
}

private struct HelperJSONParser {
    private static let maximumNestingDepth = 512
    private let bytes: [UInt8]
    private let preserveNumbers: Bool
    private var index = 0
    init(_ data: Data, preserveNumbers: Bool = false) throws {
        guard String(data: data, encoding: .utf8) != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "JSON is not UTF-8"))
        }
        bytes = Array(data)
        self.preserveNumbers = preserveNumbers
    }
    mutating func decode() throws -> HelperJSON {
        whitespace()
        let decoded = try value(path: [], depth: 0)
        whitespace()
        guard index == bytes.count else { throw invalid([]) }
        return decoded
    }
    static func validNumber(_ text: String) -> Bool {
        guard text.utf8.allSatisfy({ $0 < 128 }) else { return false }
        let bytes = Array(text.utf8)
        var parser = NumberParser(bytes: bytes, index: 0)
        return parser.consume() && parser.index == bytes.count
    }
    private mutating func value(path: [any CodingKey], depth: Int) throws -> HelperJSON {
        whitespace()
        guard index < bytes.count else { throw invalid(path) }
        switch bytes[index] {
        case 0x6e:
            try literal("null", path: path)
            return .null
        case 0x74:
            try literal("true", path: path)
            return .bool(true)
        case 0x66:
            try literal("false", path: path)
            return .bool(false)
        case 0x22: return .string(try string(path: path))
        case 0x5b:
            guard depth < Self.maximumNestingDepth else { throw invalid(path) }
            return try array(path: path, depth: depth + 1)
        case 0x7b:
            guard depth < Self.maximumNestingDepth else { throw invalid(path) }
            return try object(path: path, depth: depth + 1)
        default: return try number(path: path)
        }
    }
    private mutating func literal(_ text: String, path: [any CodingKey]) throws {
        let token = Array(text.utf8)
        guard index + token.count <= bytes.count, Array(bytes[index..<index + token.count]) == token else {
            throw invalid(path)
        }
        index += token.count
    }
    private mutating func string(path: [any CodingKey]) throws -> String {
        let start = index
        index += 1
        var escaped = false
        while index < bytes.count {
            let byte = bytes[index]
            if byte < 0x20 { throw invalid(path) }
            index += 1
            if escaped {
                escaped = false
                continue
            }
            if byte == 0x5c {
                escaped = true
                continue
            }
            if byte == 0x22 {
                do { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) } catch {
                    throw invalid(path)
                }
            }
        }
        throw invalid(path)
    }
    private mutating func array(path: [any CodingKey], depth: Int) throws -> HelperJSON {
        index += 1
        whitespace()
        var result = [HelperJSON]()
        if consume(0x5d) { return .array(result) }
        while true {
            let itemPath = path + [HelperJSONCodingKey(result.count)]
            result.append(try value(path: itemPath, depth: depth))
            whitespace()
            if consume(0x5d) { return .array(result) }
            guard consume(0x2c) else { throw invalid(path) }
        }
    }
    private mutating func object(path: [any CodingKey], depth: Int) throws -> HelperJSON {
        index += 1
        whitespace()
        var result = [String: HelperJSON]()
        if consume(0x7d) { return .object(result) }
        while true {
            guard index < bytes.count, bytes[index] == 0x22 else { throw invalid(path) }
            let key = try string(path: path)
            whitespace()
            guard consume(0x3a) else { throw invalid(path) }
            let itemPath = path + [HelperJSONCodingKey(key)]
            result[key] = try value(path: itemPath, depth: depth)
            whitespace()
            if consume(0x7d) { return .object(result) }
            guard consume(0x2c) else { throw invalid(path) }
            whitespace()
        }
    }
    private mutating func number(path: [any CodingKey]) throws -> HelperJSON {
        let start = index
        var parser = NumberParser(bytes: bytes, index: index)
        guard parser.consume(), parser.index > start else { throw invalid(path) }
        index = parser.index
        let data = Data(bytes[start..<index])
        if preserveNumbers {
            let raw = String(decoding: data, as: UTF8.self)
            if let integer = try? JSONDecoder().decode(Int64.self, from: data), raw == String(integer) {
                return .int(integer)
            }
            return .number(raw)
        }
        do { return .int(try JSONDecoder().decode(Int64.self, from: data)) } catch {
            throw DecodingError.typeMismatch(
                Int64.self, .init(codingPath: path, debugDescription: "JSON number is not an Int64"))
        }
    }
    private mutating func whitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0a, 0x0d].contains(bytes[index]) { index += 1 }
    }
    private mutating func consume(_ byte: UInt8) -> Bool {
        whitespace()
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }
    private func invalid(_ path: [any CodingKey]) -> DecodingError {
        .dataCorrupted(.init(codingPath: path, debugDescription: "Invalid JSON at byte \(index)"))
    }
    private struct NumberParser {
        let bytes: [UInt8]
        var index: Int
        mutating func consume() -> Bool {
            if take(0x2d), index == bytes.count { return false }
            if take(0x30) {
                if index < bytes.count, isDigit(bytes[index]) { return false }
            } else {
                guard index < bytes.count, (0x31...0x39).contains(bytes[index]) else { return false }
                index += 1
                while index < bytes.count, isDigit(bytes[index]) { index += 1 }
            }
            if take(0x2e) {
                guard index < bytes.count, isDigit(bytes[index]) else { return false }
                while index < bytes.count, isDigit(bytes[index]) { index += 1 }
            }
            if index < bytes.count, [0x65, 0x45].contains(bytes[index]) {
                index += 1
                _ = take(0x2b) || take(0x2d)
                guard index < bytes.count, isDigit(bytes[index]) else { return false }
                while index < bytes.count, isDigit(bytes[index]) { index += 1 }
            }
            return true
        }
        private mutating func take(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }
        private func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    }
}

public enum HelperError: String, Error, Codable, Sendable {
    case noKey, keyUnavailable, busy, storeError, corruptStore, conflict, unavailable, wrongPeer,
        unsupported, invalid, tooLarge, modelUnavailable, priceUnknown, monthlyLimit, questionLimit,
        inputLimit, responseTooLarge, deadline, cancelled, offline, unauthorized, forbidden, creditExhausted,
        providerLimit, rateLimited, retryLater, unsupportedEffort, requestInvalid, redirected,
        serverUnavailable, protocolMismatch, providerDataUnreadable, unexpectedLocalFailure, incomplete, refused,
        uncertainCost, cooldown, userUndone,
        autoSlotsExhausted, pendingExternal, notFound, credentialRequired, planSignInRequired, planScopeMissing,
        planNotEligible, planUsageLimit, planAuthorizationInvalid, peerRouteUnavailable, peerRouteLost
}
public enum HelperLogWindow: String, Codable, Sendable { case thirtyMinutes = "30m", twoHours = "2h", today }
public enum HelperApplyMode: String, Codable, Sendable { case suggestOnly, auto }
public enum HelperApplyIntent: String, Codable, Sendable { case manual, auto, undo, autoUndo }
public struct HelperClock: Sendable {
    public var utc: @Sendable () -> Int64
    public var monotonic: @Sendable () -> Int64
    public var bootID: @Sendable () -> String
    public var sleep: @Sendable (Int64) async throws -> Void
    public init(
        utc: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        monotonic: @escaping @Sendable () -> Int64 = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) },
        bootID: @escaping @Sendable () -> String = { HelperClock.systemBootID() },
        sleep: @escaping @Sendable (Int64) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    ) {
        self.utc = utc
        self.monotonic = monotonic
        self.bootID = bootID
        self.sleep = sleep
    }
    public static func systemBootID() -> String {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return "unknown" }
        return "\(boot.tv_sec):\(boot.tv_usec)"
    }
    public static func month(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
}
public struct HelperTarget: Codable, Sendable, Equatable {
    public let installation: String
    public let device: String
    public let peerBinding: String
    public let subject: String?
    public init(installation: String, device: String, peerBinding: String, subject: String? = nil) {
        self.installation = installation
        self.device = device
        self.peerBinding = peerBinding
        self.subject = subject
    }
}
public struct HelperInvocation: Codable, Sendable, Equatable {
    public let screenID: String
    public let trigger: String
    public let errorCode: String?
    public let atUtcMs: String
    public let target: HelperTarget
    public init(screenID: String, trigger: String, errorCode: String? = nil, atUtcMs: String, target: HelperTarget) {
        self.screenID = screenID
        self.trigger = trigger
        self.errorCode = errorCode
        self.atUtcMs = atUtcMs
        self.target = target
    }
}
public struct HelperQuestion: Codable, Sendable, Equatable {
    public static let purposes: Set<String> = ["diagnosis", "digest", "settings", "followup", "judge"]
    public let id: String, conversationID: String, purpose: String, text: String, model: String, effort: String
    public let invocation: HelperInvocation
    public let capNanoUSD: String
    public let excludedContext: [String]
    public let attachmentIDs: [String]
    public init(
        id: String = UUID().uuidString.lowercased(), conversationID: String, purpose: String = "diagnosis",
        text: String, model: String = "gpt-6.1-sol", effort: String = "medium", invocation: HelperInvocation,
        capNanoUSD: String = "1000000000", excludedContext: [String] = [], attachmentIDs: [String] = []
    ) {
        self.id = id
        self.conversationID = conversationID
        self.purpose = purpose
        self.text = text
        self.model = model
        self.effort = effort
        self.invocation = invocation
        self.capNanoUSD = capNanoUSD
        self.excludedContext = excludedContext
        self.attachmentIDs = attachmentIDs
    }
}
public struct SettingBundle: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let groupID: String
    public let values: HelperJSON
    public let ownerRevision: String?
    public init(groupID: String, values: HelperJSON, ownerRevision: String? = nil) {
        schemaVersion = 1
        self.groupID = groupID
        self.values = values
        self.ownerRevision = ownerRevision
    }
}
public struct HelperContext: Codable, Sendable {
    public var payload: HelperJSON
    public var bundles: [String: SettingBundle]
    public var evidenceIDs: Set<String>
    public var knownLiterals: [String: String]
    public init(
        payload: HelperJSON, bundles: [String: SettingBundle] = [:], evidenceIDs: Set<String> = [],
        knownLiterals: [String: String] = [:]
    ) {
        self.payload = payload
        self.bundles = bundles
        self.evidenceIDs = evidenceIDs
        self.knownLiterals = knownLiterals
    }
}
public struct ValidatedReadCall: Sendable {
    public let name: String, callID: String
    public let arguments: HelperJSON
    public let timeoutMs: Int64
    public let deadline: ContinuousClock.Instant
    public init(name: String, callID: String, arguments: HelperJSON, timeoutMs: Int64 = 2_000) {
        self.name = name
        self.callID = callID
        self.arguments = arguments
        self.timeoutMs = timeoutMs
        deadline = .now + .milliseconds(timeoutMs)
    }
}
public struct ValidatedChange: Codable, Sendable, Equatable {
    public let actionID: String
    public let value: HelperJSON
    public let target: HelperTarget
    public init(actionID: String, value: HelperJSON, target: HelperTarget) {
        self.actionID = actionID
        self.value = value
        self.target = target
    }
}
public struct ObservedChange: Sendable {
    public let changed: Bool
    public let observedBundle: SettingBundle?
    public let completion: String
    public let verification: String
    public init(
        changed: Bool, observedBundle: SettingBundle?, completion: String = "confirmed",
        verification: String = "notRequested"
    ) {
        self.changed = changed
        self.observedBundle = observedBundle
        self.completion = completion
        self.verification = verification
    }
}
public struct HelperPrice: Codable, Sendable, Equatable {
    public var id: String, tier: String, input: String, output: String
    public var cached: String?, write30m: String?, write12h: String?
    public var longThreshold: Int64?
    public var longInputMultiplier: String, longOutputMultiplier: String, source: String
    public var webSearchUSDPerCall: String?
    public init(
        id: String, tier: String, input: String, output: String, cached: String? = nil, write30m: String? = nil,
        write12h: String? = nil, longThreshold: Int64? = nil, longInputMultiplier: String = "1",
        longOutputMultiplier: String = "1", source: String
    ) {
        self.id = id
        self.tier = tier
        self.input = input
        self.output = output
        self.cached = cached
        self.write30m = write30m
        self.write12h = write12h
        self.longThreshold = longThreshold
        self.longInputMultiplier = longInputMultiplier
        self.longOutputMultiplier = longOutputMultiplier
        self.source = source
    }
}
public struct HelperModel: Codable, Sendable, Equatable {
    public var id: String
    public var efforts: [String]
    public var defaultEffort: String?
    public var context: Int64, maxInput: Int64, maxOutput: Int64
    public var explicitCache: Bool
    public var price: HelperPrice
    public var snapshots: [String]
    public var available: Bool
    public var fetchedAtUtcMs: String
    public var shutdownDate: String?
    public init(
        id: String, efforts: [String], defaultEffort: String?, context: Int64, maxInput: Int64,
        maxOutput: Int64, explicitCache: Bool, price: HelperPrice, snapshots: [String], available: Bool,
        fetchedAtUtcMs: String, shutdownDate: String? = nil
    ) {
        self.id = id
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.context = context
        self.maxInput = maxInput
        self.maxOutput = maxOutput
        self.explicitCache = explicitCache
        self.price = price
        self.snapshots = snapshots
        self.available = available
        self.fetchedAtUtcMs = fetchedAtUtcMs
        self.shutdownDate = shutdownDate
    }
}
public struct HelperUsage: Codable, Sendable, Equatable {
    public var input: Int64, cached: Int64, write30m: Int64, write12h: Int64, output: Int64, reasoning: Int64
    public var webSearchCalls: Int64
    public init(
        input: Int64, cached: Int64 = 0, write30m: Int64 = 0, write12h: Int64 = 0, output: Int64, reasoning: Int64 = 0,
        webSearchCalls: Int64 = 0
    ) {
        self.input = input
        self.cached = cached
        self.write30m = write30m
        self.write12h = write12h
        self.output = output
        self.reasoning = reasoning
        self.webSearchCalls = webSearchCalls
    }
    private enum CodingKeys: String, CodingKey {
        case input, cached, write30m, write12h, output, reasoning, webSearchCalls
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        input = try values.decode(Int64.self, forKey: .input)
        cached = try values.decode(Int64.self, forKey: .cached)
        write30m = try values.decode(Int64.self, forKey: .write30m)
        write12h = try values.decode(Int64.self, forKey: .write12h)
        output = try values.decode(Int64.self, forKey: .output)
        reasoning = try values.decode(Int64.self, forKey: .reasoning)
        webSearchCalls = try values.decodeIfPresent(Int64.self, forKey: .webSearchCalls) ?? 0
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(input, forKey: .input)
        try values.encode(cached, forKey: .cached)
        try values.encode(write30m, forKey: .write30m)
        try values.encode(write12h, forKey: .write12h)
        try values.encode(output, forKey: .output)
        try values.encode(reasoning, forKey: .reasoning)
        if webSearchCalls != 0 { try values.encode(webSearchCalls, forKey: .webSearchCalls) }
    }
}
public struct HelperProposal: Sendable, Codable {
    public var id: String, answerID: String, conversationID: String, reason: String
    public var change: ValidatedChange
    public var expected: SettingBundle?
    public var evidenceValid: Bool
    public var remoteExpectation: HelperJSON?
    public init(
        id: String, answerID: String, conversationID: String, reason: String, change: ValidatedChange,
        expected: SettingBundle?, evidenceValid: Bool, remoteExpectation: HelperJSON? = nil
    ) {
        self.id = id
        self.answerID = answerID
        self.conversationID = conversationID
        self.reason = reason
        self.change = change
        self.expected = expected
        self.evidenceValid = evidenceValid
        self.remoteExpectation = remoteExpectation
    }
}
public struct HelperEvent: Sendable {
    public enum Kind: String, Sendable {
        case collecting, preview, checking, readResult, partial, text, cost, retrying, answerMeta, answer, proposal,
            operation, error, stopped
    }
    public let kind: Kind
    public let value: HelperJSON
    public let error: HelperError?
    public init(_ kind: Kind, _ value: HelperJSON = .null, error: HelperError? = nil) {
        self.kind = kind
        self.value = value
        self.error = error
    }
}
public struct HelperPeerLiveness: Sendable {
    public let binding: String
    public let live: Bool
    public let intended: Bool
    public init(binding: String, live: Bool, intended: Bool) {
        self.binding = binding
        self.live = live
        self.intended = intended
    }
}
public typealias ToolResult = HelperJSON
public typealias OperationReceipt = HelperJSON
public enum HelperKeyState: String, Sendable { case missing, available, unreadable }
public protocol HelperKeyProviding: Sendable {
    func status() async -> HelperKeyState
    func authorizationHeader() async throws -> String
}
public struct HelperKeyDetails: Sendable, Equatable {
    public let state: HelperKeyState, suffix: String?, checkedAtUtcMs: String?, modelCount: Int?, fromMac: Bool,
        validationRejected: Bool
    public init(
        state: HelperKeyState, suffix: String? = nil, checkedAtUtcMs: String? = nil, modelCount: Int? = nil,
        fromMac: Bool = false, validationRejected: Bool = false
    ) {
        self.state = state
        self.suffix = suffix
        self.checkedAtUtcMs = checkedAtUtcMs
        self.modelCount = modelCount
        self.fromMac = fromMac
        self.validationRejected = validationRejected
    }
}
public protocol HelperKeyDetailsProviding: HelperKeyProviding {
    func details() async -> HelperKeyDetails
}
public struct HelperNoKeyProvider: HelperKeyProviding {
    public init() {}
    public func status() async -> HelperKeyState { .missing }
    public func authorizationHeader() async throws -> String { throw HelperError.noKey }
}
public enum HelperPlanState: String, Codable, Sendable { case signedOut, signedIn, signInRequired, scopeMissing }
public struct HelperPlanStatus: Codable, Equatable, Sendable {
    public let state: HelperPlanState, email: String?
    public init(state: HelperPlanState, email: String? = nil) {
        self.state = state
        self.email = email
    }
}
public protocol HelperPlanProviding: Sendable {
    func status() async -> HelperPlanStatus
    func authorizationHeader() async throws -> String
    func unauthorized() async -> Bool
}
public struct HelperNoPlanProvider: HelperPlanProviding {
    public init() {}
    public func status() async -> HelperPlanStatus { .init(state: .signedOut) }
    public func authorizationHeader() async throws -> String { throw HelperError.planSignInRequired }
    public func unauthorized() async -> Bool { false }
}
public enum HelperBilling: String, Codable, Sendable { case apiKey, chatgptPlan }
public struct HelperPlanModel: Codable, Sendable, Equatable {
    public let id: String, displayName: String
    public var efforts: [String], defaultEffort: String?, context: Int64?, maxInput: Int64?, maxOutput: Int64?
    public init(
        id: String, displayName: String, efforts: [String] = [], defaultEffort: String? = nil, context: Int64? = nil,
        maxInput: Int64? = nil, maxOutput: Int64? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.context = context
        self.maxInput = maxInput
        self.maxOutput = maxOutput
    }
}
public protocol HelperContextProviding: Sendable {
    func collect(_ invocation: HelperInvocation, window: HelperLogWindow) async throws -> HelperContext
    func read(_ call: ValidatedReadCall, boundTo: HelperTarget) async -> ToolResult
}
public struct HelperHTTPRequest: Sendable {
    public let url: URL, method: String
    public let body: Data?
    public let authorization: String?
    public let idleTimeout: TimeInterval?
    public let notSent: (@Sendable () -> Void)?
    public init(
        url: URL, method: String, body: Data? = nil, authorization: String? = nil, idleTimeout: TimeInterval? = nil,
        notSent: (@Sendable () -> Void)? = nil
    ) {
        self.notSent = notSent
        self.url = url
        self.method = method
        self.body = body
        self.authorization = authorization
        self.idleTimeout = idleTimeout
    }
}
public struct HelperHTTPStream: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let bytes: AsyncThrowingStream<Data, Error>
    public let cancel: @Sendable () -> Void
    public init(
        status: Int, headers: [String: String], bytes: AsyncThrowingStream<Data, Error>,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.status = status
        self.headers = headers
        self.bytes = bytes
        self.cancel = cancel
    }
}
public protocol HelperHTTPTransport: Sendable {
    var supportsBackgroundResponses: Bool { get }
    func open(_ request: HelperHTTPRequest) async throws -> HelperHTTPStream
}
extension HelperHTTPTransport { public var supportsBackgroundResponses: Bool { false } }
