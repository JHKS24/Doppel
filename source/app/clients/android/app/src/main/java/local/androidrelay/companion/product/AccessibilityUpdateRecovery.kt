package local.androidrelay.companion.product

import android.Manifest
import android.app.ActivityManager
import android.app.Application
import android.app.ApplicationExitInfo
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityManager
import local.androidrelay.companion.RelayIdentity
import local.androidrelay.companion.guard.GuardProviderRefusal
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors

internal object AccessibilityUpdateRecovery {
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "accessibility-update-recovery") }
    private var pending: CompletableFuture<Unit>? = null
    private var reported = emptySet<String>()
    private var application: Context? = null
    private var history: AccessibilityGrantHistory? = null
    private val historyLock = Any()
    private fun prefs(context: Context) = context.getSharedPreferences("accessibility-update-recovery.v1", Context.MODE_PRIVATE)
    private fun read(context: Context) = Settings.Secure.getString(context.contentResolver,
        Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES).orEmpty()

    @Synchronized fun install(context: Context) {
        val app = context.applicationContext
        if (Application.getProcessName() != app.packageName || application != null) return
        application = app
        observe(app)
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                observe(app)
                ensure(app)
            }
        }
        app.contentResolver.registerContentObserver(Settings.Secure.getUriFor(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES), false, observer)
        app.contentResolver.registerContentObserver(Settings.Secure.getUriFor(Settings.Secure.ACCESSIBILITY_ENABLED), false, observer)
        if (Build.VERSION.SDK_INT >= 33) app.getSystemService(AccessibilityManager::class.java)
            .addAccessibilityServicesStateChangeListener(app.mainExecutor) { ensure(app) }
        ensure(app)
    }

    fun macArrived() { application?.let(::ensure) }

    private fun clearReceipt(context: Context) {
        check(prefs(context).edit().remove("restoreBefore").remove("restoreRemoved").commit()) { "unavailable" }
    }

    private fun observe(context: Context, bound: Set<String> = emptySet()): AccessibilityGrantHistory = synchronized(historyLock) {
        val preferences = prefs(context)
        val state = history ?: AccessibilityGrantHistory(AccessibilityRebindPlan.owned.mapNotNull { component ->
            preferences.getLong("hadOn:$component", 0).takeIf { it > 0 }?.let { component to it }
        }.toMap()).also { history = it }
        val enabled = read(context)
        val before = preferences.getString("restoreBefore", null)
        val removed = preferences.getString("restoreRemoved", null)
        val ownRemoval = if (before != null && removed != null && AccessibilityRebindPlan.equivalent(enabled, removed))
            AccessibilityRebindPlan.receiptTargets(before, removed) else emptySet()
        val previouslyRemembered = state.hadOn.keys
        state.observe(enabled, bound, System.currentTimeMillis(), ownRemoval)
        val revoked = previouslyRemembered - state.hadOn.keys
        val persisted = state.persisted(enabled)
        val edit = preferences.edit()
        var changed = false
        AccessibilityRebindPlan.owned.forEach { component ->
            val saved = preferences.getLong("hadOn:$component", 0)
            val next = persisted[component] ?: 0
            if (saved != next) {
                changed = true
                if (next > 0) edit.putLong("hadOn:$component", next) else edit.remove("hadOn:$component")
            }
        }
        if (before != null && revoked.any { it in AccessibilityRebindPlan.receiptTargets(before, removed) }) {
            edit.remove("restoreBefore").remove("restoreRemoved"); changed = true
        }
        if (changed) check(edit.commit()) { "unavailable" }
        state
    }

    fun serviceBound(context: Context, component: String) {
        check(component in AccessibilityRebindPlan.owned) { "permission" }
        observe(context, setOf(component))
    }

    fun afterServiceDisable(context: Context, component: String, before: String) {
        AccessibilityRebindPlan.completedRemoval(before, component, read(context))
        worker.execute {
            try {
                synchronized(historyLock) {
                    val plan = AccessibilityRebindPlan.completedRemoval(before, component, read(context))
                    check(prefs(context).edit().putString("restoreBefore", plan.before).putString("restoreRemoved", plan.removed).commit()) { "unavailable" }
                }
                ensure(context)
            } catch (_: Exception) { Log.w("RelayAccessibility", "update_rebind_failed:accessibility_required") }
        }
    }

    fun notifyBound(context: Context): Bundle? =
        context.contentResolver.call(Uri.parse("content://${RelayIdentity.bridgeAuthority}"), "accessibility_bound",
            RelayIdentity.component("guard.GuardAccessibilityService"), null)

    fun notifyDisabled(context: Context, before: String) {
        context.contentResolver.call(Uri.parse("content://${RelayIdentity.bridgeAuthority}"), "accessibility_after_disable",
            RelayIdentity.component("guard.GuardAccessibilityService"), Bundle().apply { putString("before", before) })
    }

    private fun bound(context: Context): Set<String> =
        if (ProductScreenGuardStatus.read(context).optBoolean("accessibilityReady")) AccessibilityRebindPlan.owned else emptySet()

    private data class ExitEvidence(val at: Long?, val confirmed: Boolean?)
    private fun exitEvidence(context: Context): ExitEvidence {
        if (Build.VERSION.SDK_INT < 30) return ExitEvidence(null, false)
        val manager = context.getSystemService(ActivityManager::class.java)
        val exit = manager.getHistoricalProcessExitReasons(context.packageName, 0, 0)
            .filter { it.processName == Application.getProcessName() }.maxByOrNull { it.timestamp }
            ?: return ExitEvidence(null, false)
        val forcedStart = if (Build.VERSION.SDK_INT >= 35 && exit.reason == ApplicationExitInfo.REASON_USER_REQUESTED)
            manager.getHistoricalProcessStartReasons(0).firstOrNull {
                it.pid == Process.myPid() && it.processName == Application.getProcessName()
            }?.wasForceStopped() else false
        return ExitEvidence(exit.timestamp, AccessibilityExitRecovery.confirmed(exit.reason, forcedStart, Build.VERSION.SDK_INT))
    }

    @Synchronized private fun takeReported(): Set<String> = reported.also { reported = emptySet() }

    @Synchronized fun ensure(context: Context, failed: Set<String> = emptySet()): CompletableFuture<Unit> {
        val app = context.applicationContext
        if (Application.getProcessName() != app.packageName) return CompletableFuture.completedFuture(Unit)
        pending?.takeIf { !it.isDone }?.let { reported = reported + failed; return it }
        reported = failed
        val result = CompletableFuture<Unit>().also { pending = it }
        worker.execute {
            var changed = false
            var repaired = emptySet<String>()
            try {
                val preferences = prefs(app)
                fun read() = read(app)
                fun saveReceipt(plan: AccessibilityRebindPlan) {
                    check(preferences.edit().putString("restoreBefore", plan.before).putString("restoreRemoved", plan.removed).commit()) { "unavailable" }
                }
                fun write(value: String): Boolean {
                    val canWrite = app.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED
                    val shell = if (canWrite) null else local.androidrelay.companion.adb.RetainedShellBrokerOwner.accessibilitySettingsWriter(app)
                    return synchronized(historyLock) {
                        observe(app)
                        val before = preferences.getString("restoreBefore", null) ?: error("settings_changed")
                        val removed = preferences.getString("restoreRemoved", null)
                        val restoring = AccessibilityRebindPlan.equivalent(value, before)
                        val expected = if (restoring) removed ?: before
                            else if (removed != null && AccessibilityRebindPlan.equivalent(value, removed)) before
                            else error("settings_changed")
                        val written = if (canWrite) AccessibilityRebindPlan.writeOwned(expected, value, true, ::read) {
                            Settings.Secure.putString(app.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, it)
                        } else checkNotNull(shell)(expected, value)
                        if (written) {
                            changed = true
                            if (restoring) check(preferences.edit().remove("restoreRemoved").commit()) { "unavailable" }
                        }
                        written
                    }
                }
                fun awaitBound(targets: Set<String>) {
                    val expected = targets.map(AccessibilityRebindPlan::canonical).toSet()
                    repeat(30) {
                        val connected = bound(app)
                        observe(app, connected)
                        if (connected.containsAll(expected)) {
                            Log.i("RelayAccessibility", "update_rebind_ready count=${expected.size}")
                            return
                        }
                        Thread.sleep(100)
                    }
                    throw GuardProviderRefusal("accessibility_required")
                }
                fun repairBinding(expected: Set<String> = emptySet(), failures: Set<String> = takeReported()) {
                    val plan = AccessibilityRebindPlan.waitForSystemBind({ observe(app); read() }, { bound(app) },
                        Settings.Secure.getInt(app.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0) == 1, failures)
                    if (plan != null) {
                        synchronized(historyLock) {
                            observe(app)
                            check(AccessibilityRebindPlan.equivalent(read(), plan.before)) { "settings_changed" }
                            saveReceipt(plan)
                        }
                        plan.run(::read, ::write) { Thread.sleep(350) }
                        awaitBound(plan.targets)
                        repaired = repaired + plan.targets.map(AccessibilityRebindPlan::canonical)
                        clearReceipt(app)
                    } else if (expected.isNotEmpty()) awaitBound(expected)
                    else observe(app, bound(app))
                }
                fun recoverReceipt(): Boolean {
                    val receipt = synchronized(historyLock) {
                        observe(app)
                        val before = preferences.getString("restoreBefore", null) ?: return false
                        val removed = preferences.getString("restoreRemoved", null)
                        val current = read()
                        if (AccessibilityRebindPlan.receiptConflicts(before, removed, current)) {
                            observe(app).forget(AccessibilityRebindPlan.receiptTargets(before, removed) - AccessibilityRebindPlan.entries(current))
                            clearReceipt(app)
                            observe(app)
                            return false
                        }
                        Triple(before, removed, current)
                    }
                    val targets = AccessibilityRebindPlan.receiptTargets(receipt.first, receipt.second)
                    AccessibilityRebindPlan.recoverReceipt(receipt.first, receipt.second, receipt.third, ::write,
                        { clearReceipt(app) }, { repairBinding(targets) })
                    return true
                }
                observe(app)
                if (!recoverReceipt()) {
                    val connected = bound(app)
                    val missing = synchronized(historyLock) {
                        val state = observe(app, connected)
                        state.hadOn.keys - AccessibilityRebindPlan.entries(read())
                    }
                    if (missing.isNotEmpty()) {
                        val evidence = exitEvidence(app)
                        val restoration = synchronized(historyLock) {
                            val state = observe(app)
                            if (evidence.confirmed == false) state.forget(missing)
                            AccessibilityRebindPlan.restoreMissing(read(), state.hadOn,
                                evidence.at.takeIf { evidence.confirmed == true })?.also(::saveReceipt)
                        }
                        if (restoration == null) throw GuardProviderRefusal("accessibility_required")
                        recoverReceipt()
                    } else repairBinding()
                }
                val late = takeReported() - repaired
                if (late.isNotEmpty()) repairBinding(failures = late)
                result.complete(Unit)
            } catch (error: Exception) {
                val reason = when {
                    error is GuardProviderRefusal -> error.message!!
                    error is SecurityException || error.message in setOf("phone_permission", "permission", "settings_write") -> "phone_permission"
                    error.message == "settings_changed" -> "accessibility_required"
                    else -> "unavailable"
                }
                Log.w("RelayAccessibility", "update_rebind_failed:$reason")
                result.completeExceptionally(GuardProviderRefusal(reason))
            } finally { if (changed) ProductSignals.changed() }
        }
        return result
    }
}

internal object AccessibilityExitRecovery {
    fun confirmed(reason: Int, currentProcessWasForceStopped: Boolean?, sdk: Int): Boolean? = when {
        sdk >= 34 && reason == ApplicationExitInfo.REASON_PACKAGE_UPDATED -> true
        sdk >= 35 && reason == ApplicationExitInfo.REASON_USER_REQUESTED -> currentProcessWasForceStopped
        else -> false
    }
}
