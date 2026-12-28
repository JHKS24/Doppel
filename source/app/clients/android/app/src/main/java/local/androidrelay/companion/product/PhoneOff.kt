package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import local.androidrelay.companion.QuickShareNotificationActions
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlCommand
import local.androidrelay.companion.maccontrol.MacControlPolicy
import java.util.Calendar

internal class PhoneOffPendingAction(private val remove: (Runnable) -> Unit) {
    private var pending: Runnable? = null
    @Synchronized fun replace(action: () -> Unit): Runnable {
        cancel()
        lateinit var task: Runnable
        task = Runnable {
            synchronized(this) {
                if (pending !== task) return@Runnable
                pending = null
                remove(task)
            }
            action()
        }
        pending = task
        return task
    }
    @Synchronized fun cancel() { pending?.let(remove); pending = null }
    @Synchronized fun schedule(task: Runnable, enqueue: () -> Unit) { if (pending === task) enqueue() }
}

internal object PhoneOff {
    const val UNTIL_TURNED_ON = Long.MAX_VALUE
    private const val MAC_NOTICE_WAIT_MILLISECONDS = 1_500L
    private const val OTHER_MACS_FLUSH_MILLISECONDS = 1_500L
    private val handler by lazy { Handler(Looper.getMainLooper()) }
    private val pending by lazy {
        PhoneOffPendingAction {
            handler.removeCallbacks(it)
            local.androidrelay.companion.relay.RelayPhoneSessions.cancelPendingPhoneOff()
        }
    }
    fun cancelPending() = pending.cancel()

    fun request(context: Context, until: Long) {
        val app = context.applicationContext
        tell(macSeconds(until, System.currentTimeMillis()), onlyFar = false) {
            runCatching { ProductSettings(app).turnOff(until) }
                .onSuccess { Toast.makeText(app, noticeText(app, until, System.currentTimeMillis()), Toast.LENGTH_LONG).show() }
                .onFailure { Toast.makeText(app, UiText.text("끄지 못했어요. 앱에서 다시 시도해 주세요."), Toast.LENGTH_LONG).show() }
        }
    }

    fun tellFarMacs(seconds: Long, stop: () -> Unit) = tell(seconds, onlyFar = true, stop)

    private fun tell(seconds: Long, onlyFar: Boolean, stop: () -> Unit) {
        val finish = pending.replace(stop)
        val notice = MacControlCommand(MacControlAction.PHONE_OFF, value = seconds.toDouble(), phoneHold = onlyFar)
        val others = local.androidrelay.companion.relay.RelayPhoneSessions.sendToOtherMacs(notice, onlyFar)
        val primary = MacControlClient.quickControlsBlocker == null && !(onlyFar && local.androidrelay.companion.relay.RelayPhoneSessions.primaryIsNearby())
        if (onlyFar && others == 0 && !primary) { finish.run(); return }
        val earliest = android.os.SystemClock.uptimeMillis() + if (others > 0) OTHER_MACS_FLUSH_MILLISECONDS else 0L
        if (primary) {
            MacControlClient.phoneOff(notice) {
                pending.schedule(finish) { handler.postAtTime(finish, maxOf(earliest, android.os.SystemClock.uptimeMillis())) }
            }
            pending.schedule(finish) { handler.postDelayed(finish, MAC_NOTICE_WAIT_MILLISECONDS) }
        } else pending.schedule(finish) { handler.postAtTime(finish, earliest) }
    }

    internal fun macSeconds(until: Long, now: Long): Long =
        if (until == UNTIL_TURNED_ON) 0L
        else ((until - now + 999) / 1_000).coerceIn(1L, MacControlPolicy.PHONE_OFF_MAX_SECONDS.toLong())

    internal fun untilClock(now: Long, hour: Int, minute: Int): Long {
        val calendar = Calendar.getInstance().apply {
            timeInMillis = now
            set(Calendar.HOUR_OF_DAY, hour); set(Calendar.MINUTE, minute); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }
        if (calendar.timeInMillis <= now + 5_000) calendar.add(Calendar.DAY_OF_YEAR, 1)
        return calendar.timeInMillis
    }

    fun restore(context: Context) {
        val app = context.applicationContext
        val alarm = app.getSystemService(AlarmManager::class.java) ?: return
        val intent = expiryIntent(app)
        alarm.cancel(intent)
        val until = ProductSettings(app).offUntil
        if (until <= 0L || until == UNTIL_TURNED_ON) return
        if (exactAllowed(alarm))
            alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, until, intent)
        else alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, until, intent)
    }

    fun expired(context: Context) {
        val app = context.applicationContext
        val settings = ProductSettings(app)
        val until = settings.offUntil
        if (until == 0L || until == UNTIL_TURNED_ON) return
        if (until > System.currentTimeMillis()) { restore(app); return }
        QuickShareNotificationActions.clearDisconnected(app)
        val started = settings.turnOn()
        val expected = local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(app, settings.connected,
            settings.connectionEnabled, settings.mobileDataEnabled)
        if (expected != null && !started) showTurnOnNotice(app)
    }

    internal fun showTurnOnNotice(app: Context) {
        QuickShareNotificationActions.postStandalone(app, QuickShareNotificationActions.standaloneBuilder(app,
            QuickShareNotificationActions.Status(UiText.format("{0} 다시 켤 시간이에요", ProductName.app)), UiText.text("켜기를 누르면 연결을 시작해요"),
            QuickShareNotificationActions.Mode.OFF).setAutoCancel(true).build())
    }

    fun showNotice(context: Context) {
        val app = context.applicationContext
        val until = ProductSettings(app).offUntil
        if (until <= System.currentTimeMillis()) return
        val title = UiText.format("{0} 꺼짐", ProductName.app)
        val text = noticeText(app, until)
        val builder = QuickShareNotificationActions.standaloneBuilder(app, QuickShareNotificationActions.Status(title, text), text, QuickShareNotificationActions.Mode.OFF)
        QuickShareNotificationActions.postStandalone(app, builder.build())
    }

    internal fun exactAllowed(alarm: AlarmManager?) =
        Build.VERSION.SDK_INT < 31 || alarm?.canScheduleExactAlarms() == true

    internal fun timedText(time: String, exact: Boolean, state: Boolean = false): String = when {
        !exact -> UiText.format("{0}보다 늦게 켜질 수 있어요.", time)
        state -> UiText.format("{0}까지 꺼 두었어요", time)
        else -> UiText.format("{0}에 다시 켜져요", time)
    }

    internal fun noticeText(context: Context, until: Long, now: Long? = null): String =
        if (until == UNTIL_TURNED_ON) UiText.text("직접 켤 때까지 꺼져 있어요")
        else timedText(if (now != null) clock(context, until, now)
            else android.text.format.DateFormat.getTimeFormat(context).format(java.util.Date(until)),
            exactAllowed(context.getSystemService(AlarmManager::class.java)))

    internal fun stateText(context: Context, until: Long): String =
        if (until == UNTIL_TURNED_ON) UiText.text("꺼 두었어요")
        else timedText(clock(context, until, System.currentTimeMillis()),
            exactAllowed(context.getSystemService(AlarmManager::class.java)), state = true)

    internal fun clock(context: Context, at: Long, now: Long): String {
        val time = android.text.format.DateFormat.getTimeFormat(context).format(java.util.Date(at))
        return when (dayIndex(at) - dayIndex(now)) {
            0L -> time
            1L -> UiText.format("내일 {0}", time)
            else -> "${android.text.format.DateFormat.getMediumDateFormat(context).format(java.util.Date(at))} $time"
        }
    }

    internal fun dayIndex(at: Long): Long =
        java.time.Instant.ofEpochMilli(at).atZone(java.time.ZoneId.systemDefault()).toLocalDate().toEpochDay()

    private fun expiryIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(context, 32043,
        Intent(context, PhoneOffExpiryReceiver::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
}

class PhoneOffExpiryReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED) PhoneOff.restore(context)
        else PhoneOff.expired(context)
    }
}
