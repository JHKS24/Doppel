package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import local.androidrelay.companion.FindPhoneActivity
import local.androidrelay.companion.R
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicReference

object ProductFindPhone {
    private val handler = Handler(Looper.getMainLooper())
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private val pendingSound = AtomicReference<Ringtone?>()
    private val confirmSound = object : Runnable {
        override fun run() { if (heard()) ProductSignals.changed() else handler.postDelayed(this, 250) }
    }
    @Volatile private var timers = FindPhoneTimers()
    @Volatile private var inactiveState = "idle"
    private var app: Context? = null
    private val expire = Runnable { expireOnMain(); publish() }

    val alerting: Boolean get() = timers.expire(SystemClock.elapsedRealtime()).next() != 0L

    fun status(): JSONObject {
        val now = SystemClock.elapsedRealtime()
        fun epoch(deadline: Long) = if (deadline > now) System.currentTimeMillis() + deadline - now else 0L
        val observed = timers
        val timers = observed.expire(now)
        val state = timers.state(if (observed.endedUnheard(timers, ::heard)) "failed" else inactiveState, ::heard)
        return JSONObject().put("active", timers.next() != 0L).put("state", state)
            .put("soundActive", timers.sound > now && state == "ringing").put("vibrationActive", timers.vibration > now)
            .put("soundExpiresAt", epoch(timers.sound)).put("vibrationExpiresAt", epoch(timers.vibration))
            .put("expiresAt", epoch(maxOf(timers.sound, timers.vibration)))
    }

    private fun heard(): Boolean {
        val pending = pendingSound.get() ?: return true
        val playing = runCatching { pending.isPlaying }.getOrDefault(false)
        if (playing) pendingSound.compareAndSet(pending, null)
        return playing
    }

    fun start(context: Context, mode: String = "both"): JSONObject {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            return BoundedMainCall.run(5_000, { handler.post(it) }) { start(context, mode) }
        }
        require(mode in setOf("sound", "vibrate", "both")) { "unsupported" }
        app = context.applicationContext
        expireOnMain()
        var failure: Exception? = null
        if (mode != "vibrate") {
            try {
                stopEffect("sound")
                val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                    ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                ringtone = RingtoneManager.getRingtone(context, uri)?.apply {
                    audioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
                    isLooping = true; play()
                }
                pendingSound.set(checkNotNull(ringtone) { "unavailable" })
                timers = timers.start("sound", SystemClock.elapsedRealtime())
            } catch (error: Exception) { stopEffect("sound"); failure = error }
        }
        if (mode != "sound") {
            try {
                vibrator?.cancel()
                vibrator = context.getSystemService(Vibrator::class.java)
                check(vibrator?.hasVibrator() == true) { "unavailable" }
                vibrator?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 550, 250, 550, 700), 0),
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
                timers = timers.start("vibrate", SystemClock.elapsedRealtime())
            } catch (error: Exception) { stopEffect("vibrate"); failure = error }
        }
        inactiveState = if (timers.next() == 0L) "failed" else "expired"
        publish()
        if (failure != null && (mode != "both" || timers.next() == 0L)) throw failure
        val result = status()
        if (mode != "vibrate" && pendingSound.get() != null) handler.postDelayed(confirmSound, 250)
        return result
    }

    fun stop(mode: String = "both"): JSONObject {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            return BoundedMainCall.run(5_000, { handler.post(it) }) { stop(mode) }
        }
        require(mode in setOf("sound", "vibrate", "both")) { "unsupported" }
        stopEffect(mode)
        inactiveState = "stopped"
        publish(); return status()
    }

    private fun stopEffect(mode: String) {
        if (mode != "vibrate") {
            handler.removeCallbacks(confirmSound)
            pendingSound.set(null)
            ringtone?.stop(); ringtone = null
        }
        if (mode != "sound") { vibrator?.cancel(); vibrator = null }
        timers = timers.stop(mode)
    }

    private fun expireOnMain() {
        val next = timers.expire(SystemClock.elapsedRealtime())
        if (next == timers) return
        if (timers.endedUnheard(next, ::heard)) inactiveState = "failed"
        if (timers.sound != 0L && next.sound == 0L) stopEffect("sound")
        if (timers.vibration != 0L && next.vibration == 0L) { vibrator?.cancel(); vibrator = null }
        timers = next
        publish()
    }

    private fun publish() {
        handler.removeCallbacks(expire)
        val next = timers.next()
        if (next != 0L) handler.postDelayed(expire, maxOf(1, next - SystemClock.elapsedRealtime()))
        val context = app
        if (context != null) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (next == 0L) manager.cancel(NOTIFICATION)
            else {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, UiText.text("폰 찾기"), NotificationManager.IMPORTANCE_LOW)
                    .apply { setSound(null, null); enableVibration(false) })
                val stop = PendingIntent.getBroadcast(context, NOTIFICATION,
                    Intent(context, FindPhoneStopReceiver::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                val show = PendingIntent.getActivity(context, NOTIFICATION, FindPhoneActivity.showing(context)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                manager.notify(NOTIFICATION, Notification.Builder(context, CHANNEL).setContentIntent(show)
                    .setSmallIcon(R.drawable.product_notification).setContentTitle(UiText.text("폰 찾는 중"))
                    .setContentText(UiText.text("60초 뒤 자동으로 멈춰요.")).setOngoing(true).setOnlyAlertOnce(true)
                    .addAction(Notification.Action.Builder(null, UiText.text("중지"), stop).build()).build())
            }
        }
        ProductSignals.changed()
    }

    internal fun post(block: () -> Unit) { handler.post(block) }
    private const val CHANNEL = "find-phone-status"
    private const val NOTIFICATION = 7204
}

class FindPhoneStopReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { ProductFindPhone.stop() }
}
