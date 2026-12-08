package local.androidrelay.companion.notifications

import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals

object NotificationListenerHealth {
    enum class State(val wire: String) {
        CONNECTED("connected"), DISCONNECTED("disconnected"), RECOVERING("recovering"),
        ACCESS_DENIED("accessDenied"), DISABLED("disabled"), READ_FAILED("readFailed")
    }
    private val handler = Handler(Looper.getMainLooper())
    private var application: Context? = null
    private val loop = NotificationRecoveryLoop(
        availability = {
            val context = application
            val settings = context?.let(::ProductSettings)
            Triple(settings?.let { it.connected && it.enabled("notifications") } == true,
                context?.let(ProductPermissions::hasNotificationAccess) == true, RelayNotificationListenerService.isConnected())
        },
        rebind = { val context = checkNotNull(application)
            NotificationListenerService.requestRebind(ComponentName(context, RelayNotificationListenerService::class.java)) },
        schedule = { delay, work ->
            val task = Runnable(work); handler.postDelayed(task, delay)
            val cancel: () -> Unit = { handler.removeCallbacks(task) }
            cancel
        }, changed = { ProductSignals.changed() })
    val state get() = loop.state
    fun ensure(context: Context) { handler.post { application = context.applicationContext; loop.check() } }
    fun connected(context: Context) { handler.post { application = context.applicationContext; loop.connected() } }
    fun disconnected(context: Context) { handler.post { application = context.applicationContext; loop.disconnected() } }
    fun readFailed() { handler.post { loop.readFailed() } }
}

internal class NotificationRecoveryLoop(
    private val availability: () -> Triple<Boolean, Boolean, Boolean>, private val rebind: () -> Unit,
    private val schedule: (Long, () -> Unit) -> (() -> Unit), private val changed: () -> Unit,
) {
    @Volatile var state = NotificationListenerHealth.State.DISCONNECTED
        private set
    private var attempts = 0
    private var cancel: (() -> Unit)? = null
    fun connected() { cancel?.invoke(); cancel = null; attempts = 0; update(NotificationListenerHealth.State.CONNECTED) }
    fun disconnected() { update(NotificationListenerHealth.State.DISCONNECTED); check() }
    fun readFailed() { update(NotificationListenerHealth.State.READ_FAILED) }
    private fun update(next: NotificationListenerHealth.State) { if (state != next) { state = next; changed() } }
    fun check() {
        val (enabled, granted, connected) = availability()
        if (!enabled || !granted || connected) {
            cancel?.invoke(); cancel = null; attempts = 0
            if (!enabled) update(NotificationListenerHealth.State.DISABLED)
            else if (!granted) update(NotificationListenerHealth.State.ACCESS_DENIED)
            else if (state != NotificationListenerHealth.State.READ_FAILED) update(NotificationListenerHealth.State.CONNECTED)
            return
        }
        if (cancel != null) return
        update(NotificationListenerHealth.State.RECOVERING)
        try { rebind() } catch (_: RuntimeException) { update(NotificationListenerHealth.State.DISCONNECTED) }
        val delay = longArrayOf(1_000, 5_000, 15_000, 60_000, 300_000)[attempts.coerceAtMost(4)]
        attempts = (attempts + 1).coerceAtMost(4)
        cancel = schedule(delay) { cancel = null; check() }
    }
}
