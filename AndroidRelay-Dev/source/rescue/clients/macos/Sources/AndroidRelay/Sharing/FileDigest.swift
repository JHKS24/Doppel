import AndroidRelayCore
import CryptoKit
import Foundation

struct FileDigest: Sendable {
    static let readChunkByteCount = 1_048_576
    let byteCount: Int64
    let sha256: String

    static func read(_ url: URL) throws -> FileDigest {
        let handle = try TransferContract.openRegularFile(at: url, maximumBytes: TransferContract.maximumFileBytes)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let data = try handle.read(upToCount: readChunkByteCount), !data.isEmpty {
            try Task.checkCancellation()
            bytes += Int64(data.count)
            guard bytes <= TransferContract.maximumFileBytes else { throw TransferContractError.fileTooLarge(bytes) }
            hash.update(data: data)
        }
        return FileDigest(byteCount: bytes, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    func matches(_ manifest: SharedFileManifest) -> Bool {
        byteCount == manifest.byteCount && sha256 == manifest.sha256
    }
}
