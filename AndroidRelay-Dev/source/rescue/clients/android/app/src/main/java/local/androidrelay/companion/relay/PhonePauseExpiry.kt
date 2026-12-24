package local.androidrelay.companion.relay

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.QuickShareNotificationActions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals

internal class PauseExpirySchedule(private val now: () -> Long,
    private val read: () -> Pair<Boolean, Long>, private val exactAllowed: () -> Boolean,
    private val load: () -> Recovery, private val save: (Recovery) -> Unit,
    private val schedule: (Long, Boolean) -> Unit, private val cancel: () -> Unit,
    private val start: () -> Boolean, private val notify: () -> Unit,
    private val expired: () -> Unit = { ProductSignals.sharingStateChanged(); ProductSignals.changed() },
    private val running: () -> Boolean = { false }) {
    data class Recovery(val pause: Long = 0, val due: Long = 0, val attempts: Int = 0, val done: Boolean = false)
    private var pending: Pair<Long, Boolean>? = null
    private fun recovery(until: Long): Recovery = load().takeIf { it.pause == until }
        ?: Recovery(pause = until, due = until).also(save)
    fun reconcile() {
        val (enabled, until) = read()
        val value = if (enabled && until > 0) recovery(until) else null
        val next = value?.takeUnless { it.done }?.let { it.due to exactAllowed() }
        if (next == pending) return
        cancel(); pending = next
        if (next != null) schedule(next.first, next.second)
    }
    fun receive(exactAlarm: Boolean) {
        cancel(); pending = null
        val (enabled, until) = read()
        if (!enabled || until <= 0 || until > now()) { reconcile(); return }
        val value = recovery(until)
        if (value.done) return
        if (value.due > now()) { reconcile(); return }
        expired()
        if (running()) { save(value.copy(done = true)); return }
        val started = try { start() } catch (_: RuntimeException) { false }
        val attempts = value.attempts + 1
        save(value.copy(attempts = attempts, done = started || attempts >= 3 || !exactAlarm || !exactAllowed(),
            due = now() + 60_000))
        if (!started) notify()
        reconcile()
    }
}

internal object PhonePauseExpiry {
    private val handler = Handler(Looper.getMainLooper())
    private var scheduler: PauseExpirySchedule? = null
    private const val EXACT = "exactPauseExpiry"
    fun restore(context: Context) { handler.post { runtime(context.applicationContext).reconcile() } }
    private fun runtime(app: Context): PauseExpirySchedule {
        scheduler?.let { return it }
        val alarm = app.getSystemService(AlarmManager::class.java)
        val prefs = app.getSharedPreferences("pause_expiry", Context.MODE_PRIVATE)
        fun intent(exact: Boolean) = PendingIntent.getBroadcast(app, 32042,
            Intent(app, PhonePauseExpiryReceiver::class.java).putExtra(EXACT, exact),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return PauseExpirySchedule(System::currentTimeMillis,
            { ProductSettings(app).let { it.connectionEnabled to it.pausedUntil } },
            { Build.VERSION.SDK_INT < 31 || alarm.canScheduleExactAlarms() },
            { PauseExpirySchedule.Recovery(prefs.getLong("pause", 0), prefs.getLong("due", 0),
                prefs.getInt("attempts", 0), prefs.getBoolean("done", false)) },
            { check(prefs.edit().putLong("pause", it.pause).putLong("due", it.due)
                .putInt("attempts", it.attempts).putBoolean("done", it.done).commit())
                if (it.done) ProductSettings(app).endPause(it.pause) },
            { deadline, exact ->
                if (exact) alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, deadline, intent(true))
                else alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, deadline, intent(false))
            }, { alarm.cancel(intent(false)) },
            {
                RelayStartupCoordinator.restore(app, rebindNotifications = false).also { started ->
                    if (started) ProductSignals.changed()
                }
            }, { QuickShareNotificationActions.showDisconnected(app, pauseExpired = true) },
            expired = { local.androidrelay.companion.adb.ConnectionDebugging.resume(app); ProductSignals.sharingStateChanged(); ProductSignals.changed() },
            running = {
                val settings = ProductSettings(app)
                pauseExpiryServiceRunning(RelayStartupCoordinator.serviceMode(app, settings.connected,
                    settings.connectionEnabled, settings.mobileDataEnabled), RelayForegroundService.isRunning,
                    local.androidrelay.companion.product.ProductConnectionService.isRunning)
            }).also { scheduler = it }
    }
    fun receive(context: Context, intent: Intent?) {
        if (intent?.action == AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED) {
            restore(context)
        } else runtime(context.applicationContext).receive(intent?.getBooleanExtra(EXACT, false) == true)
    }
}

internal fun pauseExpiryServiceRunning(mode: RelayStartupCoordinator.StartupMode?, relay: Boolean, local: Boolean): Boolean =
    when (mode) {
        RelayStartupCoordinator.StartupMode.RELAY -> relay
        RelayStartupCoordinator.StartupMode.LOCAL -> local
        null -> false
    }

class PhonePauseExpiryReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) { PhonePauseExpiry.receive(context, intent) }
}
