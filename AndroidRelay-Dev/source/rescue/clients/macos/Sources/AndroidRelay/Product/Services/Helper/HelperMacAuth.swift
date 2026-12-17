import AndroidRelayCore
import CryptoKit
import Foundation
import Security

enum HelperAuthPurpose { case discovery, token, jwks, revocation }
struct HelperAuthRequest: Sendable {
    let url: URL, method: String, purpose: HelperAuthPurpose
    var form: [String: String]? = nil
    var discovered: Set<String> = []
}
struct HelperAuthResponse: Sendable { let status: Int, body: Data }
protocol HelperAuthTransport: Sendable { func request(_ value: HelperAuthRequest) async throws -> HelperAuthResponse }

final class HelperRestrictedAuthHTTP: HelperAuthTransport {
    static func validate(_ value: HelperAuthRequest) throws {
        let u = value.url
        let path = URLComponents(url: u, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        guard u.scheme == "https", u.host == "auth.openai.com", u.port == nil || u.port == 443,
            u.user == nil, u.password == nil, u.query == nil, u.fragment == nil
        else { throw HelperSignInFailure.invalidClient }
        switch value.purpose {
        case .discovery:
            guard path == "/.well-known/openid-configuration", value.method == "GET", value.form == nil else {
                throw HelperSignInFailure.invalidClient
            }
        case .token:
            guard path == "/api/accounts/oauth/token", value.method == "POST", value.form != nil else {
                throw HelperSignInFailure.invalidClient
            }
        case .jwks:
            guard value.discovered.contains(u.absoluteString), value.method == "GET", value.form == nil else {
                throw HelperSignInFailure.invalidClient
            }
        case .revocation:
            guard value.discovered.contains(u.absoluteString), value.method == "POST", value.form != nil else {
                throw HelperSignInFailure.invalidClient
            }
        }
    }
    func request(_ value: HelperAuthRequest) async throws -> HelperAuthResponse {
        try Self.validate(value)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(
            configuration: configuration, delegate: HelperAuthRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var wire = URLRequest(url: value.url)
        wire.httpMethod = value.method
        wire.timeoutInterval = 20
        wire.httpShouldHandleCookies = false
        if let form = value.form {
            var fields = URLComponents()
            fields.queryItems = form.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
            wire.httpBody = Data((fields.percentEncodedQuery ?? "").utf8)
            wire.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (bytes, response) = try await session.data(for: wire)
            guard bytes.count <= 1_048_576, let http = response as? HTTPURLResponse else {
                throw HelperSignInFailure.serverUnavailable
            }
            return HelperAuthResponse(status: http.statusCode, body: bytes)
        } catch let error as URLError {
            if [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed].contains(error.code) {
                throw HelperSignInFailure.offline
            }
            throw HelperSignInFailure.serverUnavailable
        }
    }
}
final class HelperAuthRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

enum HelperMacOIDC {
    static func endpoint(_ discovery: [String: Any], name: String) throws -> URL {
        guard let text = discovery[name] as? String, let url = URL(string: text), url.scheme == "https",
            url.host == "auth.openai.com",
            url.port == nil || url.port == 443, url.user == nil, url.password == nil, url.query == nil,
            url.fragment == nil, url.path.hasPrefix("/")
        else { throw HelperSignInFailure.idTokenInvalid }
        return url
    }
    private static func decode(_ value: String) -> Data? {
        let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4))
    }
    private static func derLength(_ length: Int) -> Data {
        if length < 128 { return Data([UInt8(length)]) }
        if length < 256 { return Data([0x81, UInt8(length)]) }
        return Data([0x82, UInt8(length >> 8), UInt8(length & 255)])
    }
    private static func integer(_ raw: Data) -> Data {
        var bytes = raw
        while bytes.count > 1 && bytes.first == 0 { bytes.removeFirst() }
        if (bytes.first ?? 0) & 0x80 != 0 { bytes.insert(0, at: 0) }
        return Data([0x02]) + derLength(bytes.count) + bytes
    }
    static func verify(
        _ jwt: String, discovery: [String: Any], jwks: [String: Any], clientID: String, nonce: String, nowMs: Int64
    ) throws -> (String, String?) {
        let parts = jwt.split(separator: ".").map(String.init)
        guard parts.count == 3, let h = decode(parts[0]), let p = decode(parts[1]), let sig = decode(parts[2]),
            let header = (try? JSONSerialization.jsonObject(with: h)) as? [String: Any],
            let claims = (try? JSONSerialization.jsonObject(with: p)) as? [String: Any],
            header["alg"] as? String == "RS256",
            (discovery["id_token_signing_alg_values_supported"] as? [String])?.contains("RS256") == true,
            let kid = header["kid"] as? String,
            let key = (jwks["keys"] as? [[String: Any]])?.first(where: {
                $0["kid"] as? String == kid && $0["kty"] as? String == "RSA"
            }),
            (key["alg"] as? String ?? "RS256") == "RS256",
            let n = key["n"] as? String, let e = key["e"] as? String, let modulus = decode(n), let exponent = decode(e)
        else { throw HelperSignInFailure.idTokenInvalid }
        let rsa = integer(modulus) + integer(exponent)
        let der = Data([0x30]) + derLength(rsa.count) + rsa
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: modulus.count * 8,
        ]
        guard let publicKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else {
            throw HelperSignInFailure.idTokenInvalid
        }
        let message = Data((parts[0] + "." + parts[1]).utf8)
        let audienceMatches: Bool
        if let audience = claims["aud"] as? String {
            audienceMatches = audience == clientID
        } else if let audiences = claims["aud"] as? [String] {
            audienceMatches = !audiences.isEmpty && audiences.allSatisfy { $0 == clientID }
        } else {
            audienceMatches = false
        }
        guard
            SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, sig as CFData, nil),
            claims["iss"] as? String == "https://auth.openai.com", audienceMatches,
            claims["azp"] == nil || claims["azp"] as? String == clientID,
            claims["nonce"] as? String == nonce, ((claims["exp"] as? NSNumber)?.int64Value ?? 0) + 60 >= nowMs / 1000,
            let sub = claims["sub"] as? String, !sub.isEmpty
        else { throw HelperSignInFailure.idTokenInvalid }
        return (sub, claims["email"] as? String)
    }
    static func challenge(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
