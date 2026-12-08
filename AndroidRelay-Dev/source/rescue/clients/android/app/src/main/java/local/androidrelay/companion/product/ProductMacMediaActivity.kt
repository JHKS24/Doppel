package local.androidrelay.companion.product

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.widget.*
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.*

class ProductMacMediaActivity : LocalizedActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var body: LinearLayout
    private lateinit var status: TextView
    private lateinit var productTheme: ProductTheme
    private val observation = MacMediaObservationLease()
    private val epoch get() = observation.epoch
    private val resumed get() = observation.active
    private var reading: Boolean
        get() = observation.reading
        set(value) { observation.reading = value }
    private var busy: Boolean
        get() = observation.busy
        set(value) { observation.busy = value }
    private var mac = MacControlUiState(message = "")
    private var players: List<MacMediaPlayer> = emptyList()
    private var selected: String? = null
    private var loaded = false
    private var failure: String?
        get() = observation.failure
        set(value) { observation.failure = value }
    private val seeking get() = observation.seeking
    private val observer: (MacControlUiState) -> Unit = { next ->
        if (observation.route(if (next.connected) next.connectionToken else "")) {
            handler.removeCallbacks(poll)
            players = emptyList(); selected = null; failure = null; loaded = false
        }
        mac = next
        render()
        if (resumed && !reading && !busy && next.connected && next.mediaSupported && players.isEmpty()) refresh()
    }
    private val poll = Runnable { refresh() }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        productTheme = ProductTheme(this)
        val ui = ProductComponents(this, productTheme)
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL
            setPadding(productTheme.dp(productTheme.gutter), productTheme.dp(4), productTheme.dp(productTheme.gutter), productTheme.dp(24)) }
        setContentView(ProductScreens.frame(this, ui, UiText.text("Mac 미디어"), body))
        findViewById<android.view.View>(android.R.id.content).requestApplyInsets()
        render()
    }
    override fun onResume() { super.onResume(); observation.resume(); MacControlClient.addListener(observer); refresh() }
    override fun onPause() { stopObservation(); super.onPause() }
    override fun onStop() { stopObservation(); super.onStop() }
    private fun stopObservation() {
        observation.pause()
        handler.removeCallbacks(poll)
        MacControlClient.removeListener(observer)
    }
    private fun refresh() {
        handler.removeCallbacks(poll)
        if (!resumed || reading || busy || seeking || !mac.connected || !mac.mediaSupported) return
        reading = true
        val captured = epoch
        MacControlClient.mediaState { reply ->
            if (!observation.observed(captured, reply?.ok == true,
                UiText.text(if (reply?.error == MacControlRemoteError.PERMISSION_DENIED) "Mac에서 자동화 권한을 허용해 주세요" else "미디어 상태 확인 실패"))) return@mediaState
            reading = false
            loaded = reply?.ok == true
            players = if (loaded) reply?.state?.mediaPlayers?.value.orEmpty() else emptyList()
            render()
            handler.postDelayed(poll, 2000)
        }
    }
    private fun command(player: MacMediaPlayer, operation: String, position: Double? = null, expectedEpoch: Long) {
        if (!observation.accepts(expectedEpoch) || busy || !mac.connected || !mac.mediaSupported || player.error != null || player.revision == null) return
        observation.beginMutation(); reading = false
        busy = true; failure = null; handler.removeCallbacks(poll); render()
        val captured = epoch
        MacControlClient.mediaCommand(MacMediaInput(player.id, player.revision, operation, position)) { reply ->
            if (!observation.observed(captured, reply?.ok == true,
                UiText.text(if (reply?.error == MacControlRemoteError.STALE) "곡이 바뀌었어요. 다시 확인해 주세요" else "미디어 제어 실패"))) return@mediaCommand
            busy = false
            if (reply?.ok == true) {
                players = reply.state?.mediaPlayers?.value.orEmpty(); loaded = true
                render(); handler.removeCallbacks(poll); handler.postDelayed(poll, 2000)
            } else { render(); refresh() }
        }
    }
    private fun render() {
        if (!::body.isInitialized || !::productTheme.isInitialized) return
        renderContent()
        themeProductPage(body, productTheme)
    }
    private fun renderContent() {
        if (seeking) return
        val renderingEpoch = epoch
        body.removeAllViews()
        status =TextView(this).apply {
            text = MacMediaPresentation.status(failure, mac.connected, mac.mediaSupported, busy, loaded, players.isEmpty())
            textSize = 15f
        }; body.addView(status)
        if (selected !in players.map { it.id }) selected = players.firstOrNull { it.error == null }?.id ?: players.firstOrNull()?.id
        players.forEach { player ->
            body.addView(Button(this).apply {
                text = player.name + if (selected == player.id) " ✓" else ""
                setOnClickListener { selected = player.id; render() }
            })
        }
        val player = players.firstOrNull { it.id == selected } ?: return
        if (player.error != null) {
            body.addView(TextView(this).apply { text = UiText.text(when (player.error) {
                MacControlRemoteError.PERMISSION_DENIED -> "Mac 설정에서 미디어 자동화 권한을 허용해 주세요"
                MacControlRemoteError.UNSUPPORTED -> "Mac에서 이 재생 앱을 열어 주세요"
                else -> "이 재생 앱을 지금 제어할 수 없어요"
            }) }); return
        }
        body.addView(TextView(this).apply { text = player.title.orEmpty(); textSize = 22f; setPadding(0, dp(20), 0, dp(8)) })
        body.addView(TextView(this).apply { text = player.artist.orEmpty(); textSize = 16f })
        body.addView(LinearLayout(this).apply {
            gravity = Gravity.CENTER
            listOf("previous" to "이전", (if (player.playing == true) "pause" else "play") to (if (player.playing == true) "일시 정지" else "재생"), "next" to "다음").forEach { (op, title) ->
                addView(Button(this@ProductMacMediaActivity).apply { text = UiText.text(title); isEnabled = !busy; setOnClickListener { command(player, op, expectedEpoch = renderingEpoch) } }, LinearLayout.LayoutParams(0, -2, 1f))
            }
        })
        val duration = player.duration ?: 0.0
        if (duration > 0) body.addView(SeekBar(this).apply {
            max = 1000; progress = (((player.position ?: 0.0) / duration) * max).toInt(); isEnabled = !busy
            ProductSliderColors.apply(this, productTheme)
            var seekEpoch: Long? = null
            setOnTouchListener { _, event ->
                if (event.actionMasked != MotionEvent.ACTION_CANCEL) return@setOnTouchListener false
                val captured = seekEpoch
                seekEpoch = null
                if (captured != null && observation.cancelSeek(captured)) {
                    handler.removeCallbacks(poll)
                    render(); refresh()
                }
                true
            }
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: SeekBar, value: Int, user: Boolean) {}
                override fun onStartTrackingTouch(bar: SeekBar) {
                    if (!observation.beginSeek(renderingEpoch)) return
                    seekEpoch = epoch
                    handler.removeCallbacks(poll)
                }
                override fun onStopTrackingTouch(bar: SeekBar) {
                    val captured = seekEpoch ?: return
                    seekEpoch = null
                    if (!observation.finishSeek(captured)) return
                    command(player, "seek", duration * bar.progress / bar.max, captured)
                    render(); refresh()
                }
            })
        })
    }
    private fun dp(value: Int) = (resources.displayMetrics.density * value).toInt()
}

internal object MacMediaPresentation {
    fun status(failure: String?, connected: Boolean, supported: Boolean, busy: Boolean, loaded: Boolean, empty: Boolean): String =
        failure ?: UiText.text(when {
            !connected -> "Mac 연결 필요"
            !supported -> "Mac 앱 업데이트 필요"
            busy -> "제어 확인 중"
            empty -> if (loaded) "재생 중인 앱이 없어요" else "미디어 상태 확인 중"
            else -> "연결됨"
        })
}
