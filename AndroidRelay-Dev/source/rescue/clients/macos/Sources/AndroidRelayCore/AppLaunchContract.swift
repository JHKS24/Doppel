import Foundation

public enum AppLaunchContract {
    public static let applicationBundleIdentifier = "local.androidrelay.app" + RelayIdentity.current.suffix
    public static let loginItemBundleName = "Doppel Background Sync.app"
    public static let loginItemExecutable = "AndroidRelayLoginItem"
    public static let backgroundSyncArgument = "--background-notification-sync"
    public static let loginItemBundleIdentifier = "local.androidrelay.login-item" + RelayIdentity.current.suffix
    public static let launchAgentLabel = "local.androidrelay.background-sync" + RelayIdentity.current.suffix
    public static let superviseArgument = "--supervise-parent"
    public static func loginItemURL(in application: URL) -> URL {
        application.appending(path: "Contents/Library/LoginItems").appending(path: loginItemBundleName)
    }
    public static func parentApplicationURL(for helper: URL) -> URL? {
        var parent = helper
        for _ in 0..<4 { parent.deleteLastPathComponent() }
        guard parent.pathExtension == "app", loginItemURL(in: parent).standardizedFileURL == helper.standardizedFileURL
        else { return nil }
        return parent
    }
    public static func isBackground(_ arguments: [String]) -> Bool {
        arguments.contains(backgroundSyncArgument)
    }
}
