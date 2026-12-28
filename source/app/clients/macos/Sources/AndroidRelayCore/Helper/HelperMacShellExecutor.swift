import Darwin
import Foundation

public struct HelperMacShellExecutor: Sendable {
    private let shell: HelperShell
    private let configuration: HelperMacShellExecutionConfiguration

    public init(shell: HelperShell, configuration: HelperMacShellExecutionConfiguration) {
        self.shell = shell
        self.configuration = configuration
    }

    public static func recover(_ identity: HelperMacExecutionIdentity) -> HelperMacExecutionRecoveryResult {
        HelperMacProcessControl.recover(identity)
    }

    public func prepare(
        plan: HelperShellPlan, originalCommand: String,
        adb: HelperMacADBExecutionContext? = nil
    ) async throws -> HelperMacPreparedExecution {
        try configuration.validate()
        var preparedRunOwnsWorkingDirectory = false
        defer {
            if !preparedRunOwnsWorkingDirectory {
                configuration.discardUnusedWorkingDirectory()
            }
        }
        guard HelperShellPlan.digest(originalCommand) == plan.originalCommandDigest else {
            throw HelperMacShellExecutionError.invalidPlan
        }
        let executedText = plan.route == .macSandbox ? originalCommand : plan.canonicalText
        guard let executedText,
            HelperShellPlan.digest("doppel-shell-plan-v1\n" + plan.route.rawValue + "\n" + executedText)
                == plan.executionPlanDigest
        else {
            throw HelperMacShellExecutionError.invalidPlan
        }

        let arguments: [String]
        let environment: [String: String]
        let responsibility: Bool
        let commitValidation: (@Sendable () async throws -> Void)?
        let adbExecutable: URL?
        let protectionRelease: (@Sendable () -> Void)?
        switch plan.route {
        case .macSandbox:
            guard adb == nil,
                plan.executablePaths.prefix(2).elementsEqual(["/usr/bin/sandbox-exec", "/bin/bash"]),
                FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"),
                FileManager.default.isExecutableFile(atPath: "/bin/bash")
            else {
                throw HelperMacShellExecutionError.sandboxUnavailable
            }
            arguments =
                configuration.sandboxArgumentsPrefix
                + ["/bin/bash", "--noprofile", "--norc", "-c", originalCommand]
            environment = configuration.cleanEnvironment
            responsibility = true
            commitValidation = {
                try configuration.validate()
                if let current = configuration.currentProtectedPaths,
                    try await current() != configuration.protectedPaths
                {
                    throw HelperMacShellExecutionError.targetChanged
                }
            }
            adbExecutable = nil
            protectionRelease = try await configuration.acquireProtectionLease?()
        case .macADB:
            guard let adb, let canonical = plan.canonicalText,
                plan.executablePaths.first == adb.executableURL.path,
                ToolDiscovery.locateBundledADB(resourceURL: adb.resourceURL) == adb.executableURL,
                Self.validADBEnvironment(
                    adb.environment, base: configuration.cleanEnvironment,
                    serverPort: adb.target.serverPort)
            else {
                throw HelperMacShellExecutionError.adbUnavailable
            }
            let serverRelease = try await Self.validate(adb: adb, plan: plan, prepareServer: true)
            arguments = [adb.executableURL.path, "-s", adb.target.serial, "shell", canonical]
            environment = adb.environment
            responsibility = false
            commitValidation = {
                try configuration.validate()
                _ = try await Self.validate(adb: adb, plan: plan, prepareServer: false)
            }
            adbExecutable = adb.executableURL
            protectionRelease = serverRelease
        case .phoneFixed:
            throw HelperMacShellExecutionError.invalidPlan
        }

        do {
            let run = try HelperPOSIXRun.spawn(
                arguments: arguments, environment: environment,
                workingDirectory: configuration.workingDirectory,
                timeoutSeconds: configuration.timeoutSeconds,
                scratchLimit: configuration.scratchLimit,
                cleanupWorkingDirectory: configuration.cleanupWorkingDirectory,
                route: plan.route, shell: shell,
                responsibility: responsibility,
                adbExecutable: adbExecutable,
                onFinish: protectionRelease)
            let prepared = HelperMacPreparedExecution(run: run, validation: commitValidation)
            preparedRunOwnsWorkingDirectory = true
            return prepared
        } catch {
            protectionRelease?()
            throw error
        }
    }

    private static func validate(
        adb: HelperMacADBExecutionContext, plan: HelperShellPlan,
        prepareServer: Bool
    ) async throws -> (@Sendable () -> Void)? {
        try adb.target.validate()
        guard try await adb.currentTarget() == adb.target else {
            throw HelperMacShellExecutionError.targetChanged
        }
        var serverRelease: (@Sendable () -> Void)?
        if prepareServer {
            try await adb.prepareServer()
            serverRelease = try await adb.acquireServerLease()
        }
        do {
            guard try await adb.currentTarget() == adb.target else {
                throw HelperMacShellExecutionError.targetChanged
            }
            guard try await adb.shellUID() == adb.target.remoteShellUID else {
                throw HelperMacShellExecutionError.targetChanged
            }
            let bindings = try await adb.currentBindings()
            guard plan.bindingUses.allSatisfy({ bindings.accepts(kind: $0.kind, value: $0.value) }),
                plan.bindingUses.allSatisfy({ use in
                    use.kind != "package" || use.value == adb.target.appPackage
                }),
                plan.bindingUses.allSatisfy({ use in
                    use.kind != "userId" || use.value == adb.target.appUserID
                }), try await adb.currentTarget() == adb.target
            else {
                throw HelperMacShellExecutionError.targetChanged
            }
            return serverRelease
        } catch {
            serverRelease?()
            throw error
        }
    }

    private static func validADBEnvironment(
        _ value: [String: String], base: [String: String],
        serverPort: UInt16
    ) -> Bool {
        serverPort == RelayIdentity.current.adbPort
            && value == RelayIdentity.current.adbEnvironment(base)
    }
}

public final class HelperMacPreparedExecution: @unchecked Sendable {
    public let identity: HelperMacExecutionIdentity
    private let run: HelperPOSIXRun
    private let validation: (@Sendable () async throws -> Void)?
    private let lock = NSLock()
    private var claimed = false

    fileprivate init(run: HelperPOSIXRun, validation: (@Sendable () async throws -> Void)?) {
        self.run = run
        self.validation = validation
        identity = run.identity
    }

    public func commit() async throws -> HelperShellResult {
        guard
            lock.withLock({
                if claimed { return false }
                claimed = true
                return true
            })
        else {
            throw HelperMacShellExecutionError.invalidPlan
        }
        do {
            try Task.checkCancellation()
            try await validation?()
            try Task.checkCancellation()
            try run.commit()
        } catch {
            run.cancelBeforeStart()
            _ = await run.result()
            throw error
        }
        return await withTaskCancellationHandler {
            await run.result()
        } onCancel: {
            run.cancelAfterStart()
        }
    }

    public func cancelBeforeStart() {
        let shouldCancel = lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
        if shouldCancel { run.cancelBeforeStart() }
    }

    deinit { cancelBeforeStart() }
}

private struct HelperMacOwnedProcess: Equatable, Sendable {
    let pid: pid_t
    let started: UInt64
    let parent: pid_t
    let processGroupID: pid_t
    let sessionID: pid_t
    let status: UInt32

    var hasExited: Bool { status == UInt32(SZOMB) }
}

private enum HelperMacProcessControl {
    private enum GroupState { case empty, owned, ownershipLost, unavailable }

    static func recover(_ identity: HelperMacExecutionIdentity) -> HelperMacExecutionRecoveryResult {
        guard identity.bootID == HelperClock.systemBootID(), identity.pid > 1,
            identity.pid == identity.processGroupID, identity.pid == identity.sessionID,
            identity.started > 0
        else { return .ownershipUnconfirmed }
        guard let leader = snapshot(identity.pid) else {
            return processIsAbsent(identity.pid) ? .notFound : .ownershipUnconfirmed
        }
        guard leader.started == identity.started,
            leader.processGroupID == identity.processGroupID,
            leader.sessionID == identity.sessionID
        else { return .ownershipUnconfirmed }
        guard let initial = groupMembers(identity.processGroupID),
            initial.contains(where: { $0.pid == leader.pid && $0.started == leader.started })
        else { return .ownershipUnconfirmed }
        var owned = Dictionary(uniqueKeysWithValues: initial.map { ($0.pid, $0.started) })
        owned[leader.pid] = leader.started
        if initial.allSatisfy(\.hasExited) { return .terminated }
        guard kill(-identity.processGroupID, SIGTERM) == 0 || errno == ESRCH else {
            return .ownershipUnconfirmed
        }
        if waitForGroup(identity.processGroupID, owned: &owned, seconds: 2) == .empty {
            return .terminated
        }
        guard groupState(identity.processGroupID, owned: &owned) == .owned,
            kill(-identity.processGroupID, SIGKILL) == 0 || errno == ESRCH
        else {
            return .ownershipUnconfirmed
        }
        return waitForGroup(identity.processGroupID, owned: &owned, seconds: 2) == .empty
            ? .terminated : .ownershipUnconfirmed
    }

    static func snapshot(_ pid: pid_t) -> HelperMacOwnedProcess? {
        var info = proc_bsdinfo()
        let count = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(MemoryLayout<proc_bsdinfo>.size))
        }
        guard count == MemoryLayout<proc_bsdinfo>.size, info.pbi_uid == getuid() else { return nil }
        let session = getsid(pid)
        guard session >= 0 else { return nil }
        return .init(
            pid: pid,
            started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec,
            parent: pid_t(info.pbi_ppid), processGroupID: pid_t(info.pbi_pgid),
            sessionID: session, status: info.pbi_status)
    }

    static func allProcesses() -> [HelperMacOwnedProcess]? {
        let requested = proc_listallpids(nil, 0)
        guard requested >= 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: max(32, Int(requested) + 32))
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count >= 0, Int(count) < pids.count else { return nil }
        return pids.prefix(Int(count)).compactMap { $0 > 0 ? snapshot($0) : nil }
    }

    static func currentDirectory(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let count = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(
                pid, PROC_PIDVNODEPATHINFO, 0, $0,
                Int32(MemoryLayout<proc_vnodepathinfo>.size))
        }
        guard count == MemoryLayout<proc_vnodepathinfo>.size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) { path in
            path.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                let bytes = UnsafeBufferPointer(start: $0, count: Int(MAXPATHLEN))
                let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
                return String(decoding: bytes[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
    }

    private static func groupMembers(_ processGroupID: pid_t) -> [HelperMacOwnedProcess]? {
        allProcesses()?.filter { $0.processGroupID == processGroupID }
    }

    private static func processIsAbsent(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 { return false }
        return errno == ESRCH
    }

    private static func groupState(
        _ processGroupID: pid_t,
        owned: inout [pid_t: UInt64]
    ) -> GroupState {
        guard let members = groupMembers(processGroupID) else { return .unavailable }
        let anchored = members.contains { owned[$0.pid] == $0.started }
        let active = members.filter { !$0.hasExited }
        if active.isEmpty { return .empty }
        guard anchored else { return .ownershipLost }
        for member in members { owned[member.pid] = member.started }
        return .owned
    }

    private static func waitForGroup(
        _ processGroupID: pid_t,
        owned: inout [pid_t: UInt64], seconds: Double
    ) -> GroupState {
        let deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + UInt64(seconds * 1_000_000_000)
        while clock_gettime_nsec_np(CLOCK_MONOTONIC) < deadline {
            let state = groupState(processGroupID, owned: &owned)
            if state != .owned { return state }
            usleep(20_000)
        }
        return groupState(processGroupID, owned: &owned)
    }
}

private final class HelperMacDescendantTracker: @unchecked Sendable {
    private let root: ADBServerHandoff.Owner
    private let processGroupID: pid_t
    private let sessionID: pid_t
    private let workingDirectory: String
    private let queue = DispatchQueue(label: "local.androidrelay.helper.descendants", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var known: [pid_t: UInt64]
    private var escaped: [pid_t: UInt64] = [:]
    private var enumerationFailed = false

    init(
        root: ADBServerHandoff.Owner, processGroupID: pid_t, sessionID: pid_t,
        workingDirectory: URL
    ) {
        self.root = root
        self.processGroupID = processGroupID
        self.sessionID = sessionID
        self.workingDirectory = HelperMacShellExecutionConfiguration.realPath(workingDirectory)
        known = [root.pid: root.started]
    }

    func start() {
        queue.sync {
            scan()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(250))
            timer.setEventHandler { [weak self] in self?.scan() }
            self.timer = timer
            timer.resume()
        }
    }

    func stopAndTerminateEscapedDescendants() -> Bool {
        let state: ([pid_t: UInt64], Bool) = queue.sync {
            scan()
            timer?.cancel()
            timer = nil
            return (escaped, enumerationFailed)
        }
        let identities = state.0
        guard !identities.isEmpty else { return !state.1 }
        for (pid, started) in identities where exact(pid, started: started) {
            signal(pid, SIGTERM)
        }
        waitForExit(identities, seconds: 2)
        for (pid, started) in identities where exact(pid, started: started) {
            signal(pid, SIGKILL)
        }
        waitForExit(identities, seconds: 2)
        return false
    }

    private func scan() {
        guard let processes = HelperMacProcessControl.allProcesses() else {
            enumerationFailed = true
            return
        }
        let byPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) })
        var descendants = Set(
            known.compactMap { pid, started in
                byPID[pid]?.started == started ? pid : nil
            })
        var changed = true
        while changed {
            changed = false
            for process in processes where process.pid != root.pid && !descendants.contains(process.pid) {
                if descendants.contains(process.parent) {
                    descendants.insert(process.pid)
                    changed = true
                }
            }
        }
        for process in processes where process.pid != root.pid {
            let isDescendant = descendants.contains(process.pid)
            var hasRunDirectory = false
            if !isDescendant, process.started >= root.started,
                let cwd = HelperMacProcessControl.currentDirectory(process.pid)
            {
                hasRunDirectory = cwd == workingDirectory || cwd.hasPrefix(workingDirectory + "/")
            }
            guard isDescendant || hasRunDirectory else { continue }
            known[process.pid] = process.started
            if process.processGroupID != processGroupID || process.sessionID != sessionID {
                escaped[process.pid] = process.started
            }
        }
    }

    private func exact(_ pid: pid_t, started: UInt64) -> Bool {
        guard let current = HelperMacProcessControl.snapshot(pid) else { return false }
        return current.started == started && !current.hasExited
    }

    private func signal(_ pid: pid_t, _ value: Int32) {
        guard let current = HelperMacProcessControl.snapshot(pid), escaped[pid] == current.started else { return }
        if current.processGroupID == pid { _ = kill(-pid, value) } else { _ = kill(pid, value) }
    }

    private func waitForExit(_ identities: [pid_t: UInt64], seconds: Double) {
        let deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + UInt64(seconds * 1_000_000_000)
        while clock_gettime_nsec_np(CLOCK_MONOTONIC) < deadline {
            if !identities.contains(where: { exact($0.key, started: $0.value) }) { return }
            usleep(20_000)
        }
    }
}

private final class HelperPOSIXRun: @unchecked Sendable {
    private enum StopCause { case cancelledBeforeStart, cancelled, timedOut, outputLimit, scratchLimit }
    private struct Snapshot {
        let stdout: Data, stderr: Data, status: Int32, cause: StopCause?
        let truncated: Bool, cleanupUnconfirmed: Bool, elapsedMs: Int64
    }

    let identity: HelperMacExecutionIdentity
    private let pid: Int32
    private let owner: ADBServerHandoff.Owner
    private let route: HelperShellRoute
    private let shell: HelperShell
    private let workingDirectory: URL
    private let timeoutSeconds: Double
    private let scratchLimit: Int64
    private let cleanupWorkingDirectory: Bool
    private var executionStartedNanoseconds: UInt64?
    private let lock = NSLock()
    private let reaperGate = DispatchSemaphore(value: 0)
    private var committed = false
    private var reaperReleased = false
    private var stopCause: StopCause?
    private var truncated = false
    private var cleanupUnconfirmed = false
    private var stdout = Data(), stderr = Data()
    private var stdoutFD: Int32, stderrFD: Int32
    private var stdoutClosed = false, stderrClosed = false
    private var waitStatus: Int32?
    private var finishing = false
    private var completed: HelperShellResult?
    private var waiters: [CheckedContinuation<HelperShellResult, Never>] = []
    private var timeoutTimer: DispatchSourceTimer?
    private var scratchTimer: DispatchSourceTimer?
    private var drainTimer: DispatchSourceTimer?
    private var killTimer: DispatchSourceTimer?
    private var adbLifetimeID: UUID?
    private let onFinish: (@Sendable () -> Void)?
    private let descendantTracker: HelperMacDescendantTracker

    private init(
        pid: Int32, owner: ADBServerHandoff.Owner, sessionID: Int32,
        stdoutFD: Int32, stderrFD: Int32,
        route: HelperShellRoute, shell: HelperShell, workingDirectory: URL,
        timeoutSeconds: Double, scratchLimit: Int64,
        cleanupWorkingDirectory: Bool, adbExecutable: URL?,
        onFinish: (@Sendable () -> Void)?
    ) {
        self.pid = pid
        self.owner = owner
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
        self.route = route
        self.shell = shell
        self.workingDirectory = workingDirectory
        self.timeoutSeconds = timeoutSeconds
        self.scratchLimit = scratchLimit
        self.cleanupWorkingDirectory = cleanupWorkingDirectory
        self.onFinish = onFinish
        identity = .init(
            bootID: HelperClock.systemBootID(), pid: pid,
            processGroupID: pid, sessionID: sessionID, started: owner.started)
        descendantTracker = HelperMacDescendantTracker(
            root: owner, processGroupID: pid,
            sessionID: sessionID, workingDirectory: workingDirectory)
        if let adbExecutable {
            adbLifetimeID = ADBClientLifetime.shared.insert(pid: pid, executableURL: adbExecutable) { [weak self] in
                self?.cancelForLifetimeEnd()
            }
        }
    }

    static func spawn(
        arguments: [String], environment: [String: String], workingDirectory: URL,
        timeoutSeconds: Double, scratchLimit: Int64, cleanupWorkingDirectory: Bool,
        route: HelperShellRoute,
        shell: HelperShell, responsibility: Bool, adbExecutable: URL?,
        onFinish: (@Sendable () -> Void)?
    ) throws -> HelperPOSIXRun {
        guard let executable = arguments.first, executable.hasPrefix("/"),
            !arguments.contains(where: { $0.contains("\0") })
        else { throw HelperMacShellExecutionError.invalidConfiguration }
        var outPipe = [Int32](repeating: -1, count: 2)
        var errPipe = [Int32](repeating: -1, count: 2)
        guard pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
            for descriptor in outPipe + errPipe where descriptor >= 0 { close(descriptor) }
            throw HelperMacShellExecutionError.spawnFailed(errno)
        }
        for descriptor in outPipe + errPipe { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        var actionsReady = false
        var attributesReady = false
        defer {
            if actionsReady { posix_spawn_file_actions_destroy(&actions) }
            if attributesReady { posix_spawnattr_destroy(&attributes) }
        }
        func fail(_ code: Int32) throws {
            for descriptor in outPipe + errPipe where descriptor >= 0 { close(descriptor) }
            throw HelperMacShellExecutionError.spawnFailed(code)
        }
        var code = posix_spawn_file_actions_init(&actions)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        actionsReady = true
        code = posix_spawnattr_init(&attributes)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        attributesReady = true
        let fileActions: [(Int32, Int32)] = [(outPipe[1], STDOUT_FILENO), (errPipe[1], STDERR_FILENO)]
        code = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        for (source, destination) in fileActions {
            code = posix_spawn_file_actions_adddup2(&actions, source, destination)
            guard code == 0 else {
                try fail(code)
                fatalError()
            }
        }
        for descriptor in outPipe + errPipe {
            code = posix_spawn_file_actions_addclose(&actions, descriptor)
            guard code == 0 else {
                try fail(code)
                fatalError()
            }
        }
        code = posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }

        var emptyMask = sigset_t()
        var defaultSignals = sigset_t()
        sigemptyset(&emptyMask)
        sigfillset(&defaultSignals)
        sigdelset(&defaultSignals, SIGKILL)
        sigdelset(&defaultSignals, SIGSTOP)
        code = posix_spawnattr_setsigmask(&attributes, &emptyMask)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        code = posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        let closeOnExecDefault = Int16(0x4000)
        let startSuspended = Int16(0x0080)
        code = posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
                | closeOnExecDefault | startSuspended)
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        if responsibility {
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
            else {
                for descriptor in outPipe + errPipe { close(descriptor) }
                throw HelperMacShellExecutionError.responsibilityUnavailable
            }
            typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>?, Int32) -> Int32
            let disclaim = unsafeBitCast(symbol, to: Disclaim.self)
            guard disclaim(&attributes, 1) == 0 else {
                for descriptor in outPipe + errPipe { close(descriptor) }
                throw HelperMacShellExecutionError.responsibilityUnavailable
            }
        }

        let environmentStrings = environment.keys.sorted().map { "\($0)=\(environment[$0]!)" }
        let cStrings = (arguments + environmentStrings).map { value in
            value.utf8CString.withUnsafeBufferPointer { strdup($0.baseAddress!) }
        }
        defer { for value in cStrings { free(value) } }
        guard cStrings.allSatisfy({ $0 != nil }) else {
            try fail(ENOMEM)
            fatalError()
        }
        var argv = Array(cStrings.prefix(arguments.count)) + [nil]
        var envp = Array(cStrings.suffix(environmentStrings.count)) + [nil]
        var child: pid_t = 0
        code = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { envBuffer in
                posix_spawn(&child, executable, &actions, &attributes, argvBuffer.baseAddress!, envBuffer.baseAddress!)
            }
        }
        close(outPipe[1])
        outPipe[1] = -1
        close(errPipe[1])
        errPipe[1] = -1
        guard code == 0 else {
            try fail(code)
            fatalError()
        }
        let sessionID = getsid(child)
        guard getpgid(child) == child, sessionID == child,
            let owner = ADBServerHandoff.owner(child), owner.pid == child
        else {
            _ = kill(child, SIGKILL)
            var status: Int32 = 0
            while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            close(outPipe[0])
            close(errPipe[0])
            throw HelperMacShellExecutionError.processIdentityUnavailable
        }
        let run = HelperPOSIXRun(
            pid: child, owner: owner, sessionID: sessionID,
            stdoutFD: outPipe[0], stderrFD: errPipe[0],
            route: route, shell: shell, workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds, scratchLimit: scratchLimit,
            cleanupWorkingDirectory: cleanupWorkingDirectory,
            adbExecutable: adbExecutable, onFinish: onFinish)
        run.startReadersAndReaper()
        return run
    }

    func commit() throws {
        let canStart = lock.withLock { () -> Bool in
            guard !committed, stopCause == nil else { return false }
            committed = true
            return true
        }
        guard canStart, matchesIdentity() else {
            cancelBeforeStart()
            throw HelperMacShellExecutionError.processIdentityUnavailable
        }
        descendantTracker.start()
        guard kill(-pid, SIGCONT) == 0 else {
            cancelBeforeStart()
            throw HelperMacShellExecutionError.processIdentityUnavailable
        }
        lock.withLock { executionStartedNanoseconds = clock_gettime_nsec_np(CLOCK_MONOTONIC) }
        startLimits()
        releaseReaper()
    }

    func cancelBeforeStart() { requestStop(.cancelledBeforeStart, immediate: true) }
    func cancelAfterStart() { requestStop(.cancelled, immediate: false) }

    private func cancelForLifetimeEnd() {
        let started = lock.withLock { committed }
        requestStop(started ? .cancelled : .cancelledBeforeStart, immediate: !started)
    }

    func result() async -> HelperShellResult {
        if let value = lock.withLock({ completed }) { return value }
        return await withCheckedContinuation { continuation in
            let immediate = lock.withLock { () -> HelperShellResult? in
                if let completed { return completed }
                waiters.append(continuation)
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }

    private func startReadersAndReaper() {
        let out = stdoutFD
        let err = stderrFD
        DispatchQueue.global(qos: .utility).async { self.read(descriptor: out, stdout: true) }
        DispatchQueue.global(qos: .utility).async { self.read(descriptor: err, stdout: false) }
        DispatchQueue.global(qos: .utility).async { self.reap() }
    }

    private func read(descriptor: Int32, stdout isStdout: Bool) {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 {
                var overflow = false
                lock.withLock {
                    let used = stdout.count + stderr.count
                    let remaining = max(0, HelperMacShellExecutionConfiguration.outputLimit - used)
                    let accepted = min(remaining, count)
                    if accepted > 0 {
                        if isStdout {
                            stdout.append(buffer, count: accepted)
                        } else {
                            stderr.append(buffer, count: accepted)
                        }
                    }
                    overflow = count > remaining
                }
                if overflow {
                    if route == .macADB {
                        requestStop(.outputLimit, immediate: false, markTruncated: true)
                    } else {
                        lock.withLock { truncated = true }
                    }
                }
            } else if count == -1 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        markStreamClosed(descriptor: descriptor, stdout: isStdout)
    }

    private func markStreamClosed(descriptor: Int32, stdout isStdout: Bool) {
        let shouldClose = lock.withLock { () -> Bool in
            if isStdout {
                guard !stdoutClosed else { return false }
                stdoutClosed = true
                stdoutFD = -1
            } else {
                guard !stderrClosed else { return false }
                stderrClosed = true
                stderrFD = -1
            }
            return true
        }
        if shouldClose { close(descriptor) }
        finishIfPossible()
    }

    private func reap() {
        reaperGate.wait()
        var exitInformation = siginfo_t()
        var exitObserved = false
        while true {
            if waitid(P_PID, id_t(pid), &exitInformation, WEXITED | WNOWAIT) == 0 {
                switch exitInformation.si_code {
                case CLD_EXITED, CLD_KILLED, CLD_DUMPED:
                    exitObserved = true
                    break
                case CLD_STOPPED, CLD_TRAPPED:
                    guard consumeWaitEvent(WSTOPPED) else { break }
                    continue
                case CLD_CONTINUED:
                    guard consumeWaitEvent(WCONTINUED) else { break }
                    continue
                default:
                    break
                }
                break
            }
            if errno == EINTR { continue }
            lock.withLock { cleanupUnconfirmed = true }
            break
        }
        if exitObserved {
            lock.withLock {
                killTimer?.cancel()
                killTimer = nil
            }
            terminateRemainingGroupWhileLeaderIdentityIsReserved()
        }
        if !descendantTracker.stopAndTerminateEscapedDescendants() {
            lock.withLock { cleanupUnconfirmed = true }
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR {
                lock.withLock { cleanupUnconfirmed = true }
                status = 0x7f
                break
            }
        }
        lock.withLock { waitStatus = status }
        scheduleDrainDeadline()
        finishIfPossible()
    }

    private func consumeWaitEvent(_ options: Int32) -> Bool {
        var information = siginfo_t()
        while waitid(P_PID, id_t(pid), &information, options | WNOHANG) == -1 {
            if errno != EINTR {
                lock.withLock { cleanupUnconfirmed = true }
                return false
            }
        }
        return true
    }

    private func terminateRemainingGroupWhileLeaderIdentityIsReserved() {
        guard ownedGroupMembers() != nil else {
            lock.withLock { cleanupUnconfirmed = true }
            return
        }
        _ = kill(-pid, SIGTERM)
        if waitForEmptyGroup(seconds: 2) { return }
        _ = kill(-pid, SIGKILL)
        if !waitForEmptyGroup(seconds: 2) {
            lock.withLock { cleanupUnconfirmed = true }
        }
    }

    private func waitForEmptyGroup(seconds: Double) -> Bool {
        let deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + UInt64(seconds * 1_000_000_000)
        let quietWindow: UInt64 = 100_000_000
        var emptySince: UInt64?
        while clock_gettime_nsec_np(CLOCK_MONOTONIC) < deadline {
            guard let members = ownedGroupMembers() else { return false }
            let now = clock_gettime_nsec_np(CLOCK_MONOTONIC)
            if members.isEmpty {
                emptySince = emptySince ?? now
                if now - emptySince! >= quietWindow { return true }
            } else {
                emptySince = nil
            }
            usleep(20_000)
        }
        return false
    }

    private func ownedGroupMembers() -> [pid_t]? {
        let requested = proc_listallpids(nil, 0)
        guard requested >= 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: max(32, Int(requested) + 32))
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count >= 0 else { return nil }
        guard Int(count) < pids.count else { return nil }
        return pids.prefix(Int(count)).filter { $0 > 0 && $0 != pid && getpgid($0) == pid }
    }

    private func scheduleDrainDeadline() {
        let needsDeadline = lock.withLock { !stdoutClosed || !stderrClosed }
        guard needsDeadline else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2)
        timer.setEventHandler { [weak self] in self?.forceCloseStreams() }
        lock.withLock {
            drainTimer?.cancel()
            drainTimer = timer
        }
        timer.resume()
    }

    private func forceCloseStreams() {
        var descriptors: [Int32] = []
        lock.withLock {
            if !stdoutClosed {
                stdoutClosed = true
                if stdoutFD >= 0 { descriptors.append(stdoutFD) }
                stdoutFD = -1
            }
            if !stderrClosed {
                stderrClosed = true
                if stderrFD >= 0 { descriptors.append(stderrFD) }
                stderrFD = -1
            }
            if !descriptors.isEmpty { cleanupUnconfirmed = true }
        }
        for descriptor in descriptors { close(descriptor) }
        finishIfPossible()
    }

    private func startLimits() {
        let timeout = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timeout.schedule(deadline: .now() + timeoutSeconds)
        timeout.setEventHandler { [weak self] in self?.requestStop(.timedOut, immediate: false) }
        let scratch = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        scratch.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        scratch.setEventHandler { [weak self] in
            guard let self, self.scratchBytes() > self.scratchLimit else { return }
            self.requestStop(.scratchLimit, immediate: false)
        }
        lock.withLock {
            timeoutTimer = timeout
            scratchTimer = scratch
        }
        timeout.resume()
        scratch.resume()
    }

    private func requestStop(_ cause: StopCause, immediate: Bool, markTruncated: Bool = false) {
        let first = lock.withLock { () -> Bool in
            if markTruncated { truncated = true }
            guard stopCause == nil else { return false }
            stopCause = cause
            return true
        }
        guard first else { return }
        releaseReaper()
        guard matchesIdentity() else {
            lock.withLock { cleanupUnconfirmed = true }
            return
        }
        if immediate {
            _ = kill(-pid, SIGKILL)
        } else {
            _ = kill(-pid, SIGTERM)
            let killTimer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            killTimer.schedule(deadline: .now() + 2)
            killTimer.setEventHandler { [weak self, weak killTimer] in
                guard let self else { return }
                if self.matchesIdentity() {
                    _ = kill(-self.pid, SIGKILL)
                } else if self.lock.withLock({ self.waitStatus == nil }) {
                    self.lock.withLock { self.cleanupUnconfirmed = true }
                }
                killTimer?.cancel()
            }
            lock.withLock {
                self.killTimer?.cancel()
                self.killTimer = killTimer
            }
            killTimer.resume()
        }
    }

    private func releaseReaper() {
        let shouldSignal = lock.withLock { () -> Bool in
            guard !reaperReleased else { return false }
            reaperReleased = true
            return true
        }
        if shouldSignal { reaperGate.signal() }
    }

    private func matchesIdentity() -> Bool {
        guard let current = ADBServerHandoff.owner(pid) else { return false }
        return current.pid == owner.pid && current.started == owner.started && getpgid(pid) == pid
    }

    private func scratchBytes() -> Int64 {
        var failed = false
        guard
            let enumerator = FileManager.default.enumerator(
                at: workingDirectory,
                includingPropertiesForKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileAllocatedSizeKey,
                    .totalFileAllocatedSizeKey, .fileSizeKey,
                ],
                errorHandler: { _, _ in
                    failed = true
                    return false
                })
        else { return scratchLimit + 1 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard
                let values = try? file.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey,
                    .fileAllocatedSizeKey, .totalFileAllocatedSizeKey, .fileSizeKey,
                ])
            else { return scratchLimit + 1 }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            if total > scratchLimit { break }
        }
        return failed ? scratchLimit + 1 : total
    }

    private func finishIfPossible() {
        let snapshot: Snapshot? = lock.withLock {
            guard completed == nil, !finishing, let status = waitStatus, stdoutClosed, stderrClosed else { return nil }
            finishing = true
            timeoutTimer?.cancel()
            scratchTimer?.cancel()
            drainTimer?.cancel()
            killTimer?.cancel()
            let elapsed =
                executionStartedNanoseconds.map {
                    Int64((clock_gettime_nsec_np(CLOCK_MONOTONIC) - $0) / 1_000_000)
                } ?? 0
            return Snapshot(
                stdout: stdout, stderr: stderr, status: status, cause: stopCause,
                truncated: truncated, cleanupUnconfirmed: cleanupUnconfirmed,
                elapsedMs: elapsed)
        }
        guard let snapshot else { return }
        var effectiveCause = snapshot.cause
        if scratchBytes() > scratchLimit, effectiveCause == nil { effectiveCause = .scratchLimit }
        var cleanupFailed = snapshot.cleanupUnconfirmed
        if cleanupWorkingDirectory {
            do { try FileManager.default.removeItem(at: workingDirectory) } catch { cleanupFailed = true }
        }
        onFinish?()
        let exitCode: Int64?
        let signal: Int64?
        if snapshot.status & 0x7f == 0 {
            exitCode = Int64((snapshot.status >> 8) & 0xff)
            signal = nil
        } else if snapshot.status & 0x7f != 0x7f {
            exitCode = nil
            signal = Int64(snapshot.status & 0x7f)
        } else {
            exitCode = nil
            signal = nil
        }
        let state: HelperShellResultState
        if cleanupFailed {
            state = .unknown
        } else {
            switch effectiveCause {
            case nil: state = .finished
            case .timedOut: state = .timedOut
            case .cancelledBeforeStart: state = .cancelledBeforeStart
            case .cancelled, .outputLimit, .scratchLimit: state = .unknown
            }
        }
        var facts: [HelperShellResultFact] = []
        if cleanupFailed { facts.append(.cleanupUnconfirmed) }
        if route == .macADB,
            effectiveCause != nil || signal != nil || exitCode == nil || exitCode != 0
        {
            facts.append(.remoteEndUnknown)
        }
        let metadata = HelperShellResultMetadata(
            state: state, exitCode: exitCode, observedSignal: signal,
            timedOut: snapshot.cause == .timedOut, truncated: snapshot.truncated,
            elapsedMs: snapshot.elapsedMs, facts: facts)
        let value =
            (try? shell.result(stdout: snapshot.stdout, stderr: snapshot.stderr, metadata: metadata))
            ?? (try! shell.result(
                stdout: Data(), stderr: Data(),
                metadata:
                    .init(
                        state: .unknown, truncated: true, elapsedMs: snapshot.elapsedMs,
                        facts: facts + [.cleanupUnconfirmed])))
        let continuations = lock.withLock { () -> [CheckedContinuation<HelperShellResult, Never>] in
            guard completed == nil else { return [] }
            completed = value
            let current = waiters
            waiters.removeAll()
            let lifetime = adbLifetimeID
            adbLifetimeID = nil
            if let lifetime { ADBClientLifetime.shared.remove(lifetime) }
            return current
        }
        for continuation in continuations { continuation.resume(returning: value) }
    }
}
