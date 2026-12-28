import AndroidRelayCore
import Darwin
import Foundation

final class ReceivedDestinationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var successes: [String: (stamp: [Int64], at: TimeInterval)] = [:]
    func check(
        _ directory: URL, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        probe: () throws -> Void
    ) throws {
        try lock.withLock {
            let path = directory.standardizedFileURL.path
            let before = try stamp(path)
            if let previous = successes[path], previous.stamp == before,
                now >= previous.at, now - previous.at < 30
            {
                return
            }
            successes[path] = nil
            try probe()
            if successes.count >= 32 { successes.removeAll() }
            successes[path] = (try stamp(path), now)
        }
    }
    private func stamp(_ path: String) throws -> [Int64] {
        var info = stat()
        var volume = statfs()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            statfs(path, &volume) == 0
        else { throw POSIXError(.EIO) }
        return [
            Int64(info.st_dev), Int64(bitPattern: info.st_ino), Int64(info.st_mode),
            Int64(info.st_uid), Int64(info.st_gid), Int64(info.st_flags), Int64(volume.f_flags),
            Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec),
        ]
    }
}

enum ReceivedFileCommit {
    private struct Intent: Codable {
        let name: String
        let device: Int32
        let inode: UInt64
        let size: Int64
        let birthSeconds: Int64
        let birthNanoseconds: Int64
    }
    static func recover(staged: URL, directory: URL) throws -> URL? {
        let record = staged.deletingLastPathComponent().appendingPathComponent("publication.json")
        guard FileManager.default.fileExists(atPath: record.path) else { return nil }
        let intent = try JSONDecoder().decode(Intent.self, from: Data(contentsOf: record))
        try SharingContract.validateLocalName(intent.name)
        let target = directory.appendingPathComponent(intent.name)
        var info = stat()
        guard lstat(target.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
            info.st_dev == intent.device, info.st_ino == intent.inode,
            info.st_size == intent.size, Int64(info.st_birthtimespec.tv_sec) == intent.birthSeconds,
            Int64(info.st_birthtimespec.tv_nsec) == intent.birthNanoseconds
        else { return nil }
        return target
    }
    private static let destinationProbe = ReceivedDestinationProbe()
    static func preflight(directory: URL) throws {
        try destinationProbe.check(directory) { try durableProbe(directory: directory) }
    }
    private static func durableProbe(directory: URL) throws {
        let source = directory.appendingPathComponent(".relay-probe-\(UUID().uuidString)")
        let target = directory.appendingPathComponent(".relay-probe-\(UUID().uuidString)")
        guard
            FileManager.default.createFile(
                atPath: source.path, contents: Data(),
                attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: target)
        }
        try quarantine(source)
        try publishInode(source, target)
        try syncDirectory(directory)
    }

    private static func syncDirectory(_ directory: URL) throws {
        let fd = open(directory.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
    }

    static func quarantine(_ file: URL) throws {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        let value = Data(
            String(format: "0081;%08llx;%@;", UInt64(Date().timeIntervalSince1970), RelayIdentity.current.name).utf8)
        let result = value.withUnsafeBytes { fsetxattr(fd, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        guard result == 0, fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func publishInode(_ source: URL, _ target: URL) throws {
        if link(source.path, target.path) == 0 { return }
        let failure = errno
        guard [ENOTSUP, EOPNOTSUPP, EPERM].contains(failure) else {
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        try publishByExclusiveRename(staged: source, to: target)
    }
    static func publishByExclusiveRename(staged: URL, to target: URL) throws {
        guard renamex_np(staged.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    @TaskLocal static var requiresExactName = false

    static func publish(staged: URL, directory: URL, name: String, exactName: Bool = requiresExactName) throws -> URL {
        try SharingContract.validateName(name)
        let journaled =
            staged.lastPathComponent == "body.part"
            && staged.deletingLastPathComponent().lastPathComponent.hasPrefix(".android-relay-")
        if journaled, let recovered = try recover(staged: staged, directory: directory) {
            if exactName, recovered.lastPathComponent != name { throw CocoaError(.fileWriteFileExists) }
            return recovered
        }
        try quarantine(staged)
        var info = stat()
        guard lstat(staged.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw POSIXError(.EINVAL) }
        let component = name as NSString
        let stem = component.deletingPathExtension
        let ext = component.pathExtension
        var suffix = 0
        while true {
            try Task.checkCancellation()
            let proposed = suffix == 0 ? name : "\(stem) (\(suffix))" + (ext.isEmpty ? "" : ".\(ext)")
            let target = directory.appendingPathComponent(proposed)
            if journaled {
                let intent = Intent(
                    name: proposed, device: info.st_dev, inode: info.st_ino, size: info.st_size,
                    birthSeconds: Int64(info.st_birthtimespec.tv_sec),
                    birthNanoseconds: Int64(info.st_birthtimespec.tv_nsec))
                try FileTransferJournal.atomic(
                    JSONEncoder().encode(intent),
                    to: staged.deletingLastPathComponent().appendingPathComponent("publication.json"))
            }
            do {
                try publishInode(staged, target)
                try syncDirectory(directory)
                return target
            } catch let error as POSIXError where error.code == .EEXIST {
                if exactName { throw CocoaError(.fileWriteFileExists) }
                suffix += 1
            }
        }
    }
}
