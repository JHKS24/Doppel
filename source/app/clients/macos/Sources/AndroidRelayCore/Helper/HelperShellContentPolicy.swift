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
    private static let ownerPrograms = Set(
        "logcat screencap screenrecord tesseract screencapture imagesnap sudo su pbpaste pbcopy osascript open reboot poweroff shutdown halt factory_reset appops locksettings dpm rm rmdir unlink shred chmod chown chgrp chflags setfacl tccutil csrutil fdesetup profiles dscl sysadminctl"
            .components(separatedBy: " "))
    private static let ownerArguments = [
        #"(?i)^(?:(?:dumpsys|cmd|service call) (?:notification|notification_listener|input)(?: |$))"#,
        #"(?i)^(?:(?:content|cmd) query .*telephony)"#,
        #"(?i)^(?:(?:systemctl|launchctl) reboot\b|init 6\b)"#,
        #"(?i)^(?:(?:pm|cmd package) (?:clear|uninstall|grant|revoke|reset-permissions|set-permission-enforced)\b)"#,
        #"(?i)^(?:settings (?:put|delete) (?:secure\b|global (?:adb_|development_|device_provisioned|stay_on_while_plugged_in)))"#,
        #"(?i)^(?:truncate -s *0\b|sqlite3 .*\b(?:delete|drop)\b)"#,
        #"(?i)^(?:(?:adb|bluetoothctl) pair\b|blueutil .*--pair\b|diskutil (?:erase|partition))"#,
        #"(?i)^(?:(?:printenv|env|set) .*(?:token|secret|password|key))"#,
    ]
    private static let secretArguments = [
        #"(?i)(?:^|/)(?:\.ssh|keychains?|keystore|adbkey|id_(?:rsa|dsa|ed25519|ecdsa)|local-authority\.json|helper/(?:settings|ledger|conversations|correspondence)|data/misc/keystore)(?:/|$)|\.(?:key|pem|p12|pfx|jks|keystore|keychain(?:-db)?)$"#
    ]
    private static let companion = [#"(?i)(?:^|[/=:])local\.androidrelay\.companion(?:\.[a-z0-9_]+)*(?:/|$)"#]
    private static let companionName = [#"(?i)^local\.androidrelay\.companion(?:\.[a-z0-9_]+)*$"#]
    private static let companionReads = [
        #"(?i)^(?:dumpsys|pidof|(?:pm|cmd package) (?:path|list|dump)|(?:cmd )?appops get) "#
    ]

    public static func preflight(_ command: String, phone: Bool = true) -> HelperShellPreflight {
        var owner = false
        func inspect(_ words: [String], remote: Bool) -> String? {
            guard let first = words.first else { return nil }
            let name = (first as NSString).lastPathComponent.lowercased()
            let args = HelperShellMacRefusal.operands(name, Array(words.dropFirst()))
            if name == "adb", let shell = args.firstIndex(of: "shell") {
                let command = Array(args.dropFirst(shell + 1))
                if command.count == 1 { return inspectShell(command[0]) }
                if let program = command.first,
                    ["sh", "bash", "zsh", "dash", "ksh"].contains((program as NSString).lastPathComponent),
                    let script = HelperShellMacRefusal.shellCommand(Array(command.dropFirst()))
                {
                    return inspectShell(script)
                }
                return inspect(command, remote: true)
            }
            if ["sh", "bash", "zsh", "dash", "ksh", "eval"].contains(name) { return nil }
            if args.contains(where: {
                matches(
                    $0,
                    [
                        #"(?i)(?:(?:^|=)content://(?:[0-9]+@)?(?:sms|mms|mms-sms)(?:[/?#]|$)|(?:^|/)(?:chat|mmssms|sms|mms)\.db(?:$|-))"#
                    ])
            }) {
                return "protectedContent"
            }
            let readsCompanion = matches(([name] + args).joined(separator: " "), companionReads)
            if ["security", "keychain", "keystore"].contains(name)
                || (remote && (["input", "sendevent"].contains(name) || (name == "cmd" && args.first == "input")))
                || args.contains(where: {
                    matches($0, secretArguments)
                        || (matches($0, companion) && !(readsCompanion && matches($0, companionName)))
                })
            {
                return "protectedBoundary"
            }
            if ownerPrograms.contains(name) || (name == "launchctl" && args.first != "list")
                || (name == "adb" && args.first == "logcat") || (name == "find" && args.contains("-delete"))
                || args.contains(where: {
                    matches(
                        $0,
                        [
                            #"(?i)(?:^|/)(?:Pictures|DCIM|Screenshots|NotificationCenter|usernoted|Photos Library\.photoslibrary)(?:/|$)|^content://media/(?:external|internal)/images"#
                        ])
                })
                || (["cat", "base64", "xxd", "od", "strings", "magick", "convert", "ffmpeg"].contains(name)
                    && args.contains(where: {
                        matches($0, [#"(?i)\.(?:jpe?g|png|webp|heic|avif|gif|bmp|tiff?|svgz?)$"#])
                    }))
                || matches(([name] + args).joined(separator: " "), ownerArguments)
            {
                owner = true
            }
            if ["sudo", "su", "toybox", "busybox"].contains(name) {
                return inspect(Array(args.drop(while: { $0.hasPrefix("-") })), remote: remote)
            }
            return nil
        }
        func inspectShell(_ text: String) -> String? {
            for words in HelperShellMacRefusal.commands(text) {
                if let reason = inspect(words, remote: true) { return reason }
            }
            return nil
        }
        let commands = HelperShellMacRefusal.commands(command)
        let remote = phone || commands.first?.first == "adb"
        for words in commands {
            if let reason = inspect(words, remote: remote) { return .init(disposition: .refuse, reason: reason) }
        }
        return owner ? .init(disposition: .askOwner, reason: "ownerRequired") : .init(disposition: .allow, reason: nil)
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
        if text.trimmingCharacters(in: .whitespacesAndNewlines).first.map({ "{[".contains($0) }) == true
            && looksLikeProtectedStructuredDocument(text)
        {
            return protected(text, byteCount: bytes.count, bulk: false)
        }
        let joined = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(String.init)
            .joined()
        if isEncodedBulk(joined), !readsAsNames(text, joined: joined) {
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
        let printable = sample.filter { $0 == 9 || $0 == 10 || $0 == 13 || (32...126).contains($0) || $0 >= 0x80 }.count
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
    private static let encodedRun = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/_=-]{32}"#)
    private static func readsAsNames(_ text: String, joined: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        let parts = words.flatMap { $0.split { "+/=_-".contains($0) } }
        guard words.count > 1, parts.allSatisfy({ $0.count <= 40 }), !parts.allSatisfy({ $0.allSatisfy(\.isHexDigit) })
        else { return false }
        guard joined.contains(where: { $0.isASCII && $0.isUppercase }) else { return true }
        if joined.utf8.count >= 512,
            encodedRun.firstMatch(in: joined, range: NSRange(joined.startIndex..., in: joined)) == nil
        {
            return true
        }
        var letters = 0
        var runs = 0
        for part in parts {
            var previous: Int?
            var length = 0
            for scalar in part.unicodeScalars where scalar.isASCII {
                let kind = scalar.properties.isUppercase ? 0 : scalar.properties.isLowercase ? 1 : 2
                if kind != previous && !(previous == 0 && kind == 1 && length == 1) {
                    runs += 1
                    length = 0
                }
                previous = kind
                length += 1
                letters += 1
            }
        }
        return letters * 2 >= runs * 7
    }
    private static func isProtectedLine(_ line: String) -> Bool {
        looksLikeProtectedStructuredDocument(line)
            || matches(
                line,
                [
                    #"(?i)(?:android\.(?:title|text|bigText|subText)|tickerText|notification\s*extras|["\x27]?\bbody["\x27]?)\s*[=:]"#,
                    #"(?i)(?:content://(?:sms|mms)|\b(?:sms|mms|rcs)\b).*(?:address|body|text)"#,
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
        matches(text, [#"(?i)["']?\b(?:text|bigText|subText|tickerText|extras|body)["']?\s*[=:]"#])
            && matches(text, [#"(?i)["']?\b(?:package|packageName|pkg|notification|postTime|channelId)["']?\s*[=:]"#])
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
