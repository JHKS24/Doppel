import Foundation

public struct RelayNetworkChangeGate: Sendable {
    private var previous: String?
    public init() {}
    public mutating func observe(available: Bool, route: String, force: Bool = false) -> Bool {
        if force { return true }
        let next = "\(available):\(route)"
        defer { previous = next }
        guard let previous else { return false }
        return previous != next
    }
}

public struct RelayLiveness: Sendable {
    public static let handshakeTimeout: TimeInterval = 15
    public static let peerTimeout: TimeInterval = 75
    public static let heartbeatInterval: TimeInterval = 25
    public static let screenPeerTimeout: TimeInterval = 25
    private let startedAt: TimeInterval
    public private(set) var lastPeerAt: TimeInterval?

    public init(now: TimeInterval) { startedAt = now }
    public mutating func receivedPeer(now: TimeInterval) { lastPeerAt = max(lastPeerAt ?? now, now) }
    public func expired(now: TimeInterval, peerTimeout: TimeInterval = Self.peerTimeout) -> Bool {
        if let lastPeerAt { return now - lastPeerAt >= peerTimeout }
        return now - startedAt >= Self.handshakeTimeout
    }
    public static func timeout(
        screenRequested: Bool, screenStreaming: Bool,
        idleTimeout: TimeInterval
    ) -> TimeInterval {
        screenStreaming ? screenPeerTimeout : screenRequested ? peerTimeout : idleTimeout
    }
    public static func retryDelay(
        attempt: Int, jitter: Double = Double.random(in: 0...1),
        peerPresenceAvailable: Bool
    ) -> TimeInterval {
        let ceiling = min(pow(2, Double(max(0, min(attempt, 3)))), 5)
        return ceiling * (0.5 + min(1, max(0, jitter)) / 2)
    }
}

public enum RelayLegacyBootstrap {
    public static func waitsForHello(relayVersion: Int, state: RelaySecureChannelState) -> Bool {
        relayVersion == 1 && state == .unclassified
    }
    static func discardsOrphanedRecord(
        _ frame: Data, relayVersion: Int,
        state: RelaySecureChannelState
    ) -> Bool {
        waitsForHello(relayVersion: relayVersion, state: state)
            && frame.count >= 56 && frame.starts(with: [65, 82, 86, 50, 2])
    }
}

public final class RelayWaitingBootstrapGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastStartedAt: TimeInterval?
    public init() {}
    public func admit(now: TimeInterval) -> Bool {
        lock.withLock {
            if let lastStartedAt, now - lastStartedAt < 30 { return false }
            lastStartedAt = now
            return true
        }
    }
}

public struct ScreenRecoveryIntent: Sendable {
    public private(set) var deviceID: String?
    public var isRequested: Bool { deviceID != nil }
    public init() {}
    public mutating func request(deviceID: String) {
        self.deviceID = deviceID.isEmpty ? nil : deviceID
    }
    public mutating func cancel() { deviceID = nil }
    public func canResume(deviceID: String?, connected: Bool, permitted: Bool) -> Bool {
        permitted && connected && self.deviceID != nil && self.deviceID == deviceID
    }
}
