import AndroidRelayCore
import CryptoKit
import Foundation

actor FilePreviewStorage {
    nonisolated let directory: URL
    nonisolated let partial: URL
    private var handle: FileHandle?
    nonisolated static func transferJournal(for destination: URL) -> FileTransferJournal {
        FileTransferJournal(
            root: destination.deletingLastPathComponent().appendingPathComponent("transfer-state", isDirectory: true))
    }
    init() {
        directory = AppTemporaryFiles.url(prefix: "AndroidRelay-Preview-")
        partial = directory.appendingPathComponent("image.part")
    }
    func prepare() throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        guard
            FileManager.default.createFile(
                atPath: partial.path, contents: nil,
                attributes: [.posixPermissions: 0o600])
        else { throw ProductError.invalidFile }
        handle = try FileHandle(forWritingTo: partial)
    }
    func write(_ chunk: ProductChunk, at offset: Int64, maximumLength: Int) throws {
        try Task.checkCancellation()
        guard let handle, chunk.offset == offset, !chunk.data.isEmpty, chunk.data.count <= maximumLength,
            SHA256.hash(data: chunk.data).map({ String(format: "%02x", $0) }).joined() == chunk.sha256
        else { throw ProductError.hashMismatch }
        try handle.write(contentsOf: chunk.data)
    }
    func finish(_ file: ProductFile) throws -> URL {
        try Task.checkCancellation()
        try handle?.close()
        handle = nil
        let digest = try FileDigest.read(partial)
        guard digest.byteCount == file.size, digest.sha256 == file.sha256 else { throw ProductError.hashMismatch }
        try Task.checkCancellation()
        let saved = try ReceivedFileCommit.publish(staged: partial, directory: directory, name: file.name)
        try? FileManager.default.removeItem(at: partial)
        return saved
    }
    func discard() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: directory)
    }
}
