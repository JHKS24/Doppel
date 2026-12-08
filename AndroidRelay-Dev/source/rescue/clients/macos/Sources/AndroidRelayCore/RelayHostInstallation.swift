import CryptoKit
import Darwin
import Foundation

public struct RelayHostInstallation: Sendable {
    public static let labels = [RelayIdentity.current.scoped("local.androidrelay.relay-backend"), RelayIdentity.current.scoped("local.androidrelay.cloudflare-tunnel")]
    public let supportDirectory: URL
    public let agentsDirectory: URL
    public let origin: URL
    public init(supportDirectory: URL, agentsDirectory: URL,
                origin: URL = URL(string: "ws://127.0.0.1:\(RelayIdentity.current.relayPort)")!) {
        self.supportDirectory = supportDirectory; self.agentsDirectory = agentsDirectory; self.origin = origin
    }
    public static var current: Self {
        Self(supportDirectory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: RelayIdentity.current.storageName),
            agentsDirectory: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents"))
    }
    public var observationPaths: [URL] {
        [supportDirectory, supportDirectory.appending(path: "host-services.json"),
         supportDirectory.appending(path: "HostServices"), agentsDirectory]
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

    public struct Verified: Sendable, Equatable {
        public let admissionFile: URL
        public let tunnelTokenFile: URL
        public let observationPaths: [URL]
        let receipt: Data
        let manifest: Data
    }
    public struct AdministrationVerified: Sendable, Equatable {
        public let admissionFile: URL
        public let observationPaths: [URL]
        private let identity: [String]
        init(_ value: Inspection) {
            admissionFile = value.admissionFile; observationPaths = value.observationPaths
            identity = value.administrationIdentity
        }
    }
    struct Inspection: Equatable {
        let admissionFile: URL, tunnelTokenFile: URL?
        let observationPaths: [URL]
        let receipt: Data, manifest: Data
        let administrationIdentity: [String]
        let package: URL, python: URL, pythonDigest: String
    }
    private struct Receipt: Decodable { let format: Int; let version: String; let jobs: [String: String] }
    private struct Manifest: Decodable {
        struct Python: Decodable { let path: String; let sha256: String }
        let format: Int; let version: String; let files: [String: String]; let python: Python
    }

    public func inspect() throws -> Verified {
        let value = try inspect(includeAuxiliary: true)
        return Verified(admissionFile: value.admissionFile, tunnelTokenFile: value.tunnelTokenFile!,
            observationPaths: value.observationPaths, receipt: value.receipt, manifest: value.manifest)
    }
    public func inspectAdministration() throws -> AdministrationVerified {
        AdministrationVerified(try inspect(includeAuxiliary: false))
    }
    func inspect(includeAuxiliary: Bool, verifyInterpreter: Bool = true) throws -> Inspection {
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
            guard receipt.format == 1, Self.validVersion(receipt.version),
                  Set(receipt.jobs.keys) == Set(Self.labels) else { throw V2Error.invalid }
            let package = supportDirectory.appending(path: "HostServices").appending(path: receipt.version)
            guard lstat(package.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                  metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0 else { throw V2Error.invalid }
            let manifestURL = package.appending(path: "manifest.json")
            let manifestBytes = try RelayPrivateFile.read(manifestURL, limit: 16_384)
            let manifest = try JSONDecoder().decode(Manifest.self, from: manifestBytes)
            guard manifest.format == 1, manifest.version == receipt.version,
                  Set(manifest.files.keys) == Set(["android-relay-service", "cloudflared", "managed_log_process.py"])
            else { throw V2Error.invalid }
            var observed = observationPaths + [package, manifestURL]
            for name in includeAuxiliary ? manifest.files.keys.sorted() : ["android-relay-service"] {
                let url = package.appending(path: name)
                guard try Self.digest(url, privateExecutable: true) == manifest.files[name] else { throw V2Error.invalid }
                observed.append(url)
            }
            let python = try Self.absoluteFile(manifest.python.path)
            if includeAuxiliary {
                guard access(python.path, X_OK) == 0 else { throw V2Error.invalid }
                if verifyInterpreter {
                    guard try Self.digest(python, privateExecutable: false) == manifest.python.sha256 else { throw V2Error.invalid }
                }
                observed += [python, python.resolvingSymlinksInPath()]
            }
            var admission: URL?, tunnelToken: URL?
            for label in includeAuxiliary ? Self.labels : [Self.labels[0]] {
                let url = agentsDirectory.appending(path: label + ".plist")
                let bytes = try RelayPrivateFile.read(url, limit: 65_536)
                guard Self.sha(bytes) == receipt.jobs[label],
                      let job = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
                      job["Label"] as? String == label,
                      let arguments = job["ProgramArguments"] as? [String] else { throw V2Error.invalid }
                let relay = label == Self.labels[0]
                let logName = relay ? "relay-backend" : "cloudflared"
                let prefix = [python.path, package.appending(path: "managed_log_process.py").path,
                    "--stdout", supportDirectory.appending(path: "logs/\(logName).log").path,
                    "--stderr", supportDirectory.appending(path: "logs/\(logName)-error.log").path, "--"]
                if relay {
                    guard arguments == prefix + [package.appending(path: "android-relay-service").path],
                          let environment = job["EnvironmentVariables"] as? [String: String],
                          environment["ANDROID_RELAY_BIND"] == "\(origin.host ?? ""):\(origin.port ?? 0)",
                          let keyPath = environment["ANDROID_RELAY_ADMISSION_FILE"],
                          let databasePath = environment["ANDROID_RELAY_ENROLLMENT_FILE"] else { throw V2Error.invalid }
                    admission = try Self.absoluteFile(keyPath)
                    _ = try Self.absoluteFile(databasePath)
                    observed.append(admission!)
                } else {
                    guard arguments.count == prefix.count + 6,
                          Array(arguments.dropLast()) == prefix + [package.appending(path: "cloudflared").path,
                            "tunnel", "--no-autoupdate", "run", "--token-file"] else { throw V2Error.invalid }
                    tunnelToken = try Self.absoluteFile(arguments.last!)
                }
            }
            _ = try httpOrigin
            return Inspection(admissionFile: admission!, tunnelTokenFile: tunnelToken, observationPaths: observed,
                receipt: receiptBytes, manifest: manifestBytes,
                administrationIdentity: [receipt.version, receipt.jobs[Self.labels[0]]!, manifest.files["android-relay-service"]!],
                package: package, python: python, pythonDigest: manifest.python.sha256)
        } catch { throw RelayAdmissionError.unavailable(.hostNeedsRepair) }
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
        let stopped = try await runner.run(executableURL: executable,
            arguments: ["kill", "SIGTERM", target])
        if stopped.exitCode == 0 { return true }
        let result = try await runner.run(executableURL: executable,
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

    private var tunnelPlist: URL { agentsDirectory.appending(path: Self.labels[1] + ".plist") }

    public func tunnelSwitch(
        runner: any CommandRunning = LiveCommandRunner(timeout: 2, outputLimit: 1_048_576)
    ) async throws -> TunnelSwitch {
        guard FileManager.default.fileExists(atPath: tunnelPlist.path) else { return .notInstalled }
        let target = "gui/\(getuid())/\(Self.labels[1])"
        if try await runner.run(executableURL: URL(fileURLWithPath: "/bin/launchctl"), arguments: ["print", target]).exitCode == 0 {
            return .on
        }
        return try await Self.tunnelTurnedOff(runner: runner) ? .off : .stopped
    }

    public static func tunnelTurnedOff(
        runner: any CommandRunning = LiveCommandRunner(timeout: 2, outputLimit: 1_048_576)
    ) async throws -> Bool {
        let result = try await runner.run(executableURL: URL(fileURLWithPath: "/bin/launchctl"),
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
        let domain = "gui/\(getuid())", target = domain + "/" + Self.labels[1]
        guard FileManager.default.fileExists(atPath: tunnelPlist.path) else { return false }
        func run(_ arguments: String...) async throws -> Bool {
            try await runner.run(executableURL: launchctl, arguments: arguments).exitCode == 0
        }
        if on {
            guard try await run("enable", target) else { return false }
            if try await run("print", target) { _ = try await run("kickstart", target); return true }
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
            && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0)
                || (48...57).contains($0) || [45, 46, 95].contains($0) }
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
        var digest = SHA256(), count = 0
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
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw V2Error.invalid }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
