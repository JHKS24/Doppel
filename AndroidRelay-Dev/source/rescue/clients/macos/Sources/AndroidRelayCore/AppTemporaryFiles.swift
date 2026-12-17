import Darwin
import Foundation

public enum AppTemporaryFiles {
    public static let protectedPrefixes = ["AndroidRelay-Preview-", "Relay-Mirror-Preview-", "android-relay-icon-"]
    public static func url(prefix: String, base: URL = FileManager.default.temporaryDirectory) -> URL {
        precondition(protectedPrefixes.contains(prefix))
        return base.appendingPathComponent(prefix + "\(getpid())-" + UUID().uuidString, isDirectory: true)
    }
    public static func clean(
        base: URL = FileManager.default.temporaryDirectory,
        isAlive: (Int32) -> Bool = processIsAlive,
        bootTime: Date? = nil
    ) throws {
        let boot = try bootTime ?? systemBootTime()
        let manager = FileManager.default
        for url in try manager.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [
                .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey,
            ])
        {
            guard let prefix = protectedPrefixes.first(where: { url.lastPathComponent.hasPrefix($0) }) else { continue }
            let suffix = String(url.lastPathComponent.dropFirst(prefix.count))
            let values = try url.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey,
            ])
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            if UUID(uuidString: suffix) != nil {
                guard let modified = values.contentModificationDate, let created = values.creationDate,
                    modified < boot, created < boot
                else { continue }
            } else {
                guard let separator = suffix.firstIndex(of: "-"),
                    let pid = Int32(suffix[..<separator]), pid > 0,
                    UUID(uuidString: String(suffix[suffix.index(after: separator)...])) != nil,
                    !isAlive(pid)
                else { continue }
            }
            try manager.removeItem(at: url)
        }
    }
    public static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }
    private static func systemBootTime() throws -> Date {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return Date(timeIntervalSince1970: Double(boot.tv_sec))
    }
}
