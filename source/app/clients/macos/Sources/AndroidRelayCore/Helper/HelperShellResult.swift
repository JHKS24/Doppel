import Foundation

public enum HelperShellResultState: String, Sendable {
    case finished, timedOut, cancelledBeforeStart, refused, expired, unknown
}
public enum HelperShellResultFact: String, Sendable, CaseIterable {
    case remoteEndUnknown, cleanupUnconfirmed, protectedContentWithheld, bulkDataWithheld
}
public struct HelperShellResultMetadata: Sendable {
    public let state: HelperShellResultState
    public let exitCode: Int64?
    public let observedSignal: Int64?
    public let timedOut: Bool
    public let truncated: Bool
    public let elapsedMs: Int64
    public let stageExitCodes: [Int64?]
    public let facts: [HelperShellResultFact]
    public init(
        state: HelperShellResultState, exitCode: Int64? = nil, observedSignal: Int64? = nil,
        timedOut: Bool = false, truncated: Bool = false, elapsedMs: Int64 = 0,
        stageExitCodes: [Int64?] = [], facts: [HelperShellResultFact] = []
    ) {
        self.state = state
        self.exitCode = exitCode
        self.observedSignal = observedSignal
        self.timedOut = timedOut
        self.truncated = truncated
        self.elapsedMs = elapsedMs
        self.stageExitCodes = stageExitCodes
        self.facts = HelperShellResultFact.allCases.filter { facts.contains($0) }
    }
}

public struct HelperShellResult: Sendable {
    public let metadata: HelperShellResultMetadata
    public let stdout: String
    public let stderr: String
    public let shortened: Bool
    public var json: HelperJSON {
        .object([
            "state": .string(metadata.state.rawValue), "exitCode": metadata.exitCode.map(HelperJSON.int) ?? .null,
            "observedSignal": metadata.observedSignal.map(HelperJSON.int) ?? .null,
            "timedOut": .bool(metadata.timedOut), "truncated": .bool(metadata.truncated),
            "elapsedMs": .int(metadata.elapsedMs),
            "stageExitCodes": .array(metadata.stageExitCodes.map { $0.map(HelperJSON.int) ?? .null }),
            "facts": .array(metadata.facts.map { .string($0.rawValue) }),
            "stdout": .string(stdout), "stderr": .string(stderr), "shortened": .bool(shortened),
        ])
    }
    public var worstJSONBytes: Int { Self.worstJSONBytes(json) }

    public static func make(
        stdout: Data, stderr: Data, metadata: HelperShellResultMetadata,
        mask: HelperShellMask
    ) throws -> HelperShellResult {
        guard stdout.count <= 65536, stderr.count <= 65536 - stdout.count, metadata.stageExitCodes.count <= 4 else {
            throw HelperError.invalid
        }
        let filtered = HelperShellContentPolicy.filter(stdout: stdout, stderr: stderr)
        var facts = metadata.facts
        if filtered.protectedContentWithheld { facts.append(.protectedContentWithheld) }
        if filtered.bulkDataWithheld { facts.append(.bulkDataWithheld) }
        let safe = HelperShellResultMetadata(
            state: metadata.state, exitCode: metadata.exitCode, observedSignal: metadata.observedSignal,
            timedOut: metadata.timedOut, truncated: metadata.truncated, elapsedMs: metadata.elapsedMs,
            stageExitCodes: metadata.stageExitCodes, facts: facts)
        let out = mask.tokens(HelperShellMask.decodeUTF8(filtered.stdout))
        let err = mask.tokens(HelperShellMask.decodeUTF8(filtered.stderr))
        let full = HelperShellResult(
            metadata: safe, stdout: out.map(\.text).joined(), stderr: err.map(\.text).joined(), shortened: false)
        if full.worstJSONBytes <= 16384 { return full }
        let overhead = HelperShellResult(metadata: safe, stdout: "", stderr: "", shortened: false).worstJSONBytes
        let available = 16384 - overhead
        let outCost = out.reduce(0) { $0 + stringContentCost($1.text) }
        let errCost = err.reduce(0) { $0 + stringContentCost($1.text) }
        var outBudget = (available + 1) / 2
        var errBudget = available / 2
        if outCost <= outBudget {
            outBudget = outCost
            errBudget = available - outCost
        } else if errCost <= errBudget {
            errBudget = errCost
            outBudget = available - errCost
        }
        return try HelperShellResult(
            metadata: safe, stdout: middleCut(out, budget: outBudget), stderr: middleCut(err, budget: errBudget),
            shortened: true)
    }

    private static func middleCut(_ tokens: [HelperShellMaskToken], budget: Int) throws -> String {
        let costs = tokens.map { stringContentCost($0.text) }
        if costs.reduce(0, +) <= budget { return tokens.map(\.text).joined() }
        let bytes = tokens.map { $0.text.utf8.count }
        let total = bytes.reduce(0, +)
        func marker(_ removed: Int) -> String { "\n[가운데 \(removed)바이트 줄임]\n" }
        let markerCost = stringContentCost(marker(total))
        guard budget >= markerCost else { throw HelperError.invalid }
        let remainder = budget - markerCost
        let headBudget = (remainder + 1) / 2
        let tailBudget = remainder / 2
        var head = 0
        var tail = tokens.count
        var headCost = 0
        var tailCost = 0
        var keptBytes = 0
        while head < tail, headCost + costs[head] <= headBudget {
            headCost += costs[head]
            keptBytes += bytes[head]
            head += 1
        }
        while tail > head, tailCost + costs[tail - 1] <= tailBudget {
            tail -= 1
            tailCost += costs[tail]
            keptBytes += bytes[tail]
        }
        return tokens.prefix(head).map(\.text).joined() + marker(total - keptBytes)
            + tokens.suffix(from: tail).map(\.text).joined()
    }

    public static func stringContentCost(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { sum, scalar in
            let value = scalar.value
            if [34, 92, 47, 8, 9, 10, 12, 13].contains(value) { return sum + 2 }
            if value < 32 || (0x80...0x9f).contains(value) || (0x2000...0x20ff).contains(value) { return sum + 6 }
            return sum + (value < 0x80 ? 1 : value < 0x800 ? 2 : value < 0x10000 ? 3 : 4)
        }
    }

    public static func worstJSONBytes(_ value: HelperJSON) -> Int {
        switch value {
        case .null: return 4
        case .bool(let value): return value ? 4 : 5
        case .int(let value): return String(value).utf8.count
        case .number(let value): return value.utf8.count
        case .string(let value): return 2 + stringContentCost(value)
        case .array(let values): return 2 + max(0, values.count - 1) + values.reduce(0) { $0 + worstJSONBytes($1) }
        case .object(let values):
            return 2 + max(0, values.count - 1)
                + values.reduce(0) { $0 + 3 + stringContentCost($1.key) + worstJSONBytes($1.value) }
        }
    }
}
