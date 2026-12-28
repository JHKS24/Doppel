package local.androidrelay.companion.product

import android.Manifest
import android.bluetooth.*
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject

object ProductBluetoothAudio {
    private val profiles = linkedMapOf(BluetoothProfile.HEADSET to "hfp", BluetoothProfile.A2DP to "a2dp").apply {
        if (Build.VERSION.SDK_INT >= 33) put(BluetoothProfile.LE_AUDIO, "le_audio")
    }
    private val snapshot = BluetoothAudioSnapshot(profiles.values.toSet(), SystemClock::elapsedRealtime)
    private val proxies = mutableMapOf<Int, BluetoothProfile>()
    private var monitor: BluetoothProfileMonitor? = null
    private var installed = false
    private var observerGeneration = 0L
    private var receiver: BroadcastReceiver? = null
    private var preferences: android.content.SharedPreferences? = null
    private val settingsChanged = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key in setOf("calls", "connectionEnabled", "pausedUntil", "offUntil")) handler.post {
            synchronized(this@ProductBluetoothAudio) { observerContext?.let { if (!ProductSettings(it).allows("calls")) stop() } }
        }
    }
    private var hadPermission = false
    private var adapterOn = false
    private var settlingScheduled = false
    private val settled = Runnable {
        synchronized(this@ProductBluetoothAudio) {
            settlingScheduled = false
            observerContext?.let {
                if (ProductSettings(it).allows("calls")) {
                    if (adapterOn) monitor?.refresh(hadPermission)
                    ProductSignals.changed()
                }
            }
        }
    }
    private val handler by lazy { android.os.Handler(android.os.Looper.getMainLooper()) }
    private val retryProfiles = Runnable {
        synchronized(this@ProductBluetoothAudio) {
            val app = observerContext ?: return@synchronized
            if (!ProductSettings(app).allows("calls")) { stop(); return@synchronized }
            val allowed = permitted(app)
            val on = allowed && runCatching { app.getSystemService(BluetoothManager::class.java)?.adapter?.isEnabled == true }.getOrDefault(false)
            if (on && hadPermission && adapterOn) monitor?.refresh(true)
        }
    }
    private var observerContext: Context? = null
    private var diagnosticSelfAddress: String? = null
    private fun permitted(context: Context) = ProductSettings(context).allows("calls") &&
        (Build.VERSION.SDK_INT < 31 || ProductDevice.granted(context, Manifest.permission.BLUETOOTH_CONNECT))

    @Synchronized fun status(context: Context): JSONObject = collect(context, false, null, null, null)

    @Synchronized fun statusV2(context: Context, sourceEpoch: String, selfAddress: String? = null): JSONObject =
        collect(context, false, sourceEpoch, null, selfAddress)

    @Synchronized fun fresh(context: Context, sourceEpoch: String, requestID: String, selfAddress: String?, asked: Boolean = false): JSONObject =
        collect(context, true, sourceEpoch, requestID, selfAddress, asked)

    private fun collect(context: Context, fresh: Boolean, sourceEpoch: String?, requestID: String?, selfAddress: String?, asked: Boolean = false): JSONObject {
        if (selfAddress != null) diagnosticSelfAddress = selfAddress
        val app = context.applicationContext
        val enabled = ProductSettings(app).allows("calls")
        if (!enabled) stop()
        val permission = enabled && permitted(app)
        val adapter = app.getSystemService(BluetoothManager::class.java)?.adapter
        val on = permission && runCatching { adapter?.isEnabled == true }.getOrDefault(false)
        if (enabled) initialize(app)
        if (hadPermission != permission || adapterOn != on) {
            proxies.forEach { (id, proxy) -> runCatching { adapter?.closeProfileProxy(id, proxy) } }
            proxies.clear()
            monitor?.invalidate(permission)
        }
        if (on && (fresh || sourceEpoch != null || !hadPermission || !adapterOn)) monitor?.refresh(permission, asked)
        hadPermission = permission; adapterOn = on
        val available = on && snapshot.available(permission)
        val devices = JSONArray()
        snapshot.devices(permission && on).take(64).forEach { device ->
            devices.put(JSONObject().put("address", device.address).put("name", device.name)
                .put("profiles", JSONArray(device.answerProfiles)))
        }
        val result = JSONObject().put("available", available).put("devices", devices)
        CallBluetoothDiagnostics.profile(snapshot, diagnosticSelfAddress)
        if (sourceEpoch != null) {
            val external = snapshot.devices(permission && on).filter { it.address != selfAddress?.let(BluetoothAudioSnapshot::normalize) }.take(64)
            val evidence = JSONArray()
            snapshot.evidence().forEach { (name, value) ->
                evidence.put(JSONObject().put("profile", name).put("readiness", if (!on && permission) "unavailable" else value.readiness.wire)
                    .put("ageMs", snapshot.age(value)).put("connectedCount", value.devices.size))
            }
            val diagnosis = snapshot.diagnosis(permission && on, selfAddress)
            if (diagnosis == "settling" && !settlingScheduled) {
                settlingScheduled = true
                handler.postDelayed(settled, 4_000)
            }
            result.put("fieldsV2", JSONObject().put("sourceEpoch", sourceEpoch).put("revision", snapshot.revision.toString())
                .put("requestID", requestID).put("profiles", evidence)
                .put("diagnosis", diagnosis)
                .put("selfPresent", selfAddress != null && snapshot.devices(permission && on).any { it.address == BluetoothAudioSnapshot.normalize(selfAddress) })
                .put("audioAddresses", JSONArray(external.filter { it.audioConnected }.map { it.address }))
                .put("externalAddresses", JSONArray(external.map { it.address })))
        }
        return result
    }

    private fun initialize(app: Context) {
        observerContext = app
        if (monitor == null) monitor = BluetoothProfileMonitor(snapshot, profiles.values.toSet(), SystemClock::elapsedRealtime,
            bind = { name, token -> bind(app, name, token) }, read = ::readProfile, changed = {
                CallBluetoothDiagnostics.profile(snapshot, diagnosticSelfAddress)
                ProductSignals.changed()
            }, schedule = { delay ->
                handler.removeCallbacks(retryProfiles)
                if (delay != null) handler.postDelayed(retryProfiles, delay)
            }, release = { name ->
                val id = profiles.entries.first { it.value == name }.key
                proxies.remove(id)?.let { proxy -> runCatching { app.getSystemService(BluetoothManager::class.java)?.adapter?.closeProfileProxy(id, proxy) } }
            })
        if (installed) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                synchronized(this@ProductBluetoothAudio) {
                    if (!ProductSettings(app).allows("calls")) { stop(); return }
                    collect(app, false, null, null, null)
                    if (adapterOn) monitor?.refresh(hadPermission)
                }
                ProductSignals.changed()
            }
        }
        val filter = IntentFilter().apply {
            addAction(BluetoothHeadset.ACTION_CONNECTION_STATE_CHANGED)
            addAction(BluetoothHeadset.ACTION_AUDIO_STATE_CHANGED)
            addAction(BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) addAction(BluetoothLeAudio.ACTION_LE_AUDIO_CONNECTION_STATE_CHANGED)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
        }
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        else app.registerReceiver(receiver, filter)
        this.receiver = receiver
        preferences = ProductSettings(app).prefs.also { it.registerOnSharedPreferenceChangeListener(settingsChanged) }
        installed = true
    }
    private fun stop() {
        val app = observerContext ?: return
        handler.removeCallbacks(retryProfiles)
        handler.removeCallbacks(settled); settlingScheduled = false
        observerGeneration++
        monitor?.stop(); monitor = null
        val adapter = app.getSystemService(BluetoothManager::class.java)?.adapter
        proxies.forEach { (id, proxy) -> runCatching { adapter?.closeProfileProxy(id, proxy) } }; proxies.clear()
        receiver?.let { runCatching { app.unregisterReceiver(it) } }; receiver = null
        preferences?.unregisterOnSharedPreferenceChangeListener(settingsChanged); preferences = null
        installed = false; hadPermission = false; adapterOn = false; observerContext = null
    }
    private fun bind(app: Context, name: String, token: Long): Boolean {
        if (!permitted(app)) return false
        val adapter = app.getSystemService(BluetoothManager::class.java)?.adapter ?: return false
        val id = profiles.entries.first { it.value == name }.key
        if (id == BluetoothProfile.LE_AUDIO && Build.VERSION.SDK_INT >= 33 &&
            adapter.isLeAudioSupported == BluetoothStatusCodes.FEATURE_NOT_SUPPORTED) {
            snapshot.mark(name, BluetoothAudioSnapshot.Readiness.UNSUPPORTED); return true
        }
        val generation = observerGeneration
        return runCatching {
            adapter.getProfileProxy(app, object : BluetoothProfile.ServiceListener {
                override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
                    synchronized(this@ProductBluetoothAudio) {
                        if (generation != observerGeneration || monitor?.accepts(name, token) != true || !permitted(app)) {
                            runCatching { adapter.closeProfileProxy(profile, proxy) }; return
                        }
                        proxies[profile] = proxy
                        monitor?.connected(name, token)
                    }
                }
                override fun onServiceDisconnected(profile: Int) {
                    synchronized(this@ProductBluetoothAudio) {
                        if (generation != observerGeneration || monitor?.accepts(name, token) != true) return
                        monitor?.disconnected(name, token)
                    }
                }
            }, id)
        }.getOrDefault(false)
    }
    private fun readProfile(name: String): List<BluetoothAudioDevice>? {
        val id = profiles.entries.first { it.value == name }.key
        val proxy = proxies[id] ?: return null
        return try {
            val app = observerContext ?: return null
            if (Build.VERSION.SDK_INT >= 31 && app.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED) return null
            val connected = proxy.connectedDevices
            check(connected.size <= 64)
            connected.map { device ->
                val capable = device.uuids.orEmpty().any {
                    it.toString().startsWith("0000111e-") || it.toString().startsWith("00001108-")
                }
                BluetoothAudioDevice(device.address, device.name.orEmpty().take(200), callCapable = capable,
                    audioConnected = (proxy as? BluetoothHeadset)?.isAudioConnected(device) == true,
                    majorClass = runCatching { device.bluetoothClass?.majorDeviceClass }.getOrNull())
            }
        } catch (_: SecurityException) { null }
          catch (_: Exception) { null }
    }
}
