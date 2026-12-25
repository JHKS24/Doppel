package local.androidrelay.companion.adb

import android.content.Context
import android.content.SharedPreferences
import android.database.ContentObserver
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import local.androidrelay.companion.guard.GuardClient
import local.androidrelay.companion.product.ProductScreenGuardStatus
import local.androidrelay.companion.product.ProductSignals
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal object DebuggingPause {
    const val APP_IN_USE = "appInUse"
    const val PLAN = "debuggingPause"
    const val FRONT = "debugging_pause_front"
    const val HOME = "debugging_pause_home"
    const val UNBOUND = "debugging_pause_unbound"
    private const val ENABLED = "enabled"
    private const val APPS = "apps"
    private const val BEFORE = "before"
    private const val BOOT = "boot"
    private const val DEVELOPER = "developer"
    private const val VERIFY_SECONDS = 10L
    private val worker = Executors.newSingleThreadScheduledExecutor { Thread(it, "debugging-pause").apply { isDaemon = true } }
    private var current: DebuggingPauseRecord? = null
    private var watching = false
    private var watcher: Pair<IBinder, IBinder.DeathRecipient>? = null

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences("debugging_pause.v1", Context.MODE_PRIVATE)
    private fun developer(context: Context) =
        Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1
    private fun boot(context: Context) = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)

    @Synchronized private fun record(context: Context): DebuggingPauseRecord = current ?: run {
        val app = context.applicationContext
        val saved = prefs(app)
        DebuggingPauseRecord(
            read = { Settings.Global.getInt(app.contentResolver, it, 0) == 1 },
            write = { key, value -> Settings.Global.putInt(app.contentResolver, key, if (value) 1 else 0) },
            load = { saved.getStringSet(BEFORE, null).orEmpty().toSet() },
            save = {
                val edit = saved.edit().putStringSet(BEFORE, it).putInt(BOOT, boot(app))
                if (saved.getStringSet(BEFORE, null).isNullOrEmpty()) edit.putBoolean(DEVELOPER, developer(app))
                edit.commit()
            },
        ).also { current = it }
    }

    fun enabled(context: Context) = prefs(context).getBoolean(ENABLED, false)
    fun apps(context: Context): Set<String> = prefs(context).getStringSet(APPS, null).orEmpty().toSet()
    private fun plan(context: Context) = if (enabled(context)) apps(context) else emptySet()

    fun active(context: Context) = record(context).active()
    fun holds(context: Context, key: String) = record(context).holds(key)
    fun blocked(context: Context): String? = APP_IN_USE.takeIf { record(context).holdsAny() }
    fun automatic(context: Context, key: String, turnOn: () -> Boolean) = record(context).automatic(key, turnOn)
    fun person(context: Context, keys: Set<String>) = record(context).person(keys)
    fun observed(context: Context) = record(context).observed()

    fun setEnabled(context: Context, value: Boolean) {
        prefs(context).edit().putBoolean(ENABLED, value).apply()
        changed(context)
    }
    fun setApp(context: Context, packageName: String, chosen: Boolean) {
        val apps = apps(context)
        prefs(context).edit().putStringSet(APPS, if (chosen) apps + packageName else apps - packageName).apply()
        changed(context)
    }
    private fun changed(context: Context) {
        val app = context.applicationContext
        worker.execute {
            restore(app)
            if (enabled(app)) watch(app)
            tell(app)
        }
    }

    fun start(context: Context) {
        val app = context.applicationContext
        worker.execute {
            if (!enabled(app) && !record(app).holdsAny()) return@execute
            watch(app)
            settle(app)
            tell(app)
            if (active(app)) verify(app)
        }
    }
    fun installed(context: Context): Int = apps(context).count {
        runCatching { context.packageManager.getApplicationInfo(it, 0) }.isSuccess
    }
    fun serviceOn(context: Context) = ProductScreenGuardStatus.serviceEnabled(
        Settings.Secure.getInt(context.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0),
        Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES))
    private fun settle(context: Context) {
        if (!active(context)) return
        if (plan(context).isEmpty() || !serviceOn(context) || prefs(context).getInt(BOOT, -1) != boot(context)) restore(context)
    }
    @Synchronized private fun watch(context: Context) {
        if (watching) return
        watching = true
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) = unbound(context)
        }
        listOf(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, Settings.Secure.ACCESSIBILITY_ENABLED).forEach {
            context.contentResolver.registerContentObserver(Settings.Secure.getUriFor(it), false, observer)
        }
    }
    private fun words(context: Context, inside: Boolean = active(context)): String =
        JSONObject().put("apps", JSONArray(plan(context))).put("inside", inside).toString()
    private fun tell(context: Context): Boolean {
        while (serviceOn(context)) {
            val inside = active(context)
            val connected = runCatching { GuardClient.callAsync(context, PLAN, words(context, inside)).get().optBoolean("connected") }
                .getOrDefault(false)
            if (!connected || active(context) == inside) return connected
        }
        return false
    }
    private fun verify(context: Context) {
        worker.schedule({
            settle(context)
            if (active(context) && !tell(context)) restore(context)
        }, VERIFY_SECONDS, TimeUnit.SECONDS)
    }
    @Synchronized private fun follow(context: Context, binder: IBinder?) {
        watcher?.let { (old, recipient) -> runCatching { old.unlinkToDeath(recipient, 0) } }
        watcher = null
        if (binder == null) return
        val recipient = IBinder.DeathRecipient { unbound(context) }
        if (runCatching { binder.linkToDeath(recipient, 0) }.isSuccess) watcher = binder to recipient else unbound(context)
    }

    fun bound(context: Context, reply: Bundle) {
        settle(context)
        if (plan(context).isNotEmpty()) reply.putString(PLAN, words(context))
    }
    fun unbound(context: Context) {
        val app = context.applicationContext
        if (active(app)) verify(app)
    }
    fun front(context: Context, packageName: String, guard: IBinder?): Boolean {
        val app = context.applicationContext
        if (packageName !in plan(app)) return false
        val turnedOff = record(app).front()
        ConnectionDebugging.initialize(app)
        follow(app, guard)
        if (turnedOff.isNotEmpty()) published()
        return true
    }
    fun restore(context: Context) {
        val record = record(context)
        if (!record.active()) return
        follow(context, null)
        val turnedOffSince = prefs(context).getBoolean(DEVELOPER, false) && !developer(context)
        if (record.home(allowed = !turnedOffSince).isNotEmpty()) published()
    }
    private fun published() { ProductSignals.changed(); ProductSignals.localChanged() }
}
