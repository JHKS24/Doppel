import Foundation

public enum HelperShellReason: String, Codable, Sendable, CaseIterable {
    case nul, tooLong, syntax, notListed, omitted, bindingUnavailable, mutationRemote
    case privilegeEscalation, secretAccess, clipboardAccess, screenCapture, automation,
        externalLaunch, adbRouteRequired, doppelPreferences, doppelProcess, doppelStorage
}

public struct HelperShellRejection: Error, Equatable, Sendable {
    public let reason: HelperShellReason
    public let hint: String
    public let acceptedForms: [[String]]
    public let bindingKind: String?

    init(_ reason: HelperShellReason, hint: String, acceptedForms: [[String]] = [], bindingKind: String? = nil) {
        self.reason = reason
        self.hint = hint
        self.acceptedForms = acceptedForms
        self.bindingKind = bindingKind
    }
}

public struct HelperShell: Sendable {
    private let policy: HelperJSON
    private let hiddenRanges: [ClosedRange<UInt32>]
    private let reservedWords: Set<String>
    private let maxCommandBytes: Int
    private let maxPipelineCommands: Int
    private let mask: HelperShellMask

    public init(policy: HelperJSON, known: [HelperShellKnownLiteral] = []) throws {
        try HelperAuthority.validateShellTable(policy)
        self.policy = policy
        let grammar = policy["grammar"]
        hiddenRanges = grammar["hiddenCodePointRanges"].array!.map { pair in
            UInt32(pair.array![0].int!)...UInt32(pair.array![1].int!)
        }
        reservedWords = Set(grammar["reservedWords"].array!.compactMap(\.string))
        maxCommandBytes = Int(grammar["maxCommandBytes"].int!)
        maxPipelineCommands = Int(grammar["maxPipelineCommands"].int!)
        mask = HelperShellMask(hiddenRanges: hiddenRanges, known: known)
    }

    public func result(stdout: Data, stderr: Data, metadata: HelperShellResultMetadata) throws -> HelperShellResult {
        let filtered = HelperShellContentPolicy.filter(stdout: stdout, stderr: stderr)
        var facts = metadata.facts
        if filtered.protectedContentWithheld { facts.append(.protectedContentWithheld) }
        if filtered.bulkDataWithheld { facts.append(.bulkDataWithheld) }
        let safe = HelperShellResultMetadata(
            state: metadata.state, exitCode: metadata.exitCode, observedSignal: metadata.observedSignal,
            timedOut: metadata.timedOut, truncated: metadata.truncated, elapsedMs: metadata.elapsedMs,
            stageExitCodes: metadata.stageExitCodes, facts: HelperShellResultFact.allCases.filter { facts.contains($0) }
        )
        return try HelperShellResult.make(stdout: filtered.stdout, stderr: filtered.stderr, metadata: safe, mask: mask)
    }

    public func scan(_ text: String) throws -> [[String]] {
        if text.utf8.contains(0) { throw nul() }
        enum Quote { case none, single, double }
        var quote = Quote.none
        var started = false
        var word = ""
        var command: [String] = []
        var commands: [[String]] = []

        func finishWord() throws {
            guard started else { return }
            guard !word.isEmpty else { throw syntax() }
            command.append(word)
            word = ""
            started = false
        }
        func finishCommand() throws {
            try finishWord()
            guard let first = command.first, !first.unicodeScalars.contains(where: { $0.value == 61 }),
                !reservedWords.contains(first),
                commands.count < maxPipelineCommands
            else { throw syntax() }
            commands.append(command)
            command.removeAll(keepingCapacity: true)
        }

        for scalar in text.unicodeScalars {
            let value = scalar.value
            guard value != 10, value != 13, !hiddenRanges.contains(where: { $0.contains(value) }) else {
                throw syntax()
            }
            switch quote {
            case .single:
                if value == 39 { quote = .none } else { word.unicodeScalars.append(scalar) }
            case .double:
                switch value {
                case 34: quote = .none
                case 92, 36, 96: throw syntax()
                default: word.unicodeScalars.append(scalar)
                }
            case .none:
                switch value {
                case 9, 32: try finishWord()
                case 39:
                    started = true
                    quote = .single
                case 34:
                    started = true
                    quote = .double
                case 124: try finishCommand()
                case 92, 36, 96, 59, 38, 60, 62, 40, 41, 123, 125, 91, 93, 42, 63, 126, 35, 33:
                    throw syntax()
                default:
                    started = true
                    word.unicodeScalars.append(scalar)
                }
            }
        }
        guard case .none = quote else { throw syntax() }
        try finishCommand()
        return commands
    }

    public func rewrite(_ stages: [HelperShellStage]) throws -> String {
        let commands = stages.map { [$0.path] + $0.words }
        let text = commands.map { $0.map(quoteWord).joined(separator: " ") }.joined(separator: " | ")
        let reparsed = try scan(text)
        guard reparsed.count == commands.count,
            zip(reparsed, commands).allSatisfy({ pair in
                pair.0.count == pair.1.count && zip(pair.0, pair.1).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
            })
        else { throw syntax() }
        return text
    }

    public func phone(_ text: String, bindings: HelperShellBindings = .init()) throws -> HelperShellPlan {
        try checkEntry(text)
        guard !text.isEmpty else { throw syntax() }
        if let commands = try? scan(text),
            case .success(let match) = HelperShellForms(policy: policy).match(
                commands, platform: "phone", bindings: bindings)
        {
            return try fixedPlan(original: text, route: .phoneFixed, match: match)
        }
        return .make(
            original: text, route: .phoneFixed, classification: .unverified,
            profileID: "phone.unverified", filterIDs: [], stages: [], canonicalText: text,
            bindingUses: [], mask: mask)
    }

    public func mac(
        _ text: String, bindings: HelperShellBindings = .init(),
        adbBindings: HelperShellBindings = .init(), adbPath: String? = nil,
        refusalProvider: HelperShellMacRefusal.Provider = .init(),
        immediateRefusal: Bool = true
    ) throws -> HelperShellPlan {
        try checkEntry(text)
        let commands = try? scan(text)
        if let commands, let head = commands.first, head.first == "adb", head.count > 1,
            head[1] == "logcat" || (head[1] == "shell" && head.count > 2)
        {
            return try adb(original: text, commands: commands, bindings: adbBindings, path: adbPath)
        }
        var ownerRequired = false
        if immediateRefusal,
            let refusal = HelperShellMacRefusal.check(
                text: text, policy: policy["macImmediateRefusal"], provider: refusalProvider
            )
        {
            switch refusal.reason {
            case .secretAccess, .doppelPreferences, .doppelStorage:
                throw HelperShellRejection(HelperShellReason(rawValue: refusal.reason.rawValue)!, hint: refusal.hint)
            case .doppelProcess, .adbRouteRequired: ownerRequired = true
            default: break
            }
        }
        if let commands,
            case .success(let match) = HelperShellForms(policy: policy).match(
                commands, platform: "mac", bindings: bindings
            )
        {
            return try fixedPlan(original: text, route: .macSandbox, match: match)
        }
        return .make(
            original: text, route: .macSandbox, classification: .unverified,
            profileID: nil, filterIDs: [], stages: [], canonicalText: nil, bindingUses: [], mask: mask,
            ownerRequired: ownerRequired)
    }

    private func adb(
        original: String, commands: [[String]], bindings: HelperShellBindings,
        path: String?
    ) throws -> HelperShellPlan {
        let words = commands[0]
        guard let path, !path.isEmpty else {
            throw HelperShellRejection(
                .bindingUnavailable,
                hint: "The app's bundled adb path is unavailable. " + adbHint, bindingKind: "adbPath")
        }
        let head = Array(words.dropFirst(words[1] == "shell" ? 2 : 1))
        let remote = head.count == 1 ? try scan(head[0]) : [head]
        let stages = remote + commands.dropFirst()
        let result = HelperShellForms(policy: policy).match(stages, platform: "phone", bindings: bindings, remote: true)
        let ownerRequired: Bool
        switch result {
        case .success(let match):
            return try fixedPlan(original: original, route: .macADB, match: match, adbPath: path)
        case .failure(let error):
            switch error.failure {
            case .bindingUnavailable, .mutationRemote: ownerRequired = true
            case .omitted, .notListed:
                let command = remote[0]
                ownerRequired =
                    !["dumpsys", "am", "echo", "printf", "grep"].contains(command[0])
                    && !command.starts(with: ["settings", "get"])
            }
        }
        let literal = stages.map { HelperShellStage(path: $0[0], words: Array($0.dropFirst())) }
        return .make(
            original: original, route: .macADB, classification: .unverified,
            profileID: nil, filterIDs: [], stages: literal, canonicalText: try rewrite(literal),
            bindingUses: [], adbPath: path, mask: mask, ownerRequired: ownerRequired)
    }

    private func fixedPlan(
        original: String, route: HelperShellRoute, match: HelperShellFormMatch,
        adbPath: String? = nil
    ) throws -> HelperShellPlan {
        let canonical: String?
        if route == .macSandbox { canonical = nil } else { canonical = try rewrite(match.stages) }
        return .make(
            original: original, route: route,
            classification: HelperShellClass(rawValue: match.profile["classification"].string!)!,
            profileID: match.profile["id"].string, filterIDs: match.filterIDs,
            stages: match.stages, canonicalText: canonical, bindingUses: match.bindingUses,
            adbPath: adbPath, mask: mask)
    }

    private func checkEntry(_ text: String) throws {
        if text.utf8.contains(0) { throw nul() }
        guard text.utf8.count <= maxCommandBytes else {
            throw HelperShellRejection(.tooLong, hint: "Keep the command within \(maxCommandBytes) UTF-8 bytes.")
        }
    }
    private func quoteWord(_ word: String) -> String {
        var result = "'"
        for scalar in word.unicodeScalars {
            if scalar.value == 39 { result += "'\"'\"'" } else { result.unicodeScalars.append(scalar) }
        }
        return result + "'"
    }
    private func nul() -> HelperShellRejection {
        HelperShellRejection(.nul, hint: "NUL is not allowed in shell commands.")
    }
    private func syntax() -> HelperShellRejection {
        HelperShellRejection(
            .syntax,
            hint:
                "Use non-empty literal words separated by spaces or tabs, with at most \(maxPipelineCommands) pipeline stages."
        )
    }
    private var adbHint: String { policy["macImmediateRefusal"]["hints"]["adb"]["hint"].string! }
}
