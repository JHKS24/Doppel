import AndroidRelayCore
import Foundation

struct NotificationAutoDismissRule: Codable, Equatable, Identifiable {
    var id = UUID()
    var keyword: String
    var packageName: String?
    var isEnabled = true
    var isValid: Bool {
        let count = keyword.trimmingCharacters(in: .whitespacesAndNewlines).count
        return (2...200).contains(count) && keyword.utf8.count <= 1_024
            && (packageName.map(AndroidPackageName.isNotificationSource) ?? true)
    }
}
enum NotificationAutoDismissPolicy {
    static func matches(
        _ rule: NotificationAutoDismissRule, _ item: AndroidNotificationSnapshot,
        preview: NotificationPreviewPolicy = .showContent
    ) -> Bool {
        guard rule.isEnabled, rule.isValid, item.isDismissible, !item.isContinuousStatus,
            !NotificationListSnapshot.isRetainedStatus(item),
            item.packageName != RelayIdentity.current.companionPackage,
            NotificationRoute.resolve(item) != .calls,
            rule.packageName == nil || rule.packageName == item.packageName
        else { return false }
        let keyword = rule.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleOnly =
            item.fieldsV2?.visibility == .secret
            || (item.fieldsV2?.visibility != .public
                && item.fieldsV2?.publicVersion != nil && !item.permitsFullContentPreview(preview))
        return item.title.localizedCaseInsensitiveContains(keyword)
            || (!titleOnly && item.body.localizedCaseInsensitiveContains(keyword))
    }
}
struct NotificationAutoDismissStore {
    let defaults: UserDefaults
    private let key = "notification-auto-dismiss-rules.v1"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func load() -> [NotificationAutoDismissRule] {
        guard let data = defaults.data(forKey: key), data.count <= 262_144,
            let rules = try? JSONDecoder().decode([NotificationAutoDismissRule].self, from: data)
        else { return [] }
        var seen = Set<UUID>()
        return Array(rules.filter { $0.isValid && seen.insert($0.id).inserted }.prefix(100))
    }
    private let countKey = "notification-auto-dismiss-count.v1"
    func count(on day: Date) -> Int {
        guard let saved = defaults.dictionary(forKey: countKey), saved["day"] as? Date == day else { return 0 }
        return saved["count"] as? Int ?? 0
    }
    func saveCount(_ count: Int, on day: Date) {
        defaults.set(["day": day, "count": count] as [String: Any], forKey: countKey)
    }
    func save(_ rules: [NotificationAutoDismissRule]) {
        guard rules.count <= 100, let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: key)
    }
}
