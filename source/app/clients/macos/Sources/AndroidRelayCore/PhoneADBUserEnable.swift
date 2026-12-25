import Foundation

public enum PhoneADBUserEnable {
    public static let capability = "adbUserEnableV1"
    public static let action = "adbUserEnable"
    public enum Feature: String, CaseIterable, Sendable { case screenCover, mirroring }
    public static let parameters = parameters(for: .screenCover)
    public static func parameters(for feature: Feature) -> [String: String] {
        ["feature": feature.rawValue, "userInitiated": "true"]
    }
    public enum Reason: String, Codable, CaseIterable, Sendable {
        case phoneNotTrusted, phoneHeld, featureDisabled, wirelessDebuggingOff
        case wifiOff, phoneLocked, settingsPermissionRequired, authorityChanged, unavailable, appInUse
    }
    public struct Reply: Codable, Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable { case enabled, alreadyEnabled, alreadyRequested, blocked }
        public let outcome: Outcome
        public let wirelessEnabled: Bool
        public let reason: String?
        public var failureReason: Reason? { wirelessEnabled ? nil : reason.flatMap(Reason.init(rawValue:)) }
    }
    public enum Failure: Error {
        case blocked(String)
        public var knownReason: Reason? {
            switch self {
            case .blocked(let value): Reason(rawValue: value)
            }
        }
    }
}
