import Foundation

public actor PhoneMediaRanges {
    public let size: Int64
    private let broker: PhoneMediaReadBroker
    private let authorized: @Sendable () async -> Bool
    private var generation: UInt64 = 0
    private var closed = false
    private var cache: [Int64: Data] = [:]
    private var order: [Int64] = []
    public init(
        size: Int64, authorized: @escaping @Sendable () async -> Bool,
        source: @escaping @Sendable (Int64, Int) async throws -> Data
    ) throws {
        guard (1...PhoneMediaContract.maximumSize).contains(size) else { throw PhoneMediaError.invalid }
        self.size = size
        self.authorized = authorized
        self.broker = .init(source: { offset, count in
            guard await authorized() else { throw PhoneMediaError.routeChanged }
            return try await source(offset, count)
        })
    }
    public func ready() async throws {
        guard !closed else { throw PhoneMediaError.closed }
        guard await authorized() else { throw PhoneMediaError.routeChanged }
        guard !closed else { throw PhoneMediaError.closed }
    }
    public func read(offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, offset <= size, (1...PhoneMediaContract.maximumRead).contains(length) else {
            throw PhoneMediaError.invalid
        }
        try Task.checkCancellation()
        try await ready()
        if offset == size { return Data() }
        let captured = generation
        let page = offset / Int64(PhoneMediaContract.maximumRead) * Int64(PhoneMediaContract.maximumRead)
        let bytes: Data
        if let hit = cache[page] {
            bytes = hit
        } else {
            let count = Int(min(Int64(PhoneMediaContract.maximumRead), size - page))
            do {
                bytes = try await broker.read(page: page, count: count)
                guard bytes.count == count else { throw PhoneMediaError.sourceChanged }
            } catch PhoneMediaError.sourceChanged {
                await close()
                throw PhoneMediaError.sourceChanged
            }
            guard generation == captured, !closed else { throw PhoneMediaError.closed }
            cache[page] = bytes
            touch(page)
        }
        try Task.checkCancellation()
        try await ready()
        guard generation == captured else { throw PhoneMediaError.closed }
        touch(page)
        let start = Int(offset - page)
        let count = min(length, bytes.count - start)
        return bytes.subdata(in: start..<(start + count))
    }
    private func touch(_ page: Int64) {
        order.removeAll { $0 == page }
        order.append(page)
        while order.count > 64 { cache.removeValue(forKey: order.removeFirst()) }
    }
    public func close() async {
        closed = true
        generation &+= 1
        cache.removeAll()
        order.removeAll()
        await broker.close()
    }
    public var cachedBytes: Int { cache.values.reduce(0) { $0 + $1.count } }
    func readPressure() async -> (active: Int, queued: Int, consumers: Int) { await broker.pressure }
}
