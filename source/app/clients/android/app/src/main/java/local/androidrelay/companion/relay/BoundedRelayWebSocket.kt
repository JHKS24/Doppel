@file:Suppress("INVISIBLE_MEMBER", "INVISIBLE_REFERENCE")

package local.androidrelay.companion.relay

import okhttp3.*
import okhttp3.internal.connection.RealCall
import okhttp3.internal.ws.RealWebSocket
import okhttp3.internal.ws.WebSocketProtocol
import okhttp3.internal.ws.WebSocketReader
import okhttp3.internal.ws.WebSocketWriter
import okio.ByteString
import okio.ByteString.Companion.encodeUtf8
import okio.ByteString.Companion.toByteString
import okio.buffer
import java.io.IOException
import java.net.ProtocolException
import java.security.SecureRandom
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

internal class BoundedRelayWebSocket private constructor(
    client: OkHttpClient, private val original: Request, private val listener: WebSocketListener,
    private val written: (WebSocket) -> Unit,
    private val configureTcp: (java.net.Socket) -> Unit,
) : WebSocket, WebSocketReader.FrameCallback {
    private val random = SecureRandom()
    private val key = ByteArray(16).apply(random::nextBytes).toByteString().base64()
    private val request = original.newBuilder()
        .header("Upgrade", "websocket").header("Connection", "Upgrade")
        .header("Sec-WebSocket-Key", key).header("Sec-WebSocket-Version", "13")
        .removeHeader("Sec-WebSocket-Extensions").build()
    private val call = RealCall(client.newBuilder().protocols(listOf(Protocol.HTTP_1_1))
        .eventListener(EventListener.NONE).build(), request, forWebSocket = true)
    private data class Outbound(val opcode: Int, val bytes: ByteString, val closeCode: Int = 0)
    private val lock = Any()
    private val queue = ArrayDeque<Outbound>()
    private val writes = Executors.newSingleThreadExecutor { job -> Thread(job,"Relay WebSocket writer").apply { isDaemon = true } }
    private var streams: RealWebSocket.Streams? = null
    @Volatile var localAddress: java.net.InetAddress? = null
        private set
    private var writer: WebSocketWriter? = null
    private var queuedBytes = 0L
    private var queuedFrames = 0
    private var draining = false
    private var retired = false
    private var closing = false
    private var closeSent = false
    private var remoteClose: Pair<Int,String>? = null
    private var closeNotified = false
    private var closeDeadline: ScheduledFuture<*>? = null

    override fun request() = original
    override fun queueSize(): Long = synchronized(lock) { queuedBytes }
    fun canAdmit(size: Int): Boolean = synchronized(lock) {
        !retired && !closing && remoteClose == null && WebSocketFrameAdmission.permits(queuedFrames, queuedBytes, size, MAX_QUEUE_BYTES)
    }
    override fun send(text: String): Boolean = offer(Outbound(1,text.encodeUtf8()))
    override fun send(bytes: ByteString): Boolean = offer(Outbound(2,bytes))
    private fun offer(frame: Outbound): Boolean {
        synchronized(lock) {
            if (retired || closing || remoteClose != null) return false
            if (queuedFrames < 64 && queuedBytes <= MAX_QUEUE_BYTES - frame.bytes.size) {
                enqueue(frame); return true
            }
        }
        finish(IOException("websocket_queue_full")); return false
    }
    private fun enqueue(frame: Outbound) {
        queue.addLast(frame); queuedBytes += frame.bytes.size; queuedFrames++
        drain()
    }
    private fun drain() {
        if (draining || writer == null || retired) return
        draining = true
        writes.execute {
            while (true) {
                val frame = synchronized(lock) {
                    if (retired || queue.isEmpty()) { draining = false; return@execute }
                    queue.removeFirst()
                }
                try {
                    when (frame.opcode) {
                        8 -> writer!!.writeClose(frame.closeCode,frame.bytes)
                        10 -> writer!!.writePong(frame.bytes)
                        else -> writer!!.writeMessageFrame(frame.opcode,frame.bytes)
                    }
                    val complete = synchronized(lock) {
                        if (retired) return@execute
                        queuedBytes -= frame.bytes.size; queuedFrames--
                        if (frame.opcode == 8) closeSent = true
                        closeSent && remoteClose != null && closeNotified
                    }
                    if (complete) { finish(null); return@execute }
                    written(this@BoundedRelayWebSocket)
                } catch (error: Exception) { finish(error); return@execute }
            }
        }
    }
    override fun close(code: Int, reason: String?): Boolean {
        WebSocketProtocol.validateCloseCode(code)
        val bytes = (reason ?: "").encodeUtf8()
        require(bytes.size <= 123)
        synchronized(lock) {
            if (retired || closing) return false
            closing = true
            enqueue(Outbound(8,bytes,code))
            closeDeadline = deadlines.schedule({ finish(IOException("websocket_close_timeout")) },10,TimeUnit.SECONDS)
            return true
        }
    }
    override fun cancel() { finish(IOException("websocket_cancelled")) }
    private fun finish(error: Throwable?, response: Response? = null) {
        val old: RealWebSocket.Streams?
        val closed: Pair<Int,String>?
        synchronized(lock) {
            if (retired) return
            retired = true; old = streams; streams = null; closed = remoteClose
            queue.clear(); queuedBytes = 0; queuedFrames = 0
            closeDeadline?.cancel(false); closeDeadline = null
        }
        call.cancel()
        var failure = error
        try { old?.close() } catch (closeError: IOException) { if (failure == null) failure = closeError }
        finally { writes.shutdown() }
        if (failure == null && closed != null) listener.onClosed(this,closed.first,closed.second)
        else listener.onFailure(this,failure ?: IOException("websocket_closed"),response)
    }
    override fun onReadMessage(text: String) { listener.onMessage(this,text) }
    override fun onReadMessage(bytes: ByteString) { listener.onMessage(this,bytes) }
    override fun onReadPing(payload: ByteString) {
        synchronized(lock) {
            if (retired || closing || remoteClose != null) return
            queue.filter { it.opcode == 10 }.forEach { queue.remove(it); queuedBytes -= it.bytes.size; queuedFrames-- }
            queue.addFirst(Outbound(10,payload)); queuedBytes += payload.size; queuedFrames++
            drain()
        }
    }
    override fun onReadPong(payload: ByteString) {}
    override fun onReadClose(code: Int, reason: String) {
        val replyCode = if (code == 1005) 1000 else code
        synchronized(lock) { remoteClose = replyCode to reason }
        listener.onClosing(this,replyCode,reason)
        synchronized(lock) { closeNotified = true }
        close(replyCode,reason)
        if (synchronized(lock) { closeSent }) finish(null)
    }
    private fun start() {
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = finish(e)
            override fun onResponse(call: Call, response: Response) {
                val exchange = response.exchange
                var acquired = false
                var reader: WebSocketReader? = null
                try {
                    val accept = (key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encodeUtf8().sha1().base64()
                    if (response.code != 101 || !response.header("Connection").equals("Upgrade",true)
                        || !response.header("Upgrade").equals("websocket",true)
                        || response.header("Sec-WebSocket-Accept") != accept || exchange == null
                        || response.header("Sec-WebSocket-Extensions") != null) throw ProtocolException("websocket_upgrade_rejected")
                    val raw = exchange.newWebSocketStreams()
                    acquired = true
                    val transportSocket = exchange.connection.socket()
                    configureTcp(transportSocket)
                    runCatching { android.util.Log.i("RelayIndependent", "websocket.sendBuffer bytes=${transportSocket.sendBufferSize}") }
                    synchronized(lock) {
                        if (retired) { raw.close(); return }
                        streams = raw
                        localAddress = exchange.connection.socket().localAddress
                        raw.sink.timeout().timeout(10,TimeUnit.SECONDS)
                        writer = WebSocketWriter(true,raw.sink,random,false,false,Long.MAX_VALUE)
                        reader = WebSocketReader(true,RelayWebSocketFrameSource(raw.source).buffer(),this@BoundedRelayWebSocket,false,false)
                        drain()
                    }
                    listener.onOpen(this@BoundedRelayWebSocket,response)
                    while (synchronized(lock) { !retired && remoteClose == null }) reader!!.processNextFrame()
                } catch (error: Exception) { finish(error,if (acquired) null else response) }
                finally {
                    reader?.close()
                    if (!acquired) { response.close(); exchange?.webSocketUpgradeFailed() }
                }
            }
        })
    }
    companion object {
        private const val MAX_QUEUE_BYTES = 2 * 1024 * 1024L
        private fun interactiveTcp(socket: java.net.Socket) {
            socket.tcpNoDelay = true
            val applied = runCatching {
                android.os.ParcelFileDescriptor.fromSocket(socket)!!.use { descriptor ->
                    android.system.Os.setsockoptInt(descriptor.fileDescriptor, android.system.OsConstants.IPPROTO_TCP,
                        25, 8 * 1024)
                }
            }.isSuccess
            if (!applied) socket.sendBufferSize = 32 * 1024
            runCatching { android.util.Log.i("RelayIndependent", "websocket.notsentLowat applied=$applied") }
        }
        private val deadlines = Executors.newSingleThreadScheduledExecutor { job -> Thread(job,"Relay WebSocket deadlines").apply { isDaemon = true } }
        fun connect(client: OkHttpClient, request: Request, listener: WebSocketListener,
            configureTcp: (java.net.Socket) -> Unit = ::interactiveTcp, written: (WebSocket) -> Unit = {}): WebSocket =
            BoundedRelayWebSocket(client,request,listener,written,configureTcp).also { it.start() }
    }
}
