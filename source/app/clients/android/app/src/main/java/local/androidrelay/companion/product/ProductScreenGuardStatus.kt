package local.androidrelay.companion.product

import local.androidrelay.companion.RelayIdentity

import android.content.Context
import android.os.Build
import android.provider.Settings
import local.androidrelay.companion.guard.GuardClient
import local.androidrelay.companion.guard.GuardReleaseReason
import org.json.JSONObject
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal object ProductScreenGuardStatus {
    private val worker = ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(1),
        { task -> Thread(task, "screen-guard-status").apply { isDaemon = true } })

    fun read(context: Context): JSONObject = read(
        serviceEnabled = serviceEnabled(context),
        sdkReady = Build.VERSION.SDK_INT >= 34
    ) { GuardClient.call(context, "status") }

    fun serviceEnabled(context: Context): Boolean = serviceEnabled(
        Settings.Secure.getInt(context.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0),
        Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES))

    internal fun serviceEnabled(enabled: Int, services: String?): Boolean = enabled == 1 &&
        services.orEmpty().split(':').any {
            AccessibilityRebindPlan.canonical(it) == RelayIdentity.component("guard.GuardAccessibilityService")
        }

    fun read(serviceEnabled: Boolean = true, sdkReady: Boolean = true, timeoutMs: Long = 500,
             provider: () -> JSONObject): JSONObject = ProductStatusTiming.measure(ProductStatusTiming.Phase.SCREEN_GUARD) {
        val result = JSONObject().put("version", 1).put("allowed", false).put("accessibilityReady", false)
            .put("sdkReady", sdkReady).put("lastReleaseReason", GuardReleaseReason.UNKNOWN.wire)
        if (serviceEnabled && sdkReady) {
            try {
                val pending = worker.submit<JSONObject> { provider() }
                val status = try { pending.get(timeoutMs, TimeUnit.MILLISECONDS) }
                    finally {
                        if (!pending.isDone) {
                            pending.cancel(true)
                            worker.remove(pending as Runnable)
                        }
                    }
                for (key in listOf("allowed", "accessibilityReady", "sdkReady")) {
                    result.put(key, status.opt(key) == true)
                }
                result.put("lastReleaseReason", GuardReleaseReason.fromWire(status.optString("lastReleaseReason", "unknown")).wire)
            } catch (_: Exception) {
            }
        }
        result
    }
}
