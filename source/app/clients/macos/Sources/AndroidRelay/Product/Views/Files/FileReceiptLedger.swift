import AndroidRelayCore
import Foundation

struct FileReceiptKey: Hashable, Sendable {
    let deviceID: String
    let itemID: String
}

@MainActor final class FileReceiptLedger: ObservableObject {
    struct Entry: Equatable {
        let revision: String?
        let state: ReceivedFileReceiptState
    }
    @Published private(set) var entries: [FileReceiptKey: Entry] = [:]
    private var records: [FileReceiptKey: UInt64] = [:]
    private var nextRecord: UInt64 = 0
    func record(_ key: FileReceiptKey) -> UInt64 { records[key] ?? 0 }
    private func newRecord(_ key: FileReceiptKey) {
        nextRecord &+= 1
        records[key] = nextRecord
    }
    func applyHydrated(_ values: [FileReceiptKey: Entry], replacing keys: Set<FileReceiptKey>) {
        entries = entries.filter { !keys.contains($0.key) }.merging(values) { _, next in next }
    }
    func awaitRecording(_ key: FileReceiptKey) async { await recording[key]?.value }
    private let store: ReceivedFileReceiptStore?
    private var recording: [FileReceiptKey: Task<Void, Never>] = [:]

    init(root: URL? = FileReceiptLedger.applicationRoot) { store = root.map { ReceivedFileReceiptStore(root: $0) } }

    static var applicationRoot: URL? {
        ReceivedFileReceiptStore.applicationRoot
    }

    func recorded(_ key: FileReceiptKey, revision: String?, sha256: String?, url: URL) {
        entries[key] = Entry(revision: revision, state: .available(url))
        newRecord(key)
        guard let store, let revision, !revision.isEmpty, let sha256 else { return }
        let previous = recording[key]
        let number = record(key)
        recording[key] = Task {
            await previous?.value
            try? await store.record(
                deviceID: key.deviceID, itemID: key.itemID, revision: revision, sha256: sha256, url: url)
            if number == record(key) { recording[key] = nil }
        }
    }

    func sessionURL(_ key: FileReceiptKey) -> URL? {
        if case .available(let url)? = entries[key]?.state { return url }
        return nil
    }

    func badgeURL(_ key: FileReceiptKey, revision: String) -> URL? {
        guard let entry = entries[key], entry.revision == revision, case .available(let url) = entry.state,
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    func known(_ key: FileReceiptKey, revision: String) -> ReceivedFileReceiptState? {
        guard let entry = entries[key], entry.revision == revision else { return nil }
        return entry.state
    }

    func verify(_ key: FileReceiptKey, revision: String) async -> ReceivedFileReceiptState {
        guard let store else { return known(key, revision: revision) ?? .absent }
        let previous = record(key)
        await recording[key]?.value
        guard let state = try? await store.lookup(deviceID: key.deviceID, itemID: key.itemID, revision: revision),
            !Task.isCancelled
        else { return .absent }
        guard previous == record(key) else { return known(key, revision: revision) ?? .absent }
        entries[key] = Entry(revision: revision, state: state)
        newRecord(key)
        return state
    }

    static func problem(_ state: ReceivedFileReceiptState) -> String? {
        switch state {
        case .missing: L10n.render("저장된 파일 없음")
        case .stale: L10n.render("파일이 변경됐어요")
        case .absent, .available: nil
        }
    }
}
