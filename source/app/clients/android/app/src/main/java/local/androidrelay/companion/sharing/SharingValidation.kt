package local.androidrelay.companion.sharing

import java.util.UUID

object SharingValidation {
    const val SCHEMA_VERSION = 1
    const val MAX_CLIPBOARD_BYTES = local.androidrelay.companion.product.ProtocolLimits.MAX_CLIPBOARD_BYTES

    fun transferName(value: String): String = name(java.text.Normalizer.normalize(value, java.text.Normalizer.Form.NFC))

    fun id(value: String): String {
        val parsed = UUID.fromString(value)
        require(parsed.toString().equals(value, ignoreCase = true)) { "Invalid identifier" }
        return parsed.toString()
    }

    fun name(value: String): String {
        require(value.isNotEmpty() && value != "." && value != "..")
        require(value.toByteArray(Charsets.UTF_8).size <= 240)
        require(value.none { it == '/' || it == '\\' || it == ':' || Character.isISOControl(it) })
        return value
    }

    fun hash(value: String): String {
        require(value.matches(Regex("[0-9a-f]{64}")))
        return value
    }

    internal class ClipboardTooLong : IllegalArgumentException("Clipboard too large")

    fun clipboard(value: String): String {
        if (value.toByteArray(Charsets.UTF_8).size > MAX_CLIPBOARD_BYTES) throw ClipboardTooLong()
        return value
    }
}
