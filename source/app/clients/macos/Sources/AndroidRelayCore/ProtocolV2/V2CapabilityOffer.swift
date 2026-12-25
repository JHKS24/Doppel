import Foundation

public struct V2CapabilityOffer: Sendable {
    public static let marker = "capabilityExtensionsV1"
    public static let extensionOnly: Set<String> = [
        PhoneNumberIdentityContract.capability, V2Capabilities.trafficEpoch, "macTrackpadV1", "retainedSelfUpdateV2",
        "notificationRetentionV1", "macMediaV1", MacControlV2Adapter.systemMediaCapability,
        MacControlV2Adapter.mediaArtworkCapability,
        "helperSyncV1", "helperSyncV1Minor1", "helperSyncV1Minor2", "helperSyncV1Minor3",
        GoogleScreenMediaSignal.bitrateCapability,
        "independentVideoV1", RawVideoBuffer.resumeCapability, InputCoordinateTrace.capability,
        ScreenVideoSuspension.capability, ScreenVideoSuspension.ownerCapability, "macNotificationsV1",
        MacControlV2Adapter.doppCapability, MacControlV2Adapter.featureEnableCapability, "reverseScreenV1",
        "reverseScreenInputV1", "reverseScreenTextV1", "phoneMediaRangesV1", "galaxyWebcamV1",
        PhoneControlContract.capability, PhoneADBUserEnable.capability, PhoneConnectionDebugging.capability,
        PhoneWirelessAdbRestoreConsent.capability, RelayNativeReadySignal.capability,
        PermissionRequestContract.capability, V2Capabilities.macPermissionState,
        MacControlV2Adapter.quickControlsCapability, DoppPhoneContract.capability, ClipboardHistoryContract.capability,
        V2Capabilities.guardReasons, V2Capabilities.relayControlSocket, V2Capabilities.reliableVideoLane,
        V2Capabilities.readDelta, V2Capabilities.refusalNames, MacFindContract.capability,
    ]
    public let base: [String]
    public let extended: [String]

    public init(_ capabilities: [String]) throws {
        try v2Require(capabilities == capabilities.sorted() && Set(capabilities).count == capabilities.count)
        try v2Require(!capabilities.contains(Self.marker))
        base = (capabilities.filter { !Self.extensionOnly.contains($0) } + [Self.marker]).sorted()
        extended = capabilities.filter { Self.extensionOnly.contains($0) }
    }
}
