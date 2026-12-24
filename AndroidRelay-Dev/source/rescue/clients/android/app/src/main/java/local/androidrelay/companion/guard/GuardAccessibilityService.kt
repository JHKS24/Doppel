package local.androidrelay.companion.guard

import local.androidrelay.companion.UiText

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.InputDevice
import android.view.MotionEvent
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import local.androidrelay.companion.R
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class GuardAccessibilityService : AccessibilityService() {
    private val watchdog = Executors.newSingleThreadScheduledExecutor { Thread(it, "screen-guard-watchdog") }
    private var watchdogTask: java.util.concurrent.ScheduledFuture<*>? = null
    private val windowEvents = GuardWindowEventCoordinator()
    internal val debuggingPause = DebuggingPauseWatch(this)
    private var shadeTitles = emptySet<String>()
    private var runningAppsTitles = emptySet<String>()
    private val drag = EscapeDrag()
    private val touchGuidance = GuardTouchGuidance()
    private val callState = GuardCallState(
        { checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) == android.content.pm.PackageManager.PERMISSION_GRANTED },
        ::isInCall,
        { if (GuardRuntime.service === this) GuardRuntime.release(it) }, android.os.SystemClock::elapsedRealtime)
    @Volatile private var filterEnabled = false
    private fun isInCall(): Boolean {
        if (checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("READ_PHONE_STATE")
        }
        return getSystemService(android.telecom.TelecomManager::class.java).isInCall
    }
    private var installed = false
    @Volatile private var watchdogEnabled = false
    private val infoLock = Any()
    @Volatile private var windowsRested = false
    private var watchdogEpoch = 0L
    private var lastGeometryLog = 0L
    private val mainHandler = Handler(Looper.getMainLooper())
    private val endMetadataTrace = Runnable { setMetadataTrace(0) }
    fun setMetadataTrace(durationMillis: Long) {
        mainHandler.post {
            val duration = durationMillis.coerceIn(0, 120_000)
            mainHandler.removeCallbacks(endMetadataTrace)
            GuardLog.setMetadataTrace(duration)
            synchronized(infoLock) {
                val info = serviceInfo ?: return@post
                info.eventTypes = if (duration > 0) info.eventTypes or AccessibilityEvent.TYPE_WINDOWS_CHANGED
                    else info.eventTypes and AccessibilityEvent.TYPE_WINDOWS_CHANGED.inv()
                serviceInfo = info
            }
            if (duration > 0) mainHandler.postDelayed(endMetadataTrace, duration)
            GuardLog.write(this, "metadata_trace durationMs=$duration")
        }
    }
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_CONFIGURATION_CHANGED) {
                GuardRuntime.configurationChanged(context)
                return
            }
            val reason = when(intent.action) {
                Intent.ACTION_SCREEN_OFF -> "screen_off"
                else -> "system_interruption"
            }
            if (intent.action == Intent.ACTION_SCREEN_OFF) GuardRuntime.release(reason)
        }
    }
    private val callReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == android.telephony.TelephonyManager.ACTION_PHONE_STATE_CHANGED) callState.changed()
        }
    }
    private val explorationListener = AccessibilityManager.TouchExplorationStateChangeListener { enabled ->
        if (enabled) GuardRuntime.release("accessibility_conflict")
    }
    override fun onServiceConnected() {
        super.onServiceConnected()
        GuardRuntime.service = this
        runCatching { local.androidrelay.companion.product.AccessibilityUpdateRecovery.notifyBound(this) }
            .onSuccess { debuggingPause.plan(it?.getString(local.androidrelay.companion.adb.DebuggingPause.PLAN)) }
            .onFailure { GuardLog.write(this, "accessibility_receipt_failed") }
        val event = "service_connected repeat=$installed instance=${System.identityHashCode(this)}"
        GuardLog.write(this, event)
        android.util.Log.i("ScreenGuard", event)
        if (installed) return
        installed = true
        disablePhysicalFilter()
        val filter = IntentFilter().apply { addAction(Intent.ACTION_SCREEN_OFF); addAction(Intent.ACTION_CONFIGURATION_CHANGED) }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else @Suppress("DEPRECATION") registerReceiver(receiver, filter)
        val calls = IntentFilter(android.telephony.TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(callReceiver, calls, Context.RECEIVER_EXPORTED)
        else @Suppress("DEPRECATION") registerReceiver(callReceiver, calls)
        callState.changed()
        getSystemService(AccessibilityManager::class.java).addTouchExplorationStateChangeListener(explorationListener)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, UiText.text("폰 화면 보호"), NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        shadeTitles = notificationShadeTitles()
        runningAppsTitles = systemUITitles(listOf("fgs_manager_dialog_title", "sec_fgs_manager_dialog_title"))
    }
    @Synchronized fun startWatchdog() {
        if (watchdogEnabled) return
        watchdogEnabled = true
        restWindows(false)
        scheduleWatchdog(1, ++watchdogEpoch)
    }
    @Synchronized private fun scheduleWatchdog(delay: Long, epoch: Long) {
        if (!watchdogEnabled || watchdogEpoch != epoch) return
        watchdogTask = watchdog.schedule({
            try {
                GuardRuntime.tick(this)
            } catch (_: Exception) { }
            scheduleWatchdog(minOf(500L, maxOf(1L, GuardRuntime.remainingLeaseMilliseconds())), epoch)
        }, delay, TimeUnit.MILLISECONDS)
    }
    @Synchronized fun stopWatchdog() {
        watchdogEnabled = false
        watchdogEpoch++
        watchdogTask?.cancel(false); watchdogTask = null
        debuggingPause.rest()
    }
    internal fun restWindows(wanted: Boolean) {
        synchronized(infoLock) {
            val rest = wanted && !watchdogEnabled
            if (rest == windowsRested) return
            val info = serviceInfo ?: return
            info.flags = if (rest) info.flags and AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS.inv()
                else info.flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
            serviceInfo = info
            windowsRested = rest
        }
    }
    @Suppress("DEPRECATION") fun requireSafeStart(minimumSdk: Int = 34) {
        check(Build.VERSION.SDK_INT >= minimumSdk) { "unsupported_android" }
        callState.reason(admission = true)?.let { error(it) }
        check(!windowEvents.hasSecurityWindow {
            if (windowMetadataReady()) { restWindows(false); windows.map { it.id }.toSet() } else null
        }) { "system_interruption" }
    }
    internal fun refreshCallState() {
        check(Looper.myLooper() != Looper.getMainLooper()) { "call_state_unavailable" }
        callState.refresh()?.let { error(it) }
    }
    internal fun <T> withFreshCallState(action: () -> T): T {
        check(Looper.myLooper() != Looper.getMainLooper()) { "call_state_unavailable" }
        return callState.refreshAndRun(GuardRuntime::post, action)
    }
    internal fun callInterruption(): String? = callState.reason()
    fun enablePhysicalFilter() {
        if (Build.VERSION.SDK_INT < 34) error("unsupported_android")
        if (GuardPhysicalInputBridge.active) {
            filterEnabled = false; drag.reset(); touchGuidance.reset(); return
        }
        synchronized(infoLock) {
            val info = serviceInfo
            info.motionEventSources = InputDevice.SOURCE_TOUCHSCREEN or InputDevice.SOURCE_STYLUS
            serviceInfo = info
        }
        filterEnabled = true; drag.reset(); touchGuidance.reset()
    }
    fun disablePhysicalFilter() {
        stopWatchdog()
        if (Build.VERSION.SDK_INT < 34) return
        try {
            synchronized(infoLock) {
                val info = serviceInfo ?: return
                if (!filterEnabled && info.motionEventSources == 0) return
                info.motionEventSources = 0; serviceInfo = info; filterEnabled = false
            }
            val resetGesture = {
                if (!GuardRuntime.isProtected()) { drag.reset(); touchGuidance.reset() }
            }
            if (Looper.myLooper() == Looper.getMainLooper()) resetGesture()
            else mainHandler.post(resetGesture)
        } catch (_: Exception) {
            GuardLog.write(this, "input_restore_failed")
            val before = runCatching { android.provider.Settings.Secure.getString(contentResolver,
                android.provider.Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES).orEmpty() }.getOrNull()
            disableSelf()
            if (before != null) runCatching {
                local.androidrelay.companion.product.AccessibilityUpdateRecovery.notifyDisabled(this, before)
            }.onFailure { GuardLog.write(this, "accessibility_receipt_failed") }
        }
    }
    override fun onMotionEvent(event: MotionEvent) {
        if (!filterEnabled || !GuardRuntime.isProtected()) { GuardRuntime.tick(this); return }
        val device = event.device
        if (event.deviceId <= 0 || device?.isVirtual != false) {
            GuardRuntime.release("input_incompatible")
            return
        }
        if (GuardRuntime.isVerifying()) {
            if (GuardSetupTouch.cancels(GuardLease.Phase.VERIFYING, event.actionMasked)) GuardRuntime.release(GuardSetupTouch.REASON)
            return
        }
        val display = getSystemService(android.hardware.display.DisplayManager::class.java)
            .getDisplay(android.view.Display.DEFAULT_DISPLAY)
        if (display == null) return
        val metrics = android.util.DisplayMetrics(); @Suppress("DEPRECATION") display.getRealMetrics(metrics)
        handlePhysicalGesture(event.actionMasked, event.eventTime, event.x, event.y,
            event.getPointerId(0), event.pointerCount, metrics)
    }
    fun onPhysicalMotion(action: Int, time: Long, normalizedX: Float, normalizedY: Float, count: Int) {
        if (!GuardPhysicalInputBridge.active || !GuardRuntime.isProtected()) return
        val display = getSystemService(android.hardware.display.DisplayManager::class.java)
            .getDisplay(android.view.Display.DEFAULT_DISPLAY)
        if (display == null) return
        val metrics = android.util.DisplayMetrics(); @Suppress("DEPRECATION") display.getRealMetrics(metrics)
        val rotation = display.rotation
        val point = runCatching { GuardTouchCoordinates.map(normalizedX, normalizedY, rotation, metrics.widthPixels, metrics.heightPixels) }.getOrNull()
        if (point == null) return
        handlePhysicalGesture(action, time, point.first, point.second, rotation, count, metrics)
    }
    private fun handlePhysicalGesture(action: Int, time: Long, x: Float, y: Float, pointer: Int, count: Int,
        metrics: android.util.DisplayMetrics) {
        val track = EscapeDrag.track(metrics.widthPixels.toFloat(), metrics.heightPixels.toFloat(), metrics.density)

        val guidance = touchGuidance.handle(when (action) {
            MotionEvent.ACTION_DOWN -> GuardTouchGuidance.Action.DOWN
            MotionEvent.ACTION_UP -> GuardTouchGuidance.Action.UP
            MotionEvent.ACTION_CANCEL -> GuardTouchGuidance.Action.CANCEL
            MotionEvent.ACTION_MOVE -> GuardTouchGuidance.Action.MOVE
            else -> GuardTouchGuidance.Action.POINTER
        }, GuardRuntime.instructionsVisible())
        if (guidance.reveal) GuardRuntime.revealInstructions()
        if (guidance.consume) {
            drag.reset(); GuardRuntime.progress(0f, guidance.interacting)
            return
        }
        if (drag.completed) return
        var complete = false
        when(action) {
            MotionEvent.ACTION_DOWN -> drag.down(x, y, pointer, count, track)
            MotionEvent.ACTION_MOVE -> complete = drag.move(x, y, pointer, count)
            MotionEvent.ACTION_UP -> complete = drag.up(x, y, pointer, count)
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP, MotionEvent.ACTION_CANCEL -> drag.reset()
        }
        if (complete) { GuardRuntime.completeEscape(); return }
        GuardRuntime.progress(drag.progress, guidance.interacting)
    }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        debuggingPause.event(event)
        val stateChanged = event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        val pkg = if (stateChanged) event.packageName?.toString().orEmpty() else ""
        val cls = if (stateChanged) event.className?.toString().orEmpty() else ""
        val eventFullScreen = event.isFullScreen
        val locked = if (stateChanged && GuardSystemWindowPolicy.isSystemPackage(pkg)) {
            val keyguard = getSystemService(KeyguardManager::class.java)
            keyguard.isDeviceLocked || keyguard.isKeyguardLocked
        } else false
        val securityWindow = stateChanged && GuardSystemWindowPolicy.securityWindow(pkg, cls, eventFullScreen, locked)
        if (securityWindow || stateChanged && pkg.isNotEmpty() && cls.isNotEmpty())
            windowEvents.observedWindow(event.windowId, GuardSystemWindowPolicy.securityWindow(pkg, cls, eventFullScreen, false))
        if (!GuardRuntime.isProtected()) return
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) callState.changed()
        if (event.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED) {
            if (!GuardLog.metadataTraceEnabled()) return
            val now = android.os.SystemClock.elapsedRealtime()
            if (now - lastGeometryLog >= 250) {
                lastGeometryLog = now
                val snapshot = runCatching { windows.take(32) }.getOrDefault(emptyList())
                val evidence = GuardWindowEvidence.read(GuardRuntime.protectedSession(), snapshot.map { it.id })
                GuardLog.write(this, "window_geometry changes=${event.windowChanges} window=${event.windowId} " +
                    snapshot.joinToString(";") { "${it.id}/${it.type}:${evidence.descriptions[it.id]}" })
            }
            return
        }
        if (event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        if (!GuardSystemWindowPolicy.isSystemPackage(pkg)) return
        val session = GuardRuntime.protectedSession() ?: return
        val decision = windowEvents.evaluate(session,
            securityWindow,
            GuardSystemWindowPolicy.shouldRelease(pkg, cls, eventFullScreen, deviceLocked = locked)) {
            val identity = systemWindowIdentity(event.windowId)
            val canAwaitPanel = GuardSystemWindowPolicy.canAwaitPanel(pkg, cls, eventFullScreen, event.windowId, identity, locked)
                && identity?.isVolumeControl != true
            if (canAwaitPanel) GuardWindowEventCoordinator.Event(session, event.windowId, false) else {
                val expanded = cls == "android.widget.FrameLayout" && samsungPanelExpanded()
                val physical = GuardPanelBridge.active && GuardWindowEvidence.read(session, emptyList()).let { it.ready && !it.securityVisible }
                val release = GuardSystemWindowPolicy.shouldRelease(pkg, cls, eventFullScreen,
                    event.windowId, identity, locked, expanded, physicalPanelGuard = physical)
                val absent = GuardEmbeddedWindowBudget.isCandidate(pkg, cls, eventFullScreen, locked,
                    event.contentChangeTypes, event.windowId, identity == null, windowMetadataReady())
                if (GuardLog.metadataTraceEnabled()) {
                    val safeClass = cls.filter { it.isLetterOrDigit() || it in ".$-_" }.take(120)
                    GuardLog.write(this, "system_window class=$safeClass window=${event.windowId} releaseCandidate=$release")
                }
                GuardWindowEventCoordinator.Event(session, event.windowId, release, embeddedCandidate = absent,
                    canAwaitVolume = GuardSystemWindowPolicy.canAwaitVolume(pkg, eventFullScreen, event.windowId, identity, locked, physical))
            }
        }
        applyWindowDecision(decision)
    }
    private fun applyWindowDecision(decision: GuardWindowEventCoordinator.Decision) {
        if (decision is GuardWindowEventCoordinator.Decision.Release) GuardRuntime.release("system_interruption", decision.session)
    }

    private fun samsungPanelExpanded(): Boolean = runCatching {
        val type = Class.forName("android.app.SemStatusBarManager")
        type.getMethod("isPanelExpanded").invoke(getSystemService(type)) as Boolean
    }.getOrDefault(false)
    fun windowMetadataReady(): Boolean = runCatching {
        val info = serviceInfo
        info.capabilities and AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT != 0
            && (windowsRested || info.flags and AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS != 0)
    }.getOrDefault(false)

    private fun systemWindowIdentity(windowId: Int): GuardWindowIdentity? {
        if (Build.VERSION.SDK_INT < 30 || windowId < 0 || !windowMetadataReady()) return null
        return runCatching {
            val matching = windows.firstOrNull { it.id == windowId } ?: return@runCatching null
            val title = matching.title?.toString()
            val evidence = GuardWindowEvidence.read(GuardRuntime.protectedSession(), listOf(windowId))
            GuardWindowIdentity(matching.id, matching.type, matching.displayId,
                (title != null && title in shadeTitles) || evidence.panel(windowId), evidence.pip(windowId), evidence.chrome(windowId),
                title != null && title in runningAppsTitles, evidence.splitDivider(windowId), evidence.splitDecor(windowId), evidence.splitMenu(windowId), evidence.volume(windowId))
        }.getOrNull()
    }
    private fun notificationShadeTitles(): Set<String> = buildSet {
        add("NotificationShade")
        addAll(systemUITitles(listOf("accessibility_desc_notification_shade", "accessibility_desc_qs_notification_shade", "accessibility_desc_quick_settings")))
    }
    private fun systemUITitles(names: List<String>): Set<String> = buildSet {
        runCatching {
            val resources = packageManager.getResourcesForApplication("com.android.systemui")
            for (name in names) {
                val id = resources.getIdentifier(name, "string", "com.android.systemui")
                if (id != 0) add(resources.getString(id))
            }
        }
    }
    override fun onInterrupt() {
        if (GuardRuntime.isProtected() || GuardRuntime.isVerifying()) GuardLog.write(this, "feedback_interrupted")
    }
    override fun onUnbind(intent: Intent?): Boolean {
        val event = "service_unbind instance=${System.identityHashCode(this)}"
        GuardLog.write(this, event)
        android.util.Log.i("ScreenGuard", event)
        callState.clear()
        debuggingPause.unbound()
        GuardRuntime.release("permission_revoked")
        if (GuardRuntime.service === this) GuardRuntime.service = null
        return super.onUnbind(intent)
    }
    @Suppress("DEPRECATION") override fun onDestroy() {
        val event = "service_destroy instance=${System.identityHashCode(this)}"
        GuardLog.write(this, event)
        android.util.Log.i("ScreenGuard", event)
        callState.close()
        GuardRuntime.release("service_destroyed"); watchdog.shutdownNow()
        if (GuardRuntime.service === this) GuardRuntime.service = null
        try { unregisterReceiver(receiver) } catch (_: IllegalArgumentException) { }
        try { unregisterReceiver(callReceiver) } catch (_: IllegalArgumentException) { }
        getSystemService(AccessibilityManager::class.java).removeTouchExplorationStateChangeListener(explorationListener)
        super.onDestroy()
    }
    fun showGuardNotification() {
        val release = PendingIntent.getBroadcast(this, 819,
            Intent(this, GuardReleaseReceiver::class.java).setAction("release"), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val settings = PendingIntent.getActivity(this, 820, Intent(this, GuardSettingsActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.product_notification)
            .setContentTitle(UiText.text("폰 화면 보호 중")).setContentText(UiText.text("원을 오른쪽 끝까지 밀면 가리기가 해제돼요."))
            .setContentIntent(settings).setOngoing(true).setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .addAction(Notification.Action.Builder(null, UiText.text("보호 해제"), release).build()).build()
        getSystemService(NotificationManager::class.java).notify(ID, notification)
    }
    fun removeGuardNotification() { getSystemService(NotificationManager::class.java).cancel(ID) }
    companion object { private const val CHANNEL = "screen-protection"; private const val ID = 4289 }
}
