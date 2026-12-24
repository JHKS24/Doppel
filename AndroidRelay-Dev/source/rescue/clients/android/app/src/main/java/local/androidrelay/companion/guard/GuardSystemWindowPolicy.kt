package local.androidrelay.companion.guard

object GuardSystemWindowPolicy {
    private val permissionPackages = setOf("com.android.permissioncontroller", "com.google.android.permissioncontroller",
        "com.samsung.android.permissioncontroller", "com.android.packageinstaller", "com.samsung.android.biometrics.app.setting")
    fun securityWindow(packageName: String, className: String, fullScreen: Boolean, locked: Boolean): Boolean =
        packageName in permissionPackages || packageName == "com.android.systemui" &&
            (fullScreen || locked || className.contains("biometric", ignoreCase = true))
    fun shouldRelease(packageName: String, className: String, fullScreen: Boolean,
                      eventWindowId: Int = -1, window: GuardWindowIdentity? = null, deviceLocked: Boolean = false,
                      panelExpanded: Boolean = false,
                      physicalPanelGuard: Boolean = false): Boolean {
        if (packageName in permissionPackages) return true
        if (packageName != "com.android.systemui") return false
        if (fullScreen || deviceLocked) return true
        if (physicalPanelGuard && eventWindowId >= 0 && window?.id == eventWindowId
            && window.type == 3 && window.displayId == 0 && window.isVolumeControl) return false
        if (physicalPanelGuard && className in setOf("android.widget.FrameLayout", "android.widget.LinearLayout")) return false
        if (eventWindowId >= 0 && window?.id == eventWindowId && window.displayId == 0) {
            if (className == "android.widget.FrameLayout" &&
                ((window.type == 4 && window.isSplitDivider) || (window.type == 1 && window.isSplitDecor))) return false
            if (className == "android.widget.LinearLayout" && window.type == -1 && window.isSplitMenu) return false
        }
        if (className == "com.android.systemui.statusbar.phone.SystemUIDialog" && eventWindowId >= 0
            && window?.id == eventWindowId && window.type == 3 && window.displayId == 0 && window.isRunningApps) return false
        if (className == "android.widget.FrameLayout" && eventWindowId >= 0 && window?.id == eventWindowId
            && window.type == 3 && window.displayId == 0 && (window.isPipControl || window.isSystemChrome)) return false
        if (className == "android.widget.FrameLayout" && eventWindowId >= 0
            && window?.id == eventWindowId && window.type == 3 && window.displayId == 0
            && (window.isNotificationShade || panelExpanded)) return false
        return className != "android.widget.Toast" && className != "android.widget.Toast\$TN"
            && !className.startsWith("com.android.systemui.clipboardoverlay.")
            && !className.startsWith("com.android.systemui.toast.")
    }
    fun isSystemPackage(packageName: String) = packageName == "com.android.systemui" || packageName in permissionPackages

    fun canAwaitVolume(packageName: String, fullScreen: Boolean, eventWindowId: Int,
                       window: GuardWindowIdentity?, deviceLocked: Boolean, physicalPanelGuard: Boolean): Boolean =
        packageName == "com.android.systemui" && !fullScreen && !deviceLocked && physicalPanelGuard
            && eventWindowId >= 0 && window?.id == eventWindowId && window.type == 3 && window.displayId == 0
            && !window.isVolumeControl

    fun canAwaitPanel(packageName: String, className: String, fullScreen: Boolean,
                      eventWindowId: Int, window: GuardWindowIdentity?, deviceLocked: Boolean): Boolean =
        packageName == "com.android.systemui" && className == "android.widget.FrameLayout"
            && !fullScreen && !deviceLocked && eventWindowId >= 0 && window?.id == eventWindowId
            && window.type == 3 && window.displayId == 0
}
