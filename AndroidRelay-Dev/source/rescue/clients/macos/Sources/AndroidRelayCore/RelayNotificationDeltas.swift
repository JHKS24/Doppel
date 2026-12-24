import Foundation

final class RelayNotificationDeltas: @unchecked Sendable {
    private struct Base {
        let token: String
        let observation: V2Observation
        let items: [V2JSONValue]
        let page: Int?
        let nextCursor: String?
    }
    private let lock = NSLock()
    private var reads: [Base] = []
    private var pushes: [Base] = []

    func reference(for request: V2ProductRequest) -> String? {
        lock.withLock {
            guard request.parameters["type"] == .string("pageRequest") else {
                return reads.first { $0.page == nil }?.token
            }
            var page = 0
            if case .string(let cursor) = request.parameters["cursor"] {
                guard let previous = reads.first(where: { $0.nextCursor == cursor })?.page else { return nil }
                page = previous + 1
            }
            return reads.first { $0.page == page }?.token
        }
    }

    func expand(
        _ payload: [String: V2JSONValue], observation: V2Observation,
        page: Bool, push: Bool
    ) throws -> [String: V2JSONValue] {
        guard let reference = payload["rowBase"] else { return payload }
        let key = page ? "items" : "notifications"
        guard observation.domain == .notifications, observation.delivery == .live,
            case .string(let token) = reference, case .array(let items) = payload[key], items.count <= 1_000,
            let base = lock.withLock({ (push ? pushes : reads).first { $0.token == token } }),
            base.observation.sourceEpoch == observation.sourceEpoch,
            let old = UInt64(base.observation.sequence), let new = UInt64(observation.sequence), old < new
        else { throw ConnectionEngineError.staleObservation }
        var used = Set<Int64>()
        var result = payload
        result.removeValue(forKey: "rowBase")
        result[key] = .array(
            try items.map { item in
                guard case .object(let row) = item else { throw V2Error.invalid }
                guard let reuse = row["reuse"] else { return item }
                guard row.count == 1, case .integer(let index) = reuse, index >= 0, index < base.items.count,
                    used.insert(index).inserted
                else { throw V2Error.invalid }
                return base.items[Int(index)]
            })
        return result
    }

    func remember(_ page: V2Page) {
        lock.withLock {
            guard !reads.contains(where: { $0.token == page.requestID }) else { return }
            let index = reads.filter { $0.observation.sequence == page.observation.sequence && $0.page != nil }.count
            reads.insert(
                Base(
                    token: page.requestID, observation: page.observation, items: page.items.map(V2JSONValue.object),
                    page: index, nextCursor: page.nextCursor), at: 0)
            if reads.count > 8 { reads.removeLast() }
        }
    }

    func remember(_ snapshot: V2Snapshot, push: Bool) {
        guard snapshot.observation.domain == .notifications, snapshot.observation.delivery == .live,
            snapshot.payload["complete"] == .bool(true), snapshot.payload["permissionGranted"] == .bool(true),
            case .array(let rows) = snapshot.payload["notifications"]
        else { return }
        let base = Base(
            token: snapshot.observation.sequence, observation: snapshot.observation, items: rows, page: nil,
            nextCursor: nil)
        lock.withLock {
            if push {
                pushes.insert(base, at: 0)
                if pushes.count > 3 { pushes.removeLast() }
            } else {
                reads.removeAll { $0.page == nil }
                reads.insert(base, at: 0)
                if reads.count > 8 { reads.removeLast() }
            }
        }
    }
}
