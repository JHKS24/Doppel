import AndroidRelayCore
import Darwin
import Foundation

@MainActor final class MacHelperShellExecutionSource {
    private weak var root: ProductRoot?
    private let resourceURL: URL

    init(root: ProductRoot, resourceURL: URL? = Bundle.main.resourceURL) throws {
        guard let resourceURL else { throw HelperError.unavailable }
        self.root = root
        self.resourceURL = resourceURL
    }

    func configuration(
        rules: HelperRules, timeoutSeconds: Double = 30,
        workingDirectory: URL? = nil,
        scratchLimit: Int64 = Int64(HelperMacShellExecutionConfiguration.defaultScratchLimit)
    ) async throws
        -> HelperMacShellExecutionConfiguration
    {
        let protected = try await Self.protectedPaths()
        let preview = try await PreviewDiskCache.shared.currentDirectory()
        let work = try workingDirectory ?? Self.makeWorkingDirectory()
        let ownsWork = workingDirectory == nil
        do {
            return try .bundled(
                rules: rules, workingDirectory: work,
                protectedPaths: protected, protectedPreferenceDomains: Self.preferenceDomains,
                timeoutSeconds: timeoutSeconds, scratchLimit: scratchLimit,
                cleanupWorkingDirectory: ownsWork,
                currentProtectedPaths: { try await Self.protectedPaths() },
                acquireProtectionLease: {
                    let token = try await PreviewDiskCache.shared.acquireHelperShellLocationLease(expected: preview)
                    return {
                        PreviewDiskCache.shared.releaseHelperShellLocationLease(token)
                    }
                })
        } catch {
            if ownsWork { try? FileManager.default.removeItem(at: work) }
            throw error
        }
    }

    func makeWorkingDirectory() throws -> URL { try Self.makeWorkingDirectory() }

    func adbPath() -> String? {
        ToolDiscovery.locateBundledADB(resourceURL: resourceURL)?.path
    }

    func localBindings() -> HelperShellBindings {
        HelperShellBindings(["B": [Bundle.main.bundleURL.standardizedFileURL.path], "P": [String(getpid())]])
    }

    func phoneBindings() throws -> HelperShellBindings {
        guard let adb = ToolDiscovery.locateBundledADB(resourceURL: resourceURL) else {
            throw HelperMacShellExecutionError.adbUnavailable
        }
        let value = try Self.target(root, adb: adb)
        return HelperShellBindings(["package": [value.appPackage], "userId": [value.appUserID]])
    }

    func adbContext(
        configuration: HelperMacShellExecutionConfiguration,
        bindings: @escaping @Sendable () async throws -> HelperShellBindings
    ) async throws
        -> HelperMacADBExecutionContext
    {
        do {
            guard let adb = ToolDiscovery.locateBundledADB(resourceURL: resourceURL) else {
                throw HelperMacShellExecutionError.adbUnavailable
            }
            try await ADBServerStartupGate.prepare(executableURL: adb)
            if let root {
                if root.connection.devicesAreStale { await root.connection.refresh(reported: false) }
                let status = root.service.status
                if status?.connected != true || status?.helperInstallationID?.isEmpty != false
                    || status?.appUserId == nil
                {
                    await root.service.refresh(force: true, waitForFreshStatus: true)
                }
            }
            let initial = try Self.target(root, adb: adb)
            let environment = RelayIdentity.current.adbEnvironment(configuration.cleanEnvironment)
            let serial = initial.serial
            return .init(
                executableURL: adb, resourceURL: resourceURL, target: initial,
                environment: environment,
                prepareServer: { try await ADBServerStartupGate.prepare(executableURL: adb) },
                acquireServerLease: {
                    try await ADBServerStartupGate.acquireHelperExecutionLease(executableURL: adb)
                },
                currentTarget: { [weak root] in try await MainActor.run { try Self.target(root, adb: adb) } },
                currentBindings: bindings,
                shellUID: {
                    let result = try await LiveCommandRunner(
                        timeout: 3, outputLimit: 64,
                        environment: environment
                    ).run(
                        executableURL: adb,
                        arguments: ["-s", serial, "shell", "id -u"])
                    return try Self.shellUID(result)
                })
        } catch {
            configuration.discardUnusedWorkingDirectory()
            throw error
        }
    }

    nonisolated static func shellUID(_ result: CommandResult) throws -> String {
        guard result.exitCode == 0 else { throw HelperMacShellExecutionError.targetChanged }
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func unavailable(_ reason: String) -> HelperRouteFailure {
        .init(code: .peerRouteLost, detail: .object(["reason": .string(reason)]))
    }

    nonisolated static func selectedDevice(_ snapshot: HelperADBDeviceSnapshot, pairedDeviceID: String) throws
        -> AndroidDevice
    {
        guard !snapshot.devicesAreStale else { throw unavailable("deviceListStale") }
        guard let device = snapshot.device, device.isReady else { throw unavailable("noSelectedDevice") }
        guard snapshot.targetVerification == "verifiedCached", snapshot.mainDeviceID == pairedDeviceID else {
            throw unavailable("targetNotVerified")
        }
        return device
    }

    private static func target(_ root: ProductRoot?, adb: URL) throws -> HelperMacADBTarget {
        guard let root, !root.isPhone, root.preferences.isAuthority,
            let paired = root.pairings.main, let pairingID = paired.pairingID,
            let pairedDeviceID = paired.deviceID
        else {
            throw HelperMacShellExecutionError.adbUnavailable
        }
        guard let status = root.service.status, status.connected else { throw unavailable("phoneStatusUnavailable") }
        guard status.deviceID == pairedDeviceID, status.appPackage == RelayIdentity.current.companionPackage else {
            throw HelperMacShellExecutionError.targetChanged
        }
        guard let installationID = status.helperInstallationID, !installationID.isEmpty else {
            throw unavailable("phoneInstallationUnavailable")
        }
        guard let appUserID = status.appUserId, appUserID >= 0 else { throw unavailable("phoneUserUnavailable") }
        guard let trust = ADBServerStartupGate.helperExecutionIdentity(executableURL: adb) else {
            throw unavailable("adbServerUnavailable")
        }
        let snapshot = root.connection.helperADBDeviceSnapshot()
        let device = try selectedDevice(snapshot, pairedDeviceID: pairedDeviceID)
        return .init(
            installationID: installationID, pairingID: pairingID,
            deviceID: pairedDeviceID, serial: device.serial,
            transport: device.transport.rawValue, serverPort: RelayIdentity.current.adbPort,
            serverTrustIdentity: trust,
            connectionGeneration: root.mainEpoch.uuidString.lowercased() + ":" + snapshot.connectionGeneration,
            appPackage: RelayIdentity.current.companionPackage, appUserID: String(appUserID),
            remoteShellUID: "2000")
    }

    private static func protectedPaths() async throws -> [String] {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let preview = try await PreviewDiskCache.shared.currentDirectory()
        let paths = [
            support.appending(path: RelayIdentity.real.storageName),
            support.appending(path: RelayIdentity.clone.storageName),
            support.appending(path: "Doppel"),
            caches.appending(path: RelayIdentity.real.bundleIdentifier),
            caches.appending(path: RelayIdentity.clone.bundleIdentifier),
            caches.appending(path: RelayIdentity.real.storageName),
            caches.appending(path: RelayIdentity.clone.storageName),
            preview,
        ].map { $0.standardizedFileURL.path }
        return Array(Set(paths)).sorted()
    }

    static let preferenceDomains = [
        RelayIdentity.real.bundleIdentifier, RelayIdentity.clone.bundleIdentifier,
        RelayIdentity.real.scoped("local.androidrelay.product"),
        RelayIdentity.clone.scoped("local.androidrelay.product"),
        RelayIdentity.real.scoped("local.androidrelay.screen"),
        RelayIdentity.clone.scoped("local.androidrelay.screen"),
        RelayIdentity.real.scoped("local.androidrelay.login-item"),
        RelayIdentity.clone.scoped("local.androidrelay.login-item"),
        RelayIdentity.real.scoped("local.androidrelay.phone"),
        RelayIdentity.clone.scoped("local.androidrelay.phone"),
        RelayIdentity.real.scoped("local.androidrelay.mirrorlab.lan"),
        RelayIdentity.clone.scoped("local.androidrelay.mirrorlab.lan"),
        IndependentStageTrace.defaultsDomain,
    ]

    private static func makeWorkingDirectory() throws -> URL {
        let template = FileManager.default.temporaryDirectory
            .appending(path: "\(RelayIdentity.current.bundleIdentifier)-helper-shell-XXXXXX").path
        var bytes = Array(template.utf8CString)
        guard bytes.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress) }) != nil else {
            throw HelperError.storeError
        }
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        let path = String(decoding: bytes[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
