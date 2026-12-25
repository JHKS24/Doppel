import Foundation

public enum HelperShellAddress {
    public static func parseIPv4(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes = [UInt8]()
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.count == 1 || part.first != "0",
                part.utf8.allSatisfy({ (48...57).contains($0) }), let value = UInt8(part)
            else { return nil }
            bytes.append(value)
        }
        return bytes
    }

    public static func parseIPv6(_ text: String) -> [UInt8]? {
        guard !text.isEmpty,
            text.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 58 || $0 == 46
            })
        else { return nil }
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func groups(_ part: String, final: Bool) -> [UInt16]? {
            if part.isEmpty { return [] }
            let pieces = part.split(separator: ":", omittingEmptySubsequences: false)
            var result = [UInt16]()
            for (index, piece) in pieces.enumerated() {
                if piece.contains(".") {
                    guard final, index == pieces.count - 1, let v4 = parseIPv4(String(piece)) else { return nil }
                    result += [UInt16(v4[0]) << 8 | UInt16(v4[1]), UInt16(v4[2]) << 8 | UInt16(v4[3])]
                } else {
                    guard !piece.isEmpty, piece.count <= 4, let value = UInt16(piece, radix: 16) else { return nil }
                    result.append(value)
                }
            }
            return result
        }
        guard let left = groups(halves[0], final: halves.count == 1) else { return nil }
        let words: [UInt16]
        if halves.count == 2 {
            guard let right = groups(halves[1], final: true), left.count + right.count < 8 else { return nil }
            words = left + Array(repeating: 0, count: 8 - left.count - right.count) + right
        } else {
            guard left.count == 8 else { return nil }
            words = left
        }
        return words.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] }
    }

    public static func canonicalIPv4(_ text: String) -> String? {
        parseIPv4(text).map { $0.map(String.init).joined(separator: ".") }
    }

    public static func canonicalIPv6(_ text: String) -> String? {
        guard let bytes = parseIPv6(text) else { return nil }
        if isMappedIPv4(bytes) { return "::ffff:" + bytes.suffix(4).map(String.init).joined(separator: ".") }
        let words = stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
        var bestStart = -1
        var bestCount = 1
        var index = 0
        while index < words.count {
            if words[index] != 0 {
                index += 1
                continue
            }
            let start = index
            while index < words.count, words[index] == 0 { index += 1 }
            if index - start > bestCount {
                bestStart = start
                bestCount = index - start
            }
        }
        let text = words.map { String($0, radix: 16) }
        guard bestStart >= 0 else { return text.joined(separator: ":") }
        return text.prefix(bestStart).joined(separator: ":") + "::"
            + text.dropFirst(bestStart + bestCount).joined(separator: ":")
    }

    public static func isCanonicalNumericAddress(_ text: String) -> Bool {
        canonicalIPv4(text) == text || canonicalIPv6(text) == text
    }

    static func isMappedIPv4(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16 && bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255
    }

    static func keepsIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        let a = Int(bytes[0])
        let b = Int(bytes[1])
        let c = Int(bytes[2])
        return a == 0 || a == 10 || a == 127 || a >= 224
            || (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254)
            || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            || (a == 192 && b == 0 && (c == 0 || c == 2))
            || (a == 198 && (b == 18 || b == 19)) || (a == 198 && b == 51 && c == 100)
            || (a == 203 && b == 0 && c == 113)
    }

    static func ipv6Label(_ bytes: [UInt8]) -> String? {
        if isMappedIPv4(bytes) { return keepsIPv4(Array(bytes.suffix(4))) ? nil : "[공인IP]" }
        if bytes.allSatisfy({ $0 == 0 }) || (bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] == 1)
            || bytes[0] == 255 || Array(bytes.prefix(4)) == [0x20, 0x01, 0x0d, 0xb8]
        {
            return nil
        }
        if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 { return "[IPv6 링크]" }
        if bytes[0] & 0xfe == 0xfc { return "[IPv6 사설]" }
        return "[공인IP]"
    }
}
