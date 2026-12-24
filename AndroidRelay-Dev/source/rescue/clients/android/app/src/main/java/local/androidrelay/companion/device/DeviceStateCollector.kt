package local.androidrelay.companion.device

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager

data class DeviceStateSnapshot(
    val batteryPercent: Int?,
    val isCharging: Boolean,
    val chargeCompletionEpochMilliseconds: Long? = null,
)

object DeviceStateCollector {
    fun read(context: Context): DeviceStateSnapshot {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val snapshot = fromIntent(battery)
        val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val remaining = if (snapshot.isCharging && status != BatteryManager.BATTERY_STATUS_FULL)
            runCatching { context.getSystemService(BatteryManager::class.java)?.computeChargeTimeRemaining() }.getOrNull() else null
        return snapshot.copy(chargeCompletionEpochMilliseconds = chargeCompletion(System.currentTimeMillis(), remaining, snapshot.isCharging, status == BatteryManager.BATTERY_STATUS_FULL))
    }

    fun chargeCompletion(now: Long, remaining: Long?, charging: Boolean, full: Boolean): Long? {
        if (!charging || full || remaining == null || remaining !in 1..172_800_000L) return null
        return runCatching { Math.addExact(now, remaining) }.getOrNull()?.takeIf { it > 0 }
    }
    fun fromIntent(battery: Intent?): DeviceStateSnapshot {
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val percent = if (level >= 0 && scale > 0) ((level * 100f) / scale).toInt().coerceIn(0, 100) else null
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        return DeviceStateSnapshot(percent, charging)
    }
}
