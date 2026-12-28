package local.androidrelay.companion.guard

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.FutureTask
import java.util.concurrent.ExecutionException
import java.util.concurrent.atomic.AtomicBoolean

object GuardRuntime {
    private val lease = GuardLease(SystemClock::elapsedRealtime) { UUID.randomUUID().toString() }
    private val surfaceSafety = GuardSurfaceSafety { reason, id -> release(reason, id) }
    private val releasePolicy = GuardReleasePolicy()
    private val main = Handler(Looper.getMainLooper())
    @Volatile var service: GuardAccessibilityService? = null
    @Volatile private var surface: GuardSurface? = null
    private val effects = AtomicBoolean(false)
    private val effectsLock = Any()
    private var effectsSession: String? = null
    private val releaseLog = GuardReleaseLog()
    @Volatile private var logContext: Context? = null
    private val firstRead = GuardFirstRead()

    fun allowed(context: Context) = context.getSharedPreferences("screen-guard.v1", Context.MODE_PRIVATE).getBoolean("allowed", true)
    fun setAllowed(context: Context, value: Boolean) {
        check(context.getSharedPreferences("screen-guard.v1", Context.MODE_PRIVATE).edit().putBoolean("allowed", value).commit())
        if (!value) release("disabled")
    }
    private fun directRelease(context: Context): GuardDirectRelease {
        val store = context.getSharedPreferences("screen-guard.v1", Context.MODE_PRIVATE)
        return GuardDirectRelease({ store.getString("directRelease", null) },
            { if (!store.edit().putString("directRelease", it).commit()) android.util.Log.e("ScreenGuard", "Cannot save direct release") })
    }
    fun prepare(context: Context): JSONObject = withFreshCallState {
        check(allowed(context)) { "guard_disabled" }
        if (Build.VERSION.SDK_INT < 34) error("unsupported_android")
        val owner = service ?: error("accessibility_required")
        val keyguard = context.getSystemService(android.app.KeyguardManager::class.java)
        check(!keyguard.isDeviceLocked && !keyguard.isKeyguardLocked) { "unlock_required" }
        check(!context.getSystemService(android.view.accessibility.AccessibilityManager::class.java).isTouchExplorationEnabled) { "accessibility_conflict" }
        val event = "prepare instance=${System.identityHashCode(owner)}"
        GuardLog.write(context, event)
        android.util.Log.i("ScreenGuard", event)
        owner.requireSafeStart()
        val state = synchronized(effectsLock) {
            restoreEffects()
            lease.prepare().also {
                effectsSession = it.session
                logContext = context.applicationContext
                releaseLog.begin(it.session)
                owner.startWatchdog()
            }
        }
        try {
            directRelease(context).begin()
            val ownedSurface = GuardSurface(owner,
                onInvalidated = { surfaceSafety.invalidated(state.session) },
                onGuidanceChanged = { visible ->
                    if (state.session == protectedSession()) GuardPanelBridge.guidance(visible) { ok ->
                        if (!ok) release("panel_power_unavailable", state.session)
                    }
                })
            synchronized(effectsLock) {
                requirePreparing(state.session)
                surface = ownedSurface
            }
            ownedSurface.prepare()
            requirePreparing(state.session)
            GuardLog.write(context, "preparing")
            status(context).put("session", state.session).put("apkPath", context.applicationInfo.sourceDir)
                .put("physicalRootProbe", android.os.Build.MANUFACTURER.equals("samsung", ignoreCase = true)
                    && android.os.Build.VERSION.SDK_INT >= 34)
        } catch (error: Exception) { release("setup_failed", state.session); throw error }
    }
    fun surface(id: String): Bundle = onMain(id) {
        val current = lease.snapshot()
        check(id == current.session && current.phase == GuardLease.Phase.PREPARING) { "stale_session" }
        checkNotNull(surface).geometry()
    }
    fun bindWindowMetadata(id: String, bridge: android.os.IBinder) = synchronized(effectsLock) {
        val state = lease.snapshot()
        check(state.session == id && state.phase == GuardLease.Phase.PREPARING) { "stale_session" }
        GuardWindowEvidence.bind(id, bridge)
    }
    fun bindPanelPower(id: String, bridge: android.os.IBinder) = onMain(id) {
        val state = lease.snapshot()
        check(state.session == id && state.phase == GuardLease.Phase.PREPARING) { "stale_session" }
        GuardPanelBridge.bind(id, bridge)
    }
    fun bindPhysicalInput(id: String, bridge: android.os.IBinder): android.os.IBinder = onMain(id) {
        val state = lease.snapshot()
        check(state.session == id && state.phase == GuardLease.Phase.PREPARING) { "stale_session" }
        GuardPhysicalInputBridge.bind(id, bridge)
    }
    fun physicalMotion(id: String, action: Int, time: Long, x: Float, y: Float, count: Int) {
        val state = lease.snapshot()
        if (state.session != id || !GuardPhysicalInputBridge.active) return
        if (state.phase == GuardLease.Phase.PREPARING || state.phase == GuardLease.Phase.VERIFYING) {
            if (GuardSetupTouch.cancels(state.phase, action)) release(GuardSetupTouch.REASON, id)
        } else if (state.phase == GuardLease.Phase.ACTIVE) service?.onPhysicalMotion(action, time, x, y, count)
    }
    fun panelActive(context: Context, id: String): JSONObject = onMain(id) {
        check(protectedSession() == id && !isVerifying()) { "stale_session" }
        GuardPanelBridge.activate(id)
        if (instructionsVisible()) GuardPanelBridge.guidance(true) { ok ->
            if (!ok) release("panel_power_unavailable", id)
        }
        GuardLog.write(context, "panel_off_confirmed")
        status(context)
    }
    fun cover(context: Context, id: String): JSONObject = withFreshCallState(id) {
        requirePreparing(id)
        val owner = service ?: error("accessibility_required")
        owner.requireSafeStart()
        check(allowed(context)) { "guard_disabled" }
        owner.enablePhysicalFilter()
        effects.set(true)
        lease.cover(id)
        checkNotNull(surface).showBlackCover()
        owner.showGuardNotification()
        GuardLog.write(context, "verifying")
        status(context)
    }
    fun arm(context: Context, id: String): JSONObject = withFreshCallState(id) {
        requirePreparing(id)
        val owner = service ?: error("accessibility_required")
        owner.requireSafeStart()
        check(allowed(context)) { "guard_disabled" }
        owner.enablePhysicalFilter()
        effects.set(true)
        val state = lease.arm(id, captureExcluded = true, inputReady = true)
        if (state.phase != GuardLease.Phase.ACTIVE) { restoreEffects(id); error("stale_session") }
        GuardLog.write(context, "protected")
        status(context)
    }
    fun pulse(context: Context, id: String, sequence: Long): JSONObject {
        try { lease.pulse(id, sequence) } catch (error: Exception) {
            tick(context)
            val current = lease.snapshot()
            if (current.session == id && current.phase == GuardLease.Phase.RELEASED) return status(context)
            throw error
        }
        return status(context)
    }
    fun release(reason: String, id: String? = null) {
        val current = if (id == null) lease.release(reason) else lease.stop(id, reason)
        if (current.phase == GuardLease.Phase.RELEASED) {
            logContext?.let { logRelease(it, current) }
            restoreEffects(current.session)
        }
    }
    fun configurationChanged(context: Context) {
        val id = lease.snapshot().session
        main.post {
            val state = lease.snapshot()
            if (state.session != id) return@post
            surfaceSafety.configurationChanged(id) {
                if (state.phase == GuardLease.Phase.PREPARING || state.phase == GuardLease.Phase.VERIFYING)
                    surface?.captureGeometryUnchanged() == true
                else surface?.updateDisplay() == true
            }
        }
    }
    fun continuityProbe(context: Context, id: String, visible: Boolean): JSONObject = withFreshCallState(id) {
        val state = lease.snapshot()
        check(state.session == id && state.phase == GuardLease.Phase.ACTIVE) { "stale_session" }
        checkNotNull(service).requireSafeStart()
        check(allowed(context) && surface?.updateDisplay() == true) { "stale_session" }
        if (!visible) lease.renew(id)
        GuardLog.write(context, if (visible) "handoff_check" else "handoff_verified")
        status(context)
    }
    fun tick(context: Context) {
        val before = lease.snapshot()
        if (before.phase in setOf(GuardLease.Phase.PREPARING, GuardLease.Phase.VERIFYING, GuardLease.Phase.ACTIVE)) {
            service?.callInterruption()?.let { release(it, before.session) }
        }
        val current = lease.snapshot()
        if (current.phase == GuardLease.Phase.RELEASED) {
            logRelease(context, current)
            restoreEffects(current.session)
        }
        if (effects.get() && service == null) release("service_lost")
    }
    private fun logRelease(context: Context, current: GuardLease.Snapshot) {
        releaseLog.claim(current)?.let { reason ->
            rememberRelease(context, current.session, reason)
            runCatching { GuardLog.write(context, reason) }
        }
    }
    private fun rememberRelease(context: Context, id: String, reason: String) {
        runCatching { directRelease(context).ended(id, reason) }
            .onFailure { android.util.Log.e("ScreenGuard", "Cannot record direct release", it) }
    }
    internal fun remainingLeaseMilliseconds(): Long = lease.snapshot().remainingMs
    fun isProtected(): Boolean = protectedSession() != null
    fun isVerifying(): Boolean = lease.snapshot().phase == GuardLease.Phase.VERIFYING
    fun claimReleasePower(context: Context, id: String, action: String): JSONObject = withFreshCallState(id) {
        check(releasePolicy.claim(lease.snapshot(), id, action)) { "stale_session" }
        if (context.checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("phone_permission_revoked")
        }
        checkNotNull(service).requireSafeStart(minimumSdk = 0)
        restoreEffects(id)
        if (action == "lock") {
            check(service?.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN) == true) { "unavailable" }
        }
        status(context).put("ok", true)
    }
    fun protectedSession(): String? = lease.snapshot().takeIf {
        it.phase == GuardLease.Phase.ACTIVE || it.phase == GuardLease.Phase.VERIFYING
    }?.session
    fun instructionsVisible(): Boolean = surface?.view?.instructionsVisible == true
    fun revealInstructions(): Boolean = surface?.view?.revealInstructions() == true
    fun progress(value: Float, dragging: Boolean) { surface?.view?.updateDrag(value, dragging) }
    fun completeEscape() {
        val id = protectedSession() ?: return
        logContext?.let { rememberRelease(it, id, "drag") }
        surface?.view?.completeEscape()
        main.postDelayed({ release("drag", id) }, 150)
    }
    fun status(context: Context): JSONObject {
        firstRead.once { runCatching { directRelease(context).recall(lease) } }
        val value = lease.snapshot()
        return JSONObject().put("version", GuardLease.VERSION).put("phase", value.phase.name.lowercase())
            .put("lastReleaseReason", value.lastReleaseReason.wire)
            .put("reason", value.reason).put("session", value.session).put("remainingMs", value.remainingMs)
            .put("sequence", value.sequence).put("allowed", allowed(context)).put("accessibilityReady", service != null)
            .put("sdkReady", android.os.Build.VERSION.SDK_INT >= 34)
            .put("windowMetadataReady", service?.windowMetadataReady() == true)
            .put("keyguardShowing", context.getSystemService(android.app.KeyguardManager::class.java).let { it.isDeviceLocked || it.isKeyguardLocked })
            .put("phonePermissionGranted", context.checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) == android.content.pm.PackageManager.PERMISSION_GRANTED)
            .put("callActive", service?.callInterruption() == "call")
            .put("panelPowerActive", GuardPanelBridge.active)
            .put("physicalPanelOff", GuardPanelBridge.active && GuardPanelBridge.confirmedDark)
            .put("physicalInputActive", GuardPhysicalInputBridge.active)
            .put("guidanceVisible", instructionsVisible())
    }
    private fun requirePreparing(id: String) {
        val current = lease.snapshot()
        check(id == current.session && (current.phase == GuardLease.Phase.PREPARING ||
            current.phase == GuardLease.Phase.VERIFYING)) { "stale_session" }
    }
    private fun restoreEffects(id: String? = null) = synchronized(effectsLock) {
        if (id != null && effectsSession != id) return@synchronized
        GuardWindowEvidence.clear()
        GuardPhysicalInputBridge.clear()
        service?.stopWatchdog()
        val previous: GuardSurface?
        effectsSession = null
        if (!effects.getAndSet(false) && surface == null) return@synchronized
        previous = surface; surface = null
        try { previous?.detach() } catch (_: Exception) { service?.let { GuardLog.write(it, "detach_failed") } }
        GuardPanelBridge.clear()
        service?.disablePhysicalFilter()
        service?.removeGuardNotification()
        main.post {
            try { previous?.close() } catch (_: Exception) { service?.let { GuardLog.write(it, "surface_cleanup_failed") } }
        }
    }
    internal fun post(action: () -> Unit) { main.post(action) }
    private fun <T> withFreshCallState(id: String? = null, action: () -> T): T {
        val owner = service ?: error("accessibility_required")
        return try { owner.withFreshCallState {
            check(service === owner) { "accessibility_required" }
            action()
        } } catch (error: IllegalStateException) {
            if (id != null) release(error.message?.takeIf { it in GuardProvider.reasons } ?: "setup_failed", id)
            throw error
        } catch (error: ExecutionException) {
            if (id != null && error.cause?.message !in setOf("already_active", "stale_session"))
                release(error.cause?.message?.takeIf { it in GuardProvider.reasons } ?: "setup_failed", id)
            throw (error.cause as? Exception ?: IllegalStateException("unavailable", error))
        }
    }
    private fun <T> onMain(id: String? = null, action: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return action()
        val future = FutureTask(action)
        main.post(future)
        return try { future.get() }
        catch (error: ExecutionException) {
            if (id != null && error.cause?.message !in setOf("already_active", "stale_session")) release("setup_failed", id)
            throw (error.cause as? Exception ?: IllegalStateException("unavailable", error))
        }
    }
}
