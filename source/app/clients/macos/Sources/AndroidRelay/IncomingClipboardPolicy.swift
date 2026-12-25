import AndroidRelayCore
import AppKit
import Foundation

@MainActor final class IncomingClipboardPolicy {
    enum Mode { case manual, automatic, baseline }
    enum ReadSource: Equatable {
        case adb(LocalClipboardSessionLease.Identity), native(UUID), mobile(UUID)
    }
    private var deniedSource: ReadSource?
    private var permissionEpoch = 0
    private var permission: Permission?
    private struct Permission: Equatable {
        let device: String?, enabled: Bool?, authorized: Bool?
    }
    func observePermission(_ status: ProductStatus?) {
        let next = Permission(
            device: status?.deviceID, enabled: status?.policy["clipboard"],
            authorized: status?.clipboardBackground?.authorized)
        guard next != permission else { return }
        permission = next
        resumeAutomaticReads()
    }
    func resumeAutomaticReads() {
        permissionEpoch += 1
        deniedSource = nil
    }
    func readIfPermitted<T>(mode: Mode, source: ReadSource, read: () async throws -> T) async throws -> T? {
        if mode == .manual { resumeAutomaticReads() } else if deniedSource == source { return nil }
        let epoch = permissionEpoch
        do { return try await read() } catch {
            if case ProductError.remote("permission") = error, epoch == permissionEpoch { deniedSource = source }
            throw error
        }
    }
    enum Effect { case ignored, baseline, written, matched, duplicate, obsolete, rejectedWrite }
    struct Result {
        let effect: Effect
        var draft: String? = nil
        var wrote: Bool { effect == .written }
        var completed: Bool {
            switch effect {
            case .ignored, .rejectedWrite: false
            case .baseline, .written, .matched, .duplicate, .obsolete: true
            }
        }
    }
    struct Value {
        let text: String
        let revision: Int64?
        let eventID: String?
        let sensitive: Bool
        let explicitOneTimeSensitive: Bool
        let createdAtMacMilliseconds: Int64?
        var token: String? { eventID ?? revision.map(String.init) }
        init(text: String, revision: Int64?, eventID: String?, sensitive: Bool, createdAtMacMilliseconds: Int64?) {
            self.text = text
            self.revision = revision
            self.eventID = eventID
            self.explicitOneTimeSensitive = sensitive
            self.sensitive = sensitive || ClipboardTextPrivacy.requiresOneTime(text)
            self.createdAtMacMilliseconds = createdAtMacMilliseconds
        }
        init(_ value: ProductClipboard) {
            self.init(
                text: value.text, revision: value.revision, eventID: nil,
                sensitive: value.oneTimeSensitive == true, createdAtMacMilliseconds: value.createdAtMacMilliseconds)
        }
        init(_ value: SharedClipboard) {
            self.init(
                text: value.text, revision: value.revision, eventID: value.eventID,
                sensitive: value.oneTimeSensitive == true, createdAtMacMilliseconds: value.createdAtMacMilliseconds)
        }
    }
    struct Read {
        let device: String
        let value: Value?
        let validate: () throws -> Void
        let acknowledge: (V2ClipboardOutcome) async -> Void
        var deferredAcknowledgement = false
    }
    struct Pasteboard {
        let name: NSPasteboard.Name
        let changeCount: @MainActor () -> Int
        let text: @Sendable () -> String?
        let write:
            @MainActor (String, Bool, PasteboardReplacement.Request, @escaping @MainActor () -> Bool) async -> Bool
        @MainActor static var system: Self {
            .init(
                name: NSPasteboard.relay.name, changeCount: { NSPasteboard.relay.changeCount },
                text: { NSPasteboard.relay.string(forType: .string) },
                write: {
                    await ClipboardPrivacy.writeReceivedText($0, oneTimeSensitive: $1, request: $2, stillCurrent: $3)
                })
        }
    }
    private let ledger: ClipboardReceiptLedger
    private let pasteboard: Pasteboard
    private var appliedTokens: [String: String] = [:]
    private var baselineTokens: [String: String] = [:]
    private var baselinedDevices = Set<String>()
    private var receiving = false
    var applied: ((Int64?) -> Void)?
    var matched: ((Int64) -> Void)?
    init(ledger: ClipboardReceiptLedger = .shared, pasteboard: Pasteboard = .system) {
        self.ledger = ledger
        self.pasteboard = pasteboard
    }
    func hasBaseline(device: String) -> Bool { baselinedDevices.contains(device) }
    func clearAppliedIdentities() { appliedTokens.removeAll() }
    func beginRequest(mode: Mode) -> PasteboardReplacement.Request {
        PasteboardReplacement.beginRequest(
            for: pasteboard.name, changeCount: pasteboard.changeCount(),
            kind: mode == .manual ? .manual : mode == .baseline ? .baseline : .automatic)
    }
    func receive(mode: Mode, request: PasteboardReplacement.Request? = nil, read: () async throws -> Read?) async throws
        -> Result
    {
        defer { request?.finish() }
        guard mode != .automatic || !receiving else { return Result(effect: .ignored) }
        try Task.checkCancellation()
        if mode == .automatic { receiving = true }
        defer { if mode == .automatic { receiving = false } }
        let count = pasteboard.changeCount()
        let request = request ?? beginRequest(mode: mode)
        defer { request.finish() }
        guard let source = try await read() else { return Result(effect: .ignored) }
        try source.validate()
        try Task.checkCancellation()
        var baselineCompleted = false
        defer {
            if mode == .baseline, baselineCompleted {
                if baselinedDevices.count >= 128 && !baselinedDevices.contains(source.device) {
                    if let retired = baselinedDevices.first(where: { $0 != source.device }) {
                        baselinedDevices.remove(retired)
                        baselineTokens.removeValue(forKey: retired)
                        appliedTokens.removeValue(forKey: retired)
                    }
                }
                baselinedDevices.insert(source.device)
            }
        }
        if mode == .baseline, source.value?.explicitOneTimeSensitive != true {
            guard request.isCurrent else { return Result(effect: .rejectedWrite) }
            guard pasteboard.changeCount() == count else { throw SharingError.clipboardChanged }
            appliedTokens[source.device] = source.value?.token
            baselineTokens[source.device] = source.value?.token
            ledger.record(device: source.device, revision: source.value?.revision, receipt: .baseline)
            baselineCompleted = true
            return Result(effect: .baseline)
        }
        guard let value = source.value else { return Result(effect: .ignored) }
        guard !value.text.isEmpty, value.text.utf8.count <= SharingContract.maximumClipboardBytes else {
            return Result(effect: .ignored)
        }
        if mode != .manual {
            if let receipt = ledger.receipt(device: source.device, revision: value.revision) {
                if receipt != .baseline {
                    await acknowledge(source, outcome: receipt == .obsolete ? .superseded : .applied)
                }
                baselineCompleted = true
                return Result(effect: .duplicate)
            }
            if let token = value.token, appliedTokens[source.device] == token {
                if baselineTokens[source.device] != token { await acknowledge(source, outcome: .applied) }
                baselineCompleted = true
                return Result(effect: .duplicate)
            }
        }
        if mode != .manual, !ledger.shouldApplyIncoming(createdAtMacMilliseconds: value.createdAtMacMilliseconds) {
            ledger.record(device: source.device, revision: value.revision, receipt: .obsolete)
            baselineCompleted = true
            await acknowledge(source, outcome: .superseded)
            return Result(effect: .obsolete)
        }
        guard request.isCurrent else { return Result(effect: .rejectedWrite) }
        guard request.matches(changeCount: pasteboard.changeCount()) else { throw SharingError.clipboardChanged }
        let repeatedManualEvent =
            mode == .manual && value.eventID != nil && appliedTokens[source.device] == value.eventID
        if repeatedManualEvent || (mode != .manual && !value.sensitive) {
            let comparisonCount = pasteboard.changeCount()
            let readText = pasteboard.text
            let incomingText = value.text
            let matches = await Task.detached(priority: .userInitiated) {
                autoreleasepool { readText() == incomingText }
            }.value
            try source.validate()
            try Task.checkCancellation()
            guard request.isCurrent else { return Result(effect: .rejectedWrite) }
            guard request.matches(changeCount: pasteboard.changeCount()) else { throw SharingError.clipboardChanged }
            if matches && comparisonCount == pasteboard.changeCount() {
                if repeatedManualEvent { return Result(effect: .duplicate) }
                recordApplied(source, value: value)
                if let revision = value.revision { matched?(revision) }
                await acknowledge(source, outcome: .applied)
                return Result(effect: .matched, draft: value.text)
            }
        }
        try source.validate()
        try Task.checkCancellation()
        guard request.prepareToWrite() else { return Result(effect: .rejectedWrite) }
        guard
            await pasteboard.write(
                value.text, value.sensitive, request,
                {
                    request.isCurrent && (try? source.validate()) != nil && !Task.isCancelled
                        && (mode == .manual
                            || self.ledger.receipt(device: source.device, revision: value.revision) == nil)
                })
        else { return Result(effect: .rejectedWrite) }
        applied?(value.revision)
        recordApplied(source, value: value)
        baselineCompleted = true
        let acknowledgement = Task { await self.acknowledge(source, outcome: .applied) }
        if mode == .manual || !source.deferredAcknowledgement { await acknowledgement.value }
        return Result(effect: .written, draft: value.sensitive ? nil : value.text)
    }
    private func recordApplied(_ source: Read, value: Value) {
        ledger.record(device: source.device, revision: value.revision, receipt: .applied)
        if appliedTokens.count >= 128 && appliedTokens[source.device] == nil { appliedTokens.removeAll() }
        appliedTokens[source.device] = value.token
    }
    private func acknowledge(_ source: Read, outcome: V2ClipboardOutcome) async {
        guard (try? source.validate()) != nil else { return }
        await source.acknowledge(outcome)
    }
}
