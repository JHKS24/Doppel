import Foundation

public enum MacPairingIdentity {
    private static let lock = NSLock()
    private static let key = "AndroidRelay.macPairingIdentity"

    public static func identifier(defaults: UserDefaults = .standard) -> String {
        lock.withLock {
            if let stored = defaults.string(forKey: key), let uuid = UUID(uuidString: stored) {
                return uuid.uuidString.lowercased()
            }
            let created = UUID().uuidString.lowercased()
            defaults.set(created, forKey: key)
            return created
        }
    }

    public static var name: String {
        friendlyName(localizedName: Host.current().localizedName, hostName: ProcessInfo.processInfo.hostName)
    }

    public static func friendlyName(localizedName: String?, hostName: String) -> String {
        let candidate = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = candidate.flatMap { $0.isEmpty ? nil : $0 } ?? (fallback.isEmpty ? "Mac" : fallback)
        var result = ""
        for character in value {
            guard result.utf8.count + String(character).utf8.count <= 256 else { break }
            result.append(character)
        }
        return result.isEmpty ? "Mac" : result
    }
}
