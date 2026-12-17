import AndroidRelayCore
import AppKit
import SwiftUI

@MainActor public final class AppLocalization {
    public static let shared = AppLocalization(
        defaults: UserDefaults(suiteName: AppLanguagePreference.suiteName)!,
        processDefaults: .standard,
        notifications: .default()
    )

    private let defaults: UserDefaults
    private let processDefaults: UserDefaults?
    private let state: AppLanguageState
    private let notifications: DistributedNotificationCenter?
    private var observer: NSObjectProtocol?

    init(
        defaults: UserDefaults,
        processDefaults: UserDefaults?,
        state: AppLanguageState = .shared,
        notifications: DistributedNotificationCenter?
    ) {
        self.defaults = defaults
        self.processDefaults = processDefaults
        self.state = state
        self.notifications = notifications
    }

    public var language: AppLanguage { state.language }

    public func start() {
        reload()
        guard observer == nil, let notifications else { return }
        observer = notifications.addObserver(
            forName: AppLanguagePreference.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    public func select(_ language: AppLanguage) {
        AppLanguagePreference.save(language, to: defaults)
        apply(language)
        notifications?.postNotificationName(
            AppLanguagePreference.changedNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }

    func reload() {
        apply(AppLanguagePreference.load(from: defaults))
    }

    private func apply(_ language: AppLanguage) {
        state.language = language
        if processDefaults?.stringArray(forKey: "AppleLanguages") != [language.rawValue] {
            processDefaults?.set([language.rawValue], forKey: "AppleLanguages")
        }
    }
}

private struct ProductLocalizationRoot<Content: View>: View {
    let content: Content

    var body: some View {
        content.environment(\.locale, L10n.language.locale)
    }
}

extension View {
    public func productLocalization() -> some View { ProductLocalizationRoot(content: self) }
}
