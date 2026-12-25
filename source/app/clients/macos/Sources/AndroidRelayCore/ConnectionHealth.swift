import Foundation

public struct ConnectionHealth: Sendable {
    public enum State: String, Sendable { case connected, degraded, lost }
    public private(set) var state: State = .lost
    public private(set) var consecutiveFailures = 0
    private var firstFailure: Date?
    public init() {}
    public mutating func success() {
        state = .connected
        consecutiveFailures = 0
        firstFailure = nil
    }
    @discardableResult public mutating func failure(at date: Date = Date()) -> State {
        consecutiveFailures += 1
        if firstFailure == nil { firstFailure = date }
        state = consecutiveFailures >= 3 || date.timeIntervalSince(firstFailure!) >= 10 ? .lost : .degraded
        return state
    }
}
