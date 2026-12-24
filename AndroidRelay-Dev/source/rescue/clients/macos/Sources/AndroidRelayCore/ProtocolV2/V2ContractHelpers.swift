import CryptoKit
import Foundation

public enum V2ObservationDecision: Equatable, Sendable { case ignoreEpoch, ignoreSequence, applyFresh, applyStale }
public struct V2ObservationGate: Sendable {
    private var sourceEpoch: String?
    private var sequences: [V2Domain: Int64] = [:]
    public init() {}
    public mutating func bindAuthenticatedEpoch(_ epoch: String) throws {
        try v2Require(epoch.count == 32 && (try? V2Bytes.unhex(epoch).count) == 16)
        if sourceEpoch != epoch {
            sourceEpoch = epoch
            sequences.removeAll()
        }
    }
    public mutating func consider(
        _ observation: V2Observation, elapsedSinceReceiptMs: Int64 = 0, freshnessLimitMs: Int64 = 5_000
    ) throws -> V2ObservationDecision {
        try observation.validate()
        guard observation.sourceEpoch == sourceEpoch else { return .ignoreEpoch }
        guard let sequence = Int64(observation.sequence), sequence > (sequences[observation.domain] ?? -1) else {
            return .ignoreSequence
        }
        try v2Require(elapsedSinceReceiptMs >= 0 && freshnessLimitMs >= 0)
        sequences[observation.domain] = sequence
        let (age, overflow) = observation.ageAtSendMs.addingReportingOverflow(elapsedSinceReceiptMs)
        return observation.delivery == .live && !overflow && age <= freshnessLimitMs ? .applyFresh : .applyStale
    }
}

public enum V2Paging {
    public static let maximumResultBytes = 720_896
    public static func encode(_ page: V2Page, budgetBytes: Int = maximumResultBytes) throws -> Data {
        try v2Require((4_096...maximumResultBytes).contains(budgetBytes))
        let bytes = try V2JSON.encode(page)
        guard bytes.count <= budgetBytes else { throw V2Error.size }
        return bytes
    }
}

public struct V2BulkHeader: Equatable, Sendable {
    public static let byteCount = 64
    public static let maximumChunkBytes = 32_768
    public let transferID: String
    public let offset: UInt64
    public let length: UInt32
    public let sha256: Data
    public init(transferID: String, offset: UInt64, length: UInt32, sha256: Data) throws {
        try v2Require(
            transferID == transferID.lowercased() && UUID(uuidString: transferID) != nil && transferID.count == 36)
        try v2Require(
            (1...32_768).contains(length) && offset <= UInt64(Int64.max) - UInt64(length) && sha256.count == 32)
        self.transferID = transferID
        self.offset = offset
        self.length = length
        self.sha256 = sha256
    }
    public func encodeHeader() throws -> Data {
        try Data([65, 82, 66, 50]) + V2Bytes.uuid(transferID) + V2Bytes.be(offset, count: 8)
            + V2Bytes.be(UInt64(length), count: 4) + sha256
    }
    public func encodeRecord(payload: Data) throws -> Data {
        try v2Require(payload.count == Int(length) && Data(SHA256.hash(data: payload)) == sha256)
        return try encodeHeader() + payload
    }
    public static func decodeRecord(_ data: Data) throws -> (V2BulkHeader, Data) {
        guard (65...32_832).contains(data.count) else { throw V2Error.invalid }
        let b = [UInt8](data)
        try v2Require(b.prefix(4).elementsEqual([65, 82, 66, 50]))
        let raw = V2Bytes.hex(Data(b[4..<20]))
        let cuts = [0, 8, 12, 16, 20, 32]
        let c = Array(raw)
        let id = (0..<5).map { String(c[cuts[$0]..<cuts[$0 + 1]]) }.joined(separator: "-")
        let header = try V2BulkHeader(
            transferID: id, offset: V2Bytes.uint(b, 20, 8), length: UInt32(V2Bytes.uint(b, 28, 4)),
            sha256: Data(b[32..<64]))
        let payload = Data(b.dropFirst(64))
        try v2Require(payload.count == Int(header.length) && Data(SHA256.hash(data: payload)) == header.sha256)
        return (header, payload)
    }
}

public enum V2LegacyDisposition: Equatable, Sendable {
    case allowWithUpdatePrompt, updateRequiredForLocalRoute, refuseDowngrade
}
public enum V2Compatibility {
    public static func legacyDisposition(hasSpokenV2: Bool, route: V2Transport) -> V2LegacyDisposition {
        if hasSpokenV2 { return .refuseDowngrade }
        return route == .local ? .updateRequiredForLocalRoute : .allowWithUpdatePrompt
    }
}

public protocol V2DeviceCleanupParticipant: Sendable {
    var owner: V2CleanupOwner { get }
    func quiesce(_ request: V2CleanupRequest) async throws
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt
}
public protocol V2DeviceCleanupRegistration: Sendable {
    func register(_ participant: any V2DeviceCleanupParticipant) async throws
    func removeDevice(_ request: V2CleanupRequest) async -> [V2CleanupReceipt]
}

public enum V2HandshakeFrame {
    public static func encode<T: V2Wire>(_ message: T) throws -> Data {
        let json = try V2JSON.encode(message)
        guard message is V2Hello || message is V2Finished, json.count <= 8_192 else { throw V2Error.invalid }
        return Data([65, 82, 72, 50]) + V2Bytes.be(UInt64(json.count), count: 4) + json
    }
    public static func payload(_ frame: Data) throws -> Data {
        let b = [UInt8](frame)
        guard (10...8_200).contains(b.count), b.prefix(4).elementsEqual([65, 82, 72, 50]),
            V2Bytes.uint(b, 4, 4) == UInt64(b.count - 8)
        else { throw V2Error.invalid }
        return Data(b.dropFirst(8))
    }
}

public enum V2PairingIdentity {
    public static func fromLegacy(psk: Data, channelID: String) throws -> String {
        try v2Require(
            psk.count == 32 && (16...128).contains(channelID.utf8.count)
                && channelID.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == channelID
                    .startIndex..<channelID.endIndex
        )
        let tag = HMAC<SHA256>.authenticationCode(
            for: Data("AndroidRelay/v2/pairing-id\0".utf8) + Data(channelID.utf8), using: SymmetricKey(data: psk))
        let text = Array(V2Bytes.hex(Data(tag.prefix(16))))
        let cuts = [0, 8, 12, 16, 20, 32]
        return (0..<5).map { String(text[cuts[$0]..<cuts[$0 + 1]]) }.joined(separator: "-")
    }
}

public final class V2ObservationPublisher: @unchecked Sendable {
    private let lock = NSLock()
    public let sourceEpoch: String
    private var sequences: [V2Domain: Int64] = [:]
    public init() throws { sourceEpoch = V2Bytes.hex(try V2KeySchedule.freshNonce().prefix(16)) }
    public func observe(domain: V2Domain, observedAtMs: Int64, observedElapsedMs: Int64, callGeneration: String? = nil)
        throws -> V2Observation
    {
        try lock.withLock {
            let previous = sequences[domain] ?? -1
            guard previous < Int64.max else { throw V2Error.sourceChanged }
            let result = try V2Observation(
                sourceEpoch: sourceEpoch, domain: domain, sequence: String(previous + 1),
                observedAtMs: observedAtMs, observedElapsedMs: observedElapsedMs, ageAtSendMs: 0, delivery: .live,
                callGeneration: callGeneration)
            sequences[domain] = previous + 1
            return result
        }
    }
    public func delivery(_ observation: V2Observation, elapsedMs: Int64, cached: Bool) throws -> V2Observation {
        guard observation.sourceEpoch == sourceEpoch, elapsedMs >= observation.observedElapsedMs,
            elapsedMs - observation.observedElapsedMs <= 604_800_000
        else { throw V2Error.expired }
        return try V2Observation(
            sourceEpoch: observation.sourceEpoch, domain: observation.domain, sequence: observation.sequence,
            observedAtMs: observation.observedAtMs, observedElapsedMs: observation.observedElapsedMs,
            ageAtSendMs: elapsedMs - observation.observedElapsedMs, delivery: cached ? .cache : .live,
            callGeneration: observation.callGeneration)
    }
}

extension V2Paging {
    public static func decode(_ bytes: Data, budgetBytes: Int = maximumResultBytes) throws -> V2Page {
        try v2Require((4_096...maximumResultBytes).contains(budgetBytes))
        guard bytes.count <= budgetBytes else { throw V2Error.size }
        return try V2JSON.decode(V2Page.self, from: bytes)
    }
    public static func encodeReply(_ page: V2Page, budgetBytes: Int = maximumResultBytes) throws -> Data {
        let bytes = try encode(page, budgetBytes: budgetBytes)
        let result = try JSONDecoder().decode([String: V2JSONValue].self, from: bytes)
        return try V2JSON.encode(V2ProductReply(requestID: page.requestID, ok: true, result: result))
    }
}
