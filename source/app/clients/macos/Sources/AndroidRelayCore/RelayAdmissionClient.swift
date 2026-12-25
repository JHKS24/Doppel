import CryptoKit
import Foundation

public enum RelayAdmissionError: Error, Sendable, Equatable {
    case relayAuthenticationFailed
    case setupRequired, insecureOrigin, rejected(Int), mismatchedResult, relayUpdateRequired
    case unavailable(RelayEnrollmentUnavailableReason)
}

public struct RelayAdmissionClient: Sendable {
    public typealias Exchange = @Sendable (URLRequest) async throws -> (Data, Int)
    private let exchange: Exchange
    public init(exchange: @escaping Exchange = Self.exchange) { self.exchange = exchange }

    public func supportsAdmission(origin: URL) async throws -> Bool {
        guard origin.scheme == "http", ["127.0.0.1", "::1", "[::1]"].contains(origin.host ?? ""),
            origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
            origin.path.isEmpty || origin.path == "/"
        else { throw RelayAdmissionError.insecureOrigin }
        let request = URLRequest(url: origin.appending(path: "health"), timeoutInterval: 2)
        let (bytes, status) = try await exchange(request)
        if status == 200, bytes == Data("ok".utf8) { return false }
        struct Health: Decodable {
            let status: String
            let relayTransportVersions: [Int]?
            let admissionAuthentication: String?
        }
        guard status == 200, bytes.count <= 1024,
            let health = try? JSONDecoder().decode(Health.self, from: bytes), health.status == "ok"
        else { throw RelayAdmissionError.unavailable(.invalidRelayResponse) }
        return health.relayTransportVersions?.contains(2) == true && health.admissionAuthentication == "hmac-sha256-v1"
    }

    public static func enrollment(_ configuration: RelayConnectionConfiguration) throws -> V2Enrollment {
        guard !configuration.localOnly else { throw RelayConfigurationError.invalidServerURL }
        return try V2Enrollment(
            channelID: configuration.channelID,
            bearerSHA256: SHA256.hash(data: Data(configuration.authorizationToken.utf8)).map {
                String(format: "%02x", $0)
            }.joined(),
            generation: 1, operation: .create)
    }
    public static func revocation(_ configuration: RelayConnectionConfiguration, currentGeneration: Int64) throws
        -> V2Enrollment
    {
        guard (1..<9_007_199_254_740_991).contains(currentGeneration) else { throw V2Error.invalid }
        let existing = try enrollment(configuration)
        return try V2Enrollment(
            channelID: existing.channelID, bearerSHA256: existing.bearerSHA256,
            generation: currentGeneration + 1, operation: .revoke)
    }
    public func revoke(
        _ configuration: RelayConnectionConfiguration, currentGeneration: Int64,
        origin: URL, admissionKey: Data
    ) async throws {
        let operation = try Self.revocation(configuration, currentGeneration: currentGeneration)
        do { _ = try await submit(operation, origin: origin, admissionKey: admissionKey, timeoutInterval: 2) } catch let
            error as URLError where [.networkConnectionLost, .timedOut, .cannotConnectToHost].contains(error.code)
        {
            try Task.checkCancellation()
            _ = try await submit(operation, origin: origin, admissionKey: admissionKey, timeoutInterval: 2)
        }
    }
    public static func migration(_ devices: PairedDevices) throws -> Data {
        let removing = Set(devices.devices.filter { $0.cleanupPending == true }.map(\.id))
        let saved = devices.devices + (devices.pendingProvisioning ?? [])
        let records = try saved.filter { !removing.contains($0.id) && !$0.configuration.localOnly }
            .map { try enrollment($0.configuration) }
        guard records.count <= 256, Set(records.map(\.channelID)).count == records.count else { throw V2Error.invalid }
        return try JSONEncoder().encode(records)
    }
    public func submit(
        _ enrollment: V2Enrollment, origin: URL, admissionKey: Data,
        timeoutInterval: TimeInterval = 10
    ) async throws -> V2EnrollmentResult {
        do {
            return try await submitOnce(
                enrollment, origin: origin, admissionKey: admissionKey, timeoutInterval: timeoutInterval)
        } catch RelayAdmissionError.rejected(401) {
            try Task.checkCancellation()
            return try await submitOnce(
                enrollment, origin: origin, admissionKey: admissionKey, timeoutInterval: timeoutInterval)
        }
    }
    private func submitOnce(
        _ enrollment: V2Enrollment, origin: URL, admissionKey: Data,
        timeoutInterval: TimeInterval
    ) async throws -> V2EnrollmentResult {
        let boot = try await authenticate(origin: origin, admissionKey: admissionKey, timeoutInterval: timeoutInterval)
        var request = URLRequest(url: origin.appending(path: "v2/channels"), timeoutInterval: timeoutInterval)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try V2JSON.encode(enrollment)
        guard request.httpBody!.count <= 2048 else { throw V2Error.size }
        let nonce = RelayAdmissionProof.nonce()
        let time = String(Int64(Date().timeIntervalSince1970))
        let proof = RelayAdmissionProof.mac(
            RelayAdmissionProof.requestInput(body: request.httpBody!, time: time, nonce: nonce, boot: boot),
            key: admissionKey)
        request.setValue(
            "\(RelayAdmissionProof.scheme) \(time):\(nonce):\(boot):\(proof)", forHTTPHeaderField: "Authorization")
        let (bytes, status) = try await exchange(request)
        guard (200...299).contains(status) else { throw RelayAdmissionError.rejected(status) }
        guard bytes.count <= 1024 else { throw V2Error.size }
        struct Receipt: Decodable {
            let payload: String
            let mac: String
        }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes),
            let payload = RelayAdmissionProof.decode(receipt.payload),
            RelayAdmissionProof.verify(
                receipt.mac, input: RelayAdmissionProof.responseInput(requestMAC: proof, status: status, body: payload),
                key: admissionKey)
        else { throw RelayAdmissionError.relayAuthenticationFailed }
        let result = try V2JSON.decode(V2EnrollmentResult.self, from: payload)
        guard result.channelID == enrollment.channelID, result.generation == enrollment.generation,
            result.state == (enrollment.operation == .revoke ? .revoked : .enrolled)
        else {
            throw RelayAdmissionError.mismatchedResult
        }
        return result
    }
    @discardableResult public func authenticate(
        origin: URL, admissionKey: Data,
        timeoutInterval: TimeInterval = 2
    ) async throws -> String {
        let loopback = ["127.0.0.1", "::1", "[::1]"].contains(origin.host ?? "")
        guard origin.scheme == "https" || (origin.scheme == "http" && loopback),
            origin.host != nil, origin.user == nil, origin.password == nil,
            origin.query == nil, origin.fragment == nil, origin.path.isEmpty || origin.path == "/"
        else {
            throw RelayAdmissionError.insecureOrigin
        }
        guard admissionKey.count == 32 else { throw RelayAdmissionError.setupRequired }
        let nonce = RelayAdmissionProof.nonce()
        var request = URLRequest(url: origin.appending(path: "v2/admission"), timeoutInterval: timeoutInterval)
        request.setValue(nonce, forHTTPHeaderField: "X-Relay-Admission-Nonce")
        let (bytes, status) = try await exchange(request)
        guard status == 200, bytes.count <= 1024 else { throw RelayAdmissionError.relayAuthenticationFailed }
        struct Challenge: Decodable {
            let serverNonce: String
            let mac: String
        }
        guard let challenge = try? JSONDecoder().decode(Challenge.self, from: bytes),
            challenge.serverNonce.count == 43, RelayAdmissionProof.decode(challenge.serverNonce)?.count == 32,
            RelayAdmissionProof.verify(
                challenge.mac, input: RelayAdmissionProof.serverInput(nonce: nonce, boot: challenge.serverNonce),
                key: admissionKey)
        else { throw RelayAdmissionError.relayAuthenticationFailed }
        return challenge.serverNonce
    }
    public static func exchange(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForResource = request.timeoutInterval
        let session = URLSession(configuration: configuration, delegate: NoAdmissionRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw V2Error.invalid }
        guard (200...299).contains(response.statusCode) else { return (Data(), response.statusCode) }
        var data = Data()
        for try await byte in stream {
            guard data.count < 1024 else { throw V2Error.size }
            data.append(byte)
        }
        return (data, response.statusCode)
    }
}

private final class NoAdmissionRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
