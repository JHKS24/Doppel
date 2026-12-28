package local.androidrelay.companion

import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log

internal object ConnectionBarUpdate {
    private const val TAG = "ConnectionBar"
    private const val AFTER_UPDATE = 120_000L
    private const val AFTER_CRASH = 600_000L
    private const val CRASH = -1L
    private val listeners = mutableSetOf<() -> Unit>()
    @Volatile private var until = 0L
    val basic: Boolean get() = until > 0 && SystemClock.elapsedRealtime() < until

    fun install(app: Context) {
        val updated = app.packageManager.getPackageInfo(app.packageName, 0).lastUpdateTime
        val age = System.currentTimeMillis() - updated
        val elapsed = SystemClock.elapsedRealtime()
        if (Application.getProcessName() != app.packageName) {
            until = deadline(0L, age, elapsed)
            return
        }
        val boot = Settings.Global.getInt(app.contentResolver, Settings.Global.BOOT_COUNT, -1)
        val prefs = app.getSharedPreferences("connection_bar_update", Context.MODE_PRIVATE)
        val key = "$updated:$boot"
        val main = Thread.currentThread()
        val previous = checkNotNull(main.uncaughtExceptionHandler)
        main.uncaughtExceptionHandler = Thread.UncaughtExceptionHandler { thread, failure ->
            try {
                recordFailure(prefs, key, failure.javaClass.name, failure.message)
            } finally {
                previous.uncaughtException(thread, failure)
            }
        }
        start(prefs, key, age, elapsed)
        if (until == 0L) return
        val restore = AlarmManager.OnAlarmListener {
            finish(prefs)
            QuickShareNotificationActions.refreshStandalone(app, restoring = true)
        }
        try {
            app.getSystemService(AlarmManager::class.java).setExact(AlarmManager.ELAPSED_REALTIME, until, TAG, restore, null)
        } catch (error: SecurityException) {
            Log.w(TAG, "Cannot schedule notification restore alarm", error)
            Handler(Looper.getMainLooper()).postDelayed(restore::onAlarm, until - SystemClock.elapsedRealtime())
        }
    }

    private fun deadline(saved: Long, age: Long, elapsed: Long) = when {
        saved == CRASH -> elapsed + AFTER_CRASH
        saved > 0 -> saved.takeIf { it > elapsed && it - elapsed <= AFTER_CRASH } ?: 0L
        age in 0 until AFTER_UPDATE -> elapsed + AFTER_UPDATE - age
        else -> 0L
    }

    internal fun start(prefs: SharedPreferences, key: String, age: Long, elapsed: Long) {
        val saved = prefs.getLong(key, 0L)
        until = deadline(saved, age, elapsed)
        if (until != 0L && until != saved) prefs.edit().clear().putLong(key, until).apply()
        if (until == 0L && prefs.all.isNotEmpty()) prefs.edit().clear().apply()
    }

    internal fun recordFailure(prefs: SharedPreferences, key: String, type: String, message: String?) {
        if (type != "android.app.RemoteServiceException\$BadForegroundServiceNotificationException" &&
            type != "android.app.RemoteServiceException") return
        if (message == null || !message.contains("Couldn't inflate contentViews")) return
        if (!message.startsWith("Bad notification(tag=null, id=4210)") &&
            !message.startsWith("Bad notification(tag=null, id=32041)")) return
        if (!prefs.edit().clear().putLong(key, CRASH).commit()) Log.e(TAG, "Could not save notification failure")
    }

    fun listen(update: () -> Unit) { if (basic) listeners.add(update) }
    fun remove(update: () -> Unit) { listeners.remove(update) }

    fun builder(context: Context, channel: String, bitmapIcon: Boolean = basic): Notification.Builder {
        val builder = Notification.Builder(context, channel)
        if (!bitmapIcon) return builder.setSmallIcon(R.drawable.product_notification)
        val shape = checkNotNull(context.getDrawable(R.drawable.product_notification))
        val bitmap = Bitmap.createBitmap(shape.intrinsicWidth, shape.intrinsicHeight, Bitmap.Config.ARGB_8888)
        shape.setBounds(0, 0, bitmap.width, bitmap.height)
        shape.draw(Canvas(bitmap))
        return builder.setSmallIcon(Icon.createWithBitmap(bitmap))
    }

    internal fun finish(prefs: SharedPreferences) {
        until = 0L
        prefs.edit().clear().apply()
        listeners.toList().forEach { it() }
        listeners.clear()
    }

    fun keepStandalone(context: Context) {
        val deadline = until
        if (deadline == 0L || deadline <= SystemClock.elapsedRealtime()) return
        val restore = PendingIntent.getBroadcast(context, 0, Intent(context, RestoreConnectionBar::class.java),
            PendingIntent.FLAG_IMMUTABLE)
        context.getSystemService(AlarmManager::class.java).set(AlarmManager.ELAPSED_REALTIME, deadline, restore)
    }
}

class RestoreConnectionBar : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!ConnectionBarUpdate.basic) QuickShareNotificationActions.refreshStandalone(context, restoring = true)
    }
}
