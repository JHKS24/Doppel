import Darwin
import Foundation

enum ADBServerOwnership {
    struct Receipt: Codable, Equatable {
        let owner: ADBServerHandoff.Owner
        let port: UInt16
        let settings: [String: String]
        func matches(_ process: ADBServerHandoff.Owner?, port: UInt16, settings: [String: String]) -> Bool {
            guard let process else { return false }
            return self.port == port && self.settings == settings
                && owner.pid == process.pid && owner.started == process.started
        }
        func probeOwnership(port: UInt16, settings: [String: String], executable: URL) -> Bool? {
            guard self.port == port, self.settings == settings,
                owner.executable == executable.resolvingSymlinksInPath().path
            else { return nil }
            return true
        }
    }
    static func settings(_ environment: [String: String]) -> [String: String] {
        let keys = [
            "HOME", "ANDROID_USER_HOME", "ADB_SERVER_SOCKET", "ADB_MDNS", "ADB_MDNS_AUTO_CONNECT",
            "ADB_USB", "ADB_LIBUSB", "ADB_EMU", "ADB_TCP_KEEPALIVE_INTERVAL",
        ]
        return environment.filter { keys.contains($0.key) }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: [URL: Receipt] = [:]
    static func cachedProbeOwnership(_ file: URL, port: UInt16, environment: [String: String], executable: URL) -> Bool?
    {
        lock.withLock { cached[file] }?.probeOwnership(
            port: port, settings: settings(environment), executable: executable)
    }
    static func trustIdentity(key: URL) -> String? {
        guard let metadata = try? FileManager.default.attributesOfItem(atPath: key.path),
            metadata[.type] as? FileAttributeType == .typeRegular,
            let inode = metadata[.systemFileNumber] as? NSNumber,
            let size = metadata[.size] as? NSNumber, size.intValue > 0,
            let modified = metadata[.modificationDate] as? Date
        else { return nil }
        return "key:\(inode):\(size):\(modified.timeIntervalSince1970)"
    }
    static func listenerOwner(port: UInt16) -> ADBServerHandoff.Owner? {
        let requested = proc_listallpids(nil, 0)
        guard requested >= 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: max(32, Int(requested) + 32))
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count >= 0, Int(count) < pids.count else { return nil }
        var found: ADBServerHandoff.Owner?
        for pid in pids.prefix(Int(count)) where pid > 0 {
            guard ownsListener(pid, port: port), let owner = ADBServerHandoff.owner(pid) else { continue }
            guard found == nil else { return nil }
            found = owner
        }
        return found
    }
    static func owns(
        _ file: URL, port: UInt16, environment: [String: String],
        executable: URL? = ToolDiscovery.locate(.adb)
    ) async throws -> Bool {
        guard let executable else { return false }
        let expected = settings(environment)
        func matches(_ receipt: Receipt) async throws -> Bool {
            guard let process = ADBServerHandoff.owner(receipt.owner.pid),
                receipt.matches(process, port: port, settings: expected), ownsListener(process.pid, port: port),
                try await ADBProvisioningTransport.trustedProcess(process, executable: executable),
                ADBServerHandoff.owner(process.pid) == process
            else { return false }
            return ownsListener(process.pid, port: port)
        }
        let saved = lock.withLock { cached[file] }
        do {
            if let saved, try await matches(saved) { return true }
        } catch {
            lock.withLock { if cached[file] == saved { cached[file] = nil } }
            throw error
        }
        lock.withLock { if cached[file] == saved { cached[file] = nil } }
        guard let data = try? Data(contentsOf: file),
            let receipt = try? JSONDecoder().decode(Receipt.self, from: data), saved != receipt,
            try await matches(receipt)
        else { return false }
        lock.withLock { cached[file] = receipt }
        return true
    }
    static func isCurrentExecutable(_ file: URL, executable: URL) -> Bool {
        guard let receipt = lock.withLock({ cached[file] }),
            let running = ADBServerHandoff.owner(receipt.owner.pid),
            running.started == receipt.owner.started
        else { return false }
        return running.executable == executable.resolvingSymlinksInPath().path
    }
    static func ownsListener(_ pid: Int32, port: UInt16) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0, size <= 1_048_576 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 32)
        let count = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return false }
        for fd in fds.prefix(Int(count) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let read = withUnsafeMutablePointer(to: &socket) {
                proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, $0, Int32(MemoryLayout<socket_fdinfo>.size))
            }
            guard read == MemoryLayout<socket_fdinfo>.size, socket.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            if tcp.tcpsi_state == TSI_S_LISTEN && UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).bigEndian == port
            {
                return true
            }
        }
        return false
    }
    static func record(
        _ file: URL, port: UInt16, executable: URL, startedAfter: UInt64,
        environment: [String: String]
    ) async throws {
        guard let owner = listenerOwner(port: port), owner.started >= startedAfter,
            owner.executable == executable.resolvingSymlinksInPath().path
        else {
            throw ADBServerStartupGate.Failure.serverConflict(version: 41)
        }
        let trusted = try await ADBProvisioningTransport.trustedProcess(owner, executable: executable)
        guard ADBServerHandoff.owner(owner.pid) == owner, ownsListener(owner.pid, port: port) else {
            throw ADBServerStartupGate.Failure.serverConflict(version: 41)
        }
        guard trusted else { throw ADBServerStartupGate.Failure.serverConflict(version: 41, unverifiedTool: true) }
        let receipt = Receipt(owner: owner, port: port, settings: settings(environment))
        try JSONEncoder().encode(receipt).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        lock.withLock { cached[file] = receipt }
    }
}
