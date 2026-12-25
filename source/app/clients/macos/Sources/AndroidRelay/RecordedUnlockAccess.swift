import AndroidRelayCore
import Foundation

struct MirrorLabUnlockMetadata: Codable, Sendable {
    var automatic = false
    var paths: [String] = []
    var previousPaths: [String]?
    var notice: String?
    init(_ archive: MirrorLabUnlockMacroArchive) {
        previousPaths = archive.previous?.keys.sorted()
        automatic = archive.autoRunAfterWake
        paths = archive.paths.keys.sorted()
        notice = archive.migrationNotice
    }
}
enum RecordingAction { case check, restore, delete }
struct MirrorLabUnlockCommand: Codable {
    enum Kind: String, Codable { case metadata, automatic, save, delete, run, check, restore }
    var kind: Kind
    var path: String?
    var enabled: Bool?
    var recording: Data?
}
struct MirrorLabUnlockReply: Codable {
    var metadata: MirrorLabUnlockMetadata?
    var recording: Data?
    var failure: String?
}

@MainActor public struct MirrorLabUnlockAccess {
    private let exchange: (Data) async throws -> Data
    public init(exchange: @escaping (Data) async throws -> Data) { self.exchange = exchange }
    private func call(_ command: MirrorLabUnlockCommand) async throws -> MirrorLabUnlockReply {
        var request = try JSONEncoder().encode(command)
        defer { request.resetBytes(in: 0..<request.count) }
        var response = try await exchange(request)
        defer { response.resetBytes(in: 0..<response.count) }
        try Task.checkCancellation()
        guard response.count <= 1_500_000 else { throw MirrorLabUnlockMacroError.invalidRecording }
        let reply = try JSONDecoder().decode(MirrorLabUnlockReply.self, from: response)
        if let error = reply.failure { throw MirrorLabUnlockMacroError(rawValue: error) ?? .storage }
        return reply
    }
    func metadata() async throws -> MirrorLabUnlockMetadata {
        guard let result = try await call(.init(kind: .metadata)).metadata else {
            throw MirrorLabUnlockMacroError.storage
        }
        return result
    }
    func setAutomatic(_ enabled: Bool) async throws -> MirrorLabUnlockMetadata {
        guard let result = try await call(.init(kind: .automatic, enabled: enabled)).metadata else {
            throw MirrorLabUnlockMacroError.storage
        }
        return result
    }
    func save(_ document: MirrorLabUnlockMacroDocument, path: MirrorLabUnlockPath) async throws
        -> MirrorLabUnlockMetadata
    {
        var data = try JSONEncoder().encode(document)
        defer { data.resetBytes(in: 0..<data.count) }
        guard let result = try await call(.init(kind: .save, path: path.rawValue, recording: data)).metadata else {
            throw MirrorLabUnlockMacroError.storage
        }
        return result
    }
    func manage(_ action: RecordingAction, path: MirrorLabUnlockPath) async throws {
        let kind: MirrorLabUnlockCommand.Kind =
            switch action {
            case .check: .check
            case .restore: .restore
            case .delete: .delete
            }
        guard try await call(.init(kind: kind, path: path.rawValue)).metadata != nil else {
            throw MirrorLabUnlockMacroError.storage
        }
    }
    func delete(_ path: MirrorLabUnlockPath) async throws -> MirrorLabUnlockMetadata {
        guard let result = try await call(.init(kind: .delete, path: path.rawValue)).metadata else {
            throw MirrorLabUnlockMacroError.storage
        }
        return result
    }
    func recordingForRun(automatic: Bool) async throws -> MirrorLabUnlockMacroArchive {
        guard var data = try await call(.init(kind: .run, enabled: automatic)).recording else {
            throw MirrorLabUnlockMacroError.notConfigured
        }
        defer { data.resetBytes(in: 0..<data.count) }
        return try MirrorLabUnlockPreferences.decode(data)
    }
    static func owned(deviceID: String, store: any MirrorLabUnlockMacroStore) -> Self {
        .init { try handle($0, deviceID: deviceID, store: store, announce: {}) }
    }
    nonisolated static func handle(
        _ payload: Data, deviceID: String, store: any MirrorLabUnlockMacroStore,
        announce: () -> Void = {}
    ) throws -> Data {
        do {
            guard payload.count <= 1_500_000 else { throw MirrorLabUnlockMacroError.invalidRecording }
            var command = try JSONDecoder().decode(MirrorLabUnlockCommand.self, from: payload)
            defer {
                let count = command.recording?.count ?? 0
                command.recording?.resetBytes(in: 0..<count)
                command.recording = nil
            }
            let archive = try MirrorLabUnlockPreferences.read(deviceID: deviceID, store: store)
            defer { archive.clear() }
            switch command.kind {
            case .metadata: break
            case .automatic:
                guard let enabled = command.enabled else { throw MirrorLabUnlockMacroError.invalidRecording }
                archive.autoRunAfterWake = enabled
            case .save:
                guard let path = command.path.flatMap(MirrorLabUnlockPath.init(rawValue:)), let data = command.recording
                else { throw MirrorLabUnlockMacroError.invalidRecording }
                let document = try JSONDecoder().decode(MirrorLabUnlockMacroDocument.self, from: data)
                try document.validate()
                if let old = archive.paths.updateValue(document, forKey: path.rawValue) {
                    if archive.previous == nil { archive.previous = [:] }
                    archive.previous?[path.rawValue] = old
                }
                if archive.migrationNotice == MirrorLabUnlockMacroError.migrationUnavailable.rawValue {
                    archive.migrationNotice = nil
                }
            case .restore:
                guard let path = command.path, let old = archive.previous?[path] else {
                    throw MirrorLabUnlockMacroError.notConfigured
                }
                try old.validate()
                archive.previous?[path] = archive.paths.updateValue(old, forKey: path)
            case .check:
                guard let path = command.path, let document = archive.paths[path] else {
                    throw MirrorLabUnlockMacroError.notConfigured
                }
                guard let geometry = document.captureGeometry else { throw MirrorLabUnlockMacroError.invalidRecording }
                var packets: [RecordedUnlockPacket]
                do { packets = try geometry.packets(document, token: 1) } catch {
                    throw MirrorLabUnlockMacroError.invalidRecording
                }
                for index in packets.indices { packets[index].clear() }
            case .delete:
                guard let path = command.path.flatMap(MirrorLabUnlockPath.init(rawValue:)) else {
                    throw MirrorLabUnlockMacroError.invalidRecording
                }
                archive.paths.removeValue(forKey: path.rawValue)?.clear()
                archive.previous?.removeValue(forKey: path.rawValue)?.clear()
                if archive.paths.isEmpty { archive.autoRunAfterWake = false }
            case .run:
                guard command.enabled != true || archive.autoRunAfterWake else {
                    throw MirrorLabUnlockMacroError.cancelled
                }
                guard !archive.paths.isEmpty else { throw MirrorLabUnlockMacroError.notConfigured }
                archive.previous = nil
                var data = try JSONEncoder().encode(archive)
                defer { data.resetBytes(in: 0..<data.count) }
                return try JSONEncoder().encode(MirrorLabUnlockReply(recording: data))
            }
            if command.kind != .metadata && command.kind != .check {
                var data = try JSONEncoder().encode(archive)
                defer { data.resetBytes(in: 0..<data.count) }
                if data.count > 1_048_576, command.kind == .save, archive.previous != nil {
                    data.resetBytes(in: 0..<data.count)
                    if let path = command.path { archive.previous?.removeValue(forKey: path)?.clear() }
                    data = try JSONEncoder().encode(archive)
                }
                guard data.count <= 1_048_576 else { throw MirrorLabUnlockMacroError.recordingLimit }
                try store.save(data, deviceID: deviceID)
                announce()
            }
            return try JSONEncoder().encode(MirrorLabUnlockReply(metadata: .init(archive)))
        } catch {
            return try JSONEncoder().encode(
                MirrorLabUnlockReply(failure: ((error as? MirrorLabUnlockMacroError) ?? .storage).rawValue))
        }
    }
}
