import Foundation

public actor RelaySnapshotDecoder {
    public struct Value: Sendable {
        public var status: ProductStatus?
        public var notifications: AndroidNotificationSnapshotResponse?
        public var threads: AndroidMessageThreadResponse?
        public var calls: AndroidCallHistoryResponse?
        public var callState: ProductCallState?
        public var revision: String?
    }
    private struct Snapshot<T: Decodable & Sendable>: Decodable, Sendable {
        let value: T
        let revision: String?
        enum Keys: String, CodingKey { case relayRevision }
        init(from decoder: Decoder) throws {
            value = try T(from: decoder)
            revision = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .relayRevision)
        }
    }
    public init() {}
    public func decode(_ envelope: RelayEnvelope) throws -> Value {
        guard envelope.payload.count <= 1_048_576 else { throw V2Error.size }
        var result = Value()
        let decoder = JSONDecoder()
        switch envelope.kind {
        case .productStatus:
            let item = try decoder.decode(Snapshot<ProductStatus>.self, from: envelope.payload)
            result.status = item.value
            result.revision = item.revision
        case .notificationSnapshot:
            let item = try decoder.decode(Snapshot<AndroidNotificationSnapshotResponse>.self, from: envelope.payload)
            result.notifications = item.value
            result.revision = item.revision
        case .messageThreads:
            let item = try decoder.decode(Snapshot<AndroidMessageThreadResponse>.self, from: envelope.payload)
            result.threads = item.value
            result.revision = item.revision
        case .callHistory:
            let item = try decoder.decode(Snapshot<AndroidCallHistoryResponse>.self, from: envelope.payload)
            result.calls = item.value
            result.revision = item.revision
        case .callEvent:
            let item = try decoder.decode(Snapshot<ProductCallState>.self, from: envelope.payload)
            result.callState = item.value
            result.revision = item.revision
        default: break
        }
        if let revision = result.revision,
            revision.utf8.count > 96
                || !revision.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-" || $0 == ":") })
        {
            result.revision = nil
        }
        return result
    }
}
