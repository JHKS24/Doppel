public enum ChangedRows {
    public static func merged<Row: Identifiable>(_ old: [Row], changed: [Row], gone: [Row.ID]) -> [Row] {
        let known = Set(old.map(\.id))
        let removed = Set(gone)
        let updates = Dictionary(changed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return changed.filter { !known.contains($0.id) }
            + old.filter { !removed.contains($0.id) }.map { updates[$0.id] ?? $0 }
    }

    public static func between<Row: Identifiable & Equatable>(_ old: [Row], _ next: [Row]) -> (
        changed: [Row], gone: [Row.ID]
    )? {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(next.map(\.id))
        let changed = next.filter { before[$0.id] != $0 }
        let gone = old.map(\.id).filter { !ids.contains($0) }
        return merged(old, changed: changed, gone: gone) == next ? (changed, gone) : nil
    }
}
