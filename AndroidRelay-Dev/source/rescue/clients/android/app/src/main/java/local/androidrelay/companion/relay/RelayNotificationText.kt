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
        RelayNotificationTextSource.PAIRING_REQUIRED -> UiText.text("Mac에서 이 휴대폰을 다시 연결해 주세요")
        RelayNotificationTextSource.CONNECTION_STATUS -> status
    }
}
