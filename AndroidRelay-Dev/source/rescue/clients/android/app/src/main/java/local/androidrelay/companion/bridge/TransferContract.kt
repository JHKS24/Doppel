package local.androidrelay.companion.bridge

import java.util.UUID

object TransferContract {
    const val MAX_CLIPBOARD_CHARACTERS = local.androidrelay.companion.product.ProtocolLimits.MAX_CLIPBOARD_BYTES
    const val MAX_FILE_BYTES = 2L * 1_024 * 1_024 * 1_024

    fun boundedClipboardText(value: String): String = if (value.toByteArray(Charsets.UTF_8).size <= MAX_CLIPBOARD_CHARACTERS) value else ""

    fun safeFileName(value: String): String {
        val leaf = value.substringAfterLast('/').substringAfterLast('\\')
        val cleaned = leaf.map { character ->
            if (character.code < 32 || character == ':' || character == '/' || character == '\\') '_' else character
        }.joinToString("").trim()
        val fallback = cleaned.takeUnless { it.isEmpty() || it == "." || it == ".." } ?: "file"
        return fallback.take(180)
    }

    fun isValidTransferID(value: String): Boolean = try {
        UUID.fromString(value).toString().equals(value, ignoreCase = true)
    } catch (_: IllegalArgumentException) {
        false
    }

    fun isValidSHA256(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
}
