import AndroidRelayCore
import Foundation

enum MessageRecordCleanupSelection: Equatable, Sendable { case resolvedOnly, resolvedAndOldUnresolved }

struct MessageRecordCleanupPreview: Equatable, Sendable {
    static let maximumRecords = 4096
    let selection: MessageRecordCleanupSelection
    let deviceID: String?
    let total: Int
    let resolved: Int
    let oldUnresolved: Int
    let protected: Int
    let unresolvedOlderThanDays: Int
    let minimumUnresolvedAgeDays = 7
    let cutoffEpochMilliseconds: Int64
    var removable: Int { resolved + oldUnresolved }
    fileprivate let context: UUID
    fileprivate let resolvedIDs: Set<String>
    fileprivate let unresolvedIDs: Set<String>
}

enum MessageRecordCleanupResult: Equatable, Sendable {
    case cleared(deviceID: String, resolved: Int, oldUnresolved: Int)
    case confirmationRequired, ageTooShort(minimumDays: Int), ageTooLarge(maximumDays: Int), stalePreview,
        deviceChanged, busy, storageFailure
}

extension ProductPhoneModel {
    func previewMessageRecordCleanup(
        selection: MessageRecordCleanupSelection = .resolvedAndOldUnresolved,
        unresolvedOlderThanDays days: Int = 30, now: Date = Date()
    ) -> MessageRecordCleanupPreview {
        let cutoff = Int64(now.timeIntervalSince1970 * 1000) - Int64(max(0, min(days, 365_000))) * 86_400_000
        var resolved = Set<String>()
        var unresolved = Set<String>()
        var protected = 0
        for item in outgoingMessages {
            guard let phase = sendDetails[item.id]?.phase else {
                protected += 1
                continue
            }
            let active =
                activeMessageSendIDs.contains(item.id) || receiptCheckTasks[item.id] != nil
                || actionReceiptCheckTasks[item.id] != nil
            if !active, [.sent, .delivered, .failed].contains(phase) {
                resolved.insert(item.id)
            } else if selection == .resolvedAndOldUnresolved, !active, receiptTasks[item.id] == nil, days >= 7,
                item.timestamp < cutoff, phase == .unknown
            {
                unresolved.insert(item.id)
            } else {
                protected += 1
            }
        }
        return MessageRecordCleanupPreview(
            selection: selection, deviceID: journalDevice ?? messageStateDevice ?? service.status?.deviceID,
            total: outgoingMessages.count, resolved: resolved.count, oldUnresolved: unresolved.count,
            protected: protected,
            unresolvedOlderThanDays: days, cutoffEpochMilliseconds: cutoff, context: contextGeneration,
            resolvedIDs: resolved, unresolvedIDs: unresolved)
    }
    @discardableResult
    func clearMessageSendRecords(_ preview: MessageRecordCleanupPreview, confirmed: Bool) async
        -> MessageRecordCleanupResult
    {
        guard confirmed else { return .confirmationRequired }
        guard preview.selection == .resolvedOnly || preview.unresolvedOlderThanDays >= preview.minimumUnresolvedAgeDays
        else {
            return .ageTooShort(minimumDays: preview.minimumUnresolvedAgeDays)
        }
        guard preview.unresolvedOlderThanDays <= 365_000 else { return .ageTooLarge(maximumDays: 365_000) }
        guard !messageRecordCleanupInProgress else { return .busy }
        guard let device = preview.deviceID, journalDevice == device,
            service.status?.deviceID == nil || service.status?.deviceID == device,
            preview.context == contextGeneration, !removedMessageDevices.contains(device)
        else { return .deviceChanged }
        let ids = preview.resolvedIDs.union(preview.unresolvedIDs)
        messageRecordCleanupInProgress = true
        let previous = journalWriteTask
        let context = contextGeneration
        let operation = Task { [weak self] () -> MessageRecordCleanupResult in
            guard let self else { return .deviceChanged }
            defer { if context == contextGeneration { messageRecordCleanupInProgress = false } }
            await previous?.value
            guard context == contextGeneration, journalDevice == device,
                service.status?.deviceID == nil || service.status?.deviceID == device
            else { return .deviceChanged }
            let boundedDays = Int64(max(0, min(preview.unresolvedOlderThanDays, 365_000)))
            let originalNow = Date(
                timeIntervalSince1970: Double(preview.cutoffEpochMilliseconds + boundedDays * 86_400_000) / 1000)
            let fresh = previewMessageRecordCleanup(
                selection: preview.selection, unresolvedOlderThanDays: preview.unresolvedOlderThanDays, now: originalNow
            )
            guard ids.isSubset(of: fresh.resolvedIDs.union(fresh.unresolvedIDs)) else { return .stalePreview }
            guard !ids.isEmpty else { return .cleared(deviceID: device, resolved: 0, oldUnresolved: 0) }
            guard let store = messageJournal else {
                messagePersistenceFailure = .storage
                return .storageFailure
            }
            var snapshot = snapshotJournal()
            snapshot.outgoing.removeAll { ids.contains($0.id) }
            do { try await store.save(snapshot, device: device) } catch {
                if context == contextGeneration { messagePersistenceFailure = .storage }
                return .storageFailure
            }
            removedMessageRecordIDs[device, default: []].formUnion(ids)
            memoryJournals[device] = snapshot
            if context == contextGeneration {
                for id in ids {
                    receiptTasks.removeValue(forKey: id)?.cancel()
                    sendDetails.removeValue(forKey: id)
                    outgoingAttachments.removeValue(forKey: id)
                    messageReceiptCheckResults.removeValue(forKey: id)
                    checkingMessageIDs.remove(id)
                }
                outgoingMessages.removeAll { ids.contains($0.id) }
                if messageSendFailure == .space, outgoingMessages.count < MessageRecordCleanupPreview.maximumRecords {
                    messageSendFailure = nil
                }
            }
            return .cleared(deviceID: device, resolved: preview.resolved, oldUnresolved: preview.oldUnresolved)
        }
        journalWriteTask = Task { _ = await operation.value }
        return await operation.value
    }
}
