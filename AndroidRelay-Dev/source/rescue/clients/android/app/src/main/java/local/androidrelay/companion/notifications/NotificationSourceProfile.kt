package local.androidrelay.companion.notifications

import android.app.Notification
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.graphics.drawable.Drawable
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Process
import android.os.UserManager
import android.provider.AlarmClock
import android.util.LruCache
import android.service.notification.StatusBarNotification
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.AppFiles
import local.androidrelay.companion.product.ProductApps

internal data class NotificationSourceProfile(val id: String?, val isCurrent: Boolean?, val kind: String) {
    companion object {
        fun from(isCurrent: Boolean, serial: Long?, userID: Int?, samsung: Boolean = false): NotificationSourceProfile {
            val id = serial?.takeIf { it >= 0 }?.let { "serial:$it" }
                ?: userID?.takeIf { it >= 0 }?.let { "user:$it" }
            val kind = when {
                isCurrent -> "current"
                samsung && userID != null && userID in 95..99 -> "dual"
                samsung && userID == 150 -> "secure"
                else -> "other"
            }
            return NotificationSourceProfile(id, isCurrent, kind)
        }

        fun isCurrent(userID: Int, sameUser: Boolean) = userID == -1 || sameUser

        @Suppress("DEPRECATION")
        fun read(context: Context, value: StatusBarNotification): NotificationSourceProfile {
            val current = Process.myUserHandle()
            val own = isCurrent(value.userId, value.user == current)
            val user = if (own) current else value.user
            val serial = runCatching { context.getSystemService(UserManager::class.java)?.getSerialNumberForUser(user) }.getOrNull()
            return from(own, serial, value.userId, Build.MANUFACTURER.equals("samsung", ignoreCase = true))
        }
    }
}

internal class NotificationPostingApp(val part: String?, readName: () -> String) {
    val name by lazy(readName)

    companion object {
        private val webID = Regex("(?i)[a-f0-9]{16,}(?:_v[0-9]+)?")
        fun web(pkg: String) = ".webapk." in pkg || webID.matches(pkg.substringAfterLast('.'))

        fun name(pkg: String, label: String?, posted: CharSequence? = null): String {
            if (!web(pkg)) return label ?: pkg.substringAfterLast('.')
            val title = listOfNotNull(posted?.toString(), label).map { it.trim() }.firstOrNull {
                it.isNotEmpty() && it != pkg && !web(it) && it != "웹 앱" && it != "Web app"
            }
            return title?.take(200) ?: UiText.text("웹 앱")
        }

        fun sender(pkg: String, sender: String, name: String): String =
            if (web(pkg) && (sender == pkg || web(sender))) name else sender

        fun postedIcon(context: Context, notification: Notification): Drawable? =
            listOfNotNull(notification.getLargeIcon(), notification.smallIcon).firstNotNullOfOrNull { icon ->
                when (icon.type) {
                    Icon.TYPE_BITMAP, Icon.TYPE_ADAPTIVE_BITMAP, Icon.TYPE_RESOURCE -> icon.loadDrawable(context)
                    else -> null
                }
            }

        private val installed by lazy { LruCache<Pair<String, String?>, NotificationPostingApp>(320) }
        private val services = setOf("com.google.android.gms", "com.google.android.cellbroadcastreceiver",
            "com.android.cellbroadcastreceiver", "com.sec.android.daemonapp")

        fun part(pkg: String, category: Int, system: Boolean, platform: Boolean, launcher: Boolean,
            alarm: Boolean, music: Boolean, mail: Boolean, personal: Boolean): String? = when {
            alarm -> "clock"
            music || category == ApplicationInfo.CATEGORY_AUDIO || category == ApplicationInfo.CATEGORY_VIDEO ||
                category == ApplicationInfo.CATEGORY_GAME -> "leisure"
            mail -> "mail"
            system && pkg !in services && (!launcher || platform && !personal) -> "device"
            else -> null
        }

        fun isMail(appEmail: Boolean, messaging: Boolean, resolves: (String, String) -> Boolean): Boolean =
            appEmail || (!messaging && resolves(Intent.ACTION_SENDTO, "mailto:letter@example.invalid"))

        fun invalidate(pkg: String?) {
            if (pkg == null) installed.evictAll() else installed.snapshot().keys.filter { it.first == pkg }.forEach { installed.remove(it) }
        }

        fun resolve(context: Context, pkg: String, profile: String?, posted: () -> ApplicationInfo?): NotificationPostingApp? =
            lookup(context, pkg, profile) ?: posted()?.takeIf { it.packageName == pkg }?.let {
                try { read(context.packageManager, it) } catch (_: RuntimeException) { null }
            }

        @Suppress("DEPRECATION")
        fun lookup(context: Context, pkg: String, profile: String? = null): NotificationPostingApp? {
            val key = pkg to profile
            installed.get(key)?.let { return it }
            val app = context.applicationContext
            val pm = app.packageManager
            return try {
                val result = if (profile == null) {
                    read(pm, pm.getApplicationInfo(pkg, 0)) { ProductApps.name(app, pkg, it) }
                } else {
                    val user = RelayNotificationListenerService.iconOrigin(pkg, profile)?.user
                        ?: profile.removePrefix("serial:").toLongOrNull()?.let {
                            context.getSystemService(UserManager::class.java).getUserForSerialNumber(it)
                        } ?: return null
                    val launchers = context.getSystemService(LauncherApps::class.java)
                    read(pm, launchers.getApplicationInfo(pkg, 0, user), launchers.getActivityList(pkg, user).isNotEmpty())
                }
                result.also { installed.put(key, it) }
            } catch (_: PackageManager.NameNotFoundException) {
                null
            } catch (_: RuntimeException) {
                null
            }
        }

        @Suppress("DEPRECATION")
        fun read(pm: PackageManager, info: ApplicationInfo, launcher: Boolean? = null,
            name: (label: () -> String) -> String = { it() }): NotificationPostingApp {
            val pkg = info.packageName
            fun answers(action: String, role: String? = null, address: String? = null): Boolean {
                val intent = Intent(action).setPackage(pkg)
                if (role != null) intent.addCategory(role)
                if (address != null) intent.data = Uri.parse(address)
                return pm.resolveActivity(intent, 0) != null
            }
            fun main(role: String) = answers(Intent.ACTION_MAIN, role)
            val system = info.flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
            val platform = system && pm.checkSignatures("android", pkg) == PackageManager.SIGNATURE_MATCH
            val messaging = main(Intent.CATEGORY_APP_MESSAGING)
            val mail = isMail(main(Intent.CATEGORY_APP_EMAIL), messaging) { action, address ->
                answers(action, address = address)
            }
            val personal = platform && (messaging || main(Intent.CATEGORY_APP_CALENDAR) ||
                main(Intent.CATEGORY_APP_BROWSER) || answers(Intent.ACTION_DIAL))
            val kind = part(pkg, info.category, system, platform,
                launcher ?: (!system || ProductApps.launchers(pm, pkg).isNotEmpty()), answers(AlarmClock.ACTION_SET_ALARM),
                main(Intent.CATEGORY_APP_MUSIC), mail, personal)
            return NotificationPostingApp(kind) { name { AppFiles.read { pm.getApplicationLabel(info).toString() } }.take(200) }
        }
    }
}
