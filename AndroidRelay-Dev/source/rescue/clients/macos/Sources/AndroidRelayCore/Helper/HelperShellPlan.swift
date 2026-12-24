import CryptoKit
import Foundation

public enum HelperShellRoute: String, Codable, Equatable, Sendable {
    case phoneFixed = "phone.fixed", macADB = "mac.adb", macSandbox = "mac.sandbox"
}
public enum HelperShellClass: String, Codable, Equatable, Sendable { case read, connectivity, mutation, unverified }
public struct HelperShellBindingUse: Equatable, Sendable {
    public let kind: String, value: String
}
public struct HelperShellStage: Equatable, Sendable {
    public let path: String
    public let words: [String]
}
public struct HelperShellPlan: Equatable, Sendable {
    public let route: HelperShellRoute, classification: HelperShellClass
    public let grantEligible: Bool
    public let ownerRequired: Bool
    public let profileID: String?, filterIDs: [String], stages: [HelperShellStage]
    public let canonicalText: String?
    public let bindingUses: [HelperShellBindingUse]
    public let shellPath: String, executablePaths: [String]
    public let originalCommandDigest: String, executionPlanDigest: String, redactedCommandLabel: String

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func make(
        original: String, route: HelperShellRoute, classification: HelperShellClass,
        profileID: String?, filterIDs: [String], stages: [HelperShellStage], canonicalText: String?,
        bindingUses: [HelperShellBindingUse], adbPath: String? = nil, mask: HelperShellMask, ownerRequired: Bool = false
    ) -> Self {
        let sandbox = route == .macSandbox
        let paths =
            sandbox
            ? ["/usr/bin/sandbox-exec", "/bin/bash"] + stages.map(\.path)
            : (route == .phoneFixed && stages.isEmpty
                ? ["/system/bin/sh"] : (adbPath.map { [$0] } ?? []) + stages.map(\.path))
        let executed = sandbox ? original : canonicalText!
        return Self(
            route: route, classification: classification,
            grantEligible: classification == .read || classification == .connectivity, ownerRequired: ownerRequired,
            profileID: profileID, filterIDs: filterIDs, stages: stages, canonicalText: canonicalText,
            bindingUses: bindingUses, shellPath: sandbox ? "/bin/bash" : "/system/bin/sh",
            executablePaths: paths, originalCommandDigest: digest(original),
            executionPlanDigest: digest("doppel-shell-plan-v1\n" + route.rawValue + "\n" + executed),
            redactedCommandLabel: mask.label(original))
    }
}

public struct HelperShellBindings: Sendable {
    public let values: [String: [String]]
    public init(_ values: [String: [String]] = [:]) { self.values = values }
    func accepts(kind: String, value: String) -> Bool {
        guard values[kind]?.contains(where: { $0.utf8.elementsEqual(value.utf8) }) == true else { return false }
        if ["P", "port", "userId"].contains(kind) {
            return !value.isEmpty && (value == "0" || value.first != "0")
                && value.utf8.allSatisfy { (48...57).contains($0) }
        }
        if kind == "E" { return HelperShellAddress.isCanonicalNumericAddress(value) }
        return true
    }
}

struct HelperShellFormMatch {
    let profile: HelperJSON
    let stages: [HelperShellStage], filterIDs: [String], bindingUses: [HelperShellBindingUse]
}
enum HelperShellFormFailure {
    case notListed(forms: [[String]])
    case omitted(String)
    case bindingUnavailable(String)
    case mutationRemote
}
struct HelperShellForms {
    let policy: HelperJSON
    func match(_ commands: [[String]], platform: String, bindings: HelperShellBindings, remote: Bool = false)
        -> Result<HelperShellFormMatch, HelperShellFormError>
    {
        guard let first = commands.first, let name = first.first else { return .failure(.init(.notListed(forms: []))) }
        let profiles = policy[platform + "Profiles"].array ?? []
        let candidates = profiles.filter { $0["command"].string?.utf8.elementsEqual(name.utf8) == true }
        if candidates.isEmpty {
            if platform == "phone",
                let omitted = (policy["phoneOmissions"].array ?? []).first(where: {
                    let words = ($0["command"].string ?? "").split(separator: " ").map(String.init)
                    return Array(first.prefix(words.count)) == words
                })
            {
                return .failure(.init(.omitted(omitted["reason"].string!)))
            }
            return .failure(.init(.notListed(forms: [])))
        }
        let headArguments = Array(first.dropFirst())
        lazy var tail: (stages: [HelperShellStage], ids: [String])? = {
            guard commands.count > 1 else { return ([], []) }
            var lookup: [String: HelperJSON] = [:]
            for filter in policy["stdinFilters"].array ?? [] {
                if let name = filter["command"].string, lookup[name] == nil { lookup[name] = filter }
            }
            var stages: [HelperShellStage] = []
            var ids: [String] = []
            for words in commands.dropFirst() {
                let args = Array(words.dropFirst())
                guard let name = words.first, let filter = lookup[name], filterMatches(args, filter: filter) else {
                    return nil
                }
                stages.append(HelperShellStage(path: filter["paths"][platform].string!, words: args))
                ids.append(filter["id"].string!)
            }
            return (stages, ids)
        }()
        var unavailable: String?
        for profile in candidates {
            for form in profile["forms"].array ?? [] {
                switch arguments(headArguments, form: form, bindings: bindings) {
                case .failure(let kind): if unavailable == nil { unavailable = kind }
                case .success(let matched):
                    let mutation = profile["classification"].string == "mutation"
                    if mutation && remote { return .failure(.init(.mutationRemote)) }
                    if mutation && commands.count > 1 { continue }
                    guard let tail else { continue }
                    let head = HelperShellStage(path: profile["path"].string!, words: matched.words)
                    return .success(
                        .init(
                            profile: profile, stages: [head] + tail.stages, filterIDs: tail.ids,
                            bindingUses: matched.uses))
                }
            }
        }
        if let unavailable { return .failure(.init(.bindingUnavailable(unavailable))) }
        let forms = candidates.flatMap { profile in
            (profile["forms"].array ?? []).map { form in
                [name]
                    + (form.array ?? []).compactMap { token in
                        if token["insert"] != .null { return nil }
                        return token.string ?? token["binding"].string.map { "<" + $0 + ">" }
                            ?? token["oneOf"].array?.compactMap(\.string).joined(separator: "|")
                    }
            }
        }
        return .failure(.init(.notListed(forms: forms)))
    }
    private struct Arguments { let words: [String], uses: [HelperShellBindingUse] }
    private enum ArgumentMatch { case success(Arguments), failure(String?) }
    private func arguments(_ args: [String], form: HelperJSON, bindings: HelperShellBindings) -> ArgumentMatch {
        let supplied = (form.array ?? []).filter { $0["insert"] == .null }
        guard args.count == supplied.count else { return .failure(nil) }
        for (token, value) in zip(supplied, args) {
            if let literal = token.string, !value.utf8.elementsEqual(literal.utf8) { return .failure(nil) }
            if let options = token["oneOf"].array,
                !options.contains(where: { $0.string?.utf8.elementsEqual(value.utf8) == true })
            {
                return .failure(nil)
            }
        }
        var index = 0
        var words: [String] = []
        var uses: [HelperShellBindingUse] = []
        for token in form.array ?? [] {
            if let inserted = token["insert"].object {
                if let literal = inserted["literal"]?.string {
                    words.append(literal)
                } else if let kind = inserted["binding"]?.string {
                    guard let values = bindings.values[kind], values.count == 1, let value = values.first,
                        bindings.accepts(kind: kind, value: value)
                    else { return .failure(kind) }
                    words.append(value)
                    uses.append(.init(kind: kind, value: value))
                }
                continue
            }
            guard index < args.count else { return .failure(nil) }
            let value = args[index]
            index += 1
            if let kind = token["binding"].string {
                guard bindings.accepts(kind: kind, value: value) else { return .failure(kind) }
                uses.append(.init(kind: kind, value: value))
            }
            words.append(value)
        }
        return index == args.count ? .success(.init(words: words, uses: uses)) : .failure(nil)
    }
    private func filterMatches(_ args: [String], filter: HelperJSON) -> Bool {
        (filter["forms"].array ?? []).contains { form in
            var index = 0
            for token in form.array ?? [] {
                guard let option = token.string, index < args.count, args[index] == option else { return false }
                index += 1
                let definition = filter["valueOptions"][option]
                if definition != .null {
                    guard index < args.count else { return false }
                    let value = args[index]
                    index += 1
                    if definition["type"].string == "text" {
                        guard !value.isEmpty else { return false }
                    } else {
                        guard !value.isEmpty, value.first != "0", value.utf8.allSatisfy({ (48...57).contains($0) }),
                            let number = Int64(value), number >= definition["minimum"].int!,
                            number <= definition["maximum"].int!
                        else { return false }
                    }
                }
            }
            return index == args.count
        }
    }
}
struct HelperShellFormError: Error {
    let failure: HelperShellFormFailure
    init(_ failure: HelperShellFormFailure) { self.failure = failure }
}
