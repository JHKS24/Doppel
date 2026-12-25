package local.androidrelay.companion.product.v4

import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Outline
import android.graphics.RectF
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewOutlineProvider
import android.view.WindowInsetsController
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.maccontrol.MacMediaPlayer
import local.androidrelay.companion.product.*

internal class V4NowPlaying(private val host: V4Host, private val door: Door) : V4PlayerPane.Stage {
    interface Door {
        fun spot(row: RectF, cover: RectF): Boolean
        fun covered(on: Boolean)
        fun heard(players: List<MacMediaPlayer>)
        fun left()
    }

    private enum class Pick { APP, OUTPUT }

    private val activity = host.activity
    private val ui = host.ui
    private val theme = ui.theme
    private val look = theme.player
    private val handler = Handler(Looper.getMainLooper())
    private val desk = V4PlayerDesk(V4PlayerLink.Mac(), ::render, ::refused)
    private val outputs = MacMediaOutputs()
    private val jumps = V4Jump()
    private val ground = V4PlayerGround(activity, look)
    private val rail = V4CoverRail(activity, theme)

    private val source = ui.text("", ProductType.CAPTION, look.words).apply {
        oneLine()
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val app = ui.text("", ProductType.VALUE, strong = true).apply { oneLine() }
    private val more = ProductGlyphView(activity, "down", look.words)
    private val apps = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(16), theme.dp(3), theme.dp(16), theme.dp(3))
        addView(source, LinearLayout.LayoutParams(-2, -2))
        addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER
            addView(app, LinearLayout.LayoutParams(-2, -2, 1f))
            addView(more, LinearLayout.LayoutParams(theme.dp(16), theme.dp(16)).apply { marginStart = theme.dp(3) })
        }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = theme.dp(3) })
    }
    private val top = FrameLayout(activity).apply {
        minimumHeight = theme.dp(56)
        addView(apps, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER).apply { marginStart = theme.dp(64); marginEnd = theme.dp(64) })
        addView(ui.iconButton("down", UiText.text("닫기", "player"), size = 26) { pane.close() },
            FrameLayout.LayoutParams(theme.dp(ProductTheme.MIN_TARGET_DP), theme.dp(ProductTheme.MIN_TARGET_DP), Gravity.CENTER_VERTICAL or Gravity.START).apply { marginStart = theme.dp(12) })
    }

    private val name = ui.text("", ProductType.SHEET, strong = true).apply {
        oneLine()
        isAccessibilityHeading = true
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val artist = ui.text("", ProductType.VALUE, look.words).apply { oneLine() }
    private val line = V4SeekLine(activity, theme).apply {
        contentDescription = UiText.text("재생 위치", "time")
        step = { desk.jump(it) }
        spoken = { MacMediaPresentation.clock(desk.place()) }
    }
    private val passed = time()
    private val rest = time()
    private val seek = ui.column().apply {
        addView(line, LinearLayout.LayoutParams(-1, theme.dp(ProductTheme.MIN_TARGET_DP)))
        addView(LinearLayout(activity).apply {
            addView(passed, LinearLayout.LayoutParams(0, -2, 1f))
            addView(rest, LinearLayout.LayoutParams(-2, -2))
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = -theme.dp(9) })
    }
    private val signs = mapOf(-1 to V4JumpSign(activity, theme, false), 1 to V4JumpSign(activity, theme, true))
    private val buttons = V4PlayerKey.entries.associateWith(::key)
    private val keys = V4PlayerKeys(activity, theme).apply { buttons.values.forEach(::addView) }
    private val loud = ProductGlyphView(activity, "speaker", look.words)
    private val volume = ui.slider("quiet", UiText.text("Mac 소리")).apply {
        onStart = { MacControlClient.beginSliderInteraction(MacControlAction.SET_VOLUME) }
        onChange = { value, finished -> MacControlClient.setVolume(value, finished) }
        addView(loud, LinearLayout.LayoutParams(theme.dp(22), theme.dp(22)).apply { marginStart = theme.dp(14) })
    }
    private val outputIcon = ProductGlyphView(activity, "output", look.words)
    private val outputName = ui.text("", ProductType.VALUE).apply { oneLine() }
    private val output = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        isFocusable = true
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(14), 0, theme.dp(14), 0)
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 14)
        setOnClickListener { chooseOutput() }
        addView(outputIcon, LinearLayout.LayoutParams(theme.dp(20), theme.dp(20)))
        addView(outputName, LinearLayout.LayoutParams(-2, -2, 1f).apply { marginStart = theme.dp(8); marginEnd = theme.dp(6) })
        addView(ProductGlyphView(activity, "down", look.words), LinearLayout.LayoutParams(theme.dp(16), theme.dp(16)))
    }
    private val body = V4PlayerScroll(activity).apply {
        clipToPadding = false
        addView(ui.column().apply {
            setPadding(theme.dp(8), 0, theme.dp(8), 0)
            addView(name, LinearLayout.LayoutParams(-1, -2))
            addView(artist, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
            addView(seek, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            addView(keys, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12); marginStart = -theme.dp(8); marginEnd = -theme.dp(8) })
            addView(volume, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
            addView(output, LinearLayout.LayoutParams(-2, -2).apply { topMargin = theme.dp(2); gravity = Gravity.CENTER_HORIZONTAL })
        })
    }
    private val hint = ui.text("", ProductType.BODY, strong = true).apply {
        gravity = Gravity.CENTER
        setPadding(theme.dp(16), theme.dp(10), theme.dp(16), theme.dp(10))
        background = theme.rounded(look.hint, 14)
        alpha = 0f
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val pane: V4PlayerPane = V4PlayerPane(activity, theme, ground, rail, top, body, hint, this).apply {
        accessibilityPaneTitle = UiText.text("Mac에서 재생 중")
    }
    private val dialog: Dialog = ui.fullScreen(UiText.text("Mac에서 재생 중"), pane) { pane.close() }

    private val tick = object : Runnable {
        override fun run() {
            showPlace()
            handler.postDelayed(this, TICK_MS)
        }
    }
    private val unhint = Runnable {
        jumps.rest()
        hint.animate().alpha(0f).scaleX(HINT_SMALL).scaleY(HINT_SMALL).setDuration(HINT_MS).start()
    }
    private var working = false
    private var held: V4SongMark? = null
    private var jumped: V4SongMark? = null
    private var way = 0
    private var tinted: Bitmap? = null
    private var placed = false
    private var out = false
    private var pick: Pick? = null
    private var sheet: Dialog? = null
    private var list: LinearLayout? = null
    private var listed: Any? = null
    private var refusal = false
    private var heardFrom: String? = null
    val chosen get() = desk.player?.id

    fun open(players: List<MacMediaPlayer>, chosen: String?, from: Float) {
        desk.seed(players, chosen)
        pane.open(from)
        render()
        bars(!theme.dark)
        dialog.show()
        dialog.window?.setLayout(-1, -1)
        pane.requestApplyInsets()
        pane.viewTreeObserver.registerFrameCommitCallback { handler.post { if (!out) door.covered(true) } }
    }

    fun start() {
        if (working) return
        working = true
        desk.start()
        handler.postDelayed(tick, TICK_MS)
    }

    fun stop() {
        if (!working) return
        working = false
        desk.stop()
        handler.removeCallbacks(tick)
    }

    fun observe(state: MacControlUiState) {
        desk.observe(state)
        if (outputs.observe(state) && (pick == Pick.OUTPUT || state.audioOutputs.isEmpty())) MacControlClient.requestAudioOutputs()
        if (outputs.refused && !refusal && pick != Pick.OUTPUT) say(UiText.text("출력 장치를 바꾸지 못했어요"))
        refusal = outputs.refused
        render()
    }

    fun say(message: String): Boolean {
        if (out) return false
        ui.toast(message, over = dialog)
        return true
    }

    fun dismiss() {
        if (out) return
        out = true
        stop()
        handler.removeCallbacksAndMessages(null)
        sheet?.dismiss()
        pane.drop()
        door.covered(false)
        dialog.dismiss()
        door.left()
    }

    override fun spot(row: RectF, cover: RectF) = door.spot(row, cover)

    override fun closed() {
        door.covered(false)
        pane.postOnAnimation { pane.postOnAnimation(::dismiss) }
    }

    override fun shown(share: Float) {
        if (pane.closing && share < LET_GO) dialog.window?.let {
            if (it.attributes.flags and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE == 0) it.addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE)
        }
    }

    private fun bars(light: Boolean) {
        val window = dialog.window ?: return
        if (Build.VERSION.SDK_INT >= 30) {
            val flag = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            window.insetsController?.setSystemBarsAppearance(if (light) flag else 0, flag)
        } else {
            @Suppress("DEPRECATION")
            window.decorView.apply {
                val flag = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
                systemUiVisibility = if (light) systemUiVisibility or flag else systemUiVisibility and flag.inv()
            }
        }
    }

    override fun allows(way: Int) = desk.turns(way)

    override fun sized(side: Float) = showCover()

    override fun turn(way: Int) {
        buzz(HapticFeedbackConstants.CONTEXT_CLICK)
        this.way = way
        rail.turn(way)
        desk.turn(way)
    }

    private fun press(key: V4PlayerKey) {
        when (key) {
            V4PlayerKey.BACK -> jump(-1)
            V4PlayerKey.AHEAD -> jump(1)
            V4PlayerKey.PLAY -> {
                buzz(HapticFeedbackConstants.CONTEXT_CLICK)
                desk.toggle()
            }
            V4PlayerKey.NEXT -> turn(1)
            V4PlayerKey.PREVIOUS -> if (desk.turns(-1, restart = true)) turn(-1) else {
                buzz(HapticFeedbackConstants.CONTEXT_CLICK)
                desk.turn(-1, restart = true)
            }
        }
    }

    private fun jump(way: Int) {
        buzz(HapticFeedbackConstants.CLOCK_TICK)
        if (ProductMotion.on) signs.getValue(way).swing()
        if (jumped != desk.mark) jumps.rest()
        jumped = desk.mark
        hint.text = V4Jump.words(jumps.press(way * V4Jump.STEP))
        hint.scaleX = if (hint.alpha == 0f) HINT_SMALL else hint.scaleX
        hint.scaleY = hint.scaleX
        hint.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(HINT_MS).start()
        handler.removeCallbacks(unhint)
        handler.postDelayed(unhint, V4Jump.SHOWN_MS)
        desk.jump(way * V4Jump.STEP)
    }

    private fun refused(words: String, turned: Boolean) {
        if (turned) rail.undo()
        way = 0
        say(words)
    }

    private fun buzz(kind: Int) { pane.performHapticFeedback(kind) }

    private fun TextView.oneLine() {
        maxLines = 1
        ellipsize = android.text.TextUtils.TruncateAt.END
    }

    private fun time() = ui.text("", ProductType.CAPTION, look.words).apply {
        fontFeatureSettings = ProductBasicParts.TABULAR
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun key(kind: V4PlayerKey): View {
        val play = kind == V4PlayerKey.PLAY
        val (glyph, label) = when (kind) {
            V4PlayerKey.BACK -> "behind" to UiText.format("{0}초 뒤로", V4Jump.STEP)
            V4PlayerKey.PREVIOUS -> "prev" to UiText.text("이전 곡")
            V4PlayerKey.PLAY -> "play" to UiText.text("재생")
            V4PlayerKey.NEXT -> "next" to UiText.text("다음 곡")
            V4PlayerKey.AHEAD -> "ahead" to UiText.format("{0}초 앞으로", V4Jump.STEP)
        }
        val button = ui.iconButton(glyph, label, if (play) look.mark else theme.label, KEY_ICON) { press(kind) }
        val way = when (kind) { V4PlayerKey.BACK -> -1; V4PlayerKey.AHEAD -> 1; else -> 0 }
        if (way != 0) {
            button.removeAllViews()
            button.addView(signs.getValue(way), FrameLayout.LayoutParams(theme.dp(JUMP_ICON), theme.dp(JUMP_ICON), Gravity.CENTER))
        }
        button.background = if (play) theme.ripple(theme.strong, V4PlayerKeys.PLAY / 2) else theme.ripple(android.graphics.Color.TRANSPARENT, V4PlayerKeys.KEY / 2)
        button.tag = kind
        V4PlayerKeys.sink(button)
        return button
    }

    private fun View.shown(on: Boolean, away: Int = View.GONE) {
        val next = if (on) View.VISIBLE else away
        if (visibility != next) visibility = next
    }

    private fun TextView.show(value: String) { if (text.toString() != value) text = value }

    private fun render() {
        if (out) return
        val player = desk.player
        val status = desk.status
        val blocked = player?.error != null && desk.session
        val several = desk.choices.size > 1
        source.show(desk.trouble ?: UiText.text("Mac에서 재생 중"))
        source.shown(status == null || desk.trouble != null)
        app.show(player?.let(MacMediaPresentation::app).orEmpty())
        app.shown(player != null && (!blocked || several))
        more.shown(several)
        if (apps.isClickable != several) {
            apps.background = if (several) theme.ripple(android.graphics.Color.TRANSPARENT, 14) else null
            apps.setPadding(theme.dp(16), theme.dp(3), theme.dp(16), theme.dp(3))
            if (several) apps.setOnClickListener { chooseApp() } else apps.setOnClickListener(null)
            apps.isClickable = several
            apps.isFocusable = several
        }
        val about = if (several) UiText.text("재생 중인 앱 고르기") + ", " + app.text else null
        if (apps.contentDescription != about) apps.contentDescription = about
        if (!desk.turning) {
            words(when {
                blocked -> player?.let(MacMediaPresentation::app).orEmpty()
                status != null -> status
                else -> player?.let(MacMediaPresentation::title).orEmpty()
            }, if (blocked) status.orEmpty() else if (status != null) "" else player?.artist.orEmpty())
            way = 0
            rail.settled()
            showCover()
            if (desk.players.isNotEmpty()) door.heard(desk.players)
        }
        val allowed = desk.keys
        buttons.forEach { (key, button) -> button.shown(key in allowed) }
        val playing = desk.playing
        val play = buttons.getValue(V4PlayerKey.PLAY) as FrameLayout
        val face = play.getChildAt(0) as ProductGlyphView
        face.name = if (playing) "pause" else "play"
        val act = if (playing) UiText.text("멈추기", "player") else UiText.text("재생")
        if (play.contentDescription != act) { play.contentDescription = act; play.tooltipText = act }
        seek.shown(desk.timed, View.INVISIBLE)
        val mac = desk.mac
        volume.shown(desk.session, View.INVISIBLE)
        volume.show(mac.volume, desk.session && mac.volume != null, null, mac.volumeError?.takeIf { desk.session }?.let(MacControlErrorWords::short))
        loud.shown(mac.volumeError == null || mac.volume != null)
        output.shown(desk.session && mac.audioOutputSupported == true, View.INVISIBLE)
        val place = MacOutputPicker.chosen(mac) ?: heardFrom?.takeIf { MacControlAction.GET_AUDIO_OUTPUTS in mac.busy || MacControlAction.SET_AUDIO_OUTPUT in mac.busy }
        heardFrom = place
        outputName.show(place ?: UiText.text("소리 나는 곳"))
        outputIcon.name = V4OutputLook.of(place.orEmpty()).glyph
        output.contentDescription = UiText.text("소리 나는 곳 바꾸기") + place?.let { ", $it" }.orEmpty()
        showPlace()
        showList()
    }

    private fun words(title: String, by: String) {
        if (name.text.toString() == title && artist.text.toString() == by) return
        val fresh = name.text.isEmpty()
        name.show(title)
        artist.show(by)
        if (fresh || !ProductMotion.on) return
        for (view in listOf(name, artist)) {
            view.animate().cancel()
            view.alpha = 0f
            view.translationX = way * theme.px(WORD_SLIDE)
            view.animate().alpha(1f).translationX(0f).setDuration(WORD_MS).setInterpolator(DecelerateInterpolator()).start()
        }
    }

    private fun showCover() {
        if (out || desk.turning || pane.side == 0f) return
        val player = desk.player?.takeIf { it.error == null && !desk.idle }
        val cover = player?.let(V4Covers::of)
        val moves = placed && ProductMotion.on
        placed = placed || player != null
        val density = theme.px(1f)
        val size = V4CoverSize.of(cover?.width ?: 0, cover?.height ?: 0, pane.side / density, coming = cover == null || player?.let(V4Covers::coming) == true)
        rail.showing.letter = V4AppMark.letter(desk.player)
        rail.showing.show(cover, size.wide * density, size.tall * density, moves)
        rail.showing.rest(player != null && !desk.playing, moves)
        pane.refit()
        if (cover === tinted) return
        tinted = cover
        ground.show(cover?.let(::tint) ?: look.ground, moves)
    }

    private fun tint(cover: Bitmap): Int {
        val soft = if (cover.config == Bitmap.Config.HARDWARE) cover.copy(Bitmap.Config.ARGB_8888, false) else cover
        val small = Bitmap.createScaledBitmap(soft, SAMPLE, SAMPLE, true)
        val pixels = IntArray(SAMPLE * SAMPLE)
        small.getPixels(pixels, 0, SAMPLE, 0, 0, SAMPLE, SAMPLE)
        return V4Tint(look).of(V4Tint.average(pixels))
    }

    private fun showPlace() {
        if (!desk.timed || held != null) return
        val at = desk.place()
        line.show(at, desk.length)
        showTimes(at)
    }

    private fun showTimes(at: Double) {
        passed.show(MacMediaPresentation.clock(at))
        rest.show("-" + MacMediaPresentation.clock((desk.length - at.toLong()).coerceAtLeast(0.0)))
    }

    private fun chooseApp() {
        if (desk.choices.size < 2) return
        show(Pick.APP, UiText.text("재생 중인 앱"))
    }

    private fun chooseOutput() {
        outputs.open()
        show(Pick.OUTPUT, UiText.text("소리 나는 곳"))
        if (outputs.observe(desk.mac)) MacControlClient.requestAudioOutputs()
        showList()
    }

    private fun show(kind: Pick, title: String) {
        if (pick != null) return
        pick = kind
        listed = null
        val content = ui.column()
        list = content
        showList()
        sheet = ui.sheet(title, content = content, onDismiss = {
            pick = null
            sheet = null
            list = null
        })
    }

    private fun showList() {
        val content = list ?: return
        val key: Any = when (pick ?: return) {
            Pick.APP -> desk.choices.map { listOf(it.id, it.title, it.artist, it.playing, it.id == chosen, V4Covers.of(it)) }
            Pick.OUTPUT -> listOf(outputs.mode, outputs.devices, outputs.selected, outputs.changing, outputs.refused)
        }
        if (key == listed) return
        listed = key
        content.removeAllViews()
        if (pick == Pick.APP) content.addView(ui.sheetRows(*desk.choices.map(::appRow).toTypedArray())) else listOutputs(content)
    }

    private fun appRow(player: MacMediaPlayer): View {
        val on = player.id == chosen
        val app = MacMediaPresentation.app(player)
        val title = MacMediaPresentation.title(player)
        val still = if (player.error == null && player.playing != true) UiText.text("멈춤", "player") else null
        val detail = listOfNotNull(app.takeIf { it != title }, still).joinToString(", ")
        return ui.row(title, detail, mark = if (on) ProductMark.CHOSEN else ProductMark.NONE, leading = small(V4Covers.of(player), V4AppMark.letter(player))) {
            if (on) sheet?.dismiss() else {
                buzz(HapticFeedbackConstants.CONTEXT_CLICK)
                desk.choose(player.id)
                leaveSoon()
            }
        }.apply { ui.radio(this, on) }
    }

    private fun listOutputs(content: LinearLayout) {
        if (outputs.refused) content.addView(ui.line(UiText.text("출력 장치를 바꾸지 못했어요")))
        when (outputs.mode) {
            MacMediaOutputs.Mode.NONE, MacMediaOutputs.Mode.LOADING -> content.addView(ui.line(UiText.text("Mac의 출력 장치를 불러오는 중이에요")))
            MacMediaOutputs.Mode.FAILED -> {
                content.addView(ui.line(UiText.text("출력 장치를 불러오지 못했어요")))
                content.addView(ui.ghostButton(UiText.text("다시 시도")) { MacControlClient.requestAudioOutputs() },
                    LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
            }
            MacMediaOutputs.Mode.LIST -> content.addView(ui.sheetRows(*outputs.devices.map { device ->
                val on = device.id == outputs.selected
                ui.row(device.name, mark = if (on) ProductMark.CHOSEN else ProductMark.NONE, leading = ui.rowSymbol(V4OutputLook.of(device.name).glyph)) {
                    if (on) sheet?.dismiss() else outputs.choose(device.id)?.let {
                        buzz(HapticFeedbackConstants.CONTEXT_CLICK)
                        MacControlClient.setAudioOutput(device.id, it)
                        leaveSoon()
                    }
                }.apply { ui.radio(this, on) }
            }.toTypedArray()))
        }
    }

    private fun leaveSoon() {
        val shown = sheet
        handler.postDelayed({ if (sheet === shown) shown?.dismiss() }, PICKED_MS)
    }

    private fun small(cover: Bitmap?, letter: String?) = FrameLayout(activity).apply {
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, theme.dp(9).toFloat())
        }
        setBackgroundColor(theme.pick)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        if (cover == null && letter != null) addView(ui.text(letter, ProductType.VALUE, theme.link, strong = true), FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
        else if (cover == null) addView(ProductGlyphView(activity, "music", theme.link), FrameLayout.LayoutParams(theme.dp(20), theme.dp(20), Gravity.CENTER))
        else addView(ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            setImageBitmap(cover)
        }, FrameLayout.LayoutParams(-1, -1))
        layoutParams = LinearLayout.LayoutParams(theme.dp(40), theme.dp(40))
    }

    init {
        line.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: SeekBar, value: Int, user: Boolean) {
                if (!user) return
                showTimes(line.seconds)
                if (held == null) desk.aim(line.seconds)
            }

            override fun onStartTrackingTouch(bar: SeekBar) { held = desk.mark }

            override fun onStopTrackingTouch(bar: SeekBar) {
                val song = held
                held = null
                if (song != null && !line.cut) {
                    buzz(HapticFeedbackConstants.CLOCK_TICK)
                    desk.move(line.seconds, song)
                }
                showPlace()
            }
        })
    }

    private companion object {
        const val TICK_MS = 250L
        const val PICKED_MS = 180L
        const val HINT_MS = 160L
        const val HINT_SMALL = .94f
        const val WORD_MS = 220L
        const val WORD_SLIDE = 14f
        const val LET_GO = .12f
        const val KEY_ICON = 28
        const val JUMP_ICON = 34
        const val SAMPLE = 16
    }
}
