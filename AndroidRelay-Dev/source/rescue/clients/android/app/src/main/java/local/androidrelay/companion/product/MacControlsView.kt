package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.app.Activity
import android.app.Dialog
import android.view.Gravity
import android.view.View
import android.widget.CompoundButton
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlOutputDevice
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlUiState
import kotlin.math.roundToInt

internal class MacControlsView(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val fullPage: Boolean = false,
) : LinearLayout(activity) {
    private val status = ui.caption(UiText.text("Mac 상태 확인 중"))
    private lateinit var lockRow: View
    private val brightnessLabel = ui.body(UiText.text("화면 밝기, 확인 중"))
    private val brightness = SeekBar(activity).apply { max = 100; ProductSliderColors.apply(this, ui.theme) }
    private val volumeLabel = ui.body(UiText.text("소리, 확인 중"))
    private val volume = SeekBar(activity).apply { max = 100; ProductSliderColors.apply(this, ui.theme) }
    private lateinit var mute: CompoundButton
    private lateinit var muteRow: View
    private var applying = false
    private val observer: (MacControlUiState) -> Unit = ::applyState
    private lateinit var detailHeader: View
    private lateinit var detailBlock: LinearLayout
    private var detailExpanded = fullPage
    private lateinit var findRow: View
    private lateinit var outputRow: View
    private var lastState = MacControlUiState()
    private var connectionEpoch = 0
    private var sessionWasReady = false
    private var picker: OutputPicker? = null

    private fun TextView.showIfChanged(value: String) { if (text.toString() != value) text = value }

    init {
        orientation = VERTICAL
        if (!fullPage) {
            addView(ui.heading(UiText.text("Mac 제어")), LayoutParams(-1, -2).apply {
                topMargin = ui.theme.dp(20)
                bottomMargin = ui.theme.dp(7)
            })
        }
        addView(status, LayoutParams(-1, -2).apply { bottomMargin = ui.theme.dp(10) })
        if (local.androidrelay.companion.relay.ReverseScreenStatus.OFFERED) addView(ui.settingsGroup().apply {
            addView(ui.settingsRow("screen", UiText.text("Mac 화면 보기"), UiText.text("Mac에서 먼저 화면 공유 승인"),
                action = { activity.startActivity(android.content.Intent(activity, ReverseScreenViewerActivity::class.java)) }))
        })
        addView(ui.settingsGroup().apply {
            lockRow = ui.settingsRow(
                "power",
                UiText.text("Mac 잠그기"),
                UiText.text("확인 중"),
                action = { MacControlClient.lock() },
            )
            addView(lockRow)
            detailHeader = ui.settingsRow("media", UiText.text("밝기와 소리"), UiText.text("펼쳐서 조절해요"),
                action = { toggleDetail() })
            if (!fullPage) {
                addView(ui.groupDivider())
                addView(detailHeader)
            }
            mute = ui.toggle(false, UiText.text("Mac 음소거")) { value ->
                if (!applying) MacControlClient.setMuted(value)
            }
            muteRow = ui.settingsRow("media", UiText.text("음소거"), UiText.text("기본 출력 장치"), mute)
            detailBlock = ui.column().apply {
                visibility = if (fullPage) View.VISIBLE else View.GONE
                addView(ui.groupDivider())
                addView(sliderBlock(brightnessLabel, brightness))
                addView(ui.groupDivider())
                addView(sliderBlock(volumeLabel, volume))
                addView(ui.groupDivider())
                addView(muteRow)
            }
            addView(detailBlock)
            addView(ui.groupDivider())
            findRow = ui.settingsRow("notifications", UiText.text("Mac 찾기"), UiText.text("확인 중"), action = {
                if (lastState.findMacActive) MacControlClient.stopFindingMac() else MacControlClient.findMac()
            })
            addView(findRow)
            addView(ui.groupDivider())
            outputRow = ui.settingsRow("media", UiText.text("출력 장치"), UiText.text("확인 중"), action = { openOutputPicker() })
            addView(outputRow)
        })

        brightness.setOnSeekBarChangeListener(sliderListener(
            action = MacControlAction.SET_BRIGHTNESS,
            changed = { value, finished -> MacControlClient.setBrightness(value, finished) },
            label = { brightnessLabel.text = UiText.format("화면 밝기, {0}", percent(it)) },
        ))
        volume.setOnSeekBarChangeListener(sliderListener(
            action = MacControlAction.SET_VOLUME,
            changed = { value, finished -> MacControlClient.setVolume(value, finished) },
            label = { volumeLabel.text = UiText.format("소리, {0}", percent(it)) },
        ))
    }

    private var observing = false

    private fun startObserving() {
        if (observing) return
        observing = true
        MacControlClient.addListener(observer)
        MacControlClient.requestState()
    }

    private fun stopObserving() {
        if (!observing) return
        observing = false
        MacControlClient.flushSliders()
        MacControlClient.removeListener(observer)
        picker?.dialog?.dismiss()
        picker = null
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (windowVisibility == VISIBLE) startObserving()
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == VISIBLE && isAttachedToWindow) startObserving() else stopObserving()
    }

    override fun onDetachedFromWindow() {
        stopObserving()
        super.onDetachedFromWindow()
    }

    private fun sliderBlock(label: TextView, slider: SeekBar) = ui.column().apply {
        setPadding(ui.theme.dp(45), ui.theme.dp(12), 0, ui.theme.dp(10))
        addView(label)
        addView(slider, LayoutParams(-1, ui.theme.dp(42)).apply { topMargin = ui.theme.dp(4) })
    }

    private fun sliderListener(
        action: MacControlAction,
        changed: (Double, Boolean) -> Unit,
        label: (Double) -> Unit,
    ) = object : SeekBar.OnSeekBarChangeListener {
        override fun onProgressChanged(seekBar: SeekBar, progress: Int, fromUser: Boolean) {
            if (!fromUser || applying) return
            val value = progress / 100.0
            label(value)
            changed(value, false)
        }

        override fun onStartTrackingTouch(seekBar: SeekBar) = MacControlClient.beginSliderInteraction(action)
        override fun onStopTrackingTouch(seekBar: SeekBar) = changed(seekBar.progress / 100.0, true)
    }

    private fun toggleDetail() {
        detailExpanded = !detailExpanded
        detailBlock.visibility = if (detailExpanded) View.VISIBLE else View.GONE
        if (!detailExpanded) MacControlClient.flushSliders()
        applyState(lastState)
    }

    private fun applyState(state: MacControlUiState) {
        lastState = state
        applying = true
        try {
            val sessionReady = state.connected && state.supported
            if (sessionWasReady && !sessionReady) connectionEpoch++
            sessionWasReady = sessionReady
            status.showIfChanged(when {
                !state.connected -> UiText.text("Mac과 연결하면 쓸 수 있어요")
                !state.supported -> UiText.text("연결된 Mac이 아직 제어를 지원하지 않아요")
                else -> state.message
            })
            ui.enabled(lockRow, MacLockPresentation.ready(state))
            ui.rowSubtitle(lockRow)?.showIfChanged(MacLockPresentation.subtitle(state))
            applyFind(state, sessionReady)
            applyOutput(state, sessionReady)
            ui.rowSubtitle(detailHeader)?.showIfChanged(when {
                detailExpanded -> UiText.text("접으려면 눌러요")
                state.brightness != null && state.volume != null -> UiText.format("밝기 {0}, 소리 {1}",
                    percent(state.brightness), percent(state.volume))
                else -> UiText.text("펼쳐서 조절해요")
            })
            picker?.let { updatePicker(it, state) }
            if (!detailExpanded) return

            state.brightness?.let { value ->
                val progress = (value * 100).roundToInt().coerceIn(0, 100)
                if (brightness.progress != progress) brightness.progress = progress
            }
            brightnessLabel.showIfChanged(when {
                !state.connected -> UiText.text("화면 밝기, 연결 필요")
                !state.supported -> UiText.text("화면 밝기, 지원 안 됨")
                state.brightness != null -> UiText.format("화면 밝기, {0}", percent(state.brightness))
                state.brightnessError != null -> UiText.format("화면 밝기, {0}", shortError(state.brightnessError))
                else -> UiText.text("화면 밝기, 확인 중")
            })
            val brightnessReady = sessionReady && state.brightness != null
            brightness.isEnabled = brightnessReady

            state.volume?.let { value ->
                val progress = (value * 100).roundToInt().coerceIn(0, 100)
                if (volume.progress != progress) volume.progress = progress
            }
            volumeLabel.showIfChanged(when {
                !state.connected -> UiText.text("소리, 연결 필요")
                !state.supported -> UiText.text("소리, 지원 안 됨")
                state.volume != null -> UiText.format("소리, {0}", percent(state.volume))
                state.volumeError != null -> UiText.format("소리, {0}", shortError(state.volumeError))
                else -> UiText.text("소리, 확인 중")
            })
            val volumeReady = sessionReady && state.volume != null
            volume.isEnabled = volumeReady

            state.muted?.let { mute.isChecked = it }
            ui.enabled(muteRow, volumeReady && state.muted != null)
            mute.isEnabled = volumeReady && state.muted != null &&
                MacControlAction.SET_VOLUME !in state.busy
        } finally {
            applying = false
        }
    }

    private fun applyFind(state: MacControlUiState, sessionReady: Boolean) {
        ui.enabled(findRow, MacFindPresentation.ready(state))
        ui.rowTitle(findRow)?.showIfChanged(MacFindPresentation.title(state))
        ui.rowSubtitle(findRow)?.showIfChanged(MacFindPresentation.subtitle(state))
    }

    private fun applyOutput(state: MacControlUiState, sessionReady: Boolean) {
        val busy = MacControlAction.GET_AUDIO_OUTPUTS in state.busy || MacControlAction.SET_AUDIO_OUTPUT in state.busy
        ui.enabled(outputRow, sessionReady && state.audioOutputSupported == true && !busy)
        val selected = state.audioOutputs.firstOrNull { it.id == state.selectedOutputID }?.name
        ui.rowSubtitle(outputRow)?.showIfChanged(when {
            !state.connected -> UiText.text("Mac 연결 필요")
            !state.supported -> UiText.text("지원 안 됨")
            state.audioOutputSupported == null ->
                if (state.lockSupported != null) UiText.text("이 Mac 앱을 업데이트하면 쓸 수 있어요") else UiText.text("확인 중")
            state.audioOutputSupported == false -> UiText.text("이 Mac은 지원하지 않아요")
            busy -> UiText.text("처리 중")
            selected != null -> selected
            else -> UiText.text("누르면 목록을 불러와요")
        })
    }

    private enum class PickerMode { LOADING, LIST, ERROR }

    private class OutputPicker(val dialog: Dialog, val content: LinearLayout, val epoch: Int) {
        var mode = PickerMode.LOADING
        var awaiting = true
        var sawBusy = false
        var revision: String? = null
        var selectionFrom: String? = null
        var failure: String? = null
        var renderedKey: Any? = null
    }

    private fun openOutputPicker() {
        val state = lastState
        if (picker != null || !(state.connected && state.supported && state.audioOutputSupported == true)) return
        val content = ui.column()
        val dialog = ui.dialog(UiText.text("출력 장치"), content, fixedContentHeightDp = 320)
        val opened = OutputPicker(dialog, content, connectionEpoch)
        picker = opened
        dialog.setOnDismissListener { if (picker === opened) picker = null }
        requestOutputs(opened)
    }

    private fun requestOutputs(p: OutputPicker) {
        p.mode = PickerMode.LOADING
        p.awaiting = true
        p.revision = null
        p.selectionFrom = null
        p.failure = null
        p.sawBusy = false
        MacControlClient.requestAudioOutputs()
        if (p.awaiting) {
            p.sawBusy = p.sawBusy || MacControlAction.GET_AUDIO_OUTPUTS in lastState.busy
            if (!p.sawBusy) {
                p.awaiting = false
                p.mode = PickerMode.ERROR
                p.failure = UiText.text("출력 장치를 불러오지 못했어요")
            }
        }
        renderPicker(p)
    }

    private fun choose(p: OutputPicker, device: MacControlOutputDevice) {
        val state = lastState
        val revision = p.revision
        if (picker !== p || p.epoch != connectionEpoch || p.awaiting || revision == null ||
            !(state.connected && state.supported && state.audioOutputSupported == true) ||
            device.id == state.selectedOutputID) return
        p.awaiting = true
        p.selectionFrom = revision
        p.failure = null
        p.sawBusy = false
        MacControlClient.setAudioOutput(device.id, revision)
        if (p.awaiting) {
            p.sawBusy = p.sawBusy || MacControlAction.SET_AUDIO_OUTPUT in lastState.busy
            if (!p.sawBusy) {
                p.awaiting = false
                p.mode = PickerMode.ERROR
                p.failure = UiText.text("출력 장치를 바꾸지 못했어요")
            }
        }
        renderPicker(p)
    }

    private fun updatePicker(p: OutputPicker, state: MacControlUiState) {
        if (p.epoch != connectionEpoch || !(state.connected && state.supported && state.audioOutputSupported == true)) {
            p.dialog.dismiss()
            return
        }
        if (p.awaiting) {
            val busy = MacControlAction.GET_AUDIO_OUTPUTS in state.busy || MacControlAction.SET_AUDIO_OUTPUT in state.busy
            if (busy) p.sawBusy = true
            else if (p.sawBusy) {
                p.awaiting = false
                p.sawBusy = false
                val from = p.selectionFrom
                val fresh = state.outputRevision
                p.selectionFrom = null
                if (fresh != null && state.audioOutputs.isNotEmpty() && (from == null || fresh != from)) {
                    p.mode = PickerMode.LIST
                    p.revision = fresh
                } else {
                    p.mode = PickerMode.ERROR
                    p.revision = null
                }
            }
        }
        renderPicker(p)
    }

    private fun renderPicker(p: OutputPicker) {
        val state = lastState
        val message = if (p.mode == PickerMode.ERROR) p.failure ?: state.message else ""
        val key = listOf(p.mode, p.awaiting, state.selectedOutputID, p.revision, message,
            if (p.mode == PickerMode.LIST) state.audioOutputs.map { it.id + "/" + it.name } else emptyList<String>())
        if (key == p.renderedKey) return
        p.renderedKey = key
        p.content.removeAllViews()
        fun refreshAction() = ui.detailAction(UiText.text("새로고침")) { if (!p.awaiting) requestOutputs(p) }
        when (p.mode) {
            PickerMode.LOADING -> p.content.addView(ui.caption(UiText.text("Mac의 출력 장치를 불러오는 중이에요")))
            PickerMode.ERROR -> {
                p.content.addView(ui.body(message.ifBlank { UiText.text("출력 장치를 불러오지 못했어요") }))
                p.content.addView(refreshAction())
            }
            PickerMode.LIST -> {
                p.content.addView(ui.settingsGroup().apply {
                    state.audioOutputs.forEachIndexed { index, device ->
                        if (index > 0) addView(ui.groupDivider())
                        val selected = device.id == state.selectedOutputID
                        val mark = if (selected) ui.body("✓", ui.theme.accent).apply { gravity = Gravity.CENTER } else null
                        val row = ui.settingsRow("media", device.name, "", mark,
                            if (selected || p.awaiting) null else ({ choose(p, device) }))
                        addView(ui.enabled(row, !p.awaiting || selected))
                    }
                })
                if (p.awaiting) p.content.addView(ui.caption(UiText.text("바꾸는 중이에요")))
                else p.content.addView(refreshAction())
            }
        }
    }

    private fun shortError(error: MacControlRemoteError): String = MacControlErrorWords.short(error)

    private fun percent(value: Double): String = "${(value * 100).roundToInt().coerceIn(0, 100)}%"
}

internal object MacLockPresentation {
    fun ready(state: MacControlUiState): Boolean =
        state.connected && state.supported && state.lockSupported == true && MacControlAction.LOCK !in state.busy

    fun subtitle(state: MacControlUiState): String = when {
        !state.connected -> UiText.text("Mac 연결 필요")
        !state.supported -> UiText.text("지원 안 됨")
        MacControlAction.LOCK in state.busy -> UiText.text("잠그는 중")
        state.lockSupported == false -> UiText.text("지원 안 됨")
        state.lockSupported == null -> UiText.text("확인 중")
        else -> UiText.text("Mac 화면을 잠가요")
    }
}

internal object MacFindPresentation {
    private fun busy(state: MacControlUiState) = MacControlAction.FIND_MAC in state.busy || MacControlAction.STOP_FIND_MAC in state.busy

    fun ready(state: MacControlUiState): Boolean = state.connected && state.supported && state.findMacSupported == true &&
        !busy(state) && (state.findMacActive || state.findMacEnabled == true)

    fun title(state: MacControlUiState): String = if (state.findMacActive) UiText.text("찾기 알림 닫기") else UiText.text("Mac 찾기")

    fun subtitle(state: MacControlUiState): String = when {
        !state.connected -> UiText.text("Mac 연결 필요")
        !state.supported -> UiText.text("지원 안 됨")
        state.findMacSupported == null ->
            if (state.lockSupported != null) UiText.text("이 Mac 앱을 업데이트하면 쓸 수 있어요") else UiText.text("확인 중")
        state.findMacSupported == false -> UiText.text("이 Mac은 지원하지 않아요")
        busy(state) -> UiText.text("처리 중")
        state.findMacActive -> UiText.text("Mac에 알림을 보냈어요")
        state.findMacEnabled == false -> UiText.text("Mac에서 찾기가 꺼져 있어요")
        state.findMacEnabled == null -> UiText.text("확인 중")
        else -> UiText.text("일회성 알림과 소리예요. Mac의 알림 설정을 따라요")
    }
}

internal object MacControlErrorWords {
    fun short(error: MacControlRemoteError): String = when (error) {
        MacControlRemoteError.NO_INTERNAL_DISPLAY -> UiText.text("내장 화면 없음")
        MacControlRemoteError.NO_AUDIO_DEVICE -> UiText.text("출력 장치 없음")
        MacControlRemoteError.PERMISSION_DENIED -> UiText.text("Mac에서 거절됨")
        MacControlRemoteError.UNSUPPORTED -> UiText.text("지원 안 됨")
        else -> UiText.text("사용할 수 없음")
    }
}
