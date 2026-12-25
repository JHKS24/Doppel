package local.androidrelay.companion

import local.androidrelay.companion.UiText
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager
import android.widget.ScrollView
import android.widget.LinearLayout
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductGlyphView
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductType
import local.androidrelay.companion.product.ProductFindPhone
import local.androidrelay.companion.product.ProductSignals


class FindPhoneActivity : local.androidrelay.companion.LocalizedActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private var stopped = false
    private val ended: () -> Unit = {
        handler.post { if (!isFinishing && !ProductFindPhone.alerting) close() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        render()
        ProductSignals.addListener(ended)
        if (!ProductFindPhone.alerting) close()
    }

    override fun onPause() {
        if (isFinishing) stopAlert()
        super.onPause()
    }

    override fun onDestroy() {
        ProductSignals.removeListener(ended)
        handler.removeCallbacksAndMessages(null)
        if (isFinishing) stopAlert()
        super.onDestroy()
    }

    private fun close() {
        stopped = true
        finishAndRemoveTask()
    }

    private fun stopAlertAndFinish() {
        stopAlert()
        finishAndRemoveTask()
    }

    private fun stopAlert() {
        if (stopped) return
        stopped = true
        ProductFindPhone.stop()
    }

    private fun render() {
        val ui = ProductComponents(this)
        val theme = ui.theme
        val content = ui.column().apply {
            gravity = Gravity.CENTER
            setPadding(theme.dp(24), theme.dp(32), theme.dp(24), theme.dp(32))
            addView(ProductGlyphView(context, "phone", theme.link), LinearLayout.LayoutParams(theme.dp(56), theme.dp(56)))
            addView(ui.space(20))
            addView(ui.text(UiText.text("여기에 있어요"), ProductType.PAGE, strong = true).apply { gravity = Gravity.CENTER })
            addView(ui.space(8))
            addView(ui.text(getString(R.string.find_phone_detail), ProductType.BODY, theme.secondary).apply { gravity = Gravity.CENTER })
            addView(ui.space(28))
            addView(ui.mainButton(UiText.text("소리 멈추기")) { stopAlertAndFinish() }, LinearLayout.LayoutParams(-1, -2))
        }
        val screen = ScrollView(this).apply {
            background = theme.screen()
            isFillViewport = true
            addView(content)
        }
        setContentView(screen)
        ProductInsets.apply(this, screen)
    }

    companion object {
        fun showing(context: Context): Intent = Intent(context, FindPhoneActivity::class.java)
    }
}
