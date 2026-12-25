package local.androidrelay.companion.guard

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityWindowInfo
import local.androidrelay.companion.RelayIdentity
import local.androidrelay.companion.adb.DebuggingPause
import org.json.JSONObject
import java.util.concurrent.Executors

internal class DebuggingPauseWatch(private val service: GuardAccessibilityService) {
    private val main = Handler(Looper.getMainLooper())
    private val worker by lazy { Executors.newSingleThreadExecutor { Thread(it, "debugging-pause") } }
    private val alive = Binder()
    private val look = Runnable { visit.look() }
    private val visit: DebuggingPauseVisit = DebuggingPauseVisit(::homeApps, ::shownWindows,
        later = { main.removeCallbacks(look); main.postDelayed(look, it) }, now = SystemClock::elapsedRealtime,
        front = { app, done -> send(DebuggingPause.FRONT, app, done); restNow() },
        leave = { done -> send(DebuggingPause.HOME, null, done); restNow() })

    fun plan(words: String?) {
        val plan = words?.let(::JSONObject) ?: JSONObject()
        val apps = plan.optJSONArray("apps")
        visit.plan((0 until (apps?.length() ?: 0)).map { apps!!.getString(it) }.toSet(), plan.optBoolean("inside"))
        restNow()
    }

    fun rest() { if (visit.on) main.post(::restNow) }
    private fun restNow() = service.restWindows(visit.on && !visit.inside)

    fun event(event: AccessibilityEvent) {
        if (!visit.on || event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        visit.event(event.packageName?.toString() ?: return, event.windowId, event.contentChangeTypes)
    }

    fun unbound() {
        main.removeCallbacks(look)
        if (visit.inside) send(DebuggingPause.UNBOUND, null) { }
        visit.plan(emptySet(), false)
    }

    private fun send(method: String, app: String?, done: (Boolean) -> Unit) {
        worker.execute {
            val success = runCatching {
                service.contentResolver.call(Uri.parse("content://${RelayIdentity.bridgeAuthority}"), method, app,
                    Bundle().apply { putBinder("guard", alive) })?.getBoolean("success") == true
            }.getOrDefault(false)
            main.post { done(success); restNow() }
        }
    }

    private fun shownWindows(): Set<Int> = runCatching {
        service.restWindows(false)
        service.windows.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }.map { it.id }.toSet()
    }.getOrDefault(emptySet())

    private fun homeApps(): Set<String> = homeApps(service.packageManager)

    companion object {
        fun homeApps(packages: PackageManager): Set<String> {
            val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
            val all = packages.queryIntentActivities(home, PackageManager.MATCH_DEFAULT_ONLY)
                .filter { it.priority >= 0 }.map { it.activityInfo.packageName }.toSet()
            val chosen = packages.resolveActivity(home, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo?.packageName
            return if (chosen in all) setOf(chosen!!) else all
        }
    }
}
