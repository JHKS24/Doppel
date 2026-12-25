package local.androidrelay.companion.bridge

import local.androidrelay.companion.relay.*
import local.androidrelay.companion.protocolv2.*

internal class RelaySecureLocalEndpoint(@Volatile private var session: RelayPhoneSession, private val route: String,
    private val live: () -> Boolean, private val raw: (ByteArray) -> Boolean,
    private val send: (V2Wire, V2RecordKind) -> Boolean, private val authenticated: () -> Unit,
    private val ready: () -> Unit = {}, private val bulk: (ByteArray) -> Boolean = { false },
    private val media: (ByteArray) -> Boolean = { false },
    private val controlReply: (V2OpenedRecord) -> Unit = {},
    private val screenSignal: (ByteArray) -> Boolean = { raw(session.seal(it, V2RecordKind.SCREEN_SIGNAL)) },
    private val bound: (RelayPhoneSession) -> Unit = {},
    private val candidateFactory: (() -> RelayPhoneSession)? = null) {
    private var deadline: Long? = null
    fun authenticationDeadline(deadlineNanos: Long) {
        deadline = deadline?.let { minOf(it, deadlineNanos) } ?: deadlineNanos
        if (!socketAuthenticated) candidate.channel.limitHandshakeDeadline(checkNotNull(deadline))
    }
    private var candidate = session
    private var socketAuthenticated = false
    fun start() {
        session.start(session.owner).forEach { check(raw(it)) { "egress_rejected" } }
    }
    fun accept(frame: ByteArray) {
        var stage = 1
        var recordKind = -1
        try {
            check(live()) { "handshake_required" }
            if (frame.take(4) == listOf<Byte>(65, 82, 72, 50) && candidateFactory != null) {
                val replacementDeadline = candidate.channel.replacementHelloDeadline(frame)
                val hello = runCatching { V2JSON.decode("Hello", V2HandshakeFrame.payload(frame)) as V2Hello }.getOrNull()
                if (hello != null && (replacementDeadline != null || candidate.closed || candidate.ready || candidate.channel.authenticatedPeerHello != null) && !candidate.channel.matchesPeerHello(hello.nonce)) {
                    if (!candidate.ready) candidate.fail("session_replaced")
                    candidate = candidateFactory.invoke()
                    replacementDeadline?.let(candidate.channel::limitHandshakeDeadline)
                    if (!socketAuthenticated) deadline?.let(candidate.channel::limitHandshakeDeadline)
                    if (!candidate.start(candidate.owner).all(raw)) { candidate.fail("egress_rejected"); error("egress_rejected") }
                }
            }
            val resolved = if (session.paths != null) RelayPhoneSessions.forFrame(frame, candidate) ?: return else session
            session = resolved
            bound(resolved)
            val wasReady = session.ready
            stage = 2
            val result = session.receive(frame, route)
            recordKind = result.record?.kind?.code ?: -1
            stage = 3
            result.outbound.forEach { check(raw(it)) { "egress_rejected" } }
            session.rekeyNotice()?.let { check(raw(it)) { "egress_rejected" } }
            stage = 4
            if (session.ready && (!wasReady || result.record != null)) {
                authenticated()
                if (!socketAuthenticated) { socketAuthenticated = true; ready() }
            }
            val record = result.record ?: return
            val owner = session
            owner.inbound.submit(RelayLane.record(record.kind)) { if (owner.ready) handle(owner, record) }
        } catch (error: Exception) {
            runCatching { android.util.Log.w("RelayRecovery", "local.endpoint.failed.stage=$stage.kind=$recordKind.code=${failureCode(error)}") }
            if (stage < 4) throw error
        }
    }
    private fun handle(session: RelayPhoneSession, record: V2OpenedRecord) {
        var stage = 4
        val recordKind = record.kind.code
        try {
            if ("reverseScreenV1" in session.channel.negotiatedCapabilities && session.reverseScreen?.receive(session, session.owner, record) == true) return
            if (record.kind == V2RecordKind.MAC_CONTROL_REPLY) {
                check(session.applicationReady) { "handshake_required" }
                if (session.paths != null) {
                    val envelope = MacControlV2Adapter.envelope(record.plaintext, record.kind)
                    local.androidrelay.companion.maccontrol.MacControlClient.receive(session.owner, envelope.replyTo, RelayEnvelopeCodec.payload(envelope))
                } else controlReply(record)
                return
            }
            if (record.kind in listOf(V2RecordKind.SCREEN_SIGNAL, V2RecordKind.SCREEN_CONTROL, V2RecordKind.BULK, V2RecordKind.TRANSFER_CONTROL))
                check(session.applicationReady) { "handshake_required" }
            if (record.kind == V2RecordKind.SCREEN_SIGNAL) {
                stage = 8
                session.dispatchScreenSignal(record.plaintext, session.owner, { session.ready }) {
                    if (session.paths != null) session.send(it, V2RecordKind.SCREEN_SIGNAL) else screenSignal(it)
                }
                return
            }
            if (record.kind == V2RecordKind.SCREEN_CONTROL) {
                stage = 5
                session.dispatchGateway(record.plaintext, session.owner, { session.ready },
                    { if (session.paths != null) session.send(it, V2RecordKind.SCREEN_CONTROL) else send(it, V2RecordKind.SCREEN_CONTROL) },
                    { if (session.paths != null) session.send(it, V2RecordKind.SCREEN_DATA) else media(it) },
                    internetRoute = session.paths?.kind in setOf(PathManager.Kind.RELAY_DIRECT, PathManager.Kind.RELAY_WSS),
                    decoded = record.screenControl)
                return
            }
            stage = 6
            require(record.kind != V2RecordKind.SCREEN_DATA) { "unsupported_operation" }
            when (val message = record.message) {
                is V2ProductRequest -> session.dispatchOnRoute(message, { session.ready }, local.androidrelay.companion.product.ContentReadCost.LOCAL, route) {
                    if (session.paths != null) session.send(it, V2RecordKind.PRODUCT_REPLY) else send(it, V2RecordKind.PRODUCT_REPLY)
                }
                else -> if (record.kind in listOf(V2RecordKind.BULK, V2RecordKind.TRANSFER_CONTROL)) {
                    stage = 7
                    RelayBulkRouter.receive(session, route, record,
                        { if (session.paths != null) session.send(it, V2RecordKind.BULK) else bulk(it) }) {
                        val kind = if (it is V2Failure) V2RecordKind.ERROR else V2RecordKind.TRANSFER_CONTROL
                        if (session.paths != null) session.send(it, kind) else send(it, kind)
                    }
                }
            }
        } catch (error: Exception) {
            runCatching { android.util.Log.w("RelayRecovery", "local.endpoint.failed.stage=$stage.kind=$recordKind.code=${failureCode(error)}") }
            if (stage < 4) throw error
        }
    }
    companion object {
        private val localFailureCodes = setOf("closed", "egress_rejected", "record_magic", "record_direction",
            "record_session", "record_reserved", "record_channel", "record_length")
        internal fun failureCode(error: Exception): String =
            V2ErrorCode.entries.firstOrNull { it.wire == error.message }?.wire
                ?: error.message?.takeIf { it in localFailureCodes } ?: error.javaClass.simpleName
    }
}
