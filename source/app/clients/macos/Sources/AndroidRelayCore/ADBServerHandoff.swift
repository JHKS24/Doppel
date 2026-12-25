import AppKit
import Darwin
import Foundation

enum ADBServerHandoff {
    struct Owner: Codable, Equatable, Sendable {
        let pid: Int32
        let started: UInt64
        let executable: String
    }
    struct Evidence: Equatable, Sendable {
        let server: Owner
        let legacyRunning: Bool
        let clientsBelongToDoppel: Bool
        var permitsRetirement: Bool { !legacyRunning && clientsBelongToDoppel }
    }
    struct ProcessNode: Sendable {
        let owner: Owner
        let parent: Int32
    }
    struct SocketInventory {
        let listener: Int32
        let clients: Set<Int32>
        let complete: Bool
    }
    final class LaunchCleanup: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = true
        var isPending: Bool { lock.withLock { pending } }
        func run(_ operation: () async throws -> Void) async throws {
            let claimed = lock.withLock {
                let previous = pending
                pending = false
                return previous
            }
            guard claimed else { return }
            try await operation()
        }
    }
    static let launchCleanup = LaunchCleanup()
    static func needsStartupInspection(
        port: UInt16, marker: URL, cleanup: LaunchCleanup = launchCleanup, ownsServer: Bool = false,
        currentExecutable: Bool = true
    ) -> Bool {
        cleanup.isPending || ((!ownsServer || !currentExecutable) && shouldInspect(port: port, marker: marker))
    }
    static func staleClient(
        _ node: ProcessNode, currentBundle: URL, trash: URL,
        runningBundles: Set<String>, provenOwnership: Bool = false, bundleIdentity: (URL) -> String?
    ) -> Bool {
        guard node.parent == 1, node.owner.executable.hasSuffix("/Contents/Resources/PlatformTools/adb"),
            let app = enclosingApp(node.owner.executable)?.standardizedFileURL
        else { return false }
        if app == currentBundle.standardizedFileURL {
            return provenOwnership && bundleIdentity(app) == RelayIdentity.clone.bundleIdentifier
        }
        guard !runningBundles.contains(app.path),
            app.deletingLastPathComponent().path == trash.standardizedFileURL.path,
            app.lastPathComponent == "Doppel.app" || app.lastPathComponent.hasPrefix("Doppel "),
            bundleIdentity(app) == RelayIdentity.clone.bundleIdentifier
        else { return false }
        return true
    }

    static func cleanStaleClients(port: UInt16, bundle: URL) async throws {
        guard Bundle(url: bundle)?.bundleIdentifier == RelayIdentity.clone.bundleIdentifier else { return }
        let running = await MainActor.run {
            Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
        }
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        try await ADBClientReceipt.clean(bundle: bundle, trash: trash, runningBundles: running)
        let result = try await LiveCommandRunner(timeout: 2, outputLimit: 128 * 1024).run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"), arguments: ["-nP", "-iTCP:\(port)", "-FpnT"])
        guard let sockets = socketInventory(result, port: port) else { return }
        for pid in sockets.clients {
            guard let first = process(pid),
                staleClient(
                    first, currentBundle: bundle, trash: trash,
                    runningBundles: running, bundleIdentity: { Bundle(url: $0)?.bundleIdentifier }),
                let current = process(pid), current.owner == first.owner, current.parent == 1
            else { continue }
            try await stopClient(first.owner)
        }
    }
    static func clientIsOwned(
        _ pid: Int32, bundlePrefix: String, roots: Set<Int32>,
        process: (Int32) -> ProcessNode?
    ) -> Bool {
        var next = pid
        var seen = Set<Int32>()
        var childStarted = UInt64.max
        while seen.count < 32, seen.insert(next).inserted {
            guard let node = process(next), node.owner.pid == next,
                node.owner.started <= childStarted
            else { return false }
            if next == pid, !node.owner.executable.hasPrefix(bundlePrefix) { return false }
            if roots.contains(next) { return node.owner.executable.hasPrefix(bundlePrefix) }
            guard node.parent > 1 else { return false }
            childStarted = node.owner.started
            next = node.parent
        }
        return false
    }

    static func retireIfUnclaimed(
        marker: URL, now: Date = Date(), inspect: () async throws -> Evidence?,
        stop: (Owner) async throws -> Void
    ) async throws -> Bool {
        guard let first = try await inspect(), first.permitsRetirement else { return false }
        if let data = try? Data(contentsOf: marker) {
            let saved = try? JSONDecoder().decode(Attempt.self, from: data)
            let old = saved?.owner ?? (try? JSONDecoder().decode(Owner.self, from: data))
            let at =
                saved?.at
                ?? ((try? FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate]) as? Date)
            if old == first.server, let at, now.timeIntervalSince(at) < 30 { return false }
        }
        guard
            let confirmed = try await inspect(), confirmed == first
        else { return false }
        try JSONEncoder().encode(Attempt(owner: first.server, at: now)).write(to: marker, options: .atomic)
        try await stop(first.server)
        return true
    }
    private struct Attempt: Codable {
        let owner: Owner
        let at: Date
    }

    static func stopClient(_ client: Owner) async throws {
        do { try await stop(client) } catch ADBServerStartupGate.Failure.serverConflict
            where Darwin.kill(client.pid, 0) < 0 && errno == ESRCH
        { return }
    }

    static func stop(_ server: Owner) async throws {
        guard owner(server.pid) == server else { throw ADBServerStartupGate.Failure.serverConflict(version: 41) }
        guard Darwin.kill(server.pid, SIGTERM) == 0 else {
            throw ADBServerStartupGate.Failure.serverConflict(version: 41)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while owner(server.pid) == server {
            guard ContinuousClock.now < deadline else { throw ADBServerStartupGate.Failure.serverConflict(version: 41) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static let throttle = ProbeThrottle()
    static func isPending(marker: URL) -> Bool {
        !FileManager.default.fileExists(atPath: marker.path)
    }
    static func shouldInspect(port: UInt16, marker: URL) -> Bool {
        throttle.take(port: port)
    }
    private final class ProbeThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var last: [UInt16: ContinuousClock.Instant] = [:]
        func take(port: UInt16) -> Bool {
            lock.withLock {
                let now = ContinuousClock.now
                if let previous = last[port], previous.duration(to: now) < .seconds(30) { return false }
                last[port] = now
                return true
            }
        }
    }

    static func inspect(port: UInt16, bundle: URL, executable: URL) async throws -> Evidence? {
        guard Bundle(url: bundle)?.bundleIdentifier == RelayIdentity.clone.bundleIdentifier else { return nil }
        let result = try await LiveCommandRunner(timeout: 2, outputLimit: 128 * 1024).run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"),
            arguments: ["-nP", "-iTCP:\(port)", "-FpnT"])
        guard let sockets = socketInventory(result, port: port),
            sockets.complete,
            let server = owner(sockets.listener),
            let legacy = enclosingApp(server.executable),
            server.executable.hasSuffix("/adb"),
            try await ADBProvisioningTransport.trustedProcess(
                server, executable: executable,
                purpose: .retirement(hasClients: !sockets.clients.isEmpty)),
            owner(server.pid) == server
        else { return nil }
        let apps = await MainActor.run {
            NSWorkspace.shared.runningApplications.map {
                ($0.processIdentifier, $0.bundleIdentifier, $0.executableURL?.path)
            }
        }
        let legacyRunning = apps.contains {
            $0.1 == RelayIdentity.real.bundleIdentifier
                || (legacy.standardizedFileURL != bundle.standardizedFileURL
                    && $0.2?.hasPrefix(legacy.standardizedFileURL.path + "/Contents/") == true)
        }
        let prefix = bundle.standardizedFileURL.path + "/Contents/"
        let ownIDs = [
            RelayIdentity.clone.bundleIdentifier, RelayIdentity.clone.scoped("local.androidrelay.screen"),
            RelayIdentity.clone.scoped("local.androidrelay.mirrorlab.lan"),
        ]
        let roots = Set(apps.filter { ownIDs.contains($0.1 ?? "") && $0.2?.hasPrefix(prefix) == true }.map(\.0)).union([
            getpid()
        ])
        let ownClients = sockets.clients.allSatisfy { pid in
            clientIsOwned(pid, bundlePrefix: prefix, roots: roots, process: process)
        }
        return Evidence(server: server, legacyRunning: legacyRunning, clientsBelongToDoppel: ownClients)
    }

    static func permitsInstallationRetirement(
        server: Owner, executable: URL, bundleIdentifier: String?,
        hasClients: Bool, genuineExecutable: () -> Bool
    ) -> Bool {
        if bundleIdentifier == RelayIdentity.real.bundleIdentifier { return genuineExecutable() }
        guard bundleIdentifier == RelayIdentity.clone.bundleIdentifier else { return false }
        let path = URL(fileURLWithPath: server.executable).resolvingSymlinksInPath()
        let current = executable.resolvingSymlinksInPath()
        let app = enclosingApp(path.path)
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            .resolvingSymlinksInPath()
        let replaced =
            app.map {
                $0.deletingLastPathComponent().path == trash.path
                    && ($0.lastPathComponent == "Doppel.app" || $0.lastPathComponent.hasPrefix("Doppel "))
                    && path.path.hasSuffix("/Contents/Resources/PlatformTools/adb")
            } ?? false
        return ((path == current && !hasClients) || replaced) && genuineExecutable()
    }

    static func owner(_ pid: Int32) -> Owner? {
        process(pid)?.owner
    }
    static func process(_ pid: Int32) -> ProcessNode? {
        var info = proc_bsdinfo()
        var path = [CChar](repeating: 0, count: 4096)
        let count = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(MemoryLayout<proc_bsdinfo>.size))
        }
        guard count == MemoryLayout<proc_bsdinfo>.size, info.pbi_uid == getuid(),
            path.withUnsafeMutableBytes({ proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }) > 0
        else { return nil }
        return ProcessNode(
            owner: Owner(
                pid: pid, started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec,
                executable: String(cString: path)), parent: Int32(info.pbi_ppid))
    }

    static func enclosingApp(_ path: String) -> URL? {
        guard let range = path.range(of: ".app/Contents/", options: .backwards) else { return nil }
        return URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app", isDirectory: true)
    }

    static func socketInventory(_ result: CommandResult, port: UInt16) -> SocketInventory? {
        guard result.exitCode == 0,
            result.standardError.split(whereSeparator: \.isNewline).allSatisfy({ line in
                line.hasPrefix("lsof: WARNING: can't stat() ") && line.contains(" file system ")
                    || line.trimmingCharacters(in: .whitespaces) == "Output information may be incomplete."
            })
        else { return nil }
        return parseSockets(result.standardOutput, port: port)
    }

    static func parseSockets(_ text: String, port: UInt16) -> SocketInventory? {
        var pid: Int32?
        var endpoints: [(Int32, String)] = []
        var listeners = Set<Int32>()
        for line in text.split(separator: "\n") {
            if line.first == "p" {
                pid = Int32(line.dropFirst())
                if pid == nil { return nil }
            }
            if line.first == "n" {
                guard let pid else { return nil }
                endpoints.append((pid, String(line.dropFirst())))
            }
            if line == "TST=LISTEN" {
                guard let pid else { return nil }
                listeners.insert(pid)
            }
        }
        guard listeners.count == 1, let listener = listeners.first else { return nil }
        let serverEndpoints = endpoints.filter { $0.0 == listener }.map(\.1)
        let bindings = serverEndpoints.filter { !$0.contains("->") }
        guard !bindings.isEmpty, bindings.allSatisfy({ ["127.0.0.1:\(port)", "[::1]:\(port)"].contains($0) }) else {
            return nil
        }
        var complete = true
        for endpoint in serverEndpoints where endpoint.contains("->") {
            let parts = endpoint.components(separatedBy: "->")
            guard parts.count == 2 else { return nil }
            if !endpoints.contains(where: { $0.0 != listener && $0.1 == parts[1] + "->" + parts[0] }) {
                complete = false
            }
        }
        var clients = Set<Int32>()
        for (pid, endpoint) in endpoints where pid != listener {
            guard endpoint.contains("->"), endpoint.hasSuffix(":\(port)") else { return nil }
            clients.insert(pid)
        }
        return .init(listener: listener, clients: clients, complete: complete)
    }
}
