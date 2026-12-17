import AndroidRelayCore

enum MirrorTransportWarning: Equatable {
    case legacyWiFiADB
    static func forDevice(_ device: AndroidDevice?, appOwnedLANBridge: Bool = false, verifiedTLSRoute: Bool = false)
        -> Self?
    {
        guard let device, device.transport == .network,
            !device.serial.hasSuffix("._adb-tls-connect._tcp"), !verifiedTLSRoute
        else { return nil }
        if ScreenStreamRecovery.requiresStream(serial: device.serial), !appOwnedLANBridge { return nil }
        return .legacyWiFiADB
    }
}
