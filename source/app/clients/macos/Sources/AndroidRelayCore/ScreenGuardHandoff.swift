import Foundation

public struct ScreenGuardHandoff: Sendable {
    public let serial: String
    public let deadline: TimeInterval
    public init(serial: String, now: TimeInterval, sessionOwned: Bool = false) {
        self.serial = serial
        deadline = sessionOwned ? .infinity : now + 12
    }
    public func permits(serial: String, now: TimeInterval) -> Bool {
        self.serial == serial && now < deadline
    }
}
