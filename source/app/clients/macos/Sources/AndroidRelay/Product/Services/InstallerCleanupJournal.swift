import AndroidRelayCore
import Foundation

actor InstallerCleanupJournal {
    struct Entry: Codable, Equatable, Sendable {
        let device: String
        let path: String
        var retainedUntil: Date? = nil
    }
    static var defaultURL: URL? {
        guard !ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "") else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Runtime/installer-cleanup-v1.json")
    }
    private let url: URL?
    private let now: @Sendable () -> Date
    private var entries: [Entry] = []
    private var loaded = false
    init(url: URL? = InstallerCleanupJournal.defaultURL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        self.now = now
    }
    func pending() throws -> [Entry] {
        try load()
        let time = now()
        return entries.filter { $0.retainedUntil.map { $0 > time } != true }
    }
    func add(device: String, path: String) throws {
        try load()
        try Self.validate(path)
        let entry = Entry(device: device, path: path)
        if let index = entries.firstIndex(where: { $0.device == device && $0.path == path }) {
            guard entries[index].retainedUntil != nil else { return }
            var next = entries
            next[index].retainedUntil = nil
            try save(next)
            return
        }
        guard entries.count < 128, !device.isEmpty, device.utf8.count <= 256 else { throw V2Error.size }
        var next = entries
        next.append(entry)
        try save(next)
    }
    func removed(device: String, path: String) throws {
        try load()
        try save(entries.filter { $0.device != device || $0.path != path })
    }
    func retainForResume(device: String, path: String, until: Date) throws -> Bool {
        try load()
        try Self.validate(path)
        let time = now()
        guard path.hasPrefix("c7:"), until > time,
            let index = entries.firstIndex(where: { $0.device == device && $0.path == path })
        else { return false }
        var next = entries
        next[index].retainedUntil = min(until, time.addingTimeInterval(86_400))
        try save(next)
        return true
    }
    func remove(device: String) throws {
        try load()
        try save(entries.filter { $0.device != device })
    }
    private func load() throws {
        guard !loaded else { return }
        if let url, FileManager.default.fileExists(atPath: url.path) {
            let meta = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 131_072 else {
                throw V2Error.invalid
            }
            let next = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
            guard next.count <= 128 else { throw V2Error.size }
            for item in next { try Self.validate(item.path) }
            entries = next
        }
        loaded = true
    }
    static func gatewayResource(_ path: String) -> (id: String, scope: String)? {
        if path.hasPrefix("c7:"), path.count == 35,
            path.dropFirst(3).allSatisfy({ $0.isHexDigit && !$0.isUppercase })
        {
            return (String(path.dropFirst(3)), "staged")
        }
        guard (try? CompanionUpdateContract.removeArguments(serial: "validation", remotePath: path)) != nil,
            let name = path.split(separator: "/").last
        else { return nil }
        let uuid = name.dropFirst("android-relay-companion-update-".count).dropLast(4)
        return (uuid.replacingOccurrences(of: "-", with: ""), "legacy")
    }
    private static func validate(_ path: String) throws {
        guard gatewayResource(path) != nil else { throw V2Error.invalid }
    }
    private func save(_ next: [Entry]) throws {
        if let url {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        entries = next
    }
}
