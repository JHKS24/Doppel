import AndroidRelayCore
import AppKit
import Foundation

struct DoppGoogleClient: Codable, Sendable {
    let clientID: String
    let clientSecret: String
    let projectID: String
    init(json: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
            let app = object["installed"] as? [String: Any],
            let id = app["client_id"] as? String, !id.isEmpty,
            let secret = app["client_secret"] as? String, !secret.isEmpty
        else { throw AIServiceError.client }
        clientID = id
        clientSecret = secret
        projectID = app["project_id"] as? String ?? ""
    }
}

struct DoppSession: Codable, Sendable {
    let token: String
    let refreshToken: String?
    let expires: Date?
    let google: DoppGoogleClient?

    func encoded() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }

    init(response: Data, google: DoppGoogleClient?, previousRefresh: String? = nil) throws {
        guard let fields = try JSONSerialization.jsonObject(with: response) as? [String: Any],
            let access = fields[google == nil ? "key" : "access_token"] as? String, !access.isEmpty
        else { throw AIServiceError.authorization }
        token = access
        refreshToken = fields["refresh_token"] as? String ?? previousRefresh
        expires = (fields["expires_in"] as? TimeInterval).map { Date().addingTimeInterval($0) }
        self.google = google
    }
}

struct DoppAuthorization: Sendable {
    let google: DoppGoogleClient?
    let state = UUID().uuidString
    let verifier = UUID().uuidString + UUID().uuidString

    func url(redirect: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = google == nil ? "openrouter.ai" : "accounts.google.com"
        parts.path = google == nil ? "/auth" : "/o/oauth2/v2/auth"
        var items = [
            URLQueryItem(name: "state", value: state),
            .init(name: "code_challenge", value: HelperMacOIDC.challenge(verifier)),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        if let google {
            items += [
                .init(name: "client_id", value: google.clientID), .init(name: "redirect_uri", value: redirect),
                .init(name: "response_type", value: "code"), .init(name: "access_type", value: "offline"),
                .init(name: "prompt", value: "select_account consent"),
                .init(name: "scope", value: "https://www.googleapis.com/auth/cloud-platform"),
            ]
        } else {
            items += [.init(name: "callback_url", value: redirect), .init(name: "key_label", value: "Dopp")]
        }
        parts.queryItems = items
        guard let url = parts.url else { throw AIServiceError.authorization }
        return url
    }

    @MainActor func login(using client: AIServiceClient) async throws -> DoppSession {
        let listener = try HelperMacLoopback()
        defer { listener.cancel() }
        let dest = listener.redirectURI
        guard NSWorkspace.shared.open(try url(redirect: dest)) else { throw AIServiceError.authorization }
        let values = try await listener.awaitCallback(state: state)
        try Task.checkCancellation()
        guard values["error"] == nil, let code = values["code"], !code.isEmpty else {
            throw AIServiceError.authorization
        }
        return try await redeem(code, redirect: dest, using: client)
    }

    func redeem(_ code: String, redirect: String, using client: AIServiceClient) async throws -> DoppSession {
        if let google {
            return try await client.googleToken(
                google,
                fields: [
                    "code": code, "code_verifier": verifier,
                    "redirect_uri": redirect, "grant_type": "authorization_code",
                ])
        }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code, "code_verifier": verifier, "code_challenge_method": "S256",
        ])
        let (data, status) = try await client.exchange(request)
        guard (200..<300).contains(status) else { throw AIServiceError.authorization }
        return try DoppSession(response: data, google: nil)
    }
}

extension AIServiceClient {
    func googleToken(_ google: DoppGoogleClient, fields: [String: String]) async throws -> DoppSession {
        var form = URLComponents()
        var params = fields
        params["client_id"] = google.clientID
        params["client_secret"] = google.clientSecret
        form.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, status) = try await exchange(request)
        if status == 400 && fields["refresh_token"] != nil { throw AIServiceError.reauthenticate }
        guard (200..<300).contains(status) else { throw AIServiceError.authorization }
        return try DoppSession(response: data, google: google, previousRefresh: fields["refresh_token"])
    }
}
