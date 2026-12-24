import AndroidRelayCore
import Darwin
import Foundation

public enum RelayEnrollmentMigrationCommand {
    public static let argument = "--export-relay-enrollment"
    public static func isRequested(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix(argument) }
    }
    enum Failure: String, Error {
        case invalidArguments = "relay_migration_invalid_arguments"
        case appRunning = "relay_migration_app_running"
        case lockUnavailable = "relay_migration_lock_unavailable"
        case storeUnreadable = "relay_migration_store_unreadable"
        case invalidStore = "relay_migration_invalid_store"
        case outputFailed = "relay_migration_output_failed"
    }

    public static func runIfRequested(_ arguments: [String]) async -> Int32? {
        await run(
            arguments, persistence: RelayConfigurationKeychain(),
            lockURL:
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "\(RelayIdentity.current.storageName)/Runtime/main-app.lock"))
    }

    static func run(
        _ arguments: [String], persistence: any PairedDevicePersistence, lockURL: URL,
        standardOutput: FileHandle = .standardOutput, standardError: FileHandle = .standardError
    ) async -> Int32? {
        guard isRequested(arguments) else { return nil }
        return await Task.detached {
            do {
                let destination: URL?
                if arguments.count == 2, arguments[1] == argument {
                    destination = nil
                } else if arguments.count == 4, arguments[1] == argument, arguments[2] == "--output",
                    arguments[3].hasPrefix("/"), !arguments[3].utf8.contains(0)
                {
                    destination = URL(fileURLWithPath: arguments[3])
                } else {
                    throw Failure.invalidArguments
                }
                let lease: ApplicationInstanceLock
                do {
                    guard let acquired = try ApplicationInstanceLock.acquire(at: lockURL) else {
                        throw Failure.appRunning
                    }
                    lease = acquired
                } catch let failure as Failure { throw failure } catch { throw Failure.lockUnavailable }
                try withExtendedLifetime(lease) {
                    let saved: PairedDevices
                    do {
                        if let aggregate = try persistence.loadDevices(allowAuthenticationUI: true) {
                            saved = aggregate
                        } else if let legacy = try persistence.load(allowAuthenticationUI: true) {
                            saved = PairedDevices(legacy: legacy)
                        } else {
                            throw Failure.invalidStore
                        }
                    } catch let failure as Failure { throw failure } catch { throw Failure.storeUnreadable }
                    let json: Data
                    do { json = try RelayAdmissionClient.migration(saved) } catch { throw Failure.invalidStore }
                    do {
                        if let destination {
                            try writePrivate(json, to: destination)
                        } else {
                            try standardOutput.write(contentsOf: json)
                        }
                    } catch { throw Failure.outputFailed }
                }
                return 0
            } catch {
                let failure = (error as? Failure) ?? .storeUnreadable
                try? standardError.write(contentsOf: Data((failure.rawValue + "\n").utf8))
                return 1
            }
        }.value
    }

    private static func writePrivate(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.outputFailed }
        defer { Darwin.close(fd) }
        var complete = false
        var original = stat()
        guard fstat(fd, &original) == 0 else { throw Failure.outputFailed }
        defer {
            var current = stat()
            if !complete, lstat(url.path, &current) == 0,
                current.st_dev == original.st_dev, current.st_ino == original.st_ino
            {
                _ = unlink(url.path)
            }
        }
        guard fchmod(fd, 0o600) == 0 else { throw Failure.outputFailed }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Failure.outputFailed }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw Failure.outputFailed }
        complete = true
    }
}
