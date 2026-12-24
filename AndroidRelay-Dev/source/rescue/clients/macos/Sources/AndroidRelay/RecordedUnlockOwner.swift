import Foundation

@MainActor final class MirrorLabUnlockOwner {
    static let shared = MirrorLabUnlockOwner(store: MirrorLabUnlockMacroKeychainStore())
    private let worker: Worker
    private var metadata: [String: (revision: Int, value: MirrorLabUnlockMetadata)] = [:]
    private var loading: [String: Task<Data, Error>] = [:]
    private let announce: () -> Void

    init(
        store: any MirrorLabUnlockMacroStore,
        announce: @escaping () -> Void = { MirrorLabUnlockPreferences.postChange() }
    ) {
        self.worker = Worker(store: store)
        self.announce = announce
    }
    func access(deviceID: String) -> MirrorLabUnlockAccess {
        .init { try await self.request($0, deviceID: deviceID) }
    }
    func erase(deviceID: String) async throws {
        do { try await worker.delete(deviceID: deviceID) } catch MirrorLabUnlockMacroError.mainAppRequired { return }
        metadata[deviceID] = nil
        announce()
    }
    func cachedAutomatic(deviceID: String) -> Bool? {
        if let value = metadata[deviceID]?.value { return value.automatic }
        _ = loadMetadata(deviceID: deviceID)
        return nil
    }
    func request(_ payload: Data, deviceID: String) async throws -> Data {
        guard payload.count <= 1_500_000 else { throw MirrorLabUnlockMacroError.invalidRecording }
        let command = try JSONDecoder().decode(MirrorLabUnlockCommand.self, from: payload)
        if command.kind == .metadata {
            if let value = metadata[deviceID]?.value {
                return try JSONEncoder().encode(MirrorLabUnlockReply(metadata: value))
            }
            return try await loadMetadata(deviceID: deviceID).value
        }
        return try await perform(payload, deviceID: deviceID, kind: command.kind)
    }
    private func loadMetadata(deviceID: String) -> Task<Data, Error> {
        if let pending = loading[deviceID] { return pending }
        let pending = Task {
            defer { loading[deviceID] = nil }
            let request = try JSONEncoder().encode(MirrorLabUnlockCommand(kind: .metadata))
            return try await perform(request, deviceID: deviceID, kind: .metadata)
        }
        loading[deviceID] = pending
        return pending
    }
    private func perform(_ payload: Data, deviceID: String, kind: MirrorLabUnlockCommand.Kind) async throws -> Data {
        let (revision, bytes) = try await worker.handle(payload, deviceID: deviceID)
        if kind != .run {
            let reply = try JSONDecoder().decode(MirrorLabUnlockReply.self, from: bytes)
            if let value = reply.metadata, revision > (metadata[deviceID]?.revision ?? -1) {
                metadata[deviceID] = (revision, value)
            }
            if reply.failure == nil, kind != .metadata { announce() }
        }
        return bytes
    }

    private final class Worker: @unchecked Sendable {
        private static let queue = DispatchQueue(label: "local.androidrelay.unlock-keychain", qos: .userInitiated)
        private let store: any MirrorLabUnlockMacroStore
        private var revision = 0
        init(store: any MirrorLabUnlockMacroStore) { self.store = store }
        func delete(deviceID: String) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                Self.queue.async { continuation.resume(with: Result { try self.store.delete(deviceID: deviceID) }) }
            }
        }
        func handle(_ payload: Data, deviceID: String) async throws -> (Int, Data) {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    do {
                        let bytes = try MirrorLabUnlockAccess.handle(payload, deviceID: deviceID, store: self.store)
                        self.revision += 1
                        continuation.resume(returning: (self.revision, bytes))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
    }
}
