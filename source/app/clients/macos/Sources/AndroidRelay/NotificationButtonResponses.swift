import AndroidRelayCore
import Darwin
import Foundation

actor NotificationButtonResponses {
    enum State: String, Codable, CaseIterable, Sendable {
        case pending, sent, acknowledged, failed, expired, deleted
        var terminal: Bool { self == .acknowledged || self == .failed || self == .expired || self == .deleted }
    }
    struct Button: Equatable, Sendable {
        let key: String
        let device: String
        let notificationID: String
        let actionID: String
        let binding: String
        let requestID: String
        var sourceRevision: String? = nil
    }
    struct Identity: Codable, Equatable, Sendable {
        let key: String
        let device: String
        let notificationID: String
        let requestID: String
        var sourceRevision: String?
        init(_ button: Button) {
            key = button.key
            device = button.device
            notificationID = button.notificationID
            requestID = button.requestID
            sourceRevision = button.sourceRevision
        }
    }
    struct Record: Codable, Equatable, Sendable {
        let button: Identity
        var state: State
        let createdAt: Date
        var updatedAt: Date
        var receipt: ActionReceiptResult?
        private enum CodingKeys: String, CodingKey { case button, state, createdAt, updatedAt, receipt }
        init(button: Identity, state: State, createdAt: Date, updatedAt: Date) {
            self.button = button
            self.state = state
            self.createdAt = createdAt
            self.updatedAt = updatedAt
        }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            button = try fields.decode(Identity.self, forKey: .button)
            let savedState = try fields.decode(String.self, forKey: .state)
            if savedState == "tapped" {
                state = .pending
            } else {
                state = try fields.decode(State.self, forKey: .state)
            }
            createdAt = try fields.decode(Date.self, forKey: .createdAt)
            updatedAt = try fields.decode(Date.self, forKey: .updatedAt)
            receipt = try fields.decodeIfPresent(ActionReceiptResult.self, forKey: .receipt)
        }
    }
    struct Inventory: Sendable {
        let revision: UInt64
        let device: String?
        var bindings: [String: Set<String>]
        var confirmedIDs: Set<String>
        let complete: Bool
        let fresh: Bool
        let policyReady: Bool
        var presentationRebindings: [String: [String: String]] = [:]
    }
    enum Outcome: Sendable {
        case acknowledged, failed, unknown, deferred, receipt(ActionReceiptResult)
        var result: ActionReceiptResult? {
            switch self {
            case .acknowledged: return .confirmed
            case .failed: return .failed(.rejected)
            case .unknown: return .unknown
            case .deferred: return nil
            case .receipt(let result): return result
            }
        }
    }
    enum Event: Sendable {
        case tapped(Button)
        case inventory(Inventory)
        case policyResult(revision: UInt64, ready: Bool)
        case freshnessChanged(revision: UInt64, fresh: Bool)
        case readyNotifications(revision: UInt64, ids: Set<String>)
        case removed(device: String?, ids: Set<String>)
        case deviceChanged(String?)
        case senderChanged(Bool)
        case deliveredListRefresh
        case restart
        case sendResult(Offer, Outcome)
        case receiptResult(key: String, Outcome)
        case expiry
    }
    struct Offer: Equatable, Sendable {
        let button: Button
        let token: UUID
        let queryOnly: Bool
    }
    private struct Authority {
        var inventory: Inventory
        var fresh: Bool
        var ready: Bool
    }
    static var defaultURL: URL? {
        guard !ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "") else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Notification Responses/buttons-v1.json")
    }
    private static let maximumRecords = 4_096
    private static let maximumBytes = 4 * 1_024 * 1_024
    private let url: URL?
    private let now: @Sendable () -> Date
    private let onRevocationScan: (@Sendable () -> Void)?
    private var loaded = false
    private var senderAvailable = false
    private var eventTime: Date?
    private var records: [Record] = []
    private var savedRecords: [Record] = []
    private var buttons: [String: Button] = [:]
    private var revokedBindings: [String: Set<String>] = [:]
    var retainedRevocationCount: Int { revokedBindings.values.reduce(0) { $0 + $1.count } }
    private var authority: Authority?
    private var selectedDevice: String?
    private var attached = false
    private var offers: [String: Offer] = [:]
    private var claimed = Set<String>()
    private var deferredRevision: [String: UInt64] = [:]
    private var queriedRevision: [String: UInt64] = [:]
    private var uncertainResults = Set<String>()
    private var waiters: [String: [CheckedContinuation<State, Never>]] = [:]
    private(set) var storageFailed = false
    private(set) var recoveredDamagedFeedback = false
    init(
        url: URL? = NotificationButtonResponses.defaultURL, now: @escaping @Sendable () -> Date = Date.init,
        onRevocationScan: (@Sendable () -> Void)? = nil
    ) {
        self.url = url
        self.now = now
        self.onRevocationScan = onRevocationScan
    }

    @discardableResult func handle(_ event: Event, at time: Date? = nil) throws -> [Offer] {
        eventTime = time
        do {
            try load()
            expire()
            switch event {
            case .tapped(let button):
                if buttons[button.key] == nil && !records.contains(where: { $0.button.key == button.key }) {
                    guard records.filter({ !$0.state.terminal }).count < 32 else { throw V2Error.busy }
                    buttons[button.key] = button
                    records.append(
                        .init(
                            button: Identity(button), state: .pending, createdAt: (eventTime ?? now()),
                            updatedAt: (eventTime ?? now())))
                }
            case .inventory(let value):
                if authority == nil || value.revision > authority!.inventory.revision {
                    if let previous = authority?.inventory, previous.device == value.device, value.fresh {
                        for (id, bindings) in previous.bindings where value.complete || value.confirmedIDs.contains(id)
                        {
                            revokedBindings[scope(previous.device, id), default: []].formUnion(
                                bindings.subtracting(value.bindings[id] ?? []))
                        }
                    }
                    if value.fresh {
                        for (id, bindings) in value.bindings where value.complete || value.confirmedIDs.contains(id) {
                            let key = scope(value.device, id)
                            revokedBindings[key]?.subtract(bindings)
                            if revokedBindings[key]?.isEmpty == true { revokedBindings[key] = nil }
                        }
                    }
                    if !value.fresh, let previous = authority?.inventory, previous.device == value.device {
                        var bindings = previous.bindings
                        for (id, replacements) in value.presentationRebindings {
                            guard let old = bindings[id] else { continue }
                            bindings[id] = Set(old.map { replacements[$0] ?? $0 })
                        }
                        authority = .init(
                            inventory: .init(
                                revision: value.revision, device: previous.device,
                                bindings: bindings, confirmedIDs: previous.confirmedIDs,
                                complete: previous.complete, fresh: previous.fresh, policyReady: value.policyReady),
                            fresh: false, ready: value.policyReady)
                    } else {
                        authority = .init(inventory: value, fresh: value.fresh, ready: value.policyReady)
                    }
                    reconcile()
                }
            case .policyResult(let revision, let ready):
                if authority?.inventory.revision == revision {
                    authority?.ready = ready
                    reconcile()
                }
            case .readyNotifications(let revision, let ids):
                if authority?.inventory.revision == revision {
                    for record in records where record.state == .pending && ids.contains(record.button.notificationID) {
                        deferredRevision[record.button.key] = nil
                    }
                }
            case .freshnessChanged(let revision, let fresh):
                if authority?.inventory.revision == revision {
                    authority?.fresh = fresh
                    reconcile()
                }
            case .removed(let device, let ids):
                if authority?.inventory.device == device {
                    for id in ids {
                        revokedBindings[scope(device, id), default: []].formUnion(
                            authority?.inventory.bindings[id] ?? [])
                        authority?.inventory.bindings[id] = nil
                    }
                    authority?.inventory.confirmedIDs.formUnion(ids)
                }
                for i in records.indices
                where records[i].button.device == device && ids.contains(records[i].button.notificationID) {
                    transition(i, to: .deleted)
                }
            case .deviceChanged(let device):
                selectedDevice = device
                attached = true
                authority = nil
                for i in records.indices where records[i].button.device != device { transition(i, to: .deleted) }
            case .senderChanged(let available):
                if available && !senderAvailable {
                    for record in records where record.state == .pending { deferredRevision[record.button.key] = nil }
                }
                senderAvailable = available
            case .deliveredListRefresh: break
            case .restart:
                for i in records.indices { transition(i, to: .expired) }
                buttons = [:]
                offers = [:]
                claimed = []
                queriedRevision = [:]
                deferredRevision = [:]
                uncertainResults = []
                authority = nil
            case .sendResult(let offer, let outcome):
                guard offers[offer.button.key] == offer, claimed.contains(offer.button.key) else { break }
                offers[offer.button.key] = nil
                claimed.remove(offer.button.key)
                if let i = index(offer.button.key), !records[i].state.terminal {
                    if let result = outcome.result {
                        acceptReceipt(result, at: i)
                    } else {
                        deferredRevision[offer.button.key] = authority?.inventory.revision
                        if !offer.queryOnly { transition(i, to: .pending) }
                    }
                }
            case .receiptResult(let key, let outcome):
                if let i = index(key), records[i].state == .sent {
                    if let result = outcome.result { acceptReceipt(result, at: i) }
                }
            case .expiry: break
            }
            reconcile()
            notifyWaiters()
            trimFeedback()
            retireRevocations()
            persistFeedback()
            return makeOffers()
        } catch V2Error.busy { throw V2Error.busy } catch {
            storageFailed = true
            throw error
        }
    }

    func claim(_ offer: Offer, at time: Date? = nil) throws -> Bool {
        eventTime = time
        try load()
        expire()
        reconcile()
        retireRevocations()
        guard offers[offer.button.key] == offer, !claimed.contains(offer.button.key),
            let i = index(offer.button.key)
        else {
            persistFeedback()
            notifyWaiters()
            return false
        }
        guard !records[i].state.terminal, ready(offer.button) else {
            offers[offer.button.key] = nil
            persistFeedback()
            notifyWaiters()
            return false
        }
        if !offer.queryOnly { transition(i, to: .sent) }
        persistFeedback()
        uncertainResults.remove(offer.button.key)
        claimed.insert(offer.button.key)
        return true
    }
    func nextExpiry() throws -> Date? {
        try load()
        return records.filter { !$0.state.terminal }.map { $0.createdAt.addingTimeInterval(60) }.min()
    }
    func all() throws -> [Record] {
        try load()
        return records
    }
    func feedback(device: String?) throws -> [Record] {
        try load()
        let scoped = records.filter { $0.button.device == device }
        let terminal = scoped.filter { $0.state.terminal }.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.button.requestID < $1.button.requestID
        }.prefix(NotificationReplyStore.maximumTerminalRecords)
        return scoped.filter { !$0.state.terminal } + terminal
    }
    func wait(for key: String) async throws -> State {
        try load()
        guard let i = index(key) else { return .failed }
        if records[i].state.terminal || uncertainResults.contains(key) { return records[i].state }
        return await withCheckedContinuation { waiters[key, default: []].append($0) }
    }
    private func index(_ key: String) -> Int? { records.firstIndex { $0.button.key == key } }
    private func scope(_ device: String?, _ id: String) -> String { "\(device?.utf8.count ?? 0):\(device ?? "")\(id)" }
    private func transition(_ i: Int, to state: State) {
        guard !records[i].state.terminal, records[i].state != state else { return }
        records[i].state = state
        records[i].updatedAt = (eventTime ?? now())
    }
    private func acceptReceipt(_ result: ActionReceiptResult, at i: Int) {
        if records[i].receipt != result {
            records[i].receipt = result
            records[i].updatedAt = (eventTime ?? now())
        }
        switch result {
        case .confirmed: transition(i, to: .acknowledged)
        case .failed: transition(i, to: .failed)
        case .unknown, .unavailable: uncertainResults.insert(records[i].button.key)
        }
    }
    private func reconcile() {
        for i in records.indices where !records[i].state.terminal {
            guard let button = buttons[records[i].button.key] else { continue }
            if revokedBindings[scope(button.device, button.notificationID)]?.contains(button.binding) == true {
                transition(i, to: .deleted)
                continue
            }
            if attached && button.device != selectedDevice {
                transition(i, to: .deleted)
                continue
            }
            if let source = authority, source.inventory.device == button.device,
                (source.inventory.fresh && source.inventory.complete)
                    || source.inventory.confirmedIDs.contains(button.notificationID),
                source.inventory.bindings[button.notificationID]?.contains(button.binding) != true
            {
                transition(i, to: .deleted)
                continue
            }
        }
    }
    private func ready(_ button: Button) -> Bool {
        guard let source = authority, source.fresh, source.ready,
            source.inventory.device == button.device,
            source.inventory.complete || source.inventory.confirmedIDs.contains(button.notificationID)
        else { return false }
        return source.inventory.bindings[button.notificationID]?.contains(button.binding) == true
    }
    private func makeOffers() -> [Offer] {
        guard senderAvailable else { return [] }
        var result: [Offer] = []
        for record in records where !record.state.terminal {
            guard let button = buttons[record.button.key], ready(button) else { continue }
            guard offers[button.key] == nil, deferredRevision[button.key] != authority?.inventory.revision,
                !offers.values.contains(where: {
                    $0.button.device == button.device && $0.button.notificationID == button.notificationID
                }),
                record.state != .sent || queriedRevision[button.key] != authority?.inventory.revision
            else { continue }
            let offer = Offer(button: button, token: UUID(), queryOnly: record.state == .sent)
            offers[button.key] = offer
            if offer.queryOnly { queriedRevision[button.key] = authority?.inventory.revision }
            result.append(offer)
        }
        return result
    }
    private func expire() {
        for i in records.indices
        where !records[i].state.terminal && (eventTime ?? now()).timeIntervalSince(records[i].createdAt) >= 60 {
            transition(i, to: .expired)
        }
        records.removeAll {
            $0.state.terminal
                && (eventTime ?? now()).timeIntervalSince($0.updatedAt) > NotificationReplyStore.terminalRetention
        }
        let retained = Set(records.map { $0.button.key })
        buttons = buttons.filter {
            retained.contains($0.key)
                || authority?.inventory.device == $0.value.device
                    && authority?.inventory.bindings[$0.value.notificationID]?.contains($0.value.binding) == true
        }
        offers = offers.filter { retained.contains($0.key) }
        claimed.formIntersection(retained)
        uncertainResults.formIntersection(retained)
        deferredRevision = deferredRevision.filter { retained.contains($0.key) }
        queriedRevision = queriedRevision.filter { retained.contains($0.key) }
    }
    private func retireRevocations() {
        guard !revokedBindings.isEmpty else { return }
        onRevocationScan?()
        var needed: [String: Set<String>] = [:]
        for record in records where !record.state.terminal {
            if let button = buttons[record.button.key] {
                needed[scope(button.device, button.notificationID), default: []].insert(button.binding)
            }
        }
        if let inventory = authority?.inventory {
            for (id, bindings) in inventory.bindings {
                needed[scope(inventory.device, id), default: []].formUnion(bindings)
            }
        }
        revokedBindings = revokedBindings.reduce(into: [:]) { result, entry in
            let kept = entry.value.intersection(needed[entry.key] ?? [])
            if !kept.isEmpty { result[entry.key] = kept }
        }
    }
    private func notifyWaiters() {
        for record in records where record.state.terminal || uncertainResults.contains(record.button.key) {
            waiters.removeValue(forKey: record.button.key)?.forEach { $0.resume(returning: record.state) }
            if record.state.terminal {
                offers[record.button.key] = nil
                claimed.remove(record.button.key)
            }
        }
    }
    private func load() throws {
        guard !loaded else { return }
        if let url, FileManager.default.fileExists(atPath: url.path) {
            let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard info.isSymbolicLink != true, info.isRegularFile == true, let size = info.fileSize else {
                throw V2Error.invalid
            }
            let data = size <= Self.maximumBytes ? try Data(contentsOf: url) : Data()
            do {
                let saved = try JSONDecoder().decode([Record].self, from: data)
                guard saved.count <= Self.maximumRecords, Set(saved.map { $0.button.key }).count == saved.count else {
                    throw V2Error.invalid
                }
                records = saved
                savedRecords = saved
                for i in records.indices { transition(i, to: .expired) }
            } catch {
                let damaged = url.appendingPathExtension("damaged-" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: damaged)
                recoveredDamagedFeedback = true
            }
        }
        loaded = true
    }
    private func trimFeedback() {
        let excess = records.count - Self.maximumRecords
        guard excess > 0 else { return }
        let oldest = Set(
            records.filter { $0.state.terminal }.sorted { $0.updatedAt < $1.updatedAt }
                .prefix(excess).map { $0.button.key })
        records.removeAll { oldest.contains($0.button.key) }
    }
    private func persistFeedback() {
        do {
            try saveIfChanged()
            storageFailed = false
        } catch {
            if !storageFailed { ProductDiagnostics.shared.recordFailure(error) }
            storageFailed = true
        }
    }
    private func saveIfChanged() throws {
        guard records != savedRecords else { return }
        guard let url else {
            savedRecords = records
            return
        }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(records)
        guard data.count <= Self.maximumBytes else { throw V2Error.size }
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer {
            Darwin.close(fd)
            try? FileManager.default.removeItem(at: temporary)
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
                offset += count
            }
        }
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        savedRecords = records
    }
}
