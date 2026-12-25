import Foundation

public struct BluetoothReconnectPolicy: Equatable, Sendable {
    public private(set) var failures = 0
    public private(set) var attempts = 0
    private var suspendedByUser = false

    public init() {}

    public var isSuspendedByUser: Bool { suspendedByUser }

    public var retrySeconds: Double {
        guard failures > 0 else { return 0 }
        return min(pow(2, Double(failures)), 30)
    }

    public func shouldAttempt(
        enabled: Bool,
        hasSelection: Bool,
        connected: Bool,
        connecting: Bool
    ) -> Bool {
        enabled && hasSelection && !connected && !connecting && !suspendedByUser && failures < 3 && attempts < 3
    }

    public mutating func recordAttempt() { attempts = min(attempts + 1, 3) }

    public mutating func recordFailure() {
        failures = min(failures + 1, 3)
    }

    public mutating func recordSuccess(stableFor seconds: TimeInterval = 0) {
        guard seconds >= 30 else { return }
        failures = 0
        attempts = 0
    }

    public mutating func suspendByUser() {
        suspendedByUser = true
    }

    public mutating func resumeByUser() {
        suspendedByUser = false
        failures = 0
        attempts = 0
    }
}

public enum IncomingCallNotificationRoute: Equatable, Sendable {
    case answer
    case reject
    case open
    case ignore

    public static let answerIdentifier = "ANDROID_RELAY_CALL_ANSWER"
    public static let rejectIdentifier = "ANDROID_RELAY_CALL_REJECT"
    public static let defaultIdentifier = "com.apple.UNNotificationDefaultActionIdentifier"

    public static func route(_ identifier: String) -> Self {
        switch identifier {
        case answerIdentifier: .answer
        case rejectIdentifier: .reject
        case defaultIdentifier: .open
        default: .ignore
        }
    }
}
