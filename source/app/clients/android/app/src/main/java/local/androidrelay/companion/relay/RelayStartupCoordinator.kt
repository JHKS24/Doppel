package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.service.notification.NotificationListenerService
import android.util.Log
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.product.ProductConnectionService
import local.androidrelay.companion.product.ProductSettings

object RelayStartupCoordinator {
    private val storageRecovery by lazy {
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        RelayStorageReadRecovery { delay, retry ->
            val task = Runnable(retry)
            handler.postDelayed(task, delay)
            val cancel: () -> Unit = { handler.removeCallbacks(task) }; cancel
        }
    }
    internal fun storageReadResult(context: Context) {
        val app = context.applicationContext
        storageRecovery.observed(RelayConfigurationStore.readFailure == null) {
            runCatching { reconcileServices(app) }
                .onFailure { Log.w(TAG, "Unable to retry pairing storage restoration", it) }
        }
    }
    fun restore(context: Context, rebindNotifications: Boolean = true, forceStart: Boolean = false): Boolean {
        local.androidrelay.companion.product.AccessibilityUpdateRecovery.ensure(context)
        val settings = ProductSettings(context)
        local.androidrelay.companion.product.PhoneOff.restore(context)
        runCatching { local.androidrelay.companion.product.DoppReminders.restore(context) }
            .onFailure { Log.w(TAG, "Unable to restore Dopp reminders", it) }
        if (settings.off) return false
        PhonePauseExpiry.restore(context)
        local.androidrelay.companion.adb.ConnectionDebugging.reconcileAsync(context)
        val result = restoreServices(context, forceStart) {
            if (rebindNotifications) requestNotificationRebind(context)
        }
        result.relayFailure?.let { error ->
            RelayRuntimeState.update(false, UiText.text("자동 시작 실패"))
            Log.e(TAG, "Unable to restore relay service", error)
        }
        result.localFailure?.let { error ->
            RelayRuntimeState.update(false, UiText.text("자동 시작 실패"))
            Log.e(TAG, "Unable to restore local connection service", error)
        }
        result.notificationFailure?.let { error ->
            Log.w(TAG, "Unable to rebind notification service during startup", error)
        }
        val started = result.relayStarted || result.localStarted
        if (started) {
            local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(context)
            local.androidrelay.companion.product.ProductSignals.sharingStateChanged()
        }
        return started
    }

    internal fun restoreServices(context: Context, forceStart: Boolean, rebindNotifications: () -> Unit): RestorationResult {
        val settings = ProductSettings(context)
        val mode = serviceMode(context, settings.connected, settings.connectionEnabled, settings.mobileDataEnabled)
        if (mode == null) applyServices(context, mode, forceStart)
        return performRestoration(
            shouldStartRelay = mode == StartupMode.RELAY,
            shouldStartLocal = mode == StartupMode.LOCAL,
            rebindNotifications = rebindNotifications,
            startRelay = { applyServices(context, mode, forceStart) },
            startLocal = { applyServices(context, mode, forceStart) },
        )
    }

    internal enum class StartupMode { RELAY, LOCAL }
    internal fun startupMode(configured: Boolean, mobileDataEnabled: Boolean, connected: Boolean, connectionEnabled: Boolean = connected, relayConfigured: Boolean = configured, allowResume: Boolean = false): StartupMode? =
        if (!configured || (!connectionEnabled && !allowResume)) null else if (connected && mobileDataEnabled && relayConfigured) StartupMode.RELAY else StartupMode.LOCAL

    internal fun serviceMode(context: Context, connected: Boolean, enabled: Boolean, mobile: Boolean): StartupMode? {
        val configurations = RelayConfigurationStore.enabledConfigurations(context)
        storageReadResult(context)
        return startupMode(configurations.isNotEmpty(), mobile, connected, enabled,
            configurations.any { !it.localOnly }, ProductSettings(context).allowMacResume)
    }

    internal fun reconcileServices(context: Context, forceStart: Boolean = true) {
        val settings = ProductSettings(context)
        applyServices(context, serviceMode(context, settings.connected, settings.connectionEnabled, settings.mobileDataEnabled), forceStart)
    }
    private fun applyServices(context: Context, mode: StartupMode?, forceStart: Boolean) {
        applyServiceMode(mode,
            startRelay = { if (forceStart || !RelayForegroundService.isRunning)
                context.startForegroundService(Intent(context, RelayForegroundService::class.java)); Unit },
            startLocal = { if (forceStart || !ProductConnectionService.isRunning)
                context.startForegroundService(Intent(context, ProductConnectionService::class.java)); Unit },
            stopRelay = { context.stopService(Intent(context, RelayForegroundService::class.java)); Unit },
            stopLocal = { context.stopService(Intent(context, ProductConnectionService::class.java)); Unit })
    }
    internal fun applyServiceMode(mode: StartupMode?, startRelay: () -> Unit, startLocal: () -> Unit,
        stopRelay: () -> Unit, stopLocal: () -> Unit) {
        when (mode) {
            StartupMode.RELAY -> { startRelay(); stopLocal() }
            StartupMode.LOCAL -> { startLocal(); stopRelay() }
            null -> { stopRelay(); stopLocal() }
        }
    }

    internal fun performRestoration(
        shouldStartRelay: Boolean,
        shouldStartLocal: Boolean = false,
        rebindNotifications: () -> Unit,
        startRelay: () -> Unit,
        startLocal: () -> Unit = {},
    ): RestorationResult {
        var relayFailure: RuntimeException? = null
        if (shouldStartRelay) {
            try {
                startRelay()
            } catch (error: RuntimeException) {
                relayFailure = error
            }
        }

        var localFailure: RuntimeException? = null
        if (shouldStartLocal && !shouldStartRelay) {
            try { startLocal() } catch (error: RuntimeException) { localFailure = error }
        }
        var notificationFailure: RuntimeException? = null
        try {
            rebindNotifications()
        } catch (error: RuntimeException) {
            notificationFailure = error
        }

        return RestorationResult(
            relayStarted = shouldStartRelay && relayFailure == null,
            relayFailure = relayFailure,
            notificationFailure = notificationFailure,
            localStarted = shouldStartLocal && !shouldStartRelay && localFailure == null,
            localFailure = localFailure,
        )
    }

    fun handles(action: String?): Boolean = action == Intent.ACTION_BOOT_COMPLETED ||
        action == Intent.ACTION_MY_PACKAGE_REPLACED ||
        action == Intent.ACTION_USER_UNLOCKED

    private fun requestNotificationRebind(context: Context) {
        local.androidrelay.companion.notifications.NotificationListenerHealth.ensure(context)
    }

    private const val TAG = "RelayStartup"
}

internal class RelayStorageReadRecovery(private val schedule: (Long, () -> Unit) -> (() -> Unit)) {
    private var delay = FIRST_DELAY
    private var cancel: (() -> Unit)? = null
    @Synchronized fun observed(readable: Boolean, restore: () -> Unit) {
        if (readable) {
            cancel?.invoke(); cancel = null; delay = FIRST_DELAY
        } else if (cancel == null) {
            cancel = schedule(delay) { synchronized(this) { cancel = null }; restore() }
            delay = minOf(delay * 2, 60_000)
        }
    }
    private companion object { const val FIRST_DELAY = 1_000L }
}

internal data class RestorationResult(
    val relayStarted: Boolean,
    val relayFailure: RuntimeException?,
    val notificationFailure: RuntimeException?,
    val localStarted: Boolean = false,
    val localFailure: RuntimeException? = null,
)
