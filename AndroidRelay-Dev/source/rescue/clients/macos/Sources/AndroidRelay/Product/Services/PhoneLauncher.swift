import AndroidRelayCore
import AppKit
import Foundation

@MainActor enum PhoneLauncher {
    enum HandoffResult { case opened, invalidRoute, parentUnavailable, openFailed }
    static func forward(_ url: URL, helperBundle: URL = Bundle.main.bundleURL) async -> HandoffResult {
        guard let route = PhoneHelperHandoff.parentURL(for: url) else { return .invalidRoute }
        guard let parent = PhoneHelperHandoff.parentBundle(of: helperBundle) else { return .parentUnavailable }
        do {
            _ = try await NSWorkspace.shared.open(
                [route], withApplicationAt: parent, configuration: NSWorkspace.OpenConfiguration())
            return .opened
        } catch { return .openFailed }
    }
    static func open(root: ProductRoot, quick: Bool = false) {
        if root.isPhone { return }
        if quick {
            root.quickAction?()
        } else {
            root.presentPhoneWindow()
        }
    }
    static func openParent(settings: Bool) {
        openParent(settings: settings ? SettingsDestination.general : nil)
    }
    static func openParent(settings destination: SettingsDestination?) {
        let bundle = Bundle.main.bundleURL
        let parent = bundle.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        guard parent.pathExtension == "app" else { return }
        NSWorkspace.shared.openApplication(at: parent, configuration: NSWorkspace.OpenConfiguration()) {
            _, _ in
            if let destination,
                let url = URL(string: "\(RelayIdentity.current.appURLScheme)://settings/" + destination.rawValue)
            {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
