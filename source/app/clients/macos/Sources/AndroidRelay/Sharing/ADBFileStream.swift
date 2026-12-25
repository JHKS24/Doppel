import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

protocol ADBFileStreaming: Sendable {
    func transferDeviceID(client: ADBSharingClient) async throws -> String
    func bulkConnection(client: ADBSharingClient, transferID: String) async throws -> BulkTransferConnection?
    func runSecure(
        client: ADBSharingClient, file: SharedFileManifest, input: URL?, output: URL?,
        onProgress: @escaping @Sendable (Int64) -> Void) async throws
    func run(executableURL: URL, arguments: [String], input: URL?, output: URL?) async throws
    func run(
        executableURL: URL, arguments: [String], input: URL?, output: URL?,
        onProgress: @escaping @Sendable (Int64) -> Void) async throws
}

extension ADBFileStreaming {
    func run(executableURL: URL, arguments: [String], input: URL?, output: URL?) async throws {
        throw SharingError.invalidManifest
    }
    func transferDeviceID(client: ADBSharingClient) async throws -> String { client.serial }
    func bulkConnection(client: ADBSharingClient, transferID: String) async throws -> BulkTransferConnection? { nil }
    func runSecure(
        client: ADBSharingClient, file: SharedFileManifest, input: URL?, output: URL?,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try await run(
            executableURL: client.executableURL, arguments: [], input: input, output: output, onProgress: onProgress)
    }

    func run(
        executableURL: URL, arguments: [String], input: URL?, output: URL?,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try await run(executableURL: executableURL, arguments: arguments, input: input, output: output)
    }
}

struct ADBFileStream: ADBFileStreaming {
    func transferDeviceID(client: ADBSharingClient) async throws -> String {
        try await LocalBridgePool.shared.pairingIdentity(adbURL: client.executableURL, serial: client.serial)
    }
    func bulkConnection(client: ADBSharingClient, transferID: String) async throws -> BulkTransferConnection? {
        try await LocalBridgePool.shared.bulkConnection(
            adbURL: client.executableURL, serial: client.serial, transferID: transferID)
    }
    func runSecure(
        client: ADBSharingClient, file: SharedFileManifest, input: URL?, output: URL?,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let task = Task.detached {
            try file.validate()
            var gate = FileProgressPublicationGate()
            onProgress(0)
            if let input, output == nil {
                let offer: ProductReceipt = try await client.product(
                    "transferStatus", parameters: ["id": file.transferID])
                var progress = try ProductTransferProgress(
                    uploadID: file.transferID, totalBytes: file.byteCount, offer: offer)
                let handle = try FileHandle(forReadingFrom: input)
                defer { try? handle.close() }
                try handle.seek(toOffset: progress.validatedFileOffset())
                while !progress.isComplete {
                    try Task.checkCancellation()
                    let data = try handle.read(upToCount: progress.nextChunkByteCount) ?? Data()
                    guard !data.isEmpty else { throw SharingError.fileChanged }
                    let checksum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let receipt: ProductReceipt = try await client.product(
                        "put",
                        parameters: [
                            "id": file.transferID,
                            "offset": String(progress.offset), "data": data.base64EncodedString(), "sha256": checksum,
                        ])
                    try progress.acceptUploadReceipt(receipt, sentByteCount: data.count)
                    if gate.shouldPublish(bytes: progress.offset, total: file.byteCount) { onProgress(progress.offset) }
                }
            } else if let output, input == nil {
                let fd = open(output.path, O_WRONLY | O_NOFOLLOW | O_TRUNC)
                guard fd >= 0 else { throw SharingError.invalidFileName }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                var info = stat()
                guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                    throw SharingError.invalidFileName
                }
                var progress = try ProductTransferProgress(downloadID: file.transferID, totalBytes: file.byteCount)
                var hash = SHA256()
                while !progress.isComplete {
                    try Task.checkCancellation()
                    let length = progress.nextChunkByteCount
                    let chunk: ProductChunk = try await client.product(
                        "get",
                        parameters: [
                            "id": file.transferID,
                            "offset": String(progress.offset), "length": String(length),
                        ])
                    try progress.acceptDownloadChunk(chunk, requestedByteCount: length)
                    hash.update(data: chunk.data)
                    try handle.write(contentsOf: chunk.data)
                    if gate.shouldPublish(bytes: progress.offset, total: file.byteCount) { onProgress(progress.offset) }
                }
                try handle.synchronize()
                guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
                    throw SharingError.verificationFailed
                }
            } else {
                throw SharingError.invalidManifest
            }
            try Task.checkCancellation()
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

}
