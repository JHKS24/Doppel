import Foundation

public enum V2RecordPayload {
    public static func decode(_ bytes: Data, kind: V2RecordKind) throws -> (any V2Wire)? {
        switch kind {
        case .ready: return try V2JSON.decode(V2Ready.self, from: bytes)
        case .readyAck: return try V2JSON.decode(V2ReadyAck.self, from: bytes)
        case .ping: return try V2JSON.decode(V2Ping.self, from: bytes)
        case .pong: return try V2JSON.decode(V2Pong.self, from: bytes)
        case .productRequest: return try V2JSON.decode(V2ProductRequest.self, from: bytes)
        case .productReply: return try V2JSON.decode(V2ProductReply.self, from: bytes)
        case .snapshot: return try V2JSON.decode(V2Snapshot.self, from: bytes)
        case .event: return try V2JSON.decode(V2Event.self, from: bytes)
        case .diagnostic: return try V2JSON.decode(V2Diagnostic.self, from: bytes)
        case .rekey: return try V2JSON.decode(V2Rekey.self, from: bytes)
        case .close: return try V2JSON.decode(V2SessionClose.self, from: bytes)
        case .error:
            guard bytes.count <= 1_024 else { throw V2Error.size }
            return try V2JSON.decode(V2Failure.self, from: bytes)
        case .bulk:
            _ = try V2BulkHeader.decodeRecord(bytes)
            return nil
        case .screenData:
            guard (1...V2JSON.maximumBytes).contains(bytes.count) else { throw V2Error.size }
            return nil
        case .transferControl:
            let header = try V2JSON.decode(V2TypeHeader.self, from: bytes)
            switch header.type {
            case "transferOffer": return try V2JSON.decode(V2TransferOffer.self, from: bytes)
            case "transferStatusRequest": return try V2JSON.decode(V2TransferStatusRequest.self, from: bytes)
            case "transferStatus": return try V2JSON.decode(V2TransferStatus.self, from: bytes)
            case "transferAck": return try V2JSON.decode(V2TransferAck.self, from: bytes)
            case "transferResume": return try V2JSON.decode(V2TransferResume.self, from: bytes)
            case "transferCancel": return try V2JSON.decode(V2TransferCancel.self, from: bytes)
            case "transferCommit": return try V2JSON.decode(V2TransferCommit.self, from: bytes)
            default: throw V2Error.invalid
            }
        case .peerSignal, .screenControl:
            _ = try V2JSON.decode(V2ObjectPayload.self, from: bytes)
            return nil
        case .macControlRequest, .macControlReply:
            _ = try MacControlV2Adapter.envelope(bytes, kind: kind)
            return nil
        case .screenSignal:
            _ = try RealtimeScreenSignal.envelope(bytes)
            return nil
        }
    }
}

private struct V2TypeHeader: V2Wire {
    let type: String
    func validate() throws {}
}
private struct V2ObjectPayload: V2Wire {
    let values: [String: V2JSONValue]
    init(from decoder: Decoder) throws {
        values = try decoder.singleValueContainer().decode([String: V2JSONValue].self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(values)
    }
    func validate() throws { try v2Require(values.count <= 256) }
}
