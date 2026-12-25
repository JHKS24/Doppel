package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.RealtimeScreenV2Adapter
import local.androidrelay.companion.protocolv2.V2Capabilities

internal object RelayPhoneCapabilities {
    fun advertised(
        inputCoordinateTrace: Boolean,
        screenVideoSuspension: Boolean,
        sdkInt: Int,
        independentVideo: Boolean,
        pagedSources: Boolean,
        bulk: Boolean,
    ): List<String> = listOf(
        V2Capabilities.TRAFFIC_EPOCH, local.androidrelay.companion.bridge.RemoteResumeEndpoint.CAPABILITY,
        "bluetoothAudioV2", "callFieldsV2", "contactsRevisionV2", "clipboardResultsV2", "secureSessionV2",
        "sequencedSnapshots", "relayPresence", "notificationFieldsV2", "notificationRetentionV1", "latencyProbeV1",
        "messageFieldsV2", "mmsLimitsV2", "helperGatewayV2", "helperSyncV1", "helperSyncV1Minor1", "helperSyncV1Minor2", "helperSyncV1Minor3", "remoteGuardV1",
        V2Capabilities.RELAY_CONTROL_SOCKET, V2Capabilities.RELIABLE_VIDEO_LANE, V2Capabilities.GUARD_REASONS, "screenAdaptationV1", "screenResolutionV1", "updateCleanupV1", "macControlV1", "macTrackpadV1",
        "macMediaV1", V2Capabilities.MAC_SYSTEM_MEDIA, V2Capabilities.MAC_MEDIA_ARTWORK, "macNotificationsV1", local.androidrelay.companion.maccontrol.MacControlPolicy.QUICK_CONTROLS_CAPABILITY,
        "doppChatV1", local.androidrelay.companion.product.DoppReminders.CAPABILITY, local.androidrelay.companion.maccontrol.ClipboardHistoryQuery.CAPABILITY, "phoneFeatureEnableV1", "phoneMediaRangesV1", "contentSyncSettingsV1", "phoneControlV1", "adbUserEnableV1",
        "phoneNumberIdentityV1", "connectionDebuggingV1", "wirelessAdbRestoreConsentV1", NativeLANPromotion.CAPABILITY,
        NativeLANPromotion.ATTACHMENT_CAPABILITY, "typedDiagnostics", V2Capabilities.RELAY_REBOOTSTRAP,
    ).plus(
        if (inputCoordinateTrace) listOf(InputCoordinateTrace.CAPABILITY) else emptyList()).plus(
        if (screenVideoSuspension) listOf(ScreenVideoSuspension.CAPABILITY) else emptyList()).plus(ScreenVideoSuspension.OWNER_CAPABILITY).plus(
        listOf(ResumableVideo.CAPABILITY, RelayNativeReadySignal.CAPABILITY,
            local.androidrelay.companion.permissions.PermissionRequestContract.CAPABILITY, V2Capabilities.MAC_PERMISSION_STATE, V2Capabilities.READ_DELTA, V2Capabilities.REFUSAL_NAMES, V2Capabilities.MAC_FIND)).plus(
        if (sdkInt >= 31) listOf(RealtimeScreenV2Adapter.CAPABILITY, RealtimeScreenV2Adapter.BITRATE_CAPABILITY, GatewayRealtimeControl.CAPABILITY,
            "compositedCaptureV1", V2Capabilities.RETAINED_SELF_UPDATE) else emptyList()).plus(
        PhoneScreenCapabilities.video(independentVideo)).plus(
        if (pagedSources) listOf("pagedLists", "catalogFolderFailuresV1") else emptyList()).plus(
        if (bulk) listOf("bulkV2") else emptyList()).sorted()
}
