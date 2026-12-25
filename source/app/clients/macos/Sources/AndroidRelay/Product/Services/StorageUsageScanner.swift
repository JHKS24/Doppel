import Foundation

struct StorageUsageSnapshot: Equatable, Sendable {
    let applicationBytes: Int64, dataBytes: Int64, cacheBytes: Int64, totalBytes: Int64
}

enum StorageUsageScanner {
    enum Failure: Error { case unsafeDirectory, tooManyEntries, invalidSize }
    private static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey,
    ]

    private static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
    private static func add(_ n: Int64, to total: inout Int64) throws {
        let (next, overflow) = total.addingReportingOverflow(n)
        guard n >= 0, !overflow else { throw Failure.invalidSize }
        total = next
    }
    private static func disappeared(_ error: Error) -> Bool {
        guard let error = error as? CocoaError else { return false }
        return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    }
    private static func measure(
        _ roots: [URL], cache: URL? = nil,
        checkCancellation: () throws -> Void
    ) throws -> (total: Int64, cache: Int64) {
        var selected: [String] = []
        var total: Int64 = 0
        var cached: Int64 = 0
        var count = 0
        let paths: Set<String> = Set(roots.map { $0.standardizedFileURL.path })
        let unique: [String] = paths.sorted { (lhs: String, rhs: String) -> Bool in
            if lhs.count == rhs.count { return lhs < rhs }
            return lhs.count < rhs.count
        }
        for path in unique where !selected.contains(where: { contains($0, path) }) { selected.append(path) }
        let cachePath = cache?.standardizedFileURL.path
        func account(_ url: URL, _ values: URLResourceValues) throws {
            guard let size = values.fileSize else { throw Failure.invalidSize }
            try add(Int64(size), to: &total)
            if let cachePath, contains(cachePath, url.standardizedFileURL.path) { try add(Int64(size), to: &cached) }
        }
        for path in selected {
            try checkCancellation()
            let root = URL(fileURLWithPath: path)
            let own: URLResourceValues
            do { own = try root.resourceValues(forKeys: keys) } catch  where disappeared(error) { continue }
            guard own.isSymbolicLink != true else { throw Failure.unsafeDirectory }
            if own.isRegularFile == true {
                try account(root, own)
                continue
            }
            guard own.isDirectory == true else { continue }
            var scanError: Error?
            guard
                let iterator = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: Array(keys),
                    errorHandler: { _, error in
                        if disappeared(error) { return true }
                        scanError = error
                        return false
                    })
            else { throw Failure.unsafeDirectory }
            while let file = iterator.nextObject() as? URL {
                try checkCancellation()
                count += 1
                guard count <= 200_000 else { throw Failure.tooManyEntries }
                let values: URLResourceValues
                do { values = try file.resourceValues(forKeys: keys) } catch  where disappeared(error) { continue }
                if values.isSymbolicLink == true {
                    iterator.skipDescendants()
                    continue
                }
                if values.isRegularFile == true { try account(file, values) }
            }
            if let scanError { throw scanError }
        }
        return (total, cached)
    }
    static func bytes(_ roots: [URL], checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws
        -> Int64
    {
        try measure(roots, checkCancellation: checkCancellation).total
    }
    static func snapshot(
        application: URL, dataRoots: [URL], cache: URL,
        checkCancellation: () throws -> Void = { try Task.checkCancellation() }
    ) throws -> StorageUsageSnapshot {
        let app = try measure([application], checkCancellation: checkCancellation).total
        let data = try measure(dataRoots + [cache], cache: cache, checkCancellation: checkCancellation)
        var total = app
        try add(data.total, to: &total)
        return .init(applicationBytes: app, dataBytes: data.total, cacheBytes: data.cache, totalBytes: total)
    }
}
