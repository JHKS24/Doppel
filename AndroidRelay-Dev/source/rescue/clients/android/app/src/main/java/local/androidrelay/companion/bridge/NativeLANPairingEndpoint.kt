package local.androidrelay.companion.bridge

import local.androidrelay.companion.protocolv2.V2HandshakeFrame
import local.androidrelay.companion.protocolv2.V2Hello
import local.androidrelay.companion.protocolv2.V2JSON
import local.androidrelay.companion.protocolv2.V2Role
import local.androidrelay.companion.relay.RelayExecution

internal class NativeLANPairingEndpoint(
    private val create: (String) -> NativeLANFrameEndpoint,
    private val pairingForRecord: (ByteArray) -> String? = { null },
    private val legacyPairingID: () -> String? = { null },
    private val schedule: (Runnable) -> Unit = {},
    private val cancel: (Runnable) -> Unit = {},
) : NativeLANFrameEndpoint {
    private var endpoint: NativeLANFrameEndpoint? = null
    private var deadline: Long? = null
    @Synchronized override fun authenticationDeadline(deadlineNanos: Long) {
        deadline = deadline?.let { minOf(it, deadlineNanos) } ?: deadlineNanos
        endpoint?.authenticationDeadline(checkNotNull(deadline))
    }
    private var closed = false
    private var closeCandidate: (() -> Unit)? = null
    private val legacyStart = Runnable { RelayExecution.inbound.execute { synchronized(this) {
        if (!closed && endpoint == null) runCatching {
            legacyPairingID()?.let(::select)
        }.onFailure { closeCandidate?.invoke() }
    } } }

    @Synchronized override fun start() { if (!closed && endpoint == null) schedule(legacyStart) }

    private fun select(pairingID: String): NativeLANFrameEndpoint {
        cancel(legacyStart)
        val selected = create(pairingID)
        endpoint = selected
        deadline?.let(selected::authenticationDeadline)
        closeCandidate?.let(selected::onAuthorityClosed)
        if (!closed) selected.start()
        return selected
    }

    override fun accept(frame: ByteArray) {
        val selected = synchronized(this) { selectForFrame(frame) }
        selected?.accept(frame)
    }
    private fun selectForFrame(frame: ByteArray): NativeLANFrameEndpoint? {
        check(!closed) { "closed" }
        var selected = endpoint
        if (selected == null) {
            val pairingID = if (frame.take(4) == listOf<Byte>(65, 82, 72, 50)) {
                val hello = V2JSON.decode("Hello", V2HandshakeFrame.payload(frame)) as V2Hello
                require(hello.role == V2Role.MAC) { "authentication" }
                hello.pairingID
            } else {
                checkNotNull(pairingForRecord(frame)) { "authentication" }
            }
            selected = select(pairingID)
            if (closed) return null
        }
        return selected
    }

    override fun writable() { synchronized(this) { if (closed) null else endpoint }?.writable() }
    override fun sharingChanged(connected: Boolean, allowResume: Boolean) {
        synchronized(this) { if (closed) null else endpoint }?.sharingChanged(connected, allowResume)
    }
    override fun onAuthorityClosed(closeCandidate: () -> Unit) {
        val selected = synchronized(this) {
            if (closed) { closeCandidate(); return }
            this.closeCandidate = closeCandidate
            endpoint
        }
        selected?.onAuthorityClosed(closeCandidate)
    }
    override fun transportClosed() {
        val selected = synchronized(this) {
            if (closed) return
            closed = true
            cancel(legacyStart)
            endpoint.also { endpoint = null; closeCandidate = null }
        }
        selected?.transportClosed()
    }
}
