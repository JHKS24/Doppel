import Foundation

struct InternetAuthenticationBackoff: Equatable, Sendable {
    static let waits: [TimeInterval] = [30, 60, 300]
    static let failuresBeforeNotice = 3
    private(set) var failures = 0
    var showsFailure: Bool { failures >= Self.failuresBeforeNotice }
    mutating func failed() -> TimeInterval {
        failures += 1
        return Self.waits[min(failures, Self.waits.count) - 1]
    }
    mutating func clear() { failures = 0 }
}

final class LocalCarrierPresence: @unchecked Sendable {
    private let lock = NSLock()
    private var present = false
    func lost(local: Bool) -> Bool {
        lock.withLock {
            let lost = present && !local
            present = local
            return lost
        }
    }
}
