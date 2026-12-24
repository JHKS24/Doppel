import Foundation

public struct RelayReplayWindow: Sendable {
    public static let maximumPastMilliseconds: Int64 = 10 * 60 * 1_000
    public static let maximumFutureMilliseconds: Int64 = 2 * 60 * 1_000
    private let capacity: Int
    private var ids = Set<String>()
    private var order: [String] = []

    public init(capacity: Int = 2_048) {
        self.capacity = max(32, capacity)
    }

    public mutating func accept(
        id: String,
        sentAtEpochMilliseconds: Int64,
        nowEpochMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> Bool {
        guard sentAtEpochMilliseconds >= nowEpochMilliseconds - Self.maximumPastMilliseconds,
            sentAtEpochMilliseconds <= nowEpochMilliseconds + Self.maximumFutureMilliseconds,
            ids.insert(id).inserted
        else { return false }
        order.append(id)
        if order.count > capacity {
            let expired = order.prefix(order.count - capacity)
            ids.subtract(expired)
            order.removeFirst(expired.count)
        }
        return true
    }
}

struct V2ReplayWindow {
    static let size: UInt64 = 4096
    private(set) var highest: UInt64?
    private var words = [UInt64](repeating: 0, count: 64)
    func permits(_ counter: UInt64) -> Bool {
        guard let highest else { return true }
        if counter > highest { return true }
        if highest - counter >= Self.size { return false }
        return words[Int((counter % Self.size) / 64)] & (1 << (counter % 64)) == 0
    }
    mutating func commit(_ counter: UInt64) {
        if let highest, counter > highest {
            if counter - highest >= Self.size {
                words = [UInt64](repeating: 0, count: 64)
            } else {
                for value in (highest + 1)...counter { words[Int((value % Self.size) / 64)] &= ~(1 << (value % 64)) }
            }
        }
        if highest == nil || counter > highest! { highest = counter }
        words[Int((counter % Self.size) / 64)] |= 1 << (counter % 64)
    }
}
