import AppKit
import os

@MainActor public enum PasteboardReplacement {
    public private(set) static var debugWriteFailures: UInt64 = 0
    private static let logger = Logger(subsystem: "AndroidRelay", category: "Clipboard")
    private static var requests: [NSPasteboard.Name: [UInt64: Request]] = [:]
    private static var sequence: UInt64 = 0
    static func activeRequestCount(for name: NSPasteboard.Name) -> Int { requests[name]?.count ?? 0 }

    public enum Kind { case manual, automatic, baseline }

    @MainActor public final class Request {
        private enum State { case reading, preparing, cancelled, finished }
        fileprivate let name: NSPasteboard.Name, order: UInt64, kind: Kind
        fileprivate var changeCount: Int
        private var state = State.reading
        public var isCurrent: Bool { state == .reading || state == .preparing }
        fileprivate var isPreparing: Bool { state == .preparing }

        fileprivate init(name: NSPasteboard.Name, order: UInt64, changeCount: Int, kind: Kind) {
            self.name = name
            self.order = order
            self.changeCount = changeCount
            self.kind = kind
        }
        public func matches(changeCount: Int) -> Bool { isCurrent && self.changeCount == changeCount }

        @discardableResult public func prepareToWrite() -> Bool {
            guard isCurrent else { return false }
            if isPreparing { return true }
            state = .preparing
            for other in requests[name]?.values ?? [UInt64: Request]().values where other !== self {
                if other.kind == .baseline || (kind == .manual && other.kind != .manual)
                    || (kind != .manual && other.kind == .automatic && other.order < order)
                    || (kind == .manual && other.kind == .manual && other.order < order)
                {
                    other.cancel()
                }
            }
            return true
        }
        fileprivate func cancel() { if isCurrent { state = .cancelled } }
        public func finish() {
            state = .finished
            requests[name]?.removeValue(forKey: order)
            if requests[name]?.isEmpty == true { requests.removeValue(forKey: name) }
        }
    }

    public static func beginRequest(for name: NSPasteboard.Name, changeCount: Int, kind: Kind = .manual) -> Request {
        sequence &+= 1
        let request = Request(name: name, order: sequence, changeCount: changeCount, kind: kind)
        if requests[name]?.values.contains(where: {
            $0.isPreparing && (kind == .baseline || (kind == .automatic && $0.kind == .manual))
        }) == true {
            request.cancel()
        }
        requests[name, default: [:]][request.order] = request
        return request
    }

    private struct PreparedItem: @unchecked Sendable { let item: NSPasteboardItem }

    public static func write(
        to board: NSPasteboard, request: Request? = nil, stillCurrent: () -> Bool = { true },
        prepare: @escaping @Sendable () -> [NSPasteboard.PasteboardType: Data]?
    ) async -> Bool {
        let request = request ?? beginRequest(for: board.name, changeCount: board.changeCount)
        defer { request.finish() }
        guard !Task.isCancelled, stillCurrent() else { return false }
        guard request.name == board.name, request.matches(changeCount: board.changeCount) else { return false }
        let prepared = await Task.detached(priority: .userInitiated) {
            autoreleasepool { () -> PreparedItem? in
                guard let representations = prepare(), !representations.isEmpty else { return nil }
                let item = NSPasteboardItem()
                for (type, data) in representations {
                    guard item.setData(data, forType: type) else { return nil }
                }
                return PreparedItem(item: item)
            }
        }.value
        guard request.isCurrent, !Task.isCancelled, stillCurrent(),
            board.changeCount == request.changeCount, let prepared, request.prepareToWrite()
        else { return false }
        let previousCount = board.changeCount
        let wrote = replace([prepared.item], clear: { board.clearContents() }, write: { board.writeObjects($0) })
        for pending in requests[board.name]?.values ?? [UInt64: Request]().values
        where pending !== request && pending.kind == .manual && pending.matches(changeCount: previousCount) {
            pending.changeCount = board.changeCount
        }
        return wrote
    }

    static func replace<Item>(_ items: [Item], clear: () -> Int, write: ([Item]) -> Bool) -> Bool {
        _ = clear()
        guard write(items) else {
            debugWriteFailures &+= 1
            logger.error("Prepared clipboard write failed; failures=\(debugWriteFailures, privacy: .public)")
            return false
        }
        return true
    }
}
