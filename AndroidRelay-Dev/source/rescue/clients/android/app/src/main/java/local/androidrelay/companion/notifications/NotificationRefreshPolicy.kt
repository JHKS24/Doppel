package local.androidrelay.companion.notifications

internal object NotificationRefreshPolicy {
    fun stableSystemStatus(packageName: String, ongoing: Boolean, canDismiss: Boolean) =
        ongoing && !canDismiss && packageName in setOf("android", "com.android.systemui")
}
