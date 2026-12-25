import AndroidRelayCore
import Foundation

struct SetupDiscoveredPhone: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case pairing, connection }
    let name: String
    let endpoint: NetworkEndpoint
    let kind: Kind
    var id: String { "\(kind):\(endpoint.description)" }

    static func parse(_ output: String, knownNames: [String: String] = [:]) -> [Self] {
        var result: [Self] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count == 3, let endpoint = WirelessSetupContract.endpoint(fields[2]) else { continue }
            let kind: Kind
            switch fields[1].trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
            case "_adb-tls-pairing._tcp": kind = .pairing
            case "_adb-tls-connect._tcp": kind = .connection
            default: continue
            }
            let phone = Self(name: knownNames[endpoint.host] ?? endpoint.description, endpoint: endpoint, kind: kind)
            if !result.contains(where: { $0.id == phone.id }) { result.append(phone) }
        }
        return result.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
    }
}
