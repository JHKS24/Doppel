import AndroidRelayCore
import Foundation

struct AppSearchIndex: Sendable {
    private struct Entry: Sendable {
        let app: AndroidApplication
        let name: String
    }
    private let entries: [Entry]
    let byPackage: [String: AndroidApplication]
    let locale: Locale

    init(_ applications: [AndroidApplication] = [], locale: Locale = L10n.language.locale) {
        self.locale = locale
        var seen = Set<String>()
        let unique = applications.filter { seen.insert($0.packageName).inserted }
        entries = unique.map { Entry(app: $0, name: Self.normalize($0.name, locale: locale)) }
        byPackage = Dictionary(uniqueKeysWithValues: unique.map { ($0.packageName, $0) })
    }

    func matching(_ query: String, favorites: Set<String>, favoritesOnly: Bool) -> [AndroidApplication] {
        let query = Self.normalize(query.trimmingCharacters(in: .whitespacesAndNewlines), locale: locale)
        return entries.compactMap { entry in
            guard !favoritesOnly || favorites.contains(entry.app.packageName),
                query.isEmpty || entry.name.contains(query)
            else { return nil }
            return entry.app
        }
    }

    static func normalize(_ value: String, locale: Locale) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            .precomposedStringWithCanonicalMapping
    }
}

struct AppListProjection: Equatable {
    let items: [AndroidApplication]
    let recent: [AndroidApplication]
    let positions: [String: Int]

    init(items: [AndroidApplication] = [], recentPackages: [String] = []) {
        self.items = items
        let positions = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
        self.positions = positions
        recent = recentPackages.compactMap { positions[$0].map { items[$0] } }
    }

    func app(_ id: String?) -> AndroidApplication? {
        guard let id, let position = positions[id] else { return nil }
        return items[position]
    }

    func move(_ selection: String?, direction: AppGridDirection, columns: Int) -> String? {
        guard !items.isEmpty else { return nil }
        guard let selection, let position = positions[selection] else { return items.first?.id }
        let width = max(1, columns)
        if direction == .up && position < width { return selection }
        if direction == .down && position / width == (items.count - 1) / width { return selection }
        let step =
            switch direction {
            case .left: -1
            case .right: 1
            case .up: -width
            case .down: width
            }
        return items[min(max(0, position + step), items.count - 1)].id
    }

    func moveRecent(_ selection: String?, direction: AppGridDirection) -> String? {
        guard direction != .down, let position = recent.firstIndex(where: { $0.id == selection }) else { return nil }
        let step = direction == .left ? -1 : direction == .right ? 1 : 0
        return recent[min(max(0, position + step), recent.count - 1)].id
    }
}

enum AppGridDirection { case left, right, up, down }
