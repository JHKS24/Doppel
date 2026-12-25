import Darwin
import Foundation

public enum ToolDiscovery {
    private static let protocolCache = RelayEngineProtocolCache()

    public static func locateBundledADB(
        fileManager: FileManager = .default,
        resourceURL: URL? = Bundle.main.resourceURL
    ) -> URL? {
        guard let resourceURL else { return nil }
        let candidates = [
            resourceURL.appending(path: "PlatformTools/adb"),
            resourceURL.appending(path: "../../../../Resources/PlatformTools/adb").standardizedFileURL,
        ]
        for candidate in candidates {
            var info = stat()
            guard candidate.path.hasPrefix("/"), lstat(candidate.path, &info) == 0,
                info.st_mode & S_IFMT == S_IFREG,
                fileManager.isExecutableFile(atPath: candidate.path)
            else { continue }
            return candidate.standardizedFileURL
        }
        return nil
    }
    public static func snapshot(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [ToolState] {
        ExternalTool.allCases.map { tool in
            ToolState(kind: tool, executableURL: locate(tool, fileManager: fileManager, environment: environment))
        }
    }

    public static func locate(
        _ tool: ExternalTool,
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resourceURL: URL? = Bundle.main.resourceURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let pathDirectories = environment["PATH", default: ""].split(separator: ":")
            .map(String.init).filter { $0.hasPrefix("/") }
        func executable(_ path: String) -> URL? {
            guard path.hasPrefix("/"), fileManager.isExecutableFile(atPath: path),
                (try? URL(fileURLWithPath: path).resolvingSymlinksInPath()
                    .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { return nil }
            return URL(fileURLWithPath: path)
        }
        func resolve(_ value: String) -> URL? {
            if value.hasPrefix("/") { return executable(value) }
            guard !value.contains("/") else { return nil }
            return pathDirectories.lazy.compactMap { executable($0 + "/" + value) }.first
        }
        let candidates: [String]
        switch tool {
        case .adb:
            if let explicit = environment["ADB"], !explicit.isEmpty { return resolve(explicit) }
            let bundled = locateBundledADB(fileManager: fileManager, resourceURL: resourceURL)
            if let bundled { return bundled }
            let sdkDirectories = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]]
                .compactMap { $0 }.filter { !$0.isEmpty }
            candidates =
                sdkDirectories.map { $0 + "/platform-tools/adb" }
                + pathDirectories.map { $0 + "/adb" }
                + [
                    homeDirectory.appending(path: "Library/Android/sdk/platform-tools/adb").path,
                    "/opt/homebrew/bin/adb", "/usr/local/bin/adb",
                ]
        case .scrcpy:
            if let explicit = environment["ANDROID_RELAY_SCREEN_ENGINE"], !explicit.isEmpty {
                return resolve(explicit).flatMap { supportsRelayProtocol($0) ? $0 : nil }
            }
            let screenApp = resourceURL?.appending(path: "ScreenEngine/Doppel Screen.app/Contents/MacOS/scrcpy").path
            let bundled = resourceURL?.appending(path: "ScreenEngine/scrcpy").path
            return [screenApp, bundled].compactMap { $0 }.lazy.compactMap(executable)
                .first(where: supportsRelayProtocol)
        }
        return candidates.lazy.compactMap(executable).first
    }

    private static func supportsRelayProtocol(_ url: URL) -> Bool {
        protocolCache.supports(url)
    }
}

final class RelayEngineProtocolCache: @unchecked Sendable {
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int
        init?(_ url: URL) {
            var info = stat()
            guard url.path.withCString({ stat($0, &info) }) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }
    private let lock = NSLock()
    private var entries: [URL: (Identity, Bool)] = [:]
    func supports(_ url: URL, read: (URL) -> Data? = { try? Data(contentsOf: $0, options: .mappedIfSafe) }) -> Bool {
        guard let identity = Identity(url) else { return false }
        if let cached = lock.withLock({ entries[url] }), cached.0 == identity { return cached.1 }
        guard let data = read(url) else { return false }
        let valid = ["ANDROID_RELAY_FIRST_FRAME_V1", "ANDROID_RELAY_AUDIO_READY_V1"].allSatisfy {
            data.range(of: Data($0.utf8)) != nil
        }
        if Identity(url) == identity {
            lock.withLock {
                if entries.count >= 32 { entries.removeAll() }
                entries[url] = (identity, valid)
            }
        }
        return valid
    }
}
