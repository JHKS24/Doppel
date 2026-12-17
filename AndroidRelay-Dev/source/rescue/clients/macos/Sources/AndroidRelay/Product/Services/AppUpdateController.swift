import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import Foundation
import Security

public enum AppUpdateChannel: String, CaseIterable, Sendable { case stable, latest }
public enum AppUpdateFailure: String, Error, Sendable {
    case network = "UPD-01", noRelease = "UPD-02", badDigest = "UPD-03", badSignature = "UPD-04", notWritable =
        "UPD-05", install = "UPD-06"

    var message: String {
        let text =
            switch self {
            case .network: L10n.render("업데이트 서버에 연결하지 못했어요")
            case .noRelease: L10n.render("이 채널에 올라온 판이 없어요")
            case .badDigest: L10n.render("받은 파일이 손상돼 지웠어요. 다시 확인해 주세요")
            case .badSignature: L10n.render("서명이 맞지 않아 설치하지 않았어요")
            case .notWritable: L10n.render("앱이 있는 폴더에 쓸 수 없어요. 응용 프로그램 폴더로 옮긴 뒤 다시 확인해 주세요")
            case .install: L10n.render("업데이트를 준비하지 못했어요")
            }
        return text + " (" + rawValue + ")"
    }
}

struct AppUpdateVersion: Comparable, Sendable {
    let name: String
    private let components: [Int]

    init?(_ value: String) {
        let name = value.hasPrefix("v") ? String(value.dropFirst()) : value
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return nil
        }
        var components = parts.compactMap { Int($0) }
        guard components.count == parts.count else { return nil }
        while components.count > 1 && components.last == 0 { components.removeLast() }
        self.name = name
        self.components = components
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.components == rhs.components }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.components.lexicographicallyPrecedes(rhs.components) }
}

struct AppUpdateRelease: Sendable {
    let version: AppUpdateVersion
    let prerelease: Bool
    let downloadURL: URL
    let sha256: String
    let notes: String
}

struct AppUpdateFeed: Sendable {
    let releases: [AppUpdateRelease]

    init(data: Data) throws {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: String
                let digest: String?
            }
            let tag_name: String
            let draft: Bool
            let prerelease: Bool
            let body: String?
            let assets: [Asset]
        }
        releases = try JSONDecoder().decode([Release].self, from: data).compactMap { release in
            guard !release.draft, let version = AppUpdateVersion(release.tag_name) else { return nil }
            for asset in release.assets where asset.name.lowercased().hasSuffix(".dmg") {
                guard let digest = asset.digest, digest.hasPrefix("sha256:") else { continue }
                let hash = String(digest.dropFirst(7)).lowercased()
                guard hash.utf8.count == 64,
                    hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                    let url = URL(string: asset.browser_download_url), url.scheme == "https", url.host != nil
                else { continue }
                return AppUpdateRelease(
                    version: version, prerelease: release.prerelease, downloadURL: url, sha256: hash,
                    notes: release.body ?? "")
            }
            return nil
        }
    }

    func update(channel: AppUpdateChannel, current: AppUpdateVersion) throws -> AppUpdateRelease? {
        guard
            let newest = releases.filter({ channel == .latest || !$0.prerelease }).max(by: { $0.version < $1.version })
        else {
            throw AppUpdateFailure.noRelease
        }
        return newest.version > current ? newest : nil
    }
}

private final class AppUpdateDownloadProgress: NSObject, URLSessionDownloadDelegate {
    let changed: @Sendable (Double) -> Void
    init(changed: @escaping @Sendable (Double) -> Void) { self.changed = changed }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    }
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 {
            changed(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        }
    }
}

@MainActor public final class AppUpdateController: ObservableObject {
    public enum State: Equatable {
        case idle, checking, upToDate(checkedAt: Date), available(version: String), downloading(fraction: Double),
            ready(version: String)
        case failed(AppUpdateFailure)
    }
    private enum Origin { case daily, settings, menu }

    @Published public var channel: AppUpdateChannel {
        didSet {
            guard channel != oldValue else { return }
            defaults.set(channel.rawValue, forKey: "appUpdate.channel")
            cancelCheck()
            if let prepared {
                self.prepared = nil
                let id = checkID
                Task {
                    do {
                        try await Task.detached { try FileManager.default.removeItem(at: prepared.directory) }.value
                    } catch { if checkID == id { state = .failed(.install) } }
                }
            }
            state = .idle
            scheduleAutomaticChecks()
        }
    }
    @Published public var automatic: Bool {
        didSet {
            guard automatic != oldValue else { return }
            defaults.set(automatic, forKey: "appUpdate.automatic")
            if !automatic && checkingAutomatically {
                cancelCheck()
                state = .idle
            }
        }
    }
    @Published public private(set) var lastCheckedAt: Date? {
        didSet { defaults.set(lastCheckedAt, forKey: "appUpdate.lastCheckedAt") }
    }
    @Published public private(set) var state: State = .idle
    private struct Prepared: Sendable {
        let directory: URL
        let app: URL
        let version: String
    }
    private let defaults: UserDefaults
    private let session = URLSession(configuration: .ephemeral)
    private var started = false
    private var automaticTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var checkID = UUID()
    private var checkingAutomatically = false
    private var prepared: Prepared?
    private var offered: AppUpdateRelease?
    private var relaunchRequested = false
    private var terminationObservation: AnyCancellable?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        channel = defaults.string(forKey: "appUpdate.channel").flatMap(AppUpdateChannel.init(rawValue:)) ?? .stable
        automatic = defaults.object(forKey: "appUpdate.automatic") as? Bool ?? false
        lastCheckedAt = defaults.object(forKey: "appUpdate.lastCheckedAt") as? Date
    }

    deinit {
        automaticTask?.cancel()
        checkTask?.cancel()
    }

    func start() {
        guard !started else { return }
        started = true
        terminationObservation = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.installOnTermination() }
        scheduleAutomaticChecks()
    }

    private func scheduleAutomaticChecks() {
        automaticTask?.cancel()
        automaticTask = nil
        guard started else { return }
        automaticTask = Task { [weak self] in
            var delay = 30.0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self else { return }
                self.check(.daily)
                delay = 24 * 60 * 60
            }
        }
    }

    private func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        checkID = UUID()
        checkingAutomatically = false
        relaunchRequested = false
    }

    public func checkNow() { check(.settings) }

    public func checkFromMenu() {
        switch state {
        case .available, .downloading, .ready: offered.map(prompt)
        default: check(.menu)
        }
    }

    static var current: AppUpdateVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(
            AppUpdateVersion.init)
    }

    static func notesURL(_ version: String) -> URL {
        URL(string: "https://jhks24.github.io/doppel-releases/releases.html#v\(version)")!
    }

    private func check(_ origin: Origin) {
        guard started, checkTask == nil, prepared == nil else { return }
        let selectedChannel = channel
        let checkedAt = Date()
        lastCheckedAt = checkedAt
        state = .checking
        checkingAutomatically = origin == .daily
        let id = UUID()
        checkID = id
        checkTask = Task { [self] in
            defer {
                if checkID == id {
                    checkTask = nil
                    checkingAutomatically = false
                }
            }
            var failure = AppUpdateFailure.network
            do {
                guard let current = Self.current else { throw AppUpdateFailure.noRelease }
                var request = URLRequest(
                    url: URL(string: "https://api.github.com/repos/JHKS24/doppel-releases/releases?per_page=30")!)
                request.httpMethod = "GET"
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppUpdateFailure.network }
                failure = .noRelease
                let feed = try AppUpdateFeed(data: data)
                try Task.checkCancellation()
                guard let release = try feed.update(channel: selectedChannel, current: current) else {
                    state = .upToDate(checkedAt: checkedAt)
                    if origin == .menu { Task { self.inform(L10n.render("최신 버전이에요")) } }
                    return
                }
                if origin == .daily && automatic {
                    download(release)
                    return
                }
                offered = release
                state = .available(version: release.version.name)
                if origin != .settings { Task { self.prompt(release) } }
            } catch {
                if checkID == id {
                    let failed = error as? AppUpdateFailure ?? failure
                    state = .failed(failed)
                    if origin == .menu { Task { self.inform(failed.message) } }
                }
            }
        }
    }

    public func update() {
        relaunchRequested = true
        if prepared != nil { NSApp.terminate(nil) } else if checkTask == nil, let offered { download(offered) }
    }

    private func download(_ release: AppUpdateRelease) {
        guard let current = Self.current, let bundleID = Bundle.main.bundleIdentifier else {
            state = .failed(.install)
            return
        }
        let bundleURL = Bundle.main.bundleURL
        offered = release
        state = .downloading(fraction: 0)
        let id = UUID()
        checkID = id
        checkTask = Task { [self] in
            defer {
                if checkID == id {
                    checkTask = nil
                    checkingAutomatically = false
                }
            }
            var failure = AppUpdateFailure.network
            do {
                guard FileManager.default.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path) else {
                    throw AppUpdateFailure.notWritable
                }
                let progress = AppUpdateDownloadProgress { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.checkID == id, case .downloading = self.state else { return }
                        self.state = .downloading(fraction: fraction)
                    }
                }
                let (download, downloadResponse) = try await session.download(
                    from: release.downloadURL, delegate: progress)
                failure = .install
                guard (downloadResponse as? HTTPURLResponse)?.statusCode == 200 else {
                    try FileManager.default.removeItem(at: download)
                    throw AppUpdateFailure.network
                }
                let work = Task.detached(priority: .utility) {
                    try Self.prepare(download: download, release: release, bundleID: bundleID, current: current)
                }
                let prepared = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                if Task.isCancelled || checkID != id {
                    try await Task.detached { try FileManager.default.removeItem(at: prepared.directory) }.value
                    return
                }
                self.prepared = prepared
                state = .ready(version: prepared.version)
                if relaunchRequested { NSApp.terminate(nil) }
            } catch {
                if checkID == id {
                    let failed = error as? AppUpdateFailure ?? failure
                    state = .failed(failed)
                    if relaunchRequested {
                        relaunchRequested = false
                        Task { self.inform(failed.message) }
                    }
                }
            }
        }
    }

    private func prompt(_ release: AppUpdateRelease) {
        let alert = NSAlert()
        let name = "\(ProductName.app) \(release.version.name)"
        alert.messageText = L10n.render("\(name)이 나왔어요")
        alert.informativeText = release.notes.split(whereSeparator: \.isNewline).prefix(12)
            .map { $0.replacingOccurrences(of: "^#+ |\\*\\*|`", with: "", options: .regularExpression) }.joined(
                separator: "\n")
        alert.addButton(withTitle: L10n.render("업데이트"))
        alert.addButton(withTitle: L10n.render("나중에"))
        alert.addButton(withTitle: L10n.render("변경점 보기"))
        alert.showsSuppressionButton = !automatic
        alert.suppressionButton?.title = L10n.render("앞으로는 묻지 않고 자동으로 업데이트")
        if UserWindowActivation.allowed() { NSApp.activate(ignoringOtherApps: true) }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if alert.suppressionButton?.state == .on { automatic = true }
            update()
        case .alertThirdButtonReturn: NSWorkspace.shared.open(Self.notesURL(release.version.name))
        default: break
        }
    }

    private func inform(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }

    nonisolated private static func prepare(
        download: URL, release: AppUpdateRelease, bundleID: String,
        current: AppUpdateVersion
    ) throws -> Prepared {
        let files = FileManager.default
        let directory = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Updates/\(UUID().uuidString)")
        let dmg = directory.appendingPathComponent("update.dmg")
        let mount = directory.appendingPathComponent("mount")
        let staged = directory.appendingPathComponent("update.app")
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        var mounted = false
        do {
            try files.moveItem(at: download, to: dmg)
            let digest = SHA256.hash(data: try Data(contentsOf: dmg, options: .mappedIfSafe)).map {
                String(format: "%02x", $0)
            }.joined()
            guard digest == release.sha256 else { throw AppUpdateFailure.badDigest }
            try Task.checkCancellation()
            try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-mountpoint", mount.path])
            mounted = true
            let entries = try files.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
            guard
                let app = entries.first(where: {
                    $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == bundleID
                })
            else {
                throw AppUpdateFailure.install
            }
            try run("/usr/bin/ditto", [app.path, staged.path])
            try run("/usr/bin/hdiutil", ["detach", mount.path])
            mounted = false
            try Task.checkCancellation()
            guard let bundle = Bundle(url: staged), bundle.bundleIdentifier == bundleID,
                let name = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                let version = AppUpdateVersion(name), version > current
            else { throw AppUpdateFailure.install }
            var running: SecCode?
            var runningStatic: SecStaticCode?
            var requirement: SecRequirement?
            var candidate: SecStaticCode?
            guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
                SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
                SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess, let requirement,
                SecStaticCodeCreateWithPath(staged as CFURL, [], &candidate) == errSecSuccess, let candidate,
                SecStaticCodeCheckValidityWithErrors(
                    candidate,
                    SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement, nil)
                    == errSecSuccess
            else {
                throw AppUpdateFailure.badSignature
            }
            try files.removeItem(at: dmg)
            try files.removeItem(at: mount)
            return Prepared(directory: directory, app: staged, version: version.name)
        } catch {
            if mounted { try run("/usr/bin/hdiutil", ["detach", mount.path]) }
            try files.removeItem(at: directory)
            throw error
        }
    }

    nonisolated private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppUpdateFailure.install }
    }

    public func cancelRelaunch() { relaunchRequested = false }

    private func installOnTermination() {
        guard let prepared else { return }
        let destination = Bundle.main.bundleURL
        let backup = destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).old")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", Self.installScript, "doppel-update", String(ProcessInfo.processInfo.processIdentifier),
            destination.path, prepared.app.path, backup.path, relaunchRequested ? "1" : "0", prepared.directory.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            self.prepared = nil
        } catch { state = .failed(.install) }
    }

    static let installScript = """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
        /bin/mv "$2" "$4" || exit 1
        if ! /bin/mv "$3" "$2"; then
          /bin/rm -rf "$2"
          /bin/mv "$4" "$2"
          exit 1
        fi
        /bin/rm -rf "$4" "$6"
        if [ "$5" = 1 ]; then /usr/bin/open "$2"; fi
        """
}
