package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.content.Intent
import android.net.Uri
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import java.io.File
import kotlin.coroutines.resume
import kotlinx.coroutines.*
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.*
import local.androidrelay.companion.maccontrol.MacFindInput.Operation
import local.androidrelay.companion.product.*

internal data class MacFindPrompt(val title: String, val detail: String, val action: String, val choices: Boolean) {
    companion object {
        fun forState(state: MacControlUiState): MacFindPrompt {
            if (state.findReport == null) return MacFindPrompt(UiText.text("Mac을 찾을까요?"),
                UiText.text("Mac 알림 설정에 따라 한 번 알려요."), UiText.text("보내기"), false)
            if (!state.findReport.soundEnabled) return MacFindPrompt(UiText.text("Mac을 찾을까요?"),
                UiText.text("Mac 화면에만 표시돼요"), UiText.text("표시하기"), false)
            return MacFindPrompt(UiText.text("Mac에서 소리를 울릴까요?"),
                UiText.text("음소거해 두었어도 가장 크게 울려요."), UiText.text("울리기"), true)
        }

        fun tones(): List<MacFindSound> = listOf(
            MacFindSound(MacFindTone.BELL.id, UiText.text("벨")),
            MacFindSound(MacFindTone.DROP.id, UiText.text("물방울")),
            MacFindSound(MacFindTone.SIGNAL.id, UiText.text("신호음")),
            MacFindSound(MacFindTone.WHISTLE.id, UiText.text("휘파람")),
        )
    }
}

internal class MacFindSheet(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val message: (String) -> Unit,
    private val confirm: (String, String?) -> Unit = MacControlClient::confirmFindMac,
    private val command: (String, MacFindInput, (MacFindReport?) -> Unit) -> Unit = MacControlClient::findSound,
    playback: MacFindPlayback = MacFindMediaPlayback(activity),
) : MacFindScreen {
    companion object {
        const val PICK_SOUND = 943
    }

    private val theme = ui.theme
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val preview = MacFindPreview(scope, ::load, playback, ::showPlaying, ::fileError)
    private val cache = File(activity.cacheDir, "mac-find")
    private val buttons = linkedMapOf<MacFindSound, FrameLayout>()
    private var sheet: Dialog? = null
    private var content: LinearLayout? = null
    private var state = MacControlUiState()
    private var expanded = false
    private var busy = false
    private var selection: String? = null
    private var picking = false
    private var pending: Job? = null

    override fun ask(state: MacControlUiState) {
        if (sheet != null || activity.isFinishing || activity.isDestroyed) return
        if (!MacFindPresentation.ready(state) || MacFindPresentation.canStop(state)) return say(MacFindPresentation.subtitle(state))
        val pairing = state.findPairingID ?: return say(UiText.text("Mac 연결 필요"))
        this.state = state
        state.findReport?.library?.let(::trimCache)
        val prompt = MacFindPrompt.forState(state)
        content = if (prompt.choices) ui.column().apply { clipToPadding = false; clipChildren = false } else null
        render()
        lateinit var opened: Dialog
        opened = ui.sheet(prompt.title, prompt.detail, content, listOf(
            ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(prompt.action, ProductDialogAction.Role.PRIMARY, keepOpen = true) {
                if (sheet !== it || busy) return@ProductDialogAction
                val sound = selection
                close()
                confirm(pairing, sound)
            },
        ), onDismiss = { if (sheet === opened) close() })
        sheet = opened
    }

    override fun refresh(state: MacControlUiState) {
        val before = this.state
        this.state = state
        if (sheet == null) return
        if (before.findPairingID != state.findPairingID || !MacFindPresentation.ready(state) || MacFindPresentation.canStop(state)) {
            close()
            return
        }
        if (MacFindPrompt.forState(before) != MacFindPrompt.forState(state)) {
            close()
            ask(state)
            return
        }
        if (state.findReport?.library != before.findReport?.library || before.connected != state.connected) {
            val library = state.findReport?.library
            if (library != null) {
                preview.playing?.let { if (!library.contains(it)) preview.stop() }
                if (selection == library.selected || selection?.let { !library.contains(it) } == true) selection = null
                trimCache(library)
            }
            render()
        }
    }

    fun pause() {
        preview.stop()
        MacFindRuntime.leave(this)
    }

    fun destroy() {
        pause()
        close()
        scope.cancel()
    }

    private fun close() {
        val shown = sheet
        sheet = null
        content = null
        buttons.clear()
        preview.stop()
        pending?.cancel()
        pending = null
        picking = false
        selection = null
        busy = false
        expanded = false
        shown?.dismiss()
    }

    override fun say(message: String) {
        val shown = sheet
        if (shown == null) this.message(message) else ui.toast(message, over = shown)
    }

    private fun fileError() = say(UiText.text("이 파일은 소리로 쓸 수 없어요"))

    private fun render() {
        val container = content ?: return
        val library = state.findReport?.library ?: return
        val all = MacFindPrompt.tones() + library.sounds
        val current = all.first { it.id == (selection ?: library.selected) }
        buttons.clear()
        container.removeAllViews()
        val rows = ui.sheetRows()
        if (expanded) {
            all.forEach { sound ->
                val checked = current.id == sound.id
                val radio = ProductCheck(activity, theme).apply {
                    isChecked = checked
                    isFocusable = false
                    isClickable = false
                    background = null
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                }
                val tools = LinearLayout(activity).apply {
                    gravity = Gravity.CENTER_VERTICAL
                    if (MacFindContract.custom(sound.id)) {
                        addView(ui.enabled(ui.iconButton("trash", UiText.format("{0} 지우기", sound.name), theme.secondary) {
                            change { MacFindInput(Operation.DELETE, sound.id) }
                        }, !busy && state.connected))
                    }
                    addView(listen(sound))
                }
                val row = ui.row(sound.name, leading = radio, trailing = tools, action = { select(sound.id) })
                ui.radio(row, checked)
                rows.addView(row)
            }
            val plus = ui.rowSymbol("plus", theme.link, ProductTheme.MIN_TARGET_DP).apply {
                (getChildAt(0).layoutParams as FrameLayout.LayoutParams).gravity = Gravity.CENTER
            }
            val add = ui.row(UiText.text("다른 소리 넣기"), mark = ProductMark.NONE, leading = plus, action = ::pick)
            rows.addView(ui.enabled(add, !busy && state.connected && library.sounds.size < MacFindContract.MAX_SOUNDS))
        } else {
            val tools = LinearLayout(activity).apply {
                gravity = Gravity.CENTER_VERTICAL
                addView(ProductGlyphView(activity, "down", theme.secondary), theme.dp(16), theme.dp(16))
                addView(listen(current))
            }
            rows.addView(ui.row(UiText.text("소리"), value = current.name, trailing = tools, action = {
                preview.stop()
                expanded = true
                render()
            }))
        }
        container.addView(rows)
        if (expanded) {
            container.addView(ui.note(UiText.text("미리 듣기는 이 폰에서 작게 나요.")).apply {
                setPadding(0, theme.dp(8), 0, 0)
            })
        }
        sheet?.findViewById<View>(android.R.id.button1)?.let { ui.enabled(it, !busy) }
        showPlaying()
    }

    private fun listen(sound: MacFindSound): View =
        ui.iconButton("play", listenLabel(sound), theme.link) { preview.toggle(sound.id) }
            .also { buttons[sound] = it }

    private fun listenLabel(sound: MacFindSound) = UiText.format("{0} 미리 듣기", sound.name)

    private fun showPlaying() {
        for ((sound, view) in buttons) {
            val playing = preview.playing == sound.id
            ui.showIcon(view, if (playing) "stop" else "play",
                if (playing) UiText.text("소리 끄기") else listenLabel(sound), theme.link)
        }
    }

    private fun select(id: String) {
        if (busy) return
        val shown = sheet ?: return
        val owner = state.findPairingID ?: return
        val library = state.findReport?.library ?: return
        preview.stop()
        if (selection == null && id == library.selected) return
        selection = id
        render()
        if (!state.connected) return
        command(owner, MacFindInput(Operation.SELECT, id)) { updated ->
            if (sheet === shown && selection == id && updated == null && state.connected) {
                selection = null
                render()
                changeError()
            }
        }
    }

    private fun pick() {
        if (busy || picking) return
        preview.stop()
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*")
        try {
            picking = true
            activity.startActivityForResult(intent, PICK_SOUND)
        } catch (_: android.content.ActivityNotFoundException) {
            picking = false
            fileError()
        }
    }

    fun picked(uri: Uri?) {
        if (!picking) return
        picking = false
        if (uri == null || sheet == null) return
        change { MacFindAudioFile.prepare(activity.applicationContext, uri) }
    }

    private fun changeError() = say(UiText.text("소리를 바꾸지 못했어요. Mac 연결을 확인해 주세요."))

    private fun change(input: () -> MacFindInput) {
        if (busy) return
        val shown = sheet ?: return
        val owner = state.findPairingID ?: return
        preview.stop()
        busy = true
        render()
        pending = scope.launch {
            try {
                val value = runInterruptible(Dispatchers.IO) { input() }
                val updated = request(owner, value)
                if (updated == null) {
                    changeError()
                } else {
                    selection = null
                    if (value.operation == Operation.ADD && value.audio != null && MacFindContract.custom(updated.library.selected)) {
                        withContext(Dispatchers.IO) { store(updated.library.selected, value.audio) }
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                selection = null
                fileError()
            } finally {
                if (sheet === shown) {
                    busy = false
                    render()
                }
            }
        }
    }

    private suspend fun request(owner: String, value: MacFindInput) =
        suspendCancellableCoroutine<MacFindReport?> { result ->
            command(owner, value) { if (result.isActive) result.resume(it) }
        }

    private fun stored(id: String): File {
        require(MacFindContract.custom(id))
        return File(cache, id + ".m4a")
    }

    private fun store(id: String, audio: ByteArray): File {
        require(audio.size in 1..MacFindContract.MAX_BYTES)
        cache.mkdirs()
        val file = stored(id)
        val temporary = File.createTempFile("find-", ".tmp", cache)
        try {
            temporary.writeBytes(audio)
            check(temporary.renameTo(file))
        } finally {
            temporary.delete()
        }
        return file
    }

    private fun trimCache(library: MacFindLibrary) {
        scope.launch(Dispatchers.IO) {
            cache.listFiles()?.filter { it.extension == "m4a" && !library.contains(it.nameWithoutExtension) }?.forEach { it.delete() }
        }
    }

    private suspend fun load(id: String): MacFindClip {
        val tone = MacFindTone.entries.firstOrNull { it.id == id }
        if (tone != null) return withContext(Dispatchers.Default) { MacFindClip.Samples(MacFindSamples.preview(tone)) }
        val owner = checkNotNull(state.findPairingID)
        val file = withContext(Dispatchers.IO) { stored(id).takeIf { it.length() in 1..MacFindContract.MAX_BYTES.toLong() } }
        if (file != null) return MacFindClip.Recording(file)
        val response = checkNotNull(request(owner, MacFindInput(Operation.READ, id)))
        require(response.library.contains(id))
        return withContext(Dispatchers.IO) { MacFindClip.Recording(store(id, checkNotNull(response.audio))) }
    }
}
