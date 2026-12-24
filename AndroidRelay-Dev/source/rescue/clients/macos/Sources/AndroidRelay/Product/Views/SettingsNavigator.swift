import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

enum SettingsDestination: String, CaseIterable, Sendable {
    case general, connection, features, notifications, screen, calls, clipboard, files, storage, privacy, help
    case updates
    case guides
    case internetQuality

    var location: SettingsLocation {
        switch self {
        case .general: SettingsLocation(page: .general)
        case .connection: SettingsLocation(page: .connection)
        case .features: SettingsLocation(page: .features)
        case .notifications: SettingsLocation(page: .notifications)
        case .screen: SettingsLocation(page: .screen)
        case .calls: SettingsLocation(page: .calls)
        case .clipboard: SettingsLocation(page: .clipboard)
        case .files: SettingsLocation(page: .files)
        case .storage: SettingsLocation(page: .storage)
        case .privacy, .help: SettingsLocation(page: .privacyHelp)
        case .updates: SettingsLocation(page: .general, itemID: "updates")
        case .guides: SettingsLocation(page: .general, itemID: "guides")
        case .internetQuality: SettingsLocation(page: .screen, itemID: "internet-profile")
        }
    }

    static func page(named name: String) -> Self? {
        switch name.lowercased() {
        case "general", "일반": .general
        case "connection", "devices", "연결", "기기와 연결": .connection
        case "features", "permissions", "기능", "기능과 권한": .features
        case "notifications", "알림": .notifications
        case "screen", "화면": .screen
        case "screenandcalls", "screen-and-calls", "화면과 통화": .screen
        case "calls", "통화": .calls
        case "clipboard", "클립보드": .clipboard
        case "files", "photos", "사진과 파일": .files
        case "storage", "performance", "저장 공간", "성능", "저장 공간과 성능": .storage
        case "privacy", "security", "보안", "개인정보 보호", "개인정보와 문제 해결": .privacy
        case "help", "troubleshooting", "문제 해결": .help
        case "updates", "업데이트": .updates
        case "guides", "안내": .guides
        case "internetquality", "internet-quality", "인터넷 화질": .internetQuality
        default: nil
        }
    }

    static func parse(_ url: URL) -> Self? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == RelayIdentity.current.appURLScheme, parts.host?.lowercased() == "settings",
            parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil
        else { return nil }
        let path = parts.path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.path.isEmpty || parts.path == "/" {
            let pages = (parts.queryItems ?? []).filter { $0.name == "page" }
            guard pages.count <= 1 else { return nil }
            return pages.first.map { page(named: $0.value ?? "") } ?? .general
        }
        guard path.count == 2 || (path.count == 3 && path.last == ""), path.first == "",
            !(parts.queryItems ?? []).contains(where: { $0.name == "page" })
        else { return nil }
        return page(named: String(path[1]))
    }
}

struct SettingsLocation: Equatable, Sendable {
    var page: SettingsPage
    var itemID: String? = nil
}

@MainActor final class SettingsSelectionState: ObservableObject {
    static let shared = SettingsSelectionState()
    static let storageKey = "ui.settings.page"
    static let entryKey = "ui.settings.entry"
    private let defaults: UserDefaults
    @Published private(set) var location: SettingsLocation
    @Published private(set) var externalRequestID = UUID()
    @Published private(set) var selectionID = UUID()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let page = defaults.string(forKey: Self.storageKey).flatMap(SettingsPage.restoring) ?? SettingsPage.start
        let entry = defaults.string(forKey: Self.entryKey).flatMap(V4SettingsEntry.init(rawValue:))?.location
        location = entry.flatMap { $0.page == page ? $0 : nil } ?? SettingsLocation(page: page)
    }

    func select(_ location: SettingsLocation) {
        self.location = location
        selectionID = UUID()
        defaults.set(location.page.rawValue, forKey: Self.storageKey)
        defaults.set(V4SettingsEntry.selected(location, preferAppearance: false).rawValue, forKey: Self.entryKey)
    }

    private var openedID: UUID?
    func opensWindow() -> Bool {
        defer { openedID = selectionID }
        return openedID != selectionID
    }

    func navigate(to destination: SettingsDestination) { navigate(to: destination.location) }

    func consumeItem(of request: UUID) {
        guard request == selectionID, location.itemID != nil else { return }
        location = SettingsLocation(page: location.page)
    }

    func navigate(to location: SettingsLocation) {
        select(location)
        externalRequestID = UUID()
    }
}

@MainActor enum SettingsNavigator {
    private static var openWindow: (() -> Void)?
    private static var pendingOpen = false

    static func activateForNavigation(
        environment: [String: String] = ProcessInfo.processInfo.environment, activation: () -> Void
    ) {
        guard UserWindowActivation.allowed(environment) else { return }
        activation()
    }

    static func open(_ destination: SettingsDestination, inParent: Bool = false) {
        if inParent {
            PhoneLauncher.openParent(settings: destination)
            return
        }
        open(location: destination.location)
    }

    static func open(feature: ProductFeature) { open(location: V4SettingsEntry.featureLocation(feature)) }

    static func open(location: SettingsLocation) {
        SettingsSelectionState.shared.navigate(to: location)
        activateForNavigation { NSApp.activate(ignoringOtherApps: true) }
        if let openWindow {
            openWindow()
        } else {
            pendingOpen = true
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    static func settingsWindowShown() { pendingOpen = false }

    @discardableResult static func handle(_ url: URL) -> Bool {
        guard let destination = SettingsDestination.parse(url) else { return false }
        open(destination)
        return true
    }

    static func register(_ action: @escaping () -> Void) {
        openWindow = action
        if pendingOpen {
            pendingOpen = false
            action()
        }
    }
}

public struct SettingsNavigationRegistration: View {
    @Environment(\.openSettings) private var openSettings
    public init() {}
    public var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear { SettingsNavigator.register { openSettings() } }
            .accessibilityHidden(true)
    }
}
