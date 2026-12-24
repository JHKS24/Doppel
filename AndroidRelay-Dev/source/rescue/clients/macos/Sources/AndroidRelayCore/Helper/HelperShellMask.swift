import Foundation

public enum HelperShellKnownKind: String, Sendable, CaseIterable {
    case device, account, user, deviceID
    var label: String {
        switch self {
        case .device: return "[기기 이름]"
        case .account: return "[계정]"
        case .user: return "[사용자 이름]"
        case .deviceID: return "[기기 ID]"
        }
    }
}
public struct HelperShellKnownLiteral: Sendable {
    public let kind: HelperShellKnownKind
    public let value: String
    public init(kind: HelperShellKnownKind, value: String) {
        self.kind = kind
        self.value = value
    }
}

struct HelperShellMaskToken: Sendable {
    let text: String
    let atomic: Bool
    init(_ text: String, atomic: Bool = false) {
        self.text = text
        self.atomic = atomic
    }
}

public struct HelperShellMask: Sendable {
    private let hiddenRanges: [ClosedRange<UInt32>]
    private let known: [HelperShellKnownLiteral]
    static let labels = [
        "[비밀값 지움]", "[기기 이름]", "[계정]", "[사용자 이름]", "[기기 ID]", "[MAC]", "[전화]", "[이메일]", "[공인IP]", "[IPv6 링크]",
        "[IPv6 사설]", "[앱]",
    ]

    public init(hiddenRanges: [ClosedRange<UInt32>], known: [HelperShellKnownLiteral] = []) {
        self.hiddenRanges = hiddenRanges
        self.known = known.filter { $0.value.unicodeScalars.count >= 3 }.sorted {
            let a = $0.value.unicodeScalars.map(\.value)
            let b = $1.value.unicodeScalars.map(\.value)
            if a.count != b.count { return a.count > b.count }
            if a != b { return a.lexicographicallyPrecedes(b) }
            return HelperShellKnownKind.allCases.firstIndex(of: $0.kind)! < HelperShellKnownKind.allCases.firstIndex(
                of: $1.kind)!
        }
    }

    public func mask(_ text: String) -> String { tokens(text).map(\.text).joined() }
    public func mask(_ bytes: Data) -> String { mask(Self.decodeUTF8(bytes)) }

    public func label(_ command: String) -> String {
        let tokens = tokens(command).map { token in
            token.text == "\t"
                ? HelperShellMaskToken("\\t", atomic: true)
                : token.text == "\n" ? HelperShellMaskToken("\\n", atomic: true) : token
        }
        let text = tokens.map(\.text).joined()
        guard text.utf8.count > 256 else { return text }
        let suffix = " [줄임]"
        let budget = 256 - suffix.utf8.count
        var result = ""
        var used = 0
        for token in tokens {
            let size = token.text.utf8.count
            if used + size > budget { break }
            result += token.text
            used += size
        }
        return result + suffix
    }

    public static func decodeUTF8(_ data: Data) -> String {
        let bytes = Array(data)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < bytes.count {
            let first = Int(bytes[index])
            index += 1
            if first < 0x80 {
                output.append(UnicodeScalar(first)!)
                continue
            }
            let count: Int
            let initial: Int
            switch first {
            case 0xc2...0xdf:
                count = 1
                initial = first & 0x1f
            case 0xe0...0xef:
                count = 2
                initial = first & 0x0f
            case 0xf0...0xf4:
                count = 3
                initial = first & 7
            default:
                output.append("\u{fffd}")
                continue
            }
            var value = initial
            var consumed = 0
            for part in 0..<count {
                guard index < bytes.count else { break }
                let next = Int(bytes[index])
                let lower = part == 0 && first == 0xe0 ? 0xa0 : part == 0 && first == 0xf0 ? 0x90 : 0x80
                let upper = part == 0 && first == 0xed ? 0x9f : part == 0 && first == 0xf4 ? 0x8f : 0xbf
                guard (lower...upper).contains(next) else { break }
                value = value << 6 | next & 0x3f
                index += 1
                consumed += 1
            }
            output.append(consumed == count ? UnicodeScalar(value)! : "\u{fffd}")
        }
        return String(output)
    }

    static func asciiFold(_ text: String) -> String {
        String(
            String.UnicodeScalarView(
                text.unicodeScalars.map { scalar in
                    UnicodeScalar((65...90).contains(scalar.value) ? scalar.value + 32 : scalar.value)!
                }))
    }

    private func replace(
        _ tokens: [HelperShellMaskToken], pattern: String, fold: Bool = false,
        with transform: (String, NSRange) -> [HelperShellMaskToken]?
    ) -> [HelperShellMaskToken] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return Self.coalesce(
            tokens.flatMap { token -> [HelperShellMaskToken] in
                if token.atomic { return [token] }
                let text = token.text as NSString
                let searched = fold ? Self.asciiFold(token.text) : token.text
                var result = [HelperShellMaskToken]()
                var position = 0
                for match in regex.matches(in: searched, range: NSRange(location: 0, length: text.length)) {
                    let range = match.range
                    if range.location > position {
                        result.append(
                            .init(text.substring(with: NSRange(location: position, length: range.location - position))))
                    }
                    result += transform(text.substring(with: range), range) ?? [.init(text.substring(with: range))]
                    position = range.location + range.length
                }
                if position < text.length { result.append(.init(text.substring(from: position))) }
                return result
            })
    }

    private static func coalesce(_ tokens: [HelperShellMaskToken]) -> [HelperShellMaskToken] {
        var result = [HelperShellMaskToken]()
        var pending = ""
        for token in tokens where !token.text.isEmpty {
            if token.atomic {
                if !pending.isEmpty {
                    result.append(.init(pending))
                    pending = ""
                }
                result.append(token)
            } else {
                pending += token.text
            }
        }
        if !pending.isEmpty { result.append(.init(pending)) }
        return result
    }

    private func secrets(_ tokens: [HelperShellMaskToken], patterns: [(String, Bool)]) -> [HelperShellMaskToken] {
        let compiled = patterns.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
        return Self.coalesce(
            tokens.flatMap { token -> [HelperShellMaskToken] in
                if token.atomic { return [token] }
                let original = token.text as NSString
                let folded = Self.asciiFold(token.text)
                var ranges = [NSRange]()
                let wholeRange = NSRange(location: 0, length: original.length)
                for (regex, fold) in compiled {
                    let searched = fold ? folded : token.text
                    for match in regex.matches(in: searched, range: wholeRange) { ranges.append(match.range) }
                }
                ranges.sort { lhs, rhs in
                    if lhs.location == rhs.location { return lhs.length > rhs.length }
                    return lhs.location < rhs.location
                }
                var merged = [NSRange]()
                for range in ranges {
                    if let last = merged.last, range.location < NSMaxRange(last) {
                        merged[merged.count - 1] = NSUnionRange(last, range)
                    } else {
                        merged.append(range)
                    }
                }
                var result = [HelperShellMaskToken]()
                var position = 0
                for range in merged {
                    if range.location > position {
                        result.append(
                            .init(
                                original.substring(with: NSRange(location: position, length: range.location - position))
                            ))
                    }
                    result.append(.init("[비밀값 지움]", atomic: true))
                    position = NSMaxRange(range)
                }
                if position < original.length { result.append(.init(original.substring(from: position))) }
                return result
            })
    }

    private func normalizeHomes(_ tokens: [HelperShellMaskToken]) -> [HelperShellMaskToken] {
        let labels = Self.labels.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let regex = try! NSRegularExpression(pattern: #"/(?:Users|home)/(?:(?:"# + labels + #")|[^/\x09-\x0D ])+/"#)
        let text = tokens.map(\.text).joined()
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
        guard !matches.isEmpty else { return tokens }
        var result = [HelperShellMaskToken]()
        var index = 0
        var offset = 0
        var position = 0
        func consume(until: Int, copy: Bool) {
            while position < until {
                let token = tokens[index]
                let value = token.text as NSString
                let count = min(until - position, value.length - offset)
                if copy {
                    result.append(
                        .init(value.substring(with: NSRange(location: offset, length: count)), atomic: token.atomic))
                }
                position += count
                offset += count
                if offset == value.length {
                    index += 1
                    offset = 0
                }
            }
        }
        for match in matches {
            consume(until: match.range.location, copy: true)
            consume(until: NSMaxRange(match.range), copy: false)
            result.append(.init("~/"))
        }
        consume(until: text.utf16.count, copy: true)
        return Self.coalesce(result)
    }

    private struct IPv6Candidate {
        let range: NSRange
        let body: String
        let suffix: String
        let bytes: [UInt8]
    }
    private func ipv6Candidates(_ text: String) -> [IPv6Candidate] {
        let pattern = #"(?<![A-Za-z0-9_:])(?:[0-9A-Fa-f]*:){2,}[0-9A-Fa-f:.]*(?:%[A-Za-z0-9_.-]+)?(?![A-Za-z0-9_:])"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let original = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: original.length)).compactMap { match in
            let raw = original.substring(with: match.range)
            let parts = raw.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            var body = String(parts[0])
            let zone = parts.count == 2 ? "%" + parts[1] : ""
            if zone.isEmpty { while body.hasSuffix(".") { body.removeLast() } }
            var suffix = String(zone)
            var bytes = HelperShellAddress.parseIPv6(body)
            if bytes == nil, let dot = body.lastIndex(of: ".") {
                let digits = body[body.index(after: dot)...]
                if !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) {
                    suffix = String(body[dot...]) + suffix
                    body = String(body[..<dot])
                    bytes = HelperShellAddress.parseIPv6(body)
                }
            }
            guard let bytes else { return nil }
            return IPv6Candidate(
                range: NSRange(location: match.range.location, length: (body + suffix).utf16.count), body: body,
                suffix: suffix, bytes: bytes)
        }
    }

    func tokens(_ input: String) -> [HelperShellMaskToken] {
        var tokens = [HelperShellMaskToken(input)]
        tokens = replace(
            tokens, pattern: Self.labels.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        ) { text, _ in [.init(text, atomic: true)] }
        let secrets: [(String, Bool)] = [
            (#"authorization[ \t]*:[ \t]*bearer[ \t]+[^\x09-\x0D \"'<>]+"#, true),
            (
                #"(?<![a-z0-9_])(?:authorizationtoken|encryptionkey|pairingkey|pairingtoken)(?![a-z0-9_])[ \t]*[\"']?[ \t]*[:=][ \t]*[\"']?[^\x09-\x0D \"',}\]]+"#,
                true
            ),
            (#"sk-[a-z0-9_-]{8,}"#, true),
            (#"(?<![A-Za-z0-9+/_=-])[A-Za-z0-9+/_-]{33,}={0,2}(?![A-Za-z0-9+/_=-])"#, false),
            (#"(?s)-----BEGIN ([A-Z0-9 ]*(?:PRIVATE KEY|CERTIFICATE))-----.*?-----END \1-----"#, false),
        ]
        tokens = self.secrets(tokens, patterns: secrets)
        for literal in known {
            tokens = replace(
                tokens, pattern: NSRegularExpression.escapedPattern(for: Self.asciiFold(literal.value)), fold: true
            ) { _, _ in [.init(literal.kind.label, atomic: true)] }
        }
        tokens = replace(tokens, pattern: #"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{1,2}:){5}[0-9A-Fa-f]{1,2}(?![0-9A-Fa-f:])"#)
        { _, _ in [.init("[MAC]", atomic: true)] }
        tokens = replace(tokens, pattern: #"(?<![0-9])(?:\+82[ -]?10|010)[ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])"#) {
            _, _ in [.init("[전화]", atomic: true)]
        }
        tokens = replace(
            tokens, pattern: #"(?:(?<![A-Za-z0-9._%+-])|\G)[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
        ) { _, _ in [.init("[이메일]", atomic: true)] }
        tokens = tokens.flatMap { token in
            if token.atomic { return [token] }
            let protected = ipv6Candidates(token.text).map(\.range)
            return replace([token], pattern: #"(?<![0-9.])(?:[0-9]+\.){3}[0-9]+(?:\.[0-9]+)?(?![0-9]|\.[0-9])"#) {
                text, range in
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return nil }
                let parts = text.split(separator: ".")
                let octets = parts.prefix(4)
                let bytes = octets.compactMap { UInt8($0) }
                let hasLeadingZero = octets.contains { $0.count > 1 && $0.first == "0" }
                guard bytes.count == 4, hasLeadingZero || !HelperShellAddress.keepsIPv4(bytes) else { return nil }
                let suffix = parts.count == 5 ? "." + parts[4] : ""
                return [.init("[공인IP]", atomic: true), .init(String(suffix))]
            }
        }
        tokens = tokens.flatMap { token -> [HelperShellMaskToken] in
            if token.atomic { return [token] }
            let text = token.text as NSString
            var result = [HelperShellMaskToken]()
            var position = 0
            for candidate in ipv6Candidates(token.text) {
                let range = candidate.range
                if range.location > position {
                    result.append(
                        .init(text.substring(with: NSRange(location: position, length: range.location - position))))
                }
                if let label = HelperShellAddress.ipv6Label(candidate.bytes) {
                    result.append(.init(label, atomic: true))
                    if !candidate.suffix.isEmpty { result.append(.init(candidate.suffix)) }
                } else {
                    result.append(.init(text.substring(with: range)))
                }
                position = range.location + range.length
            }
            if position < text.length { result.append(.init(text.substring(from: position))) }
            return result
        }
        tokens = normalizeHomes(Self.coalesce(tokens))
        tokens = replace(
            tokens,
            pattern: #"(?<![A-Za-z0-9_])(?:com|org|net|io|local)\.[A-Za-z0-9_]+(?:\.[A-Za-z0-9_$]+)+(?![A-Za-z0-9_])"#
        ) { text, _ in
            if ["local.androidrelay.", "com.android.", "com.apple."].contains(where: text.hasPrefix) { return nil }
            return [.init("[앱]", atomic: true)]
        }
        tokens = tokens.flatMap { token -> [HelperShellMaskToken] in
            if token.atomic { return [token] }
            return token.text.unicodeScalars.map { scalar in
                if hiddenRanges.contains(where: { $0.contains(scalar.value) }) {
                    let hex = String(scalar.value, radix: 16, uppercase: true)
                    return .init(
                        "\\u{" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex + "}", atomic: true)
                }
                return .init(String(scalar))
            }
        }
        return Self.protectEscapes(tokens)
    }

    private static func protectEscapes(_ tokens: [HelperShellMaskToken]) -> [HelperShellMaskToken] {
        var result = [HelperShellMaskToken]()
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if !token.atomic, token.text == "\\", index + 1 < tokens.count, !tokens[index + 1].atomic {
                let next = tokens[index + 1].text
                if ["t", "n", "r", "b", "f", "\\", "\"", "'"].contains(next) {
                    result.append(.init("\\" + next, atomic: true))
                    index += 2
                    continue
                }
                if next == "u", index + 2 < tokens.count, tokens[index + 2].text == "{" {
                    var end = index + 3
                    while end < tokens.count, end - index <= 8, !tokens[end].atomic,
                        tokens[end].text.utf8.count == 1,
                        tokens[end].text.utf8.allSatisfy({
                            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                        })
                    { end += 1 }
                    if (4...6).contains(end - index - 3), end < tokens.count, tokens[end].text == "}" {
                        result.append(.init(tokens[index...end].map(\.text).joined(), atomic: true))
                        index = end + 1
                        continue
                    }
                }
            }
            result.append(token)
            index += 1
        }
        return result
    }
}
