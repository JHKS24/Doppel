package local.androidrelay.companion.relay

import local.androidrelay.companion.RelayIdentity
import local.androidrelay.companion.product.ProtocolLimits

import local.androidrelay.companion.protocolv2.*
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.CodingErrorAction
import java.util.Base64

internal object GatewayProtocol {
    fun errorCode(error: Exception): V2ErrorCode =
        if (error.message == "already_active") V2ErrorCode.BUSY else V2RefusalNames.shared(error.message)
    const val MAX_CONTROL = 2048
    private const val MAX_PASTE = ProtocolLimits.MAX_CLIPBOARD_BYTES
    const val MAX_MEDIA = 32768
    class MediaEncoder(resource: String) {
        private val resourceBytes: ByteArray
        init {
            require(resource.length == 32 && resource.all { it in '0'..'9' || it in 'a'..'f' })
            resourceBytes = ByteArray(16) { index ->
                ((resource[index * 2].digitToInt(16) shl 4) or resource[index * 2 + 1].digitToInt(16)).toByte()
            }
        }
        fun encode(lane: Int, sequence: Long, end: Boolean, bytes: ByteArray): ByteArray {
            require(lane in 0..2 && sequence >= 0)
            require(bytes.size <= MAX_MEDIA && (if (end) bytes.isEmpty() else bytes.isNotEmpty()))
            return ByteBuffer.allocate(26 + bytes.size).order(ByteOrder.BIG_ENDIAN)
                .put(resourceBytes).put(lane.toByte()).put(if (end) 1.toByte() else 0.toByte())
                .putLong(sequence).put(bytes).array()
        }
    }
    data class Media(val resource: String, val lane: Int, val sequence: Long, val end: Boolean, val bytes: ByteArray) {
        fun encode(): ByteArray = MediaEncoder(resource).encode(lane, sequence, end, bytes)
    }
    fun media(bytes: ByteArray): Media {
        require(bytes.size in 26..(26 + MAX_MEDIA)) { "size" }
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
        val id = ByteArray(16).also(buffer::get).joinToString("") { "%02x".format(it) }
        val lane = buffer.get().toInt(); val flags = buffer.get().toInt(); val sequence = buffer.long
        require(lane in 0..2 && flags in 0..1 && sequence >= 0) { "invalid" }
        val data = ByteArray(buffer.remaining()).also(buffer::get)
        require(if (flags == 1) data.isEmpty() else data.isNotEmpty()) { "invalid" }
        return Media(id, lane, sequence, flags == 1, data)
    }

    fun validate(command: V2GatewayOperation) {
        val p = command.parameters
        fun keys(vararg names: String) { require(p.keys == names.toSet()) { "invalid" } }
        fun number(key: String, range: IntRange) {
            val value = p[key]
            require(value is Number && value !is Float && value !is Double && value.toLong() in range.first.toLong()..range.last.toLong()) { "invalid" }
        }
        when (command.operation) {
            V2HelperOperation.SCREENSTART -> {
                require(command.resourceID == null) { "invalid" }
                PhoneScreenCapabilities.requireCapture(command)
                if (p["media"] == ResumableVideo.FORMAT) {
                    keys("maxSize", "maxFps", "bitRate", "codec", "audio", "guard", "media")
                    require(p["audio"] == false && p["guard"] == false) { "invalid" }
                } else if (p.containsKey("media") || p.containsKey("captureToken")) {
                    if (p.containsKey("captureBackend")) {
                        keys("maxSize", "maxFps", "bitRate", "codec", "audio", "guard", "media", "captureToken", "captureBackend")
                        require(p["captureBackend"] == "projection") { "invalid" }
                    } else if (p.containsKey("control")) {
                        keys("maxSize", "maxFps", "bitRate", "codec", "audio", "guard", "media", "captureToken", "control")
                        require(p["control"] == GatewayRealtimeControl.FORMAT) { "invalid" }
                    } else keys("maxSize", "maxFps", "bitRate", "codec", "audio", "guard", "media", "captureToken")
                    require(p["media"] == "google-video-v1" && p["audio"] == false && p["guard"] == false &&
                        (p["captureToken"] as? String)?.matches(Regex("[0-9a-f]{64}")) == true) { "invalid" }
                    number("maxFps", 5..60); number("bitRate", 100000..20000000)
                } else keys("maxSize", "maxFps", "bitRate", "codec", "audio", "guard")
                number("maxSize", 320..2560); number("maxFps", 1..60); number("bitRate", 64000..20000000)
                require(p["codec"] in setOf("h264", "h265") && p["audio"] is Boolean && p["guard"] is Boolean) { "invalid" }
            }
            V2HelperOperation.AUDIOSTART -> {
                require(command.resourceID == null) { "invalid" }
                keys("captureMode", "sampleRate", "channels")
                require(p["captureMode"] in setOf("device", "systemOutput", "microphone")) { "invalid" }
                number("sampleRate", 48000..48000); number("channels", 1..2)
            }
            V2HelperOperation.SCREENSTOP, V2HelperOperation.AUDIOSTOP -> {
                require(command.resourceID != null) { "invalid" }; keys()
            }
            V2HelperOperation.SCREENCONTROL -> {
                require(command.resourceID != null) { "invalid" }; keys("data")
                controlBytes(command)
            }
            V2HelperOperation.COMPANIONUPDATE -> {
                require(command.resourceID != null) { "invalid" }; keys("packageName", "versionCode", "sha256")
                require(p["packageName"] == RelayIdentity.packageName) { "permission" }
                number("versionCode", 1..Int.MAX_VALUE)
                require((p["sha256"] as? String)?.matches(Regex("[0-9a-f]{64}")) == true) { "invalid" }
            }
            V2HelperOperation.GUARDACQUIRE -> {
                keys("proof")
                require(if (command.resourceID == null) p["proof"] == "begin"
                    else p["proof"] in setOf("visible", "physical", "hidden")) { "invalid" }
            }
            V2HelperOperation.GUARDRENEW -> {
                require(command.resourceID != null) { "invalid" }; keys()
            }
            V2HelperOperation.GUARDRELEASE -> {
                require(command.resourceID != null) { "invalid" }; keys("action")
                require(p["action"] in setOf("show", "lock", "sleep")) { "invalid" }
            }
            V2HelperOperation.SCREENQUALITY -> {
                require(command.resourceID != null) { "invalid" }
                if (p.containsKey("maxSize")) { keys("bitRate", "maxSize"); number("maxSize", 320..2560) }
                else if (p.containsKey("requestKeyFrame")) { keys("bitRate", "requestKeyFrame"); require(p["requestKeyFrame"] == true) { "invalid" } }
                else keys("bitRate")
                number("bitRate", 64000..20000000)
            }
            V2HelperOperation.UPDATECLEANUP -> {
                require(command.resourceID != null) { "invalid" }; keys("scope")
                require(p["scope"] in setOf("staged", "legacy")) { "invalid" }
            }
            V2HelperOperation.PROVISION -> error("unsupported_operation")
        }
    }
    fun controlBytes(command: V2GatewayOperation): ByteArray {
        val encoded = command.parameters["data"] as? String ?: error("invalid")
        require(encoded.length in 4..((MAX_PASTE + 2) / 3 * 4)) { "size" }
        val bytes = Base64.getDecoder().decode(encoded)
        require(Base64.getEncoder().encodeToString(bytes) == encoded) { "invalid" }
        check(!isRetiredControl(bytes)) { "unsupported_operation" }
        validateControl(bytes)
        return bytes
    }

    fun isRetiredControl(bytes: ByteArray): Boolean = bytes.size >= 4 &&
        bytes[0] == 82.toByte() && bytes[1] == 73.toByte() && bytes[2] == 78.toByte() && bytes[3] == 49.toByte()

    fun validateControl(bytes: ByteArray) {
        val maximum = if (bytes.firstOrNull()?.toInt() == 9 && bytes.getOrNull(9)?.toInt() == 1) MAX_PASTE else MAX_CONTROL
        require(bytes.size in 1..maximum) { "size" }
        InputCoordinateTrace.unwrap(bytes)?.let { validateControl(it.touch); return }
        fun unsigned(offset: Int, count: Int): Long {
            require(offset + count <= bytes.size) { "invalid" }
            return (offset until offset + count).fold(0L) { n, i -> (n shl 8) or (bytes[i].toLong() and 255) }
        }
        fun text(offset: Int, length: Int) {
            require(offset + length == bytes.size) { "invalid" }
            Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes, offset, length))
        }
        val size = when (unsigned(0, 1).toInt()) {
            ScreenVideoSuspension.TYPE -> { require(unsigned(1, 1) in 0..1) { "invalid" }; 2 }
            0 -> { require(unsigned(1, 1) in 0..1 && unsigned(2, 4) <= 0xffff && unsigned(6, 4) <= 1000) { "invalid" }; 14 }
            1 -> { val n = unsigned(1, 4); require(n <= 300) { "size" }; text(5, n.toInt()); 5 + n.toInt() }
            2 -> { require(unsigned(1, 1) in setOf(0L, 1L, 2L, 3L, 5L, 6L, 7L, 9L, 10L, 11L, 12L)) { "invalid" }; 32 }
            3 -> 21
            4 -> { require(unsigned(1, 1) in 0..1) { "invalid" }; 2 }
            5, 6, 7, 11, 15, 17 -> 1
            8 -> { require(unsigned(1, 1) in 0..2) { "invalid" }; 2 }
            9 -> { require(unsigned(9, 1) in 0..1) { "invalid" }; val n = unsigned(10, 4); require(n <= maximum - 14) { "size" }; text(14, n.toInt()); 14 + n.toInt() }
            10 -> { require(unsigned(1, 1) in 0..1) { "invalid" }; 2 }
            12 -> { val n = unsigned(7, 1).toInt(); val d = unsigned(8 + n, 2); require(d <= 1024) { "size" }; 10 + n + d.toInt() }
            13 -> { val n = unsigned(3, 2); require(n <= 1024) { "size" }; 5 + n.toInt() }
            14 -> 3
            16 -> {
                val n = unsigned(1, 1).toInt(); text(2, n)
                require(String(bytes, 2, n, Charsets.UTF_8).matches(Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+"))) { "invalid" }
                2 + n
            }
            else -> error("unsupported_operation")
        }
        require(bytes.size == size) { "invalid" }
        if (bytes[0].toInt() in 2..3) {
            val offset = if (bytes[0].toInt() == 2) 10 else 1
            require(unsigned(offset + 8, 2) in 1..16384 && unsigned(offset + 10, 2) in 1..16384) { "invalid" }
        }
    }
}
