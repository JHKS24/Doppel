package local.androidrelay.companion.relay

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import java.util.concurrent.ConcurrentHashMap

internal class RelayReconnectWake(private val held: () -> Boolean, private val hold: (Long) -> Unit,
    private val drop: () -> Unit) {
    @Synchronized fun alarm() = hold(LIMIT_MS)
    @Synchronized fun connected() { if (held()) hold(CATCH_UP_MS) }
    @Synchronized fun finished() { if (held()) drop() }
    companion object {
        const val LIMIT_MS = 30_000L
        const val CATCH_UP_MS = 3_000L
        fun create(context: Context): RelayReconnectWake {
            var lock: PowerManager.WakeLock? = null
            fun made() = lock ?: context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Doppel:reconnect").apply { setReferenceCounted(false) }.also { lock = it }
            return RelayReconnectWake({ lock?.isHeld == true }, { made().acquire(it) }, { lock?.release() })
        }
    }
}

internal object RelayReconnectAlarm {
    private const val ACTION = "local.androidrelay.companion.relay.RECONNECT"
    private val owners = ConcurrentHashMap<String, () -> Unit>()
    private fun intent(context: Context, pairingID: String): PendingIntent {
        val app = context.applicationContext
        return PendingIntent.getBroadcast(app, 32043,
            Intent(app, RelayReconnectAlarmReceiver::class.java).setAction(ACTION)
                .setData(Uri.fromParts("reconnect", pairingID, null)),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }
    fun register(pairingID: String, fired: () -> Unit) { owners[pairingID] = fired }
    fun unregister(pairingID: String, fired: () -> Unit) { owners.remove(pairingID, fired) }
    fun schedule(context: Context, pairingID: String, elapsedAt: Long) {
        context.getSystemService(AlarmManager::class.java)
            .setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, elapsedAt, intent(context, pairingID))
    }
    fun cancel(context: Context, pairingID: String) {
        context.getSystemService(AlarmManager::class.java).cancel(intent(context, pairingID))
    }
    fun receive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION) return
        val pairingID = intent.data?.schemeSpecificPart ?: return
        owners[pairingID]?.invoke()
    }
}

class RelayReconnectAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) { RelayReconnectAlarm.receive(context, intent) }
}
