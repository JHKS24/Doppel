package local.androidrelay.companion.relay

import java.nio.ByteBuffer

internal data class IndependentVideoConfiguration(val generation: Int, val width: Int, val height: Int,
    val physicalWidth: Int, val physicalHeight: Int, val sps: ByteArray, val pps: ByteArray) {
    companion object {
        fun decode(bytes: ByteArray, resource: String): IndependentVideoConfiguration {
            require(bytes.size in 94..32768 && resource.matches(Regex("[0-9a-f]{32}"))) { "invalid" }
            val wire = ByteBuffer.wrap(bytes)
            require(String(bytes, 0, 4, Charsets.US_ASCII) == "RVCF" && bytes[4] == 1.toByte() &&
                listOf(5, 6, 7, 38, 39, 60, 61, 62, 63).all { bytes[it] == 0.toByte() }) { "invalid" }
            require(bytes.copyOfRange(8, 24).joinToString("") { "%02x".format(it) } == resource && wire.getInt(24) == 1) { "permission" }
            val generation = wire.getInt(28)
            require(generation > 0 && wire.getInt(32) == generation && bytes[36] == 1.toByte() && bytes[37] == 0.toByte() &&
                wire.getInt(48) == 1_000_000 && wire.getInt(52) == IndependentH264.MAX_FRAME && wire.getInt(56) == bytes.size - 64) { "invalid" }
            val width = wire.getInt(40); val height = wire.getInt(44)
            require(width in 64..2560 && height in 64..2560 && width % 2 == 0 && height % 2 == 0) { "geometry" }
            wire.position(64)
            require(wire.int == 0x49564831 && wire.short.toInt() == 1 && wire.short.toInt() == 0) { "invalid" }
            val physicalWidth = wire.int; val physicalHeight = wire.int
            require(physicalWidth in 64..8192 && physicalHeight in 64..8192 && wire.short.toInt() == 2 && wire.short.toInt() == 0 &&
                kotlin.math.abs(width * physicalHeight - height * physicalWidth) <= 2 * maxOf(physicalWidth, physicalHeight)) { "geometry" }
            fun parameter(type: Int): ByteArray {
                require(wire.remaining() >= 4) { "size" }; val size = wire.int
                require(size in 1..16300 && wire.remaining() >= size) { "size" }
                val value = ByteArray(size).also(wire::get)
                require(value[0].toInt() and 0x80 == 0 && value[0].toInt() and 31 == type) { "invalid" }
                return value
            }
            val sps = parameter(7); val pps = parameter(8)
            require(!wire.hasRemaining() && sps.size >= 4 && sps[1].toInt() and 255 == 66) { "unsupported_codec" }
            return IndependentVideoConfiguration(generation, width, height, physicalWidth, physicalHeight, sps, pps)
        }
        fun annexB(avcc: ByteArray, keyframe: Boolean): ByteArray {
            require(avcc.size in 1..IndependentH264.MAX_FRAME) { "size" }
            val input = ByteBuffer.wrap(avcc); val output = ByteBuffer.allocate(avcc.size)
            var idr = false; var count = 0
            while (input.hasRemaining()) {
                require(input.remaining() >= 4) { "invalid" }; val size = input.int
                require(size in 1..input.remaining() && ++count <= 1024) { "invalid" }
                val nal = ByteArray(size).also(input::get); val type = nal[0].toInt() and 31
                require(nal[0].toInt() and 0x80 == 0 && type in 1..23) { "invalid" }
                idr = idr || type == 5; output.putInt(1).put(nal)
            }
            require(idr == keyframe && count > 0) { "invalid" }; return output.array()
        }
    }
}
