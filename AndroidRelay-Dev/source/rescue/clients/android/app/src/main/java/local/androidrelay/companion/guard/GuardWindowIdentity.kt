package local.androidrelay.companion.guard

data class GuardWindowIdentity(val id: Int, val type: Int, val displayId: Int, val isNotificationShade: Boolean,
    val isPipControl: Boolean = false, val isSystemChrome: Boolean = false,
    val isRunningApps: Boolean = false, val isSplitDivider: Boolean = false,
    val isSplitDecor: Boolean = false, val isSplitMenu: Boolean = false, val isVolumeControl: Boolean = false)
