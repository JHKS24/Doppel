import Darwin
import Foundation

enum ADBClientReceipt {
    struct Record: Codable {
        let child: ADBServerHandoff.Owner
        let parent: ADBServerHandoff.Owner
        func abandoned(child current: ADBServerHandoff.ProcessNode?, parent currentParent: ADBServerHandoff.Owner?)
            -> Bool
        {
            current?.owner == child && current?.parent == 1 && currentParent != parent
                && parent.started <= child.started
        }
    }
    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.storageName).appendingPathComponent("adb-clients")
    }
    static func record(_ process: Process) -> URL? {
        guard let executableURL = process.executableURL else { return nil }
        return record(pid: process.processIdentifier, executableURL: executableURL)
    }
    static func record(pid: Int32, executableURL: URL) -> URL? {
        guard RelayIdentity.current.isClone, Bundle.main.bundleIdentifier == RelayIdentity.clone.bundleIdentifier,
            executableURL.path.hasPrefix(Bundle.main.bundleURL.path + "/Contents/"),
            executableURL.lastPathComponent == "adb",
            let child = ADBServerHandoff.process(pid), child.parent == getpid(),
            let parent = ADBServerHandoff.owner(getpid())
        else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("\(child.owner.pid)-\(child.owner.started).json")
            try JSONEncoder().encode(Record(child: child.owner, parent: parent)).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return file
        } catch {
            RelayRuntimeMetrics.shared.record("adb.clientReceiptFailed")
            return nil
        }
    }
    static func release(_ file: URL) {
        if let data = try? Data(contentsOf: file),
            let record = try? JSONDecoder().decode(Record.self, from: data),
            ADBServerHandoff.owner(record.child.pid) == record.child
        {
            return
        }
        try? FileManager.default.removeItem(at: file)
    }
    static func clean(bundle: URL, trash: URL, runningBundles: Set<String>) async throws {
        guard
            let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        else { return }
        for file in files where file.pathExtension == "json" {
            guard
                let properties = try? file.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                ]),
                properties.isRegularFile == true, properties.isSymbolicLink != true,
                let size = properties.fileSize, size <= 8192,
                let data = try? Data(contentsOf: file), data.count <= 8192,
                let record = try? JSONDecoder().decode(Record.self, from: data)
            else { continue }
            let child = ADBServerHandoff.process(record.child.pid)
            if child?.owner != record.child {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            guard let child, record.abandoned(child: child, parent: ADBServerHandoff.owner(record.parent.pid)),
                ADBServerHandoff.staleClient(
                    child, currentBundle: bundle, trash: trash,
                    runningBundles: runningBundles, provenOwnership: true,
                    bundleIdentity: { Bundle(url: $0)?.bundleIdentifier }),
                record.abandoned(
                    child: ADBServerHandoff.process(record.child.pid), parent: ADBServerHandoff.owner(record.parent.pid)
                )
            else { continue }
            try await ADBServerHandoff.stopClient(record.child)
            try? FileManager.default.removeItem(at: file)
        }
    }
}
