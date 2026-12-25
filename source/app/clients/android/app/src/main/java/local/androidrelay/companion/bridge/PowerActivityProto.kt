package local.androidrelay.companion.bridge

internal object PowerActivityProto {
    data class Activity(val lastActivityMilliseconds: Long, val awake: Boolean)
    fun parse(bytes: ByteArray): Activity? = runCatching {
        require(bytes.isNotEmpty() && bytes.size <= 256 * 1024)
        val root = Reader(bytes)
        var wakefulness = 0L
        var activity: Long? = null
        while (!root.done) {
            val tag = root.varint().toInt()
            when {
                tag == (3 shl 3) -> wakefulness = root.varint()
                tag == ((20 shl 3) or 2) -> {
                    val group = Reader(root.message())
                    var id = 0L
                    var ordinary: Long? = null
                    var noChange: Long? = null
                    while (!group.done) {
                        val field = group.varint().toInt()
                        when (field) {
                            6 shl 3 -> id = group.varint()
                            4 shl 3 -> ordinary = group.varint()
                            5 shl 3 -> noChange = group.varint()
                            else -> group.skip(field)
                        }
                    }
                    if (id == 0L && ordinary != null) activity = maxOf(ordinary, noChange ?: 0L)
                }
                else -> root.skip(tag)
            }
        }
        require(wakefulness in 0L..3L)
        Activity(requireNotNull(activity).also { require(it >= 0) }, wakefulness == 1L)
    }.getOrNull()

    private class Reader(private val bytes: ByteArray) {
        private var offset = 0
        val done get() = offset == bytes.size
        fun varint(): Long {
            var value = 0L
            for (shift in 0..63 step 7) {
                require(offset < bytes.size)
                val byte = bytes[offset++].toInt() and 255
                if (shift == 63) require(byte <= 1)
                value = value or ((byte and 127).toLong() shl shift)
                if (byte and 128 == 0) return value
            }
            error("invalid_varint")
        }
        fun message(): ByteArray {
            val length = varint()
            require(length in 0L..(bytes.size - offset).toLong())
            return bytes.copyOfRange(offset, offset + length.toInt()).also { offset += length.toInt() }
        }
        fun skip(tag: Int) {
            require(tag ushr 3 > 0)
            val count = when (tag and 7) {
                0 -> { varint(); 0L }
                1 -> 8L
                2 -> varint()
                5 -> 4L
                else -> error("invalid_wire_type")
            }
            require(count in 0L..(bytes.size - offset).toLong())
            offset += count.toInt()
        }
    }
}
