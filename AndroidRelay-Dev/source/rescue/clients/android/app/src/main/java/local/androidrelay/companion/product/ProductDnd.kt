package local.androidrelay.companion.product

import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import org.json.JSONObject

object ProductDnd {
    private val filters = mapOf("off" to NotificationManager.INTERRUPTION_FILTER_ALL,
        "priority" to NotificationManager.INTERRUPTION_FILTER_PRIORITY,
        "alarms" to NotificationManager.INTERRUPTION_FILTER_ALARMS,
        "none" to NotificationManager.INTERRUPTION_FILTER_NONE)
    fun status(context: Context): JSONObject {
        val manager = context.getSystemService(NotificationManager::class.java)
        val actual = filters.entries.firstOrNull { it.value == manager.currentInterruptionFilter }?.key ?: "unknown"
        val requested = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).getString("dnd.mode", null)
        return JSONObject().put("granted", manager.isNotificationPolicyAccessGranted)
            .put("mode", requested ?: actual).put("actual", actual)
    }
    fun set(context: Context, mode: String): JSONObject {
        val filter = filters[mode] ?: error("unsupported")
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.isNotificationPolicyAccessGranted) return status(context)
        manager.setInterruptionFilter(filter)
        context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).edit().putString("dnd.mode", mode).apply()
        ProductSignals.changed()
        return status(context)
    }
}

class DndSettingsActivity : local.androidrelay.companion.LocalizedActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!ProductSettings(this).connected) { finish(); return }
        startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
        finish()
    }
}
