import Foundation

public extension Array where Element: Identifiable {
  func uniqueIdentities() -> [Element] {
    var seen = Set<Element.ID>()
    return filter { seen.insert($0.id).inserted }
  }
}
