import Foundation

public struct RelayTunnelRecord: Equatable, Sendable {
    public let id: String
    public let sentAtEpochMilliseconds: Int64
    public let tunnelID: String
    public let sequence: UInt64
    public let data: Data

    public init(id: String, sentAtEpochMilliseconds: Int64, tunnelID: String, sequence: UInt64, data: Data) throws {
        func valid(_ value: String, maximum: Int, dot: Bool) -> Bool {
            (1...maximum).contains(value.utf8.count)
                && value.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                        || (dot && $0 == 46)
                }
        }
        guard valid(id, maximum: 128, dot: true), valid(tunnelID, maximum: 64, dot: false),
            sentAtEpochMilliseconds >= 0, sequence <= UInt64(Int64.max),
            (1...RelayTunnelDataPayload.maximumChunkBytes).contains(data.count)
        else { throw RelayWebSocketError.invalidEnvelope }
        self.id = id
        self.sentAtEpochMilliseconds = sentAtEpochMilliseconds
        self.tunnelID = tunnelID
        self.sequence = sequence
        self.data = data
    }
}

public enum RelayTunnelWire {
    public static let format = "tunnel-binary-v1"
    private static let magic: [UInt8] = [0x52, 0x54, 0x44, 0x31]

    public static func encodeRecord(_ value: RelayTunnelRecord) -> Data {
        var bytes = Data(magic)
        bytes.append(V2Bytes.be(UInt64(value.sentAtEpochMilliseconds), count: 8))
        bytes.append(V2Bytes.be(value.sequence, count: 8))
        bytes.append(UInt8(value.id.utf8.count))
        bytes.append(UInt8(value.tunnelID.utf8.count))
        bytes.append(contentsOf: value.id.utf8)
        bytes.append(contentsOf: value.tunnelID.utf8)
        bytes.append(value.data)
        return bytes
    }

    public static func decodeRecord(_ data: Data) throws -> RelayTunnelRecord? {
        guard data.starts(with: magic) else { return nil }
        guard (23...(22 + 128 + 64 + RelayTunnelDataPayload.maximumChunkBytes)).contains(data.count) else {
            throw RelayWebSocketError.invalidEnvelope
        }
        let bytes = [UInt8](data)
        let timestamp = V2Bytes.uint(bytes, 4, 8)
        let sequence = V2Bytes.uint(bytes, 12, 8)
        let idLength = Int(bytes[20])
        let tunnelLength = Int(bytes[21])
        let start = 22 + idLength + tunnelLength
        guard timestamp <= UInt64(Int64.max), start < bytes.count,
            let id = String(bytes: bytes[22..<(22 + idLength)], encoding: .utf8),
            let tunnel = String(bytes: bytes[(22 + idLength)..<start], encoding: .utf8)
        else { throw RelayWebSocketError.invalidEnvelope }
        return try RelayTunnelRecord(
            id: id, sentAtEpochMilliseconds: Int64(timestamp), tunnelID: tunnel,
            sequence: sequence, data: Data(bytes[start...]))
    }

    public static func encode(_ envelope: RelayEnvelope) throws -> Data {
        guard envelope.kind == .tunnelData, envelope.replyTo == nil, envelope.isValid else {
            throw RelayWebSocketError.invalidEnvelope
        }
        let value = try envelope.decodedPayload(as: RelayTunnelDataPayload.self)
        return try encodeRecord(
            RelayTunnelRecord(
                id: envelope.id, sentAtEpochMilliseconds: envelope.sentAtEpochMilliseconds,
                tunnelID: value.tunnelID, sequence: value.sequence, data: value.data))
    }
    public static func decode(_ data: Data) throws -> RelayEnvelope? {
        guard let record = try decodeRecord(data) else { return nil }
        return try envelope(for: record)
    }
    static func envelope(for record: RelayTunnelRecord) throws -> RelayEnvelope {
        try RelayEnvelope(
            id: record.id, sentAtEpochMilliseconds: record.sentAtEpochMilliseconds, kind: .tunnelData,
            payload: RelayTunnelDataPayload(tunnelID: record.tunnelID, sequence: record.sequence, data: record.data))
    }
}
