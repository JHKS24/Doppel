import AndroidRelayCore
import Combine
import Foundation

@MainActor final class FileReceiptHydration: ObservableObject {
    enum Failure: Equatable { case storage }
    @Published private(set) var failures: [FileReceiptKey: Failure] = [:]
    private let store: ReceivedFileReceiptStore
    private var generation = UUID()
    init(store: ReceivedFileReceiptStore) { self.store = store }
    func invalidate() {
        generation = UUID()
        failures = [:]
    }

    func load(
        _ items: [ProductRecentItem], kind: ProductRecentKind, device: String,
        ledger: FileReceiptLedger, isCurrent: () -> Bool = { true }
    ) async {
        let token = generation
        var entries: [FileReceiptKey: FileReceiptLedger.Entry] = [:]
        var attempted = Set<FileReceiptKey>()
        var errors: [FileReceiptKey: Failure] = [:]
        var observed: [FileReceiptKey: FileReceiptLedger.Entry] = [:]
        var records: [FileReceiptKey: UInt64] = [:]
        for item in items where !item.isDirectory {
            let key = FileReceiptKey(deviceID: device, itemID: kind.rawValue + ":" + item.id)
            let revision = ProductRoot.fileRevision(item)
            attempted.insert(key)
            await ledger.awaitRecording(key)
            guard token == generation, !Task.isCancelled, isCurrent() else { return }
            observed[key] = ledger.entries[key]
            records[key] = ledger.record(key)
            do {
                let state = try await store.lookup(deviceID: device, itemID: key.itemID, revision: revision)
                if state != .absent { entries[key] = .init(revision: revision, state: state) }
            } catch { errors[key] = .storage }
            guard token == generation, !Task.isCancelled, isCurrent() else { return }
        }
        guard token == generation, isCurrent() else { return }
        let unchanged = Set(attempted.filter { ledger.entries[$0] == observed[$0] && ledger.record($0) == records[$0] })
        failures = failures.filter { !attempted.contains($0.key) }.merging(errors.filter { unchanged.contains($0.key) })
        { _, next in next }
        ledger.applyHydrated(entries.filter { unchanged.contains($0.key) }, replacing: unchanged)
    }
}
