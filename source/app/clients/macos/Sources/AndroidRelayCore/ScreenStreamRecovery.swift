import Foundation

public struct ScreenStreamRecovery: Sendable {
    public private(set) var failures = 0
    public private(set) var retryAt: TimeInterval = 0
    private var readyAt: TimeInterval?

    public init() {}
    public var exhausted: Bool { false }
    public mutating func reset() { self = Self() }
    public mutating func ready(now: TimeInterval) {
        readyAt = now
        retryAt = 0
    }
    public mutating func failed(now: TimeInterval) {
        if ranHealthy(now: now) { failures = 0 }
        readyAt = nil
        failures = min(failures + 1, 5)
        retryAt = now + min(0.5 * pow(2, Double(failures - 1)), 5)
    }
    public func delay(now: TimeInterval) -> TimeInterval { max(0, retryAt - now) }
    public func ranHealthy(now: TimeInterval) -> Bool { readyAt.map { now - $0 >= 10 } ?? false }

    public static func usesRealtime(_ selection: MobileScreenTransport) -> Bool {
        selection == .automatic || selection == .realtime
    }
    public static func requiresStream(serial: String) -> Bool {
        guard let endpoint = NetworkEndpoint.parse(serial) else { return false }
        return ["127.0.0.1", "localhost", "::1"].contains(endpoint.host)
    }
}

public struct ScreenStreamWaiting: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { L10n.render("저지연 영상을 다시 연결하고 있어요.") }
}
