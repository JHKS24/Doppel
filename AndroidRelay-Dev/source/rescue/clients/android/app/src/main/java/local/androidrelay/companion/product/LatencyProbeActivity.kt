package local.androidrelay.companion.product

import android.app.Activity
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager

class LatencyProbeActivity : Activity() {
    private var probeNonce = ""
    private var probeRequestID = ""
    private val handler = Handler(Looper.getMainLooper())
    private var probeView: View? = null
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.attributes = window.attributes.apply {
            if (android.os.Build.VERSION.SDK_INT >= 28) layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
        if (!showProbe(intent)) finish()
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (!showProbe(intent) && !ProductLatencyProbe.admitted(probeNonce, probeRequestID)) finish()
    }
    private fun showProbe(request: Intent): Boolean {
        val nonce = request.getStringExtra("nonce") ?: ""
        val requestID = request.getStringExtra("requestID") ?: ""
        val remaining = ProductLatencyProbe.remainingMillis(nonce, requestID) ?: return false
        val scene = ProductLatencyProbe.scene(nonce, requestID) ?: return false
        if (probeNonce == nonce && probeRequestID == requestID) return true
        setIntent(request)
        probeNonce = nonce; probeRequestID = requestID
        handler.removeCallbacksAndMessages(null)
        val view = object : View(this) {
            private val paint = Paint().apply { isAntiAlias = false }
            private var sequence = 0L
            private var animationFrame = 0L
            private var lastAuthorityCheck = 0L
            override fun onDraw(canvas: Canvas) {
                val now = android.os.SystemClock.elapsedRealtime()
                if (now - lastAuthorityCheck >= 1000) {
                    lastAuthorityCheck = now
                    if (!ProductLatencyProbe.admitted(nonce, requestID)) {
                        if (ProductLatencyProbe.matches(nonce, requestID)) finish()
                        return
                    }
                }
                canvas.drawColor(Color.rgb(96, 96, 96))
                if (hasWindowFocus()) ProductLatencyProbe.shown(nonce, requestID)
                if (scene == LatencyProbeScene.UI_MOTION) {
                    LatencyProbeUIScene.draw(canvas, paint, width, height, animationFrame)
                }
                val bytes = LatencyProbePattern.bytes(nonce, sequence)
                for (row in 0..15) for (column in 0..15) {
                    paint.color = if (LatencyProbePattern.white(row, column, bytes)) Color.WHITE else Color.BLACK
                    val inset = if (scene == LatencyProbeScene.UI_MOTION) .15f else 0f
                    canvas.drawRect(width * (.1f + .8f * (column + inset) / 16), height * (.1f + .8f * (row + inset) / 16),
                        width * (.1f + .8f * (column + 1 - inset) / 16), height * (.1f + .8f * (row + 1 - inset) / 16), paint)
                }
                if (scene != LatencyProbeScene.STILL) {
                    val left = (animationFrame++ % 120) / 120f * width * .8f
                    paint.color = Color.WHITE
                    canvas.drawRect(left, height * .94f, left + width * .2f, height * .98f, paint)
                    if (isAttachedToWindow && windowVisibility == VISIBLE) postInvalidateOnAnimation()
                }
            }
            override fun onTouchEvent(event: MotionEvent): Boolean {
                if (!ProductLatencyProbe.admitted(nonce, requestID)) {
                    if (ProductLatencyProbe.matches(nonce, requestID)) finish()
                    return true
                }
                if (event.actionMasked == MotionEvent.ACTION_DOWN) {
                    if (sequence == 0xffffffffL) { finish(); return true }
                    sequence += 1; invalidate()
                }
                return true
            }
        }
        probeView = view
        setContentView(view)
        handler.postDelayed({
            if (ProductLatencyProbe.matches(nonce, requestID)) finish()
        }, remaining)
        return true
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) probeView?.invalidate()
    }
    override fun onDestroy() { ProductLatencyProbe.finished(probeNonce, probeRequestID); handler.removeCallbacksAndMessages(null); super.onDestroy() }
}
