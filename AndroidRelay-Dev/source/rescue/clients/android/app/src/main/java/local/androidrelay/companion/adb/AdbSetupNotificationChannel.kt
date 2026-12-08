package local.androidrelay.companion.adb

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build
import local.androidrelay.companion.UiText

internal object AdbSetupNotificationChannel {
    const val LEGACY = "relay.local-adb.guide.v2"
    const val ROUTINE = "relay.local-adb.guide.v3"

    fun ensure(manager: NotificationManager): String {
        if (manager.getNotificationChannel(ROUTINE) != null) return ROUTINE
        val old = manager.getNotificationChannel(LEGACY)
        if (old != null && keepLegacy(old.importance, old.hasUserSetImportance(),
                (Build.VERSION.SDK_INT >= 30 && old.hasUserSetSound()) || old.sound != null ||
                    old.shouldVibrate() || old.shouldShowLights() || old.canBypassDnd() ||
                    !old.canShowBadge() || old.group != null || old.lockscreenVisibility != Notification.VISIBILITY_PRIVATE)) return LEGACY
        manager.createNotificationChannel(NotificationChannel(ROUTINE, UiText.text("ADB 페어링"),
            NotificationManager.IMPORTANCE_LOW).apply {
            setSound(null, null); enableVibration(false); lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        })
        return ROUTINE
    }

    internal fun keepLegacy(importance: Int, userSetImportance: Boolean, customized: Boolean): Boolean =
        importance != NotificationManager.IMPORTANCE_HIGH || userSetImportance || customized
}
