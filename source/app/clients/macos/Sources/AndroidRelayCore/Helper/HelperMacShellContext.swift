import CryptoKit
import Darwin
import Foundation

public enum HelperMacShellExecutionError: Error, Equatable, Sendable {
    case invalidPlan
    case invalidConfiguration
    case policyChanged
    case sandboxUnavailable
    case responsibilityUnavailable
    case targetChanged
    case adbUnavailable
    case spawnFailed(Int32)
    case processIdentityUnavailable
}

public struct HelperMacShellExecutionConfiguration: Sendable {
    public static let outputLimit = 64 * 1024
    public static let defaultScratchLimit = 64 * 1024 * 1024
    public static let environmentVersion = 1

    public let policyURL: URL
    public let policyHash: String
    public let homeDirectory: URL
    public let workingDirectory: URL
    public let applicationTemporaryDirectory: URL
    public let applicationBundleURL: URL
    public let protectedPaths: [String]
    public let protectedPreferenceDomains: [String]
    public let timeoutSeconds: Double
    public let scratchLimit: Int64
    public let cleanupWorkingDirectory: Bool
    public let currentProtectedPaths: (@Sendable () async throws -> [String])?
    public let acquireProtectionLease: (@Sendable () async throws -> (@Sendable () -> Void))?
    public var refusalProvider: HelperShellMacRefusal.Provider {
        let names = [RelayIdentity.current.name, applicationBundleURL.deletingPathExtension().lastPathComponent]
        let preferences = homeDirectory.appending(path: "Library/Preferences")
        return .init(
            homeDirectory: homeDirectory.path, storagePaths: protectedPaths,
            preferenceDomains: protectedPreferenceDomains,
            preferencePlistPaths: protectedPreferenceDomains.map { preferences.appending(path: $0 + ".plist").path },
            appNames: names, processNames: names + [ProcessInfo.processInfo.processName],
            pids: [Int64(getpid())], pgids: [Int64(getpgrp())])
    }

    private let policyBytes: Data
    private let policyProfile: String

    static func realPath(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.path }
        defer { free(path) }
        return String(cString: path)
    }

    public init(
        policyURL: URL, policyHash: String, homeDirectory: URL,
        workingDirectory: URL,
        applicationTemporaryDirectory: URL = FileManager.default.temporaryDirectory,
        applicationBundleURL: URL, protectedPaths: [String],
        protectedPreferenceDomains: [String], timeoutSeconds: Double = 30,
        scratchLimit: Int64 = Int64(defaultScratchLimit),
        cleanupWorkingDirectory: Bool = false,
        currentProtectedPaths: (@Sendable () async throws -> [String])? = nil,
        acquireProtectionLease: (@Sendable () async throws -> (@Sendable () -> Void))? = nil
    ) throws {
        let bytes = try Data(contentsOf: policyURL, options: .mappedIfSafe)
        guard let profile = String(data: bytes, encoding: .utf8) else {
            throw HelperMacShellExecutionError.invalidConfiguration
        }
        self.policyURL = policyURL
        self.policyHash = policyHash
        self.homeDirectory = homeDirectory
        self.workingDirectory = workingDirectory
        self.applicationTemporaryDirectory = URL(fileURLWithPath: Self.realPath(applicationTemporaryDirectory))
        self.applicationBundleURL = applicationBundleURL
        self.protectedPaths = protectedPaths
        self.protectedPreferenceDomains = protectedPreferenceDomains
        self.timeoutSeconds = min(900, max(0.1, timeoutSeconds))
        self.scratchLimit = scratchLimit
        self.cleanupWorkingDirectory = cleanupWorkingDirectory
        self.currentProtectedPaths = currentProtectedPaths
        self.acquireProtectionLease = acquireProtectionLease
        self.policyBytes = bytes
        self.policyProfile = profile
        try validate()
    }

    public static func bundled(
        rules: HelperRules, workingDirectory: URL,
        protectedPaths: [String], protectedPreferenceDomains: [String],
        timeoutSeconds: Double = 30,
        scratchLimit: Int64 = Int64(defaultScratchLimit),
        cleanupWorkingDirectory: Bool = false,
        currentProtectedPaths: (@Sendable () async throws -> [String])? = nil,
        acquireProtectionLease: (@Sendable () async throws -> (@Sendable () -> Void))? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationBundleURL: URL = Bundle.main.bundleURL
    ) throws -> Self {
        guard
            let policyURL = Bundle.module.url(
                forResource: "mac-shell", withExtension: "sb",
                subdirectory: "HelperResources")
        else {
            throw HelperMacShellExecutionError.sandboxUnavailable
        }
        return try .init(
            policyURL: policyURL, policyHash: rules.macShellPolicyHash,
            homeDirectory: homeDirectory, workingDirectory: workingDirectory,
            applicationTemporaryDirectory: FileManager.default.temporaryDirectory,
            applicationBundleURL: applicationBundleURL,
            protectedPaths: protectedPaths,
            protectedPreferenceDomains: protectedPreferenceDomains,
            timeoutSeconds: timeoutSeconds, scratchLimit: scratchLimit,
            cleanupWorkingDirectory: cleanupWorkingDirectory,
            currentProtectedPaths: currentProtectedPaths,
            acquireProtectionLease: acquireProtectionLease)
    }

    func validate() throws {
        guard policyURL.isFileURL, homeDirectory.isFileURL, workingDirectory.isFileURL,
            applicationTemporaryDirectory.isFileURL,
            applicationBundleURL.isFileURL, homeDirectory.path.hasPrefix("/"),
            workingDirectory.path.hasPrefix("/"), applicationTemporaryDirectory.path.hasPrefix("/"),
            applicationBundleURL.path.hasPrefix("/"),
            protectedPaths.count <= 12, protectedPreferenceDomains.count <= 16,
            scratchLimit > 0, policyHash.count == 64,
            ([
                policyURL.path, homeDirectory.path, workingDirectory.path, applicationTemporaryDirectory.path,
                applicationBundleURL.path,
            ] + protectedPaths
                + protectedPreferenceDomains).allSatisfy({
                    !$0.isEmpty && !$0.contains("\0") && !$0.contains("\n") && !$0.contains("\r")
                })
        else { throw HelperMacShellExecutionError.invalidConfiguration }
        guard protectedPaths.allSatisfy({ $0.hasPrefix("/") }) else {
            throw HelperMacShellExecutionError.invalidConfiguration
        }
        var info = stat()
        guard lstat(workingDirectory.path, &info) == 0, info.st_uid == getuid(),
            info.st_mode & S_IFMT == S_IFDIR
        else {
            throw HelperMacShellExecutionError.invalidConfiguration
        }
        let bytes = try Data(contentsOf: policyURL, options: .mappedIfSafe)
        let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard actual == policyHash, bytes == policyBytes else {
            throw HelperMacShellExecutionError.policyChanged
        }
    }

    public var cleanEnvironment: [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "HOME": homeDirectory.path,
            "TMPDIR": workingDirectory.path,
            "XDG_CACHE_HOME": workingDirectory.path,
            "LANG": "en_US.UTF-8",
        ]
    }

    public func discardUnusedWorkingDirectory() {
        guard cleanupWorkingDirectory else { return }
        var info = stat()
        guard lstat(workingDirectory.path, &info) == 0, info.st_uid == getuid(),
            info.st_mode & S_IFMT == S_IFDIR
        else { return }
        try? FileManager.default.removeItem(at: workingDirectory)
    }

    var sandboxArgumentsPrefix: [String] {
        var paths = protectedPaths
        while paths.count < 12 { paths.append("/private/var/empty/doppel-helper-protected-\(paths.count)") }
        var domains = protectedPreferenceDomains
        while domains.count < 16 { domains.append("invalid.doppel.helper.unused.\(domains.count)") }
        let temporaryPattern = NSRegularExpression.escapedPattern(for: applicationTemporaryDirectory.path)
        var result = [
            "/usr/bin/sandbox-exec", "-p", policyProfile,
            "-D", "HOME=\(homeDirectory.path)",
            "-D", "WORK_DIR=\(workingDirectory.path)",
            "-D", "APP_BUNDLE=\(applicationBundleURL.path)",
            "-D", "APP_TEMP_ROOT_PATTERN=\(temporaryPattern)",
        ]
        for (index, path) in paths.enumerated() { result += ["-D", "PROTECTED_\(index)=\(path)"] }
        for (index, domain) in domains.enumerated() { result += ["-D", "PREFERENCE_\(index)=\(domain)"] }
        return result
    }
}

public struct HelperMacADBTarget: Equatable, Sendable {
    public let installationID: String
    public let pairingID: String
    public let deviceID: String
    public let serial: String
    public let transport: String
    public let serverPort: UInt16
    public let serverTrustIdentity: String
    public let connectionGeneration: String
    public let appPackage: String
    public let appUserID: String
    public let remoteShellUID: String

    public init(
        installationID: String, pairingID: String, deviceID: String,
        serial: String, transport: String, serverPort: UInt16,
        serverTrustIdentity: String, connectionGeneration: String,
        appPackage: String, appUserID: String, remoteShellUID: String
    ) {
        self.installationID = installationID
        self.pairingID = pairingID
        self.deviceID = deviceID
        self.serial = serial
        self.transport = transport
        self.serverPort = serverPort
        self.serverTrustIdentity = serverTrustIdentity
        self.connectionGeneration = connectionGeneration
        self.appPackage = appPackage
        self.appUserID = appUserID
        self.remoteShellUID = remoteShellUID
    }

    public var binding: String {
        let fields = [
            installationID, pairingID, deviceID, serial, transport,
            String(serverPort), serverTrustIdentity, connectionGeneration,
            appPackage, appUserID, remoteShellUID,
        ]
        return SHA256.hash(data: Data(("doppel-helper-adb-target-v1\n" + fields.joined(separator: "\n")).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public var standingBinding: String {
        let fields = [installationID, pairingID, deviceID, appPackage, appUserID, remoteShellUID]
        return SHA256.hash(data: Data(("doppel-helper-adb-standing-v1\n" + fields.joined(separator: "\n")).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func validate() throws {
        let values = [
            installationID, pairingID, deviceID, serial, transport,
            serverTrustIdentity, connectionGeneration, appPackage, appUserID, remoteShellUID,
        ]
        guard serverPort > 0,
            values.allSatisfy({ !$0.isEmpty && !$0.contains("\0") && !$0.contains("\n") && !$0.contains("\r") }),
            appUserID == "0" || (appUserID.first != "0" && appUserID.allSatisfy(\.isNumber)),
            remoteShellUID == "2000"
        else { throw HelperMacShellExecutionError.adbUnavailable }
    }
}

public struct HelperMacADBExecutionContext: Sendable {
    public let executableURL: URL
    public let resourceURL: URL
    public let target: HelperMacADBTarget
    public let environment: [String: String]
    public let prepareServer: @Sendable () async throws -> Void
    public let acquireServerLease: @Sendable () async throws -> (@Sendable () -> Void)
    public let currentTarget: @Sendable () async throws -> HelperMacADBTarget
    public let currentBindings: @Sendable () async throws -> HelperShellBindings
    public let shellUID: @Sendable () async throws -> String

    public init(
        executableURL: URL, resourceURL: URL, target: HelperMacADBTarget,
        environment: [String: String],
        prepareServer: @escaping @Sendable () async throws -> Void,
        acquireServerLease: @escaping @Sendable () async throws -> (@Sendable () -> Void),
        currentTarget: @escaping @Sendable () async throws -> HelperMacADBTarget,
        currentBindings: @escaping @Sendable () async throws -> HelperShellBindings,
        shellUID: @escaping @Sendable () async throws -> String
    ) {
        self.executableURL = executableURL
        self.resourceURL = resourceURL
        self.target = target
        self.environment = environment
        self.prepareServer = prepareServer
        self.acquireServerLease = acquireServerLease
        self.currentTarget = currentTarget
        self.currentBindings = currentBindings
        self.shellUID = shellUID
    }
}

public struct HelperMacExecutionIdentity: Codable, Equatable, Sendable {
    public let bootID: String
    public let pid: Int32
    public let processGroupID: Int32
    public let sessionID: Int32
    public let started: UInt64

    public init(
        bootID: String, pid: Int32, processGroupID: Int32,
        sessionID: Int32, started: UInt64
    ) {
        self.bootID = bootID
        self.pid = pid
        self.processGroupID = processGroupID
        self.sessionID = sessionID
        self.started = started
    }
}

public enum HelperMacExecutionRecoveryResult: Equatable, Sendable {
    case notFound
    case terminated
    case ownershipUnconfirmed
}
