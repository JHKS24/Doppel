package local.androidrelay.companion.adb

import org.json.JSONObject
import java.nio.ByteBuffer
import java.util.UUID

internal object RetainedShellProtocol {
    const val CAPTURE = 1
    const val GUARD = 2
    const val GUARD_RELEASE = 3
    const val WAKE = 4
    const val CLIPBOARD = 5
    fun apk(value: String): String {
        require(value.matches(Regex("/data/app/[A-Za-z0-9_./=+~\\-]+/base\\.apk"))) { "invalid" }
        return value
    }
    fun nonce(value: String) { require(value.matches(Regex("[0-9a-f]{64}"))) { "invalid" } }
    fun child(value: String): Long {
        require(value.matches(Regex("[1-9][0-9]{0,18}"))) { "invalid" }
        return value.toLong().also { require(it > 0) { "invalid" } }
    }
    fun bootstrap(apk: String, nonce: String, ownerUid: Int): String {
        apk(apk); nonce(nonce); require(ownerUid >= 10000) { "owner_only" }
        return "CLASSPATH='$apk' /system/bin/nohup /system/bin/setsid -w /system/bin/app_process / " +
            "local.androidrelay.companion.adb.RetainedShellMain '$apk' '$nonce' '$ownerUid' </dev/null 2>&1 & child=\$!; wait \$child"
    }
    fun argv(apk: String, operation: Int): List<String> {
        apk(apk)
        return when (operation) {
            CAPTURE -> listOf("/system/bin/app_process", "/", "local.androidrelay.companion.relay.GatewayShellMain", apk)
            GUARD, GUARD_RELEASE -> listOf("/system/bin/app_process", "/", "local.androidrelay.companion.guard.shell.GuardGatewayShellMain")
            CLIPBOARD -> listOf("/system/bin/app_process", "/", "local.androidrelay.companion.clipboard.NativeClipboardMain", "--retained")
            WAKE -> listOf("/system/bin/input", "keyevent", "224")
            else -> error("unsupported_operation")
        }
    }
    fun validate(operation: Int, input: ByteArray) {
        if (operation == WAKE) { require(input.isEmpty()) { "invalid" }; return }
        if (operation == CLIPBOARD) {
            require(input.size == 64) { "size" }; nonce(String(input, Charsets.US_ASCII)); return
        }
        require(operation in CAPTURE..GUARD_RELEASE) { "unsupported_operation" }
        val max = if (operation == CAPTURE) 4096 else 1024
        require(input.size in 5..(max + 4) && ByteBuffer.wrap(input).int == input.size - 4) { "size" }
        val value = JSONObject(String(input, 4, input.size - 4, Charsets.UTF_8))
        fun keys(vararg names: String) { require(value.keys().asSequence().toSet() == names.toSet()) { "invalid" } }
        fun hex(key: String, length: Int) { require(value.getString(key).matches(Regex("[0-9a-f]{$length}"))) { "invalid" } }
        fun boolean(key: String) { require(value.get(key) is Boolean) { "invalid" } }
        fun number(key: String, range: IntRange) {
            val n = value.get(key)
            require(n is Int || n is Long) { "invalid" }
            require((n as Number).toLong() in range.first.toLong()..range.last.toLong()) { "invalid" }
        }
        if (operation == CAPTURE) {
            boolean("audioOnly")
            require(value.getString("scid").matches(Regex("[0-7][0-9a-f]{7}"))) { "invalid" }
            hex("sha256", 64); hex("gatewayToken", 64)
            if (value.getBoolean("audioOnly")) {
                keys("captureMode", "sampleRate", "channels", "scid", "audioOnly", "sha256", "gatewayToken")
                require(value.getString("captureMode") in setOf("device", "systemOutput", "microphone")) { "invalid" }
                number("sampleRate", 48000..48000); number("channels", 1..2)
                return
            }
            val base = setOf("maxSize", "maxFps", "bitRate", "codec", "audio", "guard", "scid", "audioOnly", "sha256", "gatewayToken")
            require(value.optString("media") != "relay-video-core-v1") { "unsupported_operation" }
            val realtime = value.optString("media") == "google-video-v1"
            val allowed = if (realtime) base + setOf("media", "captureToken") +
                (if (value.has("control")) setOf("control") else emptySet())
                else base + (if (value.has("initialBitRate")) setOf("initialBitRate") else emptySet())
            require(value.keys().asSequence().toSet() == allowed) { "invalid" }
            number("maxSize", 320..2560); number("maxFps", 1..60); number("bitRate", 64000..20000000)
            if (value.has("initialBitRate")) number("initialBitRate", 64000..value.getInt("bitRate"))
            boolean("audio"); boolean("guard")
            require(!value.getBoolean("guard")) { "permission" }
            require(value.getString("codec") in setOf("h264", "h265")) { "invalid" }
            if (realtime) {
                require(!value.getBoolean("audio") && value.getInt("maxFps") >= 5 && value.getInt("bitRate") >= 100000) { "invalid" }
                hex("captureToken", 64)
                if (value.has("control")) require(value.getString("control") == "google-c7-control-v1") { "invalid" }
            }
        } else {
            require(UUID.fromString(value.getString("session")).toString() == value.getString("session")) { "invalid" }
            if (operation == GUARD_RELEASE) {
                keys("session", "action")
                require(value.getString("action") in setOf("lock", "sleep")) { "invalid" }
            } else { keys("session", "gatewayToken", "physicalRoot"); hex("gatewayToken", 64); boolean("physicalRoot") }
        }
    }
}
