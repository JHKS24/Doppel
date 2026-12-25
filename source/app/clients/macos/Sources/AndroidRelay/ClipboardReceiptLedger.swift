import Foundation

@MainActor final class ClipboardReceiptLedger {
    static let shared = ClipboardReceiptLedger()
    enum Receipt { case baseline, applied, obsolete }
    private struct DeviceReceipts {
        var values: [Int64: Receipt] = [:]
        var order: [Int64] = []
    }
    private var entries: [String: DeviceReceipts] = [:]
    private var observedPasteboardCount: Int?
    private var latestLocalCopyMilliseconds: Int64?

    func observeLocalChange(changeCount: Int, at: Date = Date()) {
        defer { observedPasteboardCount = changeCount }
        guard let previous = observedPasteboardCount, previous != changeCount else { return }
        latestLocalCopyMilliseconds = Int64(at.timeIntervalSince1970 * 1_000)
    }
    func recordExternalChange(changeCount: Int) { observedPasteboardCount = changeCount }
    func shouldApplyIncoming(createdAtMacMilliseconds: Int64?) -> Bool {
        guard let createdAtMacMilliseconds, let latestLocalCopyMilliseconds else { return true }
        return createdAtMacMilliseconds >= latestLocalCopyMilliseconds
    }
    func receipt(device: String, revision: Int64?) -> Receipt? {
        guard let revision else { return nil }
        return entries[device]?.values[revision]
    }
    func record(device: String, revision: Int64?, receipt: Receipt) {
        guard let revision else { return }
        if entries.count >= 128 && entries[device] == nil { entries.removeAll() }
        var recent = entries[device] ?? DeviceReceipts()
        if recent.values[revision] == nil { recent.order.append(revision) }
        recent.values[revision] = receipt
        if recent.order.count > 128 { recent.values.removeValue(forKey: recent.order.removeFirst()) }
        entries[device] = recent
    }
}
