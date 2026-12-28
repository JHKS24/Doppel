import AndroidRelayCore
import Combine
import Foundation

struct DoppRate: Equatable, Sendable {
    let input: Decimal
    let output: Decimal
    let read: Decimal?
    let write: Decimal?
    let request: Decimal

    init(_ input: Decimal, _ output: Decimal, _ read: Decimal?, _ write: Decimal? = nil, request: Decimal = 0) {
        self.input = input
        self.output = output
        self.read = read
        self.write = write
        self.request = request
    }

    private struct Tier: Equatable, Sendable {
        let after, through, start, end: Int?
        let days: [String]?
        let rate: DoppRate
    }
    private var tiers: [Tier] = []

    static func catalogue(_ fields: [String: Any]?, tiers: [[String: Any]]? = nil) -> Self? {
        guard let fields else { return nil }
        func price(_ values: [String: Any]) -> Self? {
            func number(_ name: String) -> Decimal? {
                guard let value = values[name] else { return nil }
                let text = String(describing: value)
                guard Double(text)?.isFinite == true, let d = Decimal(string: text), d >= 0 else { return nil }
                return d
            }
            guard let input = number("prompt"), let output = number("completion") else { return nil }
            return Self(
                input * 1e6, output * 1e6, (number("inputCacheRead") ?? number("input_cache_read")).map { $0 * 1e6 },
                (number("inputCacheWrite") ?? number("input_cache_write")).map { $0 * 1e6 },
                request: number("request") ?? 0)
        }
        guard var base = price(fields) else { return nil }
        for row in tiers ?? fields["overrides"] as? [[String: Any]] ?? [] {
            guard let rate = price(fields.merging(row) { _, value in value }) else { return nil }
            base.tiers.append(
                Tier(
                    after: (row["minInputTokensExclusive"] ?? row["min_prompt_tokens"]) as? Int,
                    through: row["maxInputTokens"] as? Int, start: row["utc_start"] as? Int,
                    end: row["utc_end"] as? Int,
                    days: row["utc_days"] as? [String], rate: rate))
        }
        return base
    }

    func applicable(to tokens: Int, at date: Date) -> Self {
        guard !tiers.isEmpty else { return self }
        let utc = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.gmt, from: date)
        let time = utc.hour! * 100 + utc.minute!
        let day = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"][utc.weekday! - 1]
        var match: Tier?
        for tier in tiers {
            if let lower = tier.after, tokens <= lower { continue }
            if let upper = tier.through, tokens > upper { continue }
            if tier.days?.contains(day) == false { continue }
            if let start = tier.start, let end = tier.end {
                let active = start < end ? (start..<end).contains(time) : time >= start || time < end
                if !active { continue }
            }
            if (tier.after ?? -1) >= (match?.after ?? -1) { match = tier }
        }
        return match?.rate ?? self
    }

    static func standard(_ item: AIConnection, at date: Date) -> Self? {
        switch (item.provider, item.model) {
        case (.claude, "claude-sonnet-4-6"), (.claude, "claude-sonnet-4-5"): return Self(3, 15, 0.30, 3.75)
        case (.claude, "claude-opus-4-6"), (.claude, "claude-opus-4-7"): return Self(5, 25, 0.50, 6.25)
        case (.claude, "claude-haiku-4-5"): return Self(1, 5, 0.1, 1.25)
        case (.claude, "claude-sonnet-5-5"): return Self(2, 10, 0.10, 2.50)
        case (.claude, "claude-opus-5-5"): return Self(4, 20, 0.20, 5)
        case (.gemini, "gemini-2.5-flash-lite"): return Self(0.10, 0.40, 0.01)
        case (.gemini, "gemini-4-carbon"): return Self(4, 20, 0.20)
        case (.deepSeek, "deepseek-flash"), (.deepSeek, "deepseek-v4-flash"), (.deepSeek, "deepseek-v4-pro"):
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let h = utc.component(.hour, from: date)
            let factor: Decimal =
                (2...6).contains(utc.component(.weekday, from: date)) && ((1..<4).contains(h) || (6..<10).contains(h))
                ? 2.0 : 1.0
            return item.model == "deepseek-v4-pro"
                ? Self(66 * factor / 100, 198 * factor / 100, 22 * factor / 1000)
                : Self(15 * factor / 100, 60 * factor / 100, 3 * factor / 1000)
        default: return nil
        }
    }
}

struct DoppUsage: Sendable {
    let input: Int
    let output: Int
    let cacheRead: Int?
    let cacheWrite: Int
    let charge: Decimal?
    let estimated: Bool

    var cacheFraction: Double? {
        guard let cacheRead, input > 0 else { return nil }
        return Double(cacheRead) / Double(input)
    }

    init(response: [String: Any], item: AIConnection, rate: DoppRate?, at date: Date = Date()) {
        let usage = (response["usage"] ?? response["usageMetadata"]) as? [String: Any] ?? [:]
        let details = (usage["input_tokens_details"] ?? usage["prompt_tokens_details"]) as? [String: Any]
        let go = item.provider == .openCodeGo ? usage["opencode"] as? [String: Any] : nil
        let billed = go?["tokens"] as? [String: Int]
        let cached =
            billed?["cache_read"]
            ?? (usage["cache_read_input_tokens"] ?? usage["cachedContentTokenCount"] ?? usage["prompt_cache_hit_tokens"]
            ?? details?["cached_tokens"]) as? Int
        let written =
            billed.map { ($0["cache_write_5m"] ?? 0) + ($0["cache_write_1h"] ?? 0) }
            ?? (usage["cache_creation_input_tokens"] ?? details?["cache_write_tokens"]) as? Int ?? 0
        let raw =
            (usage["input_tokens"] ?? usage["prompt_tokens"] ?? usage["promptTokenCount"]) as? Int
            ?? (usage["prompt_cache_miss_tokens"] as? Int).map { $0 + (cached ?? 0) }
        let generated = (usage["output_tokens"] ?? usage["completion_tokens"] ?? usage["candidatesTokenCount"]) as? Int
        let total =
            billed?["input"].map { $0 + (cached ?? 0) + written }
            ?? ((raw ?? 0) + (item.route == .messages ? (cached ?? 0) + written : 0))
        let completion = billed?["output"] ?? ((generated ?? 0) + (usage["thoughtsTokenCount"] as? Int ?? 0))
        input = total
        output = completion
        cacheRead = cached.flatMap {
            (0...max(0, total)).contains($0) && (raw != nil || billed?["input"] != nil) ? $0 : nil
        }
        cacheWrite = written
        func amount(_ field: String) -> Decimal? {
            (usage[field] as? NSNumber).flatMap { Decimal(string: $0.stringValue) }
        }
        if [.openRouter, .openCodeGo, .wiro].contains(item.provider), let amount = amount("cost") {
            charge = amount
            estimated = go?["estimated"] as? Bool == true
        } else if item.provider == .grok, let ticks = amount("cost_in_usd_ticks") {
            charge = ticks / 10_000_000_000
            estimated = false
        } else if let rate = rate?.applicable(to: total, at: date), raw != nil, generated != nil,
            total >= (cached ?? 0) + written,
            (cached ?? 0) == 0 || rate.read != nil, written == 0 || rate.write != nil
        {
            let newInput = Decimal(total - (cached ?? 0) - written) * rate.input
            let read = Decimal(cached ?? 0) * (rate.read ?? 0)
            let write = Decimal(written) * (rate.write ?? 0)
            charge = rate.request + (newInput + read + write + Decimal(completion) * rate.output) / 1_000_000
            estimated = true
        } else {
            charge = nil
            estimated = false
        }
    }
}

@MainActor final class DoppBilling: ObservableObject {
    struct Month: Codable {
        var input = 0, output = 0, cached = 0, cacheMeasured = 0, writes = 0, requests = 0, missing = 0
        var cost: Decimal = 0
        var estimated = false
        var cacheFraction: Double? { cacheMeasured > 0 ? Double(cached) / Double(cacheMeasured) : nil }
    }

    static func nativeMonth(_ entries: [HelperJSON], route: HelperRoute, month: String) -> Month {
        var state = Month()
        for row in entries {
            let event = row["event"]
            guard event["billing"].string == route.rawValue, event["month"].string == month,
                let input = event["usage"]["input"].int
            else { continue }
            let usage = event["usage"]
            state.requests += 1
            state.input += Int(input)
            state.output += Int(usage["output"].int ?? 0)
            state.writes += Int((usage["write30m"].int ?? 0) + (usage["write12h"].int ?? 0))
            if let read = usage["cached"].int {
                state.cacheMeasured += Int(input)
                state.cached += Int(read)
            }
        }
        return state
    }

    private let defaults: UserDefaults
    @Published private var months: [String: Month]
    @Published private var budgets: [String: Decimal]
    init(defaults: UserDefaults) {
        self.defaults = defaults
        months =
            defaults.data(forKey: "dopp.usage.v1").flatMap { try? JSONDecoder().decode([String: Month].self, from: $0) }
            ?? [:]
        budgets = (defaults.dictionary(forKey: "dopp.budgets.v1") ?? [:]).compactMapValues {
            ($0 as? NSNumber).flatMap { Decimal(string: $0.stringValue) }
        }
    }

    private func bucket(_ id: UUID, at date: Date) -> String {
        let values = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return "\(id.uuidString)/\(values.year!)/\(values.month!)"
    }
    func month(_ id: UUID, at date: Date = Date()) -> Month { months[bucket(id, at: date)] ?? Month() }
    func limit(_ id: UUID) -> Decimal? { budgets[id.uuidString] }

    func setLimit(_ limit: Decimal?, for id: UUID) {
        budgets[id.uuidString] = limit
        defaults.set(budgets.mapValues { NSDecimalNumber(decimal: $0) }, forKey: "dopp.budgets.v1")
    }

    func authorize(_ id: UUID) throws {
        guard let limit = limit(id) else { return }
        let current = month(id)
        if current.cost >= limit { throw AIServiceError.monthlyLimit }
    }

    func record(_ usage: DoppUsage, id: UUID, at date: Date = Date()) {
        var state = month(id, at: date)
        state.input += usage.input
        state.output += usage.output
        if let hits = usage.cacheRead {
            state.cached += hits
            state.cacheMeasured += usage.input
        }
        state.writes += usage.cacheWrite
        state.requests += 1
        if let charge = usage.charge { state.cost += charge } else { state.missing += 1 }
        state.estimated = state.estimated || usage.estimated
        months[bucket(id, at: date)] = state
        defaults.set(try? JSONEncoder().encode(months), forKey: "dopp.usage.v1")
    }
}
