public struct MacAwayGuardPolicy: Sendable {
    public enum Event: Sendable { case locked, unlocked, screensSlept, screensWoke, systemSlept, systemWoke }
    public enum Action: Equatable, Sendable { case none, release, rearm }
    private var locked = false
    private var screensAsleep = false
    private var systemAsleep = false
    public private(set) var pausedForMacAway = false
    public var isAway: Bool { locked || screensAsleep || systemAsleep }
    public init() {}
    public mutating func deferProtection() { if isAway { pausedForMacAway = true } }
    public mutating func receive(
        _ event: Event, protecting: Bool, enabled: Bool,
        suppressed: Bool, hasOwner: Bool
    ) -> Action {
        switch event {
        case .locked: locked = true
        case .unlocked: locked = false
        case .screensSlept: screensAsleep = true
        case .screensWoke: screensAsleep = false
        case .systemSlept: systemAsleep = true
        case .systemWoke: systemAsleep = false
        }
        if isAway {
            guard protecting, !pausedForMacAway else { return .none }
            pausedForMacAway = true
            return .release
        }
        guard pausedForMacAway else { return .none }
        pausedForMacAway = false
        return enabled && !suppressed && hasOwner ? .rearm : .none
    }
}
