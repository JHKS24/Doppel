package local.androidrelay.companion.bridge

internal class NativeLANHoldEndpoint(
    private val endpoint: RemoteResumeEndpoint,
    private val send: (ByteArray) -> Boolean,
    private val pairingValid: () -> Boolean,
    connected: () -> Boolean,
    execute: (() -> Unit) -> Unit,
    private val handshakeCompleted: () -> Unit,
    private val pairingID: String,
    private val holds: NativeLANHoldConnections = NativeLANHoldConnections.shared,
    private val allowResume: Boolean = true,
) : NativeLANFrameEndpoint {
    private var closed = false
    private var authenticated = false
    private var observing = false
    private val owner = Any()
    private var closeTransport: (() -> Unit)? = null
    private var pendingWrites = 0
    private val observation = RemoteResumeObservation(pairingValid, connected,
        resumed = { runCatching { synchronized(this) { if (!closed) write(endpoint.phoneResumed(true)) } }.onFailure { revoke() } },
        revoked = ::revoke, execute = execute)

    override fun authenticationDeadline(deadlineNanos: Long) = endpoint.authenticationDeadline(deadlineNanos)
    private fun write(frames: List<ByteArray>) { frames.forEach { pendingWrites++; check(send(it)) { "closed" } } }
    private fun revoke() { transportClosed(); closeTransport?.invoke() }
    @Synchronized override fun start() { check(!closed && pairingValid()); write(endpoint.start()) }
    override fun accept(frame: ByteArray) {
        val subscribe = synchronized(this) {
            check(!closed && pairingValid()) { "unavailable" }
            write(endpoint.receive(frame))
            if (!authenticated && endpoint.authenticated) { authenticated = true; handshakeCompleted() }
            if (pendingWrites == 0 && endpoint.consumed) { revoke(); return }
            (!observing && endpoint.observingHold).also { if (it) observing = true }
        }
        if (subscribe) {
            holds.claim(pairingID, owner, ::revoke)
            synchronized(this) {
                if (closed) holds.release(pairingID, owner) else observation.start()
            }
        }
    }
    @Synchronized override fun onAuthorityClosed(closeCandidate: () -> Unit) {
        closeTransport = closeCandidate
        if (closed) closeCandidate()
    }
    @Synchronized override fun writable() {
        if (closed) return
        if (pendingWrites > 0) pendingWrites--
        if (pendingWrites == 0 && endpoint.consumed) revoke()
    }
    @Synchronized override fun sharingChanged(connected: Boolean, allowResume: Boolean) {
        if (closed) return
        if ((!connected && allowResume != this.allowResume) ||
            (connected && !observing && !endpoint.consumed)) revoke()
    }
    @Synchronized override fun transportClosed() {
        if (closed) return
        closed = true; observation.close(); endpoint.close()
        holds.release(pairingID, owner)
    }
}
