import AndroidRelayCore
import Foundation

enum HelperEngineMapping {
    static let defaultModelID = "gpt-6.1-sol"

    static func dollars(_ nano: HelperJSON) -> Decimal {
        if let value = nano.uint { return Decimal(value) / 1_000_000_000 }
        if let value = nano.int { return Decimal(value) / 1_000_000_000 }
        return 0
    }

    static func dollars(_ nano: String) -> Decimal { dollars(.string(nano)) }

    static func nano(_ dollars: Decimal) -> String {
        var scaled = max(0, dollars) * 1_000_000_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .down)
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    static func date(_ ms: HelperJSON) -> Date? {
        guard let value = ms.uint ?? ms.int, value > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(value) / 1000)
    }

    static func day(_ text: String?) -> Date? {
        guard let text else { return nil }
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.date(from: text)
    }

    static func failure(
        _ error: HelperError, settings: HelperSettingsState, retryAt: Date?, spentBefore: Decimal? = nil
    ) -> HelperFailure {
        switch error {
        case .offline: return .offline
        case .unauthorized: return .keyRejected
        case .keyUnavailable: return .keyUnreadable
        case .forbidden: return .forbidden
        case .creditExhausted: return .creditExhausted
        case .providerLimit: return .providerLimit
        case .rateLimited, .retryLater: return .rateLimited(retryAt: retryAt)
        case .serverUnavailable: return .providerError
        case .redirected: return .redirected
        case .requestInvalid: return .requestInvalid
        case .tooLarge, .inputLimit: return .inputTooLarge
        case .responseTooLarge: return .answerTooLarge
        case .priceUnknown: return .priceUnknown
        case .modelUnavailable: return .modelUnavailable
        case .unsupportedEffort: return .unsupportedEffort
        case .deadline: return .deadline
        case .busy: return .busy
        case .storeError, .corruptStore: return .storeProblem
        case .cancelled: return .stopped
        case .questionLimit:
            return spentBefore.map {
                .perQuestionCapReached(settings.perQuestionCap, left: max(0, settings.perQuestionCap - $0))
            } ?? .perQuestionCap(settings.perQuestionCap)
        case .monthlyLimit: return .monthRemaining(settings.monthLeft)
        case .invalid, .protocolMismatch: return .invalidAnswer
        case .providerDataUnreadable: return .replyUnreadable
        case .unexpectedLocalFailure: return .appProblem
        default: return planFailure(error.rawValue) ?? .other(L10n.render("질문을 마치지 못했어요"))
        }
    }

    static func planFailure(_ code: String) -> HelperFailure? {
        switch code {
        case "credentialRequired", "noKey": return .credentialRequired
        case "planUsageLimit": return .planUsageLimit
        case "planNotEligible": return .planNotEligible
        case "planSignInRequired": return .planSignInRequired
        case "planScopeMissing": return .planScopeMissing
        case "planAuthorizationInvalid": return .planAuthorizationInvalid
        default: return nil
        }
    }

    static func route(_ token: String?) -> HelperRoute? {
        switch token {
        case "chatgptPlan", "plan": return .chatgptPlan
        case "apiKey": return .apiKey
        default: return nil
        }
    }

    static func routeToken(_ route: HelperRoute) -> String { route == .chatgptPlan ? "plan" : "apiKey" }

    static func planSign(_ token: String?) -> HelperScreenPlan.Sign {
        switch token {
        case "signedIn": return .signedIn
        case "signInRequired": return .signInRequired
        case "scopeMissing": return .scopeMissing
        default: return .signedOut
        }
    }

    static func applyCredentials(_ credentials: HelperJSON, summary: HelperJSON, to state: inout HelperSettingsState) {
        let count = summary["planQuestionsThisMonth"]
        state.planQuestions = Int(count.int ?? Int64(count.string ?? "") ?? 0)
        guard credentials != .null else {
            state.nextRoute = state.keySaved ? .apiKey : nil
            return
        }
        state.credentialOrder = route(credentials["order"].string) ?? .chatgptPlan
        let plan = credentials["plan"]
        state.plan.sign = planSign(plan["state"].string)
        state.plan.email = plan["email"].string
        state.plan.paused = plan["paused"].bool == true
        state.plan.notEligible = plan["notEligible"].bool == true
        state.nextRoute = route(credentials["next"].string)
    }

    static func isSignInPage(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme == "https" && parts.host == "auth.openai.com" && (parts.port == nil || parts.port == 443)
            && parts.path == "/api/accounts/authorize" && parts.user == nil && parts.password == nil
    }

    static func keyStatus(_ apiKey: HelperJSON, fallback: HelperKeyStatus) -> HelperKeyStatus {
        switch apiKey["state"].string {
        case "available":
            return .saved(suffix: apiKey["suffix"].string ?? "", checkedAt: date(apiKey["checkedAtUtcMs"]))
        case "rejected": return .rejected
        case "unreadable": return .unreadable
        case "missing": return HelperKeyStatus.none
        default: return fallback
        }
    }

    static func signInProblem(_ failure: HelperSignInFailure) -> HelperSignInProblem {
        switch failure {
        case .cancelled: return .cancelled
        case .denied: return .denied
        case .timedOut: return .timedOut
        case .offline: return .offline
        case .stateMismatch, .invalidGrant, .invalidClient, .idTokenInvalid, .serverUnavailable, .storeError:
            return .failed
        }
    }

    static func applySignIn(
        _ phase: HelperSignInPhase, startProblem: HelperSignInProblem?, cancelledHere: Bool,
        signOutUnconfirmed: Bool, to plan: inout HelperScreenPlan
    ) {
        switch phase {
        case .waiting, .finishing:
            plan.sign = .signingIn
            plan.problem = nil
        case .failed(let failure):
            if let startProblem {
                plan.problem = startProblem
            } else {
                let problem = signInProblem(failure)
                plan.problem = problem == .cancelled && cancelledHere ? nil : problem
            }
        case .idle:
            plan.problem = startProblem
        }
        plan.signOutUnconfirmed = signOutUnconfirmed
    }

    static func keySave(_ result: HelperController.KeySaveResult) -> (HelperKeySave, HelperKeyNote?) {
        switch result {
        case .savedChecked, .savedUnchecked: return (.saved, nil)
        case .offered: return (.saved, .offerAsked)
        case .offerFailed: return (.saved, .offerNotSent)
        case .rejected: return (.rejected, nil)
        case .storeError: return (.failed, nil)
        }
    }

    static func block(_ code: String?, settings: HelperSettingsState) -> HelperBlock? {
        switch code {
        case "credentialRequired", "noKey": return .credentialRequired
        case "keyUnavailable": return .keyUnreadable
        case "monthlyLimit":
            return .monthlyLimit(limit: settings.monthlyLimit, reopensAt: settings.monthResetsAt ?? Date())
        case "planUsageLimit": return .planUsageLimit
        case "planSignInRequired", "planAuthorizationInvalid": return .planSignInRequired
        case "planScopeMissing": return .planScopeMissing
        case "planNotEligible": return .planNotEligible
        default: return nil
        }
    }

    static func interruption(_ error: HelperError, detail: HelperJSON?) -> HelperInterruption? {
        switch error {
        case .incomplete: .cutOff
        case .refused: detail?["reason"].string == HelperHostedWebSearch.rejectionReason ? .webSearchRejected : .refused
        default: nil
        }
    }

    static func answerEffort(_ meta: HelperJSON?, chosen: HelperEffort, catalog: HelperJSON) -> (
        sent: HelperEffort?, fallback: HelperEffortFallback?
    ) {
        guard let meta else { return (chosen, nil) }
        let sent = HelperEffort(rawValue: meta["sentEffort"].string ?? "")
        let rejected =
            meta["effortRejected"].bool
            ?? !efforts(of: catalog["models"].array?.first { $0["id"].string == meta["model"].string } ?? .null).isEmpty
        guard sent != chosen, sent != nil || rejected else { return (sent, nil) }
        return (sent, HelperEffortFallback(asked: chosen, sent: sent))
    }

    static func answerRoute(_ meta: HelperJSON?) -> (route: HelperRoute, fallback: HelperFallback?) {
        let used = route(meta?["route"].string) ?? .apiKey
        guard let from = route(meta?["fellBackFrom"].string), from != used else { return (used, nil) }
        return (used, HelperFallback(from: from, to: used, reason: meta?["fellBackReason"].string ?? ""))
    }

    static func askedBy(_ event: HelperJSON) -> String? { event["askedBy"].string ?? event["issuer"].string }

    static func applyProblem(_ error: HelperError) -> HelperApplyProblem {
        switch error {
        case .conflict: return .conflict
        case .unavailable, .offline: return .unavailable
        case .wrongPeer: return .wrongPeer
        case .unsupported, .protocolMismatch: return .unsupported
        case .cooldown: return .cooldown
        case .userUndone: return .userUndone
        case .autoSlotsExhausted: return .autoSlotsExhausted
        case .notFound: return .notFound
        case .pendingExternal: return .unknown
        default: return .failed
        }
    }

    static func canRetry(_ problem: HelperApplyProblem) -> Bool {
        switch problem {
        case .conflict, .unavailable, .notNow, .failed, .unknown, .autoSlotsExhausted: return true
        case .wrongPeer, .unsupported, .cooldown, .userUndone, .notFound: return false
        }
    }

    struct SentContext {
        var context: HelperJSON = .null
        var question = ""
        var events: [String: HelperJSON] = [:]

        init(request: HelperJSON, readResults: [HelperJSON] = []) {
            let user = request["input"].array?.last { $0["role"].string == "user" }
            let parts = user?["content"].array ?? []
            if let text = parts.first?["text"].string, let value = try? HelperJSON.decode(Data(text.utf8)) {
                context = value
            }
            if parts.count > 1 { question = parts.last?["text"].string ?? "" }
            for event in (context["events"].array ?? []) + (context["peer"]["events"].array ?? []) {
                if let id = event["id"].string { events[id] = event }
            }
            for result in readResults { Self.collectEvents(result["result"], into: &events) }
        }

        var peerAvailable: Bool { context["peer"]["available"].bool == true }

        var logsSent: Bool { ["events", "aggregate", "coverage"].contains { context[$0] != .null } }

        var peerUnreachable: Bool { context["peer"].object != nil && context["peer"]["available"].bool != true }

        private static func collectEvents(_ value: HelperJSON, into events: inout [String: HelperJSON]) {
            if let array = value.array {
                for item in array {
                    if let id = item["id"].string, item["code"] != .null {
                        events[id] = item
                    } else {
                        collectEvents(item, into: &events)
                    }
                }
            } else if let object = value.object {
                for item in object.values { collectEvents(item, into: &events) }
            }
        }
    }

    static func evidenceLine(_ event: HelperJSON, id: String) -> HelperEvidenceLine {
        let time =
            date(event["firstUtcMs"]).map {
                $0.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(L10n.language.locale))
            } ?? L10n.render("시각 모름")
        var text = event["meaning"].string ?? L10n.render("코드 \(event["code"].int.map(String.init) ?? "")")
        if let count = event["count"].int, count > 1 { text += " " + L10n.render("(\(count)번)") }
        return HelperEvidenceLine(id: id, time: time, text: .parse(text))
    }

    struct SentAttachment: Equatable {
        let kind: HelperAttachmentItem.Kind
        let name: String?
    }

    static let textAttachmentPrefix = "Doppel attachment: "

    static func sentAttachments(_ message: HelperJSON, names: HelperJSON = .null) -> [SentAttachment] {
        let parts = message["content"].array ?? []
        return parts.enumerated().compactMap { index, part in
            switch part["type"].string {
            case "input_image": return SentAttachment(kind: .image, name: part["filename"].string)
            case "input_file": return SentAttachment(kind: .file, name: part["filename"].string)
            case "input_text" where index < parts.count - 1:
                if let id = part[HelperAttachmentReference.idKey].string, let name = names[id].string {
                    return SentAttachment(kind: .text, name: name)
                }
                guard let text = part["text"].string, text.hasPrefix(textAttachmentPrefix) else { return nil }
                return SentAttachment(
                    kind: .text, name: String(text.dropFirst(textAttachmentPrefix.count).prefix { $0 != "\n" }))
            default: return nil
            }
        }
    }

    static let imageTokens = 3_000
    static func fileTokens(_ bytes: Int) -> Int { min(bytes / 4, 131_072) }

    static func preview(_ value: HelperJSON, sent: Bool, attachments: [HelperAttachmentItem] = []) -> HelperPreview? {
        let request = value["request"]
        guard request != .null else { return nil }
        let frozen = SentContext(request: request)
        let users = (request["input"].array ?? []).filter { $0["role"].string == "user" }
        let current = users.last.map { sentAttachments($0, names: value["textFilenames"]) } ?? []
        let earlier = users.dropLast().flatMap { sentAttachments($0, names: value["textFilenames"]) }
        var sections: [HelperPreviewSection] = []
        let order = [
            "invocation", "header", "state", "settings", "recentActions", "recentChanges", "events", "aggregate",
            "coverage", "guard", "peer",
        ]
        let keys =
            order.filter { frozen.context[$0] != .null }
            + (frozen.context.object?.keys.sorted().filter { !order.contains($0) } ?? [])
        for key in keys {
            let part = frozen.context[key]
            let title = HelperWords.previewSection(key)
            if key == "events" {
                let lines = (part.array ?? []).enumerated().map { evidenceLine($1, id: $1["id"].string ?? "e\($0)") }
                sections.append(HelperPreviewSection(id: key, title: title, body: .lines(lines)))
            } else if key == "peer" {
                var rest = part
                if case .object(var object) = part {
                    object.removeValue(forKey: "events")
                    rest = .object(object)
                }
                sections.append(HelperPreviewSection(id: key, title: title, body: .values(values(rest, path: ""))))
                let lines = (part["events"].array ?? []).enumerated().map {
                    evidenceLine($1, id: $1["id"].string ?? "p\($0)")
                }
                if !lines.isEmpty {
                    sections.append(
                        HelperPreviewSection(
                            id: "peerEvents", title: HelperWords.previewSection("peerEvents"), body: .lines(lines)))
                }
            } else {
                sections.append(HelperPreviewSection(id: key, title: title, body: .values(values(part, path: ""))))
            }
        }
        if !attachments.isEmpty {
            sections.append(
                HelperPreviewSection(
                    id: "attachments", title: HelperWords.previewSection("attachments"),
                    body: .attachments(attachments)))
        } else if !current.isEmpty {
            sections.append(
                HelperPreviewSection(
                    id: "attachments", title: HelperWords.previewSection("attachments"),
                    body: .text(
                        HelperMaskedText(plain: current.map(HelperWords.sentAttachmentName).joined(separator: ", ")))))
        }
        if !frozen.question.isEmpty {
            sections.append(
                HelperPreviewSection(
                    id: "question", title: HelperWords.previewSection("question"),
                    body: .text(.parse(frozen.question))))
        }
        let turns = value["retainedTurns"].int ?? Int64(max(0, users.count - 1))
        if turns > 0 {
            var text = L10n.render("앞선 대화 \(turns)개를 함께 보내요")
            if let again = HelperWords.earlierAttachments(
                photos: earlier.filter { $0.kind == .image }.count,
                files: earlier.filter { $0.kind != .image }.count)
            {
                text += "\n" + again
            }
            sections.append(
                HelperPreviewSection(
                    id: "turns", title: HelperWords.previewSection("turns"),
                    body: .text(HelperMaskedText(plain: text))))
        }
        let masked = (value["maskedCounts"].object ?? [:]).sorted { $0.key < $1.key }.compactMap {
            key, count -> HelperMaskedCount? in
            guard let count = count.int, count > 0 else { return nil }
            return HelperMaskedCount(kind: HelperWords.maskKind(key), count: Int(count))
        }
        let bytes = (try? request.data().count) ?? 0
        let images = (current + earlier).filter { $0.kind == .image }.count * imageTokens
        let files = attachments.filter { $0.kind == .file }.reduce(0) { $0 + fileTokens($1.preparedBytes) }
        return HelperPreview(
            estimatedTokens: (bytes + 1) / 2 + images + files, maxCost: dollars(value["maximumNanoUSD"]),
            masked: masked, sections: sections, sent: sent)
    }

    static func attachment(_ value: HelperAttachmentDescriptor) -> HelperAttachmentItem {
        let kind: HelperAttachmentItem.Kind
        switch value.kind {
        case .image: kind = .image
        case .text: kind = .text
        case .file: kind = .file
        }
        let masking: HelperAttachmentItem.Masking
        switch value.redaction {
        case .appliedToText: masking = .masked
        case .unavailableForImage: masking = .imageAsIs
        case .unavailableForBinaryFile: masking = .fileAsIs
        }
        var blocked: HelperAttachmentItem.Blocked?
        if case .unavailable(let code, let reason) = value.availability {
            blocked = HelperAttachmentItem.Blocked(
                code: code, reason: L10n.render(LocalizedContent(stringLiteral: reason)))
        }
        return HelperAttachmentItem(
            id: value.id, name: value.name, kind: kind, sourceBytes: value.sourceBytes,
            preparedBytes: value.preparedBytes, pixelWidth: value.pixelWidth, pixelHeight: value.pixelHeight,
            thumbnail: value.preview.imageData, excerpt: value.preview.text, masking: masking, blocked: blocked)
    }

    static func attachmentProblem(_ error: Error, name: String?) -> HelperAttachmentProblem {
        if let failure = error as? HelperAttachmentFailure {
            return HelperAttachmentProblem(
                name: name, code: failure.code, reason: L10n.render(LocalizedContent(stringLiteral: failure.reason)))
        }
        if let error = error as? HelperError, error == .unavailable {
            return HelperAttachmentProblem(
                name: name, code: error.rawValue, reason: L10n.render("지금은 사진이나 파일을 넣을 수 없어요"))
        }
        let store = HelperAttachmentFailure.store
        return HelperAttachmentProblem(
            name: name, code: store.code, reason: L10n.render(LocalizedContent(stringLiteral: store.reason)))
    }

    static func values(_ value: HelperJSON, path: String) -> [HelperPreviewValue] {
        switch value {
        case .object(let object):
            return object.keys.sorted().flatMap { key in
                values(object[key]!, path: path.isEmpty ? key : path + "." + key)
            }
        case .array(let items) where items.allSatisfy({ $0.object == nil && $0.array == nil }):
            return [HelperPreviewValue(id: path, name: path, value: .parse(items.map(scalar).joined(separator: ", ")))]
        case .array(let items):
            return items.enumerated().flatMap { index, item in values(item, path: path + "[\(index + 1)]") }
        default:
            return [
                HelperPreviewValue(id: path, name: path.isEmpty ? L10n.render("값") : path, value: .parse(scalar(value)))
            ]
        }
    }

    static func scalar(_ value: HelperJSON) -> String {
        switch value {
        case .null: return L10n.render("없음")
        case .bool(let flag): return flag ? "true" : "false"
        case .int(let number): return String(number)
        case .string(let text): return text
        default: return (try? value.text()) ?? ""
        }
    }

    static func verdict(_ token: String?) -> HelperVerdict {
        switch token {
        case "found": return .found
        case "likely": return .likely
        case "not_a_problem": return .notAProblem
        default: return .unclear
        }
    }

    static func likelihood(_ token: String?) -> HelperLikelihood {
        switch token {
        case "high": return .high
        case "low": return .low
        default: return .medium
        }
    }

    static func systemPage(_ token: String?) -> HelperSystemPage? {
        switch token {
        case "battery": return .battery
        case "appPermissions": return .appPermissions
        case "appSettings": return .appSettings
        default: return nil
        }
    }

    static func answerSummary(_ answer: HelperJSON) -> String? {
        let run = answer["run_summary"]
        func count(_ bucket: String) -> Int { run[bucket].array?.count ?? 0 }
        let left = count("failed") + count("notVerified") + count("notDone")
        guard let reason = run["endReason"].string, reason != "completed" || left > 0 else {
            return answer["summary"].string
        }
        let counts = L10n.render(
            "실행을 마쳤어요. 완료 \(count("done")), 실패 \(count("failed")), 확인 못 함 \(count("notVerified")), 실행하지 않음 \(count("notDone"))"
        )
        guard reason == "completed", let summary = answer["summary"].string, !summary.isEmpty else { return counts }
        return counts + "\n\n" + summary
    }

    static func partialSummary(_ text: String) -> String {
        if text == HelperHostedWebSearch.rejectionMessage { return L10n.text(text) }
        if let whole = try? HelperJSON.decode(Data(text.utf8)), let summary = whole["summary"].string { return summary }
        guard text.drop(while: \.isWhitespace).first == "{" else { return text }
        guard let start = text.range(of: #""summary"\s*:\s*""#, options: .regularExpression) else { return "" }
        let raw = text[start.upperBound...].prefixMatch(of: /(?:[^"\\]|\\u[0-9a-fA-F]{4}|\\[^u])*/)?.output ?? ""
        func decoded(_ value: Substring) -> String? {
            try? HelperJSON.decode(Data(#"{"summary":"\#(value)"}"#.utf8))["summary"].string
        }
        return decoded(raw) ?? decoded(raw.dropLast(6)) ?? ""
    }

    static let webSearchSetting = "webSearchEnabled"

    static func similarCases(_ ids: [String]) -> [HelperSimilarCase] {
        var seen = Set<String>()
        return ids.filter { HelperCaseWords.title($0) != nil && seen.insert($0).inserted }.map(HelperSimilarCase.init)
    }

    static func webSources(_ sources: [HelperWebSource]) -> [HelperWebSourceItem] {
        var seen = Set<String>()
        return sources.compactMap { source in
            guard let url = webURL(source.url), seen.insert(url.absoluteString).inserted else { return nil }
            let host = siteName(url)
            let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return HelperWebSourceItem(url: url, title: title.isEmpty ? host : title, host: host)
        }
    }

    static func webURL(_ text: String) -> URL? {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil
        else { return nil }
        return parts.url
    }

    static func siteName(_ url: URL) -> String {
        let host = (url.host(percentEncoded: false) ?? "").lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func modelName(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.first?.lowercased() == "gpt", parts.count >= 2 else { return id }
        let rest = parts.dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return (["GPT-" + parts[1]] + rest).joined(separator: " ")
    }

    static func shortModelName(_ id: String) -> String {
        let name = modelName(id)
        return name.hasPrefix("GPT-") ? String(name.dropFirst(4)) : name
    }

    static func estimateOutput(_ effort: HelperEffort) -> Int64 {
        switch effort {
        case .low: return 3_500
        case .medium: return 7_000
        case .high: return 14_000
        case .xhigh: return 21_000
        case .max: return 28_000
        }
    }

    static func models(_ catalog: HelperJSON, costs: [String: Decimal]) -> [HelperModelOption] {
        let featured = Set(catalog["featured"].array?.compactMap(\.string) ?? [])
        let rows = (catalog["models"].array ?? []).enumerated().compactMap {
            index, model -> (Int, HelperModelOption)? in
            guard let id = model["id"].string, model["available"].bool == true else { return nil }
            let routes = Set(model["routes"].array?.compactMap(\.string) ?? ["apiKey"])
            let onPlan = routes.contains("chatgptPlan")
            let onKey = routes.contains("apiKey")
            let price = model["price"]
            let previous = !onPlan && !featured.isEmpty && !featured.contains(id)
            return (
                index,
                HelperModelOption(
                    id: id, name: model["displayName"].string ?? modelName(id),
                    shortName: shortModelName(id), costPerQuestion: onKey ? costs[id] : nil,
                    isPrevious: previous,
                    inputPerMillion: price["input"].string.flatMap { Decimal(string: $0) },
                    outputPerMillion: price["output"].string.flatMap { Decimal(string: $0) },
                    badge: id == defaultModelID && !previous ? .recommended : nil,
                    shutdownAt: day(model["shutdownDate"].string), successorName: nil, planOnly: onPlan && !onKey,
                    onPlan: onPlan)
            )
        }
        return rows.sorted { left, right in
            let (lhs, rhs) = (left.1, right.1)
            if lhs.isPrevious != rhs.isPrevious { return !lhs.isPrevious }
            if (lhs.id == defaultModelID) != (rhs.id == defaultModelID) { return lhs.id == defaultModelID }
            if lhs.onPlan != rhs.onPlan { return lhs.onPlan }
            return left.0 < right.0
        }.map(\.1)
    }

    static func purpose(_ purpose: HelperPurpose, answered: Bool) -> String {
        switch purpose {
        case .whyNot: return "diagnosis"
        case .tidyLogs: return "digest"
        case .checkSettings: return "settings"
        case .free: return answered ? "followup" : "diagnosis"
        }
    }

    static func efforts(of model: HelperJSON) -> [HelperEffort] {
        let listed = Set(model["efforts"].array?.compactMap(\.string) ?? [])
        return HelperEffort.allCases.filter { listed.contains($0.rawValue) }
    }

    static func unoffered(_ catalog: HelperJSON) -> [HelperRoute: [HelperUnofferedModel]] {
        Dictionary(
            uniqueKeysWithValues: HelperRoute.allCases.map { route in
                (
                    route,
                    (catalog["notOffered"][route.rawValue].array ?? []).compactMap { row -> HelperUnofferedModel? in
                        guard let id = row["id"].string else { return nil }
                        let reason: HelperUnofferedModel.Reason
                        switch row["reason"].string {
                        case "notOpenForKey": reason = .notOpenForKey
                        case "priceUnknown": reason = .priceUnknown
                        case "docsUnreadable": reason = .docsUnreadable
                        default: return nil
                        }
                        let limits = (row["unknownLimits"].array ?? []).compactMap {
                            value -> HelperUnofferedModel.Limit? in
                            switch value.string {
                            case "context": return .context
                            case "maxInput": return .maxInput
                            case "maxOutput": return .maxOutput
                            default: return nil
                            }
                        }
                        return HelperUnofferedModel(id: id, name: modelName(id), reason: reason, unknownLimits: limits)
                    }
                )
            })
    }

    static func effortSource(_ catalog: HelperJSON, account: HelperRoute?, model id: String?) -> HelperEffortSource {
        guard let account, let id else { return .page }
        switch catalog["metadata"][account.rawValue][id]["effortSource"].string {
        case "guide": return .guide
        case "none": return .none
        default: return .page
        }
    }

    static func priceChanges(_ catalog: HelperJSON) -> [HelperPriceChange] {
        let bases = Dictionary(
            (catalog["pendingBases"].array ?? []).compactMap { row in row["id"].string.map { ($0, row) } },
            uniquingKeysWith: { first, _ in first })
        return (catalog["pending"].array ?? []).compactMap { new -> HelperPriceChange? in
            guard let id = new["id"].string, let old = bases[id] else { return nil }
            var lines: [HelperPriceChange.Line] = []
            for (kind, key) in [(HelperPriceChange.Kind.input, "input"), (.cachedInput, "cached"), (.output, "output")]
            {
                guard let before = old["price"][key].string.flatMap({ Decimal(string: $0) }),
                    let after = new["price"][key].string.flatMap({ Decimal(string: $0) }), before != after
                else { continue }
                lines.append(.init(kind: kind, old: before, new: after))
            }
            return HelperPriceChange(id: id, modelName: modelName(id), lines: lines)
        }
    }

    static func logRange(_ token: String?) -> HelperLogRange {
        switch token {
        case "2h": return .twoHours
        case "today": return .today
        default: return .thirtyMinutes
        }
    }

    static func logToken(_ range: HelperLogRange) -> String {
        switch range {
        case .thirtyMinutes: return "30m"
        case .twoHours: return "2h"
        case .today: return "today"
        }
    }

    static func budgetMode(_ token: String?) -> HelperBudgetMode? {
        switch token {
        case "shared": return .shared
        case "offline": return .offline
        case "peerOutdated": return .peerOutdated
        default: return nil
        }
    }

    static func questionCounts(_ entries: [HelperJSON], month: String?, localInstallation: String) -> (
        total: Int, here: Int
    ) {
        var asked = Set<String>()
        var askedHere = Set<String>()
        for row in entries {
            let event = row["event"]
            guard event["reservedNanoUSD"] != .null, event["month"].string == month,
                let question = event["questionID"].string
            else { continue }
            asked.insert(question)
            if askedBy(event) == localInstallation { askedHere.insert(question) }
        }
        return (asked.count, askedHere.count)
    }

    static func settings(
        shared: HelperJSON, summary: HelperJSON, counts: (total: Int, here: Int), reopensAtUtcMs: String?,
        catalog: HelperJSON, key: HelperKeyStatus, refreshing: Bool, budgetMode: HelperBudgetMode
    ) -> HelperSettingsState {
        var state = HelperSettingsState()
        state.key = key
        state.applyMode = shared["applyMode"]["value"].string == "auto" ? .autoApply : .proposeOnly
        state.logRange = logRange(shared["logWindow"]["value"].string)
        state.monthlyLimit = dollars(shared["monthlyLimit"]["value"])
        state.perQuestionCap = dollars(shared["perQuestionCap"]["value"])
        state.monthSpent = dollars(summary["chargedNanoUSD"])
        state.monthPending = dollars(summary["reservedNanoUSD"])
        if summary["budgetRemainingNanoUSD"] != .null {
            state.monthRemaining = dollars(summary["budgetRemainingNanoUSD"])
        }
        state.monthQuestions = counts.total
        state.monthQuestionsOnMac = counts.here
        state.monthResetsAt = reopensAtUtcMs.flatMap { date(.string($0)) }
        state.budgetMode = self.budgetMode(summary["budgetMode"].string) ?? budgetMode
        state.appTotalSpent = dollars(summary["appChargedNanoUSD"])
        let stale = Set(catalog["staleModels"].array?.compactMap(\.string) ?? [])
        state.catalogFetchedAt =
            catalog["entries"].array?.filter { stale.contains($0["id"].string ?? "") }.compactMap {
                date($0["fetchedAtUtcMs"])
            }.min()
            ?? date(catalog["fetchedAtUtcMs"])
        state.catalogFailed = catalog["error"] != .null
        state.catalogRefreshing = refreshing
        return state
    }

    static func usageRows(
        _ questions: [HelperJSON], entries: [HelperJSON], localInstallation: String,
        localDevice: HelperDevice, texts: [String: String]
    ) -> [HelperUsageRow] {
        var billings: [String: HelperRoute] = [:]
        for row in entries {
            let event = row["event"]
            guard event["reservedNanoUSD"] != .null, let question = event["questionID"].string else { continue }
            if let billing = route(event["billing"].string) { billings[question] = billing }
        }
        let other: HelperDevice = localDevice == .mac ? .phone : .mac
        return questions.compactMap { row in
            guard let id = row["questionID"].string, let at = date(row["admittedAtUtcMs"]) else { return nil }
            let usage = row["usage"]
            let charged = dollars(row["chargedNanoUSD"])
            let held = dollars(row["reservedNanoUSD"])
            let local = row["askedBy"].string == localInstallation
            let title = local ? texts[id] : nil
            return HelperUsageRow(
                id: id, at: at, question: title ?? HelperWords.usagePurpose(row["purpose"].string),
                device: local ? localDevice : other,
                modelName: modelName(row["model"].string ?? ""),
                effort: HelperEffort(rawValue: row["effort"].string ?? ""),
                cost: charged + held, settled: row["usageKnown"].bool == true, billing: billings[id] ?? .apiKey,
                inputTokens: Int(usage["input"].int ?? 0), cachedTokens: Int(usage["cached"].int ?? 0),
                outputTokens: Int(usage["output"].int ?? 0), parts: usageParts(row))
        }
    }

    static func journalRows(
        _ rows: [HelperJSON], localInstallation: String, localDevice: HelperDevice,
        undos: [String: HelperOperationUndo] = [:]
    ) -> [HelperJournalRow] {
        let other: HelperDevice = localDevice == .mac ? .phone : .mac
        return rows.compactMap { row in
            guard let id = row["operationID"].string, let action = row["actionID"].string,
                let at = date(row["acceptedAtUtcMs"])
            else { return nil }
            let mode = row["mode"].string ?? "manual"
            let after = row["observedAfter"] != .null ? row["observedAfter"]["values"] : row["intendedAfter"]["values"]
            return HelperJournalRow(
                id: id, at: at, title: HelperActionWords.title(action),
                change: HelperActionWords.change(action, before: row["before"]["values"], after: after),
                device: row["targetInstallationID"].string == localInstallation ? localDevice : other,
                origin: mode == "auto" || mode == "autoUndo" ? .automatic : .asked,
                canUndo: undoAvailable(row), note: HelperWords.journalNote(row),
                undo: row["undoneBy"] == .null ? undos[id] : nil)
        }
    }

    static func undoAvailable(_ row: HelperJSON) -> Bool {
        row["undoneBy"] == .null && row["before"] != .null
            && (row["observedAfter"] != .null || row["receipt"]["undoAvailable"].bool == true)
            && ["applied", "unknown"].contains(row["state"].string ?? "")
            && !["undo", "autoUndo"].contains(row["mode"].string ?? "")
    }

    static func askBack(_ answer: HelperJSON) -> String {
        let question = answer["ask_back"].string.flatMap { $0 == answer["summary"].string ? nil : $0 }
        return ([question] + (answer["ask_user"]["choices"].array ?? []).map(\.string)).compactMap { $0 }.joined(
            separator: "\n")
    }

    static func verification(_ token: String?) -> HelperVerification? {
        switch token {
        case "pending": return .checking
        case "passed": return .resolved
        case "timedOut": return .notYet
        default: return nil
        }
    }

    static func proposalState(
        row: HelperJSON?, applying: Bool, problem: HelperApplyProblem?, action: String,
        value: HelperJSON, undo: HelperOperationUndo? = nil
    ) -> HelperProposalItem.State {
        var priorFailure: HelperApplyProblem?
        if let row {
            let automatic = ["auto", "autoUndo"].contains(row["mode"].string ?? "")
            switch row["state"].string ?? "" {
            case "accepted", "prepared", "applying":
                return .applying
            case "applied", "noOp":
                let at =
                    date(row["appliedAtUtcMs"]) ?? date(row["resultAtUtcMs"]) ?? date(row["acceptedAtUtcMs"]) ?? Date()
                let outcome = HelperActionWords.outcome(action, value: value, row: row, automatic: automatic)
                guard let outcome else { return .failed(row["state"].string == "noOp" ? .notNow : .failed) }
                let result = HelperAppliedResult(
                    operationID: row["operationID"].string ?? "",
                    title: outcome.title, at: at, detail: outcome.detail, canUndo: undoAvailable(row),
                    verification: verification(row["verification"].string), undo: undo)
                if row["undoneBy"] != .null { return .undone(at: date(row["resultAtUtcMs"]) ?? at) }
                return automatic ? .autoApplied(result) : .applied(result)
            case "reverted":
                return .undone(at: date(row["resultAtUtcMs"]) ?? Date())
            case "conflict": priorFailure = .conflict
            case "unknown": priorFailure = .unknown
            case "failed":
                let code = row["errorCode"].string.flatMap(HelperError.init(rawValue:))
                priorFailure = code == .unavailable ? .notNow : code.map(applyProblem) ?? .failed
            default:
                break
            }
        }
        if applying { return .applying }
        if let problem = problem ?? priorFailure { return canRetry(problem) ? .failed(problem) : .notAllowed(problem) }
        return .ready
    }
}
