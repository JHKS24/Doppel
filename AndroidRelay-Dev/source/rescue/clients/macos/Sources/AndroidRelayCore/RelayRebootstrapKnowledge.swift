import Foundation

public enum RelayRebootstrapKnowledge {
    private static func key(_ pairingID: String) -> String? {
        guard let id = UUID(uuidString: pairingID) else { return nil }
        return "relay.rebootstrapV1.supported." + id.uuidString.lowercased()
    }
    public static func supports(pairingID: String, defaults: UserDefaults = .standard) -> Bool {
        guard let key = key(pairingID) else { return false }
        return defaults.bool(forKey: key)
    }
    public static func record(supported: Bool, pairingID: String, defaults: UserDefaults = .standard) {
        guard let key = key(pairingID), (defaults.object(forKey: key) as? Bool) != supported else { return }
        defaults.set(supported, forKey: key)
    }
}
