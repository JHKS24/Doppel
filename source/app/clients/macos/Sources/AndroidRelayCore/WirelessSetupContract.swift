import Foundation

public enum WirelessSetupContract {
    public static func endpoint(_ text: String) -> NetworkEndpoint? {
        guard let endpoint = explicitEndpoint(text) else { return nil }
        let octets = endpoint.host.split(separator: ".").compactMap { UInt8($0) }
        guard
            octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
                || (octets[0] == 192 && octets[1] == 168)
                || (octets[0] == 169 && octets[1] == 254)
        else { return nil }
        return endpoint
    }

    public static func explicitEndpoint(_ text: String) -> NetworkEndpoint? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.filter({ $0 == ":" }).count == 1,
            let endpoint = NetworkEndpoint.parse(value),
            let port = value.split(separator: ":").last,
            port.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        let pieces = endpoint.host.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4,
            pieces.allSatisfy({
                !$0.isEmpty && $0.count <= 3 && $0.allSatisfy({ $0.isASCII && $0.isNumber })
                    && UInt8($0) != nil && ($0.count == 1 || $0.first != "0")
            })
        else { return nil }
        let octets = pieces.compactMap { UInt8($0) }
        guard octets[0] > 0, octets[0] < 224, octets[0] != 127 else { return nil }
        return endpoint
    }

    public static func typedAddress(_ text: String, allowRoutedAddress: Bool = false) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = value.firstIndex(of: ":"), value.filter({ $0 == ":" }).count == 1 {
            value =
                value[..<colon].trimmingCharacters(in: .whitespaces) + ":"
                + value[value.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        } else if !value.contains(":") {
            let groups = value.split(separator: ".", omittingEmptySubsequences: false)
            if groups.count == 5, groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) {
                value = groups.prefix(4).joined(separator: ".") + ":" + groups[4]
            }
        }
        guard let endpoint = allowRoutedAddress ? explicitEndpoint(value) : endpoint(value) else { return nil }
        return endpoint.description
    }

    public static func pairingNeverReached(_ output: String) -> Bool {
        output.contains("protocol fault") || output.contains("Unable to start pairing client")
    }

    public static func codeInput(_ text: String) -> Data? {
        guard text.utf8.count == 6, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Data((text + "\n").utf8)
    }

    public static func connectionCandidates(_ output: String, pairedHost: String) -> [NetworkEndpoint] {
        var result: [NetworkEndpoint] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, ["_adb-tls-connect._tcp.", "_adb-tls-connect._tcp"].contains(String(fields[1])),
                let endpoint = endpoint(String(fields[2])), endpoint.host == pairedHost,
                !result.contains(endpoint)
            else { continue }
            result.append(endpoint)
        }
        return result
    }

}
