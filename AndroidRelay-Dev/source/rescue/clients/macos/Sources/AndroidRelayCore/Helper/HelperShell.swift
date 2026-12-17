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
        if let commands, commands.first?.first == "adb" {
            return try adb(original: text, commands: commands, bindings: adbBindings, path: adbPath)
        }
        if immediateRefusal,
            let refusal = HelperShellMacRefusal.check(
                text: text, policy: policy["macImmediateRefusal"], provider: refusalProvider
            )
        {
            throw HelperShellRejection(HelperShellReason(rawValue: refusal.reason.rawValue)!, hint: refusal.hint)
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
            profileID: nil, filterIDs: [], stages: [], canonicalText: nil, bindingUses: [], mask: mask)
    }

    private func adb(
        original: String, commands: [[String]], bindings: HelperShellBindings,
        path: String?
    ) throws -> HelperShellPlan {
        guard commands.count == 1 else {
            throw adbStructure("Pipelines around adb are not allowed.")
        }
        let words = commands[0]
        if words.count > 1, words[1].hasPrefix("-") {
            throw adbStructure("Device and server options are selected by the app.")
        }
        guard words.count > 1, words[1] == "shell" else {
            throw adbStructure("Only the shell verb is allowed.")
        }
        guard words.count > 2 else { throw adbStructure("A phone command is required after shell.") }
        let phoneCommands: [[String]]
        do { phoneCommands = try scan(words.dropFirst(2).joined(separator: " ")) } catch {
            throw adbStructure("The phone command must use the literal command grammar.")
        }
        guard phoneCommands.count == 1 else { throw adbStructure("Phone pipelines are not allowed through adb.") }
        let match: HelperShellFormMatch
        do { match = try matched(phoneCommands, platform: "phone", bindings: bindings, remote: true) } catch let error
            as HelperShellRejection
        {
            throw HelperShellRejection(
                error.reason, hint: error.hint + " " + adbHint,
                acceptedForms: error.acceptedForms, bindingKind: error.bindingKind)
        }
        guard let path, !path.isEmpty else {
            throw HelperShellRejection(
                .bindingUnavailable,
                hint: "The app's bundled adb path is unavailable. " + adbHint, bindingKind: "adbPath")
        }
        return try fixedPlan(original: original, route: .macADB, match: match, adbPath: path)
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

    private func matched(
        _ commands: [[String]], platform: String, bindings: HelperShellBindings,
        remote: Bool = false
    ) throws -> HelperShellFormMatch {
        switch HelperShellForms(policy: policy).match(commands, platform: platform, bindings: bindings, remote: remote)
        {
        case .success(let match): return match
        case .failure(let error):
            switch error.failure {
            case .notListed(let forms):
                throw HelperShellRejection(
                    .notListed, hint: "Use one of the listed fixed command forms.", acceptedForms: forms)
            case .omitted(let reason):
                throw HelperShellRejection(.omitted, hint: reason)
            case .bindingUnavailable(let kind):
                throw HelperShellRejection(
                    .bindingUnavailable,
                    hint: "The required app-provided binding is unavailable.", bindingKind: kind)
            case .mutationRemote:
                throw HelperShellRejection(.mutationRemote, hint: "Mutations are available only on the local phone.")
            }
        }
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
    private func adbStructure(_ detail: String) -> HelperShellRejection {
        HelperShellRejection(.adbRouteRequired, hint: detail + " " + adbHint)
    }
}
