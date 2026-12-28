package local.androidrelay.companion.bridge

import local.androidrelay.companion.RelayIdentity

import android.content.Context
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.net.*
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayConfiguration
import local.androidrelay.companion.relay.RelayConfigurationStore
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.util.UUID

internal object NativeLANInterfacePolicy {
    fun permits(name: String, up: Boolean, loopback: Boolean, pointToPoint: Boolean, knownLAN: Boolean, excluded: Boolean): Boolean =
        up && !loopback && !pointToPoint && !excluded && (knownLAN ||
            NativeLANHotspot.wirelessInterface(name))
}

internal object NativeLANRuntime {
    private val main = Handler(Looper.getMainLooper())
    private val owners = NativeLANRuntimeOwners()
    private val advertisementRefresh = NativeLANAdvertisementRefresh()
    @Volatile var hasLocalSignal = false
        private set
    private var context: Context? = null
    private var configurations = emptyList<RelayConfiguration>()
    private val configurationDirty = java.util.concurrent.atomic.AtomicBoolean(true)
    private val networkDirty = java.util.concurrent.atomic.AtomicBoolean(true)
    private var configurationRetryAt = 0L
    private var configurationPreferences: android.content.SharedPreferences? = null
    private val configurationListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key == "configurations_encrypted_v3" || key == "configuration_encrypted_v2" || key == "configuration_v1" || key == null) {
            main.post { configurationDirty.set(true); configurationRetryAt = 0; schedule() }
        }
    }
    private var generation = 0L
    private val listenerSet = NativeLANListenerBindings<NativeLANSocketListener>({ it.close() }, { it.listeningPort })
    private val listeners get() = listenerSet.values
    private val endpointPublication = NativeLANEndpointPublication()
    val reportedEndpoints get() = endpointPublication.endpoints
    val clientIPv4 get() = endpointPublication.clientIPv4
    private fun publishEndpoints() = endpointPublication.update(listenerSet.endpoints)
    private val listeningPort get() = listenerSet.listeningPort
    private val retryBindings = Runnable { networkDirty.set(true); update() }
    private val sharingState = NativeLANSharingState()
    private var registration: NsdManager.RegistrationListener? = null
    private var networkRegistered = false
    private var watching = false
    private var advertisementName = "relay-" + UUID.randomUUID().toString().take(12)
    private val registrationBackoff = NativeLANRegistrationBackoff()
    private val signalQueued = java.util.concurrent.atomic.AtomicBoolean()
    private var broadcastsRegistered = false
    @Volatile private var tetheredInterfaces: Set<String>? = null
    fun tethered(context: Context): Set<String> = tetheredInterfaces ?: NativeLANHotspot.tethered(
        context.registerReceiver(null, IntentFilter(NativeLANHotspot.TETHER_STATE_CHANGED)))
    private var softAPEnabled: Boolean? = null
    private val hotspotPublication = NativeLANHotspotPublication()
    val hotspotAddresses get() = hotspotPublication.addresses
    private var wifiInterfaces = emptySet<String>()

    fun networkFor(route: String?): NativeLANNetwork {
        val binding = route?.let { id -> listeners.firstNotNullOfOrNull { it.bindingFor(id) } }
        return NativeLANNetwork.of(binding, hotspotAddresses, wifiInterfaces)
    }
    private val radioHints = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == NativeLANHotspot.TETHER_STATE_CHANGED) {
                tetheredInterfaces = NativeLANHotspot.tethered(intent)
            }
            if (intent?.action == "android.net.wifi.WIFI_AP_STATE_CHANGED") {
                softAPEnabled = when (intent.getIntExtra("wifi_state", -1)) { 13 -> true; 11 -> false; else -> null }
            }
            configurations.forEach { local.androidrelay.companion.relay.RelayPhoneSessions.current(it.pairingID)?.paths?.probeNow() }
            val screenWake = intent?.action in setOf(Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT)
            schedule(network = true, reannounce = !screenWake)
        }
    }
    private val reconcile = Runnable { signalQueued.set(false); update() }
    private val retryConfiguration = Runnable { update() }
    private val retryAdvertisement = Runnable { update() }
    private val periodic = local.androidrelay.companion.relay.ConditionalFallback(30_000,
        { task, delay -> main.postDelayed(task, delay) }, { main.removeCallbacks(it) }) { networkDirty.set(true); update() }
    private val release = Runnable { if (owners.isEmpty()) shutdown() }
    private val signal: () -> Unit = { schedule() }
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = schedule(network = true, reannounce = true)
        override fun onLost(network: Network) = schedule(network = true, reannounce = true)
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = schedule(network = true, reannounce = true)
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = schedule(network = true)
    }
    fun acquire(context: Context, owner: String, completed: () -> Unit = {}) { main.post {
        this.context = context.applicationContext; owners.acquire(owner); main.removeCallbacks(release)
        if (!watching) {
            watching = true; ProductSignals.addListener(signal)
            configurationDirty.set(true); networkDirty.set(true)
            configurationPreferences = this.context?.getSharedPreferences("private_relay_configuration", Context.MODE_PRIVATE)
            configurationPreferences?.registerOnSharedPreferenceChangeListener(configurationListener)
            val cm = this.context?.getSystemService(ConnectivityManager::class.java)
            networkRegistered = runCatching {
                val request = NetworkRequest.Builder().apply {
                    if (Build.VERSION.SDK_INT >= 30) clearCapabilities()
                    else {
                        removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
                        removeCapability(NetworkCapabilities.NET_CAPABILITY_TRUSTED)
                        removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    }
                }
                cm?.registerNetworkCallback(request
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI).addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET).build(), networkCallback)
                cm != null
            }.getOrDefault(false)
            broadcastsRegistered = runCatching {
                val filter = IntentFilter(NativeLANHotspot.TETHER_STATE_CHANGED).apply {
                    addAction(android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION)
                    addAction("android.net.wifi.WIFI_AP_STATE_CHANGED")
                    addAction(Intent.ACTION_SCREEN_ON)
                    addAction(Intent.ACTION_USER_PRESENT)
                }
                if (Build.VERSION.SDK_INT >= 33) this.context?.registerReceiver(radioHints, filter, Context.RECEIVER_EXPORTED)
                else this.context?.registerReceiver(radioHints, filter)
                true
            }.getOrDefault(false)
        }
        update()
        completed()
    } }
    fun release(owner: String) { main.post {
        owners.release(owner)
        if (owners.isEmpty()) { main.removeCallbacks(release); main.postDelayed(release, 1_000) }
    } }
    fun refresh() = schedule(network = true)
    private fun schedule(network: Boolean = false, reannounce: Boolean = false) {
        if (network) networkDirty.set(true)
        if (reannounce) advertisementRefresh.networkChanged()
        if (!signalQueued.compareAndSet(false, true)) return
        main.post {
            if (!watching) { signalQueued.set(false); return@post }
            main.removeCallbacks(reconcile)
            main.postDelayed(reconcile, 150L)
        }
    }
    private fun shutdown() {
        main.removeCallbacks(reconcile); periodic.update(false); main.removeCallbacks(retryBindings); main.removeCallbacks(retryAdvertisement); main.removeCallbacks(retryConfiguration)
        signalQueued.set(false)
        ProductSignals.removeListener(signal); watching = false
        configurationPreferences?.unregisterOnSharedPreferenceChangeListener(configurationListener); configurationPreferences = null
        if (networkRegistered) runCatching { context?.getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(networkCallback) }
        networkRegistered = false
        if (broadcastsRegistered) runCatching { context?.unregisterReceiver(radioHints) }
        hasLocalSignal = false
        broadcastsRegistered = false; tetheredInterfaces = null; softAPEnabled = null; hotspotPublication.update(null); clearRoutes(); registrationBackoff.reset(); configurations = emptyList(); configurationRetryAt = 0; context = null
    }
    private fun clearRegistration() {
        generation++
        val old = registration; registration = null
        if (old != null) runCatching { context?.getSystemService(NsdManager::class.java)?.unregisterService(old) }
    }
    private fun clearRoutes(reinspect: Boolean = true, networkUnavailable: Boolean = false) {
        clearRegistration(); if (reinspect) networkDirty.set(true)
        if (networkUnavailable) listenerSet.networkUnavailable() else listenerSet.clear()
        publishEndpoints()
        main.removeCallbacks(retryBindings); main.removeCallbacks(retryAdvertisement)
    }
    private fun retryRegistration() {
        main.removeCallbacks(retryAdvertisement)
        main.postDelayed(retryAdvertisement, registrationBackoff.failed(android.os.SystemClock.elapsedRealtime()))
    }
    private fun update() {
        try { updateNow() } finally {
            val app = context
            periodic.update(app != null && owners.isNotEmpty() && hasLocalSignal && (ProductSettings(app).connectionEnabled || ProductSettings(app).allowMacResume) &&
                configurations.any { config -> NativeLANFallbackPolicy.needsInspection(
                    local.androidrelay.companion.relay.RelayPhoneSessions.current(config.pairingID)?.paths?.kind,
                    NativeLANHoldConnections.shared.contains(config.pairingID)) })
        }
    }
    private fun updateNow() {
        val app = context ?: return
        if (owners.isEmpty()) return
        val settings = ProductSettings(app)
        if (!settings.connectionEnabled && !settings.allowMacResume) { clearRoutes(); sharingState.reset(); return }
        if (sharingState.reconcile(settings.connected, settings.allowMacResume))
            listeners.forEach { it.sharingChanged(settings.connected, settings.allowMacResume) }
        val now = android.os.SystemClock.elapsedRealtime()
        if (configurationDirty.get()) {
            if (now < configurationRetryAt) return
            configurationDirty.set(false)
            val next = RelayConfigurationStore.enabledConfigurations(app)
            if (RelayConfigurationStore.readFailure != null) {
                clearRoutes(); configurations = emptyList(); configurationDirty.set(true); configurationRetryAt = now + 30_000
                main.removeCallbacks(retryConfiguration); main.postDelayed(retryConfiguration, 30_000); return
            }
            configurationRetryAt = 0; main.removeCallbacks(retryConfiguration)
            if (configurations != next) {
                configurations = next
                local.androidrelay.companion.relay.RelayPhoneSessions.reconcile(app, next, RelayConfigurationStore.primaryPairingID(app))
                if (next.isEmpty()) clearRoutes() else networkDirty.set(true)
            }
        }
        if (configurations.isEmpty()) return
        if (networkDirty.getAndSet(false)) {
            val cm = app.getSystemService(ConnectivityManager::class.java)
            val downstream = tethered(app).toMutableSet()
            val knownLAN = downstream.toMutableSet(); val excluded = linkedSetOf<String>()
            val wifi = mutableSetOf<String>()
            for (network in cm?.allNetworks.orEmpty()) {
                val name = cm?.getLinkProperties(network)?.interfaceName ?: continue
                val cap = cm?.getNetworkCapabilities(network) ?: continue
                if (cap.hasTransport(NetworkCapabilities.TRANSPORT_VPN) || cap.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) excluded.add(name)
                else if (cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || cap.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                    knownLAN.add(name)
                    if (!cap.isLANClient(name, downstream)) downstream.add(name)
                    if (cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) wifi.add(name)
                }
            }
            val clients = knownLAN - downstream
            val inspection = runCatching { NetworkInterface.getNetworkInterfaces().toList().filter {
                NativeLANInterfacePolicy.permits(it.name, it.isUp, it.isLoopback, it.isPointToPoint, it.name in knownLAN, it.name in excluded)
            }.flatMap { network -> network.inetAddresses.toList().mapNotNull { address ->
                runCatching { NativeLANBinding(InetSocketAddress(address, 0), network.name).also { it.validate() } }.getOrNull()
            } } }
            val bindings = inspection.getOrDefault(emptyList())
            val hotspot = NativeLANHotspot.reported(if (inspection.isFailure) null else bindings.filter {
                NativeLANHotspot.downstream(it.interfaceName, downstream, clients, softAPEnabled == true)
            }.mapNotNull { it.endpoint.address?.hostAddress }, softAPEnabled)
            wifiInterfaces = wifi - downstream
            hotspotPublication.update(hotspot)
            if (inspection.isFailure) { networkDirty.set(true); return }
            val nextSignal = bindings.isNotEmpty() || softAPEnabled == true || downstream.isNotEmpty()
            if (hasLocalSignal != nextSignal) { hasLocalSignal = nextSignal; ProductSignals.localChanged() }
            if (bindings.isEmpty()) { clearRoutes(reinspect = false, networkUnavailable = true); return }
            val addressesChanged = listenerSet.reconcile(bindings, now) { binding ->
                val listener = NativeLANSocketListener(NativeLANSessionEndpointFactory(app, { pairingID -> RelayConfigurationStore.loadPairing(app, pairingID) }),
                    terminated = { exact -> main.post {
                        listenerSet.terminated(exact, android.os.SystemClock.elapsedRealtime())
                        if (listeners.isEmpty()) clearRegistration()
                        publishEndpoints()
                        listenerSet.remaining(android.os.SystemClock.elapsedRealtime())?.let { main.postDelayed(retryBindings, it) }
                    } })
                try {
                    listener.start(binding)
                    listener
                } catch (error: java.net.BindException) { listener.close(); throw error }
                catch (_: Exception) { listener.close(); null }
            }
            endpointPublication.update(listenerSet.endpoints,
                lanIPv4(bindings.filter { it.interfaceName in clients }.map { it.endpoint.address }))
            if (addressesChanged) { advertisementRefresh.networkChanged(); registrationBackoff.reset() }
            main.removeCallbacks(retryBindings)
            listenerSet.remaining(now)?.let { main.postDelayed(retryBindings, it) }
        }
        if (advertisementRefresh.consume() && registration != null) clearRegistration()
        if (listeners.isEmpty() || registration != null) return
        val wait = registrationBackoff.remaining(now)
        if (wait > 0) {
            main.removeCallbacks(retryAdvertisement); main.postDelayed(retryAdvertisement, wait); return
        }
        main.removeCallbacks(retryAdvertisement)
        val token = generation
        val info = NsdServiceInfo().apply {
            serviceName = advertisementName; serviceType = RelayIdentity.discoveryType; setPort(listeningPort); setAttribute("v", "2")
            if (Build.VERSION.SDK_INT >= 33) setNetwork(null)
        }
        val nsd = app.getSystemService(NsdManager::class.java)
        val callback = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(service: NsdServiceInfo) { main.post { if (token != generation) runCatching { nsd.unregisterService(this) } else { registrationBackoff.reset() } } }
            override fun onRegistrationFailed(service: NsdServiceInfo, code: Int) { main.post { if (token == generation) { clearRegistration(); retryRegistration() } } }
            override fun onServiceUnregistered(service: NsdServiceInfo) { main.post {
                if (token == generation && registration === this) {
                    registration = null; generation++
                    registrationBackoff.reset(); networkDirty.set(true); schedule()
                }
            } }
            override fun onUnregistrationFailed(service: NsdServiceInfo, code: Int) { main.post {
                if (token == generation && registration === this) { registration = null; generation++; retryRegistration() }
            } }
        }
        registration = callback
        try { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, callback) }
        catch (_: Exception) { clearRegistration(); retryRegistration() }
    }
}
