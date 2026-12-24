import Darwin
import Foundation

public enum RelayEnrollmentUnavailableReason: String, Sendable, Equatable {
    case notConfigured, hostNotInstalled, hostUnmanaged, hostNeedsRepair, hostStopped, hostStatusUnavailable
    case keyMissing, keySymlink, keyNotRegular, keyNotOwned, keyPermissions, keySize, keyEncoding, keyUnreadable
    case relayUnreachable, invalidRelayResponse, hostChanged
}

public enum RelayEnrollmentAvailability: Sendable, Equatable {
    case checking, ready, relayUpdateRequired
    case unavailable(RelayEnrollmentUnavailableReason)
}

public enum RelayAdmissionKeyFile {
    public static func load(from url: URL) throws -> Data {
        try load(from: url, ownedBy: getuid())
    }

    static func load(from url: URL, ownedBy owner: uid_t) throws -> Data {
        let bytes = try RelayPrivateFile.read(url, limit: 44, owner: owner)
        let encoded = bytes.last == 10 ? bytes.dropLast() : bytes[...]
        guard encoded.count == 43 else { throw RelayAdmissionError.unavailable(.keySize) }
        guard
            encoded.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || $0 == 45 || $0 == 95
            }),
            let text = String(data: encoded, encoding: .utf8),
            let key = Data(
                base64Encoded: text.replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/") + "="), key.count == 32,
            key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == text
        else { throw RelayAdmissionError.unavailable(.keyEncoding) }
        return key
    }
}

enum RelayPrivateFile {
    static func read(_ url: URL, limit: Int, owner: uid_t = getuid()) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            throw RelayAdmissionError.unavailable(
                errno == ENOENT ? .keyMissing : errno == ELOOP ? .keySymlink : .keyUnreadable)
        }
        defer { Darwin.close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw RelayAdmissionError.unavailable(.keyUnreadable) }
        guard before.st_mode & S_IFMT == S_IFREG else { throw RelayAdmissionError.unavailable(.keyNotRegular) }
        guard before.st_uid == owner else { throw RelayAdmissionError.unavailable(.keyNotOwned) }
        guard before.st_mode & 0o7777 == 0o600, before.st_nlink == 1 else {
            throw RelayAdmissionError.unavailable(.keyPermissions)
        }
        guard before.st_size > 0, before.st_size <= limit else { throw RelayAdmissionError.unavailable(.keySize) }
        var bytes = [UInt8](repeating: 0, count: Int(before.st_size) + 1)
        var count = 0
        while count < bytes.count {
            let received = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(fd, buffer.baseAddress!.advanced(by: count), buffer.count - count)
            }
            if received < 0, errno == EINTR { continue }
            guard received >= 0 else { throw RelayAdmissionError.unavailable(.keyUnreadable) }
            if received == 0 { break }
            count += received
        }
        var after = stat()
        var path = stat()
        guard count == before.st_size, fstat(fd, &after) == 0, lstat(url.path, &path) == 0,
            after.st_dev == path.st_dev, after.st_ino == path.st_ino,
            after.st_mode == before.st_mode, after.st_uid == owner, after.st_nlink == 1,
            after.st_size == before.st_size,
            after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
            after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
            after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
            after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
        else { throw RelayAdmissionError.unavailable(.hostChanged) }
        return Data(bytes.prefix(count))
    }
}
