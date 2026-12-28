import AndroidRelayCore
import Foundation

enum DeviceCleanupActionFailure: Equatable { case changedPairing, busy, invalidState, storage, unavailable }

@MainActor final class ShellCleanupParticipant: V2DeviceCleanupParticipant {
    nonisolated let owner: V2CleanupOwner
    private let stop: @MainActor @Sendable (V2CleanupRequest) async throws -> Void
    private let erase: @MainActor @Sendable (V2CleanupRequest) async throws -> Int64
    init(
        owner: V2CleanupOwner,
        stop: @escaping @MainActor @Sendable (V2CleanupRequest) async throws -> Void,
        erase: @escaping @MainActor @Sendable (V2CleanupRequest) async throws -> Int64
    ) {
        self.owner = owner
        self.stop = stop
        self.erase = erase
    }
    func quiesce(_ request: V2CleanupRequest) async throws { try await stop(request) }
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt {
        try await V2CleanupReceipt(
            generation: request.generation, owner: owner, result: .complete,
            removedCount: erase(request))
    }
}

@MainActor func registerProductDeviceCleanupOwners(
    with registration: any V2DeviceCleanupRegistration,
    owners: Set<V2CleanupOwner> = DeviceRemovalCoordinator.requiredOwners,
    transfers: TransferCleanupParticipant, receipts: ReceiptCleanupParticipant,
    clipboard: ClipboardCleanupParticipant, drafts: MessageDraftCleanupParticipant,
    previews: PreviewCleanupParticipant,
    stopConnections: @escaping @MainActor @Sendable (V2CleanupRequest) async throws -> Void,
    eraseCredentials: @escaping @MainActor @Sendable (V2CleanupRequest) async throws -> Int64,
    stopDiagnostics: @escaping @MainActor @Sendable (V2CleanupRequest) async throws -> Void
) async throws {
    let participants: [any V2DeviceCleanupParticipant] = [
        transfers, receipts, clipboard, drafts, previews,
        ShellCleanupParticipant(owner: .connections, stop: stopConnections, erase: { _ in 0 }),
        ShellCleanupParticipant(owner: .credentials, stop: { _ in }, erase: eraseCredentials),
        ShellCleanupParticipant(
            owner: .diagnostics, stop: stopDiagnostics,
            erase: { _ in
                0
            }),
    ]
    for participant in participants where owners.contains(participant.owner) {
        try await registration.register(participant)
    }
}

@MainActor func registerProductRelayRevocation(
    with coordinator: DeviceRemovalCoordinator,
    pairings: PairedDeviceStore, mobile: MobileDataController
) async {
    await coordinator.registerRevocationAttempt { [weak coordinator, weak pairings, weak mobile] request in
        guard let coordinator else { throw V2Error.invalid }
        guard let row = try await coordinator.snapshot().first(where: { $0.request == request }) else {
            throw V2Error.invalid
        }
        let (configuration, generation) = try await MainActor.run {
            guard let pairings,
                let device = pairings.value.devices.first(where: { $0.id == row.profileID }),
                try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID == row.pairingID
            else { throw ProductError.changedDevice }
            return (device.configuration, device.relayEnrollmentGeneration ?? 1)
        }
        guard let mobile else { throw RelayAdmissionError.setupRequired }
        try await mobile.revokeEnrolledPairing(configuration, generation: generation)
        return true
    }
}

extension ProductRoot {
    func cleanupIdentity(for request: V2CleanupRequest) -> FileCleanupIdentity? {
        guard let (row, identity) = cleanupTarget(where: { $0 == request }) else { return nil }
        return FileCleanupIdentity(pairingID: identity.pairingID, deviceID: identity.deviceID, profileID: row.profileID)
    }
    private func cleanupTarget(where matches: (V2CleanupRequest) -> Bool)
        -> (row: DeviceRemovalCoordinator.Record, identity: DeviceRemovalCoordinator.Identity)?
    {
        for row in cleanupRecords {
            if let identity = row.identities.first(where: { matches($0.request) }) { return (row, identity) }
        }
        return nil
    }

    var cleanupSetupFailed: Bool {
        !cleanupConfigured && !cleanupInitializing && cleanupInitialization.state == .failed
    }

    func configureDeviceCleanup() async {
        guard !cleanupConfigured, !cleanupInitializing else { return }
        cleanupInitializing = true
        defer {
            cleanupInitializing = false
            if cleanupConfigured { restoreScreenIntent() }
        }
        Task { await previewCacheMaintenance.run() }
        do {
            cleanupRecords = try await cleanupInitialization.configure(deviceRemoval) { [self] owners in
                cleanupRecords = try await deviceRemoval.snapshot()
                await registerProductRelayRevocation(with: deviceRemoval, pairings: pairings, mobile: mobileData)
                let resolve: @MainActor (V2CleanupRequest) -> FileCleanupIdentity? = { [weak self] request in
                    self?.cleanupIdentity(for: request)
                }
                let resolveCatalogDevice: @MainActor @Sendable (String) -> String? = { [weak self] namespace in
                    self?.cleanupTarget { $0.deviceNamespace == namespace }?.identity.deviceID
                }
                try await registerProductDeviceCleanupOwners(
                    with: deviceRemoval, owners: owners,
                    transfers: TransferCleanupParticipant(
                        journal: .application, queue: transferQueue,
                        resolve: resolve,
                        stopInstaller: { [weak self] device in
                            guard let self else { throw V2Error.invalid }
                            try await companionUpdate.quiesceForRemoval(deviceID: device)
                        },
                        eraseInstaller: { [weak self] device in
                            guard let self else { throw V2Error.invalid }
                            try await companionUpdate.removeDerivedData(deviceID: device)
                        }),
                    receipts: receiptCleanupParticipant,
                    clipboard: ClipboardCleanupParticipant(resolve: { [weak self] namespace in
                        guard let self, let target = cleanupTarget(where: { $0.deviceNamespace == namespace }) else {
                            return nil
                        }
                        return clipboardStore(pairingID: target.identity.pairingID)
                    }),
                    drafts: MessageDraftCleanupParticipant(
                        model: phone, replies: collections, resolve: resolveCatalogDevice),
                    previews: PreviewCleanupParticipant(
                        cache: .shared, notifications: notificationPolicy, resolve: resolveCatalogDevice,
                        stop: { [weak self] device in
                            guard let self else { throw V2Error.invalid }
                            contentSyncSettings.discard(device: device)
                            await offlineContentWriteTask?.value
                            pendingOfflineWrites.removeValue(forKey: device)
                            try await offlineContentStore.remove(device: device)
                            await transferQueue.quiesce(deviceID: device)
                            try await recentContent.quiesce(device: device)
                            await collections.quiescePreviews(device: device)
                            try collections.notificationCustomizations.resetAll(deviceID: device)
                        }),
                    stopConnections: { [weak self] request in
                        guard let self, let (row, identity) = cleanupTarget(where: { $0 == request }) else {
                            throw V2Error.invalid
                        }
                        if row.request == request {
                            try await pairings.markCleanup(row.profileID, expectedPairingID: row.pairingID)
                        }
                        if let id = identity.deviceID { await LocalBridgePool.shared.close(deviceID: id) }
                    },
                    eraseCredentials: { [weak self] request in
                        guard let self, let (row, identity) = cleanupTarget(where: { $0 == request }) else {
                            throw V2Error.invalid
                        }
                        var existed = false
                        if row.request == request {
                            existed = pairings.value.devices.contains { $0.id == row.profileID }
                            try await pairings.remove(row.profileID, expectedPairingID: row.pairingID)
                            await localStatusNotifications.removeNotices(of: row.profileID)
                        }
                        if let device = identity.deviceID { try await unlockRecordings.erase(deviceID: device) }
                        return existed ? 1 : 0
                    }, stopDiagnostics: { _ in })
            }
            await updatePairingCleanupFence()
            missingCleanupOwners = await deviceRemoval.missingOwners
            cleanupConfigured = true
            cleanupActionFailure = nil
            for row in cleanupRecords where !row.complete { await retryDeviceCleanup(row.request) }
            await restoreFileTransfers()
        } catch {
            missingCleanupOwners = await deviceRemoval.missingOwners
            recordCleanupFailure(error)
        }
    }

    @discardableResult func retryPreviewCacheMaintenance() async -> Bool {
        await previewCacheMaintenance.run()
    }

    func beginDeviceRemoval(_ id: String) async -> V2CleanupRequest? {
        if !cleanupConfigured { await configureDeviceCleanup() }
        guard cleanupConfigured else { return nil }
        guard let device = pairings.value.devices.first(where: { $0.id == id }) else { return nil }
        cleanupActionFailure = nil
        do {
            let pairingID = try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID
            if device.deviceID == service.mainDeviceID { await doppPhone.release() }
            let request = try await deviceRemoval.prepare(
                profileID: id, deviceID: device.deviceID, pairingID: pairingID,
                replaced: pairings.value.replacedIdentities(of: id))
            cleanupRecords = try await deviceRemoval.snapshot()
            await updatePairingCleanupFence()
            try await pairings.markCleanup(id, expectedPairingID: pairingID)
            await retryDeviceCleanup(request)
            return request
        } catch {
            doppPhone.nudge()
            recordCleanupFailure(error)
            return nil
        }
    }

    func retryDeviceCleanup(_ request: V2CleanupRequest) async {
        if !cleanupConfigured { await configureDeviceCleanup() }
        guard cleanupConfigured else { return }
        _ = await deviceRemoval.removeDevice(request)
        do {
            cleanupRecords = try await deviceRemoval.snapshot()
            cleanupActionFailure = nil
        } catch { recordCleanupFailure(error) }
        missingCleanupOwners = await deviceRemoval.missingOwners
        await updatePairingCleanupFence()
    }
    private func updatePairingCleanupFence() async {
        await pairings.fencePairingForCleanup(
            Set(cleanupRecords.filter { !$0.complete }.flatMap(\.identities).compactMap(\.deviceID)))
    }
    func recordCleanupFailure(_ error: Error) {
        switch error {
        case ProductError.changedDevice: cleanupActionFailure = .changedPairing
        case V2Error.busy, DeviceStoreAccessError.removed: cleanupActionFailure = .busy
        case is V2Error: cleanupActionFailure = .invalidState
        case is CocoaError, is POSIXError, is DecodingError: cleanupActionFailure = .storage
        default: cleanupActionFailure = .unavailable
        }
    }
}
