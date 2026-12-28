package local.androidrelay.companion.relay

import android.content.Context
import local.androidrelay.companion.product.ContentReadCost
import local.androidrelay.companion.protocolv2.*

import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import android.os.SystemClock
import android.util.Log
import java.util.UUID
import kotlin.random.Random

class RelayWebSocketClient internal constructor(
    private val configuration: RelayConfiguration,
    private val listener: Listener,
    localDeviceID: String,
    private val context: Context,
    private val elapsedRealtime: () -> Long = SystemClock::elapsedRealtime,
    private val interactive: () -> Boolean = { true },
    private val nativeAvailable: () -> Boolean = { RelayNativePeer.available },
    private val nativeFactory: (Boolean, Boolean, (RelayNativePeer.Event) -> Unit) -> RelayNativeConnection =
        { split, expiring, event -> RelayNativePeer(split = split, expiring = expiring, event = event) },
    private val nanoTime: () -> Long = System::nanoTime,
    private val networkCost: ((Long) -> ContentReadCost)? = null,
    private val screenSharing: () -> Boolean = { local.androidrelay.companion.product.ProductRuntime.mirrorOpen },
    private val webSocketFactory: (OkHttpClient, Request, WebSocketListener, (WebSocket) -> Unit) -> WebSocket =
        { client, request, listener, written -> BoundedRelayWebSocket.connect(client, request, listener, written = written) },
    private val sessionFactory: ((RelayConfiguration, String) -> RelayPhoneSession)? = null,
) : WebSocketListener() {
    init { configuration.requireRelayTransport() }
    interface Listener {
        fun onReady(client: RelayWebSocketClient) {}
        fun onPresence(client: RelayWebSocketClient, present: Boolean) {}
        fun onRecord(client: RelayWebSocketClient, record: V2OpenedRecord) {}
        fun onRecord(client: RelayWebSocketClient, record: V2OpenedRecord, cost: ContentReadCost) = onRecord(client, record)
        fun onConnected(client: RelayWebSocketClient)
        fun onDisconnected(client: RelayWebSocketClient, reason: String)
        fun onDialFailed(client: RelayWebSocketClient, network: Long?, beforeOpen: Boolean) {}
    }

    internal val routeID = RelayPhoneSessions.ownerID()
    @Volatile internal var serverURL = configuration.serverURL
        private set
    @Volatile internal var session: RelayPhoneSession? = null
        private set
    @Volatile private var ownedSession: RelayPhoneSession? = null
    private data class BootstrapCandidate(val authority: RelayPhoneSession, val previous: RelayPhoneSession,
        val previousID: String?, val previousNonce: String?)
    @Volatile private var bootstrapCandidate: BootstrapCandidate? = null
    private var removeCandidateClose: (() -> Unit)? = null
    private var bootstrapRetry: ScheduledFuture<*>? = null
    private var helloSession: RelayPhoneSession? = null
    private var lastPhoneHelloAt: Long? = null
    private var phoneHelloAt: Long? = null
    private var handshakeRetryMs = 500L
    val isReady get() = !closed.get() && session?.ready == true && (isOpen || retainingDirectSession)
    internal val retainingDirectSession get() = !isOpen && !closed.get() && session?.ready == true
    val canPublishObservations get() = isReady && (session?.paths == null || session?.paths?.current in setOf("$routeID/relay", "$routeID/native")) && "sequencedSnapshots" in session?.channel?.negotiatedCapabilities.orEmpty()
    val hasPresence get() = configuration.relayProtocolVersion == 2 && presence.ready
    val peerPresent get() = if (hasPresence) presence.peer == V2PresenceState.PRESENT else true
    @Volatile var retryAfterSeconds: Long = 0
        private set
    @Volatile private var presence = RelayPresenceClient(elapsedRealtime)
    private val c2Sent = AtomicBoolean()
    @Volatile internal var networkID: Long? = null
        private set
    @Volatile internal var defaultNetworkID: Long? = null
    private var peerNetworkID: Long? = null
    private var defaultNetworkValidated = true
    private var defaultNetworkLocal = false
    private var pendingSocket: WebSocket? = null
    private var pendingNetworkID: Long? = null
    private var pendingServerURL = configuration.serverURL
    private var socketServerURL = configuration.serverURL
    private var primaryHttpClient = httpClient
    private var pendingHttpClient = httpClient
    private var dialed = false
    @Volatile private var networkChangeSignal: JSONObject? = null
    internal val localAddress: java.net.InetAddress? get() = (socket as? BoundedRelayWebSocket)?.localAddress
    private fun timing(event: String) = observeIndependentAdmission {
        Log.i("RelayIndependent", "$event socket=$routeID network=$networkID elapsedRealtimeMs=${elapsedRealtime()}")
    }
    @Volatile private var egress = createEgress(null)
    private fun createEgress(transport: WebSocket?) = RelayEgress({ transport?.queueSize() ?: Long.MAX_VALUE }, { bytes ->
        transport?.send(bytes.toByteString())?.also {
            if (it) {
                presence.sent()
                if (c2Sent.compareAndSet(false, true)) timing("c2.sent boundary=websocketAdmission")
            }
        } ?: false
    }, elapsedRealtime, ::scheduleDrain, { reason ->
        if (socket === transport && transport != null) signalingFailed(reason)
    }, physicalAdmission = { size ->
        (configuration.relayProtocolVersion == 1 || presence.ready) &&
            transport?.queueSize() == 0L && (transport !is BoundedRelayWebSocket || transport.canAdmit(size))
    }, mediaClock = nanoTime, mediaDeadlineNs = FrameDeadlineTransport.RELAY_WSS_DEADLINE_NS)
    private var presenceTask: ScheduledFuture<*>? = null
    private var removeSessionClose: (() -> Unit)? = null
    private var heartbeatSequence = 0L
    private val egressScheduler = RelayEgressScheduler(schedule = { delay, work ->
        val future = peerScheduler.schedule({ work() }, delay, TimeUnit.MILLISECONDS)
        val cancel: () -> Unit = { future.cancel(false); Unit }
        cancel
    }, drain = {
        if (closed.get()) false else { egress.drain(); egress.pending }
    })
    private fun scheduleDrain() { egressScheduler.wake() }
    private class ControlSocket(val authority: RelayPhoneSession, now: () -> Long) {
        val presence = RelayPresenceClient(now)
        val probe = Random.nextLong(1, Long.MAX_VALUE).toString()
        val barrier = Random.nextLong(1, Long.MAX_VALUE).toString()
        val started = now()
        var lastReceived = started
        var interval = 5_000L
        var intervalStarted = started
        var socket: WebSocket? = null
        var opened = false
        var switching = false
        @Volatile var active = false
        lateinit var egress: RelayEgress
        lateinit var scheduler: RelayEgressScheduler
        var timer: ScheduledFuture<*>? = null
    }
    @Volatile private var controlSocket: ControlSocket? = null
    private var controlSocketAttempted = false
    private var controlRetryAt = Long.MIN_VALUE
    private var controlRetryDelay = 500L
    private var controlRetryTask: java.util.concurrent.ScheduledFuture<*>? = null
    @Volatile private var controlUsedAt: Long? = null
    internal val controlSocketActive get() = synchronized(this) { controlSocket?.active == true }

    private fun sendRelay(packet: PathManager.Packet): Boolean {
        if (packet.kind !in splitControlKinds) return egress.offer(packet)
        return synchronized(this) {
            controlUsedAt = elapsedRealtime()
            val control = controlSocket
            if (control?.switching == true) control.egress.offer(packet) else egress.offer(packet)
        }
    }

    @Synchronized private fun startControlSocket() {
        val authority = session ?: return
        if (socket == null || controlSocketAttempted || elapsedRealtime() < controlRetryAt || !isOpen || !authority.ready ||
            V2Capabilities.RELAY_CONTROL_SOCKET !in authority.channel.negotiatedCapabilities) return
        controlRetryTask?.cancel(false); controlRetryTask = null
        controlSocketAttempted = true
        val control = ControlSocket(authority, elapsedRealtime)
        controlSocket = control
        control.egress = RelayEgress({ control.socket?.queueSize() ?: Long.MAX_VALUE },
            { control.socket?.send(it.toByteString()) == true }, elapsedRealtime,
            { control.scheduler.wake() }, { controlFailed(control) },
            physicalAdmission = { size -> control.active && control.socket?.queueSize() == 0L &&
                (control.socket !is BoundedRelayWebSocket || (control.socket as BoundedRelayWebSocket).canAdmit(size)) })
        control.scheduler = RelayEgressScheduler({ delay, work ->
            val future = peerScheduler.schedule(work, delay, TimeUnit.MILLISECONDS)
            val cancel: () -> Unit = { future.cancel(false); Unit }; cancel
        }) { control.egress.drain(); control.egress.pending }
        val request = Request.Builder().url(configuration.androidWebSocketURL(socketServerURL) + "-control")
            .header("Authorization", "Bearer ${configuration.authorizationToken}").build()
        control.socket = webSocketFactory(primaryHttpClient, request,
            object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) { enqueue(0) {
                    if (controlSocket === control) control.opened = true
                } }
                override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                    enqueue(bytes.size) {
                        synchronized(this@RelayWebSocketClient) {
                            if (controlSocket === control && session === authority)
                                acceptEncrypted(bytes.toByteArray(), FrameOrigin(OriginKind.CONTROL_SOCKET, control.probe))
                        }
                    }
                }
                override fun onMessage(webSocket: WebSocket, text: String) { enqueue(text.length) {
                    if (controlSocket !== control) return@enqueue
                    try {
                        require(configuration.relayProtocolVersion == 2) { "unsupported_operation" }
                        control.presence.receive(text.toByteArray(Charsets.UTF_8))?.let {
                            check(webSocket.send(String(it, Charsets.UTF_8)))
                        }
                        if (control.switching && control.presence.ready && control.presence.peer != V2PresenceState.PRESENT)
                            controlFailed(control)
                    } catch (_: Exception) { controlFailed(control) }
                } }
                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { controlFailed(control) }
                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { controlFailed(control) }
            }, { if (controlSocket === control) control.scheduler.wake() })
        controlTick(control)
    }

    @Synchronized private fun controlTick(control: ControlSocket) {
        if (controlSocket !== control) return
        val now = elapsedRealtime()
        val interval = if (screenSharing() || controlUsedAt?.let { now - it < 15_000 } == true) 5_000L else 15_000L
        if (interval != control.interval) { control.interval = interval; control.intervalStarted = now }
        if ((!control.active && now - control.started >= 10_000) ||
            (control.active && (now - control.lastReceived >= 45_000 ||
                now - maxOf(control.lastReceived, control.intervalStarted) >= 3 * interval))) {
            controlFailed(control); return
        }
        if (control.opened && (configuration.relayProtocolVersion == 1 ||
                control.presence.ready && control.presence.peer == V2PresenceState.PRESENT)) {
            try {
                if (!control.switching || control.active) {
                    val ping = control.authority.seal(V2JSON.encode(V2Ping(sequence = control.probe)), V2RecordKind.PING)
                    check(control.socket?.send(ping.toByteString()) == true)
                }
                control.presence.keepalive()?.let { check(control.socket?.send(String(it, Charsets.UTF_8)) == true) }
            } catch (_: Exception) { controlFailed(control); return }
        }
        control.timer = peerScheduler.schedule({ enqueue(0) { controlTick(control) } },
            if (control.active) interval else 500, TimeUnit.MILLISECONDS)
    }

    @Synchronized private fun controlPong(sequence: String, origin: FrameOrigin) {
        val control = controlSocket ?: return
        if (origin.kind == OriginKind.CONTROL_SOCKET && sequence == control.probe && !control.switching) {
            control.switching = true
            if (!egress.offer(PathManager.Packet(control.authority,
                    V2JSON.encode(V2Ping(sequence = control.barrier)), V2RecordKind.PING))) controlFailed(control)
        } else if (origin.kind == OriginKind.WEB_SOCKET && sequence == control.barrier && control.switching) {
            control.active = true
            controlRetryDelay = 500L
            control.scheduler.wake()
            timing("websocket.control active=true")
        }
    }

    @Synchronized private fun retireControlSocket() {
        controlRetryTask?.cancel(false); controlRetryTask = null
        controlRetryAt = Long.MIN_VALUE; controlRetryDelay = 500L
        val control = controlSocket ?: return
        controlSocket = null
        control.timer?.cancel(false); control.scheduler.close(); control.egress.close()
        control.socket?.let(::retireSocket)
    }
    @Synchronized private fun controlFailed(control: ControlSocket) {
        if (controlSocket !== control) return
        val delay = controlRetryDelay
        retireControlSocket()
        timing("websocket.control active=false")
        controlSocketAttempted = false
        controlRetryAt = elapsedRealtime() + delay
        controlRetryDelay = (delay * 2).coerceAtMost(30_000)
        controlRetryTask = peerScheduler.schedule({ enqueue(0) {
            if (session === control.authority) startControlSocket()
        } }, delay, TimeUnit.MILLISECONDS)
    }
    private fun schedulePresence() {
        presenceTask?.cancel(false)
        if (configuration.relayProtocolVersion != 2 || closed.get()) return
        presenceTask = peerScheduler.schedule({
            if (presence.expired()) { signalingFailed("relay_idle_timeout"); return@schedule }
            presence.keepalive()?.let { if (socket?.send(String(it, Charsets.UTF_8)) != true) signalingFailed("relay_keepalive_send") }
            schedulePresence()
        }, presence.nextDelay(), TimeUnit.MILLISECONDS)
    }
    private fun beginSession(phoneHello: Boolean = true) {
        if (!isOpen || (configuration.relayProtocolVersion == 2 && (!presence.ready || !peerPresent))) return
        if (session?.closed == false) {
            registerPaths(checkNotNull(session))
            if (phoneHello && session?.ready != true) sayHello(checkNotNull(session))
            return
        }
        val next = try { sessionFactory?.invoke(configuration, routeID)
            ?: RelayPhoneSessions.acquire(context, configuration, routeID, V2Transport.RELAY) }
        catch (error: Exception) { failConnection(if (error.message == "busy") "session_busy" else "session_unavailable"); return }
        session = next
        refreshPeerNegotiation(next)
        if (next.owner == routeID) ownedSession = next
        bindSessionClose(next)
        registerPaths(next)
        if (phoneHello) sayHello(next)
        else if (!next.ready) {
            phoneHelloAt = elapsedRealtime() + handshakeRetryMs
            handshakeRetryMs = (handshakeRetryMs * 2).coerceAtMost(5_000)
            scheduleBootstrapRetry(phoneHelloAt!! - elapsedRealtime())
        }
        if (next.ready) {
            handshakeRetryMs = 500
            peerNegotiated = "helperGatewayV2" in next.channel.negotiatedCapabilities || peerTransportAvailable
            listener.onReady(this)
            repeatNetworkRecoveryHint()
        }
    }
    private fun sayHello(authority: RelayPhoneSession) {
        val hello = authority.start(routeID)
        if (hello.isNotEmpty()) { helloSession = authority; lastPhoneHelloAt = elapsedRealtime(); phoneHelloAt = null }
        for (frame in hello) check(egress.offer(frame, RelaySendPriority.INPUT_CONTROL, live = { live(authority) }))
        if (!authority.ready) scheduleBootstrapRetry()
    }
    private fun bindSessionClose(next: RelayPhoneSession) {
        automaticContentDownloadsAllowed = false
        removeSessionClose?.invoke()
        removeSessionClose = next.onClose {
            if (session === next && bootstrapCandidate?.authority?.ready != true && !closed.get()) enqueue(0) {
                if (session !== next || bootstrapCandidate?.authority?.ready == true) return@enqueue
                val replacement = RelayPhoneSessions.current(configuration.pairingID)
                if (replacement != null && replacement !== next) {
                    retireControlSocket(); controlSocketAttempted = false
                    retirePeer()
                    session = replacement; bindSessionClose(replacement); registerPaths(replacement)
                    refreshPeerNegotiation(replacement)
                    listener.onReady(this)
                } else restartSession(next, next.reason ?: "session_recovery")
            }
        }
    }
    private fun registerPaths(authority: RelayPhoneSession) {
        val paths = authority.paths ?: PathManager(elapsedRealtime).also { authority.paths = it }
        paths.add("$routeID/relay", PathManager.Kind.RELAY_WSS,
            send = { isOpen && !closed.get() && sendRelay(it) }, close = { signalingFailed("heartbeat_timeout") },
            wakeSenders = { egress.wakeSenders() }, heartbeatMs = if (configuration.fallbackServerURL != null) 2_000 else null)
    }
    private fun refreshPeerNegotiation(authority: RelayPhoneSession) {
        peerNegotiated = authority.ready && ("helperGatewayV2" in authority.channel.negotiatedCapabilities || peerTransportAvailable)
        networkChangeSignal = authority.relayPeerRecoverySignal?.let { JSONObject(it) }
    }
    private fun live(authority: RelayPhoneSession) = !closed.get() && session === authority &&
        !authority.closed
    private fun scheduleBootstrapRetry(delayMilliseconds: Long = 1_000) {
        bootstrapRetry?.cancel(false)
        if (closed.get()) return
        bootstrapRetry = peerScheduler.schedule({ enqueue(0) { bootstrapTick() } },
            delayMilliseconds.coerceAtLeast(1), TimeUnit.MILLISECONDS)
    }
    @Synchronized internal fun bootstrapTick() {
        if (closed.get()) return
        val candidate = bootstrapCandidate
        candidate?.authority?.checkDeadline()
        if (candidate?.authority?.closed == true) { discardCandidate(candidate); return }
        val authority = candidate?.authority ?: session ?: return
        if (authority.ready || authority.closed) return
        try {
            if (candidate == null && authority.channel.state == RelaySecureChannelState.UNCLASSIFIED) {
                val wait = (phoneHelloAt ?: 0L) - elapsedRealtime()
                if (wait > 0) scheduleBootstrapRetry(wait) else sayHello(authority)
                return
            }
            authority.channel.retryInitialHello()?.let {
                check(egress.offer(it, RelaySendPriority.INPUT_CONTROL, live = {
                    bootstrapCandidate?.authority === authority || session === authority
                }))
            }
            if (bootstrapCandidate != null || authority.channel.retryInitialHello() != null) scheduleBootstrapRetry()
        } catch (_: Exception) {
            if (candidate != null) discardCandidate(candidate) else handshakeTimedOut(authority)
        }
    }
    @Synchronized private fun handshakeTimedOut(authority: RelayPhoneSession) {
        restartSession(authority, "handshake_timeout")
    }
    @Synchronized private fun restartSession(authority: RelayPhoneSession, reason: String) {
        if (closed.get() || session !== authority || authority.ready) return
        RelayFailureDiagnostics.connection(reason)
        retireControlSocket(); controlSocketAttempted = false
        removeSessionClose?.invoke(); removeSessionClose = null
        session = null
        if (ownedSession === authority) ownedSession = null
        if (!authority.closed) authority.fail(reason)
        beginSession(phoneHello = false)
    }
    private fun retireExpiredHandshake() {
        session?.takeIf { !it.closed && it.channel.state == RelaySecureChannelState.HANDSHAKING }?.checkDeadline()
        session?.takeIf { it.closed && it.reason == "handshake_timeout" }?.let(::handshakeTimedOut)
    }
    fun helloNow() { enqueue(0) { phoneHelloNow() } }
    @Synchronized private fun phoneHelloNow() {
        retireExpiredHandshake()
        val authority = session ?: return
        if (closed.get() || bootstrapCandidate != null || authority.ready || authority.closed ||
            authority.channel.state != RelaySecureChannelState.UNCLASSIFIED) return
        phoneHelloAt = elapsedRealtime(); bootstrapTick()
    }
    private fun discardCandidate(candidate: BootstrapCandidate) {
        if (bootstrapCandidate !== candidate) return
        bootstrapCandidate = null
        removeCandidateClose?.invoke(); removeCandidateClose = null
        bootstrapRetry?.cancel(false)
        candidate.authority.close()
    }
    private fun interceptRelayBootstrap(bytes: ByteArray, origin: FrameOrigin): Boolean {
        val current = session ?: return false
        val prefix = bytes.take(4) == listOf<Byte>(65,82,72,50)
        if (origin.kind == OriginKind.WEB_SOCKET && prefix) {
            val pending = bootstrapCandidate?.authority ?: current
            pending.channel.replacementHelloDeadline(bytes)?.let { deadline ->
                val owner = RelayPhoneSessions.ownerID()
                val next = sessionFactory?.invoke(configuration, owner)
                    ?: RelayPhoneSessions.candidate(context, configuration, owner, V2Transport.RELAY)
                next.channel.limitHandshakeDeadline(deadline)
                next.paths = current.paths
                val previousCandidate = bootstrapCandidate
                if (previousCandidate != null) discardCandidate(previousCandidate)
                else {
                    removeSessionClose?.invoke(); removeSessionClose = null
                    pending.fail("session_replaced")
                    session = next; ownedSession = next; bindSessionClose(next); registerPaths(next)
                }
                val candidate = previousCandidate?.copy(authority = next)
                if (candidate != null) {
                    bootstrapCandidate = candidate
                    removeCandidateClose = next.onClose { enqueue(0) { discardCandidate(candidate) } }
                }
                next.start(owner).forEach { frame -> check(egress.offer(frame, RelaySendPriority.INPUT_CONTROL,
                    live = { bootstrapCandidate?.authority === next || session === next })) }
                if (candidate != null) {
                    receiveCandidate(candidate, bytes)
                    scheduleBootstrapRetry()
                    return true
                }
                return false
            }
        }
        if (origin.kind == OriginKind.WEB_SOCKET && prefix && current.ready) {
            val hello = runCatching { V2JSON.decode("Hello", V2HandshakeFrame.payload(bytes)) as V2Hello }.getOrNull()
            if (hello != null) {
                if (hello.role != V2Role.MAC || hello.pairingID != configuration.pairingID ||
                    hello.versions.min > 2 || hello.versions.max < 2 || current.channel.minimumProtocol != 2 ||
                    V2Capabilities.RELAY_REBOOTSTRAP !in current.channel.negotiatedCapabilities ||
                    V2Capabilities.RELAY_REBOOTSTRAP !in hello.capabilities || V2Capabilities.SECURE !in hello.capabilities) return true
                if (hello.nonce == current.channel.authenticatedPeerHello?.nonce) return true
                bootstrapCandidate?.let { candidate ->
                    if (candidate.authority.channel.matchesPeerHello(hello.nonce)) {
                        receiveCandidate(candidate, bytes); return true
                    }
                    discardCandidate(candidate)
                }
                val owner = RelayPhoneSessions.ownerID()
                val next = try { sessionFactory?.invoke(configuration, owner)
                    ?: RelayPhoneSessions.candidate(context, configuration, owner, V2Transport.RELAY) }
                catch (_: Exception) { return true }
                if (next === current || next.owner != owner || next.ready) { return true }
                next.paths = current.paths
                val candidate = BootstrapCandidate(next, current, current.channel.authenticatedSessionID,
                    current.channel.authenticatedPeerHello?.nonce)
                bootstrapCandidate = candidate
                removeCandidateClose = next.onClose { enqueue(0) { discardCandidate(candidate) } }
                try {
                    next.start(owner)
                    receiveCandidate(candidate, bytes)
                    scheduleBootstrapRetry()
                } catch (_: Exception) { discardCandidate(candidate) }
                return true
            }
            val candidate = bootstrapCandidate ?: return true
            receiveCandidate(candidate, bytes)
            return true
        }
        val candidate = bootstrapCandidate
        if (origin.kind == OriginKind.WEB_SOCKET && candidate?.authority?.channel?.matchesRecord(bytes) == true) {
            receiveCandidate(candidate, bytes); return true
        }
        return false
    }
    private fun receiveCandidate(candidate: BootstrapCandidate, bytes: ByteArray) {
        if (bootstrapCandidate !== candidate) return
        try {
            val result = candidate.authority.receive(bytes, "$routeID/relay", V2Transport.RELAY)
            result.outbound.forEach { frame -> check(egress.offer(frame, RelaySendPriority.INPUT_CONTROL,
                live = { bootstrapCandidate === candidate || session === candidate.authority })) }
            if (!candidate.authority.ready) return
            adoptCandidate(candidate)
        } catch (_: Exception) { discardCandidate(candidate) }
    }
    @Synchronized private fun adoptCandidate(candidate: BootstrapCandidate) {
            if (closed.get() || bootstrapCandidate !== candidate || !candidate.authority.ready) return
            retireControlSocket(); controlSocketAttempted = false
            removeSessionClose?.invoke(); removeSessionClose = null
            retirePeer()
            session = candidate.authority; ownedSession = candidate.authority
            bootstrapCandidate = null
            removeCandidateClose?.invoke(); removeCandidateClose = null
            bootstrapRetry?.cancel(false)
            bindSessionClose(candidate.authority)
            registerPaths(candidate.authority)
            candidate.authority.paths?.activate(candidate.authority, "$routeID/relay")
            candidate.previous.fail("session_replaced")
            peerNegotiated = "helperGatewayV2" in candidate.authority.channel.negotiatedCapabilities || peerTransportAvailable
            listener.onReady(this)
    }
    internal fun sendV2(value: V2Wire, kind: V2RecordKind, priority: RelaySendPriority = RelaySendPriority.REPLY,
        key: String? = null, expectedAuthority: RelayPhoneSession? = null): Boolean {
        val prepared = (value as? RelayDispatchReply)?.takeIf { kind == V2RecordKind.PRODUCT_REPLY }?.prepared()
            ?: RelayQueuedObservation.Prepared(V2JSON.encode(value), kind)
        return sendV2Bytes(prepared.bytes, kind, priority, key, expectedAuthority, (value as? RelayDispatchReply)?.requiresPrimary == true, prepared)
    }
    internal fun sendV2Bytes(bytes: ByteArray, kind: V2RecordKind, priority: RelaySendPriority, key: String? = null,
        expectedAuthority: RelayPhoneSession? = null, requiresPrimary: Boolean = false,
        prepared: RelayQueuedObservation.Prepared = RelayQueuedObservation.Prepared(bytes, kind)): Boolean {
        val authority = session ?: return false
        if (!authority.canSend(kind) || !live(authority) || (expectedAuthority != null && expectedAuthority !== authority)) return false
        return if (authority.paths != null) authority.send(bytes, kind, priority, key, requiresPrimary = requiresPrimary, prepared = prepared)
        else sendRelay(PathManager.Packet(authority, bytes, kind, priority, key, requiresPrimary = requiresPrimary, prepared = prepared))
    }
    private fun carrierCost(id: Long?): ContentReadCost {
        if (id == null) return ContentReadCost.UNKNOWN
        networkCost?.let { return it(id) }
        val manager = context.getSystemService(android.net.ConnectivityManager::class.java) ?: return ContentReadCost.UNKNOWN
        val caps = manager.getNetworkCapabilities(android.net.Network.fromNetworkHandle(id)) ?: return ContentReadCost.UNKNOWN
        return when {
            caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) -> ContentReadCost.CELLULAR
            caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED) -> ContentReadCost.UNMETERED
            else -> ContentReadCost.METERED
        }
    }
    @Volatile internal var automaticContentDownloadsAllowed = false
    internal fun dispatch(request: V2ProductRequest, cost: ContentReadCost = carrierCost(networkID), refreshed: () -> Unit = {}) {
        val authority = session ?: return
        authority.dispatchOnRoute(request, { session === authority && isReady }, cost, routeID) { result ->
            if (!live(authority) || !authority.canSend(V2RecordKind.PRODUCT_REPLY)) return@dispatchOnRoute
            val sent = sendV2(result, V2RecordKind.PRODUCT_REPLY, expectedAuthority = authority)
            if (sent && result.ok && request.action in setOf("relaySync", "relayPing")) {
                val allowed = request.parameters["automaticContentDownloads"]?.let { it == "true" } ?: true
                val changed = allowed != automaticContentDownloadsAllowed
                automaticContentDownloadsAllowed = allowed
                if (request.action == "relaySync" || changed) refreshed()
            }
        }
    }
    @Volatile private var socket: WebSocket? = null
    @Volatile var isOpen = false
        private set
    private val closed = AtomicBoolean(false)
    private val inbound = RelaySerialQueue(RelayExecution.inbound)
    private val inboundBytes = AtomicLong(0)
    private val failureReported = AtomicBoolean(false)
    @Volatile private var peer: RelayNativeConnection? = null
    @Volatile private var failedNativePeer: RelayNativeConnection? = null
    private var disabledPeerEpoch: String? = null
    private val peerRemoteDescriptions = mutableSetOf<Int>()
    private val peerCandidates = mutableListOf<Triple<String, String, Int>>()
    @Volatile private var peerSession = ""
    @Volatile private var peerNegotiated = false
    @Volatile private var peerOpened = 0
    @Volatile private var remotePeerReady = false
    @Volatile private var peerUsed = false
    @Volatile private var googleControl: RelayGoogleControlTransport? = null
    private var peerAttempt = RelayPeerAttemptGate()
    private var peerTimeout: ScheduledFuture<*>? = null
    private var peerMetricsTask: ScheduledFuture<*>? = null
    private enum class OriginKind { WEB_SOCKET, NATIVE, GOOGLE_CONTROL, CONTROL_SOCKET }
    private data class FrameOrigin(val kind: OriginKind, val generation: String = "", val association: Int = 0, val lane: Int = -1)
    val peerTransportAvailable: Boolean
        get() = nativeAvailable()
    private val peerReady: Boolean get() = peer != null && peer !== failedNativePeer && peerOpened == 15 && remotePeerReady

    fun connect(network: android.net.Network? = null, serverURL: String = this.serverURL) {
        val request = Request.Builder()
            .url(configuration.androidWebSocketURL(serverURL))
            .header("Authorization", "Bearer ${configuration.authorizationToken}")
            .build()
        val routeClient = if (network == null) httpClient else httpClient.newBuilder()
            .socketFactory(network.socketFactory)
            .dns(object : okhttp3.Dns {
                override fun lookup(hostname: String) = network.getAllByName(hostname).toList()
            }).build()
        connectOnNetwork(network?.networkHandle, routeClient, serverURL) {
            val capabilities = network?.let { context.getSystemService(android.net.ConnectivityManager::class.java)?.getNetworkCapabilities(it) }
            val kind = when {
                network == null -> "default"
                capabilities?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) == true -> "vpn"
                capabilities?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true -> "wifi"
                capabilities?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) == true -> "cellular"
                capabilities?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) == true -> "ethernet"
                else -> "unknown"
            }
            Log.i("RelayRecovery", "socket.dial host=${request.url.host} network=$kind")
            webSocketFactory(routeClient, request, this) { exact ->
                if (socket === exact && egress.pending) scheduleDrain()
            }
        }
    }

    @Synchronized internal fun connectOnNetwork(network: Long?, routeClient: OkHttpClient = httpClient,
        serverURL: String = this.serverURL, open: () -> WebSocket) {
        check(!closed.get()) { "A retired relay client cannot reconnect" }
        if (isOpen && networkID == network && socketServerURL == serverURL ||
            pendingSocket != null && pendingNetworkID == network && pendingServerURL == serverURL) return
        val oldPending = pendingSocket
        pendingSocket = null
        if (oldPending != null) retireSocket(oldPending)
        dialed = true
        pendingNetworkID = network
        pendingServerURL = serverURL
        this.serverURL = serverURL
        pendingHttpClient = routeClient
        pendingSocket = open()
    }

    fun send(kind: RelayMessageKind, payload: JSONObject, replyTo: String? = null): Boolean {
        return sendWithID(kind, payload, UUID.randomUUID().toString().lowercase(), replyTo)
    }

    fun sendWithID(
        kind: RelayMessageKind,
        payload: JSONObject,
        id: String,
        replyTo: String? = null,
        inputAdmission: local.androidrelay.companion.maccontrol.MacTrackpadAdmission? = null,
    ): Boolean {
        if (!isReady) return false
        val envelope = RelayEnvelopeCodec.create(kind, payload, replyTo, id)
        return when (kind) {
            RelayMessageKind.PEER_SIGNAL -> session?.let { authority ->
                egress.offer(PathManager.Packet(authority, RelayEnvelopeCodec.encode(envelope), V2RecordKind.PEER_SIGNAL,
                    waitForPath = false))
            } ?: false
            RelayMessageKind.MAC_CONTROL_REQUEST -> {
                val authority = session ?: return false
                if (MacControlV2Adapter.CAPABILITY !in authority.channel.negotiatedCapabilities) false
                else runCatching {
                    val bound = JSONObject(payload.toString())
                    val lock = id.takeIf { bound.getJSONObject("request").optString("action") == local.androidrelay.companion.maccontrol.MacControlAction.LOCK.wireValue }
                    bound.getJSONObject("request").put("session", MacControlV2Adapter.sessionUUID(checkNotNull(authority.channel.authenticatedSessionID)))
                        .put("sequence", authority.nextMacControlSequence(lock))
                    val bytes = RelayEnvelopeCodec.encode(RelayEnvelopeCodec.create(kind, bound, replyTo, id))
                    if (authority.paths != null) authority.send(bytes, V2RecordKind.MAC_CONTROL_REQUEST, input = inputAdmission)
                    else sendRelay(PathManager.Packet(authority, bytes, V2RecordKind.MAC_CONTROL_REQUEST, input = inputAdmission))
                }.getOrDefault(false)
            }
            else -> false
        }
    }

    @Synchronized internal fun installGoogleControl(transport: RelayGoogleControlTransport): Boolean {
        if (closed.get() || !isOpen || !RelayGoogleControlContract.validGeneration(transport.generation) ||
            !RelayGoogleControlContract.validToken(transport.token)) return false
        val current = googleControl
        if (current != null && current !== transport) return false
        googleControl = transport
        return true
    }

    @Synchronized internal fun removeGoogleControl(transport: RelayGoogleControlTransport) {
        if (googleControl === transport) googleControl = null
    }

    internal fun offerGoogleControl(transport: RelayGoogleControlTransport, bytes: ByteArray): Boolean {
        if (googleControl !== transport || !transport.isOpen() || bytes.isEmpty() ||
            bytes.size > RelayGoogleControlContract.MAXIMUM_FRAME_BYTES) return false
        enqueue(bytes.size, { transport.failed("control_inbound_overflow") }) {
            acceptEncrypted(bytes, FrameOrigin(OriginKind.GOOGLE_CONTROL, transport.generation))
        }
        return true
    }

    @Synchronized fun close(reason: String = "closed") {
        if (!closed.compareAndSet(false, true)) return
        isOpen = false
        retireControlSocket()
        val previous = socket
        socket = null
        pendingSocket?.let(::retireSocket); pendingSocket = null
        if (previous != null) {
            timing("socket.abortRequested reason=$reason")
            retireSocket(previous)
        }
        bootstrapRetry?.cancel(false)
        bootstrapCandidate?.let(::discardCandidate)
        session?.physicalRouteClosed("$routeID/relay"); session?.physicalRouteClosed("$routeID/native")
        egressScheduler.close(); egress.close(); nativeScheduler.close(); nativeCapacity.close(); nativeEgress.close(); nativeWriter.shutdownNow(); presenceTask?.cancel(false)
        val previousSession = session; session = null
        removeSessionClose?.invoke(); removeSessionClose = null
        previousSession?.physicalRouteClosed("$routeID/relay")
        previousSession?.physicalRouteClosed("$routeID/native")
        ownedSession?.takeIf { !it.ready && !it.closed }?.close()
        ownedSession = null
        peerTimeout?.cancel(false)
        inbound.close()
        peerMetricsTask?.cancel(false); peerMetricsTask = null
        inboundTiming.close(System.nanoTime()).forEach { runCatching { Log.i("RelayDispatchTiming", it.line()) } }
        val previousPeer = peer
        peer = null
        googleControl = null
        if (previousPeer != null) RelayPeerCleanup.execute { previousPeer.close() }
    }
    private fun retireSocket(exact: WebSocket) {
        Thread({ runCatching { exact.cancel() } }, "relay-socket-abort").apply { isDaemon = true; start() }
    }

    @Synchronized override fun onOpen(webSocket: WebSocket, response: Response) {
        if (closed.get() || webSocket !== pendingSocket && webSocket !== socket && (dialed || socket != null)) {
            retireSocket(webSocket)
            return
        }
        val previous = socket
        retireControlSocket()
        controlSocketAttempted = false
        if (webSocket === pendingSocket) {
            networkID = pendingNetworkID
            primaryHttpClient = pendingHttpClient
            serverURL = pendingServerURL
            pendingSocket = null
        }
        socketServerURL = serverURL
        socket = webSocket
        session?.paths?.remove("$routeID/relay")
        egress.close()
        presence = RelayPresenceClient(elapsedRealtime)
        egress = createEgress(webSocket)
        isOpen = true; retryAfterSeconds = 0
        if (previous != null && previous !== webSocket) retireSocket(previous)
        timing("socket.connected")
        listener.onConnected(this)
        if (configuration.relayProtocolVersion == 2) schedulePresence()
        else if (session?.ready == true) signalingRestored() else beginSession()
    }

    override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
        if (socket !== webSocket) return
        if (bytes.size > MAXIMUM_FRAME_BYTES) { failConnection("frame_overflow"); return }
        enqueue(bytes.size) { if (socket === webSocket) acceptEncrypted(bytes.toByteArray(), FrameOrigin(OriginKind.WEB_SOCKET)) }
    }

    private fun acceptEncrypted(bytes: ByteArray, origin: FrameOrigin) {
        if (closed.get()) return
        var sourceStage = 1
        try {
            if (origin.kind == OriginKind.CONTROL_SOCKET) {
                val control = controlSocket ?: return
                if (control.probe != origin.generation || session !== control.authority) return
                check(configuration.relayProtocolVersion == 1 || control.presence.ready) { "handshake_required" }
            }
            if (origin.kind == OriginKind.GOOGLE_CONTROL) googleControl?.takeIf {
                it.generation == origin.generation && it.isOpen()
            } ?: error("Retired Google control generation") else null
            sourceStage = 2
            check(origin.kind != OriginKind.WEB_SOCKET || configuration.relayProtocolVersion == 1 || presence.ready) { "handshake_required" }
            retireExpiredHandshake()
            if (closed.get()) return
            if (interceptRelayBootstrap(bytes, origin)) return
            val existing = session ?: return
            val authority = if (existing.paths != null) RelayPhoneSessions.forFrame(bytes, existing) ?: return else existing
            if (authority !== existing) {
                retireControlSocket(); controlSocketAttempted = false
                retirePeer(); session = authority; bindSessionClose(authority); registerPaths(authority); listener.onReady(this)
                refreshPeerNegotiation(authority)
                if (!existing.ready && !existing.closed) existing.close()
            }
            if (origin.kind != OriginKind.WEB_SOCKET) require(authority.ready) { "handshake_required" }
            val wasReady = authority.ready
            sourceStage = 3
            val result = authority.receive(bytes, if (origin.kind == OriginKind.NATIVE) "$routeID/native" else "$routeID/relay", V2Transport.RELAY,
                carrierTraffic = origin.kind != OriginKind.CONTROL_SOCKET, deferOutbound = origin.kind == OriginKind.NATIVE)
            if (result.discarded) return
            if (origin.kind == OriginKind.CONTROL_SOCKET) {
                require(result.record?.kind in controlSocketKinds) { "unsupported_operation" }
                controlSocket?.lastReceived = elapsedRealtime()
            }
            if (result.record?.kind in splitControlKinds) controlUsedAt = elapsedRealtime()
            if (origin.association == 2) require(peer?.expiring != true && result.record?.kind == V2RecordKind.SCREEN_DATA) { "invalid" }
            if (origin.kind == OriginKind.NATIVE) peerUsed = true
            sourceStage = 4
            fun reply(frame: ByteArray): Boolean = if (origin.kind == OriginKind.NATIVE) offerNativeReply(frame, authority)
                else if (origin.kind == OriginKind.CONTROL_SOCKET) controlSocket?.socket?.send(frame.toByteString()) == true
                else egress.offer(frame, RelaySendPriority.INPUT_CONTROL, live = { live(authority) })
            if (origin.kind == OriginKind.NATIVE && result.outboundRecords.isNotEmpty()) {
                result.outboundRecords.forEach { (kind, plaintext) ->
                    check(offerNativeRecord(plaintext, kind, authority))
                }
            } else result.outbound.forEach { check(reply(it)) }
            if (origin.kind == OriginKind.NATIVE) authority.takeRekeyNotice()?.let {
                check(offerNativeRecord(it, V2RecordKind.REKEY, authority))
            } else authority.rekeyNotice()?.let { check(reply(it)) }
            if (origin.kind == OriginKind.WEB_SOCKET) presence.incoming()
            if (!wasReady && authority.ready) {
                sourceStage = 5
                handshakeRetryMs = 500
                peerNegotiated = "helperGatewayV2" in authority.channel.negotiatedCapabilities || peerTransportAvailable
                authority.paths?.activate(authority, if (origin.kind == OriginKind.NATIVE) "$routeID/native" else "$routeID/relay")
                listener.onReady(this)
            }
            if (authority.ready && origin.kind == OriginKind.WEB_SOCKET) startControlSocket()
            val record = result.record ?: return
            (record.message as? V2Pong)?.let { controlPong(it.sequence, origin) }
            authority.inbound.submit(record) {
                if (authority.ready) handleRecord(authority, record, origin)
            }
        } catch (error: Exception) {
            if (sourceStage == 3 && session?.ready == true && error.message == "replay") return
            RelayFailureDiagnostics.receive(sourceStage, origin.kind.ordinal, session?.channel?.state?.ordinal ?: -1, error)
            runCatching { Log.w("RelayRecovery", RelayReceiveFailureDiagnostic.line(sourceStage, origin.kind.ordinal,
                session?.channel?.state?.ordinal ?: -1, error)) }
            if (origin.kind == OriginKind.GOOGLE_CONTROL) {
                googleControl?.takeIf { it.generation == origin.generation }?.failed("control_invalid_frame")
            } else if (origin.kind == OriginKind.CONTROL_SOCKET && error.message !in setOf("authentication", "downgrade_refused")) {
                controlSocket?.let(::controlFailed)
            } else if (sourceStage == 4 && error.message !in setOf("authentication", "downgrade_refused")) {
                if (origin.kind == OriginKind.NATIVE) disablePeer("native_reply_failed")
                else signalingFailed("relay_reply_failed")
            } else if (sourceStage < 6) failConnection(if (error.message in setOf("authentication", "downgrade_refused")) "authentication" else "invalid_frame")
        }
    }

    private fun handleRecord(authority: RelayPhoneSession, record: V2OpenedRecord, origin: FrameOrigin) {
        var sourceStage = 6
        try {
            sourceStage = 6
            if (session === authority && !closed.get()) listener.onRecord(this, record, if (record.message is V2ProductRequest) carrierCost(if (origin.kind == OriginKind.WEB_SOCKET) networkID else peerNetworkID) else ContentReadCost.UNKNOWN)
            else if (record.message is V2ProductRequest) authority.dispatchOnRoute(
                record.message as V2ProductRequest, { authority.ready },
                carrierCost(if (origin.kind == OriginKind.WEB_SOCKET) networkID else peerNetworkID), authority.owner) {
                authority.send(it, V2RecordKind.PRODUCT_REPLY)
            }
            if ("reverseScreenV1" in authority.channel.negotiatedCapabilities && origin.kind != OriginKind.GOOGLE_CONTROL &&
                authority.reverseScreen?.receive(authority, authority.owner, record) == true) return
            if (record.kind == V2RecordKind.SCREEN_SIGNAL) {
                sourceStage = 10
                require(origin.kind != OriginKind.GOOGLE_CONTROL) { "unsupported_operation" }
                val physicalRoute = if (origin.kind == OriginKind.NATIVE) "$routeID/native" else "$routeID/relay"
                authority.dispatchScreenSignal(record.plaintext, physicalRoute, { session === authority && isReady }) {
                    sendGateway(authority, it, V2RecordKind.SCREEN_SIGNAL, origin)
                }
                return
            }
            if (record.kind == V2RecordKind.SCREEN_CONTROL) {
                sourceStage = 7
                require(origin.kind != OriginKind.GOOGLE_CONTROL) { "unsupported_operation" }
                val command = record.screenControl ?: V2JSON.parse(record.plaintext)
                authority.dispatchGateway(record.plaintext, authority.owner, { authority.ready },
                    { authority.send(it, V2RecordKind.SCREEN_CONTROL) },
                    { authority.send(it, V2RecordKind.SCREEN_DATA) },
                    internetRoute = authority.paths?.kind in setOf(PathManager.Kind.RELAY_DIRECT, PathManager.Kind.RELAY_WSS), decoded = command)
                return
            }
            require(record.kind != V2RecordKind.SCREEN_DATA) { "unsupported_operation" }
            if (record.kind in listOf(V2RecordKind.BULK, V2RecordKind.TRANSFER_CONTROL)) {
                sourceStage = 8
                val physicalRoute = if (origin.kind == OriginKind.NATIVE) "$routeID/native" else "$routeID/relay"
                RelayBulkRouter.receive(authority, physicalRoute, record, {
                    sendV2Bytes(it, V2RecordKind.BULK, RelaySendPriority.BULK, expectedAuthority = authority)
                }) { value ->
                    sendV2(value, if (value is V2Failure) V2RecordKind.ERROR else V2RecordKind.TRANSFER_CONTROL,
                        expectedAuthority = authority)
                }
                return
            }
            if (record.kind != V2RecordKind.PEER_SIGNAL) return
            if (session !== authority) return
            sourceStage = 9
            val envelope = RelayEnvelopeCodec.decode(record.plaintext)
            require(envelope.kind == RelayMessageKind.PEER_SIGNAL)
            require(peerNegotiated) { "capability_required" }
            val signal = RelayEnvelopeCodec.payload(envelope)
            if (origin.kind != OriginKind.WEB_SOCKET) {
                require(origin.kind == OriginKind.NATIVE && RelayNativeReadySignal.permits(signal.optString("type"),
                    origin.lane, origin.association, nativeReadyNegotiated)) { "invalid" }
            }
            handleSignal(signal)
        } catch (error: Exception) {
            RelayFailureDiagnostics.receive(sourceStage, origin.kind.ordinal, authority.channel.state.ordinal, error)
        }
    }

    private val inboundTiming = RelayDispatchTiming()
    private fun enqueue(size: Int, onFailure: (String) -> Unit = ::failConnection, action: () -> Unit) {
        if (closed.get()) return
        if (inboundBytes.addAndGet(size.toLong()) > MAXIMUM_INBOUND_BYTES) {
            inboundBytes.addAndGet(-size.toLong()); onFailure("inbound_overflow"); return
        }
        val queuedAtNs = System.nanoTime()
        val accepted = inbound.submit {
                val startedAtNs = System.nanoTime()
                try { if (!closed.get()) action() }
                catch (_: Exception) { failConnection("invalid_peer_event") }
                finally {
                    inboundBytes.addAndGet(-size.toLong())
                    inboundTiming.record(RelayDispatchTiming.Kind.INBOUND, queuedAtNs, startedAtNs, System.nanoTime())?.let {
                        runCatching { Log.i("RelayDispatchTiming", it.line()) }
                    }
                }
        }
        if (!accepted) {
            inboundBytes.addAndGet(-size.toLong())
            if (!closed.get()) onFailure("inbound_overflow")
        }
    }

    private fun sendGateway(authority: RelayPhoneSession, bytes: ByteArray, kind: V2RecordKind, origin: FrameOrigin): Boolean =
        if (authority.paths != null) authority.send(bytes, kind)
        else sendRelay(PathManager.Packet(authority, bytes, kind))

    private val reliableVideoLane: Int get() = if (peer?.expiring != true) 3
        else if (V2Capabilities.RELIABLE_VIDEO_LANE in session?.channel?.negotiatedCapabilities.orEmpty()) 1 else 0

    private fun sendNative(packet: PathManager.Packet): Boolean {
        if (!peerReady || closed.get()) return false
        if (packet.video != null || packet.videoEnd) return nativeEgress.offer(packet)
        val deadline = packet.deadline
        if (deadline == null && packet.kind == V2RecordKind.SCREEN_DATA) {
            val sent = sendPeer(reliableVideoLane, packet.bytes.size + 72, ownerLive = { packet.live() && packet.admissionLive() }) {
                packet.session.seal(packet.bytes, packet.kind)
            }
            if (sent) packet.session.takeRekeyNotice()?.let { offerNativeRecord(it, V2RecordKind.REKEY, packet.session) }
            return sent
        }
        if (deadline != null && peer?.expiring == true) {
            val exactPeer = peer
            val epoch = peerSession
            val capacity = nativeCapacity
            var revision = capacity.revision(3)
            val sent = IndependentExpiringSend({ packet.session.ready }, clock = nanoTime,
                pause = { capacity.awaitChange(3, revision, remainingBudget(deadline)) },
                failedTransport = { retireFailedPeer(epoch, exactPeer, packet.session) }, log = ::timing).send(deadline,
                { packet.live() && peer === exactPeer && exactPeer !== failedNativePeer && peerSession == epoch && live(packet.session) },
                { packet.session.seal(packet.bytes, packet.kind) }) {
                    revision = capacity.revision(3)
                    exactPeer?.send(3, it) ?: -1
                } == IndependentExpiryResult.ACCEPTED
            if (sent) packet.session.takeRekeyNotice()?.let { offerNativeRecord(it, V2RecordKind.REKEY, packet.session) }
            return sent
        }
        if (deadline != null) {
            val sent = sendPeer(3, packet.bytes.size + 72, deadline.reliableCompletion(), packet.live) {
                packet.session.seal(packet.bytes, packet.kind)
            }
            if (sent) packet.session.takeRekeyNotice()?.let { offerNativeRecord(it, V2RecordKind.REKEY, packet.session) }
            return sent
        }
        return nativeEgress.offer(packet)
    }
    private val nativeWriter = Executors.newSingleThreadScheduledExecutor { Thread(it, "relay-native-write").apply { isDaemon = true } }
    @Volatile private var nativeCapacity = RelayNativeCapacity()
    private val nativeScheduler = RelayEgressScheduler({ delay, work ->
        val future = nativeWriter.schedule(work, delay, TimeUnit.MILLISECONDS)
        val cancel: () -> Unit = { future.cancel(false); Unit }; cancel
    }) {
        nativeEgress.drain()
        nativeEgress.expiringMediaPending
    }
    @Volatile private var nativeEgress: RelayEgress = createNativeEgress()
    private fun createNativeEgress(): RelayEgress {
        val exactPeer = peer
        val authority = session
        val epoch = peerSession
        fun current() = !closed.get() && exactPeer != null && peer === exactPeer &&
            exactPeer !== failedNativePeer && peerSession == epoch && session === authority && authority != null && !authority.closed
        return RelayEgress({ 0 }, { false }, elapsedRealtime, { nativeScheduler.wake() },
            { retireFailedPeer(epoch, exactPeer, authority) }, mediaClock = nanoTime,
            videoSend = { reserved, seal ->
                if (current()) exactPeer!!.sendVideo(reliableVideoLane, reserved, seal) else -1
            }, preparedSend = { lane, reserved, seal ->
                if (!current()) -1 else exactPeer!!.sendPrepared(lane, reserved, seal).also { if (it == 0) peerUsed = true }
            }, nativeLane = { kind -> when (kind) {
                V2RecordKind.SCREEN_DATA -> reliableVideoLane
                V2RecordKind.BULK -> 1
                else -> 0
            } })
    }
    private fun offerNativeReply(bytes: ByteArray, authority: RelayPhoneSession): Boolean {
        val exactPeer = peer ?: return false
        val epoch = peerSession
        return nativeEgress.offer(bytes, RelaySendPriority.INPUT_CONTROL,
            live = { live(authority) && peer === exactPeer && peerSession == epoch })
    }
    private fun offerNativeRecord(plaintext: ByteArray, kind: V2RecordKind, authority: RelayPhoneSession): Boolean = nativeEgress.offer(
        plaintext, RelaySendPriority.INPUT_CONTROL,
        overhead = 72, live = { live(authority) },
        admitted = { authority.takeRekeyNotice()?.let { offerNativeRecord(it, V2RecordKind.REKEY, authority) } },
        prepare = { bytes, _ -> authority.seal(bytes, kind) })

    private fun remainingBudget(deadline: IndependentAUDeadline): Long =
        ((deadline.completionStartedNs ?: deadline.createdNs) +
            (if (deadline.completionStartedNs == null) deadline.deadlineNs else deadline.completionBudgetNs) - nanoTime()).coerceAtLeast(1)

    private fun sendPeer(lane: Int, reserved: Int, auDeadline: IndependentAUDeadline? = null,
                         ownerLive: () -> Boolean = { true }, makeFrame: () -> ByteArray): Boolean {
        val epoch = peerSession
        val failedPeer = peer
        val failedAuthority = session
        val capacity = nativeCapacity
        fun checkVideoDeadline() {
            if (auDeadline?.expired(nanoTime()) == true) {
                timing("freshness.reliable_timeout decision=retire_owner epoch=$epoch resource=${auDeadline.resource} frame=${auDeadline.frameID}")
                throw IndependentVideoTimeout()
            }
        }
        while (!closed.get() && peerSession == epoch && peer === failedPeer && failedPeer !== failedNativePeer &&
            session === failedAuthority && ownerLive()) {
            if (session?.paths?.current != "$routeID/native") return false
            checkVideoDeadline()
            val revision = capacity.revision(lane)
            val result = failedPeer?.sendPrepared(lane, reserved, makeFrame) ?: -1
            if (result == 0) {
                peerUsed = true
                return true
            }
            if (result != -3) break
            val remaining = auDeadline?.let(::remainingBudget) ?: Long.MAX_VALUE
            try { if (!capacity.awaitChange(lane, revision, remaining)) return false }
            catch (_: InterruptedException) { Thread.currentThread().interrupt(); return false }
        }
        if (!ownerLive()) return false
        retireFailedPeer(epoch, failedPeer, failedAuthority)
        return false
    }

    private fun retireFailedPeer(epoch: String, failedPeer: RelayNativeConnection?, failedAuthority: RelayPhoneSession?) {
        if (failedPeer == null || peer !== failedPeer || peerSession != epoch || session !== failedAuthority) return
        failedNativePeer = failedPeer
        nativeCapacity.close()
        failedAuthority?.paths?.remove("$routeID/native")
        enqueue(0) { if (peer === failedPeer && peerSession == epoch && session === failedAuthority) disablePeer("transport_refused") }
    }

    private val nativeReadyNegotiated: Boolean
        get() = RelayNativeReadySignal.CAPABILITY in session?.channel?.negotiatedCapabilities.orEmpty()
    private fun signal(type: String, first: String = "", second: String = "", association: Int? = null, expiry: Boolean? = null): Boolean {
        val payload = JSONObject().put("format", RelayNativePeer.FORMAT)
            .put("session", peerSession).put("type", type).put("first", first).put("second", second)
        if ((expiry ?: peer?.expiring) == true) payload.put("videoExpiryMs", "100")
        if (peer?.split == true || association != null && association != 0) payload.put("association", if ((association ?: 1) == 2) "video" else "control")
        if (type == "ready" && nativeReadyNegotiated) {
            val authority = session ?: return false
            val envelope = RelayEnvelopeCodec.create(RelayMessageKind.PEER_SIGNAL, payload)
            return offerNativeRecord(RelayEnvelopeCodec.encode(envelope), V2RecordKind.PEER_SIGNAL, authority)
        }
        return send(RelayMessageKind.PEER_SIGNAL, payload)
    }

    private fun handleSignal(value: JSONObject) {
        require(value.optString("format") == RelayNativePeer.FORMAT)
        val epoch = value.optString("session")
        require(epoch.matches(Regex("[0-9a-f-]{36}")))
        val type = value.optString("type")
        val first = value.optString("first")
        val second = value.optString("second")
        val split = value.has("association")
        val expiring = value.has("videoExpiryMs")
        if (expiring) require(split && value.getString("videoExpiryMs") == "100" &&
            session?.channel?.negotiatedCapabilities?.contains(IndependentTransportTrial.EXPIRY_CAPABILITY) == true) { "capability_required" }
        val association = IndependentTransportTrial.association(
            if (split) value.getString("association") else null, split,
            session?.channel?.negotiatedCapabilities?.contains(IndependentTransportTrial.ASSOCIATION_CAPABILITY) == true)
        require(type in setOf("description", "candidate", "ready", "disabled")) { "invalid" }
        if (type == "description") require(second == "offer" && first.toByteArray().size <= 65_536) { "invalid" }
        if (disabledPeerEpoch == epoch) return
        if (type == "description" && second == "offer" && epoch != peerSession) retirePeer()
        if (type == "description" && second == "offer" && !peerAttempt.attempted) {
            peerSession = epoch
            validationRecoverySignal = null
            networkChangeSignal = null
            session?.relayPeerRecoverySignal = null
            peerNetworkID = defaultNetworkID
            if (!defaultNetworkUsable()) {
                validationRecoverySignal = JSONObject().put("format", RelayNativePeer.FORMAT)
                    .put("session", epoch).put("type", "disabled").put("first", "network_change").put("second", "")
                    .also {
                        if (split) it.put("association", "control")
                        if (expiring) it.put("videoExpiryMs", "100")
                    }
                session?.relayPeerRecoverySignal = validationRecoverySignal?.toString()
                disablePeer("network_unvalidated", if (split) 1 else 0, expiring)
                return
            }
            if (!peerAttempt.begin(peerTransportAvailable)) {
                disablePeer("preflight_unavailable", if (split) 1 else 0, expiring)
                return
            }
            peerOpened = 0; remotePeerReady = false; peerUsed = false; failedNativePeer = null
            peerRemoteDescriptions.clear(); peerCandidates.clear()
            require(first.toByteArray().size <= 65_536)
            lateinit var created: RelayNativeConnection
            try {
                created = nativeFactory(split, expiring) { event ->
                    enqueue(event.bytes.size + event.first.length * 3 + event.second.length * 3 + 64) {
                        if (peerSession == epoch && peer === created) handleNative(event)
                    }
                }
                peer = created
                nativeCapacity.close(); nativeCapacity = RelayNativeCapacity()
                nativeEgress.close(); nativeEgress = createNativeEgress()
                if (created.start() != 0) { disablePeer("native_start_failed"); return }
                if (created.description(first, "offer", association) != 0) { disablePeer("native_description_failed"); return }
            } catch (_: RelayNativeSetupFailure) {
                disablePeer("native_allocation_failed", if (split) 1 else 0, expiring); return
            } catch (_: LinkageError) {
                disablePeer("native_link_failed", if (split) 1 else 0, expiring); return
            }
            peerRemoteDescriptions.add(association)
            peerTimeout = peerScheduler.schedule({
                enqueue(0) { if (peerSession == epoch && peer === created && !peerReady) disablePeer("native_setup_timeout") }
            }, 15, TimeUnit.SECONDS)
            return
        }
        if (epoch != peerSession || peer == null) return
        require(peer?.split == split && peer?.expiring == expiring) { "invalid" }
        when (type) {
            "description" -> {
                require(second == "offer" && first.toByteArray().size <= 65_536 && association !in peerRemoteDescriptions) { "invalid" }
                if (peer?.description(first, "offer", association) != 0) { disablePeer("native_description_failed"); return }
                peerRemoteDescriptions.add(association)
                val waiting = peerCandidates.filter { it.third == association }
                peerCandidates.removeAll { it.third == association }
                for ((candidate, mid, role) in waiting) if (peer?.candidate(candidate, mid, role) != 0) { disablePeer("native_candidate_failed"); return }
            }
            "candidate" -> {
                require(first.toByteArray().size <= 4_096 && second.toByteArray().size <= 64)
                if (association in peerRemoteDescriptions) {
                    if (peer?.candidate(first, second, association) != 0) disablePeer("native_candidate_failed")
                } else {
                    peerCandidates.add(Triple(first, second, association))
                }
            }
            "ready" -> { require(association != 2) { "invalid" }; remotePeerReady = true; becameReady() }
            "disabled" -> { require(association != 2) { "invalid" }; retirePeer() }
            else -> error("Invalid peer signal")
        }
    }

    private fun handleNative(event: RelayNativePeer.Event) {
        when (event.kind) {
            1 -> signal("description", event.first, event.second, event.association)
            2 -> signal("candidate", event.first, event.second, event.association)
            3 -> if (event.value >= 3) disablePeer("native_route_failed")
            4 -> if (event.lane in 0..3) {
                val previous = peerOpened
                peerOpened = peerOpened or (1 shl event.lane)
                if (peerOpened == 15 && previous != 15 && !signal("ready")) { disablePeer("native_ready_failed"); return }
                becameReady()
            }
            5 -> acceptEncrypted(event.bytes, FrameOrigin(OriginKind.NATIVE, association = event.association, lane = event.lane))
            6, 7 -> disablePeer("native_route_failed")
            8 -> {
                nativeCapacity.signal(event.lane)
                if (nativeEgress.pending) nativeScheduler.wake()
            }
        }
    }

    private fun disablePeer(reason: String, association: Int? = null, expiry: Boolean? = null) {
        if (disabledPeerEpoch != peerSession) {
            disabledPeerEpoch = peerSession
            timing("peer.disabled reason=$reason decision=relay_fallback epoch=$peerSession")
            signal("disabled", reason, association = association, expiry = expiry)
        }
        retirePeer()
    }

    private fun becameReady() {
        if (!peerReady) return
        peerTimeout?.cancel(false)
        val exactPeer = peer
        if (exactPeer != null && peerMetricsTask == null) {
            val epoch = peerSession
            val metricsLog = RelayNativeMetricsLogState()
            peerMetricsTask = peerScheduler.scheduleWithFixedDelay({ enqueue(0) {
                if (closed.get() || peer !== exactPeer || peerSession != epoch || !peerReady) return@enqueue
                val process = exactPeer.sctpProcessMetrics()
                if (process?.size == 7 && process[0] == 1L && metricsLog.processChanged(process)) {
                    Log.i("AndroidRelayRTC", "sctp.process.metrics t3DataTimeoutsTotal=${process[1]} retransmittedDataChunksTotal=${process[2]} " +
                        "fastRetransmittedDataChunksTotal=${process[3]} defaultMinRtoMs=${process[4]} defaultInitialRtoMs=${process[5]} sampledNativeNs=${process[6]} counterBits=32")
                }
                for (lane in intArrayOf(0, 3)) {
                    val send = exactPeer.sendMetrics(lane)
                    val receive = exactPeer.receiveMetrics(lane)
                    if (send?.size != 16 || send[0] != 1L || receive?.size != 4 || receive[0] != 1L) continue
                    if (!metricsLog.laneChanged(lane, send, receive)) continue
                    Log.i("AndroidRelayRTC", "peer.metrics.lane=$lane accepted=${send[1]} immediate=${send[2]} buffered=${send[3]} queueFull=${send[4]} unavailable=${send[5]} " +
                        "sendStartedNativeNs=${send[6]} sendCompletedNativeNs=${send[7]} lastSize=${send[8]} mutexWaitUs=${send[9] / 1000} mutexWaitLifetimeMaxUs=${send[10] / 1000} " +
                        "librarySendUs=${send[11] / 1000} librarySendLifetimeMaxUs=${send[12] / 1000} bufferedBefore=${send[13]} bufferedAfter=${send[14]} lastResult=${send[15]} " +
                        "receiveCallbacks=${receive[1]} receiveBytes=${receive[2]} lastReceiveNativeNs=${receive[3]}")
                }
            } }, 5, 5, TimeUnit.SECONDS)
        }
        val authority = session
        if (exactPeer != null && authority != null && nativeRegistered !== exactPeer) {
            nativeRegistered = exactPeer
            authority.paths?.add("$routeID/native", PathManager.Kind.RELAY_DIRECT, ::sendNative,
                close = { disablePeer("heartbeat_timeout") },
                wakeSenders = { nativeCapacity.signalAll(); nativeEgress.wakeSenders(); nativeScheduler.wake() })
            authority.paths?.received("$routeID/native", authority)
        }
        observeIndependentAdmission {
            val videoStats = peer?.videoStatistics()
            if (videoStats != null) Log.i("AndroidRelayRTC", "peer.videoAssociation.ready.udp=${videoStats.getOrNull(3)}.localType=${videoStats.getOrNull(1)}.remoteType=${videoStats.getOrNull(2)}")
            val stats = peer?.statistics()
            Log.i("AndroidRelayRTC", "peer.ready.udp=${stats?.get(3)}.localType=${stats?.get(1)}.remoteType=${stats?.get(2)}")
        }
    }

    private var nativeRegistered: RelayNativeConnection? = null
    private fun retirePeer() {
        peerMetricsTask?.cancel(false); peerMetricsTask = null
        val previous = peer; peer = null; nativeRegistered = null
        nativeCapacity.close()
        session?.paths?.remove("$routeID/native")
        nativeEgress.close()
        peerTimeout?.cancel(false)
        if (previous != null) RelayPeerCleanup.execute { previous.close() }
        peerAttempt = RelayPeerAttemptGate()
        peerOpened = 0; remotePeerReady = false; peerUsed = false
    }

    private fun failConnection(reason: String) {
        if (closed.get() || !failureReported.compareAndSet(false, true)) return
        if (isOpen) serverURL = socketServerURL
        isOpen = false
        listener.onDisconnected(this, reason)
        close()
    }
    internal fun fail(reason: String) = failConnection(reason)

    @Synchronized internal fun signalingFailed(reason: String, keepSocket: Boolean = false, notify: Boolean = true): Boolean {
        if (closed.get()) return false
        retireControlSocket()
        session?.paths?.remove("$routeID/relay")
        if (keepSocket) { controlSocketAttempted = false; return peerReady }
        val previous = socket
        socket = null; isOpen = false
        if (previous != null) serverURL = socketServerURL
        presenceTask?.cancel(false); egress.close()
        bootstrapRetry?.cancel(false); bootstrapCandidate?.let(::discardCandidate)
        if (previous != null) retireSocket(previous)
        if (notify) listener.onDisconnected(this, reason)
        val retained = session?.ready == true
        if (!retained) close(reason)
        return retained
    }
    private var validationRecoverySignal: JSONObject? = null
    @Synchronized internal fun defaultNetworkChanged(network: Long?, validated: Boolean = true,
        localRoute: Boolean = false) {
        val wasEligible = defaultNetworkUsable()
        defaultNetworkID = network
        defaultNetworkValidated = validated
        defaultNetworkLocal = network != null && localRoute
        if (peer != null && (network == null || peerNetworkID != network)) {
            networkChanged(retireSignaling = false)
        }
        session?.paths?.probeNow()
        if (defaultNetworkUsable() && network != null) (validationRecoverySignal ?: networkChangeSignal?.takeIf { !wasEligible })?.let {
            validationRecoverySignal = null
            networkChangeSignal = it
            session?.relayPeerRecoverySignal = it.toString()
            send(RelayMessageKind.PEER_SIGNAL, it)
        }
    }
    private fun defaultNetworkUsable(): Boolean = defaultNetworkValidated || defaultNetworkLocal ||
        defaultNetworkID?.let(::hasAuthenticatedSignaling) == true
    internal fun hasAuthenticatedSignaling(network: Long): Boolean =
        isOpen && networkID == network && session?.paths?.isLive("$routeID/relay") == true
    @Synchronized internal fun hasSignalingOnNetwork(network: Long?): Boolean = !closed.get() &&
        ((isOpen && networkID == network) || (pendingSocket != null && pendingNetworkID == network))
    @Synchronized internal fun networkLost(network: Long) {
        if (peerNetworkID == network) networkChanged(retireSignaling = false)
        if (pendingSocket != null && pendingNetworkID == network) {
            pendingSocket?.let(::retireSocket); pendingSocket = null
        }
        if (networkID == network) signalingFailed("network_lost", notify = false)
    }
    @Synchronized internal fun networkChanged(retireSignaling: Boolean = true): Boolean {
        if (closed.get() || session?.ready != true) return false
        if (peer != null) networkChangeSignal = JSONObject().put("format", RelayNativePeer.FORMAT)
            .put("session", peerSession).put("type", "disabled").put("first", "network_change").put("second", "")
            .also {
                if (peer?.split == true) it.put("association", "control")
                if (peer?.expiring == true) it.put("videoExpiryMs", "100")
            }
        session?.relayPeerRecoverySignal = (validationRecoverySignal ?: networkChangeSignal)?.toString()
        disablePeer("network_change")
        if (retireSignaling) signalingFailed("network_change", notify = false)
        return true
    }
    internal fun checkSignalingDeadline() { session?.paths?.tick() }
    private fun probeSignaling() {
        val authority = session ?: return
        registerPaths(authority)
        egress.offer(PathManager.Packet(authority, V2JSON.encode(V2Ping(sequence = (heartbeatSequence++).toString())), V2RecordKind.PING))
    }
    private fun signalingRestored() {
        probeSignaling()
        repeatNetworkRecoveryHint()
    }
    private fun repeatNetworkRecoveryHint() {
        if (!defaultNetworkUsable()) return
        validationRecoverySignal?.let { validationRecoverySignal = null; networkChangeSignal = it }
        networkChangeSignal?.let { send(RelayMessageKind.PEER_SIGNAL, it) }
    }

    override fun onMessage(webSocket: WebSocket, text: String) {
        if (socket !== webSocket) return
        if (configuration.relayProtocolVersion != 2) { failConnection("relay_control_unsupported"); return }
        val bytes = text.toByteArray(Charsets.UTF_8)
        enqueue(bytes.size) {
            if (socket !== webSocket) return@enqueue
            val previous = presence.peer
            val wasReady = presence.ready
            presence.receive(bytes)?.let {
                if (!webSocket.send(String(it, Charsets.UTF_8))) {
                    signalingFailed("relay_keepalive_send")
                    return@enqueue
                }
            }
            schedulePresence()
            if (presence.ready && (!wasReady || previous != presence.peer)) {
                listener.onPresence(this, peerPresent)
                if (!peerPresent) {
                    signalingFailed("peer_absent", keepSocket = true)
                } else if (session?.ready == true) {
                    signalingRestored()
                } else beginSession()
            }
        }
    }

    @Synchronized override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
        if (socket !== webSocket) return
        webSocket.close(code, reason)
        signalingFailed("socket_closed")
    }

    @Synchronized override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
        if (socket !== webSocket) return
        signalingFailed("socket_closed")
    }

    @Synchronized override fun onFailure(webSocket: WebSocket, throwable: Throwable, response: Response?) {
        val candidate = pendingSocket === webSocket
        if (!candidate && socket !== webSocket) return
        val failedNetwork = if (candidate) pendingNetworkID else networkID
        serverURL = if (candidate && !isOpen) pendingServerURL else socketServerURL
        if (candidate) pendingSocket = null
        retryAfterSeconds = response?.header("Retry-After")?.toLongOrNull()?.coerceIn(0, 1800) ?: 0
        if (candidate && (isOpen || peerReady)) {
            retireSocket(webSocket)
            listener.onDialFailed(this, failedNetwork, beforeOpen = true)
            if (!isOpen) listener.onDisconnected(this, "network_failure")
            return
        }
        if (candidate && configuration.fallbackServerURL != null &&
            (throwable is RelayWebSocketSizeException || response?.code in listOf(401, 403, 404))) {
            listener.onDialFailed(this, failedNetwork, beforeOpen = true)
        }
        when {
            throwable is RelayWebSocketSizeException -> failConnection("frame_overflow")
            response?.code in listOf(401, 403) -> failConnection("relay_http_authentication")
            response?.code == 404 -> failConnection("relay_not_found")
            else -> {
                listener.onDialFailed(this, failedNetwork, beforeOpen = candidate)
                if (!candidate || !isOpen) signalingFailed("network_failure")
            }
        }
    }

    companion object {
        private val splitControlKinds = setOf(V2RecordKind.SCREEN_CONTROL, V2RecordKind.SCREEN_SIGNAL,
            V2RecordKind.MAC_CONTROL_REQUEST, V2RecordKind.MAC_CONTROL_REPLY)
        private val controlSocketKinds = splitControlKinds + setOf(V2RecordKind.PING, V2RecordKind.PONG,
            V2RecordKind.REKEY, V2RecordKind.CLOSE, V2RecordKind.ERROR)
        private val httpClient = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .pingInterval(0, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .build()
        private const val MAXIMUM_FRAME_BYTES = 737_336
        private const val MAXIMUM_INBOUND_BYTES = 8 * 1_024 * 1_024
        internal const val SIGNALING_GRACE_MS = 20_000L
        private val peerScheduler = Executors.newSingleThreadScheduledExecutor()
    }
}
