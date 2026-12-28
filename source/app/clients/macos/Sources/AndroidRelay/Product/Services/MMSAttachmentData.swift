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
        var data = Data()
        try await receive(
            id: id, service: service, target: target, maximum: Int64(MessagePolicy.attachmentMaximumBytes)
        ) {
            data.append($0)
        }
        guard service.status?.messageRevision == key.revision else { return data }
        while cache.values.reduce(0, { $0 + $1.data.count }) + data.count > maximumCacheBytes,
            let oldest = cache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key
        {
            cache.removeValue(forKey: oldest)
        }
        cache[key] = Entry(owner: service, data: data, lastAccess: Date())
        return data
    }

    static func saveFile(id: String, to destination: URL, service: any PhoneDataTransport, target: String) async throws
    {
        try Task.checkCancellation()
        try validate(service, target: target)
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        let replaces = manager.fileExists(atPath: destination.path)
        let staging = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: staging) }
        let partial = staging.appendingPathComponent("body.part")
        try Data().write(to: partial)
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        try await receive(id: id, service: service, target: target, maximum: .max) { try handle.write(contentsOf: $0) }
        try handle.synchronize()
        try place(partial, at: destination, replacing: replaces)
    }

    nonisolated static func write(_ data: Data, to destination: URL, replacing: Bool) throws {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        let staging = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: staging) }
        let partial = staging.appendingPathComponent("body.part")
        try data.write(to: partial)
        try place(partial, at: destination, replacing: replacing)
    }

    private nonisolated static func place(_ partial: URL, at destination: URL, replacing: Bool) throws {
        let manager = FileManager.default
        if replacing, manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: partial)
            return
        }
        var target = destination
        var number = 1
        while true {
            do { return try manager.moveItem(at: partial, to: target) } catch CocoaError.fileWriteFileExists {
                number += 1
                let name = "\(destination.deletingPathExtension().lastPathComponent) \(number)"
                target = destination.deletingLastPathComponent().appendingPathComponent(name)
                if !destination.pathExtension.isEmpty { target.appendPathExtension(destination.pathExtension) }
            }
        }
    }

    private static func receive(
        id: String, service: any PhoneDataTransport, target: String, maximum: Int64,
        write: (Data) throws -> Void
    ) async throws {
        let epoch = service.status?.subscriptionsSourceEpoch
        let file: ProductFile = try await service.phoneRequest(
            "mmsAttachmentPrepare",
            parameters: ["id": id], feature: .messages, target: target)
        defer { discard(file.id, service: service, target: target) }
        guard (1...maximum).contains(file.size) else { throw ProductError.invalidFile }
        var offset: Int64 = 0
        var digest = SHA256()
        while offset < file.size {
            try Task.checkCancellation()
            try validate(service, target: target)
            let length = min(Int64(MessagePolicy.attachmentChunkBytes), file.size - offset)
            let chunk: ProductChunk = try await service.phoneRequest(
                "mmsAttachmentRead",
                parameters: [
                    "id": file.id, "offset": String(offset), "length": String(length),
                ], feature: .messages, target: target)
            guard chunk.offset == offset, chunk.data.count == length,
                hash(chunk.data) == chunk.sha256
            else { throw ProductError.hashMismatch }
            digest.update(data: chunk.data)
            try write(chunk.data)
            offset += length
        }
        try Task.checkCancellation()
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
            throw ProductError.hashMismatch
        }
        try validate(service, target: target)
        guard service.status?.subscriptionsSourceEpoch == epoch else { throw ProductError.remote("stale_action") }
    }
    nonisolated private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
