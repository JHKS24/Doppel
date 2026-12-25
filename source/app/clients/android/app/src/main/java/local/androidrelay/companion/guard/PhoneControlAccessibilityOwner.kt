package local.androidrelay.companion.guard

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

internal object PhoneControlAccessibilityOwner {
    private val main = Handler(Looper.getMainLooper())
    private val actions = mapOf("back" to AccessibilityService.GLOBAL_ACTION_BACK,
        "home" to AccessibilityService.GLOBAL_ACTION_HOME,
        "recents" to AccessibilityService.GLOBAL_ACTION_RECENTS,
        "screenSleep" to AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN)
    fun state(context: Context): JSONObject {
        val (service, result) = onMain {
        val service = GuardRuntime.service
        val locked = locked(context)
        val available = service?.let { owner -> actions.filter { (command, action) ->
            allowedWhileLocked(command, locked) && (Build.VERSION.SDK_INT < 30 || owner.systemActions.any { it.id == action })
        }.keys } ?: emptySet()
        service to JSONObject().put("accessibility", service != null).put("locked", locked).put("actions", JSONArray(available))
        }
        val observed = service?.let { AccidentalTouchProtection.observe(it, result.getBoolean("locked")) }
        check(service === GuardRuntime.service) { "permission" }
        return result.put("accidentalTouchProtection", observed ?: JSONObject.NULL)
    }
    fun secureButtons(context: Context): JSONObject =
        (GuardRuntime.service?.let { SecurePromptButtons.observe(it, locked(context)) }
            ?: SecurePromptButtons.Reading(0, 0, emptyList())).wire()
    fun execute(context: Context, command: String): JSONObject = onMain {
        val action = actions[command] ?: error("unsupported_operation")
        val service = checkNotNull(GuardRuntime.service) { "permission" }
        check(allowedWhileLocked(command, locked(context))) { "permission" }
        if (Build.VERSION.SDK_INT >= 30) check(service.systemActions.any { it.id == action }) { "unsupported_operation" }
        check(service.performGlobalAction(action)) { "unavailable" }
        JSONObject().put("dispatched", true)
    }
    internal fun allowedWhileLocked(command: String, locked: Boolean) = !locked || command != "recents"
    private fun locked(context: Context) = context.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked != false
    private fun <T> onMain(work: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return work()
        val task = FutureTask(work); main.post(task)
        try { return task.get(1000, TimeUnit.MILLISECONDS) }
        catch (error: Exception) { task.cancel(false); throw (error.cause as? Exception ?: error) }
    }
}
