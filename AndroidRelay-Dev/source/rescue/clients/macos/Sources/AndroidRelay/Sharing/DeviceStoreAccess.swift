import AndroidRelayCore
import CryptoKit
import Foundation

enum DeviceStoreAccessError: Error, Equatable, Sendable { case removed }

struct DeviceStoreAccess: Sendable {
    let root: URL
    private final class Gate: @unchecked Sendable {
        let lock = NSRecursiveLock()
        var writers: [String: [UUID: (@Sendable () -> Void)]] = [:]
        var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    }
    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var gates: [String: Gate] = [:]
    }
    private static let registry = Registry()
    private var gate: Gate {
        Self.registry.lock.withLock {
            let key = root.standardizedFileURL.path
            if let value = Self.registry.gates[key] { return value }
            let value = Gate()
            Self.registry.gates[key] = value
            return value
        }
    }
    private func marker(_ device: String) -> URL {
        let hash = V2Bytes.hex(Data(SHA256.hash(data: Data(device.utf8))))
        return root.appendingPathComponent(".removed-" + hash)
    }
    private func identity(_ device: String) -> String { marker(device).standardizedFileURL.path }
    func locked<T>(_ body: () throws -> T) rethrows -> T { try gate.lock.withLock(body) }
    func whileIdle<T>(_ body: () throws -> T) throws -> T {
        try locked {
            guard gate.writers.values.allSatisfy({ $0.isEmpty }) else { throw BulkTransferError.remote(.busy) }
            return try body()
        }
    }
    func check(_ device: String) throws {
        if FileManager.default.fileExists(atPath: marker(device).path) { throw DeviceStoreAccessError.removed }
    }
    func write<T>(_ device: String, _ body: () throws -> T) throws -> T {
        try locked {
            try check(device)
            return try body()
        }
    }
    func begin(_ device: String) throws -> UUID {
        try write(device) {
            let token = UUID()
            gate.writers[identity(device), default: [:]][token] = {}
            return token
        }
    }
    func bind(_ device: String, token: UUID, stop: @escaping @Sendable () -> Void) throws {
        do { try write(device) { gate.writers[identity(device)]?[token] = stop } } catch {
            stop()
            throw error
        }
    }
    func end(_ device: String, token: UUID) {
        let callbacks = locked { () -> [CheckedContinuation<Void, Never>] in
            let key = identity(device)
            gate.writers[key]?[token] = nil
            guard gate.writers[key]?.isEmpty == true else { return [] }
            gate.writers[key] = nil
            return gate.waiters.removeValue(forKey: key) ?? []
        }
        callbacks.forEach { $0.resume() }
    }
    func fence(_ device: String) throws {
        let stops = try locked { () -> [@Sendable () -> Void] in
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileTransferJournal.atomic(Data(), to: marker(device))
            return Array(gate.writers[identity(device), default: [:]].values)
        }
        stops.forEach { $0() }
    }
    func fenceAndDrain(_ device: String) async throws {
        try fence(device)
        await withCheckedContinuation { continuation in
            locked {
                let key = identity(device)
                if gate.writers[key]?.isEmpty != false {
                    continuation.resume()
                } else {
                    gate.waiters[key, default: []].append(continuation)
                }
            }
        }
    }
    func resumeAfterPairing(_ device: String) throws {
        try locked {
            guard gate.writers[identity(device)]?.isEmpty != false else { throw DeviceStoreAccessError.removed }
            let path = marker(device)
            if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
        }
    }
}
