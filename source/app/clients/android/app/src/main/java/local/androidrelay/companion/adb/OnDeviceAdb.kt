package local.androidrelay.companion.adb

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import io.github.muntashirakon.adb.CancellableAdbConnection
import io.github.muntashirakon.adb.CancellablePairingConnection
import local.androidrelay.companion.bridge.NativeLANRuntime
import local.androidrelay.companion.bridge.isLANClient
import local.androidrelay.companion.clipboard.NativeClipboardBridge
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayConfiguration
import local.androidrelay.companion.relay.RelayConfigurationStore
import java.io.Closeable
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

object OnDeviceAdb {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean()
    private val generation = AtomicLong()
    private var app: Context? = null
    private var active: Closeable? = null
    private val recoveryGate = LocalAdbRecoveryGate()
    private var pendingRetry: Runnable? = null
    private val recoverySignals = LocalAdbRecoverySignals()
    @Volatile var phase = "idle"; private set
    @Volatile var failure = ""; private set
    @Volatile private var trustRefused = false
    @Volatile private var operationStage = "idle"
    private val readiness = LocalAdbReadiness(ProductSignals::changed)
    private val refusedPort = LocalAdbRefusedPort(ProductSignals::changed)
    @Volatile internal var macListenerPort = 0; private set
    val isBusy: Boolean get() = busy.get()
    private fun prefs(context: Context) = context.getSharedPreferences("local_adb", Context.MODE_PRIVATE)
    fun isPaired(context: Context) = prefs(context).getBoolean("paired", false)
    fun isConfigured(context: Context) = isPaired(context) &&
        context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED
    fun allowed(context: Context) = Build.VERSION.SDK_INT >= 31
    fun isReady(context: Context) = isConfigured(context) && readiness.ready(wirelessAvailable(context))
    internal fun wirelessPort(context: Context): Int {
        if (!isConfigured(context)) return 0
        val wireless = wirelessAvailable(context)
        return readiness.wirelessPort(wireless).takeIf { it != 0 }
            ?: if (trustRefused) refusedPort.reported(wireless) else 0
    }

    internal fun screenReadiness(context: Context): AdbScreenReadiness {
        val adbReady = isReady(context)
        val brokerReady = !adbReady && RetainedShellBrokerOwner.alive(context)
        val helperReady = !adbReady && !brokerReady && brokerApproved(context) &&
            ProductSettings(context).run { connected && enabled("screen") } &&
            (ApprovedLocalShellBootstrap.available(context) || NativeClipboardBridge.canStartRetainedShell(context))
        return AdbScreenReadiness(adbReady, brokerReady, helperReady)
    }
    fun isScreenReady(context: Context) = screenReadiness(context).ready
    private fun boot(context: Context) = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
    internal fun screenPrepared(context: Context) { prefs(context).edit().putInt("screenBoot", boot(context)).apply() }
    fun screenPreparation(context: Context, ready: Boolean): String =
        ScreenPreparationState.of(ready, trustRefused, prefs(context).getInt("screenBoot", -1), boot(context))

    private fun tcpPort(context: Context): Int {
        val port = RelayConfigurationStore.load(context)?.screenADBPort ?: 5555
        return if (port == prefs(context).getInt("connectPort", 0) ||
            port == NativeClipboardBridge.wirelessAdbPort()) 5555 else port
    }
    private fun wirelessAvailable(context: Context) =
        Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
    private fun canSearch(context: Context) = wirelessAvailable(context) && phoneOnWifi(context)
    private fun situation(context: Context) = LocalAdbSituation(wirelessAvailable(context), phoneOnWifi(context),
        isReady(context), isConfigured(context), trustRefused,
        brokerApproved(context) && ProductSettings(context).allows("screen"), RetainedShellBrokerOwner.alive(context),
        ProductSettings(context).allows("clipboard") && !NativeClipboardBridge.locallyOwned)
    private fun routes(context: Context, explicitTLS: Int = 0) = PhoneAdbRoutes.candidates(
        tcpPort(context), listOf(NativeClipboardBridge.wirelessAdbPort(), prefs(context).getInt("connectPort", 0)),
        wirelessAvailable(context), explicitTLS)
    private fun session(context: Context, endpoint: PhoneAdbEndpoint,
                        keys: Pair<java.security.PrivateKey, java.security.cert.X509Certificate>) =
        if (endpoint.tcp) CancellableAdbConnection.forLocalTcp(endpoint.port, keys.first, keys.second,
            Build.VERSION.SDK_INT, "${context.packageName}.adb.identity", android.os.Process.myUid() / 100_000)
        else CancellableAdbConnection("127.0.0.1", endpoint.port, keys.first, keys.second,
            Build.VERSION.SDK_INT, "${context.packageName}.adb.identity", android.os.Process.myUid() / 100_000)
    private fun verified(context: Context, endpoint: PhoneAdbEndpoint) {
        trustRestored()
        if (!endpoint.tcp) prefs(context).edit().putInt("connectPort", endpoint.port).apply()
        RetainedShellBrokerOwner.retryPreparation(context)
    }

    private const val GATEWAY_APPROVALS = "gatewayPeers.v1"
    private fun approvalSet(context: Context) = prefs(context).getStringSet(GATEWAY_APPROVALS, emptySet()).orEmpty().toSet()
    private val gatewayApprovalCache = RetainedShellApprovalCache()
    @Volatile private var approvalPreferences: android.content.SharedPreferences? = null
    private val approvalListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key == null || key in setOf("paired", GATEWAY_APPROVALS, "gatewayPeer")) invalidateGatewayApprovals()
    }
    internal fun invalidateGatewayApprovals() { gatewayApprovalCache.invalidate() }
    fun gatewayApproved(context: Context, configuration: RelayConfiguration? = RelayConfigurationStore.load(context)): Boolean = try {
        configuration != null && gatewayApprovalCache.allows(configuration) {
            synchronized(RelayConfigurationStore) {
                if (approvalPreferences == null) {
                    approvalPreferences = prefs(context).also { it.registerOnSharedPreferenceChangeListener(approvalListener) }
                }
                if (!isPaired(context)) emptySet() else {
                    val profiles = RelayConfigurationStore.loadProfiles(context)
                    val approvals = approvalSet(context); val legacy = prefs(context).getString("gatewayPeer", null)
                    profiles.filter { RetainedShellApprovalPolicy.approved(it.configuration, profiles, approvals, legacy) }
                        .map { RetainedShellApprovalPolicy.identity(it.configuration) }.toSet()
                }
            }
        }
    } catch (_: Exception) { invalidateGatewayApprovals(); false }
    internal fun approvedGatewayConfiguration(context: Context): RelayConfiguration? = try {
        if (!isPaired(context)) null else {
            val profiles = RelayConfigurationStore.loadProfiles(context)
            val approvals = approvalSet(context); val legacy = prefs(context).getString("gatewayPeer", null)
            profiles.sortedBy { it.pairingID }.firstOrNull {
                RetainedShellApprovalPolicy.approved(it.configuration, profiles, approvals, legacy)
            }?.configuration
        }
    } catch (_: Exception) { null }
    internal fun brokerApproved(context: Context) = approvedGatewayConfiguration(context) != null
    internal fun reconcileGatewayApprovals(context: Context, profiles: List<local.androidrelay.companion.relay.RelayPairingProfile>,
        previousProfiles: List<local.androidrelay.companion.relay.RelayPairingProfile> = profiles) {
        invalidateGatewayApprovals()
        val saved = prefs(context)
        val previous = approvalSet(context); val legacy = saved.getString("gatewayPeer", null)
        val next = RetainedShellApprovalPolicy.retained(profiles, RetainedShellApprovalPolicy.migrated(previousProfiles, previous, legacy))
        val nextLegacy = RetainedShellApprovalPolicy.retainedLegacy(profiles, legacy)
        if (next != previous || nextLegacy != legacy) {
            check(saved.edit().putStringSet(GATEWAY_APPROVALS, next).apply {
                if (nextLegacy == null) remove("gatewayPeer") else putString("gatewayPeer", nextLegacy)
            }.commit()) { "approval_storage_write" }
        }
    }
    private fun approveGateway(context: Context, configuration: RelayConfiguration?) = synchronized(RelayConfigurationStore) {
        if (RetainedShellApprovalPolicy.sameAuthority(configuration, RelayConfigurationStore.load(context))) {
            invalidateGatewayApprovals()
            check(prefs(context).edit().putStringSet(GATEWAY_APPROVALS,
                approvalSet(context) + RetainedShellApprovalPolicy.identity(checkNotNull(configuration))).commit()) { "approval_storage_write" }
            ProductSignals.changed()
        }
    }

    fun openGateway(context: Context, version: Int, maxData: Int, hostIdentity: ByteArray, brokerBootstrap: Boolean = false,
                    callerConfiguration: RelayConfiguration? = null,
                    owner: io.github.muntashirakon.adb.PhoneAdbGateway.Owner): CancellableAdbConnection {
        fun approved() = if (brokerBootstrap) brokerApproved(context)
            else gatewayApproved(context, callerConfiguration ?: RelayConfigurationStore.load(context))
        return openAuthorized(context, version, maxData, hostIdentity, owner) {
            allowed(context) && approved() && ProductSettings(context).connected
        }
    }

    internal fun openHelperPhoneShellRecoveryGateway(
        context: Context,
        owner: io.github.muntashirakon.adb.PhoneAdbGateway.Owner
    ): CancellableAdbConnection = openAuthorized(
        context, 0x01000001, 1_048_576, "host::features=shell_v2;\u0000".toByteArray(Charsets.UTF_8), owner
    ) {
        HelperPhoneShellRecoveryAdmission.allows(Build.VERSION.SDK_INT, LocalAdbIdentity.hasSavedRecord(context))
    }

    private fun openAuthorized(
        context: Context,
        version: Int,
        maxData: Int,
        hostIdentity: ByteArray,
        owner: io.github.muntashirakon.adb.PhoneAdbGateway.Owner,
        admitted: () -> Boolean
    ): CancellableAdbConnection {
        check(admitted()) { "phone_adb_setup_required" }
        val keys = LocalAdbIdentity.load(context)
        val preferred = routes(context)
        fun connect(endpoint: PhoneAdbEndpoint): CancellableAdbConnection {
            val session = session(context, endpoint, keys)
            owner.own(session)
            try {
                readiness.authenticate(endpoint) {
                    session.connect(10_000, version, maxData, hostIdentity)
                    check(admitted()) { "disabled" }
                }
                verified(context, endpoint)
                return session
            } catch (error: Exception) {
                session.close(); throw error
            }
        }
        var last: Exception? = null
        for (endpoint in preferred) {
            try { return connect(endpoint) } catch (error: Exception) { last = error }
        }
        if (!canSearch(context)) throw last ?: IllegalStateException("discovery")
        check(admitted()) { "disabled" }
        val discovery = LocalAdbDiscovery(context, "_adb-tls-connect._tcp.")
        owner.own(discovery)
        val port = try { discovery.await(8) } finally { discovery.close() }
        val endpoint = PhoneAdbEndpoint(port, false)
        if (port in 1..65535 && endpoint !in preferred) return connect(endpoint)
        throw last ?: IllegalStateException("discovery")
    }

    @Synchronized fun initialize(context: Context) {
        if (app != null) return
        app = context.applicationContext
        val c = requireNotNull(app)
        ConnectionDebugging.reconcileAsync(c)
        worker.execute { WirelessAdbBootSettings.observe(c) }
        observeWirelessAdbRecoveryResume(worker, {
            val pending = WirelessAdbBootSettings.observe(c)
            pending && ProductSettings(c).connected
        }) { main.post { recover(c, freshEvent = true, deferIfBusy = true) } }
        RetainedUpdateHandoffStore.read(c)?.let { receipt ->
            val installed=c.packageManager.getPackageInfo(c.packageName,android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES)
            val valid=runCatching {
                RetainedSelfUpdateContract.verifySuccessor(RetainedSelfUpdateInstaller.identity(installed),receipt.uid,receipt.signers,receipt.profile)
            }.isSuccess
            if(!valid) RetainedUpdateHandoffStore.clear(c)
            else main.postDelayed({
                val pending = RetainedUpdateHandoffStore.read(c)
                if (pending?.profile?.successorNonce == receipt.profile.successorNonce) RetainedUpdateHandoffStore.clear(c)
                if (RetainedUpdateHandoffStore.read(c) == null) recover(c, freshEvent = true, deferIfBusy = true)
            },minOf(8_000L,retainedShellRemaining(receipt.profile.expires,SystemClock.elapsedRealtime())))
        }
        val cm = c.getSystemService(ConnectivityManager::class.java)
        runCatching { cm.registerNetworkCallback(
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
            object : ConnectivityManager.NetworkCallback() {
                private val readyNetworks = mutableMapOf<Network, String>()
                override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) { main.post {
                    if (properties.linkAddresses.isEmpty()) return@post
                    if (cm.getNetworkCapabilities(network)?.isLANClient(properties.interfaceName, NativeLANRuntime.tethered(c)) != true) return@post
                    val address = properties.linkAddresses.firstOrNull { it.address is java.net.Inet4Address }
                        ?.address?.hostAddress.orEmpty()
                    if (readyNetworks.put(network, address) == address) return@post
                    worker.execute {
                        val pending = WirelessAdbBootSettings.observe(c)
                        val wireless = wirelessAvailable(c)
                        main.post {
                            if (pending) recover(c, freshEvent = true, deferIfBusy = true)
                            else readiness.networkAvailable(wireless) {
                                locateMacListener(c)
                                recover(c, freshEvent = true, deferIfBusy = true)
                            }
                        }
                    }
                } }
                override fun onLost(network: Network) { main.post {
                    val lostReadyWifi = readyNetworks.remove(network) != null && readyNetworks.isEmpty()
                    if (lostReadyWifi) macListenerPort = 0
                    if (lostReadyWifi) WirelessAdbBootSettings.wifiLost(c, worker)
                    else worker.execute { WirelessAdbBootSettings.observe(c) }
                } }
            }) }
        for (key in listOf("adb_wifi_enabled", Settings.Global.DEVELOPMENT_SETTINGS_ENABLED)) {
            val wirelessSetting = key == "adb_wifi_enabled"
            val observer = object : ContentObserver(main) {
                override fun onChange(selfChange: Boolean) {
                    if (wirelessSetting) WirelessAdbBootSettings.settingChangeObserved(c)
                    worker.execute {
                        if (wirelessSetting) WirelessAdbBootSettings.settingChanged(c) else WirelessAdbBootSettings.observe(c)
                        val wireless = wirelessAvailable(c)
                        main.post {
                            readiness.wirelessChanged()
                            if (!wireless) macListenerPort = 0
                            if (wireless) {
                                locateMacListener(c)
                                recover(c, freshEvent = true, deferIfBusy = true)
                            }
                        }
                    }
                }
            }
            c.contentResolver.registerContentObserver(Settings.Global.getUriFor(key), false, observer)
        }
    }
    private fun state(value: String, error: String = "") {
        val shown = LocalAdbTrust.shown(trustRefused, error)
        if (phase == value && failure == shown) return
        phase = value; failure = shown; ProductSignals.changed()
    }
    private fun noteRefusal(error: Exception) {
        val alert = LocalAdbTrust.refusal(error) ?: return
        if (!trustRefused) android.util.Log.w("RelayLocalAdb", "trust_refused:$alert")
        trustRefused = true
    }
    private fun trustRestored() {
        refusedPort.forget()
        if (!trustRefused) return
        trustRefused = false
        recoveryGate.renew()
        android.util.Log.i("RelayLocalAdb", "trust_restored")
        if (failure == AdbSetupGuide.UNTRUSTED_FAILURE) state(phase)
    }
    @Synchronized private fun locateMacListener(context: Context) {
        if (active != null || busy.get()) return
        macListenerPort = 0
        if (!trustRefused && isConfigured(context)) return
        if (!canSearch(context) || !ProductSettings(context).connected) return
        if (!trustRefused && NativeClipboardBridge.wirelessAdbPort() != 0) return
        val discovery = LocalAdbDiscovery(context, "_adb-tls-connect._tcp.")
        active = discovery
        worker.execute {
            val found = try { discovery.await(8) } finally {
                synchronized(this) { if (active === discovery) active = null }
            }
            if (trustRefused) refusedPort.relocated(found)
            else if (found != 0 && wirelessAvailable(context)) {
                macListenerPort = found
                ProductSignals.changed()
            }
        }
    }
    fun statusText(context: Context): String = when {
        phase == "pairing" -> "Android 페어링 중"
        phase == "connecting" -> "클립보드 자동 공유 시작 중"
        NativeClipboardBridge.locallyOwned -> "클립보드 자동 공유 켜짐"
        failure.isNotEmpty() -> when (failure) {
            "discovery" -> "무선 디버깅을 켜고 다시 연결해 주세요"
            "pairing" -> "새 페어링 코드를 입력해 주세요"
            "disabled" -> "Mac 연결을 켜 주세요"
            AdbSetupGuide.UNTRUSTED_FAILURE -> "다시 페어링해 주세요"
            else -> "연결을 다시 시도해 주세요"
        }
        isPaired(context) -> "페어링 완료, 자동 감지 연결 대기"
        else -> "폰 자체 감지 설정"
    }
    @Synchronized private fun own(value: Closeable, ticket: Long) {
        if (ticket != generation.get()) { value.close(); error("operation_cancelled") }
        active = value
    }
    @Synchronized private fun release(value: Closeable) { if (active === value) active = null; value.close() }
    fun cancel() {
        val cancelled = generation.incrementAndGet()
        synchronized(this) { active?.close(); active = null }
        main.post { pendingRetry?.let(main::removeCallbacks); pendingRetry = null; recoverySignals.cancel(cancelled) }
        state("idle")
    }
    private fun scan(context: Context, type: String, ticket: Long): Int {
        val discovery = LocalAdbDiscovery(context, type)
        own(discovery, ticket)
        return try { discovery.await() } finally { release(discovery) }
    }
    private fun launch(context: Context, ticket: Long, connectPort: Int = 0, authenticated: () -> Unit = {}) {
        check(allowed(context)) { "disabled" }
        state("connecting")
        val identity = LocalAdbIdentity.load(context)
        val preferred = routes(context, connectPort)
        var lastError: Exception? = null
        for (endpoint in preferred) {
            check(ticket == generation.get()) { "operation_cancelled" }
            try { launchAtPort(context, ticket, endpoint, identity, authenticated); return }
            catch (error: Exception) {
                logFailure("preferred", error)
                if (operationStage != "authenticate") throw error
                if (lastError?.let(LocalAdbTrust::refusal) == null) lastError = error
            }
        }
        if (connectPort > 0) throw requireNotNull(lastError)
        if (!canSearch(context)) throw lastError ?: IllegalStateException("discovery")
        val discovered = scan(context, "_adb-tls-connect._tcp.", ticket)
        val endpoint = PhoneAdbEndpoint(discovered, false)
        if (discovered in 1..65535 && endpoint !in preferred) {
            launchAtPort(context, ticket, endpoint, identity, authenticated); return
        }
        throw lastError ?: IllegalStateException("discovery")
    }
    private fun launchAtPort(context: Context, ticket: Long, endpoint: PhoneAdbEndpoint,
                             identity: Pair<java.security.PrivateKey, java.security.cert.X509Certificate>,
                             authenticated: () -> Unit) {
        val connection = session(context, endpoint, identity)
        own(connection, ticket)
        var lease: NativeClipboardBridge.LocalStart? = null
        try {
            operationStage = "authenticate"
            readiness.authenticate(endpoint) {
                connection.connect(12_000)
                check(ticket == generation.get() && allowed(context)) { "operation_cancelled" }
            }
            verified(context, endpoint)
            operationStage = "approval"
            authenticated()
            if (context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) != PackageManager.PERMISSION_GRANTED) {
                operationStage = "permission"
                connection.readShell("pm grant --user ${android.os.Process.myUid() / 100_000} " +
                    "${context.packageName} android.permission.WRITE_SECURE_SETTINGS", 5_000) { false }
            }
            check(context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED) {
                "local_permission_not_granted"
            }
            if (!ProductSettings(context).run { connected && enabled("clipboard") } || NativeClipboardBridge.locallyOwned) return
            operationStage = "helper"
            lease = NativeClipboardBridge.beginLocalStart()
            val command = LocalAdbInput.startCommand(context.applicationInfo.sourceDir, lease.nonce)
            val response = StringBuilder()
            connection.readShell(command, 8_000) { data ->
                response.append(data.toString(Charsets.US_ASCII))
                check(response.length <= 4096) { "oversized_response" }
                response.contains("{\"clipboardReady\":true}")
            }
            if (!response.contains("{\"clipboardReady\":true}")) {
                val categories = Regex("[A-Za-z]+(?:Exception|Error)").findAll(response).map { it.value }.distinct().take(6).joinToString(",")
                val exit = Regex("RELAY_HELPER_EXIT=[0-9]+").find(response)?.value.orEmpty()
                android.util.Log.w("RelayLocalAdb", "helper_ended:$categories:$exit")
            }
            check(lease.await() && NativeClipboardBridge.locallyOwned) { "helper_start_failed" }
        } catch (error: Exception) {
            if (operationStage == "authenticate" && LocalAdbTrust.refusal(error) != null) refusedPort.refused(endpoint)
            if (operationStage == "helper" && ticket == generation.get()) throw LocalAdbClipboardUnavailable(error)
            throw error
        } finally {
            lease?.let(NativeClipboardBridge::endLocalStart)
            release(connection)
        }
    }
    private fun logFailure(candidate: String, error: Exception) {
        val causes = generateSequence<Throwable>(error) { it.cause }.take(8).toList()
        val errno = causes.filterIsInstance<android.system.ErrnoException>().firstOrNull()?.errno ?: 0
        val reason = error.message?.takeIf { it in setOf("helper_start_failed", "local_permission_not_granted", "operation_cancelled") }.orEmpty()
        android.util.Log.w("RelayLocalAdb", "candidate_failed:$candidate:$operationStage:${error.javaClass.simpleName}:errno=$errno:$reason")
    }
    private fun operation(context: Context, initial: String, done: (Boolean) -> Unit,
                          recovery: LocalAdbRecovery? = null, prepareWireless: () -> Unit = {},
                          action: (Long) -> Unit): Boolean {
        initialize(context)
        if (!busy.compareAndSet(false, true)) return false
        synchronized(this) {
            if (active is LocalAdbDiscovery) { active?.close(); active = null }
        }
        val ticket = generation.incrementAndGet()
        operationStage = initial
        state(initial)
        val perform: (() -> Unit) -> Unit = { runRecovery ->
            var success = false
            fun completed(clipboardUnavailable: Boolean) {
                check(ticket == generation.get()) { "operation_cancelled" }
                success = true
                if (recovery != null) local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(7, 1)
                RetainedShellBrokerOwner.prepareAsync(context)
                WirelessAdbBootSettings.observe(context)
                state("active", if (clipboardUnavailable) "clipboard" else "")
            }
            try {
                action(ticket)
                runRecovery()
                completed(false)
            } catch (error: Exception) {
                if (ticket == generation.get()) {
                    logFailure("final", error)
                    if (recovery != null) local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(7,
                        if (error.message == "discovery") 9 else shellRecoveryReason(error))
                    if (error is LocalAdbClipboardUnavailable) {
                        completed(true)
                        if (recovery == null) main.post { recoverySignals.defer(ticket) }
                    } else {
                        noteRefusal(error)
                        val reason = error.message?.takeIf { it in setOf("discovery", "disabled") }
                            ?: if (phase == "pairing") "pairing" else "connection"
                        state("failed", reason)
                        android.util.Log.w("RelayLocalAdb", "operation_failed:${error.javaClass.simpleName}:$reason")
                    }
                }
            } finally {
                busy.set(false)
                main.post {
                    recoverySignals.complete(ticket, generation::get, busy::get,
                        done = { done(success) }, recover = { recover(context, freshEvent = true) })
                }
            }
        }
        if (recovery == null) worker.execute { perform {} }
        else recovery.schedule(worker, prepareWireless, perform)
        return true
    }
    fun pair(context: Context, code: String, pairPort: Int = 0, connectPort: Int = 0,
             done: (Boolean) -> Unit = {}): Boolean {
        val secret = LocalAdbInput.code(code)
        val peer = RelayConfigurationStore.load(context)
        val started = operation(context.applicationContext, "pairing", done) { ticket ->
            try {
                check(allowed(context)) { "disabled" }
                val port = if (pairPort > 0) LocalAdbInput.port(pairPort)
                    else scan(context, "_adb-tls-pairing._tcp.", ticket)
                check(port > 0) { "discovery" }
                val keys = LocalAdbIdentity.forPairing(context) {
                    check(prefs(context).edit().putBoolean("paired", false).remove("connectPort")
                        .remove(GATEWAY_APPROVALS).remove("gatewayPeer").commit()) { "pairing_storage_write" }
                    invalidateGatewayApprovals()
                    readiness.clear()
                    RetainedShellBrokerOwner.retire()
                }
                val connection = CancellablePairingConnection("127.0.0.1", port, secret,
                    keys.first, keys.second, local.androidrelay.companion.product.ProductName.app)
                own(connection, ticket)
                completeLocalAdbPairing(authorize = {
                    try { connection.start(15_000) } finally { release(connection) }
                    check(ticket == generation.get()) { "operation_cancelled" }
                }, checkpoint = {
                    invalidateGatewayApprovals()
                    check(prefs(context).edit().putBoolean("paired", true).commit()) { "pairing_storage_write" }
                    approveGateway(context, peer)
                    trustRestored()
                }, prepare = { launch(context, ticket, connectPort) })
            } finally { secret.fill(0) }
        }
        if (!started) secret.fill(0)
        return started
    }
    fun helperLost(context: Context) { main.post { recover(context, freshEvent = true) } }
    fun brokerLost(context: Context, short: Boolean) {
        main.postDelayed({ recover(context, deferIfBusy = true) }, if (short) 30_000L else 0L)
    }
    fun unlocked(context: Context) {
        val c = context.applicationContext
        if (!allowed(c) || !isPaired(c)) return
        worker.execute { if (situation(c).screenWaits) recover(c, freshEvent = true, deferIfBusy = true) }
    }
    fun recover(context: Context, explicit: Boolean = false, afterBoot: Boolean = false, port: Int = 0,
                freshEvent: Boolean = false, deferIfBusy: Boolean = false) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { recover(context, explicit, afterBoot, port, freshEvent, deferIfBusy) }
            return
        }
        initialize(context)
        val c = context.applicationContext
        val peer = if (explicit) RelayConfigurationStore.load(c) else approvedGatewayConfiguration(c)
        if (!allowed(c) || !isPaired(c)) return
        if (busy.get()) {
            if (explicit) recoverySignals.deferExplicit(generation.get()) {
                if (RetainedShellApprovalPolicy.sameAuthority(peer, RelayConfigurationStore.load(c)))
                    recover(c, explicit = true, port = port)
                else state("failed", "permission")
            }
            else if (afterBoot || deferIfBusy) recoverySignals.defer(generation.get())
            return
        }
        if (!explicit && RetainedUpdateHandoffStore.read(c) != null) return
        if (!ProductSettings(c).connected) return
        if (explicit || freshEvent) RetainedShellBrokerOwner.retryPreparation(c)
        val refused = trustRefused && !explicit
        fun approved() = peer != null && gatewayApproved(c, peer)
        fun helper() = ProductSettings(c).connected &&
            (ApprovedLocalShellBootstrap.route(c) != null || NativeClipboardBridge.isActive)
        var ticket = 0L
        var adbAdmitted = false
        val recovery = LocalAdbRecovery(::approved, { RetainedShellBrokerOwner.alive(c) }, ::helper,
            { RetainedShellBrokerOwner.prepare(c) }, { RetainedShellBrokerOwner.recoverClipboard(c) }, {
                check(!refused) { AdbSetupGuide.UNTRUSTED_FAILURE }
                if (!adbAdmitted && !recoveryGate.begin(SystemClock.uptimeMillis(), explicit || afterBoot || freshEvent))
                    throw ShellBootstrapRequired(IllegalStateException("unavailable"))
                launch(c, ticket, port) { if (explicit) approveGateway(c, peer) }
            }, requireBroker = { approved() && ProductSettings(c).allows("screen") },
            refreshAdb = { !refused && (explicit && port > 0 || !isConfigured(c) || approved() && !isReady(c) && canSearch(c)) })
        if (!recovery.needsRecovery(explicit,
                !ProductSettings(c).allows("clipboard") || NativeClipboardBridge.locallyOwned)) {
            worker.execute { WirelessAdbBootSettings.prepare(c) }
            return
        }
        if (refused && !recovery.hasRetainedRoute()) return
        if (!recovery.hasRetainedRoute() || ProductSettings(c).allows("clipboard") && !NativeClipboardBridge.locallyOwned) {
            if (!recoveryGate.begin(SystemClock.uptimeMillis(), explicit || afterBoot || freshEvent)) return
            adbAdmitted = true
        }
        pendingRetry?.let(main::removeCallbacks); pendingRetry = null
        operation(c, "connecting", { success ->
            val situation = situation(c)
            if (success && !situation.clipboardMissing && !situation.screenWaits) recoveryGate.renew()
            if (allowed(c) && situation.retries(success)) {
                recoveryGate.nextDelay()?.let { delay ->
                    pendingRetry = Runnable { pendingRetry = null; recover(c) }.also { main.postDelayed(it, delay) }
                }
            }
        }, recovery = recovery) { currentTicket ->
            ticket = currentTicket
            check(ticket == generation.get()) { "operation_cancelled" }
            check(ProductSettings(c).connected) { "disabled" }
            WirelessAdbBootSettings.prepare(c)
        }
    }
}
