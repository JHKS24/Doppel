import Foundation

public enum PhoneWirelessAdbRestoreConsent {
    public static let capability = "wirelessAdbRestoreConsentV1"
    public static let stateAction = "wirelessAdbRestoreState"
    public static let setAction = "wirelessAdbRestoreConsent"
    public static func parameters(allowed: Bool) -> [String: String] {
        ["allowed": allowed ? "true" : "false", "userInitiated": "true"]
    }
    public struct State: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Sendable {
            case disabled, nextBoot, pending, blockedThisBoot, wirelessEnabled, unavailable
        }
        public let pairingID: String
        public let allowed: Bool
        public let wirelessEnabled: Bool
        public let status: Status
    }
}
