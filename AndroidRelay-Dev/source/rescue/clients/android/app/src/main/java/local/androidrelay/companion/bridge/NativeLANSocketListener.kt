package local.androidrelay.companion.bridge

import android.os.SystemClock
import local.androidrelay.companion.relay.NativeLANFailure
import local.androidrelay.companion.relay.RelayFailureDiagnostics
import java.net.Inet6Address
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal interface NativeLANFrameEndpoint {
    fun start()
    fun authenticationDeadline(deadlineNanos: Long) {}
    fun accept(frame: ByteArray)
    fun writable() {}
    fun sharingChanged(connected: Boolean, allowResume: Boolean) {}
    fun transportClosed()
    fun onAuthorityClosed(closeCandidate: () -> Unit) {}
}

internal fun interface NativeLANEndpointFactory {
    fun create(route: String, send: (ByteArray) -> Boolean, live: () -> Boolean,
               handshakeCompleted: () -> Unit): NativeLANFrameEndpoint
    fun createFlowControlled(route: String, send: (ByteArray) -> Boolean, live: () -> Boolean,
        handshakeCompleted: () -> Unit, buffered: () -> Long): NativeLANFrameEndpoint = create(route, send, live, handshakeCompleted)
    fun createWritable(route: String, send: (ByteArray) -> Boolean, live: () -> Boolean,
        handshakeCompleted: () -> Unit, buffered: () -> Long, canAdmit: (Int) -> Boolean): NativeLANFrameEndpoint =
        createFlowControlled(route, send, live, handshakeCompleted, buffered)
}

internal object NativeLANPhysicalAdmission {
    const val RAW_CONTROL_FRAME_BYTES = 8_200
    fun withRawReserve(reserved: Int, canAdmit: (Int) -> Boolean): Boolean =
        canAdmit(minOf(reserved, SecureBridgeFrames.MAXIMUM_FRAME_BYTES) + RAW_CONTROL_FRAME_BYTES + 4)
}

internal data class NativeLANBinding(val endpoint: InetSocketAddress, val interfaceName: String) {
    fun validate() {
        val address = checkNotNull(endpoint.address) { "address_scope" }
        require(endpoint.port in 0..65535 && interfaceName.isNotBlank()) { "address_scope" }
        require(!address.isAnyLocalAddress && !address.isLoopbackAddress && !address.isMulticastAddress) { "address_scope" }
        val network = checkNotNull(java.net.NetworkInterface.getByName(interfaceName)) { "address_scope" }
        require(network.isUp && network.inetAddresses.toList().any { it == address }) { "address_scope" }
        validateAddress(address, interfaceName, network.index)
    }
    companion object {
        fun validateAddress(address: java.net.InetAddress, interfaceName: String, interfaceIndex: Int) {
            require(!address.isAnyLocalAddress && !address.isLoopbackAddress && !address.isMulticastAddress) { "address_scope" }
            val first = address.address[0].toInt() and 255
            if (address is Inet6Address) {
                require(first and 0xe0 == 0x20 || first and 0xfe == 0xfc || address.isLinkLocalAddress) { "address_scope" }
                if (address.isLinkLocalAddress)
                    require(address.scopedInterface?.name == interfaceName || address.scopeId == interfaceIndex) { "address_scope" }
            } else require(first in 1..223 && first != 127) { "address_scope" }
        }
    }
}

internal class NativeLANPendingBudget(private val maximum: Int = 64, private val perPeer: Int = 8) {
    private val peers = mutableMapOf<String, Int>()
    @Synchronized fun acquire(peer: String): (() -> Unit)? {
        if (peers.values.sum() >= maximum || peers.getOrDefault(peer, 0) >= perPeer) return null
        peers[peer] = peers.getOrDefault(peer, 0) + 1
        val released = AtomicBoolean()
        return { if (released.compareAndSet(false, true)) synchronized(this) {
            val count = peers.getValue(peer) - 1
            if (count == 0) peers.remove(peer) else peers[peer] = count
        } }
    }
    companion object { val shared = NativeLANPendingBudget() }
}

internal class NativeLANSocketListener(private val factory: NativeLANEndpointFactory,
    private val limits: Limits = Limits(), private val serverFactory: () -> ServerSocket = { ServerSocket() },
    private val failed: (NativeLANFailure) -> Unit = RelayFailureDiagnostics::nativeLAN,
    private val pendingBudget: NativeLANPendingBudget = NativeLANPendingBudget.shared,
    private val nowNanos: () -> Long = SystemClock::elapsedRealtimeNanos,
    private val terminated: (NativeLANSocketListener) -> Unit = {}) : AutoCloseable {
    internal data class Limits(val handshakeMillis: Long = local.androidrelay.companion.protocolv2.V2SecureSession.HANDSHAKE_TIMEOUT_NANOS / 1_000_000, val readMillis: Long = 15_000,
        val writeMillis: Long = 10_000, val queuedBytes: Int = 2 * (SecureBridgeFrames.MAXIMUM_FRAME_BYTES + 4),
        val queuedFrames: Int = 128) {
        init {
            require(listOf(handshakeMillis, readMillis, writeMillis).all { it in 1..120_000 }) { "invalid" }
            require(queuedBytes in 12..2 * (SecureBridgeFrames.MAXIMUM_FRAME_BYTES + 4) && queuedFrames in 1..128) { "size" }
        }
    }
    internal companion object {
        fun bindServer(socket: ServerSocket, endpoint: InetSocketAddress) {
            socket.reuseAddress = true
            socket.bind(endpoint, 2)
        }
    }
    private val closed = AtomicBoolean()
    private val candidates = ConcurrentHashMap<String, Candidate>()
    private val timers = ScheduledThreadPoolExecutor(2) { task -> Thread(task, "native-lan-deadline").apply { isDaemon = true } }
        .apply { removeOnCancelPolicy = true }
    private var server: ServerSocket? = null
    private var binding: NativeLANBinding? = null
    @Synchronized fun start(binding: NativeLANBinding) {
        check(!closed.get() && server == null) { "closed" }
        binding.validate()
        val socket = serverFactory()
        try { bindServer(socket, binding.endpoint); server = socket; this.binding = binding }
        catch (error: Exception) { runCatching { socket.close() }; throw error }
        Thread({
            try { while (!closed.get()) acceptCandidate(socket.accept()) }
            catch (_: Exception) {
                if (!closed.get()) { close(); terminated(this) }
            }
        }, "native-lan-accept").apply { isDaemon = true; start() }
    }
    @Synchronized internal fun acceptCandidate(socket: Socket): Boolean {
        val scoped = binding
        if (scoped != null && !peerOnLink(socket, scoped)) { runCatching { socket.close() }; return false }
        if (closed.get()) { runCatching { socket.close() }; return false }
        val release = pendingBudget.acquire(socket.inetAddress?.hostAddress ?: "unknown")
            ?: run { runCatching { socket.close() }; return false }
        val route = "native-lan/" + UUID.randomUUID()
        val candidate = Candidate(route, socket, release)
        candidates[route] = candidate
        try { candidate.start() }
        catch (_: Exception) { candidate.close(NativeLANFailure.C2_ENDPOINT_ERROR); return false }
        return true
    }
    private fun peerOnLink(socket: Socket, binding: NativeLANBinding): Boolean {
        val peer = socket.inetAddress ?: return false
        if (peer.isAnyLocalAddress || peer.isLoopbackAddress || peer.isMulticastAddress) return false
        val own = binding.endpoint.address
        if (peer.address.size != own.address.size) return false
        val network = java.net.NetworkInterface.getByName(binding.interfaceName) ?: return false
        val prefix = network.interfaceAddresses.firstOrNull { it.address == own }?.networkPrefixLength?.toInt() ?: return false
        if (prefix <= 0 || prefix > peer.address.size * 8) return false
        for (bit in 0 until prefix) {
            val mask = 1 shl (7 - bit % 8)
            if ((peer.address[bit / 8].toInt() and mask) != (own.address[bit / 8].toInt() and mask)) return false
        }
        return true
    }
    internal val listeningPort: Int get() = server?.localPort ?: 0
    internal val candidateCount: Int get() = candidates.size
    fun sharingChanged(connected: Boolean, allowResume: Boolean) {
        candidates.values.toList().forEach { it.sharingChanged(connected, allowResume) }
    }
    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        runCatching { server?.close() }; server = null
        candidates.values.toList().forEach { it.close(NativeLANFailure.LISTENER_CLOSED) }
        timers.shutdownNow()
    }
    private inner class Candidate(val route: String, val socket: Socket, val releasePending: () -> Unit) {
        private val authenticationDeadline = nowNanos() + TimeUnit.MILLISECONDS.toNanos(limits.handshakeMillis)
        val stopped = AtomicBoolean()
        private val handshakeDone = AtomicBoolean()
        private val closeNotified = AtomicBoolean()
        private val lock = Any()
        private val egress = ArrayBlockingQueue<ByteArray>(limits.queuedFrames)
        private var bytes = 0
        private var endpoint: NativeLANFrameEndpoint? = null
        private var handshakeTimer: ScheduledFuture<*>? = null
        private var reader: Thread? = null
        private var writer: Thread? = null
        fun sharingChanged(connected: Boolean, allowResume: Boolean) {
            endpoint?.sharingChanged(connected, allowResume)
        }
        fun start() {
            socket.tcpNoDelay = true
            socket.soTimeout = limits.readMillis.toInt()
            val input = socket.getInputStream(); val output = socket.getOutputStream()
            handshakeTimer = timers.schedule({ if (!handshakeDone.get()) close(NativeLANFailure.HANDSHAKE_TIMEOUT) },
                (authenticationDeadline - nowNanos()).coerceAtLeast(0), TimeUnit.NANOSECONDS)
            endpoint = factory.createWritable(route, ::send, { !stopped.get() }, ::handshakeCompleted,
                { synchronized(lock) { bytes.toLong() } },
                { size -> synchronized(lock) {
                    !stopped.get() && size >= 0 && size <= limits.queuedBytes - bytes - 4 && egress.remainingCapacity() >= 2
                } })
            endpoint?.authenticationDeadline(authenticationDeadline)
            endpoint?.onAuthorityClosed { close(NativeLANFailure.AUTHORITY_CLOSED) }
            if (stopped.get()) { notifyEndpointClosed(); return }
            writer = Thread({
                try {
                    while (!stopped.get()) {
                        val frame = egress.take()
                        val finished = AtomicBoolean()
                        val deadline = timers.schedule({ if (finished.compareAndSet(false, true)) close(NativeLANFailure.SOCKET_WRITE_TIMEOUT) }, limits.writeMillis, TimeUnit.MILLISECONDS)
                        try { SecureBridgeFrames.write(output, frame) }
                        finally {
                            finished.set(true); deadline.cancel(false)
                            synchronized(lock) { bytes -= frame.size + 4 }
                        }
                        if (!stopped.get()) endpoint?.writable()
                    }
                } catch (_: Exception) { close(NativeLANFailure.SOCKET_IO) }
            }, "native-lan-write").apply { isDaemon = true; start() }
            reader = Thread({
                try {
                    try { checkNotNull(endpoint).start() }
                    catch (error: Exception) { close(NativeLANFailure.C2_ENDPOINT_ERROR); throw error }
                    while (!stopped.get()) {
                        socket.soTimeout = if (handshakeDone.get()) 0 else limits.readMillis.toInt()
                        val first = input.read()
                        if (first == -1) break
                        socket.soTimeout = limits.readMillis.toInt()
                        val finished = AtomicBoolean()
                        val deadline = timers.schedule({ if (finished.compareAndSet(false, true)) close(NativeLANFailure.PARTIAL_FRAME_TIMEOUT) }, limits.readMillis, TimeUnit.MILLISECONDS)
                        val frame = try {
                            SecureBridgeFrames.read(input, firstByte = first)
                        } catch (error: IllegalArgumentException) {
                            close(NativeLANFailure.C2_ENDPOINT_ERROR); throw error
                        } finally { finished.set(true); deadline.cancel(false) }
                        if (frame == null) break
                        if (!stopped.get()) try { checkNotNull(endpoint).accept(frame) }
                        catch (error: Exception) { close(NativeLANFailure.C2_ENDPOINT_ERROR); throw error }
                    }
                } catch (_: Exception) { close(NativeLANFailure.SOCKET_IO)  }
                finally { close(NativeLANFailure.PEER_EOF) }
            }, "native-lan-read").apply { isDaemon = true; start() }
        }
        private fun handshakeCompleted() {
            if (nowNanos() - authenticationDeadline >= 0) { close(NativeLANFailure.HANDSHAKE_TIMEOUT); return }
            if (!stopped.get() && handshakeDone.compareAndSet(false, true)) { releasePending(); handshakeTimer?.cancel(false) }
        }
        private fun send(frame: ByteArray): Boolean {
            if (frame.size !in 8..SecureBridgeFrames.MAXIMUM_FRAME_BYTES) { close(NativeLANFailure.C2_ENDPOINT_ERROR); return false }
            val admitted = synchronized(lock) {
                if (stopped.get() || bytes > limits.queuedBytes - frame.size - 4) false
                else {
                    bytes += frame.size + 4
                    if (egress.offer(frame.copyOf())) true else { bytes -= frame.size + 4; false }
                }
            }
            if (!admitted) close(NativeLANFailure.PHYSICAL_CAPACITY_REJECTED)
            return admitted
        }
        private fun notifyEndpointClosed() {
            val target = endpoint ?: return
            if (closeNotified.compareAndSet(false, true)) runCatching { target.transportClosed() }
        }
        fun close(reason: NativeLANFailure) {
            if (!stopped.compareAndSet(false, true)) return
            releasePending()
            runCatching { failed(reason) }
            handshakeTimer?.cancel(false)
            runCatching { socket.close() }
            reader?.interrupt(); writer?.interrupt()
            synchronized(lock) { egress.clear() }
            notifyEndpointClosed()
            candidates.remove(route, this)
        }
    }
}
