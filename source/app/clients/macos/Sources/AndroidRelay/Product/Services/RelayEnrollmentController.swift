import AndroidRelayCore
import AppKit
import Combine
import Darwin
import Foundation

@MainActor final class RelayEnrollmentController: ObservableObject {
    enum HostOperation: Equatable { case idle, installing, removing, failed }
    @Published private(set) var hostOperation = HostOperation.idle

    private let installation: RelayHostInstallation
    private let client: RelayAdmissionClient
    private let registered: @Sendable (String) async throws -> Bool
    private let configure: (URL, Data, RelayAdmissionClient) throws -> Void
    private let invalidate: (RelayEnrollmentAvailability) -> Void
    private let clearAddress: () -> Void
    private let tailscale: Tailscale
    private var refreshTask: Task<Void, Never>?
    private var generation = UUID()
    private var observing = false
    private var observationPaths: [URL]
    private var monitor: RelayHostFileMonitor?
    private var activation: AnyCancellable?

    init(
        installation: RelayHostInstallation = .current, client: RelayAdmissionClient = RelayAdmissionClient(),
        registered: @escaping @Sendable (String) async throws -> Bool = RelayHostInstallation.isRegistered,
        tailscale: Tailscale = Tailscale(), clearAddress: @escaping () -> Void = {},
        configure: @escaping (URL, Data, RelayAdmissionClient) throws -> Void,
        invalidate: @escaping (RelayEnrollmentAvailability) -> Void
    ) {
        self.installation = installation
        self.client = client
        self.registered = registered
        self.configure = configure
        self.invalidate = invalidate
        self.clearAddress = clearAddress
        self.tailscale = tailscale
        observationPaths = installation.observationPaths
    }

    private var activationCheck: (at: TimeInterval, signature: [String])?
    func refreshOnActivation() async {
        let signature = RelayHostFileMonitor.signature(observationPaths)
        if let activationCheck, activationCheck.signature == signature,
            ProcessInfo.processInfo.systemUptime - activationCheck.at < 30
        {
            return
        }
        await refresh()
    }

    func start() {
        guard !observing else { return }
        observing = true
        observeFiles()
        activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { @MainActor in await self?.refreshOnActivation() } }
        Task { await refresh() }
    }

    func stop() {
        observing = false
        activation = nil
        monitor = nil
        activationCheck = nil
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        invalidate(.unavailable(.notConfigured))
    }

    func installHost(tunnel: Bool) async -> Bool {
        guard let resources = Bundle.main.resourceURL,
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else {
            hostOperation = .failed
            return false
        }
        hostOperation = .installing
        let installation = installation
        do {
            try await Task.detached {
                try await installation.install(
                    bundled: resources.appending(path: "HostServices"), version: version, tunnel: tunnel)
            }.value
            await refresh()
            hostOperation = .idle
            return true
        } catch {
            hostOperation = .failed
            await refresh()
            return false
        }
    }

    func removeHost() async -> Bool {
        hostOperation = .removing
        do {
            try await installation.uninstall()
            clearAddress()
            await tailscale.stopServing()
            await refresh()
            hostOperation = .idle
            return true
        } catch {
            hostOperation = .failed
            await refresh()
            return false
        }
    }

    func refresh() async {
        if let refreshTask {
            let token = generation
            await refreshTask.value
            if generation != token, observing, !Task.isCancelled { await refresh() }
            return
        }
        let token = UUID()
        generation = token
        invalidate(.checking)
        let task = Task { await check(token) }
        refreshTask = task
        await task.value
        if generation == token {
            refreshTask = nil
            activationCheck = (ProcessInfo.processInfo.systemUptime, RelayHostFileMonitor.signature(observationPaths))
        } else if observing, !Task.isCancelled {
            await refresh()
        }
    }

    private func check(_ token: UUID) async {
        let paths = observationPaths
        let seen = RelayHostFileMonitor.signature(paths)
        defer {
            if current(token) {
                observeFiles()
                if RelayHostFileMonitor.signature(paths) != seen { hostServicesChanged() }
            }
        }
        do {
            let installation = installation
            let verified: RelayHostInstallation.AdministrationVerified
            do {
                verified = try await Task.detached { try installation.inspectAdministration() }.value
            } catch RelayAdmissionError.unavailable(.hostUnmanaged) {
                if try await client.supportsAdmission(origin: installation.httpOrigin) {
                    throw RelayAdmissionError.unavailable(.hostUnmanaged)
                }
                throw RelayAdmissionError.relayUpdateRequired
            }
            guard current(token) else { return }
            observationPaths = Array(Set(observationPaths + verified.observationPaths)).sorted { $0.path < $1.path }
            observeFiles()
            for label in [RelayHostInstallation.labels[0]] {
                let loaded: Bool
                do { loaded = try await registered(label) } catch {
                    throw RelayAdmissionError.unavailable(.hostStatusUnavailable)
                }
                guard loaded else { throw RelayAdmissionError.unavailable(.hostStopped) }
            }
            guard try await client.supportsAdmission(origin: installation.httpOrigin) else {
                throw RelayAdmissionError.relayUpdateRequired
            }
            guard current(token) else { return }
            let key = try await Task.detached {
                guard try installation.inspectAdministration() == verified else {
                    throw RelayAdmissionError.unavailable(.hostChanged)
                }
                return try RelayAdmissionKeyFile.load(from: verified.admissionFile)
            }.value
            guard current(token) else { return }
            try await client.authenticate(origin: installation.httpOrigin, admissionKey: key)
            guard current(token) else { return }
            try configure(installation.origin, key, client)
        } catch {
            guard current(token) else { return }
            switch error {
            case RelayAdmissionError.relayAuthenticationFailed: invalidate(.unavailable(.invalidRelayResponse))
            case RelayAdmissionError.relayUpdateRequired: invalidate(.relayUpdateRequired)
            case RelayAdmissionError.unavailable(let reason):
                invalidate(.unavailable(reason))
            case is URLError: invalidate(.unavailable(.relayUnreachable))
            case is V2Error: invalidate(.unavailable(.invalidRelayResponse))
            default: invalidate(.unavailable(.hostNeedsRepair))
            }
        }
    }
    private func current(_ token: UUID) -> Bool { generation == token && !Task.isCancelled }
    private func observeFiles() {
        guard observing else { return }
        monitor = RelayHostFileMonitor(paths: observationPaths) { [weak self] in
            Task { @MainActor in self?.hostServicesChanged() }
        }
    }
    private func hostServicesChanged() {
        guard observing else { return }
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        activationCheck = nil
        invalidate(.checking)
        Task { await refresh() }
    }
}

final class RelayHostFileMonitor: @unchecked Sendable {
    private let paths: [URL]
    private let changed: @Sendable () -> Void
    private let lock = NSLock()
    private var signature: [String]
    private var sources: [DispatchSourceFileSystemObject] = []
    init(paths: [URL], changed: @escaping @Sendable () -> Void) {
        self.paths = paths
        self.changed = changed
        signature = Self.signature(paths)
        var watched = Set<String>()
        for path in paths {
            for candidate in [path, path.deletingLastPathComponent()] {
                var url = candidate
                var fd = Darwin.open(url.path, O_EVTONLY | O_CLOEXEC)
                while fd < 0, url.path != "/" {
                    url.deleteLastPathComponent()
                    fd = Darwin.open(url.path, O_EVTONLY | O_CLOEXEC)
                }
                guard fd >= 0 else { continue }
                guard watched.insert(url.path).inserted else {
                    Darwin.close(fd)
                    continue
                }
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .delete, .rename, .attrib, .extend, .link, .revoke],
                    queue: DispatchQueue.global(qos: .utility))
                source.setEventHandler { [weak self] in
                    guard let self else { return }
                    let different = lock.withLock {
                        let next = Self.signature(paths)
                        guard next != signature else { return false }
                        signature = next
                        return true
                    }
                    if different { changed() }
                }
                source.setCancelHandler { Darwin.close(fd) }
                sources.append(source)
                source.resume()
            }
        }
    }
    deinit { sources.forEach { $0.cancel() } }
    static func signature(_ paths: [URL]) -> [String] {
        paths.map {
            var value = stat()
            guard lstat($0.path, &value) == 0 else {
                let failure = errno
                var ancestor = $0.deletingLastPathComponent()
                while lstat(ancestor.path, &value) != 0, ancestor.path != "/" { ancestor.deleteLastPathComponent() }
                return "missing:\(failure):\(ancestor.path):\(value.st_dev):\(value.st_ino)"
            }
            return
                "\(value.st_dev):\(value.st_ino):\(value.st_mode):\(value.st_uid):\(value.st_nlink):\(value.st_size):\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec):\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec)"
        }
    }
}
