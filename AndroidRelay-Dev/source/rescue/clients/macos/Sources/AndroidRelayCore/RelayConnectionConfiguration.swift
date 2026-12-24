import Foundation

public enum RelayConfigurationError: LocalizedError, Sendable {
    case invalidServerURL
    case invalidChannel
    case invalidAuthorization
    case invalidEncryptionKey
    case invalidScreenPort

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL: L10n.render("릴레이 주소는 HTTPS용 wss 주소여야 해요. 로컬 시험은 localhost의 ws만 허용돼요.")
        case .invalidChannel: L10n.render("릴레이 채널 식별자가 올바르지 않아요.")
        case .invalidAuthorization: L10n.render("릴레이 인증 토큰이 올바르지 않아요.")
        case .invalidEncryptionKey: L10n.render("릴레이 암호화 키가 올바르지 않아요.")
        case .invalidScreenPort: L10n.render("화면 터널의 Android 로컬 ADB 포트가 올바르지 않아요.")
        }
    }
}

public struct RelayConnectionConfiguration: Codable, Equatable, Sendable {
    public static let localOnlyServerURL = URL(string: "wss://local-only.invalid")!
    public let serverURL: URL
    public let fallbackServerURL: URL?
    public let localOnly: Bool
    public let channelID: String
    public let authorizationToken: String
    public let encryptionKey: String
    public let screenADBPort: UInt16

    public init(
        serverURL: URL,
        channelID: String,
        authorizationToken: String,
        encryptionKey: String,
        screenADBPort: UInt16 = 5_555,
        localOnly: Bool = false,
        fallbackServerURL: URL? = nil
    ) throws {
        guard Self.isValidServerURL(serverURL) else { throw RelayConfigurationError.invalidServerURL }
        if let fallbackServerURL {
            guard !localOnly, Self.isValidServerURL(fallbackServerURL),
                fallbackServerURL.host?.lowercased() != Self.localOnlyServerURL.host
            else {
                throw RelayConfigurationError.invalidServerURL
            }
        }
        if localOnly {
            guard serverURL == Self.localOnlyServerURL else { throw RelayConfigurationError.invalidServerURL }
        } else {
            guard serverURL.host?.lowercased() != Self.localOnlyServerURL.host else {
                throw RelayConfigurationError.invalidServerURL
            }
        }
        guard Self.isValidChannel(channelID) else { throw RelayConfigurationError.invalidChannel }
        guard (32...512).contains(authorizationToken.count) else {
            throw RelayConfigurationError.invalidAuthorization
        }
        guard (try? RelayFrameCipher(base64URLKey: encryptionKey)) != nil else {
            throw RelayConfigurationError.invalidEncryptionKey
        }
        guard screenADBPort > 0 else { throw RelayConfigurationError.invalidScreenPort }
        self.serverURL = serverURL
        self.fallbackServerURL = fallbackServerURL
        self.localOnly = localOnly
        self.channelID = channelID
        self.authorizationToken = authorizationToken
        self.encryptionKey = encryptionKey
        self.screenADBPort = screenADBPort
    }

    func withoutServer() throws -> Self {
        try Self(
            serverURL: Self.localOnlyServerURL, channelID: channelID, authorizationToken: authorizationToken,
            encryptionKey: encryptionKey, screenADBPort: screenADBPort, localOnly: true)
    }

    public var redactedSummary: String {
        localOnly ? L10n.render("서버 없이 USB나 같은 Wi-Fi") : "\(serverURL.host ?? "relay"), \(channelID.prefix(6))"
    }

    private enum CodingKeys: String, CodingKey {
        case serverURL, channelID, authorizationToken, encryptionKey, screenADBPort, localOnly, fallbackServerURL
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            serverURL: values.decode(URL.self, forKey: .serverURL),
            channelID: values.decode(String.self, forKey: .channelID),
            authorizationToken: values.decode(String.self, forKey: .authorizationToken),
            encryptionKey: values.decode(String.self, forKey: .encryptionKey),
            screenADBPort: values.decodeIfPresent(UInt16.self, forKey: .screenADBPort) ?? 5_555,
            localOnly: values.decodeIfPresent(Bool.self, forKey: .localOnly) ?? false,
            fallbackServerURL: values.decodeIfPresent(URL.self, forKey: .fallbackServerURL)
        )
    }

    public static func acceptsServer(_ address: String) -> Bool { URL(string: address).map(isValidServerURL) == true }

    private static func isValidServerURL(_ value: URL) -> Bool {
        guard value.user == nil, value.password == nil, value.query == nil, value.fragment == nil,
            let scheme = value.scheme?.lowercased(), let host = value.host?.lowercased()
        else { return false }
        if scheme == "wss" { return true }
        return scheme == "ws" && ["127.0.0.1", "localhost", "::1"].contains(host)
    }

    private static func isValidChannel(_ value: String) -> Bool {
        guard (16...128).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                || byte == 45 || byte == 95
        }
    }
}
