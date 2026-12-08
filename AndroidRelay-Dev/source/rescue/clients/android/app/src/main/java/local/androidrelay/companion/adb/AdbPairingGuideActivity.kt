package local.androidrelay.companion.adb

import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductTheme

@android.annotation.TargetApi(31)
class AdbPairingGuideActivity : LocalizedActivity() {
    private lateinit var heading: TextView
    private lateinit var detail: TextView
    private lateinit var code: TextView
    private lateinit var controls: LinearLayout
    private lateinit var keypad: LinearLayout
    private lateinit var connect: TextView
    private lateinit var next: TextView
    private lateinit var progress: LinearLayout
    private lateinit var stepUi: ProductComponents
    private var digits = ""
    private var launched = false
    private var enteredPip = false
    private var serviceSeen = false
    private var mode = MODE_SPLIT
    private val changed: () -> Unit = { runOnUiThread { render() }; Unit }
    private fun text(value: String) = UiText.text(value)
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        mode = AdbGuideIntent.startMode(state?.getString(MODE) ?: intent.getStringExtra(MODE))
        launched = state?.getBoolean("settingsLaunched") ?: false
        enteredPip = state?.getBoolean("enteredPip") ?: false
        title = text("ADB 페어링")
        OnDeviceAdb.initialize(this)
        val theme = ProductTheme(this)
        val ui = ProductComponents(this, theme)
        val root = ui.column(screen = true).apply {
            setPadding(dp(16), dp(12), dp(16), dp(12))
        }
        progress = ui.column()
        root.addView(progress)
        heading = ui.heading("")
        detail = ui.caption("").apply { setPadding(0, dp(6), 0, dp(8)) }
        root.addView(heading); root.addView(detail)
        controls = ui.column()
        root.addView(controls)
        code = ui.heading("").apply {
            textSize = 26f; gravity = Gravity.CENTER; letterSpacing = 0.16f
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO; isSaveEnabled = false
            setPadding(0, dp(14), 0, dp(14))
            background = theme.rounded(theme.glass, 14, theme.withAlpha(theme.label, 22))
        }
        controls.addView(code, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(10) })
        keypad = ui.column()
        controls.addView(keypad)
        listOf(listOf("1", "2", "3"), listOf("4", "5", "6"), listOf("7", "8", "9"), listOf("지우기", "0", "⌫")).forEach { labels ->
            val row = LinearLayout(this)
            labels.forEach { label -> row.addView(ui.action(text(label)) {
                digits = when (label) { "지우기" -> ""; "⌫" -> digits.dropLast(1); else -> if (digits.length < 6) digits + label else digits }
                render()
            }.apply { setPadding(0, 0, 0, 0) },
                LinearLayout.LayoutParams(0, dp(ProductTheme.MIN_TARGET_DP), 1f).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }) }
            keypad.addView(row)
        }
        connect = ui.action(text("페어링 연결")) {
            if (digits.length == 6 && AdbPairingService.pairingPort > 0 && !OnDeviceAdb.isBusy) {
                startService(Intent(this@AdbPairingGuideActivity, AdbPairingService::class.java)
                    .setAction(AdbPairingService.PAIR).putExtra(AdbPairingService.CODE, digits))
                digits = ""; render()
            }
        }
        controls.addView(connect, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        next = ui.action("") {
            when (AdbSetupGuide.view(adbSetupState(this@AdbPairingGuideActivity)).step) {
                AdbSetupGuide.Step.DONE -> finish()
                AdbSetupGuide.Step.RECOVER -> OnDeviceAdb.recover(this@AdbPairingGuideActivity, explicit = true)
                else -> { ensureService(); openSettings(mode) }
            }
        }
        controls.addView(next, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        controls.addView(ui.action(text("닫기"), ProductDialogAction.Role.SECONDARY) { finish() },
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        setContentView(ScrollView(this).apply {
            isFillViewport = true
            clipToPadding = false
            setBackgroundColor(theme.background)
            addView(root)
            ProductInsets.apply(this@AdbPairingGuideActivity, this)
        })
        stepUi = ui
        ProductSignals.addListener(changed)
        ensureService(); render()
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
    private fun pipParams(): PictureInPictureParams =
        PictureInPictureParams.Builder().setAspectRatio(Rational(16, 10)).setSeamlessResizeEnabled(false).build()
    private fun openSettings(requestedMode: String) {
        var adjacent = requestedMode == MODE_SPLIT && (Build.VERSION.SDK_INT >= 32 || isInMultiWindowMode)
        if (requestedMode == MODE_PIP && packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            enteredPip = runCatching { enterPictureInPictureMode(pipParams()) }.getOrDefault(false)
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
        val expired = serviceSeen && !AdbPairingService.running && view.step != AdbSetupGuide.Step.DONE
        if (!state.portReady || view.step != AdbSetupGuide.Step.CODE) digits = ""
        val number = view.number.coerceIn(1, 4)
        heading.text = text(view.title)
        progress.removeAllViews()
        if (!isInPictureInPictureMode) progress.addView(stepUi.stepProgress(number, 4, UiText.format("{0}/4 단계", number)))
        detail.text = text(when {
            expired -> "설정 시간이 지났어요. ‘다시 열기’를 눌러 계속해 주세요."
            isInPictureInPictureMode -> if (state.portReady) "알림을 내려 ‘코드 입력’에 6자리 코드를 입력해 주세요." else view.detail
            state.portReady -> "옆 설정 화면의 6자리 코드를 입력해 주세요."
            else -> view.detail
        })
        heading.textSize = if (isInPictureInPictureMode) 17f else 20f
        detail.textSize = if (isInPictureInPictureMode) 13f else 14f
        controls.visibility = if (isInPictureInPictureMode) View.GONE else View.VISIBLE
        code.text = digits.padEnd(6, '–')
        val ready = state.portReady && !OnDeviceAdb.isBusy && !expired
        code.visibility = if (ready) View.VISIBLE else View.GONE
        keypad.visibility = if (ready) View.VISIBLE else View.GONE
        connect.visibility = if (ready) View.VISIBLE else View.GONE
        connect.isEnabled = ready && digits.length == 6
        connect.alpha = if (connect.isEnabled) 1f else .42f
        next.visibility = if (ready || OnDeviceAdb.isBusy) View.GONE else View.VISIBLE
        next.text = text(if (expired) "다시 열기" else if (view.step == AdbSetupGuide.Step.DONE) "완료" else view.action)
    }
    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig); render()
    }
    override fun onConfigurationChanged(newConfig: Configuration) { super.onConfigurationChanged(newConfig); render() }
    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("settingsLaunched", launched)
        outState.putBoolean("enteredPip", enteredPip)
        outState.putString(MODE, mode)
        super.onSaveInstanceState(outState)
    }
    override fun onStop() {
        if (enteredPip && isInPictureInPictureMode) finish()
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
    }
}

internal object AdbGuideIntent {
    fun reopensSettings(mode: String?): Boolean = mode != AdbPairingGuideActivity.MODE_INPUT
    fun startMode(mode: String?): String = when (mode) {
        null, AdbPairingGuideActivity.MODE_INPUT -> AdbPairingGuideActivity.MODE_SPLIT
        else -> mode
    }
}
