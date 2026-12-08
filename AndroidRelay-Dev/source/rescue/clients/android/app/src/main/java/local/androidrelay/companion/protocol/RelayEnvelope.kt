package local.androidrelay.companion.protocol

enum class RelayMessageKind(val wireValue: String) {
    HELLO("hello"),
    HELLO_ACKNOWLEDGED("helloAcknowledged"),
    PEER_SIGNAL("peerSignal"),
    SCREEN_SIGNAL("screenSignal"),
    DEVICE_STATE("deviceState"),
    NOTIFICATION_SNAPSHOT("notificationSnapshot"),
    NOTIFICATION_POSTED("notificationPosted"),
    NOTIFICATION_REMOVED("notificationRemoved"),
    NOTIFICATION_COMMAND("notificationCommand"),
    MESSAGE_THREADS("messageThreads"),
    MESSAGES("messages"),
    SEND_MESSAGE("sendMessage"),
    CALL_EVENT("callEvent"),
    CALL_COMMAND("callCommand"),
    CALL_HISTORY("callHistory"),
    CONTACT_SEARCH("contactSearch"),
    APP_LIST("appList"),
    LAUNCH_APP("launchApp"),
    PHOTO_INDEX("photoIndex"),
    FILE_OFFER("fileOffer"),
    FILE_CHUNK("fileChunk"),
    FILE_COMPLETED("fileCompleted"),
    CLIPBOARD("clipboard"),
    MEDIA_STATE("mediaState"),
    MEDIA_COMMAND("mediaCommand"),
    PRODUCT_REQUEST("productRequest"),
    PRODUCT_REPLY("productReply"),
    PRODUCT_STATUS("productStatus"),
    MAC_CONTROL_REQUEST("macControlRequest"),
    MAC_CONTROL_REPLY("macControlReply"),
    TUNNEL_OPEN("tunnelOpen"),
    TUNNEL_DATA("tunnelData"),
    TUNNEL_CLOSE("tunnelClose"),
    TUNNEL_STATUS("tunnelStatus"),
    ERROR("error");

    companion object {
        fun fromWire(value: String): RelayMessageKind? = entries.firstOrNull { it.wireValue == value }
    }
}

data class RelayEnvelope(
    val version: Int,
    val id: String,
    val sentAtEpochMilliseconds: Long,
    val replyTo: String?,
    val kind: RelayMessageKind,
    val payloadBase64: String,
) {
    fun validate(): Boolean =
        version == CURRENT_VERSION &&
            id.length in 1..128 &&
            id.all(::isWireIDCharacter) &&
            sentAtEpochMilliseconds >= 0 &&
            (replyTo == null || (replyTo.length in 1..128 && replyTo.all(::isWireIDCharacter))) &&
            payloadBase64.length <= MAX_CONTROL_PAYLOAD_BASE64

    companion object {
        const val CURRENT_VERSION = 1
        const val MAX_CONTROL_PAYLOAD_BASE64 = 1_398_104

        private fun isWireIDCharacter(character: Char): Boolean =
            character in 'a'..'z' ||
                character in 'A'..'Z' ||
                character in '0'..'9' ||
                character == '.' ||
                character == '_' ||
                character == '-'
    }
}

@JvmInline
value class PairingCode private constructor(val value: String) {
    override fun toString(): String = "${value.take(3)} ${value.takeLast(3)}"

    companion object {
        fun parse(input: String): PairingCode? {
            val normalized = input.filter(Char::isDigit)
            return normalized.takeIf { value ->
                value.length == 6 && value.all { it in '0'..'9' }
            }?.let(::PairingCode)
        }
    }
}
