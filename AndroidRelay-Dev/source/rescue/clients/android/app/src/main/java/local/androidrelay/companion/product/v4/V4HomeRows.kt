package local.androidrelay.companion.product.v4

import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.adb.ConnectionDebugging
import local.androidrelay.companion.adb.ConnectionDebuggingPolicy
import local.androidrelay.companion.adb.DebuggingPause
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.maccontrol.MacMediaInput
import local.androidrelay.companion.maccontrol.MacMediaPlayer
import local.androidrelay.companion.product.*

internal class V4AlertRow(private val host: V4Host) {
    private val ui = host.ui
    private var shown: List<HomeAlert> = emptyList()
    private var keys: List<Triple<String, String, String>> = emptyList()
    private var listed: Pair<android.app.Dialog, LinearLayout>? = null
    private val row = ui.row("", mark = ProductMark.PAGE, leading = ui.rowSymbol("alert", ui.theme.warning), action = ::open).apply {
        visibility = View.GONE
        detail.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    val view: View get() = row

    fun refresh() {
        shown = HomeAlertWait.home.lasting(host.alerts(), android.os.SystemClock.elapsedRealtime())
        val next = shown.map { it.key }
        if (next == keys) return
        keys = next
        listed?.let { (sheet, rows) -> if (shown.isEmpty()) sheet.dismiss() else list(sheet, rows) }
        row.visibility = if (shown.isEmpty()) View.GONE else View.VISIBLE
        val first = shown.firstOrNull() ?: return
        row.title.text = if (shown.size == 1) first.title else UiText.format("확인할 것 {0}개", shown.size)
        row.showDetail(if (shown.size == 1) first.detail else shown.joinToString(", ") { it.title })
        row.pressable(shown.size > 1 || first.action != null)
    }

    private fun open() {
        shown.singleOrNull()?.let { it.action?.invoke(); return }
        val rows = ui.sheetRows()
        val sheet = ui.sheet(UiText.text("확인할 것"), content = rows, onDismiss = { listed = null })
        listed = sheet to rows
        list(sheet, rows)
    }

    private fun list(sheet: android.app.Dialog, rows: LinearLayout) {
        rows.removeAllViews()
        shown.forEach { alert ->
            rows.addView(ui.row(alert.title, alert.detail, action = alert.action?.let { act -> { if (!alert.stays) sheet.dismiss(); act() } }))
        }
    }
}

internal class V4TodayRow(private val host: V4Host) {
    private val ui = host.ui
    private val row = ui.row(UiText.text("오늘"), leading = ui.rowSymbol("today"), action = host::showToday)
    val view: View get() = row

    init { refresh() }

    fun refresh() {
        val book = DoppReminders.book(host.activity)
        val face = V4Today.of(book, System.currentTimeMillis(), UiText.language != "en", android.text.format.DateFormat.is24HourFormat(host.activity))
        row.showDetail(face.detail)
        row.showValue(face.count)
    }
}

internal data class V4Today(val detail: String, val count: String?) {
    companion object {
        fun of(book: DoppReminderBook, now: Long, korean: Boolean, twentyFour: Boolean = false): V4Today {
            if (!book.enabled) return V4Today("", null)
            val due = book.visible.filter { DoppReminderRules.today(it.due, now) }.sortedBy { it.due }
            val first = due.firstOrNull { it.due >= now || !it.hasTime } ?: due.lastOrNull() ?: return V4Today(UiText.text("남은 일이 없어요"), null)
            val line = if (first.hasTime) first.title + ", " + DoppReminderRules.clock(first.due, korean, twentyFour) else first.title
            return V4Today(line, UiText.format("{0}개", due.size))
        }
    }
}

internal class V4PlayingRow(private val host: V4Host, private val face: () -> V4HomeFace) : V4NowPlaying.Door {
    private val ui = host.ui
    private val theme = ui.theme
    private val handler = Handler(Looper.getMainLooper())
    private val poll = Runnable { read() }
    private val play = ui.iconButton("play", UiText.text("재생")) { press(if (player?.playing == true) "pause" else "play") }
    private val next = ui.iconButton("next", UiText.text("다음 곡")) { press("next") }
    private val controls = LinearLayout(host.activity).apply {
        listOf(play, next).forEach { button ->
            addView(button, LinearLayout.LayoutParams(theme.dp(44), theme.dp(ProductTheme.MIN_TARGET_DP)))
        }
    }
    val cover = ProductRowCover(host.activity, ui, "music")
    private val row = ui.row(UiText.text("미디어"), trailing = controls, mark = ProductMark.NONE, leading = cover, action = ::open)
    private var mac = MacControlUiState()
    private var player: MacMediaPlayer? = null
    private var token = ""
    private var pairing = host.primaryMac()
    private var ready = false
    private var front = false
    private var reading = false
    private var busy = false
        set(value) {
            field = value
            ui.showControl(play, false, !value)
            ui.showControl(next, false, !value)
        }
    private var askedOutput = false
    private var reachable = false
    private var players: List<MacMediaPlayer> = emptyList()
    private var opened: V4NowPlaying? = null
    private var waiting: String? = null
    val view: View get() = row
    val screen: String? get() = opened?.let { it.chosen.orEmpty() } ?: waiting

    init {
        (controls.layoutParams as LinearLayout.LayoutParams).marginEnd = -theme.dp(12)
        row.title.maxLines = 2
        row.title.ellipsize = android.text.TextUtils.TruncateAt.END
        draw()
    }

    fun front(on: Boolean) {
        front = on
        handler.removeCallbacks(poll)
        reading = false
        busy = false
        reachable = usable()
        if (on) read()
        if (on) opened?.start() else opened?.stop()
    }

    fun leave() { opened?.dismiss() }

    fun say(message: String) = opened?.say(message) == true

    fun reopen(chosen: String) { waiting = chosen }

    fun observe(state: MacControlUiState) {
        mac = state
        opened?.observe(state)
        val now = if (state.connected) state.connectionToken else ""
        val usable = state.connected && state.supported && state.mediaSupported
        val fresh = now != token || usable && !ready
        if (now != token) {
            token = now
            reading = false
            busy = false
            askedOutput = false
            if (now.isNotEmpty()) player = null
        }
        ready = usable
        waiting?.let {
            waiting = null
            players = V4Playing.kept(token)
            player = V4Playing.of(players)
            show(it, 1f)
        }
        if (fresh) read()
        draw()
    }

    private fun read() {
        handler.removeCallbacks(poll)
        if (!front || !usable() || reading || busy || opened != null) return
        reading = true
        val asked = token
        MacControlClient.mediaState { reply ->
            if (!front || asked != token || opened != null) return@mediaState
            reading = false
            if (reply?.ok == true) take(reply.state?.mediaPlayers?.value.orEmpty())
            later()
        }
    }

    private fun later() {
        handler.removeCallbacks(poll)
        if (front && usable()) handler.postDelayed(poll, if (player?.playing == true) PLAYING_MS else QUIET_MS)
    }

    private fun take(players: List<MacMediaPlayer>) {
        this.players = players
        V4Playing.keep(token, players)
        player = V4Playing.of(players)
        if (player?.title != null && player?.error == null && !askedOutput && mac.audioOutputSupported == true && mac.audioOutputs.isEmpty()) {
            askedOutput = true
            MacControlClient.requestAudioOutputs()
        }
        draw()
    }

    private fun press(operation: String) {
        if (busy) return
        if (!usable()) {
            host.say(if (!face().usable) face().blocked() else UiText.text(if (mac.connected) "Mac 앱 업데이트 필요" else "Mac 연결 필요"))
            return
        }
        val shown = player ?: return
        if (!shown.supports(operation)) return
        val revision = shown.revision ?: return
        busy = true
        reading = false
        handler.removeCallbacks(poll)
        val asked = token
        MacControlClient.mediaCommand(MacMediaInput(shown.id, revision, operation)) { reply ->
            if (asked != token) return@mediaCommand
            busy = false
            if (reply?.ok == true) take(reply.state?.mediaPlayers?.value.orEmpty())
            else host.say(UiText.text(when {
                reply == null -> "Mac이 응답하지 않아요"
                reply.error == MacControlRemoteError.STALE -> "곡이 바뀌었어요. 다시 확인해 주세요"
                else -> "재생을 조작하지 못했어요. 다시 시도해 주세요."
            }))
            if (reply?.ok == true) later() else read()
        }
    }

    private fun usable() = face().usable && ready

    fun refresh() {
        val owner = host.primaryMac()
        if (owner != pairing) {
            pairing = owner
            player = null
        }
        draw()
        val now = usable()
        if (now == reachable) return
        reachable = now
        read()
    }

    private fun open() {
        if (face().usable) show(player?.id, 0f) else host.say(face().blocked())
    }

    private fun show(chosen: String?, from: Float) {
        if (opened != null) return
        handler.removeCallbacks(poll)
        reading = false
        opened = V4NowPlaying(host, this).apply {
            open(players, chosen, from)
            observe(mac)
            if (front) start()
        }
    }

    override fun spot(row: RectF, cover: RectF): Boolean {
        val picture = this.cover.getChildAt(1)
        val pictured = picture.visibility == View.VISIBLE
        val part = if (pictured) picture else (this.cover.getChildAt(0) as ViewGroup).getChildAt(0)
        if (!this.row.isAttachedToWindow || !part.isLaidOut) return false
        val place = IntArray(2)
        this.row.getLocationOnScreen(place)
        row.set(place[0].toFloat(), place[1].toFloat(), place[0].toFloat() + this.row.width, place[1].toFloat() + this.row.height)
        part.getLocationOnScreen(place)
        val middleX = place[0] + part.width / 2f
        val middleY = place[1] + part.height / 2f
        val half = if (pictured) part.width / 2f else part.width / V4CoverView.GLYPH / 2
        cover.set(middleX - half, middleY - half, middleX + half, middleY + half)
        return true
    }

    override fun covered(on: Boolean) { cover.alpha = if (on) 0f else 1f }

    override fun heard(players: List<MacMediaPlayer>) = take(players)

    override fun left() {
        opened = null
        read()
    }

    private fun draw() {
        val shown = player?.takeIf { it.error == null }
        val title = shown?.let(MacMediaPresentation::title) ?: UiText.text("미디어")
        if (row.title.text.toString() != title) row.title.text = title
        row.showDetail(when {
            shown?.commands != null -> shown.name.takeUnless { it == title }.orEmpty()
            shown != null -> MacOutputPicker.chosen(mac) ?: shown.artist ?: MacMediaPresentation.app(shown)
            usable() -> V4Playing.emptyText(player)
            else -> ""
        })
        row.contentDescription = shown?.let { listOfNotNull(title, it.artist?.takeIf(String::isNotBlank), UiText.text("재생 화면 열기")).joinToString(", ") }
        cover.show(shown?.let(V4Covers::of))
        val running = shown?.playing == true && face().usable
        val canPlay = shown?.supports(if (shown.playing == true) "pause" else "play") == true
        val canSkip = shown?.supports("next") == true
        play.visibility = if (canPlay) View.VISIBLE else View.GONE
        next.visibility = if (canSkip) View.VISIBLE else View.GONE
        val visible = if (canPlay || canSkip) View.VISIBLE else View.GONE
        if (controls.visibility != visible) controls.visibility = visible
        ui.showIcon(play, if (running) "pause" else "play", if (running) UiText.text("멈추기", "player") else UiText.text("재생"), theme.label)
        val dim = if (face().usable) 1f else ProductTheme.DISABLED
        if (row.alpha != dim) row.alpha = dim
    }

    private companion object {
        const val PLAYING_MS = 5_000L
        const val QUIET_MS = 15_000L
    }
}

internal object V4Playing {
    private var token = ""
    private var last: List<MacMediaPlayer> = emptyList()

    fun keep(token: String, players: List<MacMediaPlayer>) {
        this.token = token
        last = players
    }

    fun kept(token: String) = if (token.isNotEmpty() && token == this.token) last else emptyList()

    fun of(players: List<MacMediaPlayer>) = MacMediaPresentation.activePlayer(players)

    fun emptyText(player: MacMediaPlayer?): String =
        player?.let { MacMediaPresentation.status(null, true, true, true, it) } ?: UiText.text(MacMediaPresentation.NOTHING)
}

internal class V4DebuggingRow(private val host: V4Host) {
    private val ui = host.ui
    private val handler = Handler(Looper.getMainLooper())
    private class Way(val scope: ConnectionDebugging.Scope, val short: String, val name: String)
    private val ways = listOf(Way(ConnectionDebugging.Scope.WIRELESS, "무선", "무선 디버깅"), Way(ConnectionDebugging.Scope.USB, "USB", "USB 디버깅"))
    private val narrow = ui.theme.roomForControls < NARROW_DP
    private val buttons = ways.map { way ->
        ui.smallButton(UiText.text(if (narrow) way.name else way.short)) { press(way) }.apply { contentDescription = UiText.text(way.name) }
    }
    private val row = ui.row(UiText.text("디버깅"), leading = ui.rowSymbol("wireless"), mark = ProductMark.NONE,
        trailing = if (narrow) null else LinearLayout(host.activity).apply {
            buttons.forEachIndexed { index, button -> addView(button, LinearLayout.LayoutParams(-2, -2).apply { if (index > 0) marginStart = ui.theme.dp(8) }) }
        }, action = { host.go(V4Destinations.settings(V4SettingsLayout.DEBUGGING)) })
    val views: List<View> = if (narrow) listOf(row, ui.actionRow(*buttons.toTypedArray()).apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { setMargins(ui.theme.dp(8), ui.theme.dp(8), ui.theme.dp(8), 0) }
    }) else listOf(row)

    init { refresh() }

    fun refresh() {
        ways.zip(buttons).forEach { (way, button) -> show(button, on(way)) }
        val apps = if (DebuggingPause.enabled(host.activity)) DebuggingPause.installed(host.activity) else 0
        row.showDetail(if (apps > 0) UiText.format("앱 {0}개를 쓰는 동안 끄기", apps) else UiText.text("앱을 쓰는 동안 끄기"), ui.theme.link)
    }

    private fun show(button: TextView, on: Boolean) {
        if (button.tag == on) return
        button.tag = on
        ui.showOn(button, on)
    }

    private fun on(way: Way) = if (way.scope == ConnectionDebugging.Scope.USB) ConnectionDebugging.usbEnabled(host.activity)
        else ConnectionDebugging.wirelessEnabled(host.activity)

    private fun press(way: Way) {
        val wanted = !on(way)
        val sent = ConnectionDebugging.request(host.activity, wanted, way.scope) { result -> handler.post { answered(way, wanted, result) } }
        if (!sent) host.say(UiText.text(ConnectionDebuggingPolicy.PERMISSION_WORDS))
    }

    private fun answered(way: Way, wanted: Boolean, result: Map<String, Any?>) {
        refresh()
        if (result["superseded"] == true || on(way) == wanted) return
        if (result["blocked"] == ConnectionDebuggingPolicy.NO_MAC_CONNECTION)
            host.say(UiText.text(ConnectionDebuggingPolicy.NO_MAC_CONNECTION_SHORT), UiText.text("연결 열기")) { host.go(V4Destinations.CONNECTION) }
        else host.say(UiText.text(ConnectionDebuggingPolicy.failureWords(result)))
    }

    private companion object { const val NARROW_DP = 272 }
}
