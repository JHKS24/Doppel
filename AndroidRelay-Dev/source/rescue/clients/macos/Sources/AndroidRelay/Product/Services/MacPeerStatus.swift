import AndroidRelayCore
import Foundation
import IOKit.ps

enum MacBatteryStatus: Equatable {
    case available(percent: Int, charging: Bool, externalPower: Bool)
    case notPresent
    case unavailable

    static func read() -> MacBatteryStatus {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return .unavailable }
        let descriptions = sources.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return parse(descriptions)
    }

    static func parse(_ sources: [[String: Any]]) -> MacBatteryStatus {
        guard let battery = sources.first(where: { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType })
        else { return .notPresent }
        guard battery[kIOPSIsPresentKey] as? Bool != false,
            let current = battery[kIOPSCurrentCapacityKey] as? NSNumber,
            let maximum = battery[kIOPSMaxCapacityKey] as? NSNumber,
            maximum.doubleValue > 0, current.doubleValue >= 0,
            current.doubleValue <= maximum.doubleValue
        else { return .unavailable }
        let percent = Int((current.doubleValue / maximum.doubleValue * 100).rounded())
        return .available(
            percent: percent,
            charging: battery[kIOPSIsChargingKey] as? Bool == true,
            externalPower: battery[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
}

enum MacPeerStatus {
    private static let helperLock = NSLock()
    nonisolated(unsafe) private static var helperDirty: String?
    @discardableResult static func setHelperDirty(_ value: String) -> Bool {
        helperLock.withLock {
            if helperDirty == value { return false }
            helperDirty = value
            return true
        }
    }

    nonisolated(unsafe) private static var helperCredentials: String?
    @discardableResult static func setHelperCredentials(_ value: HelperJSON) -> Bool {
        guard let encoded = try? value.text() else { return false }
        return helperLock.withLock {
            if helperCredentials == encoded { return false }
            helperCredentials = encoded
            return true
        }
    }
    nonisolated(unsafe) private static var helperInstallationID: String?
    static func setHelperInstallationID(_ value: String) { helperLock.withLock { helperInstallationID = value } }

    static func parameters(revision: String? = nil, battery: MacBatteryStatus? = nil, authenticatedV2: Bool = false)
        -> [String: String]
    {
        var values = ["macName": MacPairingIdentity.name]
        if authenticatedV2 {
            helperLock.withLock {
                values["helperDirty"] = helperDirty
                values["helperInstallationID"] = helperInstallationID
                values["helperCredentials"] = helperCredentials
            }
        }
        let activity = RelayResourceContext.shared.activity
        values["macActive"] = String(activity.macActive)
        values["mirrorOpen"] = String(activity.mirrorOpen)
        values["macLowPower"] = String(activity.lowPower)
        if let revision { values["revision"] = revision }
        values["refreshStatus"] = String(battery != nil)
        guard let battery else { return values }
        switch battery {
        case .available(let percent, let charging, let externalPower):
            values["macBatteryStatus"] = "available"
            values["macBatteryPercent"] = String(percent)
            values["macIsCharging"] = String(charging)
            values["macOnExternalPower"] = String(externalPower)
        case .notPresent:
            values["macBatteryStatus"] = "notPresent"
        case .unavailable:
            values["macBatteryStatus"] = "unavailable"
        }
        return values
    }
}
