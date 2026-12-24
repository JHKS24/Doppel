import Darwin
import Foundation

public final class AppLifecycleJournal: @unchecked Sendable {
    public enum StartupFailure: String, Codable, Sendable {
        case instanceLock, parentNotFound, parentOpen, persistence
    }
    public enum SupervisorFailure: String, Codable, Sendable { case supervisorLaunch }
    public struct State: Codable, Equatable, Sendable {
        public var runID: UUID?
        public var pid: Int32?
        public var running = false
        public var unexpectedExit = false
        public var startupFailure: StartupFailure?
        public var supervisorFailure: SupervisorFailure?
        public var automaticRelaunch = false
        public var relaunchStopped = false
        public var restartTimes: [TimeInterval] = []
        public init() {}
    }
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Runtime/lifecycle-v1.json")
    }
    private let url: URL
    public init(url: URL = AppLifecycleJournal.defaultURL) { self.url = url }
    public func read() throws -> State { try transaction { _ in } }
    @discardableResult public func begin(pid: Int32 = getpid()) throws -> State {
        try transaction {
            if $0.running { $0.unexpectedExit = true }
            $0.runID = UUID()
            $0.pid = pid
            $0.running = true
        }
    }
    public func finish(runID: UUID) throws {
        _ = try transaction {
            if $0.runID == runID {
                $0.running = false
                $0.restartTimes = []
            }
        }
    }
    public func finishReplacement(terminatedPID: Int32) throws {
        _ = try transaction {
            guard $0.pid == terminatedPID else { return }
            $0.running = false
            $0.restartTimes = []
        }
    }
    public func acknowledge() throws {
        _ = try transaction {
            $0.unexpectedExit = false
            $0.startupFailure = nil
            $0.supervisorFailure = nil
        }
    }
    public func record(_ failure: StartupFailure) throws {
        _ = try transaction { $0.startupFailure = failure }
    }
    public func recordSupervisorFailure(_ failure: SupervisorFailure) throws {
        _ = try transaction { $0.supervisorFailure = failure }
    }
    public func setAutomaticRelaunch(_ enabled: Bool) throws {
        _ = try transaction {
            $0.automaticRelaunch = enabled
            if enabled {
                $0.restartTimes = []
                $0.relaunchStopped = false
                $0.supervisorFailure = nil
            }
        }
    }
    public func admitRelaunch(terminatedPID: Int32, now: TimeInterval = Date().timeIntervalSince1970) throws -> Bool {
        var admitted = false
        _ = try transaction {
            guard $0.running, $0.pid == terminatedPID, $0.automaticRelaunch else { return }
            $0.unexpectedExit = true
            $0.restartTimes.removeAll { now >= $0 && now - $0 > 600 }
            guard !$0.relaunchStopped, $0.restartTimes.count < 2 else {
                $0.relaunchStopped = true
                return
            }
            $0.restartTimes.append(now)
            admitted = true
        }
        return admitted
    }
    private func transaction(_ change: (inout State) throws -> Void) throws -> State {
        let manager = FileManager.default
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(url.appendingPathExtension("lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer {
            flock(fd, LOCK_UN)
            Darwin.close(fd)
        }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        var state = State()
        if manager.fileExists(atPath: url.path) {
            let meta = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 16_384 else {
                throw V2Error.invalid
            }
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
            guard state.restartTimes.count <= 2 else { throw V2Error.invalid }
        }
        let before = state
        try change(&state)
        if before != state {
            try JSONEncoder().encode(state).write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return state
    }
}

public enum AppLifecycleReplacementCommand {
    public static let argument = "--finish-planned-replacement"
    public static func runIfRequested(
        _ arguments: [String], journal: AppLifecycleJournal = AppLifecycleJournal(),
        processExists: (Int32) -> Bool = { kill($0, 0) == 0 || errno != ESRCH }
    ) -> Int32? {
        guard arguments.contains(argument) else { return nil }
        guard arguments.count == 3, arguments[1] == argument,
            let pid = Int32(arguments[2]), pid > 1, !processExists(pid)
        else { return 2 }
        do {
            try journal.finishReplacement(terminatedPID: pid)
            return 0
        } catch { return 1 }
    }
}
