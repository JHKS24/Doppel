import Foundation

extension Array where Element: Identifiable {
    public func uniqueIdentities() -> [Element] {
        var seen = Set<Element.ID>()
        return filter { seen.insert($0.id).inserted }
    }
}
