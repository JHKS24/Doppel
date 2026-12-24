package local.androidrelay.companion.protocolv2

class V2CapabilityOffer(capabilities: List<String>) {
    val base: List<String>
    val extended: List<String>
    init {
        require(capabilities == capabilities.sorted() && capabilities.distinct().size == capabilities.size)
        require(MARKER !in capabilities)
        base = (capabilities.filterNot { it in extensionOnly } + MARKER).sorted()
        extended = capabilities.filter { it in extensionOnly }
    }
    companion object {
        const val MARKER = "capabilityExtensionsV1"
        val extensionOnly = setOf("phoneNumberIdentityV1", V2Capabilities.TRAFFIC_EPOCH, "macTrackpadV1", "retainedSelfUpdateV2", "notificationRetentionV1", "macMediaV1", "independentVideoV1",
            "helperSyncV1", "helperSyncV1Minor1", "helperSyncV1Minor2", "helperSyncV1Minor3",
            "macNotificationsV1", "doppChatV1", "phoneFeatureEnableV1", "reverseScreenV1",
            "reverseScreenInputV1", "reverseScreenTextV1", "phoneMediaRangesV1", "galaxyWebcamV1", "phoneControlV1", "adbUserEnableV1", "connectionDebuggingV1", "wirelessAdbRestoreConsentV1", "nativePeerReadyV1")
            .plus(local.androidrelay.companion.permissions.PermissionRequestContract.CAPABILITY)
            .plus(V2Capabilities.MAC_SYSTEM_MEDIA)
            .plus(V2Capabilities.MAC_MEDIA_ARTWORK)
            .plus(V2Capabilities.MAC_PERMISSION_STATE)
            .plus(V2Capabilities.GUARD_REASONS)
            .plus(setOf(V2Capabilities.RELAY_CONTROL_SOCKET, V2Capabilities.RELIABLE_VIDEO_LANE, V2Capabilities.READ_DELTA, V2Capabilities.REFUSAL_NAMES, V2Capabilities.MAC_FIND))
            .plus(local.androidrelay.companion.relay.ResumableVideo.CAPABILITY)
            .plus(RealtimeScreenV2Adapter.BITRATE_CAPABILITY)
            .plus(local.androidrelay.companion.relay.InputCoordinateTrace.CAPABILITY)
            .plus(local.androidrelay.companion.relay.ScreenVideoSuspension.CAPABILITY)
            .plus(local.androidrelay.companion.relay.ScreenVideoSuspension.OWNER_CAPABILITY)
            .plus(local.androidrelay.companion.maccontrol.MacControlPolicy.QUICK_CONTROLS_CAPABILITY)
            .plus(local.androidrelay.companion.product.DoppReminders.CAPABILITY)
            .plus(local.androidrelay.companion.maccontrol.ClipboardHistoryQuery.CAPABILITY)
    }
}
