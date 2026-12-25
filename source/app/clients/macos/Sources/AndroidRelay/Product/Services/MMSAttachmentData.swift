import AndroidRelayCore
import CryptoKit
import Foundation

@MainActor enum MMSAttachmentData {
    private struct Key: Hashable {
        let owner: ObjectIdentifier
        let target: String
        let attachment: String
        let revision: Int64?
        let epoch: String?
    }
    private struct Entry {
        weak var owner: (any PhoneDataTransport)?
        let data: Data
        var lastAccess: Date
    }
    private static var cache: [Key: Entry] = [:]
    private static let maximumCacheBytes = 2 * MessagePolicy.attachmentMaximumBytes

    static func removeAll() { cache = [:] }

    static func remove(device: String) {
        cache = cache.filter { $0.key.target != device }
    }

    private static func validate(_ service: any PhoneDataTransport, target: String) throws {
        guard service.isConnected, service.status?.deviceID == target, service.allows(.messages) else {
            cache = cache.filter { $0.key.owner != ObjectIdentifier(service) }
            throw ProductError.notConnected
        }
    }
    private static func discard(_ id: String, service: any PhoneDataTransport, target: String) {
        Task { @MainActor in
            _ = try? await withOperationDeadline(timeout: .seconds(3)) { @MainActor in
                try validate(service, target: target)
                let _: ProductReceipt = try await service.phoneRequest(
                    "mmsAttachmentDiscard",
                    parameters: ["id": id], feature: .messages, target: target)
            }
        }
    }
    static func load(id: String, service: any PhoneDataTransport, target: String) async throws -> Data {
        try Task.checkCancellation()
        try validate(service, target: target)
        let key = Key(
            owner: ObjectIdentifier(service), target: target, attachment: id,
            revision: service.status?.messageRevision, epoch: service.status?.subscriptionsSourceEpoch)
        let now = Date()
        cache = cache.filter { $0.value.owner != nil }
        if let entry = cache[key] {
            cache[key]?.lastAccess = now
            return entry.data
        }
        var transferID: String?
        do {
            let file: ProductFile = try await service.phoneRequest(
                "mmsAttachmentPrepare",
                parameters: ["id": id], feature: .messages, target: target)
            transferID = file.id
            guard (1...Int64(MessagePolicy.attachmentMaximumBytes)).contains(file.size) else {
                throw ProductError.invalidFile
            }
            var data = Data()
            data.reserveCapacity(Int(file.size))
            while data.count < file.size {
                try Task.checkCancellation()
                try validate(service, target: target)
                let offset = data.count
                let length = min(MessagePolicy.attachmentChunkBytes, Int(file.size) - data.count)
                let chunk: ProductChunk = try await service.phoneRequest(
                    "mmsAttachmentRead",
                    parameters: [
                        "id": file.id, "offset": String(offset), "length": String(length),
                    ], feature: .messages, target: target)
                guard chunk.offset == Int64(offset), chunk.data.count == length,
                    hash(chunk.data) == chunk.sha256
                else { throw ProductError.hashMismatch }
                data.append(chunk.data)
            }
            let complete = data
            let verified = await Task.detached(priority: .utility) { hash(complete) == file.sha256 }.value
            try Task.checkCancellation()
            guard verified else { throw ProductError.hashMismatch }
            discard(file.id, service: service, target: target)
            transferID = nil
            try Task.checkCancellation()
            try validate(service, target: target)
            guard service.status?.subscriptionsSourceEpoch == key.epoch else {
                throw ProductError.remote("stale_action")
            }
            guard service.status?.messageRevision == key.revision else { return data }
            while cache.values.reduce(0, { $0 + $1.data.count }) + data.count > maximumCacheBytes,
                let oldest = cache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key
            {
                cache.removeValue(forKey: oldest)
            }
            cache[key] = Entry(owner: service, data: data, lastAccess: Date())
            return data
        } catch {
            if let transferID {
                discard(transferID, service: service, target: target)
            }
            throw error
        }
    }
    nonisolated private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
