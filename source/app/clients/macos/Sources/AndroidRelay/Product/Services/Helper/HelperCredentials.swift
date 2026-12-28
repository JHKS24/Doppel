import AndroidRelayCore
import Foundation

enum HelperRouteModel: Sendable {
    case apiKey(HelperModel), chatgptPlan(HelperPlanModel)
    var billing: HelperBilling {
        switch self {
        case .apiKey: return .apiKey
        case .chatgptPlan: return .chatgptPlan
        }
    }
    var id: String {
        switch self {
        case .apiKey(let m): return m.id
        case .chatgptPlan(let m): return m.id
        }
    }
    var inputLimit: Int64 {
        switch self {
        case .apiKey(let m): return min(HelperLimits.inputTokens, m.maxInput, m.context - 4000)
        case .chatgptPlan(let m):
            return min(
                HelperLimits.inputTokens, m.maxInput ?? HelperLimits.inputTokens,
                m.context.map { $0 - 4000 } ?? HelperLimits.inputTokens)
        }
    }
    var defaultEffort: String? {
        switch self {
        case .apiKey(let m): return m.defaultEffort
        case .chatgptPlan(let m): return m.defaultEffort
        }
    }
    var efforts: [String] {
        switch self {
        case .apiKey(let m): return m.efforts
        case .chatgptPlan(let m): return m.efforts
        }
    }
    func offeredEffort(_ wanted: String) -> String? {
        [wanted, defaultEffort, "medium"].compactMap { $0 }.first(where: efforts.contains) ?? efforts.first
    }
    func effort(_ requested: String?) -> String? {
        guard let requested, !requested.isEmpty else { return nil }
        return offeredEffort(requested)
    }
    func body(
        _ builder: HelperRequestBuilder, effort: String?, history: [HelperJSON], output: Int64 = 12000,
        finalOnly: Bool = false, replay: HelperReplay = .init()
    ) throws -> HelperJSON {
        switch self {
        case .apiKey(let m):
            return builder.build(
                model: m, effort: effort, history: history, output: output, finalOnly: finalOnly, replay: replay)
        case .chatgptPlan(let m):
            return try builder.build(plan: m, effort: effort, history: history, finalOnly: finalOnly, replay: replay)
        }
    }
}

struct HelperRouteFailure: Error, Sendable { let code: HelperError, detail: HelperJSON }

actor HelperCredentials {
    private let keys: any HelperKeyProviding, plan: any HelperPlanProviding, clock: HelperClock
    private var keyState: HelperKeyState = .missing, lastPlan: HelperPlanStatus?
    private var keyDetails = HelperKeyDetails(state: .missing)
    private var rejectedKey: String?, pausedAt: Int64?, notEligible = false
    init(
        keys: any HelperKeyProviding, plan: any HelperPlanProviding = HelperNoPlanProvider(),
        clock: HelperClock = .init()
    ) {
        self.keys = keys
        self.plan = plan
        self.clock = clock
    }
    @discardableResult func refresh(startingQuestion: Bool = false) async -> Bool {
        if let detailed = keys as? any HelperKeyDetailsProviding {
            keyDetails = await detailed.details()
        } else {
            keyDetails = HelperKeyDetails(state: await keys.status())
        }
        keyState = keyDetails.state
        if keyState == .missing { rejectedKey = nil }
        if keyState == .available, rejectedKey != nil {
            do {
                if try HelperRules.digest(.string(await keys.authorizationHeader())) != rejectedKey {
                    rejectedKey = nil
                }
            } catch { keyState = .unreadable }
        }
        let status = await plan.status()
        if status != lastPlan {
            pausedAt = nil
            notEligible = false
            lastPlan = status
        }
        if startingQuestion, let pausedAt, clock.monotonic() - pausedAt >= 3_600_000 {
            self.pausedAt = nil
            return true
        }
        return false
    }
    func retryPlan() { pausedAt = nil }
    func failure(_ route: HelperBilling) -> HelperError? {
        if route == .apiKey {
            if keyState == .missing { return .credentialRequired }
            if keyState == .unreadable { return .keyUnavailable }
            return rejectedKey == nil ? nil : .unauthorized
        }
        switch lastPlan?.state ?? .signedOut {
        case .signedOut, .signInRequired: return .planSignInRequired
        case .scopeMissing: return .planScopeMissing
        case .signedIn: break
        }
        if notEligible { return .planNotEligible }
        return pausedAt == nil ? nil : .planUsageLimit
    }
    func configured(_ route: HelperBilling) -> Bool {
        route == .apiKey ? keyState != .missing : (lastPlan?.state ?? .signedOut) != .signedOut
    }
    func nothingConfigured() -> Bool { keyState == .missing && (lastPlan?.state ?? .signedOut) == .signedOut }
    func authorization(_ route: HelperBilling) async throws -> String {
        if let error = failure(route) { throw error }
        if route == .chatgptPlan { return try await plan.authorizationHeader() }
        do { return try await keys.authorizationHeader() } catch {
            try Task.checkCancellation()
            throw (error as? HelperError) == .noKey ? HelperError.credentialRequired : HelperError.keyUnavailable
        }
    }
    func unauthorizedPlan() async -> Bool { await plan.unauthorized() }
    func failed(_ code: HelperError, route: HelperBilling, authorization: String? = nil) throws {
        if route == .apiKey, code == .unauthorized, let authorization {
            rejectedKey = try HelperRules.digest(.string(authorization))
        }
        if route == .chatgptPlan {
            if code == .planUsageLimit { pausedAt = clock.monotonic() }
            if code == .planNotEligible { notEligible = true }
        }
    }
    static func canFallBack(_ code: HelperError, from route: HelperBilling) -> Bool {
        if route == .chatgptPlan {
            return [.planSignInRequired, .planScopeMissing, .planNotEligible, .planUsageLimit, .modelUnavailable]
                .contains(code)
        }
        return [
            .credentialRequired, .keyUnavailable, .unauthorized, .monthlyLimit, .questionLimit, .creditExhausted,
            .providerLimit, .priceUnknown, .modelUnavailable,
        ].contains(code)
    }
    func accounts() -> [HelperModelAccount] {
        [HelperBilling.chatgptPlan, .apiKey].map { .init(route: $0, reason: failure($0)) }
    }
    func snapshot(order: String) -> HelperJSON {
        let status = lastPlan ?? .init(state: .signedOut)
        return .object([
            "order": .string(order),
            "apiKey": .object([
                "state": .string(keyState == .available && rejectedKey != nil ? "rejected" : keyState.rawValue),
                "suffix": keyDetails.suffix.map(HelperJSON.string) ?? .null,
                "checkedAtUtcMs": keyDetails.checkedAtUtcMs.map(HelperJSON.string) ?? .null,
                "modelCount": keyDetails.modelCount.map { .int(Int64($0)) } ?? .null,
                "validationRejected": .bool(keyDetails.validationRejected),
            ]),
            "plan": .object([
                "state": .string(status.state.rawValue), "email": status.email.map(HelperJSON.string) ?? .null,
                "paused": .bool(pausedAt != nil), "notEligible": .bool(notEligible),
            ]), "peer": .null,
        ])
    }
}

enum HelperHistory {
    static let modelRepairViolations: Set<String> = [
        "invalidFinalJSON", "answerValidation", "extraCalls", "forbiddenCall", "wrongNamespace", "unknownActionID",
    ]
    private static let modelRepairPrefix = "Doppel model repair: "
    static func modelRepairNote(_ violation: String, role: String = "developer") -> HelperJSON? {
        guard modelRepairViolations.contains(violation) else { return nil }
        return .object([
            "role": .string(role),
            "content": .array([
                .object([
                    "type": .string("input_text"), "text": .string(modelRepairPrefix + violation),
                ])
            ]),
        ])
    }
    static func modelRepairViolation(_ item: HelperJSON, role: String) -> String? {
        guard Set(item.object?.keys.map { $0 } ?? []) == Set(["role", "content"]), item["role"].string == role,
            let content = item["content"].array, content.count == 1, let note = content.first,
            Set(note.object?.keys.map { $0 } ?? []) == Set(["type", "text"]), note["type"].string == "input_text",
            let text = note["text"].string, text.hasPrefix(modelRepairPrefix)
        else { return nil }
        let violation = String(text.dropFirst(modelRepairPrefix.count))
        return modelRepairViolations.contains(violation) && text == modelRepairPrefix + violation ? violation : nil
    }
    static func completed(user: HelperJSON, answer: HelperJSON) throws -> [HelperJSON] {
        plain([user]) + [
            .object([
                "role": .string("assistant"),
                "content": .array([
                    .object(["type": .string("output_text"), "text": .string(try answer.text())])
                ]),
            ])
        ]
    }
    static func fitted(_ history: [HelperJSON], fits: ([HelperJSON]) throws -> Bool) throws -> [HelperJSON] {
        var kept = history
        if try fits(kept) { return kept }
        let omitted = HelperJSON.string("{\"omitted\":\"inputLimit\"}")
        let results = kept.indices.filter { kept[$0]["type"].string == "function_call_output" }
        for index in results.dropLast() where kept[index]["output"] != omitted {
            kept[index] = kept[index].setting("output", omitted)
            if try fits(kept) { return kept }
        }
        while let current = kept.lastIndex(where: { $0["role"].string == "user" }), current > 0 {
            let next = kept.indices.first { $0 > 0 && kept[$0]["role"].string == "user" } ?? current
            kept.removeFirst(next)
            if try fits(kept) { return kept }
        }
        while let result = kept.firstIndex(where: { $0["type"].string == "function_call_output" }),
            let current = kept.lastIndex(where: { $0["role"].string == "user" }), result > current,
            result != kept.lastIndex(where: { $0["type"].string == "function_call_output" })
        {
            kept.removeSubrange((current + 1)...result)
            if try fits(kept) { return kept }
        }
        if let result = kept.lastIndex(where: { $0["type"].string == "function_call_output" }),
            kept[result]["output"] != omitted
        {
            kept[result] = kept[result].setting("output", omitted)
            if try fits(kept) { return kept }
        }
        if let currentIndex = kept.lastIndex(where: { $0["role"].string == "user" }) {
            var minimum = [kept[currentIndex]]
            if currentIndex < kept.count - 1, let repair = kept.last,
                modelRepairViolation(repair, role: "developer") != nil
            {
                minimum.append(repair)
            }
            if try fits(minimum) { return minimum }
        }
        throw HelperError.inputLimit
    }
    static func plain(_ items: [HelperJSON]) -> [HelperJSON] {
        let user = items.first { $0["role"].string == "user" }
        let answer = items.last { $0["role"].string == "assistant" }
        var redactor = HelperRedactor()
        let messages: [HelperJSON] = [user, answer].compactMap { item in item }
        return messages.map { item in
            let type = item["role"].string == "user" ? "input_text" : "output_text"
            let content = item["content"].array ?? []
            if type == "input_text" {
                let text = content.filter { $0["type"].string == "input_text" }
                let selected = content.filter { part in
                    ["input_image", "input_file"].contains(part["type"].string ?? "")
                        || part["type"].string == "input_text"
                            && (part["text"].string?.hasPrefix("Doppel attachment: ") == true || part == text.last)
                }
                return HelperAttachmentReference.redactedProviderInput(
                    .object(["role": item["role"], "content": .array(selected)]), redactor: &redactor)
            }
            let selected: [HelperJSON] = content.filter { $0["type"].string == type }.map {
                HelperJSON.object(["type": .string(type), "text": $0["text"]])
            }
            return redactor.redact(.object(["role": item["role"], "content": .array(selected)]))
        }
    }
    static func displayed(_ items: [HelperJSON]) -> [HelperJSON] {
        plain(items.filter { $0["role"].string == "user" }) + items.filter { $0["role"].string == "assistant" }
    }
    static func answers(_ turns: [HelperJSON]) -> [HelperJSON] {
        turns.compactMap { $0["items"].array?.last { $0["role"].string == "assistant" } }
    }
    static func redacted(_ items: [HelperJSON], answers: [HelperJSON], mask: (HelperJSON) -> HelperJSON) -> [HelperJSON]
    {
        var remaining = answers[...]
        return items.map { item in
            if item["role"].string == "assistant", let index = remaining.firstIndex(of: item) {
                remaining = remaining[(index + 1)...]
                return item
            }
            return mask(item)
        }
    }
    static func redactedRequest(_ body: HelperJSON, answers: [HelperJSON], mask: (HelperJSON) -> HelperJSON)
        -> HelperJSON
    {
        let input = redacted(body["input"].array ?? [], answers: answers, mask: mask)
        return mask(body.setting("input", .array([]))).setting("input", .array(input))
    }
    static func replay(
        _ turns: [HelperJSON], route: HelperBilling, payer: String, local: String,
        messages: ([HelperJSON]) -> [HelperJSON] = plain
    ) -> [HelperJSON] {
        turns.flatMap { messages($0["items"].array ?? []) }
    }
}
