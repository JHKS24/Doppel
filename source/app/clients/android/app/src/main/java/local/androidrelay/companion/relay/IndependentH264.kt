package local.androidrelay.companion.relay

import java.nio.ByteBuffer

internal object IndependentH264 {
    const val FORMAT = "relay-video-core-v1"
    const val CAPABILITY = "independentVideoV1"
    const val MAX_FRAME = 4 * 1024 * 1024
    data class AccessUnit(val avcc: ByteArray, val keyframe: Boolean)
    fun parameterSets(physicalWidth: Int, physicalHeight: Int, vararg csd: ByteArray): ByteArray {
        require(physicalWidth in 64..8192 && physicalHeight in 64..8192) { "geometry" }
        val units = csd.flatMap { units(it) }
        val sps = units.single { (it[0].toInt() and 31) == 7 }
        val pps = units.single { (it[0].toInt() and 31) == 8 }
        require(sps.size >= 4 && sps[1].toInt() and 255 == 66) { "unsupported_codec" }
        require(sps.size in 1..16300 && pps.size in 1..16300 && sps.size + pps.size <= 32676) { "size" }
        return ByteBuffer.allocate(28 + sps.size + pps.size)
            .put("IVH1".toByteArray(Charsets.US_ASCII)).putShort(1).putShort(0)
            .putInt(physicalWidth).putInt(physicalHeight).putShort(2).putShort(0)
            .putInt(sps.size).put(sps).putInt(pps.size).put(pps).array()
    }
    fun accessUnit(bytes: ByteArray): AccessUnit {
        require(bytes.size in 1..MAX_FRAME) { "size" }
        val nals = units(bytes)
        require(nals.isNotEmpty() && nals.sumOf { it.size + 4 } <= MAX_FRAME) { "size" }
        val result = ByteBuffer.allocate(nals.sumOf { it.size + 4 })
        nals.forEach { result.putInt(it.size).put(it) }
        return AccessUnit(result.array(), nals.any { (it[0].toInt() and 31) == 5 })
    }
    private fun units(bytes: ByteArray): List<ByteArray> =
        split(bytes, { it[0].toInt() and 0x80 == 0 && it[0].toInt() and 31 in 1..23 }) { it[0].toInt() and 0x80 == 0 && it[0].toInt() and 31 in 1..23 }
    internal fun split(bytes: ByteArray, raw: (ByteArray) -> Boolean, valid: (ByteArray) -> Boolean): List<ByteArray> {
        require(bytes.isNotEmpty() && bytes.size <= MAX_FRAME) { "size" }
        fun prefix(at: Int): Int = when {
            at + 4 <= bytes.size && bytes[at] == 0.toByte() && bytes[at + 1] == 0.toByte() &&
                bytes[at + 2] == 0.toByte() && bytes[at + 3] == 1.toByte() -> 4
            at + 3 <= bytes.size && bytes[at] == 0.toByte() && bytes[at + 1] == 0.toByte() && bytes[at + 2] == 1.toByte() -> 3
            else -> 0
        }
        val nals = mutableListOf<ByteArray>()
        if (prefix(0) > 0) {
            var start = prefix(0); var at = start
            while (at < bytes.size) {
                val length = prefix(at)
                if (length > 0) {
                    require(at > start) { "invalid" }
                    nals.add(bytes.copyOfRange(start, at)); start = at + length; at = start
                } else at++
            }
            require(start < bytes.size) { "invalid" }; nals.add(bytes.copyOfRange(start, bytes.size))
        } else if (raw(bytes)) {
            nals.add(bytes.copyOf())
        } else {
            val input = ByteBuffer.wrap(bytes)
            while (input.hasRemaining()) {
                require(input.remaining() >= 4) { "invalid" }
                val count = input.int
                require(count in 1..input.remaining()) { "invalid" }
                nals.add(ByteArray(count).also(input::get))
            }
        }
        require(nals.size <= 1024 && nals.all { it.isNotEmpty() && valid(it) }) { "invalid" }
        return nals
    }
}
