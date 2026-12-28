package local.androidrelay.companion.adb

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import android.os.UserManager
import android.provider.Settings
import local.androidrelay.companion.product.PhoneNetwork
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayConfigurationStore
import java.util.concurrent.Executor

internal fun observeWirelessAdbRecoveryResume(worker: Executor, observePending: () -> Boolean,
                                            recover: () -> Unit): () -> Unit {
    val listener: () -> Unit = { worker.execute { if (observePending()) recover() } }
    ProductSignals.addSharingStateListener(listener)
    return { ProductSignals.removeSharingStateListener(listener) }
}

internal object WirelessAdbBootSettings {
    private const val PREFIX = "wirelessBootRecovery.v1."
    private val events = WirelessAdbBootEvents()
    private val process = WirelessAdbBootProcess()
    private fun prefs(context: Context) = context.getSharedPreferences("local_adb", Context.MODE_PRIVATE)
    private fun load(context: Context) = prefs(context).let {
        WirelessAdbBootRecovery.State(it.getInt(PREFIX + "boot", -1),
            it.getBoolean(PREFIX + "armed", false), it.getBoolean(PREFIX + "pending", false),
            it.getBoolean(PREFIX + "wifiInterrupted", false), it.getBoolean(PREFIX + "blockedThisBoot", false))
    }
    private fun save(context: Context, state: WirelessAdbBootRecovery.State, userRequest: String? = null): Boolean {
        if (userRequest == null && load(context) == state) return true
        val edit = prefs(context).edit().putInt(PREFIX + "boot", state.boot)
            .putBoolean(PREFIX + "armed", state.armed).putBoolean(PREFIX + "pending", state.pending)
            .putBoolean(PREFIX + "wifiInterrupted", state.wifiInterrupted)
            .putBoolean(PREFIX + "blockedThisBoot", state.blockedThisBoot)
        if (userRequest != null) edit.putString(PREFIX + "userRequest", userRequest)
        return edit.commit()
    }
    private fun loadCurrent(context: Context, env: WirelessAdbBootRecovery.Environment) =
        process.load(load(context), env) { save(context, it) }
    private fun environment(context: Context): WirelessAdbBootRecovery.Environment {
        val settings = ProductSettings(context)
        val primary = RelayConfigurationStore.primaryPairingID(context)
        val profile = RelayConfigurationStore.loadProfiles(context).firstOrNull { it.pairingID == primary && it.enabled }
        val wifiNetworks = PhoneNetwork.clientLinks(context)
        return WirelessAdbBootRecovery.Environment(
            boot = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1),
            paired = OnDeviceAdb.isPaired(context) && LocalAdbIdentity.hasSavedRecord(context),
            approved = OnDeviceAdb.brokerApproved(context),
            connectionEnabled = settings.connectionEnabled,
            connected = settings.connected, featureEnabled = settings.enabled("screen") || settings.enabled("clipboard"),
            canWriteSettings = context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED,
            developerEnabled = Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1,
            unlocked = context.getSystemService(UserManager::class.java).isUserUnlocked,
            wifi = context.applicationContext.getSystemService(WifiManager::class.java).isWifiEnabled &&
                wifiNetworks.isNotEmpty(),
            wifiAddressReady = wifiNetworks.any { it.linkAddresses.isNotEmpty() },
            wireless = Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1,
            automaticRestoreConsented = profile?.wirelessAdbBootRestore == true &&
                OnDeviceAdb.gatewayApproved(context, profile.configuration),
        )
    }
    fun wifiLost(context: Context, worker: Executor) { events.wifiLost(worker) { observe(context) } }

    fun settingChangeObserved(context: Context) {
        if (DebuggingPause.active(context)) return
        val boot = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
        if (load(context).boot == boot && Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 0)
            events.wirelessOff(boot)
    }

    internal fun commitUserEnable(authorized: () -> Boolean, enable: () -> Boolean): Boolean =
        synchronized(local.androidrelay.companion.relay.RelayConfigurationStore) {
            check(authorized()) { "permission" }
            enable()
        }

    @Synchronized fun setAutomaticRestoreConsent(context: Context, pairingID: String, allowed: Boolean,
                                                authorized: () -> Boolean = { true }): Map<String, Any?> =
        synchronized(RelayConfigurationStore) {
            check(authorized()) { "permission" }
            val profile = RelayConfigurationStore.loadProfiles(context).firstOrNull { it.pairingID == pairingID }
            check(profile != null) { "pairing_missing" }
            val env = environment(context)
            if (allowed) {
                check(profile.enabled && RelayConfigurationStore.primaryPairingID(context) == pairingID &&
                    OnDeviceAdb.gatewayApproved(context, profile.configuration)) { "permission" }
                check(env.authorized && env.developerEnabled && env.boot >= 0) { "unavailable" }
            }
            if (RelayConfigurationStore.primaryPairingID(context) == pairingID)
                check(save(context, WirelessAdbRestoreConsent.checkpoint(load(context), env))) { "unavailable" }
            check(authorized()) { "permission" }
            RelayConfigurationStore.setWirelessAdbBootRestore(context, pairingID, allowed)
            automaticRestoreConsent(context, pairingID)
        }

    @Synchronized fun automaticRestoreConsent(context: Context, pairingID: String): Map<String, Any?> =
        synchronized(RelayConfigurationStore) {
            val profile = RelayConfigurationStore.loadProfiles(context).firstOrNull { it.pairingID == pairingID }
            check(profile != null) { "pairing_missing" }
            val sample = events.sample { environment(context) }
            val primary = RelayConfigurationStore.primaryPairingID(context) == pairingID
            val watched = primary && !DebuggingPause.holds(context, DebuggingPauseRecord.WIRELESS)
            val state = if (watched) WirelessAdbBootRecovery.observe(loadCurrent(context, sample.environment), sample.environment, sample.wifiLost, sample.wirelessOff) else load(context)
            if (watched) check(save(context, state)) { "unavailable" }
            WirelessAdbRestoreConsent.state(pairingID, profile.wirelessAdbBootRestore, state,
                sample.environment.copy(approved = primary && sample.environment.approved &&
                    OnDeviceAdb.gatewayApproved(context, profile.configuration)))
        }

    internal data class HelperSnapshot(val pairingID: String, val consent: Boolean, val checkpoint: WirelessAdbBootRecovery.State)
    @Synchronized fun helperSnapshot(context: Context, pairingID: String): HelperSnapshot = synchronized(RelayConfigurationStore) {
        check(RelayConfigurationStore.primaryPairingID(context) == pairingID) { "conflict" }
        val profile = RelayConfigurationStore.loadProfiles(context).firstOrNull { it.pairingID == pairingID } ?: error("unavailable")
        HelperSnapshot(pairingID, profile.wirelessAdbBootRestore, load(context))
    }
    @Synchronized fun helperIntendedConsent(context: Context, before: HelperSnapshot, consent: Boolean): HelperSnapshot =
        before.copy(consent = consent, checkpoint = WirelessAdbRestoreConsent.checkpoint(load(context), environment(context)))
    @Synchronized fun helperWrite(context: Context, desired: HelperSnapshot, expected: HelperSnapshot): HelperSnapshot {
        check(helperSnapshot(context, expected.pairingID) == expected) { "conflict" }
        setAutomaticRestoreConsent(context, expected.pairingID, desired.consent) {
            RelayConfigurationStore.primaryPairingID(context) == expected.pairingID
        }
        val boot = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
        if (desired.checkpoint.boot == boot) check(save(context, desired.checkpoint)) { "unavailable" }
        return helperSnapshot(context, expected.pairingID)
    }

    @Synchronized fun enableForUser(context: Context, pairingID: String, requestID: String,
                                   authorized: () -> Boolean): Map<String, Any?> {
        check(android.os.Looper.myLooper() != android.os.Looper.getMainLooper()) { "unavailable" }
        val wireless = Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
        if (!wireless && DebuggingPause.active(context))
            return WirelessAdbUserEnable.Result("blocked", false, DebuggingPause.APP_IN_USE).wire()
        val peer = local.androidrelay.companion.relay.RelayConfigurationStore.loadPairing(context, pairingID)
        val stillAuthorized = { authorized() && peer != null &&
            local.androidrelay.companion.relay.RelayConfigurationStore.loadPairing(context, pairingID) == peer &&
            OnDeviceAdb.gatewayApproved(context, peer) }
        if (stillAuthorized()) RetainedShellBrokerOwner.retryPreparation(context)
        val result = WirelessAdbUserEnable.execute(requestID, { environment(context) }, { load(context) },
            { prefs(context).getString(PREFIX + "userRequest", null) },
            stillAuthorized,
            { state, id -> save(context, state, id) }, {
                commitUserEnable(stillAuthorized) {
                    DebuggingPause.automatic(context, DebuggingPauseRecord.WIRELESS) {
                        Settings.Global.putInt(context.contentResolver, "adb_wifi_enabled", 1)
                    }.also {
                        android.util.Log.i("RelayLocalAdb", "wireless_user_requested_enable:accepted=$it")
                    }
                }
            })
        if (result.wirelessEnabled) OnDeviceAdb.recover(context, freshEvent = true, deferIfBusy = true)
        ProductSignals.changed()
        return result.wire()
    }

    @Synchronized fun observe(context: Context): Boolean = runCatching {
        if (DebuggingPause.holds(context, DebuggingPauseRecord.WIRELESS)) return@runCatching load(context).pending
        val sample = events.sample { environment(context) }
        val state = WirelessAdbBootRecovery.observe(loadCurrent(context, sample.environment), sample.environment, sample.wifiLost, sample.wirelessOff)
        save(context, state) && state.pending
    }.getOrDefault(false)

    @Synchronized fun settingChanged(context: Context) {
        if (DebuggingPause.active(context)) return
        runCatching {
            val sample = events.sample { environment(context) }
            val before = load(context)
            val current = loadCurrent(context, sample.environment)
            save(context, WirelessAdbBootRecovery.settingChanged(if (before.boot == sample.environment.boot) current else before,
                sample.environment, sample.wifiLost, sample.wirelessOff))
        }
    }

    @Synchronized fun prepare(context: Context) {
        if (DebuggingPause.active(context)) return
        runCatching {
            synchronized(RelayConfigurationStore) {
                val sample = events.sample { environment(context) }
                WirelessAdbBootRecovery.restore(loadCurrent(context, sample.environment), sample.environment, explicit = false,
                    persist = { save(context, it) }, wifiLost = sample.wifiLost, wirelessOff = sample.wirelessOff) {
                    if (events.wirelessOffObserved(sample.environment.boot)) return@restore
                    DebuggingPause.automatic(context, DebuggingPauseRecord.WIRELESS) {
                        Settings.Global.putInt(context.contentResolver, "adb_wifi_enabled", 1).also { check(it) { "unavailable" } }
                    }
                }
            }
        }.onFailure {
            android.util.Log.w("RelayLocalAdb", "wireless_boot_restore:failed:${it.javaClass.simpleName}")
        }
    }
}
