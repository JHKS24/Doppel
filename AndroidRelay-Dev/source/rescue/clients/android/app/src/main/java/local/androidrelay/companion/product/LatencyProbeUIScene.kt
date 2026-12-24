package local.androidrelay.companion.product

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint

internal enum class LatencyProbeScene(val wire: String) {
    MOVING("moving"), STILL("still"), UI_MOTION("uiMotion")
}

internal object LatencyProbeUIScene {
    fun scroll(frame: Long): Float = (frame % 1440) / 1440f * 12f
    fun thumbnailColor(card: Int, x: Int, y: Int, frame: Long): Int {
        val phase = ((frame % 240) / 8).toInt()
        val ridge = ((x * x + y * 3 + card * 7 + phase) % 31)
        return (0xff shl 24) or ((35 + ridge * 6) shl 16) or ((45 + (x * 7 + card * 17) % 180) shl 8) or (55 + (y * 9 + phase * 3) % 170)
    }
    fun draw(canvas: Canvas, paint: Paint, width: Int, height: Int, frame: Long) {
        if (width <= 0 || height <= 0) return
        val w = width.toFloat(); val h = height.toFloat(); val row = h / 6f
        paint.color = Color.rgb(22, 29, 40); canvas.drawRect(0f, 0f, w, h, paint)
        val offset = scroll(frame) % 1f
        val first = scroll(frame).toInt()
        for (i in 0..6) {
            val card = (first + i) % 12
            val top = (i - offset) * row
            paint.color = Color.rgb(48 + card * 4, 55 + card * 3, 66 + card * 2)
            canvas.drawRect(w * .015f, top + row * .03f, w * .985f, top + row * .97f, paint)
            for (y in 0..11) for (x in 0..23) {
                paint.color = thumbnailColor(card, x, y, frame)
                canvas.drawRect(w * (.025f + x * .017f), top + row * (.08f + y * .069f),
                    w * (.025f + (x + 1) * .017f), top + row * (.08f + (y + 1) * .069f), paint)
            }
            paint.textSize = row * .10f
            paint.color = Color.WHITE
            canvas.drawText("Panel ${card + 1} / sample feed", w * .46f, top + row * .19f, paint)
            for (line in 0..4) {
                paint.color = Color.rgb(170 - line * 12, 190 - line * 10, 210 - line * 8)
                canvas.drawRect(w * .46f, top + row * (.25f + line * .06f),
                    w * (.93f - (card + line) % 4 * .04f), top + row * (.27f + line * .06f), paint)
            }
            for (bar in 0..31) {
                val value = ((bar * 7 + card * 13 + (frame % 180).toInt() / 3) % 23) / 23f
                paint.color = Color.rgb(70, 160 + bar % 5 * 15, 190)
                canvas.drawRect(w * (.46f + bar * .015f), top + row * (.90f - .29f * value),
                    w * (.468f + bar * .015f), top + row * .90f, paint)
            }
        }
    }
}
