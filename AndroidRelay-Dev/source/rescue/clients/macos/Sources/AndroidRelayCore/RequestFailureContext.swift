import Foundation

public enum ProductRefusalReason: Int64, Codable, Sendable {
    case other = 0, productLane = 1, interactiveLane = 2, fileLane = 3, pageCount = 4, pageMemory = 5, previewPool = 6
    case controlLane = 7, queueDeadline = 8, pageDeadline = 9
    public init(from decoder: Decoder) throws {
        let number = try decoder.singleValueContainer().decode(Int64.self)
        self = Self(rawValue: number) ?? .other
    }
}

public final class RequestFailureContext: @unchecked Sendable {
    @TaskLocal public static var current: RequestFailureContext?
    public enum Reason: Int64, Sendable {
        case other = 0, productLane = 1, interactiveLane = 2, fileLane = 3, pageCount = 4, pageMemory = 5, previewPool =
            6
        case leaseTimeout = 7, sessionClosed = 8, alreadyWaiting = 9, unknownBusy = 10, expired = 11
        case leaseCapacity = 12, macAdmission = 13, controlLane = 14, queueDeadline = 15, pageDeadline = 16
        case observationAge = 17, observationCache = 18, observationSequence = 19, observationEpoch = 20
        case bootstrapTimeout = 21, c2Timeout = 22, leaseWaitTimeout = 23, productWriteTimeout = 24,
            productReplyTimeout = 25
    }
    private let lock = NSLock()
    private var value: Reason = .other
    private var attributed = false
    public init() {}
    public var reason: Reason { lock.withLock { value } }
    public var hasAttribution: Bool { lock.withLock { attributed } }
    public func mark(_ reason: Reason) {
        lock.withLock {
            value = reason
            attributed = true
        }
    }
    public func mark(_ refusal: ProductRefusalReason?) {
        guard let refusal else { return }
        switch refusal {
        case .other: mark(.other)
        case .productLane: mark(.productLane)
        case .interactiveLane: mark(.interactiveLane)
        case .fileLane: mark(.fileLane)
        case .pageCount: mark(.pageCount)
        case .pageMemory: mark(.pageMemory)
        case .previewPool: mark(.previewPool)
        case .controlLane: mark(.controlLane)
        case .queueDeadline: mark(.queueDeadline)
        case .pageDeadline: mark(.pageDeadline)
        }
    }
}
