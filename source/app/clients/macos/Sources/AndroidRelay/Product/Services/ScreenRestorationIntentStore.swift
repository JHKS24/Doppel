import AndroidRelayCore
import Foundation

@MainActor final class ScreenRestorationIntentStore {
    struct Scope: Codable, Equatable {
        let profileID: String
        let deviceID: String
        let pairingID: String

        init?(device: PairedDevice?) {
            guard let device, device.cleanupPending != true, let deviceID = device.deviceID,
                let credentials = try? RelayPairingCredentials(device: device, commitFloor: { _ in })
            else { return nil }
            profileID = device.id
            self.deviceID = deviceID
            pairingID = credentials.pairingID
        }
    }
    struct Application: Codable, Equatable {
        let package: String
        let name: String
    }
    struct Intent: Codable, Equatable {
        let scope: Scope
        let screen: Bool
        let applications: [Application]
    }
    private let defaults: UserDefaults
    private let key = "screen.restorationIntent.v1"
    init(defaults: UserDefaults = UserDefaults(suiteName: RelayIdentity.current.scoped("local.androidrelay.product"))!)
    {
        self.defaults = defaults
    }
    func save(scope: Scope, screen: Bool, applications: [Application]) {
        guard screen || !applications.isEmpty else {
            clear()
            return
        }
        let intent = Intent(
            scope: scope, screen: screen,
            applications: applications.filter { AndroidPackageName.isValid($0.package) }.sorted {
                $0.package < $1.package
            })
        defaults.set(try? JSONEncoder().encode(intent), forKey: key)
    }
    func load(scope: Scope?) -> Intent? {
        guard let data = defaults.data(forKey: key) else { return nil }
        guard let intent = try? JSONDecoder().decode(Intent.self, from: data), intent.scope == scope,
            intent.applications.allSatisfy({ AndroidPackageName.isValid($0.package) })
        else {
            clear()
            return nil
        }
        return intent
    }
    func clear() { defaults.removeObject(forKey: key) }
}
