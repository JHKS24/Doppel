import AndroidRelayCore
import CryptoKit
import Foundation

struct FileDigest: Sendable {
    static let readChunkByteCount = 1_048_576
    let byteCount: Int64
    let sha256: String

    static func read(_ url: URL) throws -> FileDigest {
        let handle = try TransferContract.openRegularFile(at: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while try autoreleasepool(invoking: { () throws -> Bool in
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: readChunkByteCount), !data.isEmpty else { return false }
            bytes += Int64(data.count)
            hash.update(data: data)
            return true
        }) {}
        return FileDigest(byteCount: bytes, sha256: V2Bytes.hex(Data(hash.finalize())))
    }

    func matches(_ manifest: SharedFileManifest) -> Bool {
        byteCount == manifest.byteCount && sha256 == manifest.sha256
    }
}
