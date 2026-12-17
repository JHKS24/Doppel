import Foundation

public enum HelperShellMacRefusal {
    public enum Reason: String, Codable, Sendable {
        case privilegeEscalation, secretAccess, clipboardAccess, screenCapture, automation,
            externalLaunch, adbRouteRequired, doppelPreferences, doppelProcess, doppelStorage
    }
    public struct Match: Equatable, Sendable {
        public let reason: Reason
        public let hint: String
    }
    public struct Provider: Sendable, Equatable {
        public var homeDirectory: String
        public var storagePaths: [String]
        public var preferenceDomains: [String]
        public var preferencePlistPaths: [String]
        public var appNames: [String]
        public var processNames: [String]
        public var pids: [Int64]
        public var pgids: [Int64]

        public init(
            homeDirectory: String = "", storagePaths: [String] = [], preferenceDomains: [String] = [],
            preferencePlistPaths: [String] = [], appNames: [String] = [], processNames: [String] = [],
            pids: [Int64] = [], pgids: [Int64] = []
        ) {
            self.homeDirectory = homeDirectory
            self.storagePaths = storagePaths
            self.preferenceDomains = preferenceDomains
            self.preferencePlistPaths = preferencePlistPaths
            self.appNames = appNames
            self.processNames = processNames
            self.pids = pids
            self.pgids = pgids
        }
    }

    public static func check(text: String, policy: HelperJSON, provider: Provider) -> Match? {
        Inspector(policy: policy, provider: provider).check(text)
    }

    private struct Inspector {
        let policy: HelperJSON
        let provider: Provider

        func match(_ key: String) -> Match? {
            let value = policy["hints"][key]
            guard let reason = value["reason"].string.flatMap(Reason.init(rawValue:)),
                let hint = value["hint"].string
            else { return nil }
            return Match(reason: reason, hint: hint)
        }

        func check(_ text: String) -> Match? {
            var lexer = Lexer(text)
            let tokens = lexer.scan()
            var words: [Word] = []
            var nested: [String] = []
            var skipRedirectTarget = false
            func inspect() -> Match? {
                if let result = command(words) { return result }
                for source in nested { if let result = check(source) { return result } }
                return nil
            }
            for token in tokens {
                switch token {
                case .boundary:
                    if let result = inspect() { return result }
                    words.removeAll(keepingCapacity: true)
                    nested.removeAll(keepingCapacity: true)
                    skipRedirectTarget = false
                case .redirect:
                    skipRedirectTarget = true
                case .embedded(let source):
                    nested.append(source)
                case .word(let word):
                    nested.append(contentsOf: word.nested)
                    if skipRedirectTarget { skipRedirectTarget = false } else { words.append(word) }
                }
            }
            if let result = inspect() { return result }
            if policy["paths"].array?.contains(.string("doppelStorage")) == true {
                let normalized = asciiFold(normalizePathText(text, home: provider.homeDirectory))
                if provider.storagePaths.contains(where: { !$0.isEmpty && normalized.contains(asciiFold($0)) }) {
                    return match("doppelStorage")
                }
            }
            return nil
        }

        func command(_ words: [Word], allowsFunctionDefinition: Bool = true) -> Match? {
            var index = 0
            var functionDefinitionPosition = allowsFunctionDefinition
            let prefixes: Set<String> = ["{", "!", "then", "else", "elif", "do", "if", "while", "until", "time"]
            while index < words.count {
                let word = words[index]
                let name = basename(word.value)
                if functionDefinitionPosition && word.plain && word.value == "function" {
                    index += 2
                    continue
                }
                if word.plain && prefixes.contains(word.value) {
                    index += 1
                    if word.value == "time", index < words.count, words[index].value == "-p" { index += 1 }
                    continue
                }
                if word.isAssignment {
                    index += 1
                    continue
                }
                if policy["commands"].array?.contains(.string(name)) == true { return match(name) }
                if name == "env" {
                    guard let arguments = envCommand(words.dropFirst(index + 1)) else { return nil }
                    return command(arguments, allowsFunctionDefinition: false)
                }
                if ["command", "exec", "nohup", "nice", "xargs"].contains(name) {
                    functionDefinitionPosition = false
                    index += 1
                    while index < words.count {
                        let option = words[index].value
                        if option == "--" {
                            index += 1
                            break
                        }
                        if name == "nice", option == "-" {
                            index += 1
                            continue
                        }
                        guard option.hasPrefix("-"), option != "-" else { break }
                        if name == "command", !option.hasPrefix("--"),
                            option.dropFirst().contains(where: { $0 == "v" || $0 == "V" })
                        {
                            return nil
                        }
                        index += optionTakesValue(option, wrapper: name) ? 2 : 1
                    }
                    continue
                }
                let arguments = words.dropFirst(index + 1).map(\.value)
                if ["bash", "sh", "zsh", "dash", "ksh"].contains(name), let source = shellCommand(arguments) {
                    if let result = check(source) { return result }
                }
                if name == "eval" {
                    let arguments = arguments.first == "--" ? Array(arguments.dropFirst()) : arguments
                    if let result = check(arguments.joined(separator: " ")) { return result }
                }
                if name == "defaults", preferenceMutation(arguments) { return match("doppelPreferences") }
                if name == "kill", hasContext(name), targetsPID(arguments) { return match("doppelProcess") }
                if ["killall", "pkill"].contains(name), hasContext(name), targetsName(arguments, command: name) {
                    return match("doppelProcess")
                }
                return nil
            }
            return nil
        }

        func hasContext(_ command: String, operation: String = "signal") -> Bool {
            policy["contextual"].array?.contains(where: {
                $0["command"].string == command && $0["operation"].string == operation
            }) == true
        }

        func preferenceMutation(_ arguments: [String]) -> Bool {
            var index = 0
            while index < arguments.count {
                if arguments[index] == "-currentHost" {
                    index += 1
                } else if arguments[index] == "-host" {
                    index += 2
                } else {
                    break
                }
            }
            guard index < arguments.count, hasContext("defaults", operation: arguments[index]) else { return false }
            index += 1
            guard index < arguments.count else { return false }
            let target = arguments[index]
            if target == "-app" {
                guard index + 1 < arguments.count else { return false }
                let target = appName(arguments[index + 1])
                return !target.isEmpty && provider.appNames.contains { appName($0) == target }
            }
            if provider.preferenceDomains.contains(where: { asciiFold($0) == asciiFold(target) }) { return true }
            let path = plistName(normalizePathText(target, home: provider.homeDirectory))
            return provider.preferencePlistPaths.contains { plistName($0) == path }
        }

        func targetsPID(_ arguments: [String]) -> Bool {
            var index = 0
            var signalSeen = false
            while index < arguments.count {
                let value = arguments[index]
                if value == "--" {
                    index += 1
                    break
                }
                if ["-l", "-L"].contains(value) { return false }
                if ["-s", "-n", "--signal"].contains(value) {
                    index += 2
                    signalSeen = true
                    continue
                }
                if !signalSeen && value.hasPrefix("-") {
                    index += 1
                    signalSeen = true
                    continue
                }
                break
            }
            let identities = Set((provider.pids + provider.pgids).map(\.magnitude))
            return arguments.dropFirst(index).contains { value in
                let digits = value.first == "-" || value.first == "+" ? value.dropFirst() : value[...]
                guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }), let pid = Int64(value) else {
                    return false
                }
                return identities.contains(pid.magnitude)
            }
        }

        func targetsName(_ arguments: [String], command: String) -> Bool {
            let valueOptions: Set<String> =
                command == "pkill" ? ["-F", "-G", "-g", "-P", "-U", "-u", "-t", "-s"] : ["-u", "-t"]
            var index = 0
            var options = true
            while index < arguments.count {
                let value = arguments[index]
                index += 1
                if options && value == "--" {
                    options = false
                    continue
                }
                if options && value.hasPrefix("-") {
                    if valueOptions.contains(value) { index += 1 }
                    continue
                }
                let target = asciiFold(value)
                if !target.isEmpty
                    && provider.processNames.contains(where: {
                        let name = asciiFold($0)
                        return !name.isEmpty && (target.contains(name) || name.contains(target))
                    })
                {
                    return true
                }
            }
            return false
        }
    }

    private static func optionTakesValue(_ option: String, wrapper: String) -> Bool {
        let options: [String: Set<String>] = [
            "env": ["-u", "-C", "-P", "--unset", "--chdir"], "exec": ["-a"],
            "nice": ["-n", "--adjustment"],
            "xargs": [
                "-a", "-d", "-E", "-I", "-J", "-L", "-n", "-P", "-R", "-S", "-s", "--arg-file", "--delimiter", "--eof",
                "--replace", "--max-lines", "--max-args", "--max-procs", "--max-chars",
            ],
        ]
        guard let takingValue = options[wrapper] else { return false }
        if takingValue.contains(option) { return true }
        guard option.hasPrefix("-"), !option.hasPrefix("--") else { return false }
        let letters = Array(option.dropFirst())
        for (index, letter) in letters.enumerated() where takingValue.contains("-" + String(letter)) {
            return index == letters.count - 1
        }
        return false
    }

    private static func envCommand(_ words: ArraySlice<Word>) -> [Word]? {
        var arguments = Array(words)
        var index = 0
        var options = true
        while index < arguments.count {
            let value = arguments[index].value
            if options {
                if value == "--" {
                    options = false
                    index += 1
                    continue
                }
                if value == "-" {
                    index += 1
                    continue
                }
                if value.hasPrefix("-"), value != "-" {
                    if let split = envSplitOption(value) {
                        let source: String
                        let consumed: Int
                        if let attached = split.attached {
                            source = attached
                            consumed = 1
                        } else {
                            guard index + 1 < arguments.count else { return nil }
                            source = arguments[index + 1].value
                            consumed = 2
                        }
                        guard let splitWords = splitEnvString(source) else { return nil }
                        arguments.replaceSubrange(index..<(index + consumed), with: splitWords)
                        continue
                    }
                    index += optionTakesValue(value, wrapper: "env") ? 2 : 1
                    continue
                }
            }
            options = false
            if assignment(value) {
                index += 1
                continue
            }
            break
        }
        return Array(arguments.dropFirst(index))
    }

    private struct EnvSplitOption { let attached: String? }

    private static func envSplitOption(_ option: String) -> EnvSplitOption? {
        if option == "--split-string" { return EnvSplitOption(attached: nil) }
        let longPrefix = "--split-string="
        if option.hasPrefix(longPrefix) { return EnvSplitOption(attached: String(option.dropFirst(longPrefix.count))) }
        guard option.hasPrefix("-"), !option.hasPrefix("--") else { return nil }
        for index in option.dropFirst().indices {
            if option[index] == "S" {
                let suffix = option[option.index(after: index)...]
                return EnvSplitOption(attached: suffix.isEmpty ? nil : String(suffix))
            }
            if ["u", "C", "P"].contains(option[index]) { break }
        }
        return nil
    }

    private static func splitEnvString(_ text: String) -> [Word]? {
        let chars = Array(text.unicodeScalars)
        var words: [Word] = []
        var value = ""
        var index = 0
        var started = false
        var quote: Unicode.Scalar?
        func appendWord() {
            if started { words.append(Word(value: value, plain: false)) }
            value = ""
            started = false
        }
        while index < chars.count {
            let c = chars[index]
            if quote == nil && (c == " " || c == "\t") {
                appendWord()
                index += 1
                continue
            }
            if quote == nil && c == "#" && !started { break }
            if c == "'" || c == "\"" {
                if quote == nil {
                    quote = c
                    started = true
                    index += 1
                    continue
                }
                if quote == c {
                    quote = nil
                    index += 1
                    continue
                }
            }
            if c == "\\" {
                guard index + 1 < chars.count else { return nil }
                let escaped = chars[index + 1]
                if quote == "'", escaped != "'" && escaped != "\\" {
                    value.unicodeScalars.append(c)
                    started = true
                    index += 1
                    continue
                }
                if escaped == "c" {
                    guard quote == nil else { return nil }
                    break
                }
                if escaped == "_" {
                    if quote == nil {
                        appendWord()
                    } else {
                        value += " "
                        started = true
                    }
                } else {
                    let escapes: [Unicode.Scalar: Unicode.Scalar] = [
                        "f": "\u{0C}", "n": "\n", "r": "\r", "t": "\t", "v": "\u{0B}",
                        "#": "#", "$": "$", "\"": "\"", "'": "'", "\\": "\\",
                    ]
                    guard let replacement = escapes[escaped] else { return nil }
                    value.unicodeScalars.append(replacement)
                    started = true
                }
                index += 2
                continue
            }
            value.unicodeScalars.append(c)
            started = true
            index += 1
        }
        guard quote == nil else { return nil }
        appendWord()
        return words
    }

    private static func shellCommand(_ arguments: [String]) -> String? {
        var index = 0
        while index < arguments.count {
            let option = arguments[index]
            if option == "--" || (!option.hasPrefix("-") && !option.hasPrefix("+")) { return nil }
            if option.hasPrefix("-"), !option.hasPrefix("--"), option.dropFirst().contains("c") {
                return index + 1 < arguments.count ? arguments[index + 1] : nil
            }
            index += ["-o", "+o", "-O", "+O", "--rcfile", "--init-file"].contains(option) ? 2 : 1
        }
        return nil
    }

    private static func assignment(_ value: String) -> Bool {
        guard let equals = value.firstIndex(of: "=") else { return false }
        var name = value[..<equals]
        if name.last == "+" { name = name.dropLast() }
        guard let first = name.utf8.first, first == 95 || (65...90).contains(first) || (97...122).contains(first) else {
            return false
        }
        return name.utf8.allSatisfy {
            $0 == 95 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    private static func basename(_ value: String) -> String {
        String(value.split(separator: "/", omittingEmptySubsequences: false).last ?? "")
    }
    private static func appName(_ value: String) -> String {
        let name = asciiFold(basename(value))
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
    private static func plistName(_ value: String) -> String {
        let path = asciiFold(value)
        return path.hasSuffix(".plist") ? String(path.dropLast(6)) : path
    }
    private static func asciiFold(_ value: String) -> String {
        String(
            String.UnicodeScalarView(
                value.unicodeScalars.map { (65...90).contains($0.value) ? Unicode.Scalar($0.value + 32)! : $0 }))
    }

    private static func normalizePathText(_ text: String, home: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = ""
        var index = 0
        var wordStart = true
        var quote: Unicode.Scalar?
        while index < scalars.count {
            let c = scalars[index]
            if c == "'" || c == "\"" {
                if quote == nil {
                    quote = c
                    index += 1
                    continue
                }
                if quote == c {
                    quote = nil
                    index += 1
                    continue
                }
            }
            if c == "\\", quote != "'", index + 1 < scalars.count {
                index += 1
                if scalars[index] != "\n" {
                    result.unicodeScalars.append(scalars[index])
                    wordStart = false
                }
                index += 1
                continue
            }
            if c == "~", wordStart, !home.isEmpty, index + 1 == scalars.count || scalars[index + 1] == "/" {
                result += home
                index += 1
                wordStart = false
                continue
            }
            if c == "$", !home.isEmpty {
                let rest = String(String.UnicodeScalarView(scalars[index...]))
                let length: Int
                if rest.hasPrefix("${HOME}") {
                    length = 7
                } else if rest.hasPrefix("$HOME"), index + 5 == scalars.count || !nameScalar(scalars[index + 5]) {
                    length = 5
                } else {
                    length = 0
                }
                if length > 0 {
                    result += home
                    index += length
                    wordStart = false
                    continue
                }
            }
            result.unicodeScalars.append(c)
            wordStart = quote == nil && [" ", "\t", "\n", "\r", "|", "&", ";", "(", ")", "<", ">"].contains(c)
            index += 1
        }
        return result
    }

    private static func nameScalar(_ c: Unicode.Scalar) -> Bool {
        c == "_" || (48...57).contains(c.value) || (65...90).contains(c.value) || (97...122).contains(c.value)
    }

    private struct Word {
        var value = ""
        var plain = true
        var isAssignment = false
        var nested: [String] = []
    }
    private enum Token {
        case word(Word), boundary, redirect, embedded(String)
    }

    private struct Lexer {
        let chars: [Unicode.Scalar]
        var index = 0
        init(_ text: String) { chars = Array(text.unicodeScalars) }
        func at(_ offset: Int = 0) -> Unicode.Scalar? { index + offset < chars.count ? chars[index + offset] : nil }
        func slice(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(chars[range])) }

        mutating func scan() -> [Token] {
            var result: [Token] = []
            var heredocs: [(delimiter: String, tabs: Bool, expands: Bool)] = []
            var nextHeredoc: Bool?
            while let c = at() {
                if c == " " || c == "\t" {
                    index += 1
                    continue
                }
                if c == "#" {
                    while let c = at(), c != "\n" { index += 1 }
                    continue
                }
                if c == "\n" {
                    result.append(.boundary)
                    index += 1
                    for heredoc in heredocs {
                        let start = index
                        var bodyEnd = index
                        while index < chars.count {
                            let lineStart = index
                            while let c = at(), c != "\n" { index += 1 }
                            let line = slice(lineStart..<index)
                            let comparable = heredoc.tabs ? String(line.drop(while: { $0 == "\t" })) : line
                            if at() == "\n" { index += 1 }
                            if comparable == heredoc.delimiter {
                                bodyEnd = lineStart
                                break
                            }
                            bodyEnd = index
                        }
                        if heredoc.expands {
                            var body = Lexer(slice(start..<bodyEnd))
                            for source in body.heredocSubstitutions() { result.append(.embedded(source)) }
                        }
                    }
                    heredocs.removeAll()
                    continue
                }
                if let redirect = redirection() {
                    result.append(.redirect)
                    if redirect == "<<" || redirect == "<<-" { nextHeredoc = redirect == "<<-" }
                    continue
                }
                if c == "(", at(1) == "(" {
                    let start = index
                    index += 2
                    let source = parenthesized()
                    if at() == ")" { index += 1 }
                    var arithmetic = Lexer(source)
                    result.append(
                        .word(
                            Word(value: slice(start..<index), plain: false, nested: arithmetic.heredocSubstitutions())))
                    continue
                }
                if ["|", "&", ";", "(", ")"].contains(c) {
                    result.append(.boundary)
                    index += 1
                    continue
                }
                let word = readWord()
                result.append(.word(word))
                if let tabs = nextHeredoc {
                    heredocs.append((word.value, tabs, word.plain))
                    nextHeredoc = nil
                }
            }
            return result
        }

        mutating func redirection() -> String? {
            var position = index
            while position < chars.count, (48...57).contains(chars[position].value) { position += 1 }
            if position < chars.count, chars[position] == "&", position + 1 < chars.count, chars[position + 1] == ">" {
                position += 1
            }
            guard position < chars.count, chars[position] == "<" || chars[position] == ">",
                position + 1 == chars.count || chars[position + 1] != "("
            else { return nil }
            let start = position
            let first = chars[position]
            position += 1
            if position < chars.count,
                chars[position] == first || chars[position] == "&" || chars[position] == "|"
                    || (first == "<" && chars[position] == ">")
            {
                position += 1
                if first == "<", chars[position - 1] == "<", position < chars.count,
                    chars[position] == "-" || chars[position] == "<"
                {
                    position += 1
                }
            }
            index = position
            return slice(start..<position)
        }

        mutating func readWord() -> Word {
            let start = index
            var word = Word()
            while let c = at() {
                if [" ", "\t", "\n", "|", "&", ";", "(", ")"].contains(c) { break }
                if (c == "<" || c == ">") && at(1) != "(" { break }
                if c == "$", at(1) == "'" {
                    word.plain = false
                    index += 2
                    word.value += singleQuote(ansi: true)
                    continue
                }
                if c == "'" {
                    word.plain = false
                    index += 1
                    word.value += singleQuote(ansi: false)
                    continue
                }
                if c == "\"" {
                    word.plain = false
                    index += 1
                    doubleQuote(&word)
                    continue
                }
                if c == "\\" {
                    word.plain = false
                    index += 1
                    if let escaped = at() {
                        if escaped != "\n" { word.value.unicodeScalars.append(escaped) }
                        index += 1
                    }
                    continue
                }
                if substitution(&word) { continue }
                word.value.unicodeScalars.append(c)
                index += 1
            }
            word.isAssignment = assignment(slice(start..<index))
            return word
        }

        mutating func doubleQuote(_ word: inout Word) {
            while let c = at() {
                if c == "\"" {
                    index += 1
                    return
                }
                if c == "\\", let escaped = at(1), ["$", "`", "\"", "\\", "\n"].contains(escaped) {
                    if escaped != "\n" { word.value.unicodeScalars.append(escaped) }
                    index += 2
                    continue
                }
                if c == "$" || c == "`", substitution(&word) { continue }
                word.value.unicodeScalars.append(c)
                index += 1
            }
        }

        mutating func substitution(_ word: inout Word) -> Bool {
            guard let c = at() else { return false }
            if c == "$", at(1) == "(", at(2) == "(" {
                let start = index
                index += 3
                let source = parenthesized()
                if at() == ")" { index += 1 }
                var arithmetic = Lexer(source)
                word.value += slice(start..<index)
                word.plain = false
                word.nested += arithmetic.heredocSubstitutions()
                return true
            }
            if ["$", "<", ">"].contains(c), at(1) == "(" {
                let start = index
                index += 2
                let source = parenthesized()
                word.value += slice(start..<index)
                word.plain = false
                word.nested.append(source)
                return true
            }
            if c == "`" {
                let start = index
                index += 1
                let source = backquoted()
                word.value += slice(start..<index)
                word.plain = false
                word.nested.append(source)
                return true
            }
            return false
        }

        mutating func parenthesized() -> String {
            let start = index
            var depth = 1
            while let c = at() {
                if c == "\\" {
                    index += at(1) == nil ? 1 : 2
                    continue
                }
                if c == "$", at(1) == "'" {
                    index += 2
                    _ = singleQuote(ansi: true)
                    continue
                }
                if c == "'" {
                    index += 1
                    _ = singleQuote(ansi: false)
                    continue
                }
                if c == "\"" {
                    index += 1
                    var word = Word()
                    doubleQuote(&word)
                    continue
                }
                if c == "`" {
                    index += 1
                    _ = backquoted()
                    continue
                }
                if c == "(" { depth += 1 }
                if c == ")" {
                    depth -= 1
                    if depth == 0 {
                        let source = slice(start..<index)
                        index += 1
                        return source
                    }
                }
                index += 1
            }
            return slice(start..<index)
        }

        mutating func backquoted() -> String {
            var result = ""
            while let c = at() {
                index += 1
                if c == "`" { break }
                if c == "\\", let next = at(), ["$", "`", "\\", "\n"].contains(next) {
                    if next != "\n" { result.unicodeScalars.append(next) }
                    index += 1
                } else {
                    result.unicodeScalars.append(c)
                }
            }
            return result
        }

        mutating func singleQuote(ansi: Bool) -> String {
            var result = ""
            var nul = false
            while let c = at() {
                index += 1
                if c == "'" { break }
                let value = ansi && c == "\\" ? ansiEscape() : String(c)
                if !nul {
                    if let zero = value.firstIndex(of: "\0") {
                        result += value[..<zero]
                        nul = true
                    } else {
                        result += value
                    }
                }
            }
            return result
        }

        mutating func ansiEscape() -> String {
            guard let c = at() else { return "\\" }
            index += 1
            let escapes: [Unicode.Scalar: String] = [
                "a": "\u{07}", "b": "\u{08}", "e": "\u{1B}", "E": "\u{1B}", "f": "\u{0C}",
                "n": "\n", "r": "\r", "t": "\t", "v": "\u{0B}", "\\": "\\", "'": "'", "\"": "\"", "?": "?", "\n": "",
            ]
            if let value = escapes[c] { return value }
            if c == "c", let next = at() {
                index += 1
                return String(Unicode.Scalar(next.value & 31)!)
            }
            let radix: UInt32
            let maximum: Int
            if c == "x" {
                radix = 16
                maximum = 2
            } else if c == "u" {
                radix = 16
                maximum = 4
            } else if c == "U" {
                radix = 16
                maximum = 8
            } else if (48...55).contains(c.value) {
                radix = 8
                maximum = 3
                index -= 1
            } else {
                return "\\" + String(c)
            }
            var value: UInt32 = 0
            var count = 0
            while count < maximum, let next = at() {
                let digit: UInt32
                if (48...57).contains(next.value) {
                    digit = next.value - 48
                } else if (65...70).contains(next.value) {
                    digit = next.value - 55
                } else if (97...102).contains(next.value) {
                    digit = next.value - 87
                } else {
                    break
                }
                guard digit < radix else { break }
                value = value &* radix &+ digit
                count += 1
                index += 1
            }
            return count > 0 ? String(Unicode.Scalar(value) ?? "\u{FFFD}") : "\\" + String(c)
        }

        mutating func heredocSubstitutions() -> [String] {
            var word = Word()
            while let c = at() {
                if c == "\\" {
                    index += at(1) == nil ? 1 : 2
                    continue
                }
                if c == "$" || c == "`", substitution(&word) { continue }
                index += 1
            }
            return word.nested
        }
    }
}
