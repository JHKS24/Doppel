import AndroidRelayCore
import Foundation

final class FileSelectionOrder<ID: Hashable> {
    let ids: [ID]
    let positions: [ID: Int]
    init(_ ids: [ID]) {
        self.ids = ids
        positions = Dictionary(
            ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }
}

struct FileBrowserSnapshot<Item: Identifiable> {
    let items: [Item]
    let order: FileSelectionOrder<Item.ID>
    let byID: [Item.ID: Item]
    init(_ items: [Item]) {
        self.items = items
        order = FileSelectionOrder(items.map(\.id))
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    func dragged(_ item: Item, selection: Set<Item.ID>) -> [Item] {
        selection.contains(item.id) ? selected(selection) : [item]
    }
    func selected(_ ids: Set<Item.ID>) -> [Item] {
        ids.compactMap { byID[$0] }.sorted { order.positions[$0.id, default: 0] < order.positions[$1.id, default: 0] }
    }
}

@MainActor final class FileBrowserProjection<Item: Identifiable> {
    struct Key: Equatable {
        let revision: UInt64
        let scope: String
        let search: String
        let sort: String
        let descending: Bool
        let language: AppLanguage
    }
    private var key: Key?
    private var snapshot = FileBrowserSnapshot<Item>([])
    private(set) var rebuildCount = 0
    func value(key: Key, make: () -> [Item]) -> FileBrowserSnapshot<Item> {
        if self.key != key {
            snapshot = FileBrowserSnapshot(make())
            self.key = key
            rebuildCount += 1
        }
        return snapshot
    }
}
