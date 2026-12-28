package local.androidrelay.companion.product

import android.app.Activity
import android.app.Dialog
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlOutputDevice
import local.androidrelay.companion.maccontrol.MacControlUiState

internal class MacOutputPicker(private val activity: Activity, private val ui: ProductComponents) {
    private enum class Mode { LOADING, LIST, ERROR }

    private class Open(val dialog: Dialog, val content: LinearLayout, val epoch: Int) {
        var mode = Mode.LOADING
        var awaiting = true
        var sawBusy = false
        var revision: String? = null
        var selectionID: String? = null
        var failure: String? = null
        var renderedKey: Any? = null
    }

    private var last = MacControlUiState()
    private var epoch = 0
    private var wasReady = false
    private var open: Open? = null

    fun observe(state: MacControlUiState) {
        last = state
        val ready = state.connected && state.supported
        if (wasReady && !ready) epoch++
        wasReady = ready
        open?.let { update(it, state) }
    }

    fun dismiss() {
        open?.dialog?.dismiss()
        open = null
    }

    fun resume() { open?.takeUnless { it.awaiting }?.let(::request) }

    fun show(): String? {
        if (open != null) return null
        unavailable(last)?.let { return it }
        val content = ui.column()
        val dialog = ui.sheet(UiText.text("출력 장치"), content = content)
        val opened = Open(dialog, content, epoch)
        open = opened
        dialog.setOnDismissListener { if (open === opened) open = null }
        request(opened)
        return null
    }

    private fun request(p: Open) {
        p.mode = Mode.LOADING
        p.awaiting = true
        p.revision = null
        p.selectionID = null
        p.failure = null
        p.sawBusy = false
        MacControlClient.requestAudioOutputs()
        if (p.awaiting) {
            p.sawBusy = p.sawBusy || MacControlAction.GET_AUDIO_OUTPUTS in last.busy
            if (!p.sawBusy) {
                p.awaiting = false
                p.mode = Mode.ERROR
                p.failure = UiText.text("출력 장치를 불러오지 못했어요")
            }
        }
        render(p)
    }

    private fun choose(p: Open, device: MacControlOutputDevice) {
        val revision = p.revision
        if (open !== p || p.epoch != epoch || p.awaiting || revision == null || unavailable(last) != null || device.id == last.selectedOutputID) return
        p.awaiting = true
        p.selectionID = device.id
        p.failure = null
        p.sawBusy = false
        MacControlClient.setAudioOutput(device.id, revision)
        if (p.awaiting) {
            p.sawBusy = p.sawBusy || MacControlAction.SET_AUDIO_OUTPUT in last.busy
            if (!p.sawBusy) {
                p.awaiting = false
                p.mode = Mode.ERROR
                p.failure = UiText.text("출력 장치를 바꾸지 못했어요")
            }
        }
        render(p)
    }

    private fun update(p: Open, state: MacControlUiState) {
        if (p.epoch != epoch || !(state.connected && state.supported && state.audioOutputSupported == true)) {
            p.dialog.dismiss()
            return
        }
        if (p.awaiting) {
            if (busy(state)) p.sawBusy = true
            else if (p.sawBusy) {
                p.awaiting = false
                p.sawBusy = false
                val requested = p.selectionID
                val fresh = state.outputRevision
                p.selectionID = null
                if (confirmsSelection(state, requested)) {
                    p.mode = Mode.LIST
                    p.revision = fresh
                } else {
                    p.mode = Mode.ERROR
                    p.revision = null
                    p.failure = if (requested == null && fresh != null) "" else state.message
                }
            }
        }
        render(p)
    }

    private fun render(p: Open) {
        val state = last
        val message = if (p.mode == Mode.ERROR) p.failure.orEmpty() else ""
        val key = listOf(p.mode, p.awaiting, state.selectedOutputID, p.revision, message,
            if (p.mode == Mode.LIST) state.audioOutputs.map { it.id + "/" + it.name } else emptyList<String>())
        if (key == p.renderedKey) return
        p.renderedKey = key
        p.content.removeAllViews()
        when (p.mode) {
            Mode.LOADING -> p.content.addView(ui.line(UiText.text("Mac의 출력 장치를 불러오는 중이에요")))
            Mode.ERROR -> {
                p.content.addView(ui.line(message.ifBlank { UiText.text("출력 장치를 불러오지 못했어요") }))
                p.content.addView(ui.ghostButton(UiText.text("다시 시도")) { if (!p.awaiting) request(p) },
                    LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.theme.dp(16) })
            }
            Mode.LIST -> p.content.addView(ui.sheetRows().apply {
                state.audioOutputs.forEach { device ->
                    val selected = device.id == state.selectedOutputID
                    val row = ui.choiceRow(device.name, selected) { if (selected) p.dialog.dismiss() else if (!p.awaiting) choose(p, device) }
                    row.pressable(selected || !p.awaiting)
                    addView(ui.enabled(row, !p.awaiting || selected))
                }
            })
        }
    }

    companion object {
        private fun busy(state: MacControlUiState) =
            MacControlAction.GET_AUDIO_OUTPUTS in state.busy || MacControlAction.SET_AUDIO_OUTPUT in state.busy

        fun unavailable(state: MacControlUiState): String? = when {
            !state.connected -> UiText.text("Mac 연결 필요")
            !state.supported -> UiText.text("지원 안 됨")
            state.audioOutputSupported == null ->
                if (state.lockSupported != null) UiText.text("이 Mac 앱을 업데이트하면 쓸 수 있어요") else UiText.text("확인 중")
            state.audioOutputSupported == false -> UiText.text("이 Mac은 지원하지 않아요")
            busy(state) -> UiText.text("처리 중")
            else -> null
        }

        fun chosen(state: MacControlUiState, previous: String? = null): String? =
            state.audioOutputs.firstOrNull { it.id == state.selectedOutputID }?.name
                ?: previous?.takeIf { state.selectedOutputID == null && busy(state) }

        fun confirmsSelection(state: MacControlUiState, requested: String?): Boolean =
            state.outputRevision != null && state.audioOutputs.isNotEmpty() &&
                (requested == null || state.selectedOutputID == requested)
    }
}
