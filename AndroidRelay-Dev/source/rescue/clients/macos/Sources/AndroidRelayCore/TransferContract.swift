import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum TransferContract {
    public static let maximumClipboardCharacters = ProtocolLimits.maxClipboardBytes
    public static let maximumFileBytes: Int64 = 2 * 1_024 * 1_024 * 1_024

    public static func boundedClipboardText(_ text: String) -> String {
        text.utf8.count <= ProtocolLimits.maxClipboardBytes ? text : ""
    }

    public static func safeFileName(_ value: String) -> String {
        let leaf = value.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? ""
        let scalars = leaf.unicodeScalars.map { scalar -> Character in
            if scalar.value < 32 || scalar == "/" || scalar == ":" || scalar == "\\" {
                return "_"
            }
            return Character(String(scalar))
        }
        let cleaned = String(scalars)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "file" : cleaned
        return String(fallback.prefix(180))
    }

    public static func isValidTransferID(_ value: String) -> Bool {
        guard let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString.caseInsensitiveCompare(value) == .orderedSame
    }

    public static func isValidSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (97...102).contains(scalar.value) || (65...70).contains(scalar.value)
        }
    }

    public static func fileSize(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize else {
            throw TransferContractError.notRegularFile
        }
        let value = Int64(size)
        guard value <= maximumFileBytes else { throw TransferContractError.fileTooLarge(value) }
        return value
    }

    public static func sha256(at url: URL) throws -> String {
        let handle = try openRegularFile(at: url, maximumBytes: maximumFileBytes)
        defer { try? handle.close() }
        var hasher = SHA256()
        var bytes: Int64 = 0
        while let chunk = try handle.read(upToCount: 1_024 * 1_024), !chunk.isEmpty {
            try Task.checkCancellation()
            bytes += Int64(chunk.count)
            guard bytes <= maximumFileBytes else { throw TransferContractError.fileTooLarge(bytes) }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func openRegularFile(at url: URL, maximumBytes: Int64) throws -> FileHandle {
        try Task.checkCancellation()
        guard url.isFileURL, maximumBytes >= 0 else { throw TransferContractError.notRegularFile }
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        }
        guard descriptor >= 0 else { throw TransferContractError.notRegularFile }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), metadata.st_size >= 0 else {
            close(descriptor)
            throw TransferContractError.notRegularFile
        }
        guard metadata.st_size <= maximumBytes else {
            close(descriptor)
            throw TransferContractError.fileTooLarge(Int64(metadata.st_size))
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}

public enum TransferContractError: LocalizedError, Sendable {
    case notRegularFile
    case fileTooLarge(Int64)
    case invalidMetadata
    case checksumMismatch

    public var errorDescription: String? {
        switch self {
        case .notRegularFile:
            L10n.render("일반 파일만 보낼 수 있어요.")
        case .fileTooLarge(let bytes):
            L10n.render("파일이 전송 한도(2 GB)를 넘어요: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
        case .invalidMetadata:
            L10n.render("Android가 보낸 파일 정보가 올바르지 않아요.")
        case .checksumMismatch:
            L10n.render("보낸 파일의 SHA-256이 원본과 일치하지 않아요.")
        }
    }
}
