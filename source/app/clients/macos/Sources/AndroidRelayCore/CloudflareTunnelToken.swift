import Darwin
import Foundation

public struct CloudflareTunnelToken: Sendable, Equatable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
{
    public enum ValidationError: Error, Sendable, Equatable { case empty, tooLong, notAToken, ambiguous }
    public enum StoreError: Error, Sendable, Equatable { case unwritable }

    fileprivate let value: String
    public let tunnelID: UUID

    public static let maximumInputLength = 8_192

    public init(parsing input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ValidationError.empty }
        guard trimmed.utf8.count <= Self.maximumInputLength else { throw ValidationError.tooLong }
        var found: [String: UUID] = [:]
        for word in trimmed.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if let id = Self.tunnelID(candidate) { found[candidate] = id }
        }
        guard found.count <= 1 else { throw ValidationError.ambiguous }
        guard let match = found.first else { throw ValidationError.notAToken }
        value = match.key
        tunnelID = match.value
    }

    public var description: String { "CloudflareTunnelToken(tunnel: \(tunnelID.uuidString.lowercased()), <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["tunnelID": tunnelID]) }

    public func write(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch { throw StoreError.unwritable }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid()
        else { throw StoreError.unwritable }
        if info.st_mode & 0o077 != 0, chmod(directory.path, 0o700) != 0 { throw StoreError.unwritable }
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            info.st_uid == getuid(), info.st_mode & 0o077 == 0
        else { throw StoreError.unwritable }
        let temporary = directory.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.unwritable }
        var written = false
        defer { if !written { unlink(temporary.path) } }
        let bytes = Array(value.utf8)
        var offset = 0
        let ok: Bool = {
            defer { Darwin.close(fd) }
            guard fchmod(fd, 0o600) == 0 else { return false }
            while offset < bytes.count {
                let count = bytes.withUnsafeBytes {
                    Darwin.write(fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset)
                }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return fsync(fd) == 0
        }()
        guard ok, rename(temporary.path, url.path) == 0 else { throw StoreError.unwritable }
        written = true
    }

    @discardableResult public static func backUp(_ url: URL) throws -> URL {
        let backup = backupFile(for: url)
        try load(from: url).write(to: backup)
        return backup
    }

    public static func backupFile(for url: URL) -> URL { url.appendingPathExtension("bak") }

    @discardableResult public static func removeBackup(of url: URL) -> Bool {
        let backup = backupFile(for: url)
        var info = stat()
        guard lstat(backup.path, &info) == 0 else { return errno == ENOENT }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return false }
        return unlink(backup.path) == 0
    }

    public static func load(from url: URL) throws -> CloudflareTunnelToken {
        let bytes = try RelayPrivateFile.read(url, limit: maximumInputLength)
        guard let text = String(data: bytes, encoding: .utf8) else { throw ValidationError.notAToken }
        let token = try CloudflareTunnelToken(parsing: text)
        guard token.value == text.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ValidationError.notAToken
        }
        return token
    }

    private static func tunnelID(_ word: String) -> UUID? {
        guard (64...4_096).contains(word.utf8.count),
            word.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                    || [43, 47, 61, 45, 95].contains($0)
            })
        else { return nil }
        struct Payload: Decodable {
            let a: String
            let t: String
            let s: String
        }
        guard let data = decode(word),
            let payload = try? JSONDecoder().decode(Payload.self, from: data),
            payload.a.utf8.count == 32,
            payload.a.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            let id = UUID(uuidString: payload.t),
            let secret = decode(payload.s), secret.count >= 16
        else { return nil }
        return id
    }

    private static func decode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.hasSuffix("=") { base64.removeLast() }
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}
