import AndroidRelayCore
import Combine
import Foundation

protocol PairedDevicePersistence: Sendable {
    func authorizeExplicitReload() async throws -> Bool
    func loadDevices(allowAuthenticationUI: Bool) throws -> PairedDevices?
    func load(allowAuthenticationUI: Bool) throws -> RelayConnectionConfiguration?
    func saveDevices(_ value: PairedDevices) throws
    func forgetLegacy(matching configuration: RelayConnectionConfiguration) throws
    func minimumProtocol(for device: PairedDevice) throws -> Int
    func persistMinimumProtocol(_ minimum: Int, for device: PairedDevice) throws
}
extension PairedDevicePersistence {
    func authorizeExplicitReload() async throws -> Bool { false }
    func minimumProtocol(for device: PairedDevice) throws -> Int { device.minimumPeerProtocol ?? 1 }
    func persistMinimumProtocol(_ minimum: Int, for device: PairedDevice) throws {}
}
extension RelayConfigurationKeychain: PairedDevicePersistence {}

@MainActor final class PairedDeviceStore: ObservableObject {
    @Published private(set) var value = PairedDevices()
    @Published private(set) var isLoaded = false
    @Published private(set) var problem: String?
    @Published private(set) var loadFailure: PairingLoadFailure?
    let repository: PairedDeviceRepository
    private let diagnostics: ProductDiagnostics
    private let sessionRegistry: RelaySessionRegistry
    private var publishedRevision: UInt64 = 0
    @Published private(set) var isLoading = false
    private var loadTask: Task<Void, Never>?
    private var reloadRequested = false
    private var loadRequestsApproval = false
    private let authorizeExplicitReload: @Sendable () async throws -> Bool
    private var loadForcesReactivation = false
    private var observer: NSObjectProtocol?
    private let sessionID = UUID().uuidString
    private let changed = Notification.Name(RelayIdentity.current.scoped("local.androidrelay.pairedDevices.changed"))
    private let synchronizeAcrossProcesses: Bool
    var onMainWillChange: (() async throws -> Void)?
    private var publicationTask: Task<Void, Error>?
    var onMainChanged: (() -> Void)?
    var onPairingCommitted: ((PairedDevice) -> Void)?
    func fencePairingForCleanup(_ devices: Set<String>) async {
        let repository = repository
        await Task.detached { repository.fencePairingForCleanup(devices) }.value
    }
    func markCleanup(_ id: String, expectedPairingID: String) async throws {
        try await update {
            if let device = $0.devices.first(where: { $0.id == id }) {
                guard try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID == expectedPairingID
                else { throw ProductError.changedDevice }
            }
            $0.markCleanup(id)
        }
    }
    var main: PairedDevice? { value.main }
    init(
        persistence: any PairedDevicePersistence = RelayConfigurationKeychain(),
        synchronizeAcrossProcesses: Bool = true,
        diagnostics: ProductDiagnostics = .shared, sessionRegistry: RelaySessionRegistry = .shared,
        revokeApplicationConsent: @escaping @Sendable (String) throws -> Void = { _ in }
    ) {
        self.repository = PairedDeviceRepository(persistence, revokeApplicationConsent: revokeApplicationConsent)
        self.authorizeExplicitReload = { try await persistence.authorizeExplicitReload() }
        self.diagnostics = diagnostics
        self.sessionRegistry = sessionRegistry
        self.synchronizeAcrossProcesses = synchronizeAcrossProcesses
        guard synchronizeAcrossProcesses else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) {
            [weak self] note in
            let source = note.object as? String
            let reactivate = note.userInfo?["mainChanged"] as? Bool ?? true
            Task { @MainActor in
                guard let self, source != self.sessionID else { return }
                self.reloadRequested = true
                await self.load(forceReactivation: reactivate)
            }
        }
    }

    func load(allowAuthenticationUI: Bool = false, forceReactivation: Bool = false) async {
        loadForcesReactivation = loadForcesReactivation || forceReactivation
        if let loadTask {
            reloadRequested = reloadRequested || forceReactivation
            let repeatWithApproval = allowAuthenticationUI && !loadRequestsApproval
            await loadTask.value
            if repeatWithApproval { await load(allowAuthenticationUI: true, forceReactivation: forceReactivation) }
            return
        }
        isLoading = true
        loadRequestsApproval = allowAuthenticationUI
        diagnostics.recordStartup(.savedDevices, .began)
        let repository = repository
        let task = Task {
            defer {
                isLoading = false
                loadTask = nil
                loadForcesReactivation = false
                loadRequestsApproval = false
            }
            repeat {
                reloadRequested = false
                do {
                    let saved: PairedDeviceRepository.Snapshot
                    do {
                        saved = try await Task.detached { try repository.load(allowAuthenticationUI: false) }.value
                    } catch {
                        guard allowAuthenticationUI, (error as? PairingLoadFailure)?.reason == .reauthorizationRequired
                        else { throw error }
                        let isolatedApproval = try await authorizeExplicitReload()
                        saved = try await Task.detached {
                            try repository.load(allowAuthenticationUI: !isolatedApproval)
                        }.value
                    }
                    isLoaded = true
                    problem = nil
                    loadFailure = nil
                    diagnostics.recordStartup(
                        .publication, .began, deviceCount: saved.value.devices.count,
                        mainPresent: saved.value.main != nil)
                    try await publish(saved, force: loadForcesReactivation)
                    if !reloadRequested { isLoaded = true }
                    let outcome: PairingStartupDiagnostic.Outcome =
                        saved.value.devices.isEmpty
                        ? .empty
                        : saved.value.main == nil ? .mainMissing : .ready
                    diagnostics.recordStartup(
                        .publication, outcome, deviceCount: saved.value.devices.count,
                        mainPresent: saved.value.main != nil)
                } catch {
                    isLoaded = false
                    let failure =
                        (error as? PairingLoadFailure) ?? PairingLoadFailure(step: .savedDevices, error: error)
                    loadFailure = failure
                    problem = failure.localizedDescription
                    diagnostics.recordPairingFailure(failure)
                }
            } while reloadRequested
        }
        loadTask = task
        await task.value
    }

    func update(_ transform: @escaping @Sendable (inout PairedDevices) throws -> Void) async throws {
        guard isLoaded else { throw ProductError.notConnected }
        let repository = repository
        var preview = value
        try transform(&preview)
        let preflightedMainChange =
            value.main?.id != preview.main?.id
            || value.main?.configuration != preview.main?.configuration
        var previousMainStopped = false
        do {
            if preflightedMainChange {
                try await onMainWillChange?()
                previousMainStopped = true
            }
            let saved = try await Task.detached { try repository.update(transform) }.value
            let newlyPaired = saved.value.devices.filter { device in
                device.cleanupPending != true
                    && !value.devices.contains {
                        $0.id == device.id && $0.configuration == device.configuration
                    }
            }
            let mainChanged =
                value.main?.id != saved.value.main?.id || value.main?.configuration != saved.value.main?.configuration
            try await publish(saved, mainAlreadyStopped: preflightedMainChange)
            problem = nil
            for device in newlyPaired { onPairingCommitted?(device) }
            if synchronizeAcrossProcesses {
                DistributedNotificationCenter.default().postNotificationName(
                    changed, object: sessionID,
                    userInfo: ["mainChanged": mainChanged])
            }
        } catch {
            if previousMainStopped { onMainChanged?() }
            problem = error.localizedDescription
            throw error
        }
    }

    func remove(_ id: String, expectedPairingID: String? = nil) async throws {
        let repository = repository
        do {
            if let expectedPairingID {
                try await markCleanup(id, expectedPairingID: expectedPairingID)
            } else {
                try await update { $0.markCleanup(id) }
            }
            if let phoneID = value.devices.first(where: { $0.id == id })?.deviceID {
                await LocalBridgePool.shared.close(deviceID: phoneID)
            }
            let saved = try await Task.detached { try repository.remove(id, expectedPairingID: expectedPairingID) }
                .value
            try await publish(saved)
            problem = nil
            if synchronizeAcrossProcesses {
                DistributedNotificationCenter.default().postNotificationName(
                    changed, object: sessionID,
                    userInfo: ["mainChanged": true])
            }
        } catch {
            if let pending = try? await Task.detached(operation: { try repository.snapshot() }).value {
                try? await publish(pending)
            }
            problem = L10n.render("기기 자격 증명을 지우지 못했어요. 다시 시도해 주세요.")
            throw error
        }
    }

    func refreshCommittedMetadata() async {
        let repository = repository
        if let saved = try? await Task.detached(operation: { try repository.snapshot() }).value {
            try? await publish(saved)
        }
    }

    private func publish(
        _ snapshot: PairedDeviceRepository.Snapshot, force: Bool = false,
        mainAlreadyStopped: Bool = false
    ) async throws {
        let previous = publicationTask
        let task = Task {
            _ = await previous?.result
            guard snapshot.revision >= publishedRevision else { return }
            try await publish(snapshot.value, force: force, mainAlreadyStopped: mainAlreadyStopped)
            publishedRevision = snapshot.revision
        }
        publicationTask = task
        try await task.value
    }

    private func publish(
        _ next: PairedDevices, force: Bool = false,
        mainAlreadyStopped: Bool = false
    ) async throws {
        let changed =
            force || value.main?.id != next.main?.id
            || value.main?.configuration != next.main?.configuration
        if changed, !mainAlreadyStopped { try await onMainWillChange?() }
        value = next
        let repository = repository
        let credentials = next.devices.filter { $0.cleanupPending != true }.compactMap {
            device -> RelayPairingCredentials? in
            guard let identity = try? RelayPairingCredentials(device: device, commitFloor: { _ in }) else { return nil }
            return try? RelayPairingCredentials(
                device: device,
                commitFloor: repository.floorCommit(for: device, pairingID: identity.pairingID))
        }
        sessionRegistry.install(credentials)
        if changed { onMainChanged?() }
    }
}
