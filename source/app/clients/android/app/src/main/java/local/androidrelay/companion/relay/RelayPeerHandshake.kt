package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind

internal class RelayPeerAttemptGate {
    var attempted: Boolean = false
        private set

    fun begin(available: Boolean): Boolean {
        if (!available || attempted) return false
        attempted = true
        return true
    }
}

class RelaySecureChannel(
    private val role: V2Role,
    psk: ByteArray,
    private val pairingID: String,
    private val sourceEpoch: String,
    capabilities: List<String> = listOf(V2Capabilities.SECURE),
    minimumPeerProtocol: Int,
    val route: V2Transport,
    private val persistMinimumPeerProtocol: (Int) -> Unit,
    private val monotonicNanos: () -> Long,
    private val legacyNowEpochMilliseconds: () -> Long = System::currentTimeMillis,
) : AutoCloseable {
    private val psk = psk.copyOf()
    private val capabilities = capabilities.toList()
    private val capabilityOffer = V2CapabilityOffer(capabilities)
    private var minimumPeerProtocol = minimumPeerProtocol
    @Volatile private var currentState = RelaySecureChannelState.UNCLASSIFIED
    private var localHello: V2Hello? = null
    private var peerHello: V2Hello? = null
    private var selected = emptyList<String>()
    private var session: V2SecureSession? = null
    private var cipher: RelayFrameCipher? = null
    private var started: Long? = null
    private var admissionDeadline: Long? = null
    @Synchronized fun limitHandshakeDeadline(deadlineNanos: Long) {
        if (currentState == RelaySecureChannelState.UNCLASSIFIED || currentState == RelaySecureChannelState.HANDSHAKING)
            admissionDeadline = admissionDeadline?.let { minOf(it, deadlineNanos) } ?: deadlineNanos
    }
    private fun handshakeDeadline(): Long = minOf(
        checkNotNull(started) + V2SecureSession.HANDSHAKE_TIMEOUT_NANOS, admissionDeadline ?: Long.MAX_VALUE)
    private var drainingSince: Long? = null
    private var peerVerified = false
    private val legacyReplay = RelayReplayWindow()
    private var legacyTunnelEnabled = false
    private var initiatedRelay = false

    init {
        require(psk.size == 32 && minimumPeerProtocol in 1..2)
        V2Hello(role = role, pairingID = pairingID, versions = V2VersionRange(2, 2),
            capabilities = capabilityOffer.base, nonce = "0".repeat(64), sourceEpoch = sourceEpoch,
            extendedCapabilities = capabilityOffer.extended).validate()
        require(V2Capabilities.SECURE in capabilities) { "capability_required" }
    }
    val state get() = currentState
    @get:Synchronized val minimumProtocol get() = minimumPeerProtocol
    @get:Synchronized val negotiatedCapabilities get() = if (peerVerified) selected.toList() else emptyList()
    @get:Synchronized val authenticatedPeerHello get() = if (currentState == RelaySecureChannelState.ESTABLISHED) peerHello else null
    @get:Synchronized val authenticatedSessionID get() = if (currentState == RelaySecureChannelState.ESTABLISHED) session?.sessionID else null
    internal data class Authentication(val sessionID: String, val capabilities: List<String>)
    @Synchronized internal fun authentication(): Authentication? =
        if (currentState == RelaySecureChannelState.ESTABLISHED && peerVerified)
            session?.sessionID?.let { Authentication(it, selected.toList()) } else null
    internal fun canSend(kind: V2RecordKind): Boolean = currentState == RelaySecureChannelState.ESTABLISHED ||
        currentState == RelaySecureChannelState.DRAINING && kind in DRAIN_RECORDS
    @get:Synchronized val needsRekey get() = currentState == RelaySecureChannelState.DRAINING || (session?.needsRekey ?: false)

    @get:Synchronized val handshakeRemainingNanos: Long? get() =
        if (currentState == RelaySecureChannelState.HANDSHAKING)
            started?.let { (handshakeDeadline() - monotonicNanos()).coerceAtLeast(0) }
        else null

    @Synchronized fun start(initiatingRelay: Boolean = false): List<ByteArray> {
        check(currentState == RelaySecureChannelState.UNCLASSIFIED) { "handshake_required" }
        if (role == V2Role.MAC && !initiatingRelay) return emptyList()
        if (initiatingRelay) {
            check(role == V2Role.MAC && route == V2Transport.RELAY && minimumPeerProtocol == 2 &&
                V2Capabilities.RELAY_REBOOTSTRAP in capabilities) { "handshake_required" }
            initiatedRelay = true
        }
        started = monotonicNanos(); currentState = RelaySecureChannelState.HANDSHAKING
        val hello = makeHello(); localHello = hello
        return listOf(V2HandshakeFrame.encode(hello))
    }
    @Synchronized fun retryInitialHello(): ByteArray? {
        checkDeadline()
        return if (currentState == RelaySecureChannelState.HANDSHAKING && peerHello == null)
            localHello?.let(V2HandshakeFrame::encode) else null
    }
    @Synchronized fun matchesPeerHello(nonce: String): Boolean = peerHello?.nonce == nonce
    @Synchronized internal fun replacementHelloDeadline(frame: ByteArray): Long? {
        if (currentState != RelaySecureChannelState.HANDSHAKING || peerHello == null) return null
        val hello = runCatching { V2JSON.decode("Hello", V2HandshakeFrame.payload(frame)) as V2Hello }.getOrNull() ?: return null
        if (hello.role == role || hello.pairingID != pairingID || hello.nonce == peerHello?.nonce ||
            hello.versions.min > 2 || hello.versions.max < 2 || V2Capabilities.SECURE !in hello.capabilities) return null
        checkDeadline()
        return handshakeDeadline()
    }
    @Synchronized fun matchesRecord(frame: ByteArray): Boolean = session?.sessionID?.let { id ->
        frame.size >= 56 && frame.take(5) == listOf<Byte>(65,82,86,50,2) &&
            V2Bytes.hex(frame.copyOfRange(8,24)) == id
    } == true
    private fun makeHello() = V2Hello(role = role, pairingID = pairingID, versions = V2VersionRange(2, 2),
        capabilities = capabilityOffer.base, nonce = V2Bytes.hex(V2KeySchedule.freshNonce()), sourceEpoch = sourceEpoch,
        extendedCapabilities = capabilityOffer.extended)
    private fun checkDeadline() {
        check(currentState != RelaySecureChannelState.CLOSED) { "closed" }
        if (currentState == RelaySecureChannelState.DRAINING && drainingSince?.let { monotonicNanos() - it >= 2_000_000_000L } == true) {
            close(); error("rekey_required")
        }
        if (currentState == RelaySecureChannelState.HANDSHAKING && started != null && monotonicNanos() - handshakeDeadline() >= 0) {
            close(); error("handshake_timeout")
        }
    }
    @Synchronized fun receive(frame: ByteArray, deferOutbound: Boolean = false): RelaySecureReceive {
        checkDeadline()
        try { return receiveLocked(frame, deferOutbound) }
        catch (error: Exception) {
            if (currentState == RelaySecureChannelState.HANDSHAKING) close()
            throw error
        }
    }
    private fun receiveLocked(frame: ByteArray, deferOutbound: Boolean): RelaySecureReceive {
        if (frame.size >= 4 && frame.copyOfRange(0, 4).contentEquals(byteArrayOf(65,82,72,50))) {
            check(currentState in listOf(RelaySecureChannelState.UNCLASSIFIED, RelaySecureChannelState.HANDSHAKING)) { "invalid" }
            if (currentState == RelaySecureChannelState.UNCLASSIFIED) {
                started = monotonicNanos(); currentState = RelaySecureChannelState.HANDSHAKING
            }
            val payload = V2HandshakeFrame.payload(frame)
            if (route == V2Transport.RELAY && peerHello != null && V2Capabilities.RELAY_REBOOTSTRAP in selected) {
                val repeated = runCatching { V2JSON.decode("Hello", payload) as V2Hello }.getOrNull()
                if (repeated == peerHello) return RelaySecureReceive()
            }
            if (peerHello == null) {
                val hello = V2JSON.decode("Hello", payload) as V2Hello
                require(hello.role != role && hello.pairingID == pairingID) { "authentication" }
                if (role == V2Role.MAC && localHello == null) {
                    localHello = makeHello()
                }
                if (role == V2Role.PHONE && localHello == null) {
                    check(route == V2Transport.RELAY && minimumPeerProtocol == 2 &&
                        V2Capabilities.RELAY_REBOOTSTRAP in capabilities &&
                        V2Capabilities.RELAY_REBOOTSTRAP in hello.capabilities) { "handshake_required" }
                    localHello = makeHello()
                }
                val local = checkNotNull(localHello) { "handshake_required" }
                val mac = if (role == V2Role.MAC) local else hello
                val phone = if (role == V2Role.PHONE) local else hello
                selected = V2Capabilities.negotiate(mac, phone)
                val next = V2SecureSession(psk, mac, phone, role, monotonicNanos,
                    handshakeDeadline())
                session = next; cipher = RelayFrameCipher(next); peerHello = hello; psk.fill(0)
                val symmetric = route == V2Transport.RELAY && V2Capabilities.RELAY_REBOOTSTRAP in selected
                val outbound = if (role == V2Role.MAC) {
                    if (initiatedRelay) emptyList() else listOf(V2HandshakeFrame.encode(local))
                } else {
                    (if (symmetric) listOf(V2HandshakeFrame.encode(local)) else emptyList()) + V2HandshakeFrame.encode(next.finished())
                }
                return RelaySecureReceive(outbound = outbound)
            }
            check(!peerVerified) { "invalid" }
            val session = checkNotNull(session)
            session.acceptFinished(V2JSON.decode("Finished", payload) as V2Finished)
            persistMinimumPeerProtocol(2)
            minimumPeerProtocol = 2; peerVerified = true
            checkDeadline()
            return RelaySecureReceive(outbound = listOf(if (role == V2Role.MAC) V2HandshakeFrame.encode(session.finished()) else session.readyRecord()))
        }
        require(frame.size <= 2_097_152) { "size" }
        if (frame.firstOrNull() == 1.toByte()) return receiveLegacy(frame)
        val cipher = checkNotNull(cipher) { "handshake_required" }
        val session = checkNotNull(session) { "handshake_required" }
        val record = try { cipher.openRecord(frame) } catch (_: V2PreviousTrafficEpoch) { return RelaySecureReceive(discarded = true) }
        if (record.kind == V2RecordKind.READY) {
            val ack = session.readyAcknowledgement(); currentState = RelaySecureChannelState.ESTABLISHED
            return RelaySecureReceive(outbound = listOf(ack))
        }
        if (record.kind == V2RecordKind.READY_ACK) {
            currentState = RelaySecureChannelState.ESTABLISHED; return RelaySecureReceive()
        }
        requireCapability(record.kind)
        if (record.kind == V2RecordKind.SCREEN_SIGNAL) {
            RealtimeScreenV2Adapter.requireDirection(RealtimeScreenV2Adapter.envelope(record.plaintext),
                if (role == V2Role.MAC) V2Role.PHONE else V2Role.MAC)
        }
        if (record.kind in listOf(V2RecordKind.MAC_CONTROL_REQUEST, V2RecordKind.MAC_CONTROL_REPLY)) {
            require(role == if (record.kind == V2RecordKind.MAC_CONTROL_REQUEST) V2Role.MAC else V2Role.PHONE) { "invalid" }
        }
        if (record.kind == V2RecordKind.CLOSE) { close(); return RelaySecureReceive(record = record) }
        if (record.kind == V2RecordKind.REKEY) {
            currentState = RelaySecureChannelState.DRAINING; drainingSince = drainingSince ?: monotonicNanos()
        }
        check(!(currentState == RelaySecureChannelState.DRAINING || needsRekey) || record.kind !in listOf(V2RecordKind.PRODUCT_REQUEST, V2RecordKind.MAC_CONTROL_REQUEST)) { "rekey_required" }
        val message = record.message
        if (message is V2Ping) {
            val leaseID = message.leaseForMs?.let { V2Bytes.hex(V2KeySchedule.freshNonce().copyOf(16)) }
            val pong = V2Pong(sequence = message.sequence, leaseID = leaseID,
                leaseForMs = message.leaseForMs.takeIf { leaseID != null })
            val plaintext = V2JSON.encode(pong)
            return RelaySecureReceive(outbound = if (deferOutbound) emptyList() else listOf(cipher.seal(plaintext, V2RecordKind.PONG)), record = record,
                outboundRecords = listOf(V2RecordKind.PONG to plaintext))
        }
        return RelaySecureReceive(record = record)
    }
    private fun receiveLegacy(frame: ByteArray): RelaySecureReceive {
        check(minimumPeerProtocol == 1) { "downgrade_refused" }
        check(role == V2Role.MAC && currentState in listOf(RelaySecureChannelState.UNCLASSIFIED,
            RelaySecureChannelState.LEGACY_LIMITED)) { "handshake_required" }
        check(V2Compatibility.legacyDisposition(false, route) == V2LegacyDisposition.ALLOW_WITH_UPDATE_PROMPT) { "update_phone" }
        val legacy = cipher ?: RelayFrameCipher(psk)
        val bytes = legacy.open(frame)
        if (currentState == RelaySecureChannelState.LEGACY_LIMITED && legacyTunnelEnabled) {
            val tunnel = RelayTunnelWire.decodeRecord(bytes)
            if (tunnel != null) {
                require(legacyReplay.accept(tunnel.id, tunnel.sentAtEpochMilliseconds,
                    legacyNowEpochMilliseconds())) { "replay" }
                return RelaySecureReceive(tunnelRecord = tunnel)
            }
        }
        val envelope = RelayEnvelopeCodec.decode(bytes)
        if (currentState == RelaySecureChannelState.UNCLASSIFIED) {
            require(envelope.kind == RelayMessageKind.HELLO) { "handshake_required" }
            val hello = RelayEnvelopeCodec.payload(envelope)
            require(hello.getString("platform") == "android" && hello.getString("deviceID").isNotEmpty())
            hello.getString("deviceName"); hello.getString("publicKeyFingerprint"); hello.getJSONArray("capabilities")
            legacyTunnelEnabled = hello.optString("tunnelFormat") == RelayTunnelWire.FORMAT
        }
        require(legacyReplay.accept(envelope.id, envelope.sentAtEpochMilliseconds,
            legacyNowEpochMilliseconds())) { "replay" }
        cipher = legacy; currentState = RelaySecureChannelState.LEGACY_LIMITED
        return RelaySecureReceive(legacyEnvelope = envelope)
    }
    fun seal(plaintext: ByteArray, kind: V2RecordKind): ByteArray {
        V2RecordPayload.decode(plaintext, kind)
        return sealValidated(plaintext, kind)
    }
    @Synchronized private fun sealValidated(plaintext: ByteArray, kind: V2RecordKind): ByteArray {
        checkDeadline()
        check(currentState in listOf(RelaySecureChannelState.ESTABLISHED, RelaySecureChannelState.DRAINING)) { "handshake_required" }
        requireCapability(kind)
        if (kind == V2RecordKind.SCREEN_SIGNAL) {
            RealtimeScreenV2Adapter.requireDirection(RealtimeScreenV2Adapter.envelope(plaintext), role)
        }
        if (kind in listOf(V2RecordKind.MAC_CONTROL_REQUEST, V2RecordKind.MAC_CONTROL_REPLY)) {
            require(role == if (kind == V2RecordKind.MAC_CONTROL_REQUEST) V2Role.PHONE else V2Role.MAC) { "invalid" }
            MacControlV2Adapter.envelope(plaintext, kind)
        }
        check(!(currentState == RelaySecureChannelState.DRAINING || needsRekey) || kind in DRAIN_RECORDS) { "rekey_required" }
        val frame = checkNotNull(cipher).sealValidated(plaintext, kind)
        if (kind == V2RecordKind.REKEY) {
            currentState = RelaySecureChannelState.DRAINING; drainingSince = drainingSince ?: monotonicNanos()
        }
        if (kind == V2RecordKind.CLOSE) close()
        return frame
    }
    @Synchronized internal fun beginDrain() {
        check(currentState in listOf(RelaySecureChannelState.ESTABLISHED, RelaySecureChannelState.DRAINING)) { "handshake_required" }
        currentState = RelaySecureChannelState.DRAINING
        drainingSince = drainingSince ?: monotonicNanos()
    }
    private fun requireCapability(kind: V2RecordKind) {
        val required = when (kind) {
            V2RecordKind.SNAPSHOT, V2RecordKind.EVENT -> "sequencedSnapshots"
            V2RecordKind.BULK, V2RecordKind.TRANSFER_CONTROL -> "bulkV2"
            V2RecordKind.DIAGNOSTIC -> "typedDiagnostics"
            V2RecordKind.MAC_CONTROL_REQUEST, V2RecordKind.MAC_CONTROL_REPLY -> MacControlV2Adapter.CAPABILITY
            V2RecordKind.SCREEN_SIGNAL -> RealtimeScreenV2Adapter.CAPABILITY
            else -> null
        }
        require(required == null || required in selected) { "capability_required" }
    }
    @Synchronized fun sealLegacy(envelope: RelayEnvelope): ByteArray {
        check(currentState == RelaySecureChannelState.LEGACY_LIMITED) { "handshake_required" }
        return checkNotNull(cipher).seal(RelayEnvelopeCodec.encode(envelope))
    }
    @Synchronized fun sealLegacyTunnel(record: RelayTunnelRecord): ByteArray {
        check(currentState == RelaySecureChannelState.LEGACY_LIMITED && legacyTunnelEnabled) { "handshake_required" }
        return checkNotNull(cipher).seal(RelayTunnelWire.encodeRecord(record))
    }
    @Synchronized override fun close() {
        session?.close(); session = null; cipher = null; selected = emptyList()
        peerVerified = false; peerHello = null; localHello = null; psk.fill(0)
        currentState = RelaySecureChannelState.CLOSED
    }
    private companion object {
        val DRAIN_RECORDS = setOf(V2RecordKind.REKEY, V2RecordKind.CLOSE, V2RecordKind.ERROR,
            V2RecordKind.PONG, V2RecordKind.PRODUCT_REPLY, V2RecordKind.TRANSFER_CONTROL, V2RecordKind.MAC_CONTROL_REPLY)
    }
}

enum class RelaySecureChannelState { UNCLASSIFIED, HANDSHAKING, LEGACY_LIMITED, ESTABLISHED, DRAINING, CLOSED }
class RelaySecureReceive(
    val outbound: List<ByteArray> = emptyList(),
    val record: V2OpenedRecord? = null,
    val legacyEnvelope: RelayEnvelope? = null,
    val tunnelRecord: RelayTunnelRecord? = null,
    val outboundRecords: List<Pair<V2RecordKind, ByteArray>> = emptyList(),
    val discarded: Boolean = false,
)
