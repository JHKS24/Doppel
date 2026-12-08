package local.androidrelay.companion.guard

import local.androidrelay.companion.UiText

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View

class GuardPracticeView(context: Context) : View(context) {
    private val d = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val drag = EscapeDrag()
    private val unlockDrawing = GuardUnlockDrawing(d, resources.displayMetrics.scaledDensity)
    private var completed = false
    init { minimumHeight = (360 * d).toInt(); contentDescription = UiText.text("원을 오른쪽 끝으로 옮겨 보세요") }
    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(Color.BLACK)
        paint.color = Color.LTGRAY; paint.textSize = 16 * d; paint.textAlign = Paint.Align.CENTER
        canvas.drawText(if (completed) UiText.text("휴대폰을 사용할 수 있어요") else UiText.text("Mac에서 사용 중"), width / 2f, height * .30f, paint)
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
            performHapticFeedback(HapticFeedbackConstants.CONFIRM)
            announceForAccessibility(UiText.text("보호 해제 연습 완료"))
        }
        postInvalidateOnAnimation(); return true
    }
}
