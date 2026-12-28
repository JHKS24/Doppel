import AndroidRelayCore
import Combine
import CryptoKit
import Foundation

struct MessageSendDetail: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case preparing, uploading, submitted, checking, unknown, partial, sent, delivered, failed
    }
    enum Failure: String, Codable, Sendable {
        case permission, sim, size, space, unsupported, groupUnsupported, participantsUnknown, deviceChanged, expired,
            storage, unavailable, disabled, paused, identity, corrupt, cancelled
        var needsEditing: Bool { self == .size || self == .corrupt }
        init(_ error: Error) {
            if error is MessageSizeFailure {
                self = .size
            } else if error is CancellationError {
                self = .cancelled
            } else if case ProductError.remote(let code) = error {
                self = Failure(rawValue: code) ?? (code == "group_reply_unsupported" ? .groupUnsupported : .unavailable)
            } else if case ProductError.changedDevice = error {
                self = .deviceChanged
            } else {
                self = .unavailable
            }
        }
    }
    var phase: Phase = .preparing
    var failure: Failure?
    var sizeFailure: MessageSizeFailure?
    var bytesSent: Int64 = 0
    var bytesTotal: Int64 = 0
    var actualSubscriptionID: Int64?
    var partsTotal: Int64?
    var partsSent: Int64?
    var partsDelivered: Int64?
    var replacementID: String?
    var contentRemoved = false
    var receiptAction = "smsReceipt"
    var transportRequestID: String?
    var actionReceiptResult: ActionReceiptResult?
    var canRetry: Bool { phase == .failed }
    var needsDuplicateConfirmation: Bool { phase == .partial && replacementID == nil }
}

struct PersistedMessageDraft: Codable, Sendable {
    var text: String
    var subscriptionID: String?
    var attachmentURL: URL?
    var attachmentTransferID: String?
    var attachmentSource: MessageAttachmentsController.SourceFile?
    var recipient: String?
}
struct PersistedOutgoingMessage: Codable, Sendable {
    var id: String
    var threadID: String
    var number: String
    var body: String
    var timestamp: Int64
    var subscriptionID: String
    var attachmentName: String?
    var attachmentURL: URL?
    var attachmentTransferID: String?
    var attachmentSource: MessageAttachmentsController.SourceFile?
    var providerID: String?
    var providerPresent: Bool?
    var detail: MessageSendDetail
}
struct MessageJournalRecoveryNotice: Codable, Equatable, Identifiable, Sendable {
    var recoveredAt: Date
    var preservedFileName: String
    var id: String { preservedFileName }
}
struct MessageJournalSnapshot: Codable, Sendable {
    var drafts: [String: PersistedMessageDraft] = [:]
    var outgoing: [PersistedOutgoingMessage] = []
    var recipient = ""
    var pendingRecoveryNotice: MessageJournalRecoveryNotice?
    var isEmpty: Bool { drafts.isEmpty && outgoing.isEmpty && recipient.isEmpty && pendingRecoveryNotice == nil }
}

actor MessageJournalStore {
    let root: URL
    private let keyProvider: @Sendable () throws -> SymmetricKey
    private var cachedKey: SymmetricKey?
    private(set) var saveCount = 0
    init(root: URL, key: @escaping @Sendable () throws -> SymmetricKey) {
        self.root = root
        keyProvider = key
    }
    static func production() -> MessageJournalStore {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(RelayIdentity.current.storageName)/Message Drafts", isDirectory: true)
        return MessageJournalStore(root: root, key: { try RelayConfigurationKeychain().historyEncryptionKey() })
    }
    private func key() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        let next = try keyProvider()
        cachedKey = next
        return next
    }
    private func url(_ device: String) -> URL {
        let name = SHA256.hash(data: Data(device.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(name + ".sealed")
    }
    private func aad(_ device: String) -> Data { Data(("AndroidRelay.MessageJournal.v1\0" + device).utf8) }
    func load(device: String) throws -> MessageJournalSnapshot {
        let path = url(device)
        let data: Data
        do { data = try Data(contentsOf: path) } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return MessageJournalSnapshot()
        }
        let journalKey = try key()
        do {
            guard data.count <= 16 * 1024 * 1024 else { throw ProductError.remote("size") }
            return try JSONDecoder().decode(
                MessageJournalSnapshot.self,
                from: AES.GCM.open(AES.GCM.SealedBox(combined: data), using: journalKey, authenticating: aad(device)))
        } catch {
            return try recover(device: device)
        }
    }
    private func recover(device: String) throws -> MessageJournalSnapshot {
        let path = url(device)
        let recoveredAt = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        let name =
            path.deletingPathExtension().lastPathComponent + ".preserved-"
            + formatter.string(from: recoveredAt) + "-" + UUID().uuidString.lowercased() + ".sealed"
        let preserved = root.appendingPathComponent(name)
        let snapshot = MessageJournalSnapshot(
            pendingRecoveryNotice:
                MessageJournalRecoveryNotice(recoveredAt: recoveredAt, preservedFileName: name))
        try FileManager.default.moveItem(at: path, to: preserved)
        do { try save(snapshot, device: device) } catch {
            try? FileManager.default.moveItem(at: preserved, to: path)
            throw error
        }
        return snapshot
    }
    func save(_ snapshot: MessageJournalSnapshot, device: String) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= 16 * 1024 * 1024 - 28 else { throw ProductError.remote("size") }
        let encrypted = try AES.GCM.seal(data, using: key(), authenticating: aad(device)).combined!
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encrypted.write(to: url(device), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(device).path)
        saveCount += 1
    }
    func remove(device: String) throws -> Int {
        let name = url(device).deletingPathExtension().lastPathComponent
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return 0
        }
        let files = contents.filter {
            $0.lastPathComponent == url(device).lastPathComponent
                || $0.lastPathComponent.hasPrefix(name + ".preserved-")
        }
        for file in files { try FileManager.default.removeItem(at: file) }
        return files.count
    }
}

extension ProductPhoneModel {
    func snapshotJournal() -> MessageJournalSnapshot {
        var result = MessageJournalSnapshot(
            recipient: newMessageRecipient,
            pendingRecoveryNotice: messageJournalRecoveryNotice)
        for key in draftKeys {
            let draft = drafts[key]
            guard !draft.text.isEmpty || draft.subscriptionID != nil || draft.attachment?.fileURL != nil else {
                continue
            }
            result.drafts[key] = PersistedMessageDraft(
                text: draft.text, subscriptionID: draft.subscriptionID,
                attachmentURL: draft.attachment?.fileURL, attachmentTransferID: draft.attachment?.verifiedTransferID,
                attachmentSource: draft.attachment?.uploadedSource, recipient: draftRecipient(for: key))
        }
        result.outgoing = outgoingMessages.compactMap { item in
            var detail = sendDetails[item.id] ?? MessageSendDetail()
            let confirmed = detail.phase == .sent || detail.phase == .delivered
            if confirmed && item.timestamp < Int64(Date().timeIntervalSince1970 * 1000) - 7 * 86_400_000 { return nil }
            detail.contentRemoved = detail.contentRemoved || confirmed
            return PersistedOutgoingMessage(
                id: item.id, threadID: item.threadID, number: confirmed ? "" : item.number,
                body: confirmed ? "" : item.body,
                timestamp: item.timestamp, subscriptionID: item.subscriptionID,
                attachmentName: confirmed ? nil : item.attachmentName,
                attachmentURL: confirmed ? nil : outgoingAttachments[item.id]?.fileURL,
                attachmentTransferID: confirmed ? nil : outgoingAttachments[item.id]?.verifiedTransferID,
                attachmentSource: confirmed ? nil : outgoingAttachments[item.id]?.uploadedSource,
                providerID: item.providerID, providerPresent: item.providerPresent, detail: detail)
        }
        return result
    }
    func persistMessages() {
        guard !restoringJournal else { return }
        draftWriteTask?.cancel()
        draftWriteTask = nil
        let device = journalDevice ?? messageStateDevice ?? service.status?.deviceID ?? retainedReadDevice
        guard let device, !removedMessageDevices.contains(device) else { return }
        messageStateDevice = device
        let snapshot = snapshotJournal()
        pendingJournalWrites[device] = PendingJournalWrite(
            snapshot: snapshot, mergeExisting: journalDevice != device,
            context: contextGeneration)
        memoryJournals[device] = snapshot
        guard !journalWriterRunning else { return }
        journalWriterRunning = true
        let previous = journalWriteTask
        journalWriteTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { journalWriterRunning = false }
            while let (device, pending) = pendingJournalWrites.first {
                pendingJournalWrites.removeValue(forKey: device)
                guard let store = messageJournal else { continue }
                do {
                    var value = pending.snapshot
                    if pending.mergeExisting {
                        value = try await store.load(device: device)
                        value.drafts.merge(pending.snapshot.drafts) { _, fresh in fresh }
                        let ids = Set(pending.snapshot.outgoing.map(\.id))
                        value.outgoing = value.outgoing.filter { !ids.contains($0.id) } + pending.snapshot.outgoing
                        if pending.snapshot.drafts[newMessageDraftKey] != nil
                            || (!pending.snapshot.recipient.isEmpty && value.drafts[newMessageDraftKey] == nil)
                        {
                            value.recipient = pending.snapshot.recipient
                        }
                    }
                    value.outgoing.removeAll { removedMessageRecordIDs[device]?.contains($0.id) == true }
                    try await store.save(value, device: device)
                    if pendingJournalWrites[device] == nil { memoryJournals[device] = value }
                    if contextGeneration == pending.context {
                        messagePersistenceFailure = nil
                        if pending.mergeExisting, journalDevice != device {
                            messageJournalRecoveryNotice = value.pendingRecoveryNotice
                        }
                    }
                } catch { if contextGeneration == pending.context { messagePersistenceFailure = .storage } }
            }
        }
    }

    private func readJournal(device: String) async throws -> MessageJournalSnapshot {
        if let store = messageJournal { return try await store.load(device: device) }
        return memoryJournals[device] ?? MessageJournalSnapshot()
    }

    private func carry(
        _ old: MessageJournalSnapshot, into current: MessageJournalSnapshot,
        composeIsFree: Bool
    ) -> (current: MessageJournalSnapshot, left: MessageJournalSnapshot) {
        var result = current
        var left = MessageJournalSnapshot()
        func written(_ draft: PersistedMessageDraft?) -> Bool {
            draft.map { !$0.text.isEmpty || $0.attachmentURL != nil } ?? false
        }
        func place(for key: String, _ draft: PersistedMessageDraft, in journal: MessageJournalSnapshot) -> String? {
            if key.hasPrefix("local:") { return key }
            return PhoneRecipient.validated((key == newMessageDraftKey ? journal.recipient : draft.recipient) ?? "")
                .map { "local:" + recipientKey($0) }
        }
        func rank(_ key: String, _ draft: PersistedMessageDraft) -> Int {
            key.hasPrefix("local:") ? 0 : key == newMessageDraftKey || place(for: key, draft, in: old) != nil ? 1 : 2
        }
        let takesCompose = composeIsFree && !written(current.drafts[newMessageDraftKey]) && current.recipient.isEmpty
        if takesCompose { result.recipient = old.recipient }
        var ranks: [String: Int] = [:]
        for (key, draft) in old.drafts { ranks[key] = rank(key, draft) }
        let ordered: [String] = old.drafts.keys.sorted { (first: String, second: String) -> Bool in
            let a: Int = ranks[first] ?? 2
            let b: Int = ranks[second] ?? 2
            return a == b ? first < second : a < b
        }
        for key in ordered {
            guard let saved = old.drafts[key] else { continue }
            let conversation = place(for: key, saved, in: old)
            let repeated = result.drafts.contains { other, value in
                value.text == saved.text && value.attachmentURL == saved.attachmentURL
                    && (conversation != nil
                        ? place(for: other, value, in: result) == conversation
                        : key == newMessageDraftKey && other == key && result.recipient == old.recipient)
            }
            if repeated { continue }
            let target: String?
            if key == newMessageDraftKey, takesCompose {
                target = key
            } else if let conversation {
                target =
                    result.drafts[conversation] == nil && !hasDraft(for: conversation)
                        && drafts[conversation].subscriptionID == nil ? conversation : nil
            } else {
                target =
                    takesCompose && written(saved) && !written(result.drafts[newMessageDraftKey])
                        && result.recipient.isEmpty ? newMessageDraftKey : nil
            }
            guard let target else {
                left.drafts[key] = saved
                continue
            }
            var draft = saved
            draft.attachmentTransferID = nil
            draft.subscriptionID = result.drafts[target]?.subscriptionID ?? saved.subscriptionID
            result.drafts[target] = draft
        }
        if left.drafts[newMessageDraftKey] != nil { left.recipient = old.recipient }
        let known = Set(current.outgoing.map(\.id))
        for saved in old.outgoing
        where !known.contains(saved.id) && saved.detail.phase != .sent && saved.detail.phase != .delivered {
            var item = saved
            item.attachmentTransferID = nil
            if let number = PhoneRecipient.validated(item.number) { item.threadID = "local:" + recipientKey(number) }
            result.outgoing.append(item)
        }
        if result.pendingRecoveryNotice == nil {
            result.pendingRecoveryNotice = old.pendingRecoveryNotice
        } else {
            left.pendingRecoveryNotice = old.pendingRecoveryNotice
        }
        return (result, left)
    }

    func restoreMessagesIfNeeded() async {
        guard let device = service.status?.deviceID ?? retainedReadDevice, !removedMessageDevices.contains(device),
            journalDevice != device
        else { return }
        if let previous = journalDevice ?? messageStateDevice, previous != device { reset() }
        let context = contextGeneration
        await journalWriteTask?.value
        guard context == contextGeneration else { return }
        do {
            var snapshot = try await readJournal(device: device)
            var replaced: [(device: String, snapshot: MessageJournalSnapshot)] = []
            for old in replacedMessageDevices(device) where !removedMessageDevices.contains(old) {
                if let journal = try? await readJournal(device: old), !journal.isEmpty {
                    replaced.append((old, journal))
                }
            }
            guard context == contextGeneration, (service.status?.deviceID ?? retainedReadDevice) == device,
                journalDevice != device
            else { return }
            restoringJournal = true
            journalDevice = device
            messageStateDevice = device
            messagePersistenceFailure = nil
            let restoreCompose = newMessageRecipient.isEmpty && !hasDraft(for: newMessageDraftKey)
            for index in replaced.indices {
                let carried = carry(
                    replaced[index].snapshot, into: snapshot,
                    composeIsFree: restoreCompose
                        && composeNumber == nil && drafts[newMessageDraftKey].subscriptionID == nil)
                snapshot = carried.current
                replaced[index].snapshot = carried.left
            }
            messageJournalRecoveryNotice = snapshot.pendingRecoveryNotice
            for (key, value) in snapshot.drafts {
                guard !hasDraft(for: key), drafts[key].subscriptionID == nil,
                    key != newMessageDraftKey || restoreCompose
                else { continue }
                draftKeys.insert(key)
                drafts[key].text = value.text
                drafts[key].subscriptionID = value.subscriptionID
                drafts[key].recipient = value.recipient
                if let url = value.attachmentURL {
                    let session = draftAttachments(for: key)
                    session.restoreFile(url, source: value.attachmentSource)
                    session.restoreTransfer(value.attachmentTransferID, device: device)
                }
            }
            if restoreCompose { newMessageRecipient = snapshot.recipient }
            for record in snapshot.outgoing
            where removedMessageRecordIDs[device]?.contains(record.id) != true
                && !outgoingMessages.contains(where: { $0.id == record.id })
            {
                var detail = record.detail
                switch detail.phase {
                case .preparing, .uploading:
                    detail.phase = .failed
                    detail.failure = .cancelled
                    detail.actionReceiptResult = .failed(.rejected)
                case .submitted, .checking: detail.phase = .unknown
                default: break
                }
                sendDetails[record.id] = detail
                var item = LocalOutgoingMessage(
                    id: record.id, threadID: record.threadID, number: record.number,
                    body: record.body, timestamp: record.timestamp, subscriptionID: record.subscriptionID,
                    attachmentName: record.attachmentName)
                item.providerID = record.providerID
                item.providerPresent = record.providerPresent
                item.state = legacyState(detail.phase)
                outgoingMessages.append(item)
                if let url = record.attachmentURL {
                    let session = MessageAttachmentsController(service: service)
                    session.restoreFile(url, source: record.attachmentSource)
                    session.restoreTransfer(record.attachmentTransferID, device: device)
                    outgoingAttachments[item.id] = session
                }
            }
            restoringJournal = false
            if threadsComplete, !threadsAreStale { recoverMissingMessageDrafts(keeping: Set(threads.map(\.id))) }
            if !offlineDeniedFeatures.contains(.messages),
                draftKeys.contains(where: { $0.hasPrefix("local:") })
                    || outgoingMessages.contains(where: { $0.threadID.hasPrefix("local:") && !$0.number.isEmpty })
            {
                var restored = threads.filter { !$0.id.hasPrefix("local:") }
                mergeLocalThreads(into: &restored)
                if restored != threads { threads = restored }
                if selected == nil { selected = threads.first?.id }
            }
            expireConfirmedMessageReceipts()
            resumeMessageReceipts()
            guard !replaced.isEmpty else { return }
            persistMessages()
            await journalWriteTask?.value
            guard context == contextGeneration, messagePersistenceFailure == nil else { return }
            for old in replaced where context == contextGeneration && !removedMessageDevices.contains(old.device) {
                memoryJournals[old.device] = old.snapshot
                try? await messageJournal?.save(old.snapshot, device: old.device)
            }
        } catch { if context == contextGeneration { messagePersistenceFailure = .storage } }
    }
    func retryMessagePersistence() async {
        let context = contextGeneration
        await restoreMessagesIfNeeded()
        guard context == contextGeneration else { return }
        persistMessages()
        await journalWriteTask?.value
    }
    @discardableResult func markMessageJournalRecoveryNoticeSeen() async -> Bool {
        guard let notice = messageJournalRecoveryNotice else { return true }
        let context = contextGeneration
        await restoreMessagesIfNeeded()
        guard context == contextGeneration, messagePersistenceFailure == nil else { return false }
        messageJournalRecoveryNotice = nil
        persistMessages()
        await journalWriteTask?.value
        guard context == contextGeneration else { return false }
        guard messagePersistenceFailure == nil else {
            messageJournalRecoveryNotice = notice
            return false
        }
        return true
    }
    func discardSendDetails(_ id: String) {
        receiptTasks.removeValue(forKey: id)?.cancel()
        receiptCheckTasks.removeValue(forKey: id)?.cancel()
        actionReceiptCheckTasks.removeValue(forKey: id)?.cancel()
        sendDetails.removeValue(forKey: id)
        outgoingAttachments.removeValue(forKey: id)
        messageReceiptCheckResults.removeValue(forKey: id)
        checkingMessageIDs.remove(id)
    }

    func expireConfirmedMessageReceipts(now: Date = Date()) {
        let cutoff = Int64(now.timeIntervalSince1970 * 1000) - 7 * 86_400_000
        let expired = Set(
            outgoingMessages.filter {
                $0.timestamp < cutoff && [.sent, .delivered].contains(sendDetails[$0.id]?.phase)
            }.map(\.id))
        guard !expired.isEmpty else { return }
        for id in expired { discardSendDetails(id) }
        outgoingMessages.removeAll { expired.contains($0.id) }
        persistMessages()
    }
    func resumeMessageDataAfterNewPairing(device: String) {
        guard removedMessageDevices.contains(device) else { return }
        if (journalDevice ?? messageStateDevice ?? service.status?.deviceID) == device { reset() }
        removedMessageDevices.remove(device)
    }
    @discardableResult func removeMessageData(device: String) async throws -> Int {
        if (journalDevice ?? messageStateDevice) == device {
            reset()
            journalDevice = nil
        }
        await journalWriteTask?.value
        memoryJournals.removeValue(forKey: device)
        return try await messageJournal?.remove(device: device) ?? 0
    }
    func legacyState(_ phase: MessageSendDetail.Phase) -> LocalOutgoingMessage.State {
        switch phase {
        case .sent: return .sent
        case .delivered: return .delivered
        case .failed: return .failed
        case .checking, .unknown, .partial: return .checking
        default: return .sending
        }
    }
}

@MainActor final class MessageDraftCleanupParticipant: V2DeviceCleanupParticipant {
    nonisolated let owner = V2CleanupOwner.drafts
    private weak var model: ProductPhoneModel?
    private weak var replies: ProductCollections?
    private let resolve: @MainActor @Sendable (String) -> String?
    init(
        model: ProductPhoneModel, replies: ProductCollections? = nil,
        resolve: @escaping @MainActor @Sendable (String) -> String?
    ) {
        self.model = model
        self.replies = replies
        self.resolve = resolve
    }
    func quiesce(_ request: V2CleanupRequest) async throws {
        guard let model, let device = resolve(request.deviceNamespace) else { throw V2Error.invalid }
        model.removedMessageDevices.insert(device)
        if (model.journalDevice ?? model.messageStateDevice) == device { model.reset() }
        await replies?.quiesceNotificationReplies(for: device)
        await model.journalWriteTask?.value
    }
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt {
        guard let model, let device = resolve(request.deviceNamespace), model.removedMessageDevices.contains(device)
        else { throw V2Error.invalid }
        let removed = try await model.removeMessageData(device: device)
        let removedReplies = try await replies?.forgetNotificationReplies(for: device) ?? 0
        return try V2CleanupReceipt(
            generation: request.generation, owner: .drafts, result: .complete,
            removedCount: Int64(removed + removedReplies))
    }
}
