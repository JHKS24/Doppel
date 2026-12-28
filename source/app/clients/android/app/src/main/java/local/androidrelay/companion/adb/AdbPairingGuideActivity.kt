package local.androidrelay.companion.adb

import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductCodeBoxes
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductConnectPicture
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductPip
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductType

@android.annotation.TargetApi(31)
class AdbPairingGuideActivity : LocalizedActivity() {
    private lateinit var heading: TextView
    private lateinit var detail: TextView
    private lateinit var code: ProductCodeBoxes
    private lateinit var manual: TextView
    private lateinit var picture: ProductConnectPicture
    private lateinit var controls: LinearLayout
    private lateinit var keypad: LinearLayout
    private lateinit var connect: TextView
    private lateinit var next: TextView
    private lateinit var close: TextView
    private lateinit var buttons: LinearLayout
    private lateinit var progress: LinearLayout
    private lateinit var stepUi: ProductComponents
    private lateinit var scroll: ScrollView
    private lateinit var root: ProductPip.Column
    private var asksCode = false
    private var digits = ""
    private var lowKeys: Boolean? = null
    private var tight: Boolean? = null
    private var launched = false
    private var enteredPip = false
    private var serviceSeen = false
    private var mode = MODE_SPLIT
    private val changed: () -> Unit = { runOnUiThread { render() }; Unit }
    private fun text(value: String) = UiText.text(value)
    private fun dp(value: Int) = stepUi.theme.dp(value)

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        mode = AdbGuideIntent.startMode(state?.getString(MODE) ?: intent.getStringExtra(MODE))
        launched = state?.getBoolean("settingsLaunched") ?: false
        enteredPip = state?.getBoolean("enteredPip") ?: false
        title = text("ADB 페어링")
        OnDeviceAdb.initialize(this)
        val theme = ProductTheme(this)
        val ui = ProductComponents(this, theme)
        stepUi = ui
        root = ProductPip.Column(this, theme).apply {
            setPadding(dp(16), dp(12), dp(16), dp(12))
        }
        picture = ProductConnectPicture(this, theme).apply { wireless = true; connected = true }
        root.addView(picture, LinearLayout.LayoutParams(-1, -2).apply { gravity = Gravity.CENTER_HORIZONTAL; bottomMargin = dp(26) })
        progress = ui.column()
        root.addView(progress)
        heading = ui.heading("")
        detail = ui.line("").apply { setPadding(0, dp(8), 0, dp(8)) }
        root.addView(heading, LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(8), dp(6), dp(8), 0) })
        root.addView(detail, LinearLayout.LayoutParams(-1, -2).apply { marginStart = dp(8); marginEnd = dp(8) })
        controls = ui.column()
        root.addView(controls)
        code = ProductCodeBoxes(this, ui, 6)
        controls.addView(code)
        manual = ui.link(text("코드와 포트 직접 입력")) { AdbManualSheets(this, ui).pairing() }
        keypad = ui.column()
        controls.addView(keypad)
        connect = ui.mainButton(text("페어링하기")) {
            if (digits.length == 6 && AdbPairingService.pairingPort > 0 && !OnDeviceAdb.isBusy) {
                startService(Intent(this@AdbPairingGuideActivity, AdbPairingService::class.java)
                    .setAction(AdbPairingService.PAIR).putExtra(AdbPairingService.CODE, digits))
                digits = ""; render()
            }
        }
        next = ui.mainButton("") {
            when (AdbSetupGuide.view(adbSetupState(this@AdbPairingGuideActivity)).step) {
                AdbSetupGuide.Step.DONE -> finish()
                AdbSetupGuide.Step.RECOVER -> { ensureService(); OnDeviceAdb.recover(this@AdbPairingGuideActivity, explicit = true) }
                else -> { ensureService(); openSettings(mode) }
            }
        }
        close = ui.ghostButton(text("닫기")) { finish() }
        buttons = ui.column()
        controls.addView(buttons)
        scroll = ScrollView(this).apply {
            isFillViewport = true
            setBackgroundColor(theme.background)
            addView(root)
            ProductInsets.apply(this@AdbPairingGuideActivity, this)
        }
        setContentView(scroll)
        ProductSignals.addListener(changed)
        ensureService(); render()
    }

    private fun fit(low: Boolean) {
        if (tight == low) return
        tight = low
        code.low(low)
        code.layoutParams = LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(8), if (low) 0 else dp(8), dp(8), dp(if (low) 8 else 12)) }
        listOf(connect, close).forEach { (it.parent as? ViewGroup)?.removeView(it) }
        buttons.removeAllViews()
        (if (low) listOf(stepUi.actionRow(close, connect), manual, next) else listOf(connect, manual, next, close)).forEach {
            buttons.addView(it, if (it === manual) LinearLayout.LayoutParams(-2, -2).apply { gravity = Gravity.CENTER_HORIZONTAL }
                else LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        }
    }

    private fun placeKeys(low: Boolean) {
        if (lowKeys == low) return
        lowKeys = low
        keypad.removeAllViews()
        val rows = if (low) listOf(listOf("1", "2", "3", "4", "5", BACK), listOf("6", "7", "8", "9", "0", CLEAR))
            else listOf(listOf("1", "2", "3"), listOf("4", "5", "6"), listOf("7", "8", "9"), listOf(CLEAR, "0", BACK))
        rows.forEachIndexed { index, labels ->
            val row = LinearLayout(this)
            labels.forEachIndexed { column, label ->
                val key = when (label) {
                    CLEAR -> stepUi.controlButton(text("지우기")) { digits = ""; render() }.apply { if (low) setPadding(0, 0, 0, 0) }
                    BACK -> stepUi.controlKey("backspace", text("한 자리 지우기")) { digits = digits.dropLast(1); render() }
                    else -> stepUi.controlButton(label) { if (digits.length < 6) digits += label; render() }
                }
                row.addView(key, LinearLayout.LayoutParams(0, -1, 1f).apply { if (column > 0) marginStart = dp(8) })
            }
            keypad.addView(row, LinearLayout.LayoutParams(-1, -2).apply { if (index > 0) topMargin = dp(8) })
        }
    }

    private fun ensureService() {
        startForegroundService(Intent(this, AdbPairingService::class.java))
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !launched) {
            launched = true
            window.decorView.post { if (!isFinishing) openSettings(mode) }
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent); setIntent(intent)
        if (!AdbGuideIntent.reopensSettings(intent.getStringExtra(MODE))) { render(); return }
        mode = intent.getStringExtra(MODE) ?: MODE_SPLIT
        digits = ""; launched = false
        if (hasWindowFocus() && !isInPictureInPictureMode) {
            launched = true; window.decorView.post { if (!isFinishing) openSettings(mode) }
        }
    }
    private fun openSettings(requestedMode: String) {
        var adjacent = requestedMode == MODE_SPLIT && (Build.VERSION.SDK_INT >= 32 || isInMultiWindowMode)
        if (requestedMode == MODE_PIP && ProductPip.offered(this)) {
            enteredPip = ProductPip.enter(this, ProductPip.params())
            if (!enteredPip) adjacent = Build.VERSION.SDK_INT >= 32
        }
        val settings = AdbSetupNavigation.intent(this, adbSetupState(this)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (adjacent) settings.addFlags(Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        else settings.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        runCatching { startActivity(settings) }.onFailure { startActivity(settings.setPackage(null)) }
    }
    private fun render() {
        if (!::heading.isInitialized || isFinishing) return
        val state = adbSetupState(this)
        val view = AdbSetupGuide.view(state)
        serviceSeen = serviceSeen || AdbPairingService.running
        if (serviceSeen && AdbPairingService.cancelled) { finish(); return }
        val expired = serviceSeen && !AdbPairingService.running && view.step != AdbSetupGuide.Step.DONE
        if (!state.portReady || view.step != AdbSetupGuide.Step.CODE) digits = ""
        val number = view.number.coerceIn(1, 4)
        val small = if (isInPictureInPictureMode) AdbSetupGuide.small(state, expired) else null
        val side = dp(if (small == null) 16 else 8)
        root.setPadding(side, root.paddingTop, side, root.paddingBottom)
        root.spares = if (small == null) emptyList() else listOf(detail)
        detail.setPadding(0, dp(if (small == null) 8 else 4), 0, dp(if (small == null) 8 else 0))
        heading.text = text(small?.first ?: view.title)
        progress.removeAllViews()
        if (!isInPictureInPictureMode) progress.addView(stepUi.steps(text("ADB 페어링"), number, 4))
        detail.text = text(when {
            small != null -> small.second
            expired -> "설정 시간이 지났어요. ‘다시 열기’를 눌러 계속해 주세요."
            state.portReady -> "옆 설정 화면의 6자리 코드를 입력해 주세요."
            else -> view.detail
        })
        val window = windowManager.currentWindowMetrics.bounds
        val roomy = !isInMultiWindowMode && window.height() >= dp(ROOMY_DP)
        heading.textSize = if (isInPictureInPictureMode) ProductType.BODY else if (roomy) ProductType.PAGE else ProductType.SHEET
        detail.textSize = if (isInPictureInPictureMode) ProductType.CAPTION else ProductType.VALUE
        picture.visibility = if (roomy && !isInPictureInPictureMode) View.VISIBLE else View.GONE
        val low = window.height() < dp(LOW_DP)
        placeKeys(low && window.width() >= dp(WIDE_DP) * resources.configuration.fontScale)
        controls.visibility = if (isInPictureInPictureMode) View.GONE else View.VISIBLE
        code.show(digits)
        val ready = state.portReady && !OnDeviceAdb.isBusy && !expired
        fit(low && ready)
        code.visibility = if (ready) View.VISIBLE else View.GONE
        detail.visibility = if (ready && low && !isInPictureInPictureMode) View.GONE else View.VISIBLE
        keypad.visibility = if (ready) View.VISIBLE else View.GONE
        manual.visibility = if (view.step == AdbSetupGuide.Step.CODE && !OnDeviceAdb.isBusy) View.VISIBLE else View.GONE
        connect.visibility = if (ready) View.VISIBLE else View.GONE
        connect.isEnabled = ready && digits.length == 6
        next.visibility = if (ready || OnDeviceAdb.isBusy) View.GONE else View.VISIBLE
        next.text = text(if (expired) "다시 열기" else if (view.step == AdbSetupGuide.Step.DONE) "완료" else view.action)
        if (asksCode != ready) {
            asksCode = ready
            scroll.post { scroll.scrollTo(0, if (asksCode && keysHidden()) controls.top + code.top else 0) }
        }
    }

    private fun keysHidden() = controls.top + keypad.bottom > scroll.height - scroll.paddingTop - scroll.paddingBottom

    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig); render()
    }
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        asksCode = false
        render()
    }
    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("settingsLaunched", launched)
        outState.putBoolean("enteredPip", enteredPip)
        outState.putString(MODE, mode)
        super.onSaveInstanceState(outState)
    }
    override fun onStop() {
        if (enteredPip && ProductPip.closed(this)) finish()
        super.onStop()
    }
    override fun onDestroy() {
        digits = ""; ProductSignals.removeListener(changed)
        if (isFinishing && !OnDeviceAdb.isBusy) stopService(Intent(this, AdbPairingService::class.java))
        super.onDestroy()
    }
    companion object {
        const val MODE = "guideMode"
        const val MODE_SPLIT = "split"
        const val MODE_PIP = "pip"
        const val MODE_INPUT = "input"
        private const val ROOMY_DP = 720
        private const val LOW_DP = 560
        private const val WIDE_DP = 360
        private const val CLEAR = "clear"
        private const val BACK = "backspace"
    }
}

internal object AdbGuideIntent {
    fun reopensSettings(mode: String?): Boolean = mode != AdbPairingGuideActivity.MODE_INPUT
    fun startMode(mode: String?): String = when (mode) {
        null, AdbPairingGuideActivity.MODE_INPUT -> AdbPairingGuideActivity.MODE_SPLIT
        else -> mode
    }
}
