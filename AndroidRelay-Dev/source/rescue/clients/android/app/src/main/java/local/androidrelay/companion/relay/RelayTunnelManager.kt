package local.androidrelay.companion.relay

import android.content.Context
import local.androidrelay.companion.adb.OnDeviceAdb
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import org.json.JSONObject
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

class RelayTunnelManager(
    private val context: Context,
    private val configuration: RelayConfiguration,
    private val send: (RelayMessageKind, JSONObject, String?) -> Boolean,
) {
    private val workers = RelayExecution.tunnelReaders
    private val tunnels = ConcurrentHashMap<String, Tunnel>()
    @Volatile private var retired = false
    private val policyGeneration = ScreenSharingRevocation.register(this) { shutdown() }
    private fun permitted() = !retired && ScreenSharingRevocation.current(policyGeneration) && ProductSettings(context).allows("screen")

    fun handle(envelope: RelayEnvelope): Boolean = if (retired) false else when (envelope.kind) {
        RelayMessageKind.TUNNEL_OPEN -> { open(RelayEnvelopeCodec.payload(envelope), envelope.id); true }
        RelayMessageKind.TUNNEL_DATA -> { data(RelayEnvelopeCodec.payload(envelope)); true }
        RelayMessageKind.TUNNEL_CLOSE -> { close(RelayEnvelopeCodec.payload(envelope), notify = true); true }
        else -> false
    }

    @Synchronized fun shutdown() {
        retired = true
        ScreenSharingRevocation.remove(this)
        tunnels.keys.toList().forEach { closeID(it, notify = false, reason = "service stopped") }
    }

    @Synchronized private fun open(value: JSONObject, replyTo: String) {
        if (retired) return
        val id = value.optString("tunnelID")
        val port = value.optInt("port")
        val streamToken = value.optString("streamToken")
        val raw = streamToken.matches(Regex("[0-9a-f]{64}")) && port in 35556..35563
        val phoneAdb = streamToken.isEmpty() && port == PHONE_ADB_PORT
        if (phoneAdb) { status(id.take(64), "failed", "unsupported_operation", replyTo); return }
        val adb = streamToken.isEmpty() && port == RelayAdbRoute.port(context, configuration)
        if (!permitted() || !validID(id) || (!raw && !adb) ||
            (adb && OnDeviceAdb.gatewayApproved(context, configuration))) {
            status(id.take(64), "failed", "screen tunnel rejected", replyTo)
            return
        }
        if (adb && !tunnels.containsKey(id)) {
            tunnels.keys.toList().forEach { closeID(it, notify = false, reason = "screen session replaced") }
        }
        if (tunnels.size >= 4) {
            status(id, "failed", "screen stream limit", replyTo)
            return
        }
        val tunnel = Tunnel(id, raw)
        if (tunnels.putIfAbsent(id, tunnel) != null) {
            status(id, "failed", "screen tunnel already exists", replyTo)
            return
        }
        try { workers.execute {
            var stage = "connect"
            try {
                if (!permitted() || tunnels[id] !== tunnel) { closeID(id, false, "permission", tunnel); return@execute }
                val socket = Socket()
                tunnel.socket = socket
                if (!permitted() || tunnels[id] !== tunnel) { socket.close(); return@execute }
                socket.tcpNoDelay = true
                socket.connect(InetSocketAddress(if (raw) InetAddress.getByName("127.0.0.1") else InetAddress.getLoopbackAddress(), port), CONNECT_TIMEOUT)
                if (raw) {
                    stage = "authenticate"
                    socket.soTimeout = 18_000
                    socket.getOutputStream().write(streamToken.toByteArray(Charsets.US_ASCII))
                    socket.getOutputStream().flush()
                    check(socket.getInputStream().read() == 1) { "screen stream authentication failed" }
                    socket.soTimeout = 0
                }
                stage = "stream"
                if (tunnels[id] !== tunnel) {
                    socket.close()
                    return@execute
                }
                status(id, "ready", null, replyTo, expected = tunnel)
                val buffer = ByteArray(CHUNK_BYTES)
                val input = socket.getInputStream()
                while (!retired && !Thread.currentThread().isInterrupted) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (count > 0) {
                        emit(tunnel, buffer.copyOf(count))
                    }
                }
                closeID(id, notify = true, reason = "Android ADB tunnel closed", expected = tunnel)
            } catch (error: Exception) {
                status(id, "failed", if (raw) "raw_$stage" else "Android local ADB is unavailable", replyTo, expected = tunnel)
                closeID(id, notify = false, reason = "connect failed", expected = tunnel)
            }
        } } catch (_: java.util.concurrent.RejectedExecutionException) {
            closeID(id, notify = true, reason = "screen stream busy", expected = tunnel)
        }
    }

    private fun data(value: JSONObject) {
        val id = value.optString("tunnelID")
        val tunnel = tunnels[id] ?: return
        if (!permitted()) { shutdown(); return }
        val sequence = value.optLong("sequence", -1)
        val bytes = runCatching { Base64.getDecoder().decode(value.getString("data")) }.getOrNull()
        if (sequence < 0 || bytes == null || bytes.isEmpty() || bytes.size > CHUNK_BYTES) {
            closeID(id, notify = true, reason = "invalid tunnel frame", expected = tunnel)
            return
        }
        val accepted = tunnel.writer.submit {
            try {
                check(permitted() && tunnels[id] === tunnel)
                if (sequence != tunnel.incoming.getAndIncrement()) error("out of order")
                (tunnel.socket ?: error("not ready")).getOutputStream().apply { write(bytes); flush() }
            } catch (error: Exception) {
                closeID(id, notify = true, reason = "tunnel write failed", expected = tunnel)
            }
        }
        if (!accepted) closeID(id, notify = true, reason = "tunnel write overflow", expected = tunnel)
    }

    private fun close(value: JSONObject, notify: Boolean) {
        closeID(value.optString("tunnelID"), notify, value.optString("reason").take(160))
    }

    @Synchronized private fun closeID(id: String, notify: Boolean, reason: String, expected: Tunnel? = null) {
        val tunnel = if (expected == null) tunnels.remove(id)
            else if (tunnels.remove(id, expected)) expected else null
        tunnel ?: return
        runCatching { tunnel.socket?.close() }
        tunnel.writer.close()
        if (notify) status(id, "closed", reason, null)
    }

    @Synchronized private fun status(id: String, state: String, message: String?, replyTo: String?, expected: Tunnel? = null) {
        if (retired || (expected != null && tunnels[id] !== expected)) return
        val payload = JSONObject().put("tunnelID", id).put("state", state)
        if (message != null) payload.put("message", message.take(160)) else payload.put("message", JSONObject.NULL)
        send(RelayMessageKind.TUNNEL_STATUS, payload, replyTo)
    }

    private fun validID(value: String): Boolean =
        value.length in 1..64 && value.all { it.isLetterOrDigit() || it == '-' || it == '_' }

    private fun emit(tunnel: Tunnel, bytes: ByteArray) {
        synchronized(tunnel.outgoing) {
            var offset = 0
            while (offset < bytes.size) {
                check(permitted() && tunnels[tunnel.id] === tunnel)
                val end = minOf(offset + CHUNK_BYTES, bytes.size)
                val payload = JSONObject().put("tunnelID", tunnel.id)
                    .put("sequence", tunnel.outgoing.getAndIncrement())
                    .put("data", Base64.getEncoder().encodeToString(bytes.copyOfRange(offset, end)))
                check(send(RelayMessageKind.TUNNEL_DATA, payload, null)) { "tunnel send failed" }
                offset = end
            }
        }
    }

    private class Tunnel(val id: String, val raw: Boolean) {
        @Volatile var socket: Socket? = null
        val incoming = AtomicLong(0)
        val outgoing = AtomicLong(0)
        val writer = RelaySerialQueue(RelayExecution.tunnelWriters, 64)
    }

    companion object {
        const val PHONE_ADB_PORT = 1
        private const val CHUNK_BYTES = 32 * 1_024
        private const val CONNECT_TIMEOUT = 10_000
    }
}
