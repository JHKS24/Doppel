package local.androidrelay.companion.relay

import java.util.ArrayDeque

internal class IndependentDecoderInputQueue(private val submit: (Int, Frame) -> Unit) {
    data class Frame(val bytes: ByteArray, val pts: Long, val keyframe: Boolean)
    private val buffers = ArrayDeque<Int>()
    private val frames = ArrayDeque<Frame>()
    private var bytes = 0
    fun offer(frame: Frame): Boolean {
        if (frames.size >= 3 || frame.bytes.size > IndependentH264.MAX_FRAME - bytes) return false
        frames.addLast(frame); bytes += frame.bytes.size
        drain()
        return true
    }
    fun available(index: Int) { buffers.addLast(index); drain() }
    private fun drain() {
        while (buffers.isNotEmpty() && frames.isNotEmpty()) {
            val frame = frames.removeFirst(); bytes -= frame.bytes.size
            submit(buffers.removeFirst(), frame)
        }
    }
    fun discardFrames() { frames.clear(); bytes = 0 }
    fun clear() { buffers.clear(); discardFrames() }
}
