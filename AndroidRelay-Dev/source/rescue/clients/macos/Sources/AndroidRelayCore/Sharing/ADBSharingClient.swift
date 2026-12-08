import Foundation
import CryptoKit

public struct ADBSharingClient: Sendable {
    public let executableURL: URL
    public let serial: String
    private let runner: any CommandRunning
    public init(executableURL: URL, serial: String, runner: any CommandRunning = LiveCommandRunner()) {
        self.executableURL = executableURL; self.serial = serial; self.runner = runner
    }
    public func product<T: Decodable & Sendable>(_ action: String, parameters: [String: String] = [:]) async throws -> T {
        try await ADBClient(executableURL: executableURL, runner: runner).product(
            ProductRequest(action: action, parameters: parameters, target: ""), serial: serial)
    }
    public func clipboard() async throws -> SharedClipboardSnapshot {
        let value: ProductClipboard = try await product("clipboardGet")
        return try Self.clipboardSnapshot(value)
    }
    public func clipboardLease() async throws -> LocalClipboardSessionLease {
        let transport = runner.localProductTransport ?? LocalBridgePool.shared
        guard let leasing = transport as? any LocalClipboardSessionLeasing else { throw ProductError.notConnected }
        return try await leasing.clipboardLease(adbURL: executableURL, serial: serial)
    }
    public func clipboard(on lease: LocalClipboardSessionLease) async throws -> SharedClipboardSnapshot {
        let bytes = try await lease.request(ProductRequest(action: "clipboardGet", target: lease.identity.deviceID))
        let value = try JSONDecoder().decode(ProductReply.self, from: bytes).decode(ProductClipboard.self)
        return try Self.clipboardSnapshot(value)
    }
    private static func clipboardSnapshot(_ value: ProductClipboard) throws -> SharedClipboardSnapshot {
        guard !value.text.isEmpty else { return SharedClipboardSnapshot(schemaVersion: 1, clipboard: nil) }
        guard let time = value.createdAtMilliseconds, time > 0 else { throw SharingError.unavailable }
        let hex = SHA256.hash(data: Data(String(value.revision).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let chars = Array(hex)
        let id = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(chars[$0]) }.joined(separator: "-")
        let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "eventID": id,
            "revision": value.revision, "text": value.text, "createdAtMilliseconds": time])
        var clipboard = try JSONDecoder().decode(SharedClipboard.self, from: bytes)
        clipboard.oneTimeSensitive = value.oneTimeSensitive
        clipboard.createdAtMacMilliseconds = value.createdAtMacMilliseconds
        try clipboard.validate()
        return SharedClipboardSnapshot(schemaVersion: 1, clipboard: clipboard)
    }
    @discardableResult public func sendClipboard(_ value: SharedClipboard) async throws -> ProductClipboard {
        try value.validate()
        return try await product("clipboardSet", parameters: ["text": value.text,
            "revision": String(value.revision ?? 0), "observedAtMacMilliseconds": String(value.createdAtMilliseconds)])
    }
    public func acknowledgeClipboard(_ value: SharedClipboard, outcome: V2ClipboardOutcome = .applied) async throws {
        let parameters = try Self.clipboardAckParameters(value, outcome: outcome)
        let _: ProductReceipt = try await product("clipboardAck", parameters: parameters)
    }
    public func acknowledgeClipboard(_ value: SharedClipboard, on lease: LocalClipboardSessionLease,
                                     outcome: V2ClipboardOutcome = .applied) async throws {
        let parameters = try Self.clipboardAckParameters(value, outcome: outcome)
        let bytes = try await lease.request(ProductRequest(action: "clipboardAck", parameters: parameters, target: lease.identity.deviceID))
        let _: ProductReceipt = try JSONDecoder().decode(ProductReply.self, from: bytes).decode(ProductReceipt.self)
    }
    private static func clipboardAckParameters(_ value: SharedClipboard, outcome: V2ClipboardOutcome) throws -> [String: String] {
        guard let revision = value.revision else { throw SharingError.clipboardChanged }
        var parameters = ["revision": String(revision)]
        if value.oneTimeSensitive == true { parameters["oneTimeSensitive"] = "true"; parameters["outcome"] = outcome.rawValue }
        return parameters
    }
    public func outbox() async throws -> [SharedFileManifest] {
        let list: ProductFiles = try await product("files")
        let files = try list.files.map {
            try SharedFileManifest(transferID: $0.id, name: $0.name, byteCount: $0.size, sha256: $0.sha256, mimeType: $0.mime)
        }
        guard Set(files.map { $0.id.lowercased() }).count == files.count else { throw SharingError.invalidManifest }
        return files
    }
    public func prepare(_ file: SharedFileManifest) async throws {
        try file.validate()
        let receipt: ProductReceipt = try await product("offer", parameters: ["id": file.transferID,
            "name": file.name, "size": String(file.byteCount), "sha256": file.sha256, "mime": file.mimeType])
        _ = try ProductTransferProgress(uploadID: file.transferID, totalBytes: file.byteCount, offer: receipt)
    }
    public func commit(_ file: SharedFileManifest) async throws {
        let receipt: ProductReceipt = try await product("finish", parameters: ["id": file.transferID])
        guard receipt.id == file.transferID, receipt.offset == file.byteCount, receipt.state == "complete" else {
            throw SharingError.commitUncertain
        }
    }
    public func acknowledge(_ file: SharedFileManifest) async throws {
        let receipt: ProductReceipt = try await product("ackFile", parameters: ["id": file.transferID])
        try ProductTransferProgress(downloadID: file.transferID, totalBytes: file.byteCount).validateAcknowledgement(receipt)
    }
    public func cancel(_ file: SharedFileManifest) async throws {
        let _: ProductReceipt = try await product("cancel", parameters: ["id": file.transferID])
    }
}
