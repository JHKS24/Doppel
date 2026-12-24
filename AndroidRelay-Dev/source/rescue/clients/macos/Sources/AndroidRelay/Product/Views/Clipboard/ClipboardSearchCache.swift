import Foundation

@MainActor
final class ClipboardSearchCache {
    struct Key: Hashable, Sendable {
        let query: String
        let filter: ClipboardHistoryFilter
        let locale: String

        init(query: String, filter: ClipboardHistoryFilter, locale: String = Locale.current.identifier) {
            self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            self.filter = filter
            self.locale = locale
        }
    }
    private var entries: [Key: [ClipboardHistoryItem]] = [:]
    private var recency: [Key] = []
    private(set) var retainedItemCount = 0
    var count: Int { entries.count }

    func value(for key: Key) -> [ClipboardHistoryItem]? {
        guard let value = entries[key] else { return nil }
        touch(key)
        return value
    }

    func insert(_ value: [ClipboardHistoryItem], for key: Key) {
        guard value.count <= ClipboardTuning.searchCacheItemBudget else { return }
        if let old = entries.updateValue(value, forKey: key) { retainedItemCount -= old.count }
        retainedItemCount += value.count
        touch(key)
        while entries.count > ClipboardTuning.searchCacheEntries
            || retainedItemCount > ClipboardTuning.searchCacheItemBudget
        {
            let oldest = recency.removeFirst()
            retainedItemCount -= entries.removeValue(forKey: oldest)?.count ?? 0
        }
    }

    func removeAll() {
        entries.removeAll()
        recency.removeAll()
        retainedItemCount = 0
    }

    private func touch(_ key: Key) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }
}
