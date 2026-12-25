import Foundation

struct MacNotificationServices: Sendable {
    let grants: MacNotificationGrantStore
    let controller: MacNotificationController
    let bannerSource: MacBannerNotificationSource
    init(
        consentStore: MacApplicationConsentStore = .init(),
        currentConnection: @escaping @Sendable (String) -> String? = { _ in nil },
        source: any MacNotificationSourceReading = OwnAppMacNotificationSource(),
        bannerSource: MacBannerNotificationSource = MacBannerNotificationSource(),
        unlocked: @escaping @Sendable () -> Bool = NotificationActionAuthorization.isUnlocked
    ) {
        let grants = MacNotificationGrantStore(consentStore: consentStore, currentConnection: currentConnection)
        self.grants = grants
        self.bannerSource = bannerSource
        controller = .init(
            grants: grants, source: CombinedMacNotificationSource(own: source, banners: bannerSource),
            unlocked: unlocked)
    }
}
