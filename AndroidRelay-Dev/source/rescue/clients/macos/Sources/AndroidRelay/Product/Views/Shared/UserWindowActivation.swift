import Foundation

public enum UserWindowActivation {
    public static func allowed(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["ANDROID_RELAY_QUIET_WINDOWS"] != "1"
    }
}
