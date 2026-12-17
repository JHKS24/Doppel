import AndroidRelayCore
import Foundation

@MainActor final class MirrorToolbarModel: ObservableObject {
    @Published private(set) var layout: MirrorToolbarLayout
    @Published private(set) var rejection: MirrorToolbarEditError?
    var onChange: (() -> Void)?
    private let store: MirrorToolbarStore

    init(store: MirrorToolbarStore) {
        self.store = store
        layout = store.load()
    }

    private func commit(_ next: MirrorToolbarLayout) {
        rejection = nil
        guard next != layout else { return }
        layout = next
        store.save(next)
        onChange?()
    }
    private func attempt(_ edit: () throws -> MirrorToolbarLayout) {
        do { commit(try edit()) } catch let error as MirrorToolbarEditError { rejection = error } catch {}
    }

    func add(_ item: MirrorToolbarItem, side: MirrorToolbarSide) { attempt { try layout.adding(item, side: side) } }
    func remove(_ item: MirrorToolbarItem) { attempt { try layout.removing(item) } }
    func move(_ item: MirrorToolbarItem, by step: Int) { commit(layout.moving(item, by: step)) }
    func swap(_ item: MirrorToolbarItem, with peer: MirrorToolbarItem) { commit(layout.swapping(item, with: peer)) }
    func place(_ item: MirrorToolbarItem, on side: MirrorToolbarSide) { commit(layout.placing(item, on: side)) }
    func reset() {
        store.reset()
        rejection = nil
        layout = .standard
        onChange?()
    }
    func receive(_ next: MirrorToolbarLayout) { commit(next) }
}
