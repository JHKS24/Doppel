package local.androidrelay.companion.guard

import local.androidrelay.companion.UiText

import android.content.Context
import android.graphics.Canvas
import local.androidrelay.companion.product.ProductTheme
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View

class GuardPracticeView(context: Context) : View(context) {
    private val d = resources.displayMetrics.density
    private val drag = EscapeDrag()
    private val unlockDrawing = GuardUnlockDrawing(resources.displayMetrics)
    private val back = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = ProductTheme.BLACK }
    private var completed = false
    init { minimumHeight = ((resources.configuration.screenHeightDp - 180).coerceIn(200, 360) * d).toInt(); contentDescription = UiText.text("원을 오른쪽 끝까지 밀어 보세요") }
    override fun onDraw(canvas: Canvas) {
        canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), 14 * d, 14 * d, back)
        unlockDrawing.heading(canvas, width.toFloat(), height.toFloat(),
            if (completed) UiText.text("가리기가 해제됐어요") else UiText.text("Mac에서 사용 중"))
        unlockDrawing.draw(canvas, EscapeDrag.track(width.toFloat(), height.toFloat(), d), drag.progress, completed)
    }
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (completed) return true
        val track = EscapeDrag.track(width.toFloat(), height.toFloat(), d)
        when(event.actionMasked) {
            MotionEvent.ACTION_DOWN -> drag.down(event.x, event.y, event.getPointerId(0), event.pointerCount, track)
            MotionEvent.ACTION_MOVE -> completed = drag.move(event.x, event.y, event.getPointerId(0), event.pointerCount)
            MotionEvent.ACTION_UP -> completed = drag.up(event.x, event.y, event.getPointerId(0), event.pointerCount)
            else -> drag.reset()
        }
        if (completed) {
            contentDescription = UiText.text("가리기가 해제됐어요")
            performHapticFeedback(HapticFeedbackConstants.CONFIRM)
            announceForAccessibility(UiText.text("보호 해제 연습 완료"))
        }
        postInvalidateOnAnimation(); return true
    }
}
