import Foundation

public struct RelayMacEndpoint: Sendable, Equatable {
    public let url: URL
    public let isLocal: Bool
    public let relayVersion: Int
    init(controlFor primary: RelayMacEndpoint) {
        url = primary.url.deletingLastPathComponent().appending(path: "mac-control")
        isLocal = primary.isLocal
        relayVersion = primary.relayVersion
    }
    public init(configuration: RelayConnectionConfiguration, localOrigin: URL? = nil, relayVersion: Int = 1) throws {
        guard !configuration.localOnly, [1, 2].contains(relayVersion),
            localOrigin == nil || Self.isLoopbackOrigin(localOrigin!)
        else {
            throw RelayConfigurationError.invalidServerURL
        }
        let origin = localOrigin ?? configuration.serverURL
        self.url = origin.appending(path: "v\(relayVersion)/relay/\(configuration.channelID)/mac")
        self.isLocal = Self.isLoopbackOrigin(origin)
        self.relayVersion = relayVersion
    }
    public static func isLoopbackOrigin(_ value: URL) -> Bool {
        value.scheme == "ws" && ["127.0.0.1", "[::1]", "::1"].contains(value.host?.lowercased() ?? "")
            && value.user == nil && value.password == nil && value.query == nil && value.fragment == nil
            && (value.path.isEmpty || value.path == "/") && (value.port ?? 0) > 0
    }
}
