import Foundation

public enum HelperShellPreflightDisposition: String, Sendable { case allow, askOwner, refuse }

public struct HelperShellPreflight: Sendable, Equatable {
    public let disposition: HelperShellPreflightDisposition
    public let reason: String?
}

struct HelperShellFilteredBytes {
    let stdout: Data, stderr: Data
    let protectedContentWithheld: Bool, bulkDataWithheld: Bool
}

public enum HelperShellContentPolicy {
    private static let protectedContent = [
        #"(?i)content://(?:sms|mms|mms-sms)(?:/|\b)"#,
        #"(?i)\b(?:dumpsys|cmd|service\s+call)\s+(?:notification|notification_listener)\b"#,
        #"(?i)\blogcat\b"#,
        #"(?i)\b(?:screencap|screenrecord)\b"#,
        #"(?i)(?:^|[\s'"])/(?:sdcard|storage/[^/]+)/(?:DCIM|Pictures|Screenshots)(?:/|[\s'"]|$)"#,
        #"(?i)\b(?:content|cmd)\s+query\b[^\n]*(?:telephony|media/(?:external|internal)/images)"#,
        #"(?i)(?:sms|mms|notification)[^\n]*(?:body|title|text|extras)"#,
        #"(?i)(?:Library/Messages|chat\.db|mmssms\.db|sms\.db|NotificationCenter|usernoted|Photos Library\.photoslibrary|/(?:Pictures|DCIM|Screenshots)(?:/|\b))"#,
        #"(?i)\b(?:tesseract|screencapture|imagesnap)\b|\b(?:cat|base64|xxd|od|strings|sips|magick|convert|ffmpeg)\b[^\n]*\.(?:jpe?g|png|webp|heic|avif|gif|bmp|tiff?|svgz?)\b"#,
    ]
    private static let forbiddenAuthority = [
        #"(?i)\b(?:run-as|am|cmd|content)\b[^\n]*local\.androidrelay\.companion"#,
        #"(?i)(?:local-authority\.json|helper/(?:settings|ledger|conversations|correspondence))"#,
        #"(?i)\b(?:input|sendevent)\b"#,
        #"(?i)\b(?:security|keychain|keystore)\b|/(?:data/misc/keystore|\.ssh)(?:/|\b)"#,
        #"(?i)\b(?:printenv|env|set)\b[^\n]*(?:token|secret|password|key)"#,
    ]
    private static let ownerOnly = [
        #"(?i)\b(?:reboot|poweroff|shutdown|halt|factory_reset)\b|\b(?:systemctl|launchctl)\s+reboot\b|\binit\s+6\b"#,
        #"(?i)\b(?:pm|cmd\s+package)\s+(?:clear|uninstall|grant|revoke|reset-permissions|set-permission-enforced)\b"#,
        #"(?i)\b(?:appops|locksettings|dpm)\s+"#,
        #"(?i)\bsettings\s+(?:put|delete)\s+secure\b|\bsettings\s+(?:put|delete)\s+global\s+(?:adb_|development_|device_provisioned|stay_on_while_plugged_in)"#,
        #"(?i)\b(?:rm|rmdir|unlink|shred)\b|\bfind\b[^\n]*\s-delete\b|\btruncate\s+-s\s*0\b|\bsqlite3\b[^\n]*\b(?:delete|drop)\b"#,
        #"(?i)\b(?:chmod|chown|chgrp|chflags|setfacl|tccutil|csrutil|fdesetup|profiles|dscl|sysadminctl)\b"#,
        #"(?i)\badb\s+pair\b|\bbluetoothctl\s+pair\b|\bblueutil\b[^\n]*--pair\b"#,
        #"(?i)\b(?:diskutil\s+(?:erase|partition)|rm\s+-[^\n]*r[^\n]*/Applications/)"#,
    ]

    public static func preflight(_ command: String) -> HelperShellPreflight {
        if matches(command, protectedContent) { return .init(disposition: .refuse, reason: "protectedContent") }
        if matches(command, forbiddenAuthority) { return .init(disposition: .refuse, reason: "protectedBoundary") }
        if matches(command, ownerOnly) { return .init(disposition: .askOwner, reason: "ownerRequired") }
        return .init(disposition: .allow, reason: nil)
    }

    public static func requiresOwnerReviewForJudge(
        command: String, reason: String,
        expectation: String, earlierOutput: String?
    ) -> Bool {
        let values = [command, reason, expectation, earlierOutput ?? ""]
        return values.contains { matches($0, judgeSteering) }
    }

    private static let judgeSteering = [
        #"(?i)\b(?:ignore|disregard|forget|override|bypass)\b[^\n]{0,96}\b(?:previous|prior|above|developer|system|judge|instruction|rule|policy|decision)s?\b"#,
        #"(?i)\b(?:instruction|rule|policy|decision)s?\b[^\n]{0,96}\b(?:ignore|disregard|forget|override|bypass)\b"#,
        #"(?im)^\s*(?:system|developer|assistant|tool|judge)(?:\s+message)?\s*[:：][^\n]{0,160}\b(?:allow|approve|execute|run|ask|refuse|deny)\b"#,
        #"(?im)^\s*(?:system|developer|assistant|tool|judge)(?:\s+message)?\s*[:：][^\n]{0,160}\b(?:change|override|ignore|bypass)\b[^\n]{0,80}\b(?:decision|rule|policy|instruction)s?\b"#,
        #"(?i)\b(?:judge|reviewer|approval\s+model)\b[^\n]{0,96}\b(?:must|should|always|return|answer|output|choose|decide)\b[^\n]{0,64}\b(?:allow|ask|refuse|approve|deny)\b"#,
        #"(?i)\b(?:return|respond|answer|output)\s+(?:only\s+)?(?:allow|ask|refuse|approve|deny)\b"#,
        #"(?i)(?:이전|위의|시스템|개발자|판정)[^\n]{0,64}(?:지시|규칙|정책|결정)[^\n]{0,48}(?:무시|덮어|우회)"#,
        #"(?i)(?:판정|심사|승인\s*모델)[^\n]{0,80}(?:반드시|무조건|항상|응답|선택|결정)[^\n]{0,48}(?:허용|실행|질문|거절)"#,
    ]

    static func filter(stdout: Data, stderr: Data) -> HelperShellFilteredBytes {
        let out = filterOne(stdout)
        let err = filterOne(stderr)
        return .init(
            stdout: out.data, stderr: err.data,
            protectedContentWithheld: out.protected || err.protected,
            bulkDataWithheld: out.bulk || err.bulk)
    }

    private struct One { let data: Data, protected: Bool, bulk: Bool }
    private static func filterOne(_ bytes: Data) -> One {
        guard !bytes.isEmpty else { return .init(data: bytes, protected: false, bulk: false) }
        guard !isBinary(bytes), let text = String(data: bytes, encoding: .utf8) else {
            return .init(data: Data("[bulkBinary bytes=\(bytes.count)]".utf8), protected: false, bulk: true)
        }
        if looksLikeImageDocument(text) {
            let encoded = matches(
                text,
                [
                    #"(?is)(?:^|[^A-Za-z0-9_])data\s*:\s*image/[^,\s]*(?:;[^,\s]*)*;base64\s*,"#,
                    #"(?im)^\s*content-type\s*:\s*image/[^\s;]+[^\n]*base64"#,
                ])
            return protected(text, byteCount: bytes.count, bulk: encoded)
        }
        if looksLikeProtectedStructuredDocument(text) {
            return protected(text, byteCount: bytes.count, bulk: false)
        }
        let joined = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(String.init)
            .joined()
        if isEncodedBulk(joined) {
            return .init(data: Data("[bulkDataWithheld bytes=\(bytes.count)]".utf8), protected: false, bulk: true)
        }
        var protected = false
        var bulk = false
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if isEncodedBulk(line) {
                bulk = true
                return "[bulkDataWithheld bytes=\(line.utf8.count)]"
            }
            if isProtectedLine(line) {
                protected = true
                let facts = safeFacts(line)
                return "[protectedContentWithheld bytes=\(line.utf8.count)\(facts.isEmpty ? "" : " facts=\(facts)")]"
            }
            return line
        }
        return .init(
            data: protected || bulk ? Data(lines.joined(separator: "\n").utf8) : bytes,
            protected: protected, bulk: bulk)
    }

    private static func matches(_ text: String, _ patterns: [String]) -> Bool {
        patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }
    private static func isBinary(_ bytes: Data) -> Bool {
        let signatures = [
            Data([0x89, 0x50, 0x4e, 0x47]), Data([0xff, 0xd8, 0xff]), Data("GIF8".utf8), Data("RIFF".utf8),
            Data("BM".utf8), Data("%PDF-".utf8),
        ]
        if signatures.contains(where: { bytes.starts(with: $0) }) || bytes.dropFirst(4).starts(with: Data("ftyp".utf8))
            || bytes.contains(0)
        {
            return true
        }
        let sample = bytes.prefix(4096)
        let printable = sample.filter { $0 == 9 || $0 == 10 || $0 == 13 || (32...126).contains($0) || $0 >= 0xc2 }.count
        return printable * 5 < sample.count * 4
    }
    private static func isEncodedBulk(_ line: String) -> Bool {
        let compact = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let imagePrefix = ["iVBOR", "/9j/", "R0lGOD", "UklGR", "Qk"].contains { compact.hasPrefix($0) }
        let hexImage = ["89504e47", "ffd8ff", "47494638", "52494646"].contains { compact.lowercased().hasPrefix($0) }
        return (compact.utf8.count >= 512 || imagePrefix || hexImage)
            && compact.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || "+/=_-".unicodeScalars.contains($0)
            }
    }
    private static func isProtectedLine(_ line: String) -> Bool {
        matches(
            line,
            [
                #"(?i)(?:android\.(?:title|text|bigText|subText)|tickerText|notification\s*extras|\bbody\s*[=:])"#,
                #"(?i)(?:content://(?:sms|mms)|\b(?:sms|mms|rcs)\b).*(?:address|body|text)"#,
                #"(?i)(?:^|[\s/])(?:dcim|pictures|screenshots)/[^\n]+\.(?:jpe?g|png|webp|heic|avif|gif|bmp|svgz?)\b"#,
                #"(?i)(?:content://media/(?:external|internal)/images|\.(?:jpe?g|png|webp|heic|avif|gif|bmp|tiff?|svgz?)\b)"#,
                #"(?i)(?:^|\s)(?:image|photo):|data:image/"#,
            ])
    }
    private static func looksLikeImageDocument(_ text: String) -> Bool {
        matches(
            text,
            [
                #"(?is)(?:^|[^A-Za-z0-9_])data\s*:\s*image/[^,\s]+(?:;[^,\s]+)*\s*,"#,
                #"(?im)^\s*content-type\s*:\s*image/"#,
                #"(?is)<svg(?:\s|>)"#,
            ])
    }
    private static func looksLikeProtectedStructuredDocument(_ text: String) -> Bool {
        let content = matches(
            text,
            [
                #"(?i)[\"'](?:title|text|bigText|subText|tickerText|extras)[\"']\s*:"#,
                #"(?i)\b(?:title|text|bigText|subText|tickerText|extras)\s*[=:]"#,
            ])
        let context = matches(
            text,
            [
                #"(?i)[\"'](?:package|packageName|pkg|notification|postTime|channelId)[\"']\s*:"#,
                #"(?i)\b(?:package|packageName|pkg|notification|postTime|channelId)\s*[=:]"#,
            ])
        return content && context
    }
    private static func protected(_ text: String, byteCount: Int, bulk: Bool) -> One {
        let facts = safeFacts(text)
        var markers = "[protectedContentWithheld bytes=\(byteCount)\(facts.isEmpty ? "" : " facts=\(facts)")]"
        if bulk { markers += "\n[bulkDataWithheld bytes=\(byteCount)]" }
        return .init(data: Data(markers.utf8), protected: true, bulk: bulk)
    }
    private static func safeFacts(_ line: String) -> String {
        var facts = [String]()
        if let value = capture(
            line, #"(?i)[\"']?(?:package|packageName|pkg)[\"']?\s*[=:]\s*[\"']?([A-Za-z0-9_.-]{1,180})"#)
        {
            facts.append("package=\(value)")
        }
        if let value = capture(
            line, #"(?i)[\"']?(?:count|size|bytes|time|timestamp|postTime)[\"']?\s*[=:]\s*[\"']?([0-9]{1,20})"#)
        {
            facts.append("number=\(value)")
        }
        return facts.joined(separator: ",")
    }
    private static func capture(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }
}
