import Foundation

public struct LocalSessionCloseNotice: Sendable {
    public let context: RelaySessionContext
    public let owner: UUID
    public let isCurrent: @Sendable () -> Bool
}
