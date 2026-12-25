package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText

enum class RelayNotificationTextSource { CONNECTED_MAC, PAIRING_REQUIRED, CONNECTION_STATUS }

object RelayNotificationText {
    fun source(connection: RelayConnectionState): RelayNotificationTextSource = when (connection.phase) {
        RelayConnectionPhase.CONNECTED -> RelayNotificationTextSource.CONNECTED_MAC
        RelayConnectionPhase.AUTHENTICATION_REQUIRED -> RelayNotificationTextSource.PAIRING_REQUIRED
        else -> RelayNotificationTextSource.CONNECTION_STATUS
    }

    fun title(connection: RelayConnectionState, status: String, macName: String): String = when (source(connection)) {
        RelayNotificationTextSource.CONNECTED_MAC -> macName.ifBlank { "Mac" }
        RelayNotificationTextSource.PAIRING_REQUIRED -> UiText.text("Mac에서 이 폰을 다시 페어링해 주세요")
        RelayNotificationTextSource.CONNECTION_STATUS -> status
    }

    fun several(total: Int, connected: Int): String =
        if (connected == 0) UiText.format("Mac {0}대와 연결이 끊겼어요", total) else UiText.format("Mac {0}대 중 {1}대 연결됨", total, connected)
}
