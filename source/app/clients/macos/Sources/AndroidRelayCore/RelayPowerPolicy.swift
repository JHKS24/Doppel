import Foundation

public struct RelayResourceActivity: Sendable, Equatable {
    public var macActive: Bool
    public var mirrorOpen: Bool
    public var mirrorVisible = false
    public var lowPower: Bool
    public init(macActive: Bool = true, mirrorOpen: Bool = false, lowPower: Bool = false) {
        self.macActive = macActive
        self.mirrorOpen = mirrorOpen
        self.lowPower = lowPower
    }
}

public final class RelayResourceContext: @unchecked Sendable {
    public static let shared = RelayResourceContext()
    private let lock = NSLock()
    private var value = RelayResourceActivity()
    public var activity: RelayResourceActivity { lock.withLock { value } }
    @discardableResult public func update(_ next: RelayResourceActivity) -> Bool {
        lock.withLock {
            guard next != value else { return false }
            value = next
            return true
        }
    }
}

public struct RelayPowerPolicy: Sendable {
    public let isInteractive: Bool?
    public let isMetered: Bool?
    public let isCharging: Bool?
    public let reducedActivity: Bool
    public init(
        isInteractive: Bool?, isMetered: Bool?, isCharging: Bool? = nil,
        activity: RelayResourceActivity = RelayResourceContext.shared.activity
    ) {
        self.isInteractive = isInteractive
        self.isMetered = isMetered
        self.isCharging = isCharging
        reducedActivity =
            isInteractive == false || isMetered == true || activity.lowPower
            || (!activity.macActive && !activity.mirrorOpen)
    }
    public func refreshedActivity() -> Self {
        Self(isInteractive: isInteractive, isMetered: isMetered, isCharging: isCharging)
    }
    public var localHeartbeat: TimeInterval { reducedActivity ? 120 : 30 }
    public var relayHeartbeat: TimeInterval { reducedActivity ? (isCharging == false ? 600 : 300) : 25 }
    public func relayHeartbeat(peerPresenceAvailable: Bool) -> TimeInterval {
        peerPresenceAvailable ? relayHeartbeat : 25
    }
    public var peerTimeout: TimeInterval { reducedActivity ? 1_205 : 75 }
    public func waitingTimeout(negotiatedHeartbeat: TimeInterval?, peerPresenceAvailable: Bool) -> TimeInterval {
        guard peerPresenceAvailable else { return 75 }
        return max(peerTimeout, 2 * (negotiatedHeartbeat ?? relayHeartbeat) + 5)
    }
    public var fallbackPollMultiplier: Double { reducedActivity ? 10 : 1 }
    public var permitsWarmup: Bool { !reducedActivity }
}
