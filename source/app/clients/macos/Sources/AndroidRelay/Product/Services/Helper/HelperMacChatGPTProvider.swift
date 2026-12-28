import AndroidRelayCore
import Foundation
import Security

actor HelperMacChatGPTProvider: HelperPlanProviding {
    private let files: any HelperFileIO, secure: HelperMacKeyStore, auth: any HelperAuthTransport
    private let now: @Sendable () -> Int64
    private let listener: @Sendable () throws -> HelperMacLoopback
    private var callback: HelperMacLoopback?, attempt: Task<Void, Never>?, refreshTask: Task<Data, Error>?
    private var failedUnreadable = false
    private var signedOut = false
    private var sessionEpoch = 0
    private var attemptEpoch = 0
    private var observer: (@Sendable (HelperSignInPhase, URL?, Bool) -> Void)?
    private var changed: (@Sendable () async -> Void)?
    private(set) var signIn: HelperSignInPhase = .idle
    private(set) var signInURL: URL?
    private(set) var planNoticePending = false
    private let metaName = "chatgpt-meta.json"
    private let authorityStore: HelperStore?
    init(
        files: any HelperFileIO, secure: HelperMacKeyStore, auth: any HelperAuthTransport = HelperRestrictedAuthHTTP(),
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        listener: @escaping @Sendable () throws -> HelperMacLoopback = { try HelperMacLoopback() },
        authorityStore: HelperStore? = nil
    ) {
        self.files = files
        self.secure = secure
        self.auth = auth
        self.now = now
        self.listener = listener
        self.authorityStore = authorityStore
    }
    func setObserver(
        _ observer: @escaping @Sendable (HelperSignInPhase, URL?, Bool) -> Void,
        changed: @escaping @Sendable () async -> Void
    ) async {
        self.observer = observer
        self.changed = changed
        _ = await status()
        notify()
    }
    private func notify() { observer?(signIn, signInURL, planNoticePending) }
    private func meta() -> [String: Any] {
        guard let bytes = try? files.read(metaName),
            let value = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
        else { return [:] }
        return value
    }
    private func write(_ value: [String: Any]) throws {
        try files.replace(JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), at: metaName)
    }
    private func token() async throws -> [String: Any]? {
        guard let text = try await secure.readValue(), let data = text.data(using: .utf8) else { return nil }
        guard let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw HelperSignInFailure.storeError
        }
        return value
    }
    private func saveToken(_ value: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else { throw HelperSignInFailure.storeError }
        try await secure.save(text, checkedAtUtcMs: nil, modelCount: nil)
    }
    private func hostID() throws -> String {
        var value = meta()
        if let id = value["hostID"] as? String { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        value["hostID"] = id
        try write(value)
        return id
    }
    func registration() -> [String: String]? {
        let value = meta()
        guard !signedOut, value["signedOut"] as? Bool != true,
            let id = value["clientID"] as? String, let email = value["email"] as? String, !email.isEmpty,
            let sub = value["sub"] as? String
        else { return nil }
        return ["clientID": id, "email": email, "sub": sub]
    }
    func learnPeerRegistration(_ value: [String: String]?) throws {
        if let value {
            guard let id = value["clientID"], id.hasPrefix("oaiapp_"), id.count <= 256,
                let email = value["email"], email.count <= 320, let sub = value["sub"], !sub.isEmpty, sub.count <= 512
            else { throw HelperSignInFailure.invalidClient }
        }
        var current = meta()
        let shared = ["sharedClientID": value?["clientID"], "sharedEmail": value?["email"], "sharedSub": value?["sub"]]
        guard shared.contains(where: { current[$0.key] as? String != $0.value }) else { return }
        for (key, text) in shared { current[key] = text }
        try write(current)
    }
    func status() async -> HelperPlanStatus {
        let value = meta()
        planNoticePending =
            (value["everSignedIn"] as? Bool ?? false) && !(value["noticeAcknowledged"] as? Bool ?? false)
        if signedOut || value["signedOut"] as? Bool == true {
            return .init(state: failedUnreadable ? .signInRequired : .signedOut)
        }
        do {
            guard try await token() != nil else {
                return .init(
                    state: (failedUnreadable || (value["signInRequired"] as? Bool == true))
                        ? .signInRequired : .signedOut)
            }
            return .init(
                state: (value["scopeMissing"] as? Bool ?? false) ? .scopeMissing : .signedIn,
                email: value["email"] as? String)
        } catch {
            return .init(
                state: (failedUnreadable || (value["signInRequired"] as? Bool == true)) ? .signInRequired : .signedOut)
        }
    }
    func authorizationHeader() async throws -> String {
        guard !signedOut && meta()["signedOut"] as? Bool != true else { throw HelperError.planSignInRequired }
        let epoch = sessionEpoch
        guard let first = try await token() else { throw HelperError.planSignInRequired }
        if meta()["scopeMissing"] as? Bool == true { throw HelperError.planScopeMissing }
        let expiry = (first["expiresAtUtcMs"] as? NSNumber)?.int64Value ?? 0
        let current = expiry <= now() + 60_000 ? try await refreshed(first) : first
        guard !signedOut && epoch == sessionEpoch else { throw HelperError.planSignInRequired }
        if meta()["scopeMissing"] as? Bool == true { throw HelperError.planScopeMissing }
        guard let access = current["accessToken"] as? String else { throw HelperError.planSignInRequired }
        return "Bearer " + access
    }
    func unauthorized() async -> Bool {
        guard !signedOut && meta()["signedOut"] as? Bool != true else { return false }
        do {
            guard let current = try await token() else { return false }
            _ = try await refreshed(current)
            return true
        } catch { return false }
    }
    private func refreshed(_ old: [String: Any]) async throws -> [String: Any] {
        if let refreshTask { return try Self.object(try await refreshTask.value) }
        guard let stored = try await token() else { throw HelperError.planSignInRequired }
        if stored["refreshToken"] as? String != old["refreshToken"] as? String { return stored }
        if let refreshTask { return try Self.object(try await refreshTask.value) }
        let oldData = try JSONSerialization.data(withJSONObject: old, options: [.sortedKeys])
        let epoch = sessionEpoch
        let task = Task { try await self.refresh(oldData, epoch: epoch) }
        refreshTask = task
        defer { refreshTask = nil }
        return try Self.object(try await task.value)
    }
    private func refresh(_ oldData: Data, epoch: Int) async throws -> Data {
        let old = try Self.object(oldData)
        guard let clientID = meta()["clientID"] as? String, let refresh = old["refreshToken"] as? String else {
            throw HelperError.planSignInRequired
        }
        let response: HelperAuthResponse
        do {
            response = try await auth.request(
                .init(
                    url: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!, method: "POST",
                    purpose: .token,
                    form: [
                        "grant_type": "refresh_token", "client_id": clientID, "refresh_token": refresh,
                        "resource": "https://api.openai.com/v1",
                    ]))
        } catch let error as HelperSignInFailure {
            throw error == .offline ? HelperError.offline : HelperError.serverUnavailable
        } catch { throw HelperError.serverUnavailable }
        if response.status != 200 {
            let code = Self.errorCode(response)
            if [
                "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                "refresh_token_invalidated", "refresh_token_reused",
            ].contains(code) {
                try await secure.delete()
                var meta = meta()
                meta["signInRequired"] = true
                try write(meta)
                failedUnreadable = true
                await changed?()
                throw HelperError.planSignInRequired
            }
            throw code == "invalid_client" ? HelperError.planAuthorizationInvalid : HelperError.serverUnavailable
        }
        let body = try Self.object(response.body)
        guard sessionEpoch == epoch else { throw HelperError.planSignInRequired }
        guard let access = body["access_token"] as? String, let rotated = body["refresh_token"] as? String,
            let seconds = (body["expires_in"] as? NSNumber)?.int64Value
        else { throw HelperError.serverUnavailable }
        let fresh: [String: Any] = [
            "accessToken": access, "refreshToken": rotated, "expiresAtUtcMs": now() + seconds * 1000,
        ]
        try await saveToken(fresh)
        var value = meta()
        value["scopeMissing"] = !(body["scope"] as? String ?? "").split(separator: " ").contains(
            "chatgpt.tokens.use.direct")
        try write(value)
        await changed?()
        return try JSONSerialization.data(withJSONObject: fresh, options: [.sortedKeys])
    }
    private static func object(_ data: Data) throws -> [String: Any] {
        guard let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw HelperSignInFailure.serverUnavailable
        }
        return value
    }
    static func errorCode(_ response: HelperAuthResponse) -> String {
        let value = (try? HelperJSON.decodeProvider(response.body)) ?? .null
        return value["error"].string ?? value["error"]["code"].string ?? ""
    }
    private static func failure(_ response: HelperAuthResponse) -> HelperSignInFailure {
        switch errorCode(response) {
        case "invalid_grant": return .invalidGrant
        case "invalid_client": return .invalidClient
        default: return .serverUnavailable
        }
    }
    private func discover() async throws -> [String: Any] {
        let response = try await auth.request(
            .init(
                url: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!, method: "GET",
                purpose: .discovery))
        guard response.status == 200 else { throw Self.failure(response) }
        return try Self.object(response.body)
    }
    private static func randomURL() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return UUID().uuidString.lowercased()
        }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
            of: "/", with: "_"
        ).replacingOccurrences(of: "=", with: "")
    }
    func signInWithChatGPT() async throws -> URL { try await begin(forceDynamic: false, cancelCurrent: true) }
    private func begin(forceDynamic: Bool, cancelCurrent: Bool) async throws -> URL {
        if cancelCurrent {
            let previous = attempt
            cancelSignIn()
            await previous?.value
        }
        let host = try hostID()
        var value = meta()
        if value["signedOut"] as? Bool == true {
            for key in ["clientID", "sub", "email"] { value.removeValue(forKey: key) }
        }
        let saved = (value["clientID"] as? String) ?? (value["pendingClientID"] as? String)
        let shared = (!forceDynamic && saved == nil) ? value["sharedClientID"] as? String : nil
        let clientID = forceDynamic ? "dynamic_agent_client" : saved ?? shared ?? "dynamic_agent_client"
        let expectedSub = shared != nil ? value["sharedSub"] as? String : (saved != nil ? value["sub"] as? String : nil)
        let loginHint =
            shared != nil ? value["sharedEmail"] as? String : (saved != nil ? value["email"] as? String : nil)
        let callback = try listener()
        self.callback = callback
        let state = Self.randomURL()
        let nonce = Self.randomURL()
        let verifier = Self.randomURL()
        var components = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        var items = [
            URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "ext_agent_host_id", value: host),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: callback.redirectURI),
            URLQueryItem(
                name: "scope", value: "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"),
            URLQueryItem(name: "resource", value: "https://api.openai.com/v1"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce), URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: HelperMacOIDC.challenge(verifier)),
        ]
        if clientID == "dynamic_agent_client" { items.append(URLQueryItem(name: "agent_name_hint", value: "Doppel")) }
        if let loginHint { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        components.queryItems = items
        let url = components.url!
        signInURL = url
        signIn = .waiting(expiresAt: callback.expiresAt)
        notify()
        let epoch = attemptEpoch
        attempt = Task { [weak self] in
            await self?.complete(
                callback: callback, state: state, nonce: nonce, verifier: verifier, clientID: clientID,
                expectedSub: expectedSub, usingShared: shared != nil, restarted: !cancelCurrent, epoch: epoch)
        }
        return url
    }
    private func complete(
        callback: HelperMacLoopback, state: String, nonce: String, verifier: String, clientID: String,
        expectedSub: String?, usingShared: Bool, restarted: Bool, epoch: Int
    ) async {
        do {
            let result = try await callback.awaitCallback(state: state)
            guard epoch == attemptEpoch else { return }
            signIn = .finishing
            notify()
            if result["error"] == "access_denied" { throw HelperSignInFailure.denied }
            let issued: String
            if clientID == "dynamic_agent_client" {
                guard let value = result["client_id"], !value.isEmpty, value != clientID else {
                    throw HelperSignInFailure.invalidClient
                }
                issued = value
            } else {
                if let value = result["client_id"], value != clientID { throw HelperSignInFailure.invalidClient }
                issued = clientID
            }
            guard let code = result["code"] else { throw HelperSignInFailure.serverUnavailable }
            var pending = meta()
            pending["pendingClientID"] = issued
            try write(pending)
            let exchanged = try await auth.request(
                .init(
                    url: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!, method: "POST",
                    purpose: .token,
                    form: [
                        "grant_type": "authorization_code", "client_id": issued, "code": code,
                        "code_verifier": verifier,
                        "redirect_uri": callback.redirectURI, "resource": "https://api.openai.com/v1",
                    ]))
            guard exchanged.status == 200 else { throw Self.failure(exchanged) }
            let body = try Self.object(exchanged.body)
            let discovery = try await discover()
            let jwksURL = try HelperMacOIDC.endpoint(discovery, name: "jwks_uri")
            let jwks = try await auth.request(
                .init(url: jwksURL, method: "GET", purpose: .jwks, discovered: [jwksURL.absoluteString]))
            guard epoch == attemptEpoch else { return }
            guard jwks.status == 200, let idToken = body["id_token"] as? String else {
                throw HelperSignInFailure.idTokenInvalid
            }
            let identity = try HelperMacOIDC.verify(
                idToken, discovery: discovery, jwks: Self.object(jwks.body), clientID: issued, nonce: nonce,
                nowMs: now())
            if let expectedSub, expectedSub != identity.0 {
                throw usingShared ? HelperSignInFailure.invalidClient : HelperSignInFailure.idTokenInvalid
            }
            guard let access = body["access_token"] as? String, let refresh = body["refresh_token"] as? String,
                let seconds = (body["expires_in"] as? NSNumber)?.int64Value
            else { throw HelperSignInFailure.storeError }
            let oldSubject = meta()["sub"] as? String
            try await authorityStore?.authorityEvent(
                oldSubject != nil && oldSubject != identity.0 ? .accountChange : .signIn)
            guard epoch == attemptEpoch else { return }
            try await saveToken([
                "accessToken": access, "refreshToken": refresh, "expiresAtUtcMs": now() + seconds * 1000,
            ])
            guard epoch == attemptEpoch else { return }
            var value = meta()
            value["clientID"] = issued
            value["sub"] = identity.0
            value["email"] = identity.1 ?? ""
            value["scopeMissing"] = !(body["scope"] as? String ?? "").split(separator: " ").contains(
                "chatgpt.tokens.use.direct")
            value["everSignedIn"] = true
            value["signInRequired"] = false
            value["signedOut"] = false
            value.removeValue(forKey: "pendingClientID")
            try write(value)
            planNoticePending = !(value["noticeAcknowledged"] as? Bool ?? false)
            sessionEpoch += 1
            signedOut = false
            failedUnreadable = false
            signIn = .idle
            signInURL = nil
            notify()
            await changed?()
        } catch let failure as HelperSignInFailure {
            guard epoch == attemptEpoch else { return }
            if failure == .invalidClient, clientID != "dynamic_agent_client" {
                var pending = meta()
                pending.removeValue(forKey: "pendingClientID")
                try? write(pending)
                do {
                    _ = try await begin(forceDynamic: true, cancelCurrent: false)
                    return
                } catch { signIn = .failed(.storeError) }
            } else if failure == .invalidGrant, !restarted {
                do {
                    _ = try await begin(forceDynamic: false, cancelCurrent: false)
                    return
                } catch { signIn = .failed(.storeError) }
            } else {
                signIn = .failed(failure)
            }
            signInURL = nil
            notify()
            await changed?()
        } catch {
            guard epoch == attemptEpoch else { return }
            signIn = .failed(.serverUnavailable)
            signInURL = nil
            notify()
            await changed?()
        }
    }
    func cancelSignIn() {
        attemptEpoch += 1
        callback?.cancel()
        attempt?.cancel()
        callback = nil
        attempt = nil
        signInURL = nil
        switch signIn {
        case .waiting, .finishing: signIn = .failed(.cancelled)
        default: break
        }
        notify()
    }
    func signOutChatGPT() async -> HelperSignOutResult {
        let pendingAttempt = attempt
        cancelSignIn()
        sessionEpoch += 1
        signedOut = true
        await pendingAttempt?.value
        if let refreshTask {
            refreshTask.cancel()
            _ = try? await refreshTask.value
        }
        var confirmed = false
        do {
            let current = try await token()
            confirmed = current == nil
            if let refresh = current?["refreshToken"] as? String, let clientID = meta()["clientID"] as? String {
                let discovery = try await discover()
                let endpoint = try HelperMacOIDC.endpoint(discovery, name: "revocation_endpoint")
                let response = try await auth.request(
                    .init(
                        url: endpoint, method: "POST", purpose: .revocation,
                        form: ["token": refresh, "token_type_hint": "refresh_token", "client_id": clientID],
                        discovered: [endpoint.absoluteString]))
                confirmed = response.status == 200
            }
        } catch {}
        let deleted = (try? await secure.delete()) != nil
        var meta = meta()
        meta["signInRequired"] = false
        meta["signedOut"] = true
        meta.removeValue(forKey: "pendingClientID")
        let remembered = (try? write(meta)) != nil
        failedUnreadable = false
        signIn = .idle
        notify()
        await changed?()
        return confirmed && deleted && remembered ? .revoked : .unconfirmed
    }
    func acknowledgePlanNotice() throws {
        var value = meta()
        value["noticeAcknowledged"] = true
        try write(value)
        planNoticePending = false
        notify()
    }
}
