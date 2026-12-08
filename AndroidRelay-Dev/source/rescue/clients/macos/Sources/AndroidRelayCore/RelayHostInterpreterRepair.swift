import Darwin
import Foundation

public extension RelayHostInstallation {
    enum RepairReason: Equatable, Sendable {
        case interpreterDigestChanged
        case otherHostChanges
    }

    struct RepairInspection: Equatable, Sendable {
        public let reason: RepairReason?
        public let observationPaths: [URL]
    }

    enum InterpreterRepairProgress: Equatable, Sendable {
        case validatingInstallation, validatingInterpreter, checkingInterpreter, savingManifest, inspectingInstallation
    }

    enum InterpreterRepairFailure: Error, Equatable, Sendable {
        case installationInvalid, interpreterUnavailable, interpreterPermissions, interpreterNotRegular
        case interpreterCheckFailed, interpreterCheckTimedOut, interpreterCheckCouldNotRun
        case interpreterChanged, installationChanged, manifestWriteFailed, inspectionFailed, cancelled
    }

    func inspectRepair() throws -> RepairInspection {
        let snapshot: Inspection
        do { snapshot = try inspect(includeAuxiliary: true, verifyInterpreter: false) }
        catch RelayAdmissionError.unavailable(.hostNeedsRepair) {
            return RepairInspection(reason: .otherHostChanges, observationPaths: observationPaths)
        }
        do {
            let changed = try Self.digest(snapshot.python, privateExecutable: false) != snapshot.pythonDigest
            if changed { _ = try Self.repairInterpreterPath(snapshot.python) }
            return RepairInspection(reason: changed ? .interpreterDigestChanged : nil,
                observationPaths: snapshot.observationPaths)
        } catch {
            return RepairInspection(reason: .otherHostChanges, observationPaths: snapshot.observationPaths)
        }
    }

    func refreshInterpreter(
        runner: any CommandRunning = LiveCommandRunner(timeout: 5),
        progress: @escaping @Sendable (InterpreterRepairProgress) async -> Void = { _ in }
    ) async throws -> Verified {
        await progress(.validatingInstallation)
        let snapshot: Inspection
        do { snapshot = try inspect(includeAuxiliary: true, verifyInterpreter: false) }
        catch { throw InterpreterRepairFailure.installationInvalid }

        await progress(.validatingInterpreter)
        let python = try Self.repairInterpreterPath(snapshot.python)
        let before = try Self.interpreterStamp(python)
        let digest: String
        do { digest = try Self.digest(python, privateExecutable: false) }
        catch { throw InterpreterRepairFailure.interpreterChanged }

        await progress(.checkingInterpreter)
        do {
            let result = try await runner.run(executableURL: python,
                arguments: ["-I", "-S", "-c", "import sys,syslog; assert sys.version_info >= (3, 9)"])
            guard result.exitCode == 0 else { throw InterpreterRepairFailure.interpreterCheckFailed }
        } catch let failure as InterpreterRepairFailure { throw failure }
        catch CommandRunnerError.timeout { throw InterpreterRepairFailure.interpreterCheckTimedOut }
        catch CommandRunnerError.launchFailed { throw InterpreterRepairFailure.interpreterCheckCouldNotRun }
        catch is CancellationError { throw InterpreterRepairFailure.cancelled }
        catch { throw InterpreterRepairFailure.interpreterCheckFailed }

        await progress(.savingManifest)
        guard !Task.isCancelled else { throw InterpreterRepairFailure.cancelled }
        do {
            guard try Self.interpreterStamp(python) == before,
                  try Self.resolvedInterpreter(snapshot.python) == python else {
                throw InterpreterRepairFailure.interpreterChanged
            }
        } catch { throw InterpreterRepairFailure.interpreterChanged }
        do {
            guard try inspect(includeAuxiliary: true, verifyInterpreter: false) == snapshot else {
                throw InterpreterRepairFailure.installationChanged
            }
        } catch { throw InterpreterRepairFailure.installationChanged }

        do { try Self.replaceInterpreterDigest(digest, in: snapshot) }
        catch { throw InterpreterRepairFailure.manifestWriteFailed }
        await progress(.inspectingInstallation)
        do { return try inspect() }
        catch { throw InterpreterRepairFailure.inspectionFailed }
    }
}

private extension RelayHostInstallation {
    static func resolvedInterpreter(_ path: URL) throws -> URL {
        guard let resolved = realpath(path.path, nil) else { throw InterpreterRepairFailure.interpreterUnavailable }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    static func repairInterpreterPath(_ path: URL) throws -> URL {
        let python = try resolvedInterpreter(path)
        let adminGroup = getgrnam("admin")?.pointee.gr_gid
        var candidate = python
        while true {
            var value = stat()
            guard stat(candidate.path, &value) == 0 else { throw InterpreterRepairFailure.interpreterUnavailable }
            let systemAdminDirectory = value.st_mode & S_IFMT == S_IFDIR
                && value.st_uid == 0 && value.st_gid == adminGroup
            guard value.st_uid == 0 || value.st_uid == getuid(), value.st_mode & 0o002 == 0,
                  value.st_mode & 0o020 == 0 || systemAdminDirectory,
                  value.st_mode & (S_ISUID | S_ISGID) == 0 else {
                throw InterpreterRepairFailure.interpreterPermissions
            }
            if candidate.path == "/" { break }
            candidate.deleteLastPathComponent()
        }
        var value = stat()
        guard stat(python.path, &value) == 0 else { throw InterpreterRepairFailure.interpreterUnavailable }
        guard value.st_mode & S_IFMT == S_IFREG else { throw InterpreterRepairFailure.interpreterNotRegular }
        return python
    }

    struct InterpreterStamp: Equatable {
        let device: dev_t, inode: ino_t, mode: mode_t, links: nlink_t, owner: uid_t, group: gid_t, size: off_t
        let modified: [Int], changed: [Int]
    }

    static func interpreterStamp(_ path: URL) throws -> InterpreterStamp {
        var value = stat()
        guard stat(path.path, &value) == 0 else { throw InterpreterRepairFailure.interpreterUnavailable }
        return InterpreterStamp(device: value.st_dev, inode: value.st_ino, mode: value.st_mode,
            links: value.st_nlink, owner: value.st_uid, group: value.st_gid, size: value.st_size,
            modified: [value.st_mtimespec.tv_sec, value.st_mtimespec.tv_nsec],
            changed: [value.st_ctimespec.tv_sec, value.st_ctimespec.tv_nsec])
    }

    static func replaceInterpreterDigest(_ digest: String, in snapshot: Inspection) throws {
        guard var manifest = try JSONSerialization.jsonObject(with: snapshot.manifest) as? [String: Any],
              var python = manifest["python"] as? [String: Any] else { throw V2Error.invalid }
        python["sha256"] = digest
        manifest["python"] = python
        let bytes = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        let target = snapshot.package.appending(path: "manifest.json")
        let temporary = target.deletingPathExtension().appendingPathExtension("refresh")
        var fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw V2Error.invalid }
        defer {
            if fd >= 0 { Darwin.close(fd) }
            _ = Darwin.unlink(temporary.path)
        }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw V2Error.invalid }
                offset += written
            }
        }
        guard fsync(fd) == 0 else { throw V2Error.invalid }
        let closed = Darwin.close(fd)
        fd = -1
        guard closed == 0, Darwin.rename(temporary.path, target.path) == 0 else { throw V2Error.invalid }
        let directory = Darwin.open(snapshot.package.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw V2Error.invalid }
        defer { Darwin.close(directory) }
        guard fsync(directory) == 0 else { throw V2Error.invalid }
    }
}
