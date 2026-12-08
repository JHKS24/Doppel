package local.androidrelay.companion

import local.androidrelay.companion.UiText

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.product.ProductFindPhone

class FindPhoneActivity : local.androidrelay.companion.LocalizedActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private var stopped = false
    override val darkSurface: Boolean get() = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        render()
        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    override fun onDestroy() {
        stopAlert()
        super.onDestroy()
    }

    private fun handleIntent(intent: Intent?) {
        if (intent?.action == ACTION_STOP) {
            stopAlertAndFinish()
        } else {
            startAlert()
        }
    }

    private fun startAlert() {
        stopped = false
        if (runCatching { ProductFindPhone.start(this) }.isFailure) { finishAndRemoveTask(); return }
        handler.removeCallbacksAndMessages(null)
        handler.postDelayed(::stopAlertAndFinish, MAX_RING_MILLIS)
    }

    private fun stopAlertAndFinish() {
        stopAlert()
        finishAndRemoveTask()
    }

    private fun stopAlert() {
        if (stopped) return
        stopped = true
        handler.removeCallbacksAndMessages(null)
        ProductFindPhone.stop()
    }

    private fun render() {
        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()

        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(28), dp(36), dp(28), dp(36))
            setBackgroundColor(Color.rgb(20, 26, 32))

            addView(TextView(this@FindPhoneActivity).apply {
                text = "📱"
                textSize = 56f
                gravity = Gravity.CENTER
            })
            addView(TextView(this@FindPhoneActivity).apply {
                text = UiText.text("여기에 있어요")
                textSize = 30f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
                setPadding(0, dp(18), 0, dp(8))
            })
            addView(TextView(this@FindPhoneActivity).apply {
                text = getString(R.string.find_phone_detail)
                textSize = 16f
                setTextColor(Color.LTGRAY)
                gravity = Gravity.CENTER
                setPadding(0, 0, 0, dp(28))
            })
            addView(Button(this@FindPhoneActivity).apply {
                text = UiText.text("알림 끄기")
                isAllCaps = false
                textSize = 17f
                setOnClickListener { stopAlertAndFinish() }
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ))
        })
    }

    companion object {
        const val ACTION_FIND = "local.androidrelay.action.FIND_PHONE"
        const val ACTION_STOP = "local.androidrelay.action.STOP_FIND_PHONE"
        private const val MAX_RING_MILLIS = 60_000L
    }
}
