package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlOutputDevice
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.maccontrol.MacMediaPlayer

internal object MacMediaPresentation {
    const val NOTHING = "재생 중인 것이 없어요"

    fun activePlayer(players: List<MacMediaPlayer>): MacMediaPlayer? {
        val visible = players.filter { it.error == null && (!it.title.isNullOrBlank() || it.commands != null) }
        val denied = players.filter { it.error == MacControlRemoteError.PERMISSION_DENIED }
        return visible.firstOrNull { it.playing == true }
            ?: denied.firstOrNull { it.playing == true && !it.title.isNullOrBlank() }
            ?: visible.firstOrNull() ?: denied.firstOrNull()
    }

    fun initialPlayer(players: List<MacMediaPlayer>) = activePlayer(players)
        ?: players.firstOrNull { it.error == null } ?: players.firstOrNull()

    fun app(player: MacMediaPlayer): String = if (player.id == "com.apple.Music") UiText.text("음악") else player.name

    fun title(player: MacMediaPlayer): String = player.title?.takeIf { it.isNotBlank() } ?: app(player)

    fun status(failure: String?, connected: Boolean, supported: Boolean, loaded: Boolean, player: MacMediaPlayer?): String? {
        val key = when {
            !connected -> "Mac 연결 필요"
            !supported -> "Mac 앱 업데이트 필요"
            failure != null -> return failure
            player == null -> if (loaded) NOTHING else "미디어 상태 확인 중"
            else -> when (player.error) {
                null -> return null
                MacControlRemoteError.PERMISSION_DENIED -> "Mac 설정에서 미디어 자동화 권한을 허용해 주세요"
                MacControlRemoteError.UNSUPPORTED -> "Mac에서 이 미디어 앱을 열어 주세요"
                else -> "이 미디어 앱은 지금 제어할 수 없어요"
            }
        }
        return UiText.text(key)
    }

    fun clock(seconds: Double): String {
        val whole = seconds.toLong().coerceAtLeast(0)
        val rest = "%02d".format(whole % 60)
        return if (whole < 3_600) "${whole / 60}:$rest" else "${whole / 3_600}:${"%02d".format(whole / 60 % 60)}:$rest"
    }
}

internal class MacMediaOutputs {
    enum class Mode { NONE, LOADING, LIST, FAILED }

    var mode = Mode.NONE
        private set
    var devices: List<MacControlOutputDevice> = emptyList()
        private set
    var selected: String? = null
        private set
    var changing = false
        private set
    var refused = false
        private set
    private var revision: String? = null
    private var route = ""
    private var asked = false
    private var settling = false
    private var wanted: String? = null

    fun open() { asked = false }

    fun observe(state: MacControlUiState): Boolean {
        val usable = state.connected && state.supported && state.audioOutputSupported == true
        if (!usable || state.connectionToken != route) {
            route = if (usable) state.connectionToken else ""
            mode = Mode.NONE
            devices = emptyList()
            selected = null
            revision = null
            changing = false
            refused = false
            asked = false
            settling = false
            wanted = null
            if (!usable) return false
        }
        changing = MacControlAction.SET_AUDIO_OUTPUT in state.busy
        val reading = MacControlAction.GET_AUDIO_OUTPUTS in state.busy
        if (state.audioOutputs.isNotEmpty() && state.outputRevision != null) {
            devices = state.audioOutputs
            selected = state.selectedOutputID
            revision = state.outputRevision
            mode = Mode.LIST
            val refresh = !asked && !reading && !changing
            asked = true
            val chosen = wanted
            if (chosen == null || changing) {
                settling = refresh
                return refresh
            }
            wanted = null
            refused = selected != chosen
            settling = refused
            return refused
        }
        if (!asked) {
            asked = true
            settling = true
            mode = Mode.LOADING
            return true
        }
        if (reading) {
            settling = false
            if (devices.isEmpty()) mode = Mode.LOADING
        } else if (settling) settling = false
        else {
            devices = emptyList()
            mode = Mode.FAILED
        }
        return false
    }

    fun choose(id: String): String? {
        if (changing || id == selected) return null
        wanted = id
        refused = false
        return revision
    }
}
