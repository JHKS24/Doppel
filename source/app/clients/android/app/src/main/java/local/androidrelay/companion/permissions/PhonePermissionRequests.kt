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
            supported = { it.phone && (it != PermissionCategory.PHONE_BLUETOOTH || Build.VERSION.SDK_INT >= 31) },
            granted = { granted(app, it) }, changed = { main.post { publish() } },
            featureAllowed = { category ->
                val feature = when (category) {
                    PermissionCategory.PHONE_NOTIFICATIONS -> "notifications"
                    PermissionCategory.PHONE_MESSAGES -> "messages"
                    PermissionCategory.PHONE_CALLS -> "calls"
                    PermissionCategory.PHONE_PHOTOS -> "photos"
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
    fun approve(ticket: String, activity: Activity, permissions: ProductPermissions, revealFeature: (String) -> Unit) = onMain {
        inbox?.approve(ticket) { category, live ->
            beginLocalPermission(category, activity, permissions, revealFeature, live)
        }
    }
    fun continueLocalAttempt(ticket: String, activity: Activity, permissions: ProductPermissions, revealFeature: (String) -> Unit) = onMain {
        inbox?.continueLocalAttempt(ticket) { category, live ->
            beginLocalPermission(category, activity, permissions, revealFeature, live)
        }
    }
    private fun beginLocalPermission(category: PermissionCategory, activity: Activity, permissions: ProductPermissions,
                                     revealFeature: (String) -> Unit, live: () -> Boolean) {
        if (!live()) return
        when (category) {
            PermissionCategory.PHONE_CONTACTS -> permissions.beginContacts(live)
            PermissionCategory.PHONE_BLUETOOTH -> permissions.beginBluetooth(live)
            PermissionCategory.PHONE_DND -> if (live()) ProductAccess.openDndSettings(activity)
            else -> {
                val feature = when (category) {
                    PermissionCategory.PHONE_CALLS -> "calls"
                    PermissionCategory.PHONE_MESSAGES -> "messages"
                    PermissionCategory.PHONE_NOTIFICATIONS -> "notifications"
                    PermissionCategory.PHONE_PHOTOS -> "photos"
                    else -> return
                }
                ProductAccess.request(activity, feature, ProductSettings(activity)::allows,
                    { if (live()) permissions.begin(it, live) }, {},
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
        if (!category.phone || (category == PermissionCategory.PHONE_BLUETOOTH && sdk < 31)) null
        else runCatching(read).getOrNull()

    private fun granted(context: Context, category: PermissionCategory): Boolean {
        fun all(vararg names: String) = names.all { ProductDevice.granted(context, it) }
        return when (category) {
            PermissionCategory.PHONE_CALLS -> all(Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_PHONE_STATE,
                Manifest.permission.CALL_PHONE, Manifest.permission.ANSWER_PHONE_CALLS) &&
                (Build.VERSION.SDK_INT < 31 || all(Manifest.permission.BLUETOOTH_CONNECT))
            PermissionCategory.PHONE_CONTACTS -> all(Manifest.permission.READ_CONTACTS)
            PermissionCategory.PHONE_MESSAGES -> local.androidrelay.companion.product.ProductPermissions.hasMessagesAccess(context)
            PermissionCategory.PHONE_NOTIFICATIONS -> ProductPermissions.hasNotificationAccess(context)
            PermissionCategory.PHONE_PHOTOS -> ProductPermissions.hasPhotoAccess(context)
            PermissionCategory.PHONE_BLUETOOTH -> Build.VERSION.SDK_INT >= 31 && all(Manifest.permission.BLUETOOTH_CONNECT)
            PermissionCategory.PHONE_DND -> context.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted
            else -> false
        }
    }
}
