import Foundation

public enum RelayGoogleControlContract {
    public static let label = "ar-control-v1"
    public static let protocolName = "ar-control-v1"
    public static let maximumFrameBytes = 64 * 1_024
    public static let maximumBufferedBytes: UInt64 = 64 * 1_024

    public static func validGeneration(_ value: String) -> Bool {
        UUID(uuidString: value) != nil && value.utf8.count == 36
    }

    public static func validToken(_ value: String) -> Bool {
        value.utf8.count == 64
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0)
            }
    }

    public static func permits(_ kind: RelayMessageKind) -> Bool {
        [.tunnelOpen, .tunnelData, .tunnelClose, .tunnelStatus].contains(kind)
    }
}

public struct RelayGoogleControlTransport: Sendable {
    public let generation: String
    public let token: String
    private let sendFrame: @Sendable (Data) async -> Bool
    private let failTransport: @Sendable () async -> Void

    public init(
        generation: String,
        token: String,
        sendFrame: @escaping @Sendable (Data) async -> Bool,
        failTransport: @escaping @Sendable () async -> Void
    ) {
        self.generation = generation
        self.token = token
        self.sendFrame = sendFrame
        self.failTransport = failTransport
    }

    public var isValid: Bool {
        RelayGoogleControlContract.validGeneration(generation) && RelayGoogleControlContract.validToken(token)
    }

    public func send(_ frame: Data) async -> Bool {
        guard !frame.isEmpty, frame.count <= RelayGoogleControlContract.maximumFrameBytes else { return false }
        return await sendFrame(frame)
    }

    public func fail() async { await failTransport() }
}
