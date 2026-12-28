package local.androidrelay.companion.relay

import android.content.Context
import android.os.SystemClock
import local.androidrelay.companion.product.ProductAPI
import local.androidrelay.companion.product.ContentReadCost
import local.androidrelay.companion.protocolv2.*
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal class RelayPhoneSession(val pairingID: String, val owner: String, val channel: RelaySecureChannel,
    execute: (V2ProductRequest) -> V2ProductReply, journal: RelayActionJournal,
    private val now: () -> Long = SystemClock::elapsedRealtime,
    private val contextualExecute: ((V2ProductRequest, ContentReadCost) -> V2ProductReply)? = null,
    private val authenticated: () -> Unit = {},
    private val routeExecute: ((V2ProductRequest, ContentReadCost, String) -> V2ProductReply)? = null,
    private val retireMedia: (String) -> Unit = {}) : AutoCloseable {
    internal var registryManaged = false
    @Volatile internal var relayPeerRecoverySignal: String? = null
    private val readDeltas = RelayReadDeltas()
    private val dispatcherExecute = execute
    private val closeHandlers = CopyOnWriteArrayList<() -> Unit>()
    private val routeHandlers = CopyOnWriteArrayList<() -> Unit>()
    private val providerReads = linkedMapOf<String, MutableSet<() -> Unit>>()
    val queues = RelayWorkQueues()
    val inbound = RelayInboundQueues()
    private val dispatcher = RelayRequestDispatcher(channel, queues, dispatcherExecute, journal, now)
    private val gatewayTiming = RelayDispatchTiming()
    @Volatile var closed = false
        private set
    @Volatile var reason: String? = null
        private set
    private var startedAt: Long? = null
    private var drainAt: Long? = null
    private var rekeySent = false
    var gateway: PhoneGateway? = null
    var permissionRequests: ((V2ProductRequest, String, () -> Boolean) -> V2ProductReply)? = null
    var reverseScreen: ReverseScreenClient? = null
    internal fun gatewayAdmissionNow() = now()
    fun dispatchGateway(bytes: ByteArray, route: String, live: () -> Boolean,
                        reply: (V2GatewayResult) -> Boolean, media: (ByteArray) -> Boolean, physicalEpoch: String = route, admittedAt: Long = now(),
                        internetRoute: Boolean = false, decoded: Map<String, Any?>? = null) {
        check(applicationReady && "helperGatewayV2" in channel.negotiatedCapabilities) { "capability_required" }
        val value = decoded ?: V2JSON.parse(bytes)
        if (RetiredGatewayOperations.reject(value, reply)) return
        val gateway = checkNotNull(gateway) { "unavailable" }
        val required = when (value["operation"]) {
            "guardAcquire", "guardRenew", "guardRelease" -> "remoteGuardV1"
            "screenQuality" -> "screenAdaptationV1"
            "updateCleanup" -> "updateCleanupV1"
            else -> null
        }
        if (required != null && required !in channel.negotiatedCapabilities) {
            reply(V2GatewayResult(requestID = value["requestID"] as String, ok = false, code = V2ErrorCode.CAPABILITY_REQUIRED))
            return
        }
        if (value["operation"] == "screenQuality" && (v2Object(value["parameters"])["maxSize"] != null || v2Object(value["parameters"])["requestKeyFrame"] != null) &&
            "screenResolutionV1" !in channel.negotiatedCapabilities) {
            reply(V2GatewayResult(requestID = value["requestID"] as String, ok = false, code = V2ErrorCode.CAPABILITY_REQUIRED))
            return
        }
        val operation = value["operation"]
        val mediaProfile = v2Object(value["parameters"])["media"]
        val mediaCapability = if (mediaProfile == ResumableVideo.FORMAT) ResumableVideo.CAPABILITY else RealtimeScreenV2Adapter.CAPABILITY
        if (operation == "screenStart" && mediaProfile != null && mediaCapability !in channel.negotiatedCapabilities) {
            reply(V2GatewayResult(requestID = value["requestID"] as String, ok = false, code = V2ErrorCode.CAPABILITY_REQUIRED))
            return
        }
        val backend = v2Object(value["parameters"])["captureBackend"]
        if (operation == "screenStart" && backend != null && "compositedCaptureV1" !in channel.negotiatedCapabilities) {
            reply(V2GatewayResult(requestID = value["requestID"] as String, ok = false, code = V2ErrorCode.CAPABILITY_REQUIRED))
            return
        }
        val controlProfile = v2Object(value["parameters"])["control"]
        if (operation == "screenStart" && controlProfile != null && GatewayRealtimeControl.CAPABILITY !in channel.negotiatedCapabilities) {
            reply(V2GatewayResult(requestID = value["requestID"] as String, ok = false, code = V2ErrorCode.CAPABILITY_REQUIRED))
            return
        }
        val timingKind = when (value["operation"]) {
            "screenControl" -> RelayDispatchTiming.Kind.SCREEN_CONTROL
            "screenQuality" -> RelayDispatchTiming.Kind.SCREEN_QUALITY
            "screenStart" -> RelayDispatchTiming.Kind.SCREEN_START
            else -> null
        }
        val queuedAtNs = System.nanoTime()
        val action = {
            val startedAtNs = System.nanoTime()
            try {
                if (ready) {
                    gateway.execute(value, bytes.size, owner, { result ->
                        reply(if (!result.ok && V2Capabilities.GUARD_REASONS !in channel.negotiatedCapabilities)
                            result.copy(guardReason = null) else result)
                    }, media, receivedAtNs = queuedAtNs, internetRoute = internetRoute)
                }
            } finally {
                val timing = gatewayTiming
                if (timingKind != null) timing.record(timingKind, queuedAtNs, startedAtNs, System.nanoTime())?.let {
                    runCatching {
                        android.util.Log.i("RelayDispatchTiming", it.line())
                    }
                }
            }
            Unit
        }
        when (operation) {
            "screenStart", "audioStart", "guardAcquire" -> {
                val accepted = when (operation) {
                    "screenStart" -> queues.screen(action)
                    "audioStart" -> queues.audio(action)
                    else -> queues.cover(action)
                }
                if (!accepted && ready && live()) {
                    reply(V2GatewayResult(requestID = value["requestID"] as String, ok = false, code = V2ErrorCode.BUSY))
                }
            }
            "screenControl" -> {
                check(queues.control(action)) { "busy" }
            }
            "guardRenew", "guardRelease" -> check(queues.cover(action)) { "busy" }
            "screenQuality" -> check(queues.quality(action)) { "busy" }
            "companionUpdate", "updateCleanup" -> check(queues.product(action)) { "busy" }
            else -> check(queues.control(action)) { "busy" }
        }
    }
    fun dispatchScreenSignal(bytes: ByteArray, route: String, live: () -> Boolean, send: (ByteArray) -> Boolean) {
        check(applicationReady && "helperGatewayV2" in channel.negotiatedCapabilities &&
            RealtimeScreenV2Adapter.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
        checkNotNull(gateway) { "unavailable" }.signal(bytes, owner) { response -> ready && send(response) }
    }
    internal var paths: PathManager? = null
    private var deadline: java.util.concurrent.ScheduledFuture<*>? = null
    val applicationReady get() = ready
    val ready get() = !closed && channel.state == RelaySecureChannelState.ESTABLISHED
    fun canSend(kind: V2RecordKind) = !closed && channel.canSend(kind) &&
        (!registryManaged || RelayPhoneSessions.owns(this))
    fun mediaRouteReady(route: String) = ready && !channel.needsRekey
    fun physicalRouteClosed(route: String) { paths?.remove(route) }
    fun routeChanged() {
        runCatching { android.util.Log.i("RelayPath", "selected=${paths?.kind ?: "NONE"} ready=$ready elapsedRealtimeMs=${SystemClock.elapsedRealtime()}") }
        val kind = paths?.kind
        if (registryManaged && RelayPhoneSessions.isPrimary(this) && MacControlV2Adapter.CAPABILITY in channel.negotiatedCapabilities) {
            local.androidrelay.companion.maccontrol.MacControlClient.findRouteChanged(owner, this, kind != null)
        }
        if (ready && kind != null) queues.quality {
            gateway?.routeChanged(kind in setOf(PathManager.Kind.RELAY_DIRECT, PathManager.Kind.RELAY_WSS))
        }
        if (ready && kind?.nearby == true) local.androidrelay.companion.product.ProductSignals.announceWaitingNotifications()
        routeHandlers.forEach { it() }
        local.androidrelay.companion.product.ProductSignals.localChanged()
    }
    fun onRouteChange(handler: () -> Unit): () -> Unit { routeHandlers.add(handler); return { routeHandlers.remove(handler); Unit } }
    fun send(bytes: ByteArray, kind: V2RecordKind, priority: RelaySendPriority = RelaySendPriority.record(kind),
        key: String? = null, input: local.androidrelay.companion.maccontrol.MacTrackpadAdmission? = null,
        live: () -> Boolean = { true }, waitForPath: Boolean = true, requiresPrimary: Boolean = false,
        video: ResumableVideo.Admission? = null, videoEnd: Boolean = false, admissionLive: () -> Boolean = { true },
        prepared: RelayQueuedObservation.Prepared = RelayQueuedObservation.Prepared(bytes, kind)): Boolean {
        return paths?.send(PathManager.Packet(this, bytes, kind, priority, key, input,
            live = { live() && canSend(kind) && (!registryManaged || !prepared.primarySensitive || RelayPhoneSessions.isPrimary(this)) },
            waitForPath = waitForPath, prepared = prepared, requiresPrimary = requiresPrimary, video = video, videoEnd = videoEnd, admissionLive = admissionLive)) ?: false
    }
    fun send(value: V2Wire, kind: V2RecordKind): Boolean {
        val prepared = (value as? RelayDispatchReply)?.takeIf { kind == V2RecordKind.PRODUCT_REPLY }?.prepared()
            ?: RelayQueuedObservation.Prepared(V2JSON.encode(value), kind)
        return send(prepared.bytes, kind, requiresPrimary = (value as? RelayDispatchReply)?.requiresPrimary == true, prepared = prepared)
    }
    fun sendExpiring(bytes: ByteArray, deadline: IndependentAUDeadline, live: () -> Boolean): IndependentExpiryResult {
        return if (paths?.send(PathManager.Packet(this, bytes, V2RecordKind.SCREEN_DATA,
            deadline = deadline, live = live)) == true) IndependentExpiryResult.ACCEPTED else IndependentExpiryResult.EXPIRED
    }
    fun onClose(handler: () -> Unit): () -> Unit {
        val notify = synchronized(this) { if (closed) true else { closeHandlers.add(handler); false } }
        if (notify) handler()
        return { closeHandlers.remove(handler); Unit }
    }
    fun registerProviderRead(requestID: String, cancel: () -> Unit): () -> Unit {
        val notify = synchronized(this) {
            if (closed) true else { providerReads.getOrPut(requestID) { linkedSetOf() }.add(cancel); false }
        }
        if (notify) cancel()
        return { synchronized(this) {
            providerReads[requestID]?.let { reads ->
                reads.remove(cancel)
                if (reads.isEmpty()) providerReads.remove(requestID)
            }
            Unit
        } }
    }
    fun registerProviderReadOnRoute(requestID: String, route: String, cancel: () -> Unit): () -> Unit =
        registerProviderRead(requestID, cancel)
    @Synchronized fun start(route: String): List<ByteArray> {
        check(!closed)
        if (route != owner || channel.state != RelaySecureChannelState.UNCLASSIFIED) return emptyList()
        startedAt = now()
        return channel.start().also { armHandshakeDeadline() }
    }
    fun receive(frame: ByteArray, route: String, physicalTransport: V2Transport = channel.route,
        carrierTraffic: Boolean = true, deferOutbound: Boolean = false): RelaySecureReceive {
        var becameReady = false
        val result = synchronized(this) {
            check(!closed && (!registryManaged || RelayPhoneSessions.contains(this))) { "handshake_required" }
            val wasReady = ready
            val arrival = if (startedAt == null) now() else null
            channel.receive(frame, deferOutbound).also {
                becameReady = !wasReady && ready
                if (becameReady) deadline?.cancel(false)
                else if (arrival != null && channel.state == RelaySecureChannelState.HANDSHAKING) {
                    startedAt = arrival; armHandshakeDeadline()
                }
                if (channel.needsRekey) beginDrain()
            }
        }
        if (result.discarded) return result
        if (becameReady) {
            authenticated()
            if ("reverseScreenV1" in channel.negotiatedCapabilities) reverseScreen?.register(this, owner, 0,
                live = { ready }, send = { send(it, V2RecordKind.SCREEN_CONTROL) })
        }
        if (ready) paths?.received(route, this,
            result.record?.takeIf { it.kind == V2RecordKind.SCREEN_CONTROL }?.counter, carrierTraffic,
            record = result.record)
        if (result.record?.kind == V2RecordKind.CLOSE) fail("session_recovery")
        else if (channel.state == RelaySecureChannelState.CLOSED) close()
        return result
    }
    fun seal(bytes: ByteArray, kind: V2RecordKind, requiresPrimary: Boolean = false): ByteArray =
        seal(RelayQueuedObservation.Prepared(bytes, kind), kind, 0, requiresPrimary)
    fun seal(prepared: RelayQueuedObservation.Prepared, kind: V2RecordKind, queuedMs: Long, requiresPrimary: Boolean = false): ByteArray {
        check(canSend(kind)) { "authentication" }
        val selected = !registryManaged || RelayPhoneSessions.isSelected(this)
        val projected = prepared.encode(queuedMs,
            local.androidrelay.companion.notifications.NotificationPrivacySettings.hidden,
            local.androidrelay.companion.notifications.NotificationPrivacySettings.forcedHidden,
            selected, requiresPrimary,
            if ((kind == V2RecordKind.SNAPSHOT || kind == V2RecordKind.PRODUCT_REPLY) &&
                V2Capabilities.READ_DELTA in channel.negotiatedCapabilities) readDeltas else null)
        return channel.seal(projected, kind).also { if (channel.needsRekey) beginDrain() }
    }
    @Synchronized fun rekeyNotice(): ByteArray? {
        return takeRekeyNotice()?.let { channel.seal(it, V2RecordKind.REKEY) }
    }
    @Synchronized fun takeRekeyNotice(): ByteArray? {
        if (closed || !channel.needsRekey || rekeySent) return null
        rekeySent = true; channel.beginDrain(); beginDrain()
        return V2JSON.encode(V2Rekey(reason = V2RekeyReason.ROUTE_RESET))
    }
    private var macControlSequence = 0L
    private var lockRequest: Pair<String, Long>? = null
    @Synchronized fun nextMacControlSequence(lock: String? = null): Long {
        check(ready && !channel.needsRekey && MacControlV2Adapter.CAPABILITY in channel.negotiatedCapabilities) { "handshake_required" }
        lockRequest?.takeIf { it.first == lock }?.let { return it.second }
        return (++macControlSequence).also { if (lock != null) lockRequest = lock to it }
    }
    @Synchronized private fun beginDrain() {
        if (drainAt != null) return
        drainAt = now(); deadline?.cancel(false)
        deadline = timer.schedule(::checkDeadline, 2, TimeUnit.SECONDS)
    }
    fun dispatch(request: V2ProductRequest, active: () -> Boolean, reply: (RelayDispatchReply) -> Unit) =
        dispatch(request, active, ContentReadCost.UNKNOWN, reply)
    fun dispatch(request: V2ProductRequest, active: () -> Boolean, origin: ContentReadCost,
        reply: (RelayDispatchReply) -> Unit) = dispatchOnRoute(request, active, origin, owner, reply)
    fun dispatchOnRoute(request: V2ProductRequest, active: () -> Boolean, origin: ContentReadCost, route: String,
        reply: (RelayDispatchReply) -> Unit) {
        val requiresPrimary = local.androidrelay.companion.product.ProductMacRequestPolicy.requiresPrimary(request.action)
        dispatcher.dispatch(request, { ready && (!registryManaged || RelayPhoneSessions.isCurrent(this)) && (paths != null || active()) }, { value ->
            if (value.action == local.androidrelay.companion.permissions.PermissionRequestContract.ACTION) {
                check(local.androidrelay.companion.permissions.PermissionRequestContract.CAPABILITY in channel.negotiatedCapabilities) {
                    "capability_required"
                }
                checkNotNull(permissionRequests) { "unsupported_operation" }(value, owner) { ready }
            } else if (value.action == NativeLANPromotion.ACTION) {
                val fields = value.parameters
                if (fields.containsKey("phase")) V2ProductReply(requestID = value.requestID, ok = true,
                    result = fields + ("peerOwner" to owner))
                else V2ProductReply(requestID = value.requestID, ok = true, result = mapOf(
                    "promoted" to true, "deviceID" to fields["deviceID"],
                    "sessionID" to channel.authenticatedSessionID, "promotionRequestID" to value.requestID))
            } else {
                fun execute(input: V2ProductRequest) = routeExecute?.invoke(input, origin, owner)
                    ?: contextualExecute?.invoke(input, origin) ?: dispatcherExecute(input)
                if (V2Capabilities.READ_DELTA !in channel.negotiatedCapabilities) execute(value)
                else when (value.action) {
                    "status", "callState" -> readDeltas.reply(value, execute(value.copy(parameters = value.parameters - "readBase")))
                    "notifications", "relayPing" -> {
                        val parameters = value.parameters - "rowBase" - "statusBase" - "notificationBase"
                        (value.parameters["statusBase"] as? String)?.let(readDeltas::confirmStatus)
                        if (value.action == "relayPing") {
                            (value.parameters["notificationBase"] as? String)?.let(readDeltas.notifications::acknowledge)
                        }
                        execute(value.copy(parameters = parameters))
                    }
                    else -> execute(value)
                }
            }
        }, { reply(it.requiringPrimary(requiresPrimary)) },
            completionCurrent = { canSend(V2RecordKind.PRODUCT_REPLY) && (paths != null || active()) })
    }
    private fun armHandshakeDeadline() {
        val remaining = channel.handshakeRemainingNanos ?: return
        deadline?.cancel(false)
        deadline = timer.schedule(::checkDeadline, remaining, TimeUnit.NANOSECONDS)
    }
    fun checkDeadline() {
        val failure = synchronized(this) {
            if (closed) return
            if (!ready && channel.state != RelaySecureChannelState.DRAINING && channel.handshakeRemainingNanos == 0L)
                "handshake_timeout"
            else if (channel.needsRekey && drainAt?.let { now() - it >= 2_000 } == true) "rekey_required"
            else null
        }
        failure?.let(::fail)
    }
    fun fail(value: String) { reason = value; close() }
    override fun close() {
        val (handlers, reads) = synchronized(this) {
            if (closed) return
            closed = true; deadline?.cancel(false)
            (ArrayList(closeHandlers) to providerReads.values.flatMap { it.toList() }).also {
                closeHandlers.clear(); providerReads.clear()
            }
        }
        channel.close(); queues.close(); inbound.close(); paths?.forget(this)
        ExactSessionRetirement.schedule(handlers, reads + listOf(
            { retireMedia(owner) }, { reverseScreen?.sessionClosed(this); Unit },
            { gateway?.close(); Unit }))
        gatewayTiming.close(System.nanoTime()).forEach { runCatching { android.util.Log.i("RelayDispatchTiming", it.line()) } }
    }
    companion object {
        private val timer = Executors.newSingleThreadScheduledExecutor { task -> Thread(task, "relay-session-deadline").apply { isDaemon = true } }
    }
}

internal object RelayPhoneSessions {
    private class PairingState {
        var session: RelayPhoneSession? = null
        val candidates = linkedMapOf<String, Pair<V2Transport, RelayPhoneSession>>()
        var configuration: RelayConfiguration? = null
        val paths = PathManager()
        var journal: RelayActionJournal? = null
    }
    private val pairings = linkedMapOf<String, PairingState>()
    @Volatile internal var primaryRevision = 0L
        private set
    @Volatile private var primary: String? = null
        set(value) {
            if (field != value) primaryRevision++
            field = value
        }
    internal val primaryPairingID: String? get() = primary
    private var authorizations: Map<String, Triple<String, String, Boolean>>? = null
    private val currentAuthorities = java.util.concurrent.ConcurrentHashMap<String, RelayPhoneSession>()
    private val knownAuthorities = java.util.concurrent.ConcurrentHashMap.newKeySet<RelayPhoneSession>()
    private data class AuxiliaryClockState(
        var clock:local.androidrelay.companion.permissions.PermissionRequestClock?=null,
        var probe:local.androidrelay.companion.permissions.PermissionRequestInput?=null,
        var startedAt:Long=0,var requestID:String?=null,var calibrating:Boolean=false,var retried:Boolean=false,
        val queued:MutableList<local.androidrelay.companion.maccontrol.MacControlCommand> = mutableListOf())
    private val auxiliaryClocks=java.util.IdentityHashMap<RelayPhoneSession,AuxiliaryClockState>()
    private val auxiliaryClockRequests=mutableMapOf<String,RelayPhoneSession>()
    private val auxiliaryClockTimer=Executors.newSingleThreadScheduledExecutor {task->
        Thread(task,"relay-mac-clock").apply {isDaemon=true}
    }

    fun acquire(context: Context, config: RelayConfiguration, owner: String, route: V2Transport,
        api: ProductAPI = ProductAPI(context.applicationContext),
        persistMinimumProtocol: (Int) -> Unit = { RelayConfigurationStore.persistMinimumProtocol(context.applicationContext, config.pairingID, it, config) }): RelayPhoneSession =
        acquireInternal(context, config, owner, route, api, persistMinimumProtocol)
    fun candidate(context: Context, config: RelayConfiguration, owner: String, route: V2Transport,
        api: ProductAPI = ProductAPI(context.applicationContext), now: () -> Long = SystemClock::elapsedRealtime,
        persistMinimumProtocol: (Int) -> Unit = {
            RelayConfigurationStore.persistMinimumProtocol(context.applicationContext, config.pairingID, it, config)
        }): RelayPhoneSession =
        acquireInternal(context, config, owner, route, api, persistMinimumProtocol,
            fresh = true, nativeNow = now)
    private fun acquireInternal(context: Context, config: RelayConfiguration, owner: String, route: V2Transport,
        api: ProductAPI = ProductAPI(context.applicationContext),
        persistMinimumProtocol: (Int) -> Unit = { RelayConfigurationStore.persistMinimumProtocol(context.applicationContext, config.pairingID, it, config) },
        nativeLAN: Boolean = false, fresh: Boolean = false, nativeNow: () -> Long = SystemClock::elapsedRealtime): RelayPhoneSession {
        val approved = RelayConfigurationStore.loadPairing(context, config.pairingID)
        check(approved != null && approved.encryptionKey == config.encryptionKey && approved.authorizationToken == config.authorizationToken) { "authentication" }
        val selected = RelayConfigurationStore.primaryPairingID(context)
        val enabled = RelayConfigurationStore.enabledConfigurations(context)
        var retired = emptyList<RelayPhoneSession>()
        return try { synchronized(this) {
            if (authorizations == null) {
                authorizations = enabled.associate { it.pairingID to Triple(it.encryptionKey, it.authorizationToken, it.localOnly) }
                primary = selected
            }
            check(authorizations?.get(config.pairingID) == Triple(config.encryptionKey, config.authorizationToken, config.localOnly)) { "authentication" }
            check(!config.localOnly || route != V2Transport.RELAY) { "local_only" }
            var state = pairings.getOrPut(config.pairingID) { PairingState() }
            if (state.configuration != null && (state.configuration?.pairingID != config.pairingID ||
                    state.configuration?.encryptionKey != config.encryptionKey)) {
                retired = detach(config.pairingID)
                state = PairingState().also { pairings[config.pairingID] = it }
            }
            state.candidates.entries.removeAll { it.value.second.closed }
            state.candidates[owner]?.let { return it.second }
            state.session?.takeIf { !it.closed }?.let {
                if (it.owner == owner || (!fresh && !nativeLAN && it.ready)) return it
            }
            val app = context.applicationContext
            local.androidrelay.companion.permissions.PhonePermissionRequests.install(app)
            local.androidrelay.companion.product.MacRequestNotice.install(app)
            local.androidrelay.companion.product.BulkTransferService.install(app, config.pairingID)
            if (state.journal == null) {
                val prefs = app.getSharedPreferences("relay_action_receipts", Context.MODE_PRIVATE)
                val receiptKey = javax.crypto.spec.SecretKeySpec(V2KeySchedule.hash(
                    java.util.Base64.getUrlDecoder().decode(config.encryptionKey) + "action-receipts".toByteArray()), "AES")
                val receipts = PairingStorageEnvelope { receiptKey }
                val receiptStoreKey = config.pairingID + ".derived"
                val archiveStoreKey = config.pairingID + ".archive-v1"
                val legacyFence = receipts.sealReceipt("{\"entries\":\"archive_required\"}")
                state.journal = RelayActionJournal(
                    read = { prefs.getString(archiveStoreKey, null)?.let(receipts::openReceipt)
                        ?: prefs.getString(receiptStoreKey, null)?.let(receipts::openReceipt)
                        ?: prefs.getString(config.pairingID, null)?.let(PairingStorageCipher::openReceipt) },
                    write = { value -> check(prefs.edit().putString(archiveStoreKey, receipts.sealReceipt(value))
                        .putString(receiptStoreKey, legacyFence).commit()) { "receipt_storage_write" } },
                    archive = FileRelayActionArchive(FileRelayActionArchive.directory(app.noBackupFilesDir, config.pairingID), receipts, syncDirectory = { directory ->
                        val fd = android.system.Os.open(directory.absolutePath, android.system.OsConstants.O_RDONLY, 0)
                        try { android.system.Os.fsync(fd) } finally { android.system.Os.close(fd) }
                    }))
            }
            local.androidrelay.companion.notifications.NotificationSnapshotReader.install()
            local.androidrelay.companion.sharing.RecentCatalogPages.register(app)
            local.androidrelay.companion.messages.MessageProviderReader.install()
            val channel = RelaySecureChannel(V2Role.PHONE, java.util.Base64.getUrlDecoder().decode(config.encryptionKey),
                config.pairingID, RelayObservations.publisher.sourceEpoch,
                RelayPhoneCapabilities.advertised(
                    inputCoordinateTrace = InputCoordinateTrace.supported(app),
                    screenVideoSuspension = ScreenVideoSuspension.supported(app),
                    sdkInt = android.os.Build.VERSION.SDK_INT,
                    independentVideo = IndependentVideoNative.available,
                    pagedSources = RelayPagedSources.available,
                    bulk = RelayBulkRouter.available),
                config.minimumPeerProtocol, route,
                persistMinimumProtocol, { nativeNow() * 1_000_000 })
            lateinit var next: RelayPhoneSession
            next = RelayPhoneSession(config.pairingID, owner, channel, { request ->
                check(isCurrent(next)) { "authentication" }
                api.request(request, channel, config.pairingID, next::registerProviderRead, shellAuthority = { isCurrent(next) },
                    mediaOwner = next.owner, mediaAuthority = { isCurrent(next) && next.mediaRouteReady(next.owner) })
            }, checkNotNull(state.journal), now = nativeNow, contextualExecute = { request, origin ->
                check(isCurrent(next)) { "authentication" }
                api.request(request, channel, config.pairingID, next::registerProviderRead, cost = origin, shellAuthority = { isCurrent(next) },
                    mediaOwner = next.owner, mediaAuthority = { isCurrent(next) && next.mediaRouteReady(next.owner) })
            }, authenticated = {
                authenticated(next, route, app, config)
            }, routeExecute = { request, origin, physicalRoute ->
                    check(isCurrent(next)) { "authentication" }
                    api.request(request, channel, config.pairingID, { id, cancel -> next.registerProviderReadOnRoute(id, physicalRoute, cancel) }, cost = origin, shellAuthority = { isCurrent(next) },
                        mediaOwner = next.owner, mediaAuthority = { isCurrent(next) && next.mediaRouteReady(physicalRoute) })
                }, retireMedia = api.phoneMedia::retire)
            next.registryManaged = true
            next.paths = state.paths
            state.configuration = config; state.candidates[owner] = route to next
            knownAuthorities.add(next)
            next.permissionRequests = { request, _, live ->
                check(live() && isCurrent(next)) { "expired" }
                val authentication = channel.authentication() ?: error("expired")
                local.androidrelay.companion.permissions.PhonePermissionRequests.receive(app, request,
                    local.androidrelay.companion.permissions.PermissionRequestOwner(config.pairingID,
                        MacControlV2Adapter.sessionUUID(authentication.sessionID),
                        next.owner, RelayDeviceIdentity.read(app)), sessionLive = { !next.closed }) { isCurrent(next) }
            }
            if (IndependentVideoNative.available) next.reverseScreen = (app as? local.androidrelay.companion.RelayApplication)?.reverseScreen
            next.gateway = PhoneGateway({ isCurrent(next) && local.androidrelay.companion.product.ProductSettings(app).allows("screen")
                && local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(app, config) }, PhoneGatewayResources(app, config.pairingID,
                    admitted = { isCurrent(next) },
                    shellApproved = { isCurrent(next) && local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(app, config) }),
                projectionPermitted = { isCurrent(next)
                    && local.androidrelay.companion.product.ProductSettings(app).allows("screen")
                    && "compositedCaptureV1" in channel.negotiatedCapabilities && CompositedCaptureProvider.ready },
                updatePermitted = { isPrimary(next)
                    && local.androidrelay.companion.product.ProductSettings(app).companionUpdateDeliveryAllowed },
                mediaSend = { bytes, resourceLive, wait, video, end, admissionLive -> next.send(bytes, V2RecordKind.SCREEN_DATA, live = resourceLive, waitForPath = wait, video = video, videoEnd = end, admissionLive = admissionLive) },
                cancelMediaWait = { next.paths?.wakeSenders() },
                controlDispatch = { bytes, physicalRoute, reply, media ->
                    next.dispatchGateway(bytes, physicalRoute, { isCurrent(next) }, reply, media)
                })
            next.onClose {
                retireAuxiliaryClock(next)
                closed(next)
                runCatching { local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.clear(next.owner) }
                runCatching { RelayBulkRouter.retire(next) }
                synchronized(this) {
                    if (pairings[config.pairingID] === state && state.session?.closed != false && state.candidates.values.none { !it.second.closed })
                        RelayPagedSources.retire(config.pairingID)
                }
            }
            next
        } } finally { retired.forEach { it.close() } }
    }
    private val localAuthenticationListeners = java.util.concurrent.CopyOnWriteArraySet<(String) -> Unit>()
    fun addLocalAuthenticationListener(listener: (String) -> Unit) { localAuthenticationListeners.add(listener) }
    fun removeLocalAuthenticationListener(listener: (String) -> Unit) { localAuthenticationListeners.remove(listener) }
    private fun authenticated(next: RelayPhoneSession, route: V2Transport, app: Context, config: RelayConfiguration) {
        val old = synchronized(this) {
            val state = pairings[config.pairingID] ?: return
            if (!next.ready || state.configuration?.pairingID != config.pairingID || state.configuration?.encryptionKey != config.encryptionKey) return
            if (state.session === next) return
            if (state.candidates[next.owner]?.second !== next) return
            state.candidates.remove(next.owner)
            next.paths?.activate(next)
            state.session.also { state.session = next; currentAuthorities[config.pairingID] = next }
        }
        old?.fail("session_replaced")
        RelayAuthenticatedPeerHistory.authenticated(app, config.pairingID)
        if (route == V2Transport.LOCAL) localAuthenticationListeners.forEach { runCatching { it(config.pairingID) } }
        if (isPrimary(next) && MacControlV2Adapter.CAPABILITY in next.channel.negotiatedCapabilities) publishControl(next)
    }
    private fun publishControl(next: RelayPhoneSession) {
        val authentication = next.channel.authentication() ?: return
        if (MacControlV2Adapter.CAPABILITY !in authentication.capabilities) return
        val peer = MacControlV2Adapter.sessionUUID(authentication.sessionID)
        local.androidrelay.companion.maccontrol.MacControlClient.connectionPending(next.owner) { isPrimary(next) }
        local.androidrelay.companion.maccontrol.MacControlClient.negotiated(next.owner,
            local.androidrelay.companion.maccontrol.MacControlPolicy.FORMAT,
            peer, capabilities = authentication.capabilities.toSet(), pairingID = next.pairingID, authority = next,
            isCurrent = { isPrimary(next) }, reachable = { next.paths?.current != null }) { id, payload, admission ->
            runCatching {
                val bound = org.json.JSONObject(payload.toString())
                val action = bound.getJSONObject("request").getString("action")
                val lock = id.takeIf { action == local.androidrelay.companion.maccontrol.MacControlAction.LOCK.wireValue }
                bound.getJSONObject("request").put("session", peer).put("sequence", next.nextMacControlSequence(lock))
                val encoded = RelayEnvelopeCodec.encode(RelayEnvelopeCodec.create(local.androidrelay.companion.protocol.RelayMessageKind.MAC_CONTROL_REQUEST, bound, id = id))
                val stopping = action == local.androidrelay.companion.maccontrol.MacControlAction.STOP_FIND_MAC.wireValue
                val start = if (action == local.androidrelay.companion.maccontrol.MacControlAction.FIND_MAC.wireValue)
                    bound.getJSONObject("request").getString("findToken") else null
                val finding = stopping || start != null || action == local.androidrelay.companion.maccontrol.MacControlAction.FIND_SOUND.wireValue
                next.send(encoded, V2RecordKind.MAC_CONTROL_REQUEST, input = admission,
                    key = if (stopping) FIND_STOP_KEY else null, waitForPath = !finding,
                    live = { !finding || isPrimary(next) && (start == null ||
                        local.androidrelay.companion.maccontrol.MacControlClient.awaitingFindDelivery(start)) })
            }.getOrDefault(false)
        }
    }
    fun nativeLANSession(context: Context, config: RelayConfiguration, owner: String,
        api: ProductAPI = ProductAPI(context.applicationContext), now: () -> Long = SystemClock::elapsedRealtime,
        persistMinimumProtocol: (Int) -> Unit = { RelayConfigurationStore.persistMinimumProtocol(context.applicationContext, config.pairingID, it, config) }): RelayPhoneSession =
        acquireInternal(context, config, owner, V2Transport.LOCAL, api, persistMinimumProtocol, nativeLAN = true, nativeNow = now)
    @Synchronized fun helperLiveKinds(pairingID: String): List<String> = pairings[pairingID]?.paths?.helperLiveKinds().orEmpty()
    @Synchronized fun helperConnectionState(pairingID: String): PathManager.HelperConnectionState? = pairings[pairingID]?.paths?.helperConnectionState()
    fun current(pairingID: String? = null): RelayPhoneSession? =
        synchronized(this) { pairings[pairingID ?: primary]?.session }?.takeIf { it.ready }
    fun anyConnected(): Boolean = synchronized(this) { pairings.values.mapNotNull { it.session } }
        .any { it.ready && it.paths?.current != null }
    fun forFrame(frame: ByteArray, candidate: RelayPhoneSession): RelayPhoneSession? {
        if (frame.take(4) == listOf<Byte>(65, 82, 72, 50)) return candidate.takeUnless { it.closed }
        val possible = synchronized(this) {
            val state = pairings[candidate.pairingID]
            if (state == null) listOfNotNull(candidate.takeUnless { it.registryManaged })
            else listOfNotNull(state.session) + state.candidates.values.map { it.second } + candidate
        }
        return possible.firstOrNull { !it.closed && it.channel.matchesRecord(frame) }
    }
    fun retryCarriers(config: RelayConfiguration) {
        val paths = synchronized(this) {
            val state = pairings[config.pairingID] ?: return
            if (state.configuration?.encryptionKey != config.encryptionKey) return
            state.paths
        }
        paths.retry()
    }
    private fun closed(exact: RelayPhoneSession) {
        synchronized(this) {
            knownAuthorities.remove(exact)
            currentAuthorities.remove(exact.pairingID, exact)
            val state = pairings[exact.pairingID]
            if (state?.candidates?.get(exact.owner)?.second === exact) state.candidates.remove(exact.owner)
            if (state?.session === exact) state.session = null
        }
        runCatching { local.androidrelay.companion.maccontrol.MacControlClient.disconnected(exact.owner, exact) }
    }
    fun retire(pairingID: String? = null) {
        val old = synchronized(this) { if (pairingID == null) pairings.keys.toList().flatMap(::detach) else detach(pairingID) }
        old.forEach { it.close() }
    }
    private fun detach(pairingID: String): List<RelayPhoneSession> {
        val state = pairings.remove(pairingID) ?: return emptyList()
        RelayPagedSources.retire(pairingID)
        state.journal?.retire()
        currentAuthorities.remove(pairingID)
        knownAuthorities.removeAll(state.candidates.values.map { it.second }.toSet() + listOfNotNull(state.session))
        ExactSessionRetirement.schedule(listOf({ state.paths.close() }), emptyList())
        return (state.candidates.values.map { it.second } + listOfNotNull(state.session)).distinct()
    }
    @Synchronized internal fun revokeReceiptWrites(pairingID: String): () -> Unit {
        authorizations = authorizations?.minus(pairingID)
        val journal = pairings[pairingID]?.journal ?: return {}
        journal.retire()
        return journal::awaitWrites
    }
    fun reconcile(context: Context, enabled: List<RelayConfiguration>, selected: String?) =
        RelayConfigurationStore.withCommittedPairings(context) { actual, primary -> reconcileCommitted(actual, primary) }.invoke()
    internal fun reconcileCommitted(enabled: List<RelayConfiguration>, selected: String?): () -> Unit {
        val (old, before, next) = synchronized(this) {
            val before = pairings[primary]?.session
            authorizations = enabled.associate { it.pairingID to Triple(it.encryptionKey, it.authorizationToken, it.localOnly) }
            val removed = pairings.filter { (id, state) -> enabled.none { it.pairingID == id && it.encryptionKey == state.configuration?.encryptionKey && it.localOnly == state.configuration?.localOnly } }.keys.toList().flatMap(::detach)
            primary = selected
            val next = pairings[primary]?.session
            if (next != null && next !== before) retireAuxiliaryClock(next)
            Triple(removed, before, next)
        }
        ExactSessionRetirement.schedule(old.map { session -> { session.close() } }, emptyList())
        return {
            if (primary == selected) local.androidrelay.companion.maccontrol.MacFindRuntime.selectionChanged(selected)
            if (before !== next) {
                (before?.reverseScreen ?: next?.reverseScreen)?.authorityChanged()
                before?.takeUnless(::isPrimary)?.let {
                    local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.clear(it.owner)
                    if (MacControlV2Adapter.CAPABILITY in it.channel.negotiatedCapabilities)
                        local.androidrelay.companion.maccontrol.MacControlClient.disconnected(it.owner, it)
                }
                current()?.takeIf(::isPrimary)?.let(::publishControl)
            }
            local.androidrelay.companion.maccontrol.MacControlClient.primaryChanged()
        }
    }
    fun pairingForRecord(frame: ByteArray): String? = currentAuthorities.values.firstOrNull {
        isCurrent(it) && it.channel.matchesRecord(frame)
    }?.pairingID
    fun contains(exact: RelayPhoneSession) = exact in knownAuthorities
    internal fun owns(exact: RelayPhoneSession) = currentAuthorities[exact.pairingID] === exact && !exact.closed
    internal fun isSelected(exact: RelayPhoneSession) = exact.pairingID == primary && owns(exact)
    fun isCurrent(exact: RelayPhoneSession) = owns(exact) && exact.applicationReady
    fun isPrimary(exact: RelayPhoneSession) = exact.pairingID == primary && isCurrent(exact)
    fun primaryIsNearby(): Boolean = current()?.paths?.hasNearbyCarrier() == true
    fun hasNearbyMac(): Boolean = currentAuthorities.values.any { isCurrent(it) && it.paths?.hasNearbyCarrier() == true }
    fun connectedMacCount(): Int = currentAuthorities.values.count { isCurrent(it) && it.paths?.current != null }
    fun sendToOtherMacs(command: local.androidrelay.companion.maccontrol.MacControlCommand, onlyFar: Boolean = false): Int =
        currentAuthorities.values.filter { isCurrent(it) && !isPrimary(it) && !(onlyFar && it.paths?.hasNearbyCarrier() == true) && it.channel.negotiatedCapabilities.containsAll(
            listOf(MacControlV2Adapter.CAPABILITY, local.androidrelay.companion.maccontrol.MacControlPolicy.QUICK_CONTROLS_CAPABILITY)) }
            .count {session->queueAuxiliaryControl(session,command)}

    private fun queueAuxiliaryControl(session:RelayPhoneSession,command:local.androidrelay.companion.maccontrol.MacControlCommand):Boolean {
        if(!isCurrent(session) || isPrimary(session)) return false
        val state:AuxiliaryClockState;val clock:local.androidrelay.companion.permissions.PermissionRequestClock?;var start=false
        synchronized(this) {
            if(session.closed || isSelected(session)) return false
            state=auxiliaryClocks.getOrPut(session) {AuxiliaryClockState()}
            clock=state.clock
            if(clock==null) {state.queued+=command;if(!state.calibrating) {state.calibrating=true;start=true}}
        }
        if(clock!=null) return sendAuxiliaryControl(session,command,clock)
        if(start) beginAuxiliaryClock(session)
        return true
    }
    private fun beginAuxiliaryClock(session:RelayPhoneSession) {
        if(!isCurrent(session) || isPrimary(session)) return retireAuxiliaryClock(session)
        val probe=local.androidrelay.companion.permissions.PermissionRequestInput(UUID.randomUUID().toString().lowercase(),
            local.androidrelay.companion.permissions.PermissionCategory.MAC_ACCESSIBILITY,1,
            local.androidrelay.companion.permissions.PermissionOperation.CLOCK)
        val requestID=UUID.randomUUID().toString().lowercase();val started=SystemClock.elapsedRealtime()
        synchronized(this) {
            val state=auxiliaryClocks[session] ?: return
            state.probe=probe;state.startedAt=started;state.requestID=requestID;state.calibrating=true
            auxiliaryClockRequests[requestID]=session
        }
        val sent=runCatching {
            val peer=MacControlV2Adapter.sessionUUID(checkNotNull(session.channel.authenticatedSessionID))
            val command=local.androidrelay.companion.maccontrol.MacControlCommand(
                local.androidrelay.companion.maccontrol.MacControlAction.PERMISSION_REQUEST,permission=probe)
            val payload=local.androidrelay.companion.maccontrol.MacControlJson.request(command,session.nextMacControlSequence(),peer,0)
            session.send(RelayEnvelopeCodec.encode(RelayEnvelopeCodec.create(local.androidrelay.companion.protocol.RelayMessageKind.MAC_CONTROL_REQUEST,
                payload,id=requestID)),V2RecordKind.MAC_CONTROL_REQUEST)
        }.getOrDefault(false)
        if(!sent) retryAuxiliaryClock(session,requestID)
    }
    private fun retryAuxiliaryClock(session: RelayPhoneSession, requestID: String) {
        val state = synchronized(this) {
            auxiliaryClockRequests.remove(requestID)
            val state = auxiliaryClocks[session]?.takeIf { it.requestID == requestID } ?: return
            if (state.retried) return retireAuxiliaryClock(session)
            state.retried = true
            state
        }
        auxiliaryClockTimer.schedule({
            if (synchronized(this) { auxiliaryClocks[session] === state }) beginAuxiliaryClock(session)
        }, 500, TimeUnit.MILLISECONDS)
    }
    fun receiveAuxiliaryMacControl(token:String,replyTo:String,payload:org.json.JSONObject?):Boolean {
        val session=synchronized(this) {auxiliaryClockRequests.remove(replyTo)} ?: return false
        if(session.owner!=token) {retryAuxiliaryClock(session,replyTo);return true}
        val state=synchronized(this) {auxiliaryClocks[session]} ?: return true
        val reply=payload?.let {runCatching {local.androidrelay.companion.maccontrol.MacControlJson.decode(it)}.getOrNull()}
        val clock=runCatching {local.androidrelay.companion.permissions.PermissionRequestClock(
            checkNotNull(state.probe),checkNotNull(reply?.permission),state.startedAt,SystemClock.elapsedRealtime())}.getOrNull()
        if(clock==null) {retryAuxiliaryClock(session,replyTo);return true}
        val live=isCurrent(session) && !isPrimary(session)
        val queued=synchronized(this) {
            if(!live) {auxiliaryClocks.remove(session);emptyList()}
            else {state.clock=clock;state.calibrating=false;state.requestID=null;state.queued.toList().also {state.queued.clear()}}
        }
        queued.forEach {sendAuxiliaryControl(session,it,clock)}
        return true
    }
    private fun sendAuxiliaryControl(session:RelayPhoneSession,command:local.androidrelay.companion.maccontrol.MacControlCommand,
                                     clock:local.androidrelay.companion.permissions.PermissionRequestClock):Boolean=runCatching {
        val peer=MacControlV2Adapter.sessionUUID(checkNotNull(session.channel.authenticatedSessionID))
        val deadline=clock.deliveryDeadline(SystemClock.elapsedRealtime(),local.androidrelay.companion.maccontrol.MacControlPolicy.requestLifetimeMilliseconds(command.action))
        val payload=local.androidrelay.companion.maccontrol.MacControlJson.request(command,session.nextMacControlSequence(),peer,deadline)
        session.send(RelayEnvelopeCodec.encode(RelayEnvelopeCodec.create(local.androidrelay.companion.protocol.RelayMessageKind.MAC_CONTROL_REQUEST,
            payload,id=UUID.randomUUID().toString().lowercase())),V2RecordKind.MAC_CONTROL_REQUEST)
    }.getOrDefault(false)
    fun cancelPendingPhoneOff() = synchronized(this) {
        for ((session, state) in auxiliaryClocks.toList()) {
            val removed = state.queued.removeAll { it.action == local.androidrelay.companion.maccontrol.MacControlAction.PHONE_OFF }
            if (removed && state.queued.isEmpty()) retireAuxiliaryClock(session)
        }
    }
    private fun retireAuxiliaryClock(session:RelayPhoneSession) {
        synchronized(this) {
            auxiliaryClocks.remove(session)?.let {
                it.queued.clear()
                it.requestID?.let(auxiliaryClockRequests::remove)
            }
            auxiliaryClockRequests.entries.removeAll {it.value===session}
        }
    }
    fun supportsOneTimeClipboard() = current()?.let { "clipboardResultsV2" in it.channel.negotiatedCapabilities } == true
    fun oneTimeClipboardTarget(): String? = current()?.takeIf { "clipboardResultsV2" in it.channel.negotiatedCapabilities }?.owner
    fun oneTimeClipboardOwner(channel: RelaySecureChannel): String? =
        synchronized(this) { pairings.values.mapNotNull { it.session } }.firstOrNull { it.ready && it.channel === channel }?.owner
    fun ownerID(): String = UUID.randomUUID().toString()
}
