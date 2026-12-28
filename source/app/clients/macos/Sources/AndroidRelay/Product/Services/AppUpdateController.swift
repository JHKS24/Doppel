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
            case .noRelease: L10n.render("이 채널에 올라온 버전이 없어요")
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

struct AppUpdateEdition: Comparable, Sendable {
    let version: AppUpdateVersion
    let build: Int

    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.version, lhs.build) < (rhs.version, rhs.build) }
}

struct AppUpdateRelease: Sendable {
    let edition: AppUpdateEdition
    let prerelease: Bool
    let downloadURL: URL
    let sha256: String
    let notes: String
    var version: AppUpdateVersion { edition.version }
    var key: String { edition.build == 0 ? version.name : "\(version.name)+\(edition.build)" }

    static func build(in body: String) -> Int {
        guard let match = body.firstMatch(of: /<!--\s*build\s+([0-9]{1,9})\s*-->/) else { return 0 }
        return Int(match.output.1) ?? 0
    }

    func summary(_ language: AppLanguage) -> String {
        let lines = notes.split(whereSeparator: \.isNewline)
        let halves = lines.split(separator: "---", maxSplits: 1)
        let mine = halves.count == 2 && language == .english ? halves[1] : halves.first ?? []
        return mine.filter { !$0.hasPrefix("<!--") }.prefix(12)
            .map {
                $0.replacingOccurrences(of: "^#+ |\\*\\*|`", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
            }
            .joined(separator: "\n")
    }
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
                let notes = release.body ?? ""
                return AppUpdateRelease(
                    edition: .init(version: version, build: AppUpdateRelease.build(in: notes)),
                    prerelease: release.prerelease, downloadURL: url, sha256: hash, notes: notes)
            }
            return nil
        }
    }

    func update(channel: AppUpdateChannel, current: AppUpdateEdition) throws -> AppUpdateRelease? {
        guard
            let newest = releases.filter({ channel == .latest || !$0.prerelease }).max(by: { $0.edition < $1.edition })
        else {
            throw AppUpdateFailure.noRelease
        }
        return newest.edition > current ? newest : nil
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
            offered = nil
            state = .idle
            scheduleAutomaticChecks()
        }
    }
    @Published public var automatic: Bool {
        didSet {
            guard automatic != oldValue else { return }
            defaults.set(automatic, forKey: "appUpdate.automatic")
            if !automatic && (checkOrigin == .daily || prepared != nil && !relaunchRequested) {
                cancelCheck()
                state = resting
            }
            if automatic, case .available = state, let offered {
                checkOrigin = .daily
                download(offered)
            }
        }
    }
    @Published public private(set) var lastCheckedAt: Date? {
        didSet { defaults.set(lastCheckedAt, forKey: "appUpdate.lastCheckedAt") }
    }
    @Published public internal(set) var state: State = .idle
    @Published public private(set) var declinedVersion: String?
    public var onAvailableByItself: (@MainActor (String) async -> Bool)?
    private struct Prepared: Sendable {
        let directory: URL
        let app: URL
        let version: String
    }
    private let defaults: UserDefaults
    private let session = URLSession(configuration: .ephemeral)
    private static let dailySession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForResource = configuration.timeoutIntervalForRequest
        return URLSession(configuration: configuration)
    }()
    private var started = false
    private var automaticTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var checkID = UUID()
    private var checkOrigin: Origin?
    private var prepared: Prepared?
    var offered: AppUpdateRelease?
    private var resting: State { offered.map { .available(version: $0.version.name) } ?? .idle }
    @Published var relaunchRequested = false
    private var terminationObservation: AnyCancellable?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        channel = defaults.string(forKey: "appUpdate.channel").flatMap(AppUpdateChannel.init(rawValue:)) ?? .stable
        automatic = defaults.object(forKey: "appUpdate.automatic") as? Bool ?? true
        lastCheckedAt = defaults.object(forKey: "appUpdate.lastCheckedAt") as? Date
        declinedVersion = defaults.string(forKey: "appUpdate.declinedVersion")
    }

    public var waitingVersion: String? {
        switch state {
        case .available(let version): (offered?.key ?? version) == declinedVersion ? nil : version
        case .ready(let version): version
        default: nil
        }
    }

    static var actionTitle: String { L10n.render("다시 시작해 업데이트") }

    var offersUpdate: Bool {
        if case .downloading = state { true } else { waitingVersion != nil }
    }

    var requestedProgress: Double? {
        if relaunchRequested, case .downloading(let fraction) = state { fraction } else { nil }
    }

    func announce(_ release: AppUpdateRelease) async {
        let key = release.key
        guard key != declinedVersion, defaults.string(forKey: "appUpdate.noticedVersion") != key else { return }
        if await onAvailableByItself?(release.version.name) == true {
            defaults.set(key, forKey: "appUpdate.noticedVersion")
        }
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
        Task {
            guard
                let reopened = await Task.detached(
                    priority: .utility, operation: { Self.clearUpdates(at: Self.updates) }
                ).value
            else { return }
            if state == .idle { state = .failed(.install) }
            if reopened {
                inform(L10n.render("업데이트하지 못해서 쓰던 버전을 다시 열었어요") + " (" + AppUpdateFailure.install.rawValue + ")")
            }
        }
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
                let previous = self.lastCheckedAt
                self.check(.daily)
                if let check = self.checkTask, case .checking = self.state {
                    await check.value
                    delay = Self.nextCheckDelay(previous: previous, checked: self.lastCheckedAt)
                } else {
                    delay = 24 * 60 * 60
                }
            }
        }
    }

    static func nextCheckDelay(previous: Date?, checked: Date?) -> TimeInterval {
        previous == checked ? 60 * 60 : 24 * 60 * 60
    }

    private func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        checkID = UUID()
        checkOrigin = nil
        relaunchRequested = false
        if let prepared {
            self.prepared = nil
            let id = checkID
            Task {
                do {
                    try await Task.detached { try FileManager.default.removeItem(at: prepared.directory) }.value
                } catch { if checkID == id { state = .failed(.install) } }
            }
        }
    }

    public func checkNow() { check(.settings) }

    public func checkFromMenu() {
        switch state {
        case .checking: checkOrigin = .menu
        case .downloading, .ready: offered.map(prompt)
        default: check(.menu)
        }
    }

    static var current: AppUpdateVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(
            AppUpdateVersion.init)
    }

    static var installed: AppUpdateEdition? {
        current.map { .init(version: $0, build: build(of: .main)) }
    }

    nonisolated private static func build(of bundle: Bundle) -> Int {
        (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) } ?? 0
    }

    static func notesURL(_ version: String) -> URL {
        URL(string: "https://jhks24.github.io/doppel/releases.html#v\(version)")!
    }

    private func check(_ origin: Origin) {
        guard started, checkTask == nil, prepared == nil else { return }
        let selectedChannel = channel
        let checkedAt = Date()
        state = .checking
        checkOrigin = origin
        let id = UUID()
        checkID = id
        checkTask = Task { [self] in
            defer {
                if checkID == id {
                    checkTask = nil
                    checkOrigin = nil
                }
            }
            var failure = AppUpdateFailure.network
            do {
                guard let current = Self.installed else { throw AppUpdateFailure.noRelease }
                var request = URLRequest(
                    url: URL(string: "https://api.github.com/repos/JHKS24/doppel-releases/releases?per_page=100")!)
                request.httpMethod = "GET"
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await (origin == .daily ? Self.dailySession : session).data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppUpdateFailure.network }
                failure = .noRelease
                let feed = try AppUpdateFeed(data: data)
                try Task.checkCancellation()
                let update = try feed.update(channel: selectedChannel, current: current)
                lastCheckedAt = checkedAt
                guard let release = update else {
                    offered = nil
                    state = .upToDate(checkedAt: checkedAt)
                    if checkOrigin == .menu { Task { self.inform(L10n.render("최신 버전이에요")) } }
                    return
                }
                if checkOrigin != .menu && automatic {
                    checkOrigin = .daily
                    download(release)
                    return
                }
                offered = release
                state = .available(version: release.version.name)
                if checkOrigin == .menu {
                    Task { self.prompt(release) }
                } else if checkOrigin == .daily {
                    Task { await self.announce(release) }
                }
            } catch {
                if checkID == id {
                    let failed = error as? AppUpdateFailure ?? failure
                    checkFailed(failed, byItself: checkOrigin == .daily)
                    if checkOrigin == .menu { Task { self.inform(failed.message) } }
                }
            }
        }
    }

    func checkFailed(_ failure: AppUpdateFailure, byItself: Bool) {
        state = byItself && offered != nil ? resting : .failed(failure)
    }

    func accept(always: Bool) {
        if always, prepared != nil { automatic = true }
        update()
        if always { automatic = true }
    }

    public func update() {
        relaunchRequested = true
        if prepared != nil { NSApp.terminate(nil) } else if checkTask == nil, let offered { download(offered) }
    }

    private func download(_ release: AppUpdateRelease) {
        guard let current = Self.installed, let bundleID = Bundle.main.bundleIdentifier else {
            state = .failed(.install)
            return
        }
        let bundleURL = Bundle.main.bundleURL
        offered = release
        state = .downloading(fraction: 0)
        var request = URLRequest(url: release.downloadURL)
        if checkOrigin == .daily {
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
        }
        let id = UUID()
        checkID = id
        checkTask = Task { [self] in
            defer {
                if checkID == id {
                    checkTask = nil
                    checkOrigin = nil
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
                let (download, downloadResponse) = try await session.download(for: request, delegate: progress)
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
                    let saving = !relaunchRequested && (error as? URLError)?.networkUnavailableReason != nil
                    state = saving ? resting : .failed(failed)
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
        alert.informativeText = release.summary(L10n.language)
        alert.addButton(withTitle: L10n.render("업데이트"))
        alert.addButton(withTitle: L10n.render("나중에")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.render("변경점 보기"))
        alert.showsSuppressionButton = !automatic
        alert.suppressionButton?.title = L10n.render("앞으로는 묻지 않고 자동으로 업데이트")
        if UserWindowActivation.allowed() { NSApp.activate(ignoringOtherApps: true) }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            accept(always: alert.suppressionButton?.state == .on)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(Self.notesURL(release.version.name))
        default:
            relaunchRequested = false
            declinedVersion = release.key
            defaults.set(release.key, forKey: "appUpdate.declinedVersion")
        }
    }

    private func inform(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }

    nonisolated private static func prepare(
        download: URL, release: AppUpdateRelease, bundleID: String,
        current: AppUpdateEdition
    ) throws -> Prepared {
        let files = FileManager.default
        let directory = updates.appendingPathComponent(UUID().uuidString)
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
                let version = AppUpdateVersion(name),
                AppUpdateEdition(version: version, build: build(of: bundle)) > current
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
            if mounted, (try? run("/usr/bin/hdiutil", ["detach", mount.path])) == nil { throw error }
            try? files.removeItem(at: directory)
            throw error
        }
    }

    nonisolated private static var updates: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Updates")
    }
    nonisolated static let failureRecord = "failed"

    nonisolated static func clearUpdates(at directory: URL) -> Bool? {
        let files = FileManager.default
        let failure = try? String(contentsOf: directory.appendingPathComponent(failureRecord), encoding: .utf8)
        for entry in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            let mount = entry.appendingPathComponent("mount")
            if (try? mount.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
                try? run("/usr/bin/hdiutil", ["detach", mount.path])
            }
            try? files.removeItem(at: entry)
        }
        return failure.map { $0 == "1" }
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
            Self.updates.appendingPathComponent(Self.failureRecord).path, "/usr/bin/open",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            self.prepared = nil
        } catch { state = .failed(.install) }
    }

    nonisolated static let installScript = """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
        failed() {
          printf %s "$5" > "$7"
          if [ "$5" = 1 ]; then "$8" "$2"; fi
          exit 1
        }
        /bin/mv "$2" "$4" || failed "$@"
        if ! /bin/mv "$3" "$2"; then
          /bin/rm -rf "$2"
          /bin/mv "$4" "$2"
          failed "$@"
        fi
        /bin/rm -rf "$4" "$6"
        if [ "$5" = 1 ]; then "$8" "$2"; fi
        """
}
