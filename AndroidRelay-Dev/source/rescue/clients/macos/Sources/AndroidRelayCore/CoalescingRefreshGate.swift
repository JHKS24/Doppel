import Foundation

@MainActor public final class CoalescingRefreshGate {
    private var running: UUID?
    private var pending: UUID?
    public init() {}
    public func begin(_ generation: UUID) -> Bool {
        guard running == nil else {
            pending = generation
            return false
        }
        running = generation
        return true
    }
    public func finish(_ generation: UUID) -> UUID? {
        guard running == generation else { return nil }
        running = nil
        defer { pending = nil }
        return pending
    }
    public func discardPending() { pending = nil }
}
