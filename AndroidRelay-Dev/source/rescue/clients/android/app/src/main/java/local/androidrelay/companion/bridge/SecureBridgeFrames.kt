package local.androidrelay.companion.bridge

import java.io.DataInputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer

object SecureBridgeFrames {
    const val MAXIMUM_FRAME_BYTES = 737336
    private const val SINGLE_WRITE_BYTES = 65536
    fun read(input: InputStream, maximum: Int = MAXIMUM_FRAME_BYTES, firstByte: Int = input.read()): ByteArray? {
        if (firstByte == -1) return null
        val data = DataInputStream(input)
        val header = ByteArray(3)
        data.readFully(header)
        val length = (firstByte.toLong() shl 24) or ((header[0].toLong() and 255) shl 16) or
            ((header[1].toLong() and 255) shl 8) or (header[2].toLong() and 255)
        require(length in 8..maximum.toLong()) { "size" }
        return ByteArray(length.toInt()).also { data.readFully(it) }
    }
    fun write(output: OutputStream, frame: ByteArray, maximum: Int = MAXIMUM_FRAME_BYTES) {
        require(frame.size in 8..maximum) { "size" }
        val together = frame.size <= SINGLE_WRITE_BYTES
        val header = ByteBuffer.allocate(if (together) 4 + frame.size else 4).putInt(frame.size)
        if (together) header.put(frame)
        output.write(header.array())
        if (!together) output.write(frame)
        output.flush()
    }
}
