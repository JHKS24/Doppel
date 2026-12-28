import AndroidRelayCore
import Foundation

@MainActor final class PhoneMediaTransport {
    let lease: PhoneMediaLease
    let ranges: PhoneMediaRanges
    private let service: ProductService
    private let owner: String
    private let target: String
    private let session: PhoneMediaLeaseSession
    private var closed = false
    private init(
        service: ProductService, lease: PhoneMediaLease, owner: String, target: String, ranges: PhoneMediaRanges,
        session: PhoneMediaLeaseSession
    ) {
        self.service = service
        self.lease = lease
        self.owner = owner
        self.target = target
        self.ranges = ranges
        self.session = session
    }
    static func open(service: ProductService, item: ProductRecentItem, kind: ProductRecentKind) async throws
        -> PhoneMediaTransport
    {
        guard kind == .files, let owner = service.phoneMediaOwnerKey, let target = service.status?.deviceID else {
            throw PhoneMediaError.routeChanged
        }
        let leaseID = UUID().uuidString
        let origin = ContinuousClock.now
        let now: @MainActor () -> TimeInterval = {
            let elapsed = origin.duration(to: ContinuousClock.now).components
            return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        }
        let openedAt = now()
        let source = [
            "kind": kind.rawValue, "id": item.id, "size": String(item.size),
            "modifiedAtMilliseconds": String(item.modifiedAtMilliseconds),
        ]
        do {
            let lease: PhoneMediaLease = try await service.request(
                "phoneMediaOpen", parameters: source.merging(["leaseID": leaseID]) { _, new in new }, feature: .files,
                target: target)
            try lease.validate()
            try Task.checkCancellation()
            guard service.phoneMediaOwnerKey == owner, lease.leaseID == leaseID, lease.size == item.size else {
                throw PhoneMediaError.sourceChanged
            }
            let session = PhoneMediaLeaseSession(
                lease: lease, openedAt: openedAt,
                authorized: {
                    service.phoneMediaOwnerKey == owner && service.allows(.files)
                }, now: now,
                reopen: { id in
                    guard service.phoneMediaOwnerKey == owner, service.allows(.files) else {
                        throw PhoneMediaError.routeChanged
                    }
                    return try await service.request(
                        "phoneMediaOpen", parameters: source.merging(["leaseID": id]) { _, new in new },
                        feature: .files, target: target)
                },
                read: { lease, offset, count in
                    guard service.phoneMediaOwnerKey == owner else { throw PhoneMediaError.routeChanged }
                    let chunk: PhoneMediaChunk = try await service.request(
                        "phoneMediaRead",
                        parameters: [
                            "leaseID": lease.leaseID, "revision": lease.revision,
                            "offset": String(offset), "length": String(count),
                        ], feature: .files, target: target)
                    guard service.phoneMediaOwnerKey == owner else { throw PhoneMediaError.routeChanged }
                    return try chunk.bytes(offset: offset, count: count)
                }, release: { id in release(service: service, leaseID: id, owner: owner, target: target) },
                releaseBeforeReopen: { id in
                    await closeLease(service: service, leaseID: id, owner: owner, target: target)
                })
            let ranges = try PhoneMediaRanges(
                size: lease.size,
                authorized: { @MainActor in
                    service.phoneMediaOwnerKey == owner && service.allows(.files)
                }, source: { @MainActor offset, count in try await session.read(offset: offset, count: count) })
            return .init(service: service, lease: lease, owner: owner, target: target, ranges: ranges, session: session)
        } catch {
            release(service: service, leaseID: leaseID, owner: owner, target: target)
            throw error
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        session.close()
        Task { await ranges.close() }
    }
    private static func release(service: ProductService, leaseID: String, owner: String, target: String) {
        guard service.phoneMediaOwnerKey == owner else { return }
        Task { await closeLease(service: service, leaseID: leaseID, owner: owner, target: target) }
    }
    private static func closeLease(service: ProductService, leaseID: String, owner: String, target: String) async {
        guard service.phoneMediaOwnerKey == owner else { return }
        struct Closed: Decodable, Sendable { let closed: Bool }
        _ = try? await service.request(
            "phoneMediaClose", parameters: ["leaseID": leaseID], feature: .files, target: target, as: Closed.self)
    }
}
