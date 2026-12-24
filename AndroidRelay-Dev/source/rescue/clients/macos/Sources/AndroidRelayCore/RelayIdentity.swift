import Foundation
import Security

public enum RelayIdentity: Sendable {
    case real, clone
    #if ANDROID_RELAY_CLONE
        public static let current: Self = .clone
    #else
        public static let current: Self = .real
    #endif

    public var isClone: Bool { self == .clone }
    public var suffix: String { isClone ? ".clone" : "" }
    public var name: String { isClone ? "Doppel" : "Android Relay" }
    public var storageName: String { isClone ? "Android Relay Clone" : "Android Relay" }
    public func scoped(_ real: String) -> String { real + suffix }
    public var bundleIdentifier: String { scoped("local.androidrelay.app") }
    public var pairingKeychainService: String {
        isClone ? "local.androidrelay.mobile-relay.clone.20261016.morning" : "local.androidrelay.mobile-relay"
    }
    public var previousPairingKeychainServices: [String] {
        isClone ? ["local.androidrelay.mobile-relay.clone.20261016", "local.androidrelay.mobile-relay.clone"] : []
    }
    public func previousUnlockRecordingKeychainService(deviceID: String) -> String? {
        isClone ? bundleIdentifier + ".unlockMacro.login." + Data(deviceID.utf8).base64EncodedString() : nil
    }
    public func unlockRecordingKeychainService(deviceID: String) -> String {
        bundleIdentifier + ".unlockMacro.login." + (isClone ? "20261016." : "")
            + Data(deviceID.utf8).base64EncodedString()
    }
    public var companionPackage: String { scoped("local.androidrelay.companion") }
    public var authorityPrefix: String { isClone ? "local.androidrelay.clone" : "local.androidrelay" }
    public var discoveryType: String { isClone ? "_arclone._tcp." : "_androidrelay._tcp." }
    public var mirrorDirectoryTemplate: String { isClone ? "/tmp/ar-clone-mirror-XXXXXX" : "/tmp/ar-mirror-XXXXXX" }
    public var adbPort: UInt16 { 5037 }
    public var relayPort: UInt16 { isClone ? 8788 : 8787 }
    public var phoneURLScheme: String { isClone ? "androidrelay-clone-phone" : "androidrelay-phone" }
    public var appURLScheme: String { isClone ? "androidrelay-clone" : "androidrelay" }
    public func allowsSetupTransport(_ transport: DeviceTransport) -> Bool {
        transport == .usb || (isClone && transport == .emulator)
    }
    public func permitsEmulator(serial: String) -> Bool {
        guard isClone, serial.hasPrefix("emulator-"),
            let port = UInt16(serial.dropFirst("emulator-".count))
        else { return false }
        return port >= 1024 && port % 2 == 0
    }
    public var adbDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(storageName).appendingPathComponent("ADB", isDirectory: true)
    }
    public func companionComponent(_ suffix: String) -> String {
        companionPackage + "/" + (isClone ? "local.androidrelay.companion." : ".") + suffix
    }
    public func adbEnvironment(_ inherited: [String: String]) -> [String: String] {
        guard isClone else { return inherited }
        var result = inherited
        result.removeValue(forKey: "ADB_VENDOR_KEYS")
        result["ANDROID_ADB_SERVER_PORT"] = String(adbPort)
        result["ANDROID_ADB_SERVER_ADDRESS"] = "127.0.0.1"
        result["ADB_SERVER_SOCKET"] = "tcp:\(adbPort)"
        result["ANDROID_USER_HOME"] = adbDirectory.path
        result["HOME"] = adbDirectory.path
        result["ANDROID_ADB_LOG_PATH"] = adbDirectory.appendingPathComponent("adb.log").path
        result["ADB_MDNS_AUTO_CONNECT"] = "0"
        result["ADB_MDNS"] = "0"
        result["ADB_EMU"] = "0"
        result["ADB_LIBUSB"] = "1"
        result["ADB_USB"] = "1"
        return result
    }
    public var adbStartArguments: [String] {
        ["-P", String(adbPort), "start-server"]
    }
    public func prepareProcess(setKeychainInteractionAllowed: (Bool) -> OSStatus = { _ in errSecSuccess }) throws {
        guard isClone else { return }
        try prepareKeychainInteraction(setAllowed: setKeychainInteractionAllowed)
        try FileManager.default.createDirectory(
            at: adbDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        if Bundle.main.bundleIdentifier == bundleIdentifier {
            ADBLogRetention.shared.start(adbDirectory.appendingPathComponent("adb.log"))
        }
        unsetenv("ADB_VENDOR_KEYS")
        for (key, value) in adbEnvironment(ProcessInfo.processInfo.environment)
        where key.hasPrefix("ADB_") || key.hasPrefix("ANDROID_") {
            setenv(key, value, 1)
        }
    }

    func prepareKeychainInteraction(setAllowed: (Bool) -> OSStatus) throws {
        guard isClone else { return }
        let status = setAllowed(false)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
