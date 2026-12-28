import AndroidRelayCore
import Foundation

struct HelperCatalogParser {
    static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
    static func section(_ name: String, _ page: String, level: Int = 2) throws -> String {
        let lines = page.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let marker = String(repeating: "#", count: level) + " " + name
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == marker }) else {
            throw HelperError.priceUnknown
        }
        return lines.dropFirst(start + 1).prefix { line in
            let heading = matches(#"^(#{1,6})\s"#, line).first?[1].count
            return heading.map { $0 > level } ?? true
        }.joined(separator: "\n")
    }
    static func list(_ value: HelperJSON) throws -> [HelperJSON] {
        guard value["object"].string == "list", let items = value["data"].array else { throw HelperError.invalid }
        var ids = Set<String>()
        return try items.map { row in
            try HelperWire.bounded(row["id"])
            try HelperWire.bounded(row["owned_by"])
            guard let id = row["id"].string, id.range(of: #"^[a-zA-Z0-9._:-]+$"#, options: .regularExpression) != nil,
                row["created"].int ?? -1 >= 0, ids.insert(id).inserted
            else { throw HelperError.invalid }
            if row["shutdown_date"] != .null {
                guard
                    row["shutdown_date"].string?.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
                else { throw HelperError.invalid }
            }
            return .object([
                "id": row["id"], "created": row["created"], "owned_by": row["owned_by"],
                "shutdown_date": row["shutdown_date"],
            ])
        }
    }
    static func featured(_ page: String) throws -> [String] { pageIDs((try? section("Featured models", page)) ?? "") }
    static func pageIDs(_ index: String) -> [String] {
        var seen = Set<String>()
        return matches(#"/api/docs/models/([a-zA-Z0-9._-]+)"#, index).compactMap { match in
            let raw = match[1]
            let id = raw.hasSuffix(".md") ? String(raw.dropLast(3)) : raw
            return id != "all" && seen.insert(id).inserted ? id : nil
        }
    }
    static func pageEffortText(_ page: String) -> String? {
        matches(#"`reasoning\.effort` supports ([^.]+)\."#, page).first?[1]
    }
    static func efforts(id: String, page: String, guide: String?, pageID: String? = nil) -> (
        values: [String], defaultValue: String?, source: HelperCatalogEntry.EffortSource
    ) {
        if let text = pageEffortText(page) {
            return (
                matches(#"`([a-z]+)`"#, text).map { $0[1] }, matches(#"`([a-z]+)` \(default\)"#, text).first?[1], .page
            )
        }
        guard let guide, let effortSection = try? section("Reasoning effort", guide) else { return ([], nil, .none) }
        let sections = effortSection + "\n" + ((try? section("Reasoning mode", guide)) ?? "")
        let prose = sections.replacingOccurrences(of: #"(?s)```.*?```"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("|") }.joined(
                separator: " "
            )
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard
            let valuesText = matches(#"Supported values are model-dependent and can include ([^.]+)\."#, prose).first?[
                1]
        else { return ([], nil, .none) }
        let values = matches(#"`([a-z]+)`"#, valuesText).map { $0[1] }
        let names = Set([id] + [pageID].compactMap { $0 } + matches(#"Model ID: `([^`]+)`"#, page).map { $0[1] })
            .map { $0.lowercased().replacingOccurrences(of: "-", with: " ") }
        let sentences = prose.replacingOccurrences(
            of: #"(?<=[.!?])\s+(?=[A-Z`\[])"#, with: "\u{1F}", options: .regularExpression
        ).components(separatedBy: "\u{1F}")
        let relevant = sentences.filter { sentence in
            let normalized = sentence.lowercased().replacingOccurrences(of: "-", with: " ")
            return names.contains {
                normalized.range(
                    of: "(?<![a-z0-9.])" + NSRegularExpression.escapedPattern(for: $0) + "(?![a-z0-9.])",
                    options: .regularExpression) != nil
            }
        }
        guard !values.isEmpty, !relevant.isEmpty else { return ([], nil, .none) }
        var rejected = Set<String>()
        var defaultValue: String?
        for sentence in relevant {
            if let rejection = matches(
                #"(?i)(?:does not support|do not support|rejects?|doesn't support)\b(.*)"#, sentence
            ).first?[1] {
                let beforeDefault = rejection.components(separatedBy: "default").first ?? rejection
                rejected.formUnion(matches(#"`([a-z]+)`"#, beforeDefault).map { $0[1] }.filter { values.contains($0) })
            }
            if let stated = matches(#"(?i)defaults? to `([a-z]+)`"#, sentence).first?[1], values.contains(stated) {
                defaultValue = stated
            }
        }
        return (
            values.filter { !rejected.contains($0) }, defaultValue.flatMap { rejected.contains($0) ? nil : $0 }, .guide
        )
    }
    static func entry(
        id: String, pageID: String, page: String, pricing: String, guide: String? = nil, now: Int64,
        shutdown: String? = nil
    ) throws -> HelperCatalogEntry {
        let ids = documentedIDs(page)
        guard isConversationID(id), ids.contains(id), textConversation(page) != false else {
            throw HelperError.modelUnavailable
        }
        var entry = HelperCatalogEntry(id: id, pageID: pageID, fetchedAtUtcMs: String(now), shutdownDate: shutdown)
        let details = (try? section("Model details", page)) ?? ""
        func count(_ pattern: String) -> Int64? {
            guard let value = matches(pattern, details).first?[1],
                let number = Int64(value.replacingOccurrences(of: ",", with: "")), number > 0
            else { return nil }
            return number
        }
        let effort = efforts(id: id, page: page, guide: guide, pageID: pageID)
        entry.efforts = effort.values
        entry.defaultEffort = effort.defaultValue
        entry.effortSource = effort.source
        entry.context = count(#"([0-9,]+) context window"#)
        entry.maxInput = count(#"Maximum input tokens: ([0-9,]+)"#)
        entry.maxOutput = count(#"([0-9,]+) max output tokens"#)
        entry.snapshots = ids
        entry.documentationReadable = textConversation(page) == true
        let features = (try? section("Supported features", page)) ?? ""
        let endpoints = (try? section("Endpoints", page)) ?? ""
        entry.apiSupported =
            ["streaming", "function_calling", "structured_outputs"].allSatisfy { feature in
                !matches("(?:^|\\n)- " + feature + "(?:\\r?\\n|$)", features).isEmpty
            } && endpoints.contains("| Responses | `v1/responses` | Supported |")
        entry.price = try? price(id: id, pageID: pageID, page: page, pricing: pricing)
        return entry
    }
    static func parse(
        id: String, page: String, pricing: String, now: Int64, available: Bool, shutdown: String? = nil,
        guide: String? = nil
    ) throws -> HelperModel {
        let pageID = matches(#"Model ID: `([^`]+)`"#, page).first?[1] ?? id
        return try entry(
            id: id, pageID: pageID, page: page, pricing: pricing, guide: guide, now: now, shutdown: shutdown
        ).keyModel(available: available)
    }
    static func price(id: String, pageID: String, page: String, pricing: String) throws -> HelperPrice {
        let pricingPage = (try? section("Pricing", page)) ?? ""
        let table = (try? section("Text tokens", pricingPage, level: 3)) ?? ""
        func cells(_ line: String) -> [String] {
            line.split(separator: "|", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        var rates = [String: String]()
        for line in table.components(separatedBy: "\n") {
            let row = cells(line)
            guard let label = row.first, ["Input", "Cached input", "Cache writes", "Output"].contains(label) else {
                continue
            }
            guard row.count == 3, row[1].hasPrefix("$"), row[2] == "1M tokens" else { throw HelperError.priceUnknown }
            let amount = String(row[1].dropFirst())
            _ = try HelperMoney.decimal(amount)
            rates[label] = amount
        }
        let standard = (try? section("Standard pricing data", pricing, level: 3)) ?? ""
        let canonical = matches(#"Model ID: `([^`]+)`"#, page).first?[1] ?? pageID
        let row =
            standard.components(separatedBy: "\n").map(cells).first { $0.first == canonical || $0.first == pageID }
            ?? []
        func money(_ index: Int) throws -> String? {
            guard row.indices.contains(index), row[index] != "-" else { return nil }
            guard row[index].hasPrefix("$") else { throw HelperError.priceUnknown }
            let value = String(row[index].dropFirst())
            _ = try HelperMoney.decimal(value)
            return value
        }
        if rates["Input"] == nil { rates["Input"] = try money(1) }
        if rates["Output"] == nil { rates["Output"] = try money(2) }
        if rates["Cached input"] == nil { rates["Cached input"] = try money(3) }
        if rates["Cache writes"] == nil, row.count == 11 { rates["Cache writes"] = try money(4) }
        guard let input = rates["Input"], let output = rates["Output"] else { throw HelperError.priceUnknown }
        func ratio(_ long: Int, _ short: Int) throws -> String {
            guard let a = try money(long), let b = try money(short), try HelperMoney.decimal(b) > 0 else {
                throw HelperError.priceUnknown
            }
            let ratio = try HelperMoney.decimal(a) / HelperMoney.decimal(b)
            return NSDecimalNumber(decimal: ratio).stringValue
        }
        let threshold = matches(#"more than ([0-9]+(?:\.[0-9]+)?)K input tokens"#, pricingPage).first.flatMap {
            Decimal(string: $0[1], locale: Locale(identifier: "en_US_POSIX"))
        }.flatMap { count -> Int64? in
            let value = count * 1000
            guard value > 0, value <= Decimal(Int64.max) else { return nil }
            let number = NSDecimalNumber(decimal: value).int64Value
            return Decimal(number) == value ? number : nil
        }
        let old = matches(
            #"more than ([0-9]+)K input tokens are priced at ([0-9.]+)x input and cache rates and ([0-9.]+)x output for the full request"#,
            pricingPage
        ).first
        var inputMultiplier = "1"
        var outputMultiplier = "1"
        let standardLong = row.count == 11 && row.dropFirst(6).contains { $0 != "-" }
        if standardLong {
            inputMultiplier = try ratio(6, 1)
            outputMultiplier = try ratio(7, 2)
            if inputMultiplier != "1" || outputMultiplier != "1" {
                guard threshold != nil else { throw HelperError.priceUnknown }
            }
            for (short, long) in [(3, 8), (4, 9), (5, 10)] {
                if let shortRate = try money(short), let longRate = try money(long) {
                    guard
                        try HelperMoney.decimal(shortRate) * HelperMoney.decimal(inputMultiplier)
                            == HelperMoney.decimal(longRate)
                    else { throw HelperError.priceUnknown }
                } else if try money(short) != nil || money(long) != nil {
                    throw HelperError.priceUnknown
                }
            }
        } else if let old {
            inputMultiplier = old[2]
            outputMultiplier = old[3]
        }
        if pricingPage.contains("long-context") || pricingPage.contains("more than") {
            guard threshold != nil, standardLong || old != nil else { throw HelperError.priceUnknown }
        }
        let price = HelperPrice(
            id: id, tier: "default", input: input, output: output, cached: rates["Cached input"],
            write30m: rates["Cache writes"], write12h: row.count == 11 ? try money(5) : nil,
            longThreshold: threshold, longInputMultiplier: inputMultiplier, longOutputMultiplier: outputMultiplier,
            source: "https://developers.openai.com/api/docs/models/\(pageID).md")
        _ = try HelperMoney.rates(price, input: 0)
        if let threshold { _ = try HelperMoney.rates(price, input: threshold + 1) }
        if let cached = price.cached, try HelperMoney.decimal(cached) > HelperMoney.decimal(input) {
            throw HelperError.priceUnknown
        }
        return price
    }
    static func planList(_ value: HelperJSON) throws -> [HelperPlanModel] {
        guard let rows = value["models"].array else { throw HelperError.protocolMismatch }
        var seen = Set<String>()
        return try rows.filter { $0["visibility"].string == "list" }.map { row in
            try HelperWire.bounded(row["slug"])
            guard let id = row["slug"].string, let name = row["display_name"].string, seen.insert(id).inserted else {
                throw HelperError.protocolMismatch
            }
            return HelperPlanModel(id: id, displayName: name)
        }.filter { isConversationID($0.id) }
    }
    static func isConversationID(_ id: String) -> Bool {
        id.lowercased().range(
            of:
                #"(?:^|[-_.:])(?:image|speech|tts|audio|realtime|live|transcribe|transcription|whisper|embedding|moderation|sora|dall-e)(?:$|[-_.:])"#,
            options: .regularExpression) == nil
    }
    static func documentedIDs(_ page: String) -> [String] {
        let sections = ["Snapshots", "Model IDs"].compactMap { try? section($0, page) }
        let ids =
            sections.isEmpty
            ? matches(#"Model ID: `([^`]+)`"#, page).map { $0[1] }
            : sections.flatMap { matches(#"- `([^`]+)`"#, $0).map { $0[1] } }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
    static func textConversation(_ page: String) -> Bool? {
        guard let details = try? section("Model details", page) else { return nil }
        let modalities = ["Input", "Output"].compactMap { direction in
            matches("(?:^|\\n)- " + direction + " modalities: ([^\\r\\n]+)", details).first?[1]
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        if modalities.contains(where: { !$0.contains("text") }) { return false }
        return modalities.count == 2 ? true : nil
    }
    static func applyingPlanMetadata(_ models: [HelperPlanModel], pageID: String, page: String, guide: String? = nil)
        -> [HelperPlanModel]
    {
        let ids = documentedIDs(page)
        return models.compactMap { model in
            guard model.id == pageID || ids.contains(model.id) else { return model }
            if textConversation(page) == false { return nil }
            return (try? planMetadata(model, page: page, guide: guide)) ?? model
        }
    }
    static func planMetadata(_ model: HelperPlanModel, page: String, guide: String? = nil) throws -> HelperPlanModel {
        guard textConversation(page) == true else { throw HelperError.modelUnavailable }
        return try entry(
            id: model.id, pageID: matches(#"Model ID: `([^`]+)`"#, page).first?[1] ?? model.id, page: page, pricing: "",
            guide: guide, now: 0
        ).planModel(name: model.displayName)
    }
    static func merge(old: HelperModel, new: HelperModel) throws -> (effective: HelperModel, pending: Bool) {
        var effective = new
        var pending = false
        let before = try HelperJSON.from(old.price)
        let after = try HelperJSON.from(new.price)
        var values = after
        for key in ["input", "output", "cached", "write30m", "write12h", "longInputMultiplier", "longOutputMultiplier"]
        {
            let a = try before[key].string.map(HelperMoney.decimal)
            let b = try after[key].string.map(HelperMoney.decimal)
            if a != b {
                if let a, let b {
                    if min(a, b) == 0 || max(a, b) >= min(a, b) * 2 { pending = true }
                    if b < a { values = values.setting(key, before[key]) }
                } else {
                    pending = true
                    if b == nil { values = values.setting(key, before[key]) }
                }
            }
        }
        let a = old.price.longThreshold
        let b = new.price.longThreshold
        if a != b {
            if a == nil || b == nil || max(a!, b!) >= min(a!, b!) * 2 { pending = true }
            values = values.setting(
                "longThreshold",
                min(a ?? Int64.max, b ?? Int64.max) == Int64.max ? .null : .int(min(a ?? Int64.max, b ?? Int64.max)))
        }
        effective.price = try values.decoded(HelperPrice.self)
        if !pending { effective = new }
        return (effective, pending)
    }
}
actor ModelCatalog {
    static let formatVersion: Int64 = 1
    private let store: HelperStore, keys: any HelperKeyProviding, plan: any HelperPlanProviding,
        http: any HelperHTTPTransport, docs: any HelperHTTPTransport, clock: HelperClock
    private let workers: HelperInferenceWorkers
    private var rows = [String: HelperModel](), pending = [String: HelperModel](), availability = [HelperJSON](),
        featured = [String](), lastRefresh: Int64 = 0
    private var keyEntries = [String: HelperCatalogEntry](), planEntries = [String: HelperCatalogEntry](),
        documentOrder = [String]()
    private var loadedFormatVersion: Int64 = 0
    private var planRows = [HelperPlanModel](), planFor: HelperPlanStatus?, lastPlanRefresh: Int64 = 0,
        planError: HelperError?
    private var pendingBases = [String: HelperModel]()
    private var refreshTask: Task<Void, Error>?
    private var refreshError: HelperError?
    private var staleModels = Set<String>()
    init(
        store: HelperStore, keys: any HelperKeyProviding, http: any HelperHTTPTransport, docs: any HelperHTTPTransport,
        clock: HelperClock = .init(), plan: any HelperPlanProviding = HelperNoPlanProvider(),
        workers: HelperInferenceWorkers = .init()
    ) {
        self.store = store
        self.keys = keys
        self.plan = plan
        self.http = http
        self.docs = docs
        self.clock = clock
        self.workers = workers
    }
    func load() async throws {
        if let cache = try await store.catalog() {
            for value in cache["models"].array ?? [] {
                let model = try value.decoded(HelperModel.self)
                rows[model.id] = model
            }
            for value in cache["pending"].array ?? [] {
                let model = try value.decoded(HelperModel.self)
                pending[model.id] = model
            }
            for value in cache["pendingBases"].array ?? [] {
                let model = try value.decoded(HelperModel.self)
                pendingBases[model.id] = model
            }
            staleModels = Set(cache["staleModels"].array?.compactMap(\.string) ?? [])
            availability = cache["availability"].array ?? []
            featured = cache["featured"].array?.compactMap(\.string) ?? []
            lastRefresh = cache["fetchedAtUtcMs"].uint ?? 0
            lastPlanRefresh = cache["lastPlanRefreshedAtUtcMs"].uint ?? 0
            loadedFormatVersion = cache["formatVersion"].int ?? 0
            documentOrder = cache["documentOrder"].array?.compactMap(\.string) ?? featured
            refreshError = cache["error"].string.flatMap(HelperError.init(rawValue:))
            for value in cache["entries"].array ?? [] {
                let entry = try value.decoded(HelperCatalogEntry.self)
                keyEntries[entry.id] = entry
            }
        } else {
            for value in try HelperJSON.decode(HelperRules.resource("catalog-seed.json"))["models"].array! {
                let model = try value.decoded(HelperModel.self)
                rows[model.id] = model
            }
        }
        if keyEntries.isEmpty { keyEntries = rows.mapValues(HelperCatalogEntry.init) }
    }
    private var listedIDs: Set<String> { Set(availability.compactMap { $0["id"].string }) }
    private func keyListed(_ id: String) -> Bool {
        availability.isEmpty ? rows[id]?.available == true : listedIDs.contains(id)
    }
    private func ordered(_ entries: [String: HelperCatalogEntry]) -> [String] {
        let order = Dictionary(uniqueKeysWithValues: documentOrder.enumerated().map { ($0.element, $0.offset) })
        return entries.keys.sorted { a, b in
            let x = order[entries[a]!.pageID] ?? Int.max
            let y = order[entries[b]!.pageID] ?? Int.max
            if x != y { return x < y }
            if a == entries[a]!.pageID && b != entries[b]!.pageID { return true }
            if b == entries[b]!.pageID && a != entries[a]!.pageID { return false }
            return a < b
        }
    }
    func model(_ id: String) throws -> HelperModel {
        guard let entry = keyEntries[id] else { throw HelperError.modelUnavailable }
        if let reason = entry.reason(for: .apiKey, listed: keyListed(id)) {
            throw reason == .priceUnknown ? HelperError.priceUnknown : .modelUnavailable
        }
        guard let value = rows[id], value.available else { throw HelperError.modelUnavailable }
        return value
    }
    func validateJudge(_ id: String, effort: String?) throws {
        if let plan = planRows.first(where: { $0.id == id }), effort.map(plan.efforts.contains) ?? true { return }
        let key = try model(id)
        if let effort, !key.efforts.contains(effort) { throw HelperError.modelUnavailable }
    }
    func models(for route: HelperBilling) throws -> [HelperJSON] {
        let values: [HelperJSON]
        switch route {
        case .apiKey: values = try ordered(keyEntries).compactMap { id in try? model(id) }.map(HelperJSON.from)
        case .chatgptPlan: values = try planRows.map(HelperJSON.from)
        }
        return values.map { $0.setting("routes", .array([.string(route.rawValue)])).setting("available", .bool(true)) }
    }
    func displayModels(for route: HelperBilling) throws -> [HelperJSON] {
        let entries = route == .apiKey ? keyEntries : planEntries
        let ids = route == .apiKey ? ordered(entries) : planRows.map(\.id)
        return try ids.map { id in
            try entries[id]!.display(
                for: route, listed: route != .apiKey || keyListed(id),
                name: route == .chatgptPlan ? planRows.first { $0.id == id }?.displayName : nil)
        }
    }
    func notOffered(for route: HelperBilling) -> [HelperJSON] {
        let entries = route == .apiKey ? keyEntries : planEntries
        return ordered(entries).compactMap { id in
            let entry = entries[id]!
            guard let reason = entry.reason(for: route, listed: route != .apiKey || keyListed(id)) else { return nil }
            return .object([
                "id": .string(id), "reason": .string(reason.rawValue),
                "unknownLimits": .array(entry.unknownLimits.map(HelperJSON.string)),
            ])
        }
    }
    func planModel(_ id: String) async throws -> HelperPlanModel {
        let status = await plan.status()
        try checkCancellation()
        if status != planFor || clock.utc() - lastPlanRefresh >= 86_400_000 {
            do { try await refresh() } catch {
                try checkCancellation(error)
                if planRows.isEmpty || status != planFor { throw error }
            }
        }
        guard status == planFor, status.state == .signedIn, let model = planRows.first(where: { $0.id == id }) else {
            throw planError ?? HelperError.modelUnavailable
        }
        if let planError {
            switch planError {
            case .offline, .unavailable, .deadline, .serverUnavailable, .rateLimited, .retryLater,
                .providerDataUnreadable, .protocolMismatch, .tooLarge:
                break
            default: throw planError
            }
        }
        return model
    }
    private func cache() throws -> HelperJSON {
        .object([
            "formatVersion": .int(loadedFormatVersion),
            "entries": .array(try ordered(keyEntries).map { try HelperJSON.from(keyEntries[$0]!) }),
            "documentOrder": .array(documentOrder.map(HelperJSON.string)),
            "models": .array(try rows.values.sorted { $0.id < $1.id }.map(HelperJSON.from)),
            "availability": .array(availability), "staleModels": .array(staleModels.sorted().map(HelperJSON.string)),
            "featured": .array(featured.map(HelperJSON.string)),
            "pendingBases": .array(try pendingBases.values.sorted { $0.id < $1.id }.map(HelperJSON.from)),
            "pending": .array(try pending.values.sorted { $0.id < $1.id }.map(HelperJSON.from)),
            "fetchedAtUtcMs": .string(String(lastRefresh)),
            "lastPlanRefreshedAtUtcMs": .string(String(lastPlanRefresh)),
            "error": refreshError.map { .string($0.rawValue) } ?? .null,
        ])
    }
    func state() throws -> HelperJSON {
        let planIDs = Set(planRows.map(\.id))
        let ids = planRows.map(\.id) + ordered(keyEntries).filter { !planIDs.contains($0) }
        let models = try ids.map { id -> HelperJSON in
            let planModel = planRows.first { $0.id == id }
            let key = keyEntries[id]
            var value =
                try key?.display(for: .apiKey, listed: keyListed(id)) ?? planEntries[id]?.display(
                    for: .chatgptPlan, name: planModel?.displayName) ?? .null
            let routes =
                (key?.reason(for: .apiKey, listed: keyListed(id)) == nil && key != nil ? ["apiKey"] : [])
                + (planEntries[id]?.reason(for: .chatgptPlan) == nil && planModel != nil ? ["chatgptPlan"] : [])
            value = value.setting("routes", .array(routes.map(HelperJSON.string))).setting(
                "available", .bool(!routes.isEmpty))
            if let planModel { value = value.setting("displayName", .string(planModel.displayName)) }
            return value
        }
        let metadata = HelperJSON.object([
            "apiKey": .object(keyEntries.mapValues { $0.metadata(for: .apiKey, listed: keyListed($0.id)) }),
            "chatgptPlan": .object(planEntries.mapValues { $0.metadata(for: .chatgptPlan) }),
        ])
        return try cache().setting("models", .array(models)).setting("metadata", metadata)
            .setting(
                "notOffered",
                .object([
                    "apiKey": .array(notOffered(for: .apiKey)), "chatgptPlan": .array(notOffered(for: .chatgptPlan)),
                ])
            )
            .setting("refreshing", .bool(refreshTask != nil)).setting(
                "lastRefreshedAtUtcMs",
                max(lastRefresh, lastPlanRefresh) > 0 ? .string(String(max(lastRefresh, lastPlanRefresh))) : .null
            )
            .setting("planError", planError.map { .string($0.rawValue) } ?? .null)
    }
    func accept(_ id: String) async throws {
        guard let model = pending.removeValue(forKey: id) else { throw HelperError.notFound }
        rows[id] = model
        if keyEntries[id]?.price != nil { keyEntries[id]?.price = model.price }
        pendingBases.removeValue(forKey: id)
        do { try await store.saveCatalog(cache()) } catch {
            try await load()
            throw error
        }
    }
    func refreshAfterKeyChange() async throws {
        _ = await refreshTask?.result
        try await refresh(force: true)
    }
    func refresh(force: Bool = false) async throws {
        try checkCancellation()
        if let refreshTask {
            try await refreshTask.value
            try checkCancellation()
            return
        }
        let work = try workers.register()
        let task = Task {
            defer {
                refreshTask = nil
                work.finish()
            }
            do {
                try await HelperInferenceWorkers.$current.withValue(work) {
                    try await self.refreshIfNeeded(force: force)
                }
            } catch {
                try checkCancellation(error)
                refreshError = (error as? HelperError) ?? .offline
                throw error
            }
        }
        work.attach { task.cancel() }
        refreshTask = task
        try await task.value
        try work.check()
        try checkCancellation()
    }
    private func refreshIfNeeded(force: Bool) async throws {
        try checkCancellation()
        let status = await plan.status()
        let hasKey = await keys.status() == .available
        try checkCancellation()
        if status != planFor {
            planRows = []
            planEntries = [:]
            planError = nil
        }
        let keyDue =
            hasKey && (force || loadedFormatVersion != Self.formatVersion || clock.utc() - lastRefresh >= 86_400_000)
        let planDue =
            status.state == .signedIn && (force || status != planFor || clock.utc() - lastPlanRefresh >= 86_400_000)
        if status.state != .signedIn {
            planRows = []
            planEntries = [:]
            planFor = status
        }
        if !keyDue && !planDue {
            if force && !hasKey && status.state != .signedIn { throw HelperError.noKey }
            return
        }
        try await fetch(status: status, keyDue: keyDue, planDue: planDue)
    }
    private func checkCancellation(_ error: Error? = nil) throws {
        try Task.checkCancellation()
        try HelperInferenceWorkers.current?.check()
        if let error, error is CancellationError || error as? HelperError == .cancelled { throw error }
    }
    private func get(_ url: String, api: Bool = false, planRoute: Bool = false) async throws -> Data {
        var refreshed = false
        while true {
            try checkCancellation()
            let auth =
                planRoute ? try await plan.authorizationHeader() : (api ? try await keys.authorizationHeader() : nil)
            try checkCancellation()
            let response = try await (api || planRoute ? http : docs).open(
                .init(url: URL(string: url)!, method: "GET", authorization: auth))
            HelperInferenceWorkers.current?.attach(response.cancel)
            defer { response.cancel() }
            try checkCancellation()
            var bytes = Data()
            for try await chunk in response.bytes {
                try checkCancellation()
                bytes.append(chunk)
                guard bytes.count <= 4 * 1024 * 1024 else { throw HelperError.tooLarge }
            }
            try checkCancellation()
            response.cancel()
            if response.status == 200 { return bytes }
            if planRoute {
                let body = (try? HelperJSON.decodeProvider(bytes)) ?? .null
                let error = HelperRequestBuilder.planFailure(status: response.status, error: body).0
                if error == .planSignInRequired, !refreshed {
                    refreshed = true
                    if await plan.unauthorized() { continue }
                }
                throw error
            }
            throw HelperError.unavailable
        }
    }
    private func fetch(status: HelperPlanStatus, keyDue: Bool, planDue: Bool) async throws {
        var listed: [HelperJSON]?
        var keyError: HelperError?
        if keyDue {
            do {
                listed = try HelperCatalogParser.list(
                    HelperJSON.decodeProvider(await get("https://api.openai.com/v1/models", api: true)))
            } catch {
                try checkCancellation(error)
                keyError = (error as? HelperError) ?? .offline
            }
        }
        var plans = planRows
        var planMetadata = planEntries
        if planDue {
            do {
                plans = try HelperCatalogParser.planList(
                    HelperJSON.decodeProvider(await get("https://api.openai.com/v1/models", planRoute: true)))
                planMetadata = Dictionary(
                    uniqueKeysWithValues: plans.map {
                        ($0.id, HelperCatalogEntry(id: $0.id, pageID: $0.id, fetchedAtUtcMs: String(clock.utc())))
                    })
                planError = nil
                lastPlanRefresh = clock.utc()
            } catch {
                try checkCancellation(error)
                planError = (error as? HelperError) ?? .offline
                if listed == nil { throw error }
            }
        }
        if listed == nil && !planDue { throw keyError ?? HelperError.noKey }
        var pricing: String?
        if listed != nil {
            do {
                pricing = String(
                    decoding: try await get("https://developers.openai.com/api/docs/pricing.md"), as: UTF8.self)
            } catch {
                try checkCancellation(error)
                keyError = (error as? HelperError) ?? .offline
            }
        }
        let index: String
        let groups: [String]
        do {
            index = String(decoding: try await get("https://developers.openai.com/api/docs/models.md"), as: UTF8.self)
            groups = try HelperCatalogParser.featured(index)
            guard !HelperCatalogParser.pageIDs(index).isEmpty else { throw HelperError.providerDataUnreadable }
        } catch {
            try checkCancellation(error)
            if status == (await plan.status()), planError == nil {
                planRows = plans
                planEntries = planMetadata
                planFor = status
            }
            try checkCancellation()
            refreshError = (error as? HelperError) ?? .offline
            try await store.saveCatalog(cache())
            throw error
        }
        let listedByID = Dictionary(uniqueKeysWithValues: (listed ?? []).map { ($0["id"].string!, $0) })
        let updateKey = listed != nil && pricing != nil
        var updated = rows
        var proposed = pending
        var newEntries = updateKey ? [:] : keyEntries
        var stale = Set<String>()
        if updateKey { for id in updated.keys { updated[id]?.available = false } }
        func preserveLastGood(_ id: String) -> Bool {
            guard updateKey, listedByID[id] != nil, let old = rows[id] else { return false }
            updated[id] = old
            updated[id]?.available = true
            if let entry = keyEntries[id], (try? entry.keyModel(available: true)) != nil {
                newEntries[id] = entry
            } else {
                newEntries[id] = HelperCatalogEntry(old)
            }
            newEntries[id]?.price = old.price
            stale.insert(id)
            return true
        }
        let indexed = HelperCatalogParser.pageIDs(index)
        let pageIDs = groups + indexed.filter { !groups.contains($0) }
        var guide: String?
        var guideFetched = false
        for pageID in pageIDs {
            let known = rows.values.filter {
                ($0.id == pageID || $0.price.source == "https://developers.openai.com/api/docs/models/\(pageID).md")
                    && listedByID[$0.id] != nil
            }.map(\.id)
            do {
                let page = String(
                    decoding: try await get("https://developers.openai.com/api/docs/models/\(pageID).md"), as: UTF8.self
                )
                let documented = HelperCatalogParser.documentedIDs(page)
                let pageCandidates = Set(documented + [pageID])
                let matchingPlans = plans.indices.filter { pageCandidates.contains(plans[$0].id) }
                if HelperCatalogParser.textConversation(page) == false {
                    plans.removeAll { pageCandidates.contains($0.id) }
                    for id in pageCandidates { planMetadata.removeValue(forKey: id) }
                    for id in known { _ = preserveLastGood(id) }
                    continue
                }
                var keyIDs = Set(documented.filter { listedByID[$0] != nil } + known)
                if listedByID[pageID] != nil || groups.contains(pageID) { keyIDs.insert(pageID) }
                keyIDs = Set(keyIDs.filter(HelperCatalogParser.isConversationID))
                if !updateKey { keyIDs = [] }
                if !guideFetched, HelperCatalogParser.textConversation(page) == true,
                    HelperCatalogParser.pageEffortText(page) == nil, (!keyIDs.isEmpty || !matchingPlans.isEmpty)
                {
                    guideFetched = true
                    do {
                        guide = String(
                            decoding: try await get("https://developers.openai.com/api/docs/guides/reasoning.md"),
                            as: UTF8.self)
                    } catch { try checkCancellation(error) }
                }
                for i in matchingPlans {
                    let planModel = plans[i]
                    let entry =
                        (try? HelperCatalogParser.entry(
                            id: planModel.id, pageID: pageID, page: page, pricing: pricing ?? "", guide: guide,
                            now: clock.utc()))
                        ?? HelperCatalogEntry(id: planModel.id, pageID: pageID, fetchedAtUtcMs: String(clock.utc()))
                    planMetadata[planModel.id] = entry
                    plans[i] = entry.planModel(name: planModel.displayName)
                }
                for id in keyIDs {
                    var entry =
                        (try? HelperCatalogParser.entry(
                            id: id, pageID: pageID, page: page, pricing: pricing ?? "", guide: guide, now: clock.utc(),
                            shutdown: listedByID[id]?["shutdown_date"].string))
                        ?? HelperCatalogEntry(
                            id: id, pageID: pageID, fetchedAtUtcMs: String(clock.utc()),
                            shutdownDate: listedByID[id]?["shutdown_date"].string)
                    if let model = try? entry.keyModel(available: listedByID[id] != nil) {
                        if let old = rows[id] {
                            let result = try HelperCatalogParser.merge(old: pendingBases[id] ?? old, new: model)
                            if result.pending {
                                updated[id] = try HelperCatalogParser.merge(old: old, new: model).effective
                                proposed[id] = model
                                if pendingBases[id] == nil { pendingBases[id] = old }
                            } else {
                                updated[id] = model
                                proposed.removeValue(forKey: id)
                                pendingBases.removeValue(forKey: id)
                            }
                        } else {
                            updated[id] = model
                        }
                        entry.price = updated[id]?.price
                    } else if preserveLastGood(id) {
                        continue
                    }
                    newEntries[id] = entry
                }
            } catch {
                try checkCancellation(error)
                var keyIDs = Set(known)
                if listedByID[pageID] != nil || groups.contains(pageID) { keyIDs.insert(pageID) }
                if updateKey {
                    for id in keyIDs where HelperCatalogParser.isConversationID(id) {
                        if preserveLastGood(id) { continue }
                        newEntries[id] = HelperCatalogEntry(
                            id: id, pageID: pageID, fetchedAtUtcMs: String(clock.utc()),
                            shutdownDate: listedByID[id]?["shutdown_date"].string)
                    }
                }
                for model in plans where model.id == pageID || planEntries[model.id]?.pageID == pageID {
                    planMetadata[model.id] = HelperCatalogEntry(
                        id: model.id, pageID: pageID, fetchedAtUtcMs: String(clock.utc()))
                }
            }
        }
        let finalPlanMatches = status == (await plan.status())
        try checkCancellation()
        if finalPlanMatches && planError == nil {
            planRows = plans
            planEntries = planMetadata
            planFor = status
        }
        if updateKey {
            for id in listedByID.keys where newEntries[id] == nil && HelperCatalogParser.isConversationID(id) {
                _ = preserveLastGood(id)
            }
            featured = groups
            documentOrder = pageIDs
            proposed = proposed.filter { newEntries[$0.key] != nil }
            pendingBases = pendingBases.filter { newEntries[$0.key] != nil }
            rows = updated
            keyEntries = newEntries
            pending = proposed
            availability = listed!
            staleModels = stale
            lastRefresh = clock.utc()
            loadedFormatVersion = Self.formatVersion
        }
        refreshError = keyError ?? (stale.isEmpty ? nil : .priceUnknown)
        try await store.saveCatalog(cache())
        if let keyError, planRows.isEmpty { throw keyError }
    }
}
