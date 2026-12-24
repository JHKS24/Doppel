import Foundation

public enum RealtimeScreenSignal {
    public static let capability = "realtimeScreenV1"
    public static let maximumBytes = 131_072

    public static func envelope(_ bytes: Data, sender: V2Role? = nil) throws -> RelayEnvelope {
        guard (1...maximumBytes).contains(bytes.count) else { throw V2Error.size }
        let value = try V2JSON.decode(ScreenEnvelope.self, from: bytes).value
        guard value.kind == .screenSignal, value.replyTo == nil else { throw V2Error.invalid }
        let signal = try value.decodedPayload(as: GoogleScreenMediaSignal.self)
        guard signal.isValid, UUID(uuidString: signal.session) != nil,
            let resource = signal.resourceID, resource.utf8.count == 32,
            resource.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
        else { throw V2Error.invalid }
        if let sender {
            switch signal.type {
            case .offer, .refresh, .bitrate: guard sender == .mac else { throw V2Error.invalid }
            case .answer, .stats, .failed, .bitrateApplied: guard sender == .phone else { throw V2Error.invalid }
            case .candidate, .stop: break
            }
        }
        return value
    }
}

private struct ScreenEnvelope: V2Wire {
    let value: RelayEnvelope
    init(from decoder: Decoder) throws { value = try RelayEnvelope(from: decoder) }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    func validate() throws { guard value.isValid else { throw V2Error.invalid } }
}
