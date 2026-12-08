package local.androidrelay.companion.relay

import local.androidrelay.companion.protocol.RelayMessageKind

internal object RelayGoogleControlContract {
    const val LABEL = "ar-control-v1"
    const val PROTOCOL = "ar-control-v1"
    const val MAXIMUM_FRAME_BYTES = 64 * 1024

    fun validGeneration(value: String): Boolean =
        value.length == 36 && runCatching { java.util.UUID.fromString(value) }.isSuccess

    fun validToken(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }

    fun permits(kind: RelayMessageKind): Boolean = kind in setOf(
        RelayMessageKind.TUNNEL_OPEN,
        RelayMessageKind.TUNNEL_DATA,
        RelayMessageKind.TUNNEL_CLOSE,
        RelayMessageKind.TUNNEL_STATUS,
    )
}

internal interface RelayGoogleControlTransport {
    val generation: String
    val token: String
    fun isOpen(): Boolean
    fun bufferedAmount(): Long
    fun send(frame: ByteArray): Boolean
    fun failed(reason: String)
}
