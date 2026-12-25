package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText

import android.app.NotificationChannel
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import local.androidrelay.companion.MainActivity
import local.androidrelay.companion.QuickShareNotificationActions
import local.androidrelay.companion.R
import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import local.androidrelay.companion.product.ProductAPI
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductRuntime
import local.androidrelay.companion.maccontrol.MacControlClient
import org.json.JSONObject
import local.androidrelay.companion.protocolv2.*
import java.util.UUID

internal open class RelayPairingConnection(context: android.content.Context, private val pairingID: String,
    private val notifyChanged: () -> Unit, private val stopped: () -> Unit) : android.content.ContextWrapper(context), RelayWebSocketClient.Listener {
    private val handler = Handler(Looper.getMainLooper())
    @Volatile private var client: RelayWebSocketClient? = null
        set(value) {
            if (field !== value) { callRoute?.invoke(); callRoute = null }
            field = value
        }
    private var activeConfiguration: RelayConfiguration? = null
    private var serverURL: String? = null
    private var publisher: RelaySnapshotPublisher? = null
    private var shouldRun = false
    private var reconnectBackoff = RelayReconnectBackoff()
    private var lastAuthenticatedAtMs: Long? = null
    private val reconnect = RelayReconnectSchedule(SystemClock::elapsedRealtime,
        { task, delay -> handler.postDelayed(task, delay) }, { handler.removeCallbacks(it) }, ::connect,
        alarm = { at -> RelayReconnectAlarm.schedule(this, pairingID, at) },
        cancelAlarm = { RelayReconnectAlarm.cancel(this, pairingID) })
    private val reconnectWake by lazy { RelayReconnectWake.create(this) }
    private val reconnectAlarmFired: () -> Unit = {
        reconnectWake.alarm()
        handler.post { if (!reconnect.alarmFired() || !hasUsableNetwork()) reconnectWake.finished() }
    }
    private val localAuthenticationListener: (String) -> Unit = { id ->
        if (id == pairingID) handler.post { localSessionAuthenticated() }
    }
    private var wakeReceiverRegistered = false
    private val wakeReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            handler.post { wakeReconnect() }
        }
    }
    private val retryNetwork = Runnable(::connect)
    private val returnToPrimary: Runnable = Runnable {
        val configuration = activeConfiguration ?: return@Runnable
        val current = client ?: return@Runnable
        if (!current.isOpen || serverURL != configuration.fallbackServerURL) return@Runnable
        current.connect(relayNetwork(), configuration.serverURL)
        handler.postDelayed(returnToPrimary, 60_000)
    }
    private var requests = RelayWorkQueues { Log.w(TAG, "work.failed.${it.javaClass.simpleName}") }
    private val snapshotLock = Any()
    private var snapshotQueued = false
    private data class SnapshotPublication(val client: RelayWebSocketClient, val session: RelayPhoneSession,
        val force: Boolean, val acknowledged: Map<String, String>?, val refreshPassive: Boolean)
    private var pendingSnapshot: SnapshotPublication? = null
    private val retrySnapshot = Runnable { queuePendingSnapshot() }
    private var eventObserver: RelayEventObserver? = null
    private var macControlSession = ""
    private val snapshotEvents = RelaySignalCoalescer(
        EVENT_COALESCE_MILLISECONDS,
        schedule = { task, delay -> handler.postDelayed(task, delay) },
        cancel = { handler.removeCallbacks(it) },
        publish = { publishSnapshot() },
    )
    private val networkRecovery = RelayNetworkRecovery({ reconnectBackoff },
        { reconnect.clear() }, SystemClock::elapsedRealtime,
        { task, delay -> handler.postDelayed(task, delay) }, { handler.removeCallbacks(it) }, ::updateDefaultNetwork)
    private lateinit var connectivity: ConnectivityManager
    private val reachability = RelayNetworkReachability()
    private val validationFallback = ConditionalFallback(30_000,
        { task, delay -> handler.postDelayed(task, delay) }, { handler.removeCallbacks(it) }) { reconcileNetworkEvidence(); connect() }
    private var defaultNetwork: Network? = null
    private var cellularNetwork: Network? = null
    private var cellularRequested = false
    private var cellularRetryAt = 0L
    private val cellularCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            cellularNetwork = network; cellularRetryAt = 0
            reachability.available(network.networkHandle)
            Log.i("RelayIndependent", "network.standby_available network=${network.networkHandle}")
            if (shouldRun && (client == null || client?.isReady == true)) connect()
        }
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = capabilitiesChanged(network, capabilities)
        override fun onLost(network: Network) {
            if (cellularNetwork == network) cellularNetwork = null
            lostNetwork(network)
        }
    }
    private val carrierCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onLost(network: Network) { lostNetwork(network) }
    }
    private fun requestCellularStandby() {
        if (!shouldRun || !reachability.needsCellular(defaultNetwork?.networkHandle)) {
            if (cellularRequested) {
                runCatching { connectivity.unregisterNetworkCallback(cellularCallback) }
                cellularRequested = false; cellularNetwork = null
            }
            return
        }
        if (cellularRequested) return
        runCatching {
            connectivity.requestNetwork(NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), cellularCallback, handler)
            cellularRequested = true
        }.onFailure { Log.w(TAG, "cellular.standby_unavailable.${it.javaClass.simpleName}") }
    }
    private fun relayNetwork(): Network? {
        val id = reachability.select(cellularNetwork?.networkHandle, defaultNetwork?.networkHandle,
            SystemClock.elapsedRealtime() >= cellularRetryAt,
            authenticated = client?.networkID?.takeIf { client?.hasAuthenticatedSignaling(it) == true && !reachability.usable(it) }) ?: return null
        return listOfNotNull(cellularNetwork, defaultNetwork).firstOrNull { it.networkHandle == id }
    }
    private fun localPeerRoute(network: Network?): Boolean {
        if (network == null) return false
        val capabilities = connectivity.getNetworkCapabilities(network) ?: return false
        return (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) &&
            connectivity.getLinkProperties(network)?.linkAddresses?.any { !it.address.isAnyLocalAddress && !it.address.isLoopbackAddress } == true
    }
    private fun capabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
        val evidence = RelayNetworkReachability.Evidence(
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL))
        if (!reachability.update(network.networkHandle, evidence)) return
        client?.defaultNetworkChanged(defaultNetwork?.networkHandle, reachability.usable(defaultNetwork?.networkHandle), localPeerRoute(defaultNetwork))
        if (shouldRun) requestCellularStandby()
        if (shouldRun && reachability.shouldReconnect(client?.isReady, client?.networkID)) {
            if (reconnect.waitsForServer) reconnect.wake()
            else { reconnect.clear(); connect() }
        }
    }
    private fun reconcileNetworkEvidence() {
        defaultNetwork = connectivity.activeNetwork
        val observed = listOfNotNull(defaultNetwork, cellularNetwork).distinct()
        reachability.retain(observed.map { it.networkHandle }.toSet())
        for (network in observed) {
            reachability.available(network.networkHandle)
            connectivity.getNetworkCapabilities(network)?.let { capabilitiesChanged(network, it) }
                ?: reachability.lost(network.networkHandle)
        }
        RelayPhoneSessions.current(pairingID)?.paths?.probeNow()
        local.androidrelay.companion.bridge.NativeLANRuntime.refresh()
    }
    private fun networkWait() {
        if (RelayPhoneSessions.current(pairingID)?.paths?.current != null) return
        val reason = if (reachability.hasSignal) "network_unvalidated" else "network_unavailable"
        val label = if (reachability.hasSignal) UiText.text("신호는 있지만 인터넷 연결 안 됨") else UiText.text("네트워크 대기")
        state(RelayConnectionPhase.NETWORK_WAIT, reason)
        RelayRuntimeState.update(pairingID, false, label)
        updateNotification(label)
    }
    private fun scheduleValidationFallback() {
        if (!shouldRun) { validationFallback.update(false); return }
        val path = RelayPhoneSessions.current(pairingID)?.paths?.kind
        validationFallback.update(reachability.fallbackDelay(path in setOf(PathManager.Kind.USB, PathManager.Kind.LAN, PathManager.Kind.WIRELESS_ADB),
            remoteAnswered = path in setOf(PathManager.Kind.RELAY_DIRECT, PathManager.Kind.RELAY_WSS),
            signalingPending = client?.hasSignalingOnNetwork(relayNetwork()?.networkHandle) == true,
            retryPending = reconnect.isPending)
            != null)
    }
    private fun lostNetwork(network: Network) {
        reachability.lost(network.networkHandle)
        if (!shouldRun) return
        val lostSignaling = client?.hasSignalingOnNetwork(network.networkHandle) == true
        client?.networkLost(network.networkHandle)
        if (lostSignaling) reconnect.clear()
        if (defaultNetwork == network) defaultNetwork = connectivity.activeNetwork?.takeUnless { it == network }
        if (cellularNetwork == network) cellularNetwork = null
        requestCellularStandby()
        connect()
    }
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            defaultNetwork = network
            reachability.available(network.networkHandle)
            client?.defaultNetworkChanged(network.networkHandle, reachability.usable(network.networkHandle), localPeerRoute(network))
            networkRecovery.available(network.networkHandle)
        }
        override fun onLost(network: Network) {
            reachability.lost(network.networkHandle)
            if (defaultNetwork == network) defaultNetwork = null
            requestCellularStandby()
            networkRecovery.lost(network.networkHandle)
        }
        override fun onLinkPropertiesChanged(network: Network, properties: android.net.LinkProperties) {
            if (network == defaultNetwork) client?.defaultNetworkChanged(network.networkHandle,
                reachability.usable(network.networkHandle), localPeerRoute(network))
            networkRecovery.linkPropertiesChanged(network.networkHandle,
                RelayNetworkRecovery.Link(properties.interfaceName, properties.linkAddresses.map { it.address }.toSet()),
                client?.takeIf { it.networkID == network.networkHandle }?.localAddress)
        }
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            capabilitiesChanged(network, capabilities)
        }
    }
    private var screenInteractive = false
    private val localSignalListener: () -> Unit = {
        handler.post {
            if (RelayPhoneSessions.current(pairingID)?.paths?.current != null) {
                RelayRuntimeState.update(pairingID, true, connectedLabel())
                updateNotification(connectedLabel())
            }
            if (shouldRun && RelayPhoneSessions.current(pairingID)?.paths?.current == null) {
                if (!hasUsableNetwork()) networkWait()
                else if (RelayRuntimeState.connection(pairingID)?.phase == RelayConnectionPhase.CONNECTED) {
                    state(RelayConnectionPhase.WAITING_FOR_MAC)
                    RelayRuntimeState.update(pairingID, false, UiText.text("Mac 연결 대기 중"))
                }
            }
            if (shouldRun && local.androidrelay.companion.product.ProductSettings(this).connected &&
                !reconnectBackoff.authenticationStopped) {
                reconnect.carrierChanged(RelayPhoneSessions.current(pairingID)?.paths?.current != null)
            }
            scheduleValidationFallback()
            val interactive = getSystemService(android.os.PowerManager::class.java).isInteractive
            if (interactive && !screenInteractive) {
                RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.SCREEN_ON)
                reconcileNetworkEvidence()
                connect()
                client?.helloNow()
            }
            screenInteractive = interactive
        }
    }

    private val signalListener: () -> Unit = { local.androidrelay.companion.notifications.NotificationListenerHealth.ensure(this); snapshotEvents.signal(); localSignalListener() }
    private val callListener: (V2Event) -> Unit = { event ->
        val source = client
        val snapshot = publisher
        if (source != null && snapshot != null && source.isReady) {
            if (!requests.event { if (source === client) snapshot.publishCall(source, event) }) source.fail("call_event_overflow")
        }
    }

    fun initialize() {
        RelayFailureDiagnostics.install(filesDir)
        RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.SERVICE_CREATED)
        screenInteractive = getSystemService(android.os.PowerManager::class.java).isInteractive
        local.androidrelay.companion.notifications.NotificationListenerHealth.ensure(this)
        connectivity = getSystemService(ConnectivityManager::class.java)
        ProductSignals.install(this)
        local.androidrelay.companion.clipboard.BackgroundClipboard.initialize(this)
        ProductSignals.addListener(signalListener)
        ProductSignals.addCallListener(callListener)
        ProductSignals.addLocalListener(localSignalListener)
        eventObserver = RelayEventObserver(this).also(RelayEventObserver::start)
        reconcileNetworkEvidence()
        connectivity.registerDefaultNetworkCallback(networkCallback, handler)
        connectivity.registerNetworkCallback(NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), carrierCallback, handler)
        RelayReconnectAlarm.register(pairingID, reconnectAlarmFired)
        RelayPhoneSessions.addLocalAuthenticationListener(localAuthenticationListener)
        wakeReceiverRegistered = runCatching {
            val filter = android.content.IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_USER_PRESENT)
                addAction(Intent.ACTION_POWER_CONNECTED)
            }
            if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(wakeReceiver, filter, RECEIVER_NOT_EXPORTED)
            else registerReceiver(wakeReceiver, filter)
            true
        }.getOrDefault(false)
    }

    private fun wakeReconnect() {
        if (!shouldRun || reconnectBackoff.authenticationStopped) return
        if (reconnect.wake()) Log.i(TAG, "reconnect.wake")
    }

    private fun localSessionAuthenticated() {
        if (reconnectBackoff.authenticationFailures == 0) return
        reconnectBackoff.authenticationCleared()
        getSharedPreferences("relay_waiting_state_" + pairingID, MODE_PRIVATE).edit()
            .putInt("authenticationFailures", 0).apply()
        if (!shouldRun) return
        reconnect.clear()
        connect()
    }

    fun start(intent: Intent?) {
        val settings = local.androidrelay.companion.product.ProductSettings(this)
        if (!settings.mobileDataEnabled || !settings.connected) {
            stopped()
            return
        }
        if (intent?.action == "retry") RelayEventObserver.reconcileNow()
        if (intent?.action == "retry") getSharedPreferences("relay_waiting_state_" + pairingID, MODE_PRIVATE).edit()
            .putInt("attempts", 0).putInt("authenticationFailures", 0).apply()
        if (intent?.action != "retry" && shouldRun && activeConfiguration == RelayConfigurationStore.loadPairing(this, pairingID)) return
        val replaceCarrier = intent?.action == "retry" || shouldRun
        if (intent?.action == "retry") RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.EXPLICIT_RETRY)
        else if (shouldRun) RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.CONFIGURATION_CHANGED)
        reconnect.clear()
        val saved = RelayAuthenticatedPeerHistory.preferences(this, pairingID)
        val configuration = RelayConfigurationStore.loadPairing(this, pairingID)
        if (configuration?.localOnly == true) { stopped(); return }
        if (activeConfiguration != configuration) serverURL = configuration?.serverURL
        activeConfiguration = configuration
        val pairingID = configuration?.pairingID
        if (pairingID != null && saved.getString("pairingID", null) != pairingID) {
            saved.edit().clear().putString("pairingID", pairingID).apply()
        }
        reconnectBackoff = RelayReconnectBackoff().also { it.resume(saved.getInt("attempts", 0), saved.getInt("authenticationFailures", 0),
            peerPresenceAvailable = configuration?.relayProtocolVersion == 2) }
        lastAuthenticatedAtMs = saved.getLong("lastAuthenticatedAtMs", 0).takeIf { it > 0 }
        shouldRun = true
        if (reconnectBackoff.authenticationStopped) { state(RelayConnectionPhase.AUTHENTICATION_REQUIRED, "authentication", notification = UiText.text("Mac에서 이 폰을 다시 페어링해 주세요")); return }
        reconcileNetworkEvidence()
        requestCellularStandby()
        Log.i(TAG, "service.start fallback=${configuration?.fallbackServerURL != null}")
        if (replaceCarrier) retryRelayCarrier() else connect()
        return
    }

    fun close() {
        RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.SERVICE_STOPPED)
        shouldRun = false
        activeConfiguration = null
        runCatching { connectivity.unregisterNetworkCallback(networkCallback) }
        runCatching { connectivity.unregisterNetworkCallback(carrierCallback) }
        if (cellularRequested) runCatching { connectivity.unregisterNetworkCallback(cellularCallback) }
        cellularRequested = false; cellularNetwork = null
        snapshotEvents.close()
        validationFallback.update(false)
        reconnect.clear()
        reconnectWake.finished()
        RelayReconnectAlarm.unregister(pairingID, reconnectAlarmFired)
        RelayPhoneSessions.removeLocalAuthenticationListener(localAuthenticationListener)
        if (wakeReceiverRegistered) runCatching { unregisterReceiver(wakeReceiver) }
        wakeReceiverRegistered = false
        handler.removeCallbacksAndMessages(null)
        ProductSignals.removeListener(signalListener)
        ProductSignals.removeCallListener(callListener)
        ProductSignals.removeLocalListener(localSignalListener)
        eventObserver?.stop()
        eventObserver = null
        requests.close()
        client?.close()
        client = null
        RelayRuntimeState.update(pairingID, false, UiText.text("중지됨"))
        state(RelayConnectionPhase.STOPPED)
        Log.i(TAG, "service.stop")
    }


    override fun onConnected(source: RelayWebSocketClient) {
        if (source === client) clearAuthenticatedState()
        val opened = source.serverURL
        handler.post {
            if (source !== client) return@post
            reconnect.clear()
            reconnectWake.connected()
            serverURL = opened
            handler.removeCallbacks(returnToPrimary)
            if (opened == activeConfiguration?.fallbackServerURL) handler.postDelayed(returnToPrimary, 60_000)
            if (RelayPhoneSessions.current(pairingID)?.paths?.current != null) {
                Log.i(TAG, "signaling.connected.direct_retained")
                return@post
            }
            state(if (activeConfiguration?.relayProtocolVersion == 2) RelayConnectionPhase.POLICY else RelayConnectionPhase.HANDSHAKING)
            RelayRuntimeState.update(pairingID, false, UiText.text("Mac을 기다리는 중이에요"))
            updateNotification(UiText.text("Mac을 기다리는 중이에요"))
        }
    }
    override fun onPresence(source: RelayWebSocketClient, present: Boolean) {
        handler.post {
            if (source !== client) return@post
            if (RelayPhoneSessions.current(pairingID)?.paths?.current != null) return@post
            state(if (present) RelayConnectionPhase.HANDSHAKING else RelayConnectionPhase.WAITING_FOR_MAC)
            if (!present) {
                RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.PEER_ABSENT)
                RelayRuntimeState.update(pairingID, false, UiText.text("Mac을 기다리는 중이에요"))
                updateNotification(UiText.text("Mac을 기다리는 중이에요"))
            } else {
                updateNotification(UiText.text("Mac을 기다리는 중이에요"))
            }
        }
    }
    override fun onReady(source: RelayWebSocketClient) {
        if (source === client) RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.SESSION_READY)
        authenticated(source)
        handler.post {
            if (source !== client || !source.isReady) return@post
            callRoute?.invoke()
            callRoute = publisher?.followCallRoute(source, { announce ->
                requests.event { if (source === client) announce() }
            })
            publishSnapshot(force = true)
            if (source.networkID != relayNetwork()?.networkHandle) connect()
        }
    }
    private var callRoute: (() -> Unit)? = null
    private var authenticatedSource: RelayWebSocketClient? = null
    private var authenticatedAuthority: RelayPhoneSession? = null
    private fun clearAuthenticatedState() = synchronized(this) {
        authenticatedSource = null; authenticatedAuthority = null
    }
    private fun authenticated(source: RelayWebSocketClient) {
        if (source !== client || !source.isReady) return
        val authority = source.session ?: return
        if (RelayPhoneSessions.isPrimary(authority)) ProductRuntime.markMacSeen()
        synchronized(this) {
            if (authenticatedSource === source && authenticatedAuthority === authority) return
            authenticatedSource = source; authenticatedAuthority = authority
        }
        handler.post {
            if (source !== client || source.session !== authority || !source.isReady) return@post
            synchronized(this) { authenticatedSource = source; authenticatedAuthority = authority }
            RelayFailureDiagnostics.flush(source)
            reconnectBackoff.authenticated()
            reconnectWake.connected()
            RelayAuthenticatedPeerHistory.authenticated(this, pairingID)
            networkRecovery.noteSucceeded()
            RelayRuntimeState.update(pairingID, true, connectedLabel())
            state(RelayConnectionPhase.CONNECTED)
            updateNotification(connectedLabel())
        }
    }
    override fun onRecord(source: RelayWebSocketClient, record: V2OpenedRecord, cost: local.androidrelay.companion.product.ContentReadCost) {
        if (source !== client) return
        authenticated(source)
        if (record.kind == V2RecordKind.MAC_CONTROL_REPLY) {
            val envelope = MacControlV2Adapter.envelope(record.plaintext, record.kind)
            MacControlClient.receive(source.session?.owner ?: return, envelope.replyTo, RelayEnvelopeCodec.payload(envelope))
            return
        }
        (record.message as? V2ProductRequest)?.let { request ->
            val authority = source.session
            source.dispatch(request, cost) { handler.post {
                if (source === client && source.session === authority) publishSnapshot(force = true,
                    acknowledged = RelaySnapshotRevisions.acknowledged(request.parameters),
                    refreshPassive = request.parameters["refreshStatus"] in listOf(true, "true"))
            } }
        }
    }

    private fun state(phase: RelayConnectionPhase, reason: String? = null, retryAt: Long? = null, notification: String? = null) {
        if (phase != RelayConnectionPhase.CONNECTED) clearAuthenticatedState()
        activeConfiguration?.let { lastAuthenticatedAtMs = RelayAuthenticatedPeerHistory.latest(this, it.pairingID) }
        RelayRuntimeState.transition(pairingID, RelayConnectionState(phase, lastAuthenticatedAtMs, retryAt, reason,
            activeConfiguration != null, client?.hasPresence == true,
            RelayPresenceCapability.configured(activeConfiguration?.relayProtocolVersion))) { next ->
            if (notification != null) updateNotification(notification, next)
        }
    }

    private fun retryRelayCarrier() {
        reconnect.clear()
        val previous = client; client = null
        previous?.close("retry")
        reconnectBackoff = RelayReconnectBackoff()
        connect()
    }

    override fun onDisconnected(source: RelayWebSocketClient, reason: String) {
        val failedServerURL = source.serverURL
        handler.post {
            if (source !== client || source.isOpen) return@post
            activeConfiguration?.let { configuration ->
                configuration.fallbackServerURL?.let { fallback ->
                    serverURL = if (failedServerURL == fallback) configuration.serverURL else fallback
                }
            }
            if (source.retainingDirectSession || RelayPhoneSessions.current(pairingID)?.paths?.current != null) {
                RelayFailureDiagnostics.connection(reason)
                Log.i(TAG, "signaling.disconnected.direct_retained.$reason")
                scheduleReconnect(reason, source.retryAfterSeconds)
                return@post
            }
            client = null
            source.close()
            RelayFailureDiagnostics.connection(reason)
            Log.i(TAG, "socket.disconnected.$reason")
            if (RelayPhoneSessions.current(pairingID)?.paths?.current == null) RelayRuntimeState.update(pairingID, false, UiText.text("다시 연결 대기 중"))
            scheduleReconnect(reason, source.retryAfterSeconds)
        }
    }

    override fun onDialFailed(source: RelayWebSocketClient, network: Long?, beforeOpen: Boolean) {
        handler.post {
            if (source !== client || !shouldRun) return@post
            if (network != null && network == cellularNetwork?.networkHandle && network != defaultNetwork?.networkHandle) {
                cellularRetryAt = SystemClock.elapsedRealtime() + 30_000
                if (!source.isOpen && activeConfiguration?.fallbackServerURL == null) connect()
                handler.removeCallbacks(retryNetwork)
                handler.postDelayed(retryNetwork, 30_000)
            } else if (network != null && network == defaultNetwork?.networkHandle && source.isOpen && source.networkID != network) {
                handler.removeCallbacks(retryNetwork)
                handler.postDelayed(retryNetwork, 30_000)
            }
        }
    }

    private fun connect() {
        if (!shouldRun || reconnectBackoff.authenticationStopped) return
        scheduleValidationFallback()
        if (reconnect.isPending) return
        val settings = local.androidrelay.companion.product.ProductSettings(this)
        if (!settings.mobileDataEnabled || !settings.connected) {
            stopped()
            return
        }
        val configuration = RelayConfigurationStore.loadPairing(this, pairingID)
        RelayStartupCoordinator.storageReadResult(this)
        if (configuration == null) {
            val message = RelayConfigurationStore.readFailure ?: UiText.text("Mac에서 인터넷 연결을 먼저 설정해 주세요")
            activeConfiguration = null
            state(if (RelayConfigurationStore.readFailure == null) RelayConnectionPhase.UNCONFIGURED else RelayConnectionPhase.STOPPED,
                if (RelayConfigurationStore.readFailure == null) null else "pairing_storage_unavailable")
            RelayRuntimeState.update(pairingID, false, RelayConfigurationStore.readFailure ?: UiText.text("설정 필요"))
            updateNotification(message)
            stopped()
            return
        }
        if (configuration.localOnly) { stopped(); return }
        val previousConfiguration = activeConfiguration
        if (previousConfiguration != configuration || serverURL == null) serverURL = configuration.serverURL
        val waiting = getSharedPreferences("relay_waiting_state_" + pairingID, MODE_PRIVATE)
        if (waiting.getString("pairingID", null) != configuration.pairingID) {
            waiting.edit().clear().putString("pairingID", configuration.pairingID).apply()
            lastAuthenticatedAtMs = null; reconnectBackoff = RelayReconnectBackoff()
        }
        activeConfiguration = configuration
        val network = relayNetwork()
        val retained = client?.takeIf { previousConfiguration == configuration &&
            (it.isReady || it.hasSignalingOnNetwork(network?.networkHandle)) }
        if (retained != null) {
            if (!hasUsableNetwork()) { networkWait(); return }
            retained.defaultNetworkChanged(defaultNetwork?.networkHandle, reachability.usable(defaultNetwork?.networkHandle), localPeerRoute(defaultNetwork))
            network?.let { networkRecovery.noteDial(it.networkHandle, defaultNetwork?.networkHandle) }
            retained.connect(network, serverURL!!)
            Log.i(TAG, "signaling.reconnect.direct_retained")
            return
        }
        if (!hasUsableNetwork()) {
            val old = client; client = null; old?.close()
            networkWait()
            return
        }
        val previous = client
        client = null
        previous?.close()
        activeConfiguration = configuration
        val next = RelayWebSocketClient(configuration, this, RelayDeviceIdentity.read(this), applicationContext,
            interactive = { getSystemService(android.os.PowerManager::class.java).isInteractive })
        client = next
        macControlSession = UUID.randomUUID().toString().lowercase()
        if (publisher == null || previousConfiguration != configuration) {
            publisher = RelaySnapshotPublisher(this, configuration)
        }
        next.defaultNetworkChanged(defaultNetwork?.networkHandle, reachability.usable(defaultNetwork?.networkHandle), localPeerRoute(defaultNetwork))
        network?.let { networkRecovery.noteDial(it.networkHandle, defaultNetwork?.networkHandle) }
        next.connect(network, serverURL!!)
        state(RelayConnectionPhase.CONNECTING, if (configuration.relayProtocolVersion == 1) "relay_presence_unavailable" else null)
        if (RelayPhoneSessions.current(pairingID)?.paths?.current == null) {
            RelayRuntimeState.update(pairingID, false, UiText.text("연결 중"))
            updateNotification(UiText.text("인터넷 연결 중"))
        }
        Log.i(TAG, "socket.connecting")
    }

    private fun scheduleReconnect(reason: String? = null, retryAfterSeconds: Long = 0) {
        if (!shouldRun) return
        reconnect.clear()
        val firstFallbackAttempt = activeConfiguration?.fallbackServerURL != null && reconnectBackoff.attempts < 2 && reason != "authentication"
        var delay = reconnectBackoff.delay(reason == "authentication", retryAfterSeconds,
            peerPresenceAvailable = activeConfiguration?.relayProtocolVersion == 2,
            activeCarrier = RelayPhoneSessions.current(pairingID)?.paths?.current != null)
        getSharedPreferences("relay_waiting_state_" + pairingID, MODE_PRIVATE).edit().putInt("attempts", reconnectBackoff.attempts)
            .putInt("authenticationFailures", reconnectBackoff.authenticationFailures).apply()
        if (delay == null) {
            state(RelayConnectionPhase.AUTHENTICATION_REQUIRED, reason, notification = UiText.text("Mac에서 이 폰을 다시 페어링해 주세요"))
            reconnectWake.finished()
            return
        }
        if (firstFallbackAttempt) delay = maxOf(100, retryAfterSeconds.coerceIn(0, 1800) * 1000)
        if (RelayPhoneSessions.current(pairingID)?.paths?.current == null) state(
            if (hasUsableNetwork()) RelayConnectionPhase.BACKOFF else RelayConnectionPhase.NETWORK_WAIT,
            reason, SystemClock.elapsedRealtime() + delay, notification = UiText.text("연결 끊김, 잠시 후 자동으로 다시 연결해요"))
        reconnect.retry(delay,
            activeCarrier = RelayPhoneSessions.current(pairingID)?.paths?.current != null,
            retryAfter = retryAfterSeconds.coerceIn(0, 1800) * 1000)
        if (delay >= RelayReconnectWake.LIMIT_MS) reconnectWake.finished()
        scheduleValidationFallback()
    }

    private fun hasUsableNetwork(): Boolean = relayNetwork() != null

    private fun updateDefaultNetwork(old: Long?, next: Long?, reason: String) {
        Log.i("RelayIndependent", "network.observed oldNetwork=$old newNetwork=$next reason=$reason elapsedRealtimeMs=${SystemClock.elapsedRealtime()}")
        if (!shouldRun) return
        val previous = client
        previous?.defaultNetworkChanged(defaultNetwork?.networkHandle, reachability.usable(defaultNetwork?.networkHandle), localPeerRoute(defaultNetwork))
        if (reason == "linkProperties" && old != null) previous?.networkLost(old)
        if (previous?.isReady == true) {
            reconnect.clear()
            connect()
            return
        }
        if (previous?.hasSignalingOnNetwork(relayNetwork()?.networkHandle) == true) {
            connect()
            return
        }
        client = null
        previous?.close("network_change")
        RelayFailureDiagnostics.lifecycle(if (next == null) RelayFailureDiagnostics.Lifecycle.NETWORK_UNAVAILABLE
            else RelayFailureDiagnostics.Lifecycle.NETWORK_CHANGED)
        getSharedPreferences("relay_waiting_state_" + pairingID, MODE_PRIVATE).edit().putInt("attempts", reconnectBackoff.attempts).apply()
        if (reconnectBackoff.authenticationStopped) return
        if (hasUsableNetwork()) connect()
        else {
            networkWait()
        }
    }

    private fun connectedLabel(): String {
        return when (RelayPhoneSessions.current(pairingID)?.paths?.kind) {
            PathManager.Kind.USB -> UiText.format("USB 연결 확인됨, {0}", ProductRuntime.macName)
            PathManager.Kind.LAN, PathManager.Kind.WIRELESS_ADB -> UiText.text("같은 Wi-Fi")
            PathManager.Kind.RELAY_DIRECT -> UiText.format("인터넷 연결됨, {0}", UiText.text("UDP 직결"))
            PathManager.Kind.RELAY_WSS -> UiText.format("인터넷 연결됨, {0}", UiText.text("네트워크"))
            null -> UiText.text("다시 연결 대기 중")
        }
    }

    private fun publishSnapshot(force: Boolean = false, acknowledged: Map<String, String>? = null, refreshPassive: Boolean = false) {
        val connection = client ?: return
        val authority = connection.session ?: return
        if (!shouldRun || !connection.isReady) return
        synchronized(snapshotLock) {
            if (connection !== client || connection.session !== authority) return
            val previous = pendingSnapshot?.takeIf { it.client === connection && it.session === authority }
            val unconditional = (force && acknowledged == null) ||
                (previous?.force == true && previous.acknowledged == null)
            pendingSnapshot = SnapshotPublication(connection, authority, force || previous?.force == true,
                if (unconditional) null else acknowledged?.toMap() ?: previous?.acknowledged,
                refreshPassive || previous?.refreshPassive == true)
        }
        queuePendingSnapshot()
    }

    private fun queuePendingSnapshot() {
        val enqueue = synchronized(snapshotLock) {
            if (snapshotQueued || pendingSnapshot == null) false
            else { snapshotQueued = true; true }
        }
        if (!enqueue) return
        val accepted = requests.snapshot {
            val options = synchronized(snapshotLock) {
                snapshotQueued = false
                pendingSnapshot.also { pendingSnapshot = null }
            }
            val snapshot = publisher
            if (shouldRun && options != null && snapshot != null && options.client === client &&
                options.client.session === options.session && options.client.isReady) {
                snapshot.publishChanges(options.client, options.force, options.acknowledged, options.refreshPassive)
            }
            queuePendingSnapshot()
        }
        if (!accepted) {
            synchronized(snapshotLock) { snapshotQueued = false }
            handler.removeCallbacks(retrySnapshot)
            if (shouldRun) handler.postDelayed(retrySnapshot, EVENT_COALESCE_MILLISECONDS)
        }
    }

    private fun updateNotification(message: String, connection: RelayConnectionState = RelayRuntimeState.connection(pairingID) ?: RelayConnectionState(RelayConnectionPhase.CONNECTING)) {
        notifyChanged()
    }
    companion object {
        private const val TAG = "RelayRecovery"
        private const val EVENT_COALESCE_MILLISECONDS = 250L
    }
}

internal fun relayForegroundConfigurations(read: () -> List<RelayConfiguration>, connected: Boolean,
    mobileDataEnabled: Boolean, restore: () -> Boolean, stop: () -> Unit): List<RelayConfiguration>? {
    val enabled = read()
    if (RelayProfileConnectionPolicy.keepsRelayForeground(enabled, connected, mobileDataEnabled)) return enabled
    if (!restore()) stop()
    return null
}

class RelayForegroundService : Service() {
    private val nativeOwner = "relay/" + UUID.randomUUID()
    private val handler = Handler(Looper.getMainLooper())
    private val connections = linkedMapOf<String, RelayPairingConnection>()
    private var active = false
    private val updateQueued = java.util.concurrent.atomic.AtomicBoolean()
    private val notificationQueued = java.util.concurrent.atomic.AtomicBoolean()
    private var lastNotificationTitle: QuickShareNotificationActions.Status? = null
    private var lastDebuggingState: String? = null
    private val debuggingChanged: () -> Unit = { requestNotification() }
    private val updateTask = Runnable { updateQueued.set(false); if (active) reconcile(null) }
    private val notifyTask = Runnable {
        notificationQueued.set(false)
        if (active) { val title = notificationTitle(); if (title != lastNotificationTitle || lastDebuggingState != QuickShareNotificationActions.stateKey(this, title)) getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(title)) }
    }
    private fun requestNotification() { if (notificationQueued.compareAndSet(false, true)) handler.post(notifyTask) }
    private val changed: () -> Unit = { if (updateQueued.compareAndSet(false, true)) handler.post(updateTask) }
    override fun onCreate() {
        super.onCreate()
        isRunning = true; active = true
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(CHANNEL_ID, getString(R.string.relay_channel_name), NotificationManager.IMPORTANCE_LOW))
        startForeground(NOTIFICATION_ID, notification())
        ProductSignals.addLocalListener(changed)
        ProductSignals.addListener(debuggingChanged)
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val transition = intent?.getStringExtra(local.androidrelay.companion.product.ProductSettings.HELPER_TRANSITION)
        if (transition != null) helperTransitionID = null
        local.androidrelay.companion.bridge.NativeLANRuntime.acquire(this, nativeOwner) { if (active && transition != null) helperTransitionID = transition }
        reconcile(intent)
        return START_STICKY
    }
    private fun reconcile(intent: Intent?) {
        if (!active) return
        val settings = local.androidrelay.companion.product.ProductSettings(this)
        val enabled = relayForegroundConfigurations(
            read = { RelayConfigurationStore.enabledConfigurations(this) },
            connected = settings.connected, mobileDataEnabled = settings.mobileDataEnabled,
            restore = { (settings.connectionEnabled || settings.allowMacResume) &&
                RelayStartupCoordinator.restore(this, rebindNotifications = false, forceStart = true) },
            stop = { stopSelf() }) ?: return
        val relay = RelayProfileConnectionPolicy.relayConfigurations(enabled, settings.connected, settings.mobileDataEnabled)
        val selected = RelayConfigurationStore.primaryPairingID(this)
        RelayPhoneSessions.reconcile(this, enabled, selected)
        RelayRuntimeState.selectPrimary(selected)
        val allowed = relay.map { it.pairingID }.toSet()
        connections.keys.filter { it !in allowed }.toList().forEach { connections.remove(it)?.close() }
        if (enabled.isEmpty()) { stopSelf(); return }
        RelayLocalConnectionState.sync(this, enabled, settings.connected)
        relay.forEach { config ->
            val engine = connections[config.pairingID] ?: run {
                lateinit var exact: RelayPairingConnection
                exact = RelayPairingConnection(this, config.pairingID, ::requestNotification,
                    { handler.post { if (connections[config.pairingID] === exact) { connections.remove(config.pairingID); exact.close() } } })
                connections[config.pairingID] = exact; exact.initialize(); exact
            }
            engine.start(intent)
        }
        requestNotification()
    }
    private fun notificationTitle(): QuickShareNotificationActions.Status {
        val profiles = RelayConfigurationStore.loadProfiles(this).filter { it.enabled }
        val connected = profiles.count { RelayPhoneSessions.current(it.pairingID)?.paths?.current != null ||
            RelayRuntimeState.connection(it.pairingID)?.phase == RelayConnectionPhase.CONNECTED }
        return if (profiles.size > 1) QuickShareNotificationActions.Status(RelayNotificationText.several(profiles.size, connected))
            else profiles.firstOrNull()?.let { profile ->
                val connection = RelayLocalConnectionState.forNotification(
                    RelayRuntimeState.connection(profile.pairingID) ?: RelayConnectionState(RelayConnectionPhase.CONNECTING),
                    RelayPhoneSessions.current(profile.pairingID)?.paths?.kind)
                val title = RelayNotificationText.title(connection, RelayRuntimeState.status(profile.pairingID), profile.displayName)
                if (RelayNotificationText.source(connection) == RelayNotificationTextSource.CONNECTED_MAC)
                    QuickShareNotificationActions.status(title, QuickShareNotificationActions.route()) else QuickShareNotificationActions.Status(title)
            } ?: QuickShareNotificationActions.Status(UiText.text("Mac 연결 대기 중"))
    }
    private fun notification(title: QuickShareNotificationActions.Status = notificationTitle()): Notification {
        lastNotificationTitle = title
        lastDebuggingState = QuickShareNotificationActions.stateKey(this, title)
        val intent = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return Notification.Builder(this, CHANNEL_ID).setSmallIcon(R.drawable.product_notification).setContentTitle(title.text)
            .setStyle(Notification.DecoratedCustomViewStyle())
            .setCustomContentView(QuickShareNotificationActions.content(this, title, intent))
            .setCustomBigContentView(QuickShareNotificationActions.content(this, title, intent, big = true))
            .setContentIntent(intent).setShowWhen(false).setOngoing(true).setOnlyAlertOnce(true).setVisibility(Notification.VISIBILITY_SECRET).build()
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() {
        active = false
        ProductSignals.removeLocalListener(changed)
        ProductSignals.removeListener(debuggingChanged)
        connections.values.toList().forEach { it.close() }; connections.clear()
        handler.removeCallbacksAndMessages(null)
        local.androidrelay.companion.bridge.NativeLANRuntime.release(nativeOwner)
        helperTransitionID = null; isRunning = false
        super.onDestroy()
    }
    companion object {
        @Volatile internal var helperTransitionID: String? = null
            private set
        @Volatile var isRunning = false
            private set
        private const val CHANNEL_ID = "android_relay_connection"
        private const val NOTIFICATION_ID = 32041
    }
}
