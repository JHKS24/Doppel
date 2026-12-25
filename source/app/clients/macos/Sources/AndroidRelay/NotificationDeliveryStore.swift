import AndroidRelayCore
import Foundation

struct NotificationDeliveryStore {
    private let defaults: UserDefaults
    private let key = "mac-notification-muted-packages-v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var defaultPreviewPolicy: NotificationPreviewPolicy {
        defaults.string(forKey: "notification-preview-default.v1")
            .flatMap(NotificationPreviewPolicy.init(rawValue:)) ?? .showContent
    }
    func setDefaultPreviewPolicy(_ policy: NotificationPreviewPolicy) {
        defaults.set(policy.rawValue, forKey: "notification-preview-default.v1")
    }
    func savedPreviewPolicy(_ package: String) -> NotificationPreviewPolicy? {
        (defaults.dictionary(forKey: "notification-preview-policy.v1")?[package] as? String)
            .flatMap(NotificationPreviewPolicy.init(rawValue:))
    }
    func previewPolicy(_ package: String) -> NotificationPreviewPolicy {
        savedPreviewPolicy(package) ?? defaultPreviewPolicy
    }
    func setPreviewPolicy(_ policy: NotificationPreviewPolicy?, package: String) {
        guard AndroidPackageName.isNotificationSource(package) else { return }
        var values = defaults.dictionary(forKey: "notification-preview-policy.v1") ?? [:]
        values[package] = policy?.rawValue
        defaults.set(values, forKey: "notification-preview-policy.v1")
    }

    var previewFingerprint: String {
        let apps = (defaults.dictionary(forKey: "notification-preview-policy.v1") ?? [:]).compactMapValues {
            $0 as? String
        }
        .sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator: ",")
        return defaultPreviewPolicy.rawValue + "|" + apps
    }

    func load() -> NotificationDeliveryPolicy {
        NotificationDeliveryPolicy(mutedPackageNames: defaults.stringArray(forKey: key) ?? [])
    }

    func save(_ policy: NotificationDeliveryPolicy) {
        defaults.set(policy.mutedPackageNames.sorted(), forKey: key)
    }
}
