import Foundation

public final class MacPhysicalInputArbiter: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var owner: String?
    public init() {}
    public func acquire(_ token: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !token.isEmpty, owner == nil || owner == token else { return false }
        owner = token
        return true
    }
    @discardableResult public func withOwner(_ token: String, effect: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard owner == token else { return false }
        effect()
        return true
    }
    public func release(_ token: String) {
        lock.lock()
        defer { lock.unlock() }
        if owner == token { owner = nil }
    }
}
