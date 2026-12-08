package local.androidrelay.companion.guard

import local.androidrelay.companion.UiText

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint

class GuardUnlockDrawing(private val density: Float, private val scaledDensity: Float) {
    companion object {
        const val TRACK = 0xFF5B6573.toInt()
    }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    fun draw(canvas: Canvas, track: EscapeDrag.Track, progress: Float, completed: Boolean) {
        val d = density
        val x = track.startX + track.distance * progress
        paint.style = Paint.Style.STROKE; paint.strokeCap = Paint.Cap.ROUND
        paint.strokeWidth = 3f * d; paint.color = TRACK
        canvas.drawLine(track.startX, track.y, track.targetX, track.y, paint)
        paint.color = if (completed) Color.rgb(67, 205, 139) else Color.rgb(109, 124, 143)
        paint.strokeWidth = 2f * d
        canvas.drawCircle(track.targetX, track.y, track.radius + 5f * d, paint)
        if (!completed) {
            paint.color = Color.rgb(144, 157, 174)
            canvas.drawLine(track.targetX - 5f*d, track.y, track.targetX + 5f*d, track.y, paint)
            canvas.drawLine(track.targetX, track.y - 5f*d, track.targetX, track.y + 5f*d, paint)
        }
        paint.style = Paint.Style.FILL
        paint.color = if (completed) Color.rgb(67, 205, 139) else Color.rgb(230, 238, 248)
        canvas.drawCircle(x, track.y, track.radius, paint)
        paint.style = Paint.Style.STROKE; paint.strokeWidth = 3f*d
        paint.color = Color.rgb(24, 35, 48)
        if (completed) {
            canvas.drawLine(x-9f*d, track.y, x-2f*d, track.y+7f*d, paint)
            canvas.drawLine(x-2f*d, track.y+7f*d, x+11f*d, track.y-8f*d, paint)
        } else {
            canvas.drawLine(x-6f*d, track.y-8f*d, x+3f*d, track.y, paint)
            canvas.drawLine(x+3f*d, track.y, x-6f*d, track.y+8f*d, paint)
        }
        paint.style = Paint.Style.FILL; paint.textAlign = Paint.Align.CENTER
        paint.color = if (completed) Color.rgb(67, 205, 139) else Color.rgb(181, 191, 205)
        paint.textSize = 15f * scaledDensity
        canvas.drawText(if (completed) UiText.text("완료") else UiText.text("원을 오른쪽 끝으로 이동"), (track.startX + track.targetX) / 2,
            track.y + track.radius + 34f*d, paint)
    }
}
