package local.androidrelay.companion.guard

import local.androidrelay.companion.UiText

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.PorterDuff
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.HapticFeedbackConstants

class GuardView(context: Context) : SurfaceView(context), SurfaceHolder.Callback {
    enum class Mode { HIDDEN, PROTECTED }
    private val presentation = GuardPresentation(android.os.SystemClock::elapsedRealtime)
    private val guidanceTick = object : Runnable {
        override fun run() {
            val expired = presentation.expire()
            if (expired) progress = 0f
            render()
            if (expired) guidanceChanged?.invoke(false)
            if (instructionsVisible) postDelayed(this, 250)
        }
    }
    var mode = Mode.HIDDEN; set(value) {
        field = value
        removeCallbacks(guidanceTick)
        completed = false; progress = 0f
        when (value) {
            Mode.PROTECTED -> presentation.protect()
            Mode.HIDDEN -> presentation.release()
        }
        render()
    }
    var progress = 0f; private set
    private var completed = false
    private var renderPending = false
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val dp = resources.displayMetrics.density
    private val sp = resources.displayMetrics.scaledDensity
    private val unlockDrawing = GuardUnlockDrawing(dp, sp)
    private var viewportWidth = 0
    private var viewportHeight = 0
    var surfaceChanged: ((Boolean) -> Unit)? = null
    var guidanceChanged: ((Boolean) -> Unit)? = null
    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        isFocusable = false
        holder.setFormat(PixelFormat.TRANSLUCENT)
        holder.addCallback(this)
        setZOrderOnTop(true)
    }
    val instructionsVisible get() = presentation.stage == GuardPresentation.Stage.GUIDANCE
    fun revealInstructions(): Boolean = presentation.reveal().also {
        if (it) {
            render(); guidanceChanged?.invoke(true)
            removeCallbacks(guidanceTick); postDelayed(guidanceTick, 250)
        }
    }
    fun updateDrag(value: Float, dragging: Boolean) {
        presentation.interaction(dragging)
        if (progress == value) return
        progress = value
        if (!renderPending) {
            renderPending = true
            postOnAnimation { renderPending = false; render() }
        }
    }
    fun completeEscape() {
        completed = true; progress = 1f
        presentation.interaction(true)
        performHapticFeedback(HapticFeedbackConstants.CONFIRM)
        render()
    }
    fun updateViewport(width: Int, height: Int) {
        viewportWidth = width; viewportHeight = height
        render()
    }
    override fun surfaceCreated(holder: SurfaceHolder) { surfaceChanged?.invoke(false); render() }
    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        surfaceChanged?.invoke(false); render()
    }
    override fun surfaceDestroyed(holder: SurfaceHolder) { removeCallbacks(guidanceTick); surfaceChanged?.invoke(true) }
    private fun render() {
        if (!holder.surface.isValid) return
        val canvas = holder.lockCanvas() ?: return
        try { drawProtectionLayer(canvas) } finally { holder.unlockCanvasAndPost(canvas) }
    }
    private fun drawProtectionLayer(canvas: Canvas) {
        when(mode) {
            Mode.HIDDEN -> canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            Mode.PROTECTED -> drawProtection(canvas)
        }
    }
    private fun drawProtection(canvas: Canvas) {
        canvas.drawColor(Color.BLACK)
        if (!instructionsVisible) return
        val width = viewportWidth.takeIf { it > 0 } ?: width
        val height = viewportHeight.takeIf { it > 0 } ?: height
        paint.textAlign = Paint.Align.CENTER
        paint.color = Color.rgb(215, 219, 226); paint.textSize = 42f * sp
        canvas.drawText(android.text.format.DateFormat.format("HH:mm", java.util.Date()).toString(), width / 2f, height * .27f, paint)
        paint.color = Color.rgb(170, 174, 180); paint.textSize = 18f * sp
        canvas.drawText(UiText.text("Mac에서 사용 중"), width / 2f, height * .36f, paint)
        unlockDrawing.draw(canvas, EscapeDrag.track(width.toFloat(), height.toFloat(), dp), progress, completed)
    }
}
