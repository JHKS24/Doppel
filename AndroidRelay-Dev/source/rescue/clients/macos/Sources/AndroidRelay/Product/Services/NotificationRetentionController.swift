import AndroidRelayCore
import Combine
import Foundation

struct NotificationRetentionAuthority: Equatable {
    let deviceID: String
    let generation: UUID
    let notificationPermission: Bool
    static func snapshot(
        _ status: ProductStatus?, device: String?, generation: UUID,
        connectionPermitted: Bool, notificationFeaturePermitted: Bool
    ) -> Self? {
        guard connectionPermitted, let device, let status, status.connected, status.deviceID == device else {
            return nil
        }
        return .init(
            deviceID: device, generation: generation,
            notificationPermission: notificationFeaturePermitted && status.policy["notifications"] == true
                && status.notificationsReady)
    }
}

@MainActor final class NotificationRetentionController: ObservableObject {
    typealias Request = (String, [String: String], String, String?) async throws -> Data
    @Published private(set) var rows: [ArchivedPhoneNotification] = []
    @Published private(set) var issue: String?
    @Published private(set) var archiveFull = false
    private let selectedDevice: () -> String?
    private let authority: () -> NotificationRetentionAuthority?
    private let knownPackage: (String, String) -> Bool
    private let preparePackageInventory: () async -> Void
    private let request: Request
    private let deliver: ((ArchivedPhoneNotification, String?, Bool) async -> NotificationArchiveDeliveryState)?
    private let archive: NotificationArchiveStore
    private let loadArchiveRows: (String) async throws -> [ArchivedPhoneNotification]
    private var synchronizationOwner = UUID()
    private var synchronizing: Task<Void, Never>?
    private var synchronizeAgain = false
    private var changingPackages = Set<String>()
    private var displayPermission: [String: Bool] = [:]
    private var displayPermissionWrite: Task<Void, Never>?
    private var failedDisplayPermissions = Set<String>()
    private var removedDevices = Set<String>()

    private func observePermission(_ owner: NotificationRetentionAuthority?) {
        guard let owner, !removedDevices.contains(owner.deviceID),
            displayPermission[owner.deviceID] != owner.notificationPermission
                || failedDisplayPermissions.contains(owner.deviceID)
        else { return }
        displayPermission[owner.deviceID] = owner.notificationPermission
        if !owner.notificationPermission { rows = [] }
        let previous = displayPermissionWrite
        displayPermissionWrite = Task { [weak self, archive] in
            await previous?.value
            do {
                try await archive.setDisplayPermission(device: owner.deviceID, allowed: owner.notificationPermission)
                self?.failedDisplayPermissions.remove(owner.deviceID)
            } catch {
                self?.failedDisplayPermissions.insert(owner.deviceID)
                if self?.selectedDevice() == owner.deviceID {
                    self?.rows = []
                    self?.issue = "보존한 알림을 확인하지 못했어요"
                }
            }
        }
    }
    private func canPublish(_ device: String) -> Bool {
        !removedDevices.contains(device) && displayPermission[device] != false
            && !failedDisplayPermissions.contains(device)
    }

    init(
        archive: NotificationArchiveStore = .init(),
        selectedDevice: @escaping () -> String? = { nil },
        authority: @escaping () -> NotificationRetentionAuthority?,
        knownPackage: @escaping (String, String) -> Bool,
        preparePackageInventory: @escaping () async -> Void = {},
        request: @escaping Request,
        deliver: ((ArchivedPhoneNotification, String?, Bool) async -> NotificationArchiveDeliveryState)? = nil,
        loadArchiveRows: ((String) async throws -> [ArchivedPhoneNotification])? = nil
    ) {
        self.selectedDevice = selectedDevice
        self.archive = archive
        self.authority = authority
        self.knownPackage = knownPackage
        self.request = request
        self.deliver = deliver
        self.preparePackageInventory = preparePackageInventory
        self.loadArchiveRows = loadArchiveRows ?? { device in try await archive.rows(device: device) }
    }
    private func current(_ owner: NotificationRetentionAuthority) throws {
        try Task.checkCancellation()
        guard !removedDevices.contains(owner.deviceID), authority() == owner else { throw ProductError.changedDevice }
    }
    private func read<T: Decodable>(
        _ action: String, _ parameters: [String: String],
        owner: NotificationRetentionAuthority, requestID: String? = nil
    ) async throws -> T {
        try current(owner)
        let data = try await request(action, parameters, owner.deviceID, requestID)
        try current(owner)
        return try JSONDecoder().decode(T.self, from: data)
    }
    private func profile(owner: NotificationRetentionAuthority) async throws -> NotificationRetentionProfile {
        let result: NotificationRetentionProfile = try await read("notificationProfileGet", [:], owner: owner)
        try result.validate()
        guard result.currentProfile != nil, result.storageReady else { throw ProductError.remote("unavailable") }
        guard result.supportedModes.contains("macOnly") else { throw ProductError.remote("unsupported") }
        return result
    }

    func apply(package: String, mode: String, reconciling: Bool) async throws {
        guard let owner = authority() else { throw ProductError.notConnected }
        try current(owner)
        guard ["macOnly", "both", "phoneOnly"].contains(mode), AndroidPackageName.isValid(package) else {
            throw V2Error.invalid
        }
        guard changingPackages.insert(package).inserted else { throw V2Error.busy }
        defer { changingPackages.remove(package) }
        let info: NotificationRetentionProfile
        do { info = try await profile(owner: owner) } catch V2Error.capabilityRequired where mode != "macOnly" {
            return
        }
        let profileID = info.currentProfile!.sourceProfileID
        if mode == "macOnly" {
            guard owner.notificationPermission, info.listenerReady else { throw ProductError.remote("permission") }
        }
        let remote: NotificationRetentionPolicy = try await read(
            "notificationPolicyGet",
            ["sourceProfileID": profileID, "packageName": package], owner: owner)
        try remote.validate(profile: profileID, package: package)
        var intent = try await archive.intent(device: owner.deviceID, profile: profileID, package: package)
        try current(owner)

        if remote.mode == mode && (mode != "macOnly" || remote.armed) {
            if let saved = intent, saved.mode == mode, saved.activationID == remote.activationID,
                saved.confirmedRevision != remote.revision
            {
                var confirmed = saved
                confirmed.confirmedRevision = remote.revision
                try await archive.putIntent(confirmed)
                try current(owner)
            }
            if intent == nil, mode == "macOnly", let activation = remote.activationID {
                try await archive.putIntent(
                    .init(
                        deviceID: owner.deviceID, sourceProfileID: profileID, packageName: package,
                        mode: mode, expectedRevision: remote.revision, activationID: activation,
                        requestID: UUID().uuidString.lowercased(), confirmedRevision: remote.revision))
                try current(owner)
            }
            if mode == "macOnly", remote.effectiveState != "active" { throw ProductError.remote("permission") }
            return
        }
        if mode == "macOnly", !knownPackage(package, profileID) {
            await preparePackageInventory()
            try current(owner)
            guard knownPackage(package, profileID) else { throw ProductError.remote("permission") }
        }
        if reconciling {
            if let saved = intent {
                let retryPending =
                    saved.mode == mode && saved.confirmedRevision == nil && saved.expectedRevision == remote.revision
                let changedDestination =
                    saved.mode != mode && saved.confirmedRevision == remote.revision
                    && saved.activationID == remote.activationID
                guard retryPending || changedDestination else { throw ProductError.remote("stale_action") }
            } else {
                let foreign = try await archive.hasForeignIntent(
                    device: owner.deviceID, profile: profileID, package: package)
                try current(owner)
                guard !foreign, remote.revision == "0", knownPackage(package, profileID) else {
                    throw ProductError.remote("stale_action")
                }
            }
        }
        if intent?.mode != mode || intent?.expectedRevision != remote.revision || intent?.confirmedRevision != nil {
            intent = .init(
                deviceID: owner.deviceID, sourceProfileID: profileID, packageName: package, mode: mode,
                expectedRevision: remote.revision, activationID: UUID().uuidString.lowercased(),
                requestID: UUID().uuidString.lowercased(), confirmedRevision: nil)
            try await archive.putIntent(intent!)
            try current(owner)
        }
        var saved = intent!
        let result: NotificationRetentionPolicy = try await read(
            "notificationPolicySet",
            [
                "sourceProfileID": profileID, "packageName": package, "mode": mode,
                "expectedRevision": saved.expectedRevision, "activationID": saved.activationID,
            ],
            owner: owner, requestID: saved.requestID)
        try result.validate(profile: profileID, package: package)
        guard result.mode == mode, result.activationID == saved.activationID,
            mode != "macOnly" || result.armed
        else { throw V2Error.invalid }
        saved.confirmedRevision = result.revision
        try await archive.putIntent(saved)
        try current(owner)
        if mode == "macOnly", result.effectiveState != "active" { throw ProductError.remote("permission") }
        issue = nil
    }

    func synchronize() async {
        if let synchronizing {
            synchronizeAgain = true
            await synchronizing.value
            return
        }
        let token = UUID()
        synchronizationOwner = token
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            repeat {
                synchronizeAgain = false
                await performSynchronization()
            } while synchronizeAgain && synchronizationOwner == token && !Task.isCancelled
        }
        synchronizing = task
        await task.value
        if synchronizationOwner == token { synchronizing = nil }
    }
    private func performSynchronization() async {
        observePermission(authority())
        await displayPermissionWrite?.value
        guard !Task.isCancelled else { return }
        guard let owner = authority() else {
            guard let device = selectedDevice() else {
                rows = []
                return
            }
            do {
                let permitted = try await archive.permitsOfflineDisplay(device: device)
                guard selectedDevice() == device, authority() == nil, !Task.isCancelled else { return }
                guard canPublish(device), permitted else {
                    rows = []
                    return
                }
                let saved = try await loadArchiveRows(device)
                guard selectedDevice() == device, authority() == nil, canPublish(device), !Task.isCancelled else {
                    return
                }
                if rows != saved { rows = saved }
            } catch {
                if selectedDevice() == device, authority() == nil, !Task.isCancelled { issue = "보존한 알림을 확인하지 못했어요" }
            }
            return
        }
        guard owner.notificationPermission, canPublish(owner.deviceID) else {
            rows = []
            return
        }
        do {
            let previous = try await loadArchiveRows(owner.deviceID)
            try current(owner)
            if rows != previous { rows = previous }
            let info = try await profile(owner: owner)
            let profileID = info.currentProfile!.sourceProfileID
            let epoch = info.archiveEpoch!
            var cursor: String?
            var seen = Set<String>()
            var pageCount = 0
            repeat {
                var parameters = ["sourceProfileID": profileID, "limit": "50"]
                if let cursor { parameters["cursor"] = cursor }
                let page: NotificationRetentionPage = try await read(
                    "notificationRetainedList", parameters, owner: owner)
                let validated = try ArchivedPhoneNotification.validated(
                    page, device: owner.deviceID, profile: profileID, epoch: epoch)
                for row in validated {
                    try current(owner)
                    let item = row.item
                    let plan: ArchivedPhoneNotification.DeliveryPlan?
                    do { plan = try await archive.put(row, reserveDelivery: deliver != nil) } catch V2Error.size {
                        archiveFull = true
                        throw V2Error.size
                    }
                    if let deliver, let plan {
                        do { try current(owner) } catch {
                            try await archive.completeNativeDelivery(row, state: .notSubmitted)
                            throw error
                        }
                        let state = await deliver(row, plan.previousHash, plan.first)
                        try await archive.completeNativeDelivery(row, state: state)
                    }
                    try current(owner)
                    if !item.acknowledged {
                        let receipt: NotificationRetentionReceipt = try await read(
                            "notificationRetainedAck",
                            [
                                "sourceProfileID": profileID, "archiveEpoch": epoch, "retainedID": item.retainedID,
                                "recordRevision": item.recordRevision, "contentSHA256": item.contentSHA256,
                            ],
                            owner: owner, requestID: UUID().uuidString.lowercased())
                        try receipt.validate(id: item.retainedID, state: "acknowledged")
                    }
                }
                cursor = page.nextCursor
                pageCount += 1
                guard pageCount <= 201 else { throw V2Error.size }
                if let cursor, !seen.insert(cursor).inserted { throw V2Error.invalid }
            } while cursor != nil
            let saved = try await loadArchiveRows(owner.deviceID)
            try current(owner)
            if rows != saved { rows = saved }
            issue = nil
            archiveFull = false
        } catch {
            guard authority() == owner else {
                rows = rows.filter {
                    $0.deviceID == (selectedDevice() ?? authority()?.deviceID) && canPublish($0.deviceID)
                }
                return
            }
            issue = "보존한 알림을 확인하지 못했어요"
        }
    }
    func contextChanged() { contextChanged(observedAuthority: authority()) }
    func contextChanged(observedAuthority: NotificationRetentionAuthority?) {
        observePermission(observedAuthority)
        synchronizing?.cancel()
        synchronizing = nil
        synchronizeAgain = false
        synchronizationOwner = UUID()
        if observedAuthority?.notificationPermission == false {
            rows = []
            return
        }
        if let device = selectedDevice() ?? authority()?.deviceID {
            rows = rows.filter { $0.deviceID == device && canPublish(device) }
        } else {
            rows = []
        }
    }
    func quiesce(device: String) async throws {
        removedDevices.insert(device)
        rows.removeAll { $0.deviceID == device }
        if selectedDevice() == device || authority()?.deviceID == device {
            synchronizing?.cancel()
            synchronizing = nil
            synchronizeAgain = false
            synchronizationOwner = UUID()
        }
        try await archive.quiesce(device: device)
        await displayPermissionWrite?.value
    }
    func removeDerivedData(device: String) async throws -> Int { try await archive.remove(device: device) }
    func resumeAfterPairing(device: String) async throws {
        try await archive.resumeAfterPairing(device: device)
        removedDevices.remove(device)
        displayPermission.removeValue(forKey: device)
        failedDisplayPermissions.remove(device)
    }
    func delete(_ row: ArchivedPhoneNotification) async throws {
        guard let owner = authority(), owner.deviceID == row.deviceID else { throw ProductError.changedDevice }
        let receipt: NotificationRetentionReceipt = try await read(
            "notificationRetainedDelete",
            [
                "sourceProfileID": row.sourceProfileID, "archiveEpoch": row.archiveEpoch,
                "retainedID": row.item.retainedID,
                "recordRevision": row.item.recordRevision,
            ], owner: owner, requestID: UUID().uuidString.lowercased())
        guard receipt.state == "deleted" || receipt.state == "alreadyDeleted" else { throw V2Error.invalid }
        try receipt.validate(id: row.item.retainedID, state: receipt.state)
        try current(owner)
        try await archive.delete(row)
        try current(owner)
        rows.removeAll { $0.id == row.id }
    }
}
