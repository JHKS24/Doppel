package local.androidrelay.companion.permissions

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.product.*
import local.androidrelay.companion.protocolv2.V2ProductReply
import local.androidrelay.companion.protocolv2.V2ProductRequest
import local.androidrelay.companion.relay.RelayDeviceIdentity
import local.androidrelay.companion.sharing.RecentFileAccess
import local.androidrelay.companion.sharing.RecentShareCatalog

object PhonePermissionRequests {
    private val main = Handler(Looper.getMainLooper())
    private val listeners = linkedSetOf<(List<PermissionRequestRecord>) -> Unit>()
    @Volatile private var inbox: PermissionRequestInbox? = null
    private val refreshTask = Runnable { inbox?.refresh(); scheduleRefresh() }
    private fun scheduleRefresh() {
        main.removeCallbacks(refreshTask)
        inbox?.nextRefreshDelayMillis()?.let { main.postDelayed(refreshTask, it) }
    }
    @Synchronized fun install(context: Context) {
        if (inbox != null) return
        val app = context.applicationContext
        inbox = PermissionRequestInbox(
            supported = { supported(it, Build.VERSION.SDK_INT) },
            granted = { granted(app, it) }, changed = { main.post { publish() } },
            featureAllowed = { category ->
                val feature = when (category) {
                    PermissionCategory.PHONE_NOTIFICATIONS -> "notifications"
                    PermissionCategory.PHONE_MESSAGES -> "messages"
                    PermissionCategory.PHONE_CALLS -> "calls"
                    PermissionCategory.PHONE_PHOTOS -> "photos"
                    PermissionCategory.PHONE_FILES -> "files"
                    else -> null
                }
                feature == null || ProductSettings(app).allows(feature)
            })
    }
    internal fun receive(context: Context, request: V2ProductRequest, owner: PermissionRequestOwner,
                         sessionLive: () -> Boolean,
                         live: () -> Boolean): V2ProductReply {
        check(owner.deviceID == RelayDeviceIdentity.read(context)) { "identity" }
        val input = PermissionRequestInput.fromProductParameters(request.parameters, owner.deviceID)
        require(input.category.phone) { "invalid" }
        val result = checkNotNull(inbox) { "unsupported_operation" }.receive(input, owner, sessionLive) {
            live() && ProductSettings(context).connected
        }
        return V2ProductReply(requestID = request.requestID, ok = true, result = result.toMap())
    }
    fun addListener(listener: (List<PermissionRequestRecord>) -> Unit) = onMain {
        listeners += listener; listener(inbox?.records().orEmpty())
    }
    fun removeListener(listener: (List<PermissionRequestRecord>) -> Unit) = onMain { listeners -= listener }
    fun deny(ticket: String) = onMain { inbox?.deny(ticket) }
    fun cancel(ticket: String) = onMain { inbox?.cancel(ticket) }
    fun completeLocalAttempt(ticket: String) = onMain { inbox?.completeLocalAttempt(ticket) }
    fun approve(ticket: String, activity: Activity, permissions: ProductPermissions, openFiles: () -> Unit,
                revealFeature: (String) -> Unit) = onMain {
        inbox?.approve(ticket) { category, live ->
            beginLocalPermission(category, activity, permissions, openFiles, revealFeature, live)
        }
    }
    fun continueLocalAttempt(ticket: String, activity: Activity, permissions: ProductPermissions, openFiles: () -> Unit,
                             revealFeature: (String) -> Unit) = onMain {
        inbox?.continueLocalAttempt(ticket) { category, live ->
            beginLocalPermission(category, activity, permissions, openFiles, revealFeature, live)
        }
    }
    private fun beginLocalPermission(category: PermissionCategory, activity: Activity, permissions: ProductPermissions,
                                     openFiles: () -> Unit, revealFeature: (String) -> Unit, live: () -> Boolean) {
        if (!live()) return
        when (category) {
            PermissionCategory.PHONE_CONTACTS -> permissions.beginContacts(live, explained = true)
            PermissionCategory.PHONE_BLUETOOTH -> permissions.beginBluetooth(live, explained = true)
            PermissionCategory.PHONE_DND -> if (live()) ProductAccess.openDndSettings(activity)
            PermissionCategory.PHONE_ACCESSIBILITY -> if (live()) ProductAccess.openGuardAccessibility(activity)
            else -> {
                val feature = when (category) {
                    PermissionCategory.PHONE_CALLS -> "calls"
                    PermissionCategory.PHONE_MESSAGES -> "messages"
                    PermissionCategory.PHONE_NOTIFICATIONS -> "notifications"
                    PermissionCategory.PHONE_PHOTOS -> "photos"
                    PermissionCategory.PHONE_FILES -> "files"
                    else -> return
                }
                ProductAccess.request(activity, feature, ProductSettings(activity)::allows,
                    { if (live()) permissions.begin(it, live, explained = true) }, { if (live()) openFiles() },
                    { if (live()) revealFeature(it) })
            }
        }
    }
    fun resume() = onMain { inbox?.refresh(); publish() }
    private fun publish() {
        val rows = inbox?.records().orEmpty(); listeners.toList().forEach { it(rows) }
        scheduleRefresh()
    }
    private fun onMain(action: () -> Unit) { if (Looper.myLooper() == Looper.getMainLooper()) action() else main.post(action) }
    fun currentPermissionGranted(context: Context, category: PermissionCategory): Boolean? =
        readCurrentPermission(category, Build.VERSION.SDK_INT) { granted(context, category) }

    internal fun readCurrentPermission(category: PermissionCategory, sdk: Int, read: () -> Boolean): Boolean? =
        if (!supported(category, sdk)) null
        else runCatching(read).getOrNull()

    internal fun supported(category: PermissionCategory, sdk: Int): Boolean = category.phone && when (category) {
        PermissionCategory.PHONE_BLUETOOTH -> sdk >= 31
        PermissionCategory.PHONE_ACCESSIBILITY -> sdk >= 34
        else -> true
    }

    private fun granted(context: Context, category: PermissionCategory): Boolean {
        fun all(vararg names: String) = names.all { ProductDevice.granted(context, it) }
        return when (category) {
            PermissionCategory.PHONE_CALLS -> all(Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_PHONE_STATE,
                Manifest.permission.CALL_PHONE, Manifest.permission.ANSWER_PHONE_CALLS)
            PermissionCategory.PHONE_CONTACTS -> all(Manifest.permission.READ_CONTACTS)
            PermissionCategory.PHONE_MESSAGES -> local.androidrelay.companion.product.ProductPermissions.hasMessagesAccess(context)
            PermissionCategory.PHONE_NOTIFICATIONS -> ProductPermissions.hasNotificationAccess(context)
            PermissionCategory.PHONE_PHOTOS -> ProductPermissions.hasPhotoAccess(context)
            PermissionCategory.PHONE_BLUETOOTH -> Build.VERSION.SDK_INT >= 31 && all(Manifest.permission.BLUETOOTH_CONNECT)
            PermissionCategory.PHONE_DND -> context.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted
            PermissionCategory.PHONE_FILES -> RecentShareCatalog.fileAccess(context) != RecentFileAccess.PERMISSION_REQUIRED
            PermissionCategory.PHONE_ACCESSIBILITY -> ProductScreenGuardStatus.serviceEnabled(context)
            else -> false
        }
    }
}
