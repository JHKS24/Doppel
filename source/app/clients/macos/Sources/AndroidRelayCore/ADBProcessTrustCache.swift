import Darwin
import Foundation

final class ADBProcessTrustCache: @unchecked Sendable {
    static let shared = ADBProcessTrustCache()
    private struct FileIdentity: Equatable {
        let path: String
        let device: dev_t, inode: ino_t, size: off_t
        let modifiedSeconds: Int, modifiedNanoseconds: Int, changedSeconds: Int, changedNanoseconds: Int
        init?(_ url: URL) {
            path = url.resolvingSymlinksInPath().path
            var value = stat()
            guard stat(path, &value) == 0, value.st_mode & S_IFMT == S_IFREG else { return nil }
            device = value.st_dev
            inode = value.st_ino
            size = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec
            modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec
            changedNanoseconds = value.st_ctimespec.tv_nsec
        }
    }
    private struct Identity: Equatable {
        let owner: ADBServerHandoff.Owner
        let expected: FileIdentity, running: FileIdentity
        init?(_ owner: ADBServerHandoff.Owner, _ executable: URL) {
            guard let expected = FileIdentity(executable),
                let running = FileIdentity(URL(fileURLWithPath: owner.executable))
            else { return nil }
            self.owner = owner
            self.expected = expected
            self.running = running
        }
    }
    enum Purpose: Hashable, Sendable {
        case connection
        case retirement(hasClients: Bool)
    }
    private struct ProcessKey: Hashable {
        let pid: Int32
        let started: UInt64
        let purpose: Purpose
    }
    private final class Check: @unchecked Sendable {
        let owner: ADBServerHandoff.Owner
        let executable: URL
        let purpose: Purpose
        var waiters: [CheckedContinuation<Bool, Error>]?
        init(
            _ owner: ADBServerHandoff.Owner, _ executable: URL, _ purpose: Purpose,
            _ first: CheckedContinuation<Bool, Error>
        ) {
            self.owner = owner
            self.executable = executable
            self.purpose = purpose
            waiters = [first]
        }
    }
    private enum Admission { case start, joined, unavailable }
    private let lock = NSLock()
    private var entries: [Int32: Identity] = [:]
    private var pending: [ProcessKey: Check] = [:]
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 2) { self.timeout = timeout }

    func trusted(
        _ owner: ADBServerHandoff.Owner, executable: URL, purpose: Purpose,
        current: @escaping @Sendable (Int32) -> ADBServerHandoff.Owner?,
        validate: @escaping @Sendable (Int32, URL) -> Bool
    ) async throws -> Bool {
        let key = ProcessKey(pid: owner.pid, started: owner.started, purpose: purpose)
        return try await withCheckedThrowingContinuation { continuation in
            let check = Check(owner, executable, purpose, continuation)
            let admission = lock.withLock { () -> Admission in
                guard let job = pending[key] else {
                    pending[key] = check
                    return .start
                }
                guard job.waiters != nil, job.owner == owner, job.executable == executable else { return .unavailable }
                job.waiters?.append(continuation)
                return .joined
            }
            switch admission {
            case .joined: return
            case .unavailable:
                continuation.resume(throwing: ADBServerStartupGate.Failure.verificationTimeout)
                return
            case .start: break
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                [weak self, weak check] in
                guard let self, let check else { return }
                let waiters = self.lock.withLock {
                    defer { check.waiters = nil }
                    return check.waiters ?? []
                }
                for waiter in waiters { waiter.resume(throwing: ADBServerStartupGate.Failure.verificationTimeout) }
            }
            DispatchQueue.global(qos: .utility).async {
                let trusted = self.verify(check, current: current, validate: validate)
                let waiters = self.lock.withLock {
                    self.pending[key] = nil
                    defer { check.waiters = nil }
                    return check.waiters ?? []
                }
                for waiter in waiters { waiter.resume(returning: trusted) }
            }
        }
    }

    private func verify(
        _ check: Check, current: (Int32) -> ADBServerHandoff.Owner?,
        validate: (Int32, URL) -> Bool
    ) -> Bool {
        let owner = check.owner
        let executable = check.executable
        guard current(owner.pid) == owner, let identity = Identity(owner, executable) else {
            lock.withLock { entries[owner.pid] = nil }
            return false
        }
        let cached = lock.withLock { entries[owner.pid] == identity }
        if !cached { lock.withLock { entries[owner.pid] = nil } }
        let authenticated = cached || validate(owner.pid, executable)
        guard authenticated else { return false }
        if case .retirement(let hasClients) = check.purpose {
            guard let bundle = ADBServerHandoff.enclosingApp(owner.executable),
                ADBServerHandoff.permitsInstallationRetirement(
                    server: owner, executable: executable,
                    bundleIdentifier: Bundle(url: bundle)?.bundleIdentifier, hasClients: hasClients,
                    genuineExecutable: { authenticated })
            else { return false }
        }
        guard Identity(owner, executable) == identity, current(owner.pid) == owner else { return false }
        lock.withLock {
            if entries.count >= 16 { entries.removeAll() }
            entries[owner.pid] = identity
        }
        return true
    }
}
