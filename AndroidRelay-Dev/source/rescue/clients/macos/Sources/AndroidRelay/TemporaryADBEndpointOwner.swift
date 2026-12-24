import AndroidRelayCore
import Foundation

struct TemporaryADBEndpointLease: Equatable, Sendable {
    let endpoint: NetworkEndpoint
    let ownerUUID: UUID
    let mainGeneration: UUID
}

@MainActor final class TemporaryADBEndpointOwner {
    private var claims: [String: TemporaryADBEndpointLease] = [:]
    private var revoked = Set<UUID>()
    private var lanes: [String: (id: UUID, task: Task<Result<Void, Error>, Never>)] = [:]

    func acquire(_ endpoint: NetworkEndpoint, generation: UUID) -> TemporaryADBEndpointLease {
        let lease = TemporaryADBEndpointLease(endpoint: endpoint, ownerUUID: UUID(), mainGeneration: generation)
        if let old = claims.updateValue(lease, forKey: endpoint.description) { revoked.remove(old.ownerUUID) }
        return lease
    }

    func current(_ endpoint: NetworkEndpoint) -> TemporaryADBEndpointLease? {
        guard let lease = claims[endpoint.description], !revoked.contains(lease.ownerUUID) else { return nil }
        return lease
    }

    func permits(_ serial: String, generation: UUID) -> Bool {
        guard let lease = claims[serial] else { return false }
        return lease.mainGeneration == generation && owns(lease)
    }

    func owns(_ lease: TemporaryADBEndpointLease) -> Bool {
        claims[lease.endpoint.description] == lease && !revoked.contains(lease.ownerUUID)
    }

    func revoke(_ lease: TemporaryADBEndpointLease) {
        if claims[lease.endpoint.description] == lease { revoked.insert(lease.ownerUUID) }
    }

    func connect(
        _ lease: TemporaryADBEndpointLease, currentGeneration: @escaping @MainActor () -> Bool,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        try await serialized(lease.endpoint.description, cancelWithCaller: true) { [self] in
            try Task.checkCancellation()
            guard owns(lease), currentGeneration() else { throw CancellationError() }
            try await operation()
            try Task.checkCancellation()
            guard owns(lease), currentGeneration() else { throw CancellationError() }
        }
    }

    func disconnect(
        _ lease: TemporaryADBEndpointLease,
        operation: @escaping @MainActor (@escaping @MainActor () -> Bool) async -> Void
    ) async {
        guard claims[lease.endpoint.description] == lease else {
            revoked.remove(lease.ownerUUID)
            return
        }
        revoke(lease)
        try? await serialized(lease.endpoint.description, cancelWithCaller: false) { [self] in
            guard claims[lease.endpoint.description] == lease else { return }
            await operation { [self] in claims[lease.endpoint.description] == lease }
            if claims[lease.endpoint.description] == lease { claims[lease.endpoint.description] = nil }
            revoked.remove(lease.ownerUUID)
        }
    }

    private func serialized(
        _ address: String, cancelWithCaller: Bool,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let earlier = lanes[address]?.task
        let id = UUID()
        let task = Task { @MainActor in
            if let earlier { _ = await earlier.value }
            do {
                try await operation()
                return Result<Void, Error>.success(())
            } catch { return Result<Void, Error>.failure(error) }
        }
        lanes[address] = (id, task)
        defer { if lanes[address]?.id == id { lanes[address] = nil } }
        if cancelWithCaller {
            try await withTaskCancellationHandler {
                try await task.value.get()
            } onCancel: {
                task.cancel()
            }
        } else {
            try await task.value.get()
        }
    }
}
