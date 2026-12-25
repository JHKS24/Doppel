package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.MacBatteryState
import local.androidrelay.companion.product.ProductConnectionActions
import local.androidrelay.companion.relay.RelayConnectionPhase

internal data class V4HomeFace(
    val name: String,
    val line: String,
    val screen: Screen,
    val action: ProductConnectionActions.Action? = null,
    val choose: Boolean = false,
    val charge: String? = null,
    val spoken: String = line,
) {
    enum class Screen { AWAKE, CONNECTING, ASLEEP }

    val usable get() = screen == Screen.AWAKE

    fun blocked(): String = UiText.text(if (screen == Screen.CONNECTING) "연결하는 중이에요" else "Mac이 연결되면 쓸 수 있어요")

    companion object {
        const val ASKED_MS = 6_000L
        const val TRYING_MS = 15_000L
        const val CHOOSE = "연결할 Mac을 골라 주세요"

        fun connecting(phase: RelayConnectionPhase, sinceAsked: Long?, sinceOpened: Long): Boolean = when {
            phase == RelayConnectionPhase.HANDSHAKING -> true
            sinceAsked != null && sinceAsked < ASKED_MS -> true
            phase == RelayConnectionPhase.CONNECTING || phase == RelayConnectionPhase.POLICY -> minOf(sinceAsked ?: sinceOpened, sinceOpened) < TRYING_MS
            else -> false
        }

        fun settlesIn(phase: RelayConnectionPhase, sinceAsked: Long?, sinceOpened: Long): Long? {
            val asked = sinceAsked?.let { ASKED_MS - it } ?: 0
            val trying = if (phase == RelayConnectionPhase.CONNECTING || phase == RelayConnectionPhase.POLICY) TRYING_MS - minOf(sinceAsked ?: sinceOpened, sinceOpened) else 0
            return maxOf(asked, trying).takeIf { it > 0 && phase != RelayConnectionPhase.HANDSHAKING }
        }

        fun reason(phase: RelayConnectionPhase, away: Boolean, internet: Boolean, localOnly: Boolean): String? = when {
            phase == RelayConnectionPhase.AUTHENTICATION_REQUIRED -> UiText.text("Mac에서 이 폰을 다시 페어링해 주세요")
            localOnly -> null
            away && !internet -> UiText.text("인터넷으로 연결이 꺼져 있어요")
            phase == RelayConnectionPhase.NETWORK_WAIT -> UiText.text("인터넷에 연결되어 있지 않아요")
            phase == RelayConnectionPhase.WAITING_FOR_MAC -> UiText.text("Mac이 응답하지 않아요. Mac이 켜져 있는지 확인해 주세요")
            else -> null
        }

        private fun connected(name: String, state: String, power: MacBatteryState?): V4HomeFace {
            val battery = power?.chip() ?: return V4HomeFace(name, state, Screen.AWAKE)
            if (!power.charging) return V4HomeFace(name, UiText.format("{0}, 배터리 {1}", state, battery), Screen.AWAKE)
            val charge = "${power.percent}%"
            return V4HomeFace(name, UiText.format("{0}, {1} 충전 중", state, charge), Screen.AWAKE, charge = charge,
                spoken = listOfNotNull(state, power.description()).joinToString(", "))
        }

        fun of(saved: Boolean, name: String, frame: ProductConnectionActions.Frame, power: MacBatteryState?, connecting: Boolean, reason: String?, choose: Boolean = false): V4HomeFace {
            val state = frame.state
            val action = ProductConnectionActions.actions(state).first()
            return when {
                state == ProductConnectionActions.State.CONNECTED -> connected(name, frame.display.text, power)
                !saved && state != ProductConnectionActions.State.OFF -> V4HomeFace(name, UiText.text("아직 연결한 Mac이 없어요"), Screen.ASLEEP)
                state == ProductConnectionActions.State.WAITING && choose -> V4HomeFace(name, UiText.text(CHOOSE), Screen.ASLEEP, action, choose = true)
                state == ProductConnectionActions.State.WAITING && connecting ->
                    V4HomeFace(name, UiText.text("연결하는 중"), Screen.CONNECTING)
                state == ProductConnectionActions.State.WAITING -> V4HomeFace(name, reason ?: frame.display.text, Screen.ASLEEP, action)
                else -> V4HomeFace(name, frame.display.text, Screen.ASLEEP, action)
            }
        }
    }
}
