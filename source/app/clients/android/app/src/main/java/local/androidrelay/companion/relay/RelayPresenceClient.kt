package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import kotlin.random.Random

internal class RelayPresenceClient(private val now: () -> Long, val heartbeatSeconds: Long = 600) {
    @Volatile var ready = false
        private set
    @Volatile var peer = V2PresenceState.ABSENT
        private set
    private var offered = false
    private var sequence = -1L
    private var keepalive = 0L
    private var acknowledged = -1L
    private var lastSent = now()
    private var lastReceived = now()
    @Synchronized fun sent() { lastSent = now() }
    @Synchronized fun receive(bytes: ByteArray): ByteArray? {
        require(bytes.size <= 1024) { "size" }
        val value = V2JSON.parse(bytes)
        when (value["type"]) {
            "relayHello" -> {
                val hello = V2RelayHello.fromMap(value)
                check(!ready) { "invalid" }
                sequence = hello.presenceSequence.toLong(); peer = hello.peer
                if (!offered) {
                    offered = true; sent(); lastReceived = now()
                    return V2JSON.encode(V2RelayPolicy(heartbeatSeconds = heartbeatSeconds))
                }
                require(hello.heartbeatSeconds == heartbeatSeconds) { "invalid" }
                ready = true
            }
            "relayPresence" -> {
                check(ready) { "handshake_required" }
                val presence = V2RelayPresence.fromMap(value)
                require(presence.role == V2Role.MAC) { "invalid" }
                if (presence.sequence.toLong() > sequence) { sequence = presence.sequence.toLong(); peer = presence.state }
            }
            "relayKeepaliveAck" -> {
                check(ready) { "handshake_required" }
                val ack = V2RelayKeepaliveAck.fromMap(value).sequence.toLong()
                require(ack < keepalive && ack >= acknowledged) { "invalid" }; acknowledged = ack
            }
            else -> error("unsupported_operation")
        }
        lastReceived = now(); return null
    }
    @Synchronized fun incoming() { lastReceived = now() }
    @Synchronized fun keepalive(): ByteArray? {
        if (!ready || now() - lastSent < heartbeatSeconds * 1000) return null
        sent(); return V2JSON.encode(V2RelayKeepalive(sequence = (keepalive++).toString()))
    }
    @Synchronized fun expired(): Boolean = now() - lastReceived >= if (ready) (3 * heartbeatSeconds + 30) * 1000 else 10_000
    @Synchronized fun nextDelay(): Long = if (!ready) (10_000 - (now() - lastReceived)).coerceAtLeast(1)
        else minOf(heartbeatSeconds * 1000 - (now() - lastSent),
            (3 * heartbeatSeconds + 30) * 1000 - (now() - lastReceived)).coerceAtLeast(1)
}

internal class RelayReconnectBackoff(private val random: (Long, Long) -> Long = { min, max -> Random.nextLong(min, max) }) {
    var attempts = 0
        private set
    var authenticationFailures = 0
        private set
    val authenticationStopped get() = authenticationFailures >= 3
    fun restore(value: Int, authentication: Int = 0) { attempts = value.coerceIn(0, 16); authenticationFailures = authentication.coerceIn(0, 3) }
    fun resume(savedAttempts: Int, savedAuthentication: Int, peerPresenceAvailable: Boolean) =
        restore(if (peerPresenceAvailable) savedAttempts else 0, savedAuthentication)
    fun networkChanged(reset: Boolean = true) { if (reset) attempts = 0 }
    fun authenticated() { attempts = 0; authenticationFailures = 0 }
    fun authenticationCleared() { authenticationFailures = 0 }
    fun delay(authentication: Boolean = false, retryAfterSeconds: Long = 0, peerPresenceAvailable: Boolean = true, activeCarrier: Boolean = false): Long? {
        if (authentication) authenticationFailures++
        if (authenticationStopped) return null
        val base = if (activeCarrier) (30_000L shl attempts.coerceAtMost(4)).coerceAtMost(300_000L)
            else if (attempts < 4) longArrayOf(1_000, 2_000, 4_000, 5_000)[attempts]
            else (10_000L shl (attempts - 4).coerceAtMost(5)).coerceAtMost(300_000L)
        attempts = (attempts + 1).coerceAtMost(16)
        return maxOf(random(if (activeCarrier) maxOf(30_000L, base / 2) else base / 2, base + 1), retryAfterSeconds.coerceIn(0, 1800) * 1000)
    }
}
