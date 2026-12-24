import Foundation

public final class ReverseScreenPhysicalLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch: UInt64 = 0, open = false
    public init() {}
    public func renew() {
        lock.withLock {
            epoch &+= 1
            open = true
        }
    }
    public func close() { lock.withLock { open = false } }
    public func ticket() -> @Sendable () -> Bool {
        let value = lock.withLock { epoch }
        return { [self] in lock.withLock { open && epoch == value } }
    }
}
