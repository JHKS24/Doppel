package local.androidrelay.companion.notifications

import android.content.Context
import android.os.Process
import android.os.UserManager
import android.service.notification.StatusBarNotification

internal data class NotificationSourceProfile(val id: String?, val isCurrent: Boolean?) {
    companion object {
        fun from(isCurrent: Boolean, serial: Long?, userID: Int?): NotificationSourceProfile =
            NotificationSourceProfile(serial?.takeIf { it >= 0 }?.let { "serial:$it" }
                ?: userID?.takeIf { it >= 0 }?.let { "user:$it" }, isCurrent)
        fun read(context: Context, value: StatusBarNotification): NotificationSourceProfile {
            val serial = runCatching { context.getSystemService(UserManager::class.java)?.getSerialNumberForUser(value.user) }.getOrNull()
            @Suppress("DEPRECATION")
            return from(value.user == Process.myUserHandle(), serial, value.userId)
        }
    }
}
