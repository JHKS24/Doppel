package local.androidrelay.companion.bridge

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import local.androidrelay.companion.product.*
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.protocol.RelayMessageKind
import local.androidrelay.companion.relay.*
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlPolicy
import org.json.JSONObject
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal class NativeLANSessionEndpointFactory(private val context: Context,
    private val configuration: (String) -> RelayConfiguration?, private val api: ProductAPI = ProductAPI(context.applicationContext)) : NativeLANEndpointFactory {
    override fun create(route: String, send: (ByteArray) -> Boolean, live: () -> Boolean,
        handshakeCompleted: () -> Unit): NativeLANFrameEndpoint = createFlowControlled(route, send, live, handshakeCompleted, { 0 })
    override fun createFlowControlled(route: String, send: (ByteArray) -> Boolean, live: () -> Boolean,
        handshakeCompleted: () -> Unit, buffered: () -> Long): NativeLANFrameEndpoint {
        return createWritable(route, send, live, handshakeCompleted, buffered) { true }
    }
    override fun createWritable(route: String, send: (ByteArray) -> Boolean, live: () -> Boolean,
        handshakeCompleted: () -> Unit, buffered: () -> Long, canAdmit: (Int) -> Boolean): NativeLANFrameEndpoint {
        val scheduler = Handler(Looper.getMainLooper())
        return NativeLANPairingEndpoint(create = { pairingID ->
            val config = checkNotNull(configuration(pairingID)) { "unavailable" }
            if (!ProductSettings(context).connected) createHeld(config, send, handshakeCompleted)
            else createBound(config, route, send, live, handshakeCompleted, buffered, canAdmit)
        }, pairingForRecord = RelayPhoneSessions::pairingForRecord,
            legacyPairingID = { RelayConfigurationStore.enabledConfigurations(context).singleOrNull()?.pairingID },
            schedule = { scheduler.postDelayed(it, 300) }, cancel = { scheduler.removeCallbacks(it) })
    }
    private fun createHeld(config: RelayConfiguration, send: (ByteArray) -> Boolean,
        handshakeCompleted: () -> Unit): NativeLANFrameEndpoint {
        val canResume = ProductSettings(context).allowMacResume
        val capabilities = RemoteResumeEndpoint.capabilities(canResume)
        val channel = RelaySecureChannel(V2Role.PHONE, java.util.Base64.getUrlDecoder().decode(config.encryptionKey),
            config.pairingID, RelayObservations.publisher.sourceEpoch, capabilities.sorted(),
            config.minimumPeerProtocol, V2Transport.LOCAL,
            { RelayConfigurationStore.persistMinimumProtocol(context, config.pairingID, it, config) }, SystemClock::elapsedRealtimeNanos)
        return NativeLANHoldEndpoint(RemoteResumeEndpoint(channel) { PhoneMacResume.request(context, config) }, send,
            pairingValid = { RelayConfigurationStore.enabledConfigurations(context).any {
                it.pairingID == config.pairingID && it.encryptionKey == config.encryptionKey
            } }, connected = { ProductSettings(context).connected },
            execute = { RelayExecution.inbound.execute(it) }, handshakeCompleted = handshakeCompleted,
            pairingID = config.pairingID, allowResume = canResume)
    }
    internal fun createBound(config: RelayConfiguration, route: String, send: (ByteArray) -> Boolean,
        live: () -> Boolean, handshakeCompleted: () -> Unit, buffered: () -> Long,
        canAdmit: (Int) -> Boolean): NativeLANFrameEndpoint {
        var session = RelayPhoneSessions.acquire(context, config, route, V2Transport.LOCAL, api)
        val stopped = AtomicBoolean(); val scheduled = AtomicBoolean()
        val worker = ScheduledThreadPoolExecutor(1) { Thread(it, "native-lan-events").apply { isDaemon = true } }.apply { removeOnCancelPolicy = true }
        var removeClose: (() -> Unit)? = null
        var closeCandidate: (() -> Unit)? = null
        lateinit var egress: RelayEgress
        var signal: (() -> Unit)? = null
        var diagnosticListener: (() -> Unit)? = null
        var callListener: ((V2Event) -> Unit)? = null
        val token = "native/" + route
        val inbound = NativeLANInboundQueue(RelayExecution.inbound)
        val writer = java.util.concurrent.Executors.newSingleThreadExecutor { Thread(it, "native-lan-write").apply { isDaemon = true } }
        fun eligible() = !stopped.get() && live() && session.applicationReady && RelayPhoneSessions.isCurrent(session)
        fun active() = eligible() && session.paths?.isCurrent(route) == true
        fun stop(reason: NativeLANFailure? = NativeLANFailure.FACTORY_STOP) {
            if (!stopped.compareAndSet(false, true)) return
            reason?.let(RelayFailureDiagnostics::nativeLAN)
            signal?.let(ProductSignals::removeListener); callListener?.let(ProductSignals::removeCallListener)
            diagnosticListener?.let(RelayFailureDiagnostics::removeNativeListener)
            removeClose?.invoke(); removeClose = null; inbound.close(); writer.shutdownNow(); worker.shutdownNow()
            session.physicalRouteClosed(route)
            egress.close(); closeCandidate?.invoke()
            if (!session.ready && !session.closed) session.close()
        }
        fun wake() {
            if (stopped.get() || !scheduled.compareAndSet(false, true)) return
            try { writer.execute {
                scheduled.set(false); if (!stopped.get()) egress.drain()
            } } catch (_: java.util.concurrent.RejectedExecutionException) { stop() }
        }
        fun admit(frame: ByteArray): Boolean {
            if (!live() || stopped.get() || !send(frame)) return false
            return session.rekeyNotice()?.let(send) ?: true
        }
        egress = RelayEgress(buffered, ::admit, SystemClock::elapsedRealtime, ::wake, { reason ->
            RelayFailureDiagnostics.nativeLAN(when (reason) {
                "egress_timeout" -> NativeLANFailure.EGRESS_TIMEOUT
                "egress_overflow" -> NativeLANFailure.EGRESS_OVERFLOW
                else -> NativeLANFailure.EGRESS_ENCODING_OR_ADMISSION
            })
            stop(null)
        },
            physicalAdmission = { size ->
                NativeLANPhysicalAdmission.withRawReserve(size, canAdmit)
            }, mediaTimeout = { RelayFailureDiagnostics.nativeLAN(NativeLANFailure.MEDIA_CAPACITY_TIMEOUT) })
        session.paths?.add(route, PathManager.Kind.LAN,
            send = {
                val admitted = !stopped.get() && live() && egress.offer(it)
                if (!admitted && (stopped.get() || !live() || egress.isClosed)) session.physicalRouteClosed(route)
                admitted
            }, close = { stop() }, wakeSenders = egress::wakeSenders)
        fun bytes(value: ByteArray, kind: V2RecordKind, priority: RelaySendPriority, admitted: (() -> Unit)? = null): Boolean =
            session.send(value, kind, priority, if (priority == RelaySendPriority.SNAPSHOT) "status" else null)
        fun flushDiagnostics() {
            RelayFailureDiagnostics.flushNative(active(), session.channel.negotiatedCapabilities) { value ->
                active() && bytes(V2JSON.encode(value), V2RecordKind.DIAGNOSTIC, RelaySendPriority.REPLY)
            }
        }
        fun status() {
            if (!active()) return
            val observation = RelayObservations.begin(V2Domain.DEVICE)
            val value = api.platform.readStatus(false, includeBluetooth = "bluetoothAudioV2" !in session.channel.negotiatedCapabilities)
            api.augmentStatusV2(value, session.channel.negotiatedCapabilities.toSet())
            api.augmentHelperStatusV2(value, config.pairingID, ::active)
            val snapshot = RelayObservations.snapshot(observation, local.androidrelay.companion.product.ProductJSON.objectValue(value))
            if (active()) bytes(V2JSON.encode(snapshot), V2RecordKind.SNAPSHOT, RelaySendPriority.SNAPSHOT)
            flushDiagnostics()
        }
        fun wire(value: V2Wire, kind: V2RecordKind): Boolean = session.send(value, kind)
        val dirty = AtomicBoolean()
        signal = {
            if (active() && dirty.compareAndSet(false, true)) {
                try { worker.schedule({ dirty.set(false); runCatching { status() } }, 200, TimeUnit.MILLISECONDS) }
                catch (_: java.util.concurrent.RejectedExecutionException) { dirty.set(false) }
            }
        }
        callListener = { event -> if (active() && "sequencedSnapshots" in session.channel.negotiatedCapabilities && ProductSettings(context).allows("calls")) {
            session.queues.event {
                if (active()) bytes(V2JSON.encode(event.forCapabilities(session.channel.negotiatedCapabilities).copy(
                    observation = RelayObservations.publisher.delivery(event.observation, SystemClock.elapsedRealtime(), false))), V2RecordKind.EVENT, RelaySendPriority.EVENT)
                flushDiagnostics()
            }
        } }
        diagnosticListener = { if (active()) worker.execute { flushDiagnostics() } }
        RelayFailureDiagnostics.addNativeListener(checkNotNull(diagnosticListener))
        ProductSignals.addListener(checkNotNull(signal)); ProductSignals.addCallListener(checkNotNull(callListener))
        fun bindClose() {
            removeClose?.invoke(); removeClose = null
            val owner = session
            val remove = owner.onClose {
                if (session === owner && owner.reason !in setOf("session_replaced", "session_recovery", "rekey_required")) stop(NativeLANFailure.AUTHORITY_CLOSED)
            }
            if (stopped.get()) remove() else removeClose = remove
        }
        fun registerClose(close: () -> Unit) {
            closeCandidate = close
            if (stopped.get()) { close(); return }
            bindClose()
        }
        val endpoint = RelaySecureLocalEndpoint(session, route, { live() && !stopped.get() },
            { egress.offer(it, RelaySendPriority.INPUT_CONTROL) }, ::wire, { if (active() && RelayPhoneSessions.isPrimary(session)) ProductRuntime.markMacSeen() }, {
                local.androidrelay.companion.product.AccessibilityUpdateRecovery.macArrived()
                handshakeCompleted()
            },
            bound = {
                if (session !== it) { session = it; if (closeCandidate != null) bindClose() }
            }, candidateFactory = { RelayPhoneSessions.candidate(context, checkNotNull(configuration(config.pairingID)) { "unavailable" }, RelayPhoneSessions.ownerID(), V2Transport.LOCAL) })
        return object : NativeLANFrameEndpoint {
            override fun authenticationDeadline(deadlineNanos: Long) = endpoint.authenticationDeadline(deadlineNanos)
            override fun start() { if (!inbound.submit { runCatching { endpoint.start() }.onFailure { stop() } }) stop() }
            override fun accept(frame: ByteArray) { if (!inbound.submitWaiting(frame.size) { runCatching { endpoint.accept(frame) }.onFailure { stop() } }) stop() }
            override fun writable() {
                if (!stopped.get() && live()) { wake() }
            }
            override fun sharingChanged(connected: Boolean, allowResume: Boolean) { if (!connected) stop(null) }
            override fun onAuthorityClosed(closeCandidate: () -> Unit) {
                val close = closeCandidate
                registerClose(close)
            }
            override fun transportClosed() { stop(null); egress.close() }
        }
    }
}
