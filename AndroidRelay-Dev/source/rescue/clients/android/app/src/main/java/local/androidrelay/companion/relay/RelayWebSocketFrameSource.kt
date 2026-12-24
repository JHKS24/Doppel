package local.androidrelay.companion.relay

import okio.Buffer
import okio.BufferedSource
import okio.Source
import java.io.EOFException
import java.net.ProtocolException

internal class RelayWebSocketFrameSource(private val upstream: BufferedSource) : Source {
    private val header = Buffer()
    private var remaining = 0L
    private var messageOpcode = 0
    private var messageBytes = 0L
    private var fragments = 0

    override fun timeout() = upstream.timeout()
    override fun close() = upstream.close()
    override fun read(sink: Buffer, byteCount: Long): Long {
        require(byteCount >= 0)
        if (byteCount == 0L) return 0
        if (header.size == 0L && remaining == 0L) readHeader()
        if (header.size != 0L) return header.read(sink, minOf(byteCount, header.size))
        val count = upstream.read(sink, minOf(byteCount, remaining, 8192))
        if (count < 0) throw EOFException()
        remaining -= count
        return count
    }
    private fun readHeader() {
        val first = upstream.readByte().toInt() and 255
        val second = upstream.readByte().toInt() and 255
        val final = first and 128 != 0
        val opcode = first and 15
        if (first and 112 != 0 || second and 128 != 0) invalid()
        header.writeByte(first).writeByte(second)
        val encoded = second and 127
        val length = when (encoded) {
            126 -> (upstream.readShort().toInt() and 65535).toLong().also { header.writeShort(it.toInt()) }
            127 -> upstream.readLong().also { header.writeLong(it) }
            else -> encoded.toLong()
        }
        if (length < 0 || (encoded == 126 && length < 126) || (encoded == 127 && length < 65536)) invalid()
        when (opcode) {
            8, 9, 10 -> if (!final || length > 125) invalid()
            0, 1, 2 -> {
                if (opcode == 0) { if (messageOpcode == 0) invalid() }
                else {
                    if (messageOpcode != 0) invalid()
                    messageOpcode = opcode; messageBytes = 0; fragments = 0
                }
                val maximum = if (messageOpcode == 1) MAX_TEXT_BYTES else MAX_BINARY_BYTES
                if (length > maximum || messageBytes > maximum - length || ++fragments > MAX_FRAGMENTS) {
                    throw RelayWebSocketSizeException()
                }
                messageBytes += length
                if (final) { messageOpcode = 0; messageBytes = 0; fragments = 0 }
            }
            else -> invalid()
        }
        remaining = length
    }
    private fun invalid(): Nothing = throw ProtocolException("invalid_websocket_frame")
    companion object {
        const val MAX_BINARY_BYTES = 737_336L
        const val MAX_TEXT_BYTES = 1024L
        const val MAX_FRAGMENTS = 1024
    }
}
internal class RelayWebSocketSizeException : ProtocolException("websocket_size")
