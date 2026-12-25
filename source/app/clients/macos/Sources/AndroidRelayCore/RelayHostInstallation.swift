import CryptoKit
import Darwin
import Foundation

public struct RelayHostInstallation: Sendable {
    public static let labels = [
        RelayIdentity.current.scoped("local.androidrelay.relay-backend"),
        RelayIdentity.current.scoped("local.androidrelay.cloudflare-tunnel"),
    ]
    public let supportDirectory: URL
    public let agentsDirectory: URL
    public let origin: URL
    public init(
        supportDirectory: URL, agentsDirectory: URL,
        origin: URL = URL(string: "ws://127.0.0.1:\(RelayIdentity.current.relayPort)")!
    ) {
        self.supportDirectory = supportDirectory
        self.agentsDirectory = agentsDirectory
        self.origin = origin
    }
    public static var current: Self {
        Self(
            supportDirectory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: RelayIdentity.current.storageName),
            agentsDirectory: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents"))
    }
    public var observationPaths: [URL] {
        [
            supportDirectory, supportDirectory.appending(path: "host-services.json"),
            supportDirectory.appending(path: "HostServices"), agentsDirectory,
        ]
            + Self.labels.map { agentsDirectory.appending(path: $0 + ".plist") }
    }
    public var httpOrigin: URL {
        get throws {
            guard RelayMacEndpoint.isLoopbackOrigin(origin) else { throw RelayAdmissionError.insecureOrigin }
            var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
            components.scheme = "http"
            return components.url!
        }
    }

    public var defaultTunnelTokenFile: URL { supportDirectory.appending(path: "cloudflare-tunnel.token") }

    public func configuredTunnelTokenFile() throws -> URL {
        guard FileManager.default.fileExists(atPath: tunnelPlist.path) else { return defaultTunnelTokenFile }
        guard
            let job = try PropertyListSerialization.propertyList(
                from: RelayPrivateFile.read(tunnelPlist, limit: 65_536), format: nil) as? [String: Any],
            let arguments = job["ProgramArguments"] as? [String],
            let index = arguments.firstIndex(of: "--token-file"), index + 1 < arguments.count
        else { throw V2Error.invalid }
        return try Self.absoluteFile(arguments[index + 1])
    }

    public struct Verified: Sendable, Equatable {
        public let admissionFile: URL
        public let tunnelTokenFile: URL?
        public let observationPaths: [URL]
        let receipt: Data
        let manifest: Data
    }
    public struct AdministrationVerified: Sendable, Equatable {
        public let admissionFile: URL
        public let observationPaths: [URL]
        private let identity: [String]
        init(_ value: Inspection) {
            admissionFile = value.admissionFile
            observationPaths = value.observationPaths
            identity = value.administrationIdentity
        }
    }
    struct Inspection: Equatable {
        let admissionFile: URL, tunnelTokenFile: URL?
        let observationPaths: [URL]
        let receipt: Data, manifest: Data
        let administrationIdentity: [String]
    }
    private struct Receipt: Codable {
        let format: Int
        let version: String
        let jobs: [String: String]
    }
    private struct Manifest: Codable {
        let format: Int
        let version: String
        let files: [String: String]
    }

    public func inspect() throws -> Verified {
        let value = try inspect(includeAuxiliary: true)
        return Verified(
            admissionFile: value.admissionFile, tunnelTokenFile: value.tunnelTokenFile,
            observationPaths: value.observationPaths, receipt: value.receipt, manifest: value.manifest)
    }
    public func inspectAdministration() throws -> AdministrationVerified {
        AdministrationVerified(try inspect(includeAuxiliary: false))
    }
    func inspect(includeAuxiliary: Bool) throws -> Inspection {
        let receiptURL = supportDirectory.appending(path: "host-services.json")
        var metadata = stat()
        if lstat(receiptURL.path, &metadata) != 0 {
            guard errno == ENOENT else { throw RelayAdmissionError.unavailable(.hostNeedsRepair) }
            let unmanaged = Self.labels.contains {
                lstat(agentsDirectory.appending(path: $0 + ".plist").path, &metadata) == 0
            }
            throw RelayAdmissionError.unavailable(unmanaged ? .hostUnmanaged : .hostNotInstalled)
        }
        do {
            let receiptBytes = try RelayPrivateFile.read(receiptURL, limit: 16_384)
            let receipt = try JSONDecoder().decode(Receipt.self, from: receiptBytes)
            guard receipt.format == 2, Self.validVersion(receipt.version),
                receipt.jobs[Self.labels[0]] != nil, Set(receipt.jobs.keys).isSubset(of: Set(Self.labels))
            else { throw V2Error.invalid }
            let package = supportDirectory.appending(path: "HostServices").appending(path: receipt.version)
            guard lstat(package.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0
            else { throw V2Error.invalid }
            let manifestURL = package.appending(path: "manifest.json")
            let manifestBytes = try RelayPrivateFile.read(manifestURL, limit: 16_384)
            let manifest = try JSONDecoder().decode(Manifest.self, from: manifestBytes)
            guard manifest.format == 2, manifest.version == receipt.version,
                Set(manifest.files.keys) == Set(["android-relay-service", "cloudflared"])
            else { throw V2Error.invalid }
            var observed = observationPaths + [package, manifestURL]
            for name in includeAuxiliary ? manifest.files.keys.sorted() : ["android-relay-service"] {
                let url = package.appending(path: name)
                guard try Self.digest(url, privateExecutable: true) == manifest.files[name] else {
                    throw V2Error.invalid
                }
                observed.append(url)
            }
            var admission: URL?
            var tunnelToken: URL?
            for label in includeAuxiliary ? Self.labels.filter({ receipt.jobs[$0] != nil }) : [Self.labels[0]] {
                let url = agentsDirectory.appending(path: label + ".plist")
                let bytes = try RelayPrivateFile.read(url, limit: 65_536)
                guard Self.sha(bytes) == receipt.jobs[label],
                    let job = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
                    job["Label"] as? String == label,
                    let arguments = job["ProgramArguments"] as? [String]
                else { throw V2Error.invalid }
                let relay = label == Self.labels[0]
                if relay {
                    guard arguments == [package.appending(path: "android-relay-service").path],
                        let environment = job["EnvironmentVariables"] as? [String: String],
                        environment["ANDROID_RELAY_BIND"] == "\(origin.host ?? ""):\(origin.port ?? 0)",
                        let keyPath = environment["ANDROID_RELAY_ADMISSION_FILE"],
                        let databasePath = environment["ANDROID_RELAY_ENROLLMENT_FILE"]
                    else { throw V2Error.invalid }
                    admission = try Self.absoluteFile(keyPath)
                    _ = try Self.absoluteFile(databasePath)
                    observed.append(admission!)
                } else {
                    guard arguments.count == 6,
                        Array(arguments.dropLast()) == [
                            package.appending(path: "cloudflared").path,
                            "tunnel", "--no-autoupdate", "run", "--token-file",
                        ]
                    else { throw V2Error.invalid }
                    tunnelToken = try Self.absoluteFile(arguments.last!)
                }
            }
            _ = try httpOrigin
            return Inspection(
                admissionFile: admission!, tunnelTokenFile: tunnelToken, observationPaths: observed,
                receipt: receiptBytes, manifest: manifestBytes,
                administrationIdentity: [
                    receipt.version, receipt.jobs[Self.labels[0]]!, manifest.files["android-relay-service"]!,
                ])
        } catch { throw RelayAdmissionError.unavailable(.hostNeedsRepair) }
    }

    public var installedVersion: String? {
        guard
            let bytes = try? RelayPrivateFile.read(
                supportDirectory.appending(path: "host-services.json"), limit: 16_384),
            let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes)
        else { return nil }
        return receipt.version
    }

    public func install(
        bundled: URL, version: String, tunnel: Bool,
        runner: any CommandRunning = LiveCommandRunner(timeout: 30, outputLimit: 1_048_576)
    ) async throws {
        guard Self.validVersion(version) else { throw V2Error.invalid }
        _ = try httpOrigin
        let files = FileManager.default
        let state = supportDirectory.appending(path: "HostState")
        var database = state.appending(path: "channels.json")
        var admission = state.appending(path: "admission")
        let token = (try? configuredTunnelTokenFile()) ?? defaultTunnelTokenFile
        if let bytes = try? Data(contentsOf: agentsDirectory.appending(path: Self.labels[0] + ".plist")),
            let job = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
            let environment = job["EnvironmentVariables"] as? [String: String]
        {
            if let saved = environment["ANDROID_RELAY_ENROLLMENT_FILE"].flatMap({ try? Self.absoluteFile($0) }) {
                database = saved
            }
            if let saved = environment["ANDROID_RELAY_ADMISSION_FILE"].flatMap({ try? Self.absoluteFile($0) }) {
                admission = saved
            }
        }
        let hasTunnel = files.fileExists(atPath: tunnelPlist.path)
        let tunnelOff = hasTunnel ? try await Self.tunnelTurnedOff(runner: runner) : true
        let tunnelStaysOn = !tunnelOff && files.fileExists(atPath: token.path)
        let packages = supportDirectory.appending(path: "HostServices")
        let package = packages.appending(path: version)
        let logs = supportDirectory.appending(path: "logs")
        for directory in [
            supportDirectory, packages, package, logs, agentsDirectory, database.deletingLastPathComponent(),
            admission.deletingLastPathComponent(),
        ] {
            try files.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        if !files.fileExists(atPath: database.path) {
            guard
                files.createFile(
                    atPath: database.path, contents: Data(#"{"version":1,"enrollments":{}}"#.utf8),
                    attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
        if !files.fileExists(atPath: admission.path) {
            let key =
                Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "") + "\n"
            guard
                files.createFile(
                    atPath: admission.path, contents: Data(key.utf8),
                    attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: package.path)
        var digests: [String: String] = [:]
        for name in ["android-relay-service", "cloudflared"] {
            let destination = package.appending(path: name)
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            guard
                copyfile(bundled.appending(path: name).path, destination.path, nil, copyfile_flags_t(COPYFILE_DATA))
                    == 0
            else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path)
            digests[name] = try Self.digest(destination, privateExecutable: true)
        }
        let manifest = package.appending(path: "manifest.json")
        try JSONEncoder().encode(Manifest(format: 2, version: version, files: digests)).write(
            to: manifest, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
        let launchctl = URL(fileURLWithPath: "/bin/launchctl")
        let domain = "gui/\(getuid())"
        var jobs: [String: String] = [:]
        for label in Self.labels.prefix(tunnel || hasTunnel ? 2 : 1) {
            let target = domain + "/" + label
            let relay = label == Self.labels[0]
            let loaded = try await runner.run(executableURL: launchctl, arguments: ["print", target]).exitCode == 0
            if loaded {
                _ = try await runner.run(executableURL: launchctl, arguments: ["bootout", target])
                let deadline = ContinuousClock.now + .seconds(40)
                while try await runner.run(executableURL: launchctl, arguments: ["print", target]).exitCode == 0 {
                    guard ContinuousClock.now < deadline else { throw LaunchctlUnavailable() }
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
            let log = logs.appending(path: Self.logNames[relay ? 0 : 1])
            if files.fileExists(atPath: log.path) { try files.removeItem(at: log) }
            var job: [String: Any] = [
                "Label": label, "RunAtLoad": true, "KeepAlive": true,
                "ThrottleInterval": 30, "ExitTimeOut": 20, "ProcessType": "Background",
                "StandardOutPath": log.path, "StandardErrorPath": log.path,
            ]
            if relay {
                job["ProgramArguments"] = [package.appending(path: "android-relay-service").path]
                job["EnvironmentVariables"] = [
                    "ANDROID_RELAY_BIND": "\(origin.host!):\(origin.port!)",
                    "ANDROID_RELAY_ENROLLMENT_FILE": database.path, "ANDROID_RELAY_ADMISSION_FILE": admission.path,
                    "RUST_LOG": "warn",
                ]
            } else {
                job["ProgramArguments"] = [
                    package.appending(path: "cloudflared").path, "tunnel", "--no-autoupdate", "run", "--token-file",
                    token.path,
                ]
                job["EnvironmentVariables"] = ["TUNNEL_LOGLEVEL": "warn"]
            }
            let plist = agentsDirectory.appending(path: label + ".plist")
            let bytes = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            try bytes.write(to: plist, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
            jobs[label] = Self.sha(bytes)
            if relay || loaded || tunnelStaysOn {
                guard
                    try await runner.run(executableURL: launchctl, arguments: ["bootstrap", domain, plist.path])
                        .exitCode == 0
                else { throw LaunchctlUnavailable() }
            }
        }
        let receipt = supportDirectory.appending(path: "host-services.json")
        try JSONEncoder().encode(Receipt(format: 2, version: version, jobs: jobs)).write(to: receipt, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receipt.path)
        for old in try files.contentsOfDirectory(at: packages, includingPropertiesForKeys: nil)
        where old.lastPathComponent != version {
            try files.removeItem(at: old)
        }
    }

    private static let logNames = ["relay-backend.log", "cloudflared.log"]
    private static let retiredLogNames = [
        "relay-backend.log.1", "relay-backend.log.2", "relay-backend.log.3",
        "cloudflared-error.log", "cloudflared-error.log.1", "cloudflared-error.log.2",
    ]

    public func trimLogs() async {
        let folder = supportDirectory.appending(path: "logs")
        await Task.detached(priority: .utility) {
            for name in Self.logNames { ADBLogRetention.trim(folder.appending(path: name)) }
            for name in Self.retiredLogNames { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        }.value
    }

    public func uninstall(runner: any CommandRunning = LiveCommandRunner(timeout: 30, outputLimit: 65_536)) async throws
    {
        let files = FileManager.default
        let launchctl = URL(fileURLWithPath: "/bin/launchctl")
        for label in Self.labels {
            let target = "gui/\(getuid())/" + label
            if try await runner.run(executableURL: launchctl, arguments: ["print", target]).exitCode == 0 {
                _ = try await runner.run(executableURL: launchctl, arguments: ["bootout", target])
                let deadline = ContinuousClock.now + .seconds(40)
                while try await runner.run(executableURL: launchctl, arguments: ["print", target]).exitCode == 0 {
                    guard ContinuousClock.now < deadline else { throw LaunchctlUnavailable() }
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        for path in Self.labels.map({ agentsDirectory.appending(path: $0 + ".plist") })
            + [
                supportDirectory.appending(path: "HostServices"),
                supportDirectory.appending(path: "host-services.json"),
            ]
        {
            if files.fileExists(atPath: path.path) { try files.removeItem(at: path) }
        }
    }

    public static func isRegistered(_ label: String) async throws -> Bool {
        guard labels.contains(label) else { return false }
        let result = try await LiveCommandRunner(timeout: 1, outputLimit: 65_536).run(
            executableURL: URL(fileURLWithPath: "/bin/launchctl"),
            arguments: ["print", "gui/\(getuid())/\(label)"])
        return result.exitCode == 0
    }

    public static func restartTunnel(
        runner: any CommandRunning = LiveCommandRunner(timeout: 25, outputLimit: 65_536)
    ) async throws -> Bool {
        let executable = URL(fileURLWithPath: "/bin/launchctl")
        let target = "gui/\(getuid())/\(labels[1])"
        let stopped = try await runner.run(
            executableURL: executable,
            arguments: ["kill", "SIGTERM", target])
        if stopped.exitCode == 0 { return true }
        let result = try await runner.run(
            executableURL: executable,
            arguments: ["kickstart", target])
        return result.exitCode == 0
    }

    public enum TunnelSwitch: Equatable, Sendable {
        case on
        case off
        case stopped
        case notInstalled
    }

    struct LaunchctlUnavailable: Error {}

    public var tunnelPlist: URL { agentsDirectory.appending(path: Self.labels[1] + ".plist") }

    public func tunnelSwitch(
        runner: any CommandRunning = LiveCommandRunner(timeout: 2, outputLimit: 1_048_576)
    ) async throws -> TunnelSwitch {
        guard FileManager.default.fileExists(atPath: tunnelPlist.path) else { return .notInstalled }
        let target = "gui/\(getuid())/\(Self.labels[1])"
        let job = try await runner.run(
            executableURL: URL(fileURLWithPath: "/bin/launchctl"), arguments: ["print", target])
        if job.exitCode == 0 {
            let state = job.standardOutput.split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("state = ") }
            return state == "state = running" ? .on : .stopped
        }
        return try await Self.tunnelTurnedOff(runner: runner) ? .off : .stopped
    }

    public static func tunnelTurnedOff(
        runner: any CommandRunning = LiveCommandRunner(timeout: 2, outputLimit: 1_048_576)
    ) async throws -> Bool {
        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/bin/launchctl"),
            arguments: ["print-disabled", "gui/\(getuid())"])
        guard result.exitCode == 0 else { throw LaunchctlUnavailable() }
        let key = "\"\(labels[1])\""
        guard let line = result.standardOutput.split(whereSeparator: \.isNewline).first(where: { $0.contains(key) }),
            let value = line.components(separatedBy: "=>").last?.trimmingCharacters(in: .whitespaces)
        else { return false }
        return value == "disabled" || value == "true"
    }

    public func setTunnel(
        on: Bool, runner: any CommandRunning = LiveCommandRunner(timeout: 30, outputLimit: 1_048_576),
        unloadWait: Duration = .seconds(40), pollInterval: Duration = .milliseconds(500)
    ) async throws -> Bool {
        let launchctl = URL(fileURLWithPath: "/bin/launchctl")
        let domain = "gui/\(getuid())"
        let target = domain + "/" + Self.labels[1]
        guard FileManager.default.fileExists(atPath: tunnelPlist.path) else { return false }
        func run(_ arguments: String...) async throws -> Bool {
            try await runner.run(executableURL: launchctl, arguments: arguments).exitCode == 0
        }
        if on {
            guard try await run("enable", target) else { return false }
            if try await run("print", target) { return try await run("kickstart", target) }
            _ = try await run("bootstrap", domain, tunnelPlist.path)
            return try await run("print", target)
        }
        guard try await run("disable", target) else { return false }
        if try await run("print", target) { _ = try await run("bootout", target) }
        let deadline = ContinuousClock.now + unloadWait
        while try await run("print", target) {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: pollInterval)
        }
        return true
    }

    private static func absoluteFile(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw V2Error.invalid }
        return URL(fileURLWithPath: path)
    }
    private static func validVersion(_ value: String) -> Bool {
        ![".", ".."].contains(value) && (1...64).contains(value.utf8.count)
            && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || [45, 46, 95].contains($0)
            }
    }
    private static func sha(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func digest(_ url: URL, privateExecutable: Bool) throws -> String {
        let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | (privateExecutable ? O_NOFOLLOW : 0)
        let fd = Darwin.open(url.path, flags)
        guard fd >= 0 else { throw V2Error.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
            (1...536_870_912).contains(before.st_size),
            !privateExecutable || (before.st_uid == getuid() && before.st_mode & 0o7777 == 0o700)
        else { throw V2Error.invalid }
        var digest = SHA256()
        var count = 0
        while let data = try file.read(upToCount: 65_536), !data.isEmpty {
            count += data.count
            guard count <= before.st_size else { throw V2Error.invalid }
            digest.update(data: data)
        }
        var after = stat()
        guard count == before.st_size, fstat(fd, &after) == 0,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
            before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
            before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        else { throw V2Error.invalid }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
