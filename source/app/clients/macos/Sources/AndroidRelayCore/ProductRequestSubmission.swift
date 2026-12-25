import Foundation

public struct ProductRequestNotSubmitted: LocalizedError, Sendable {
    public let underlying: Error
    public init(underlying: Error) { self.underlying = underlying }
    public var errorDescription: String? { underlying.localizedDescription }
}
