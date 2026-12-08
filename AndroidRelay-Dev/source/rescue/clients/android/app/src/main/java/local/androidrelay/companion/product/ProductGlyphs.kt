package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.View

internal object ProductGlyphs {
    const val STROKE = 1.75f

    private val cache = HashMap<String, Path>()

    fun glyphFor(kind: String): String = when (kind) {
        "notifications" -> "bell"
        "messages" -> "chat"
        "calls" -> "phone"
        "photos" -> "photo"
        "files" -> "file"
        "clipboard" -> "clip"
        "screen" -> "computer"
        "control" -> "speaker"
        "mobile" -> "computer"
        "server" -> "archive"
        "language" -> "sun"
        "help" -> "info"
        "diagnostics" -> "info"
        "permissions" -> "lock"
        "power" -> "settings"
        "swipeUp", "share" -> "send"
        "accessibility" -> "pad"
        else -> kind
    }

    @Synchronized fun pathFor(kind: String): Path {
        val name = glyphFor(kind)
        return cache.getOrPut(name) { build(name) ?: build("info")!! }
    }

    fun draw(canvas: Canvas, path: Path, paint: Paint, width: Float, height: Float) {
        val scale = minOf(width, height) / 24f
        canvas.save()
        canvas.translate((width - 24f * scale) / 2f, (height - 24f * scale) / 2f)
        canvas.scale(scale, scale)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = STROKE
        canvas.drawPath(path, paint)
        canvas.restore()
    }


    private class Builder {
        val path = Path()
        fun rect(x: Float, y: Float, w: Float, h: Float, r: Float) { path.addRoundRect(RectF(x, y, x + w, y + h), r, r, Path.Direction.CW) }
        fun circle(cx: Float, cy: Float, r: Float) { path.addCircle(cx, cy, r, Path.Direction.CW) }
        fun d(data: String) { SvgPath.parseInto(path, data) }
    }

    private fun build(name: String): Path? {
        val b = Builder()
        when (name) {
            "home" -> b.d("M4 11 12 4l8 7v8a1 1 0 0 1-1 1h-4v-6H9v6H5a1 1 0 0 1-1-1z")
            "archive" -> b.d("M4 8h16v10a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2zM3 4.5h18V8H3zM10 12h4")
            "settings" -> return Path(gearPath)
            "computer" -> { b.rect(3f, 4f, 18f, 12f, 2f); b.d("M8 20h8M12 16v4") }
            "phone" -> { b.rect(7f, 3f, 10f, 18f, 2.5f); b.d("M11 18h2") }
            "chev" -> b.d("m9 6 6 6-6 6")
            "back" -> b.d("m15 6-6 6 6 6")
            "up" -> b.d("m6 15 6-6 6 6")
            "down" -> b.d("m6 9 6 6 6-6")
            "check" -> b.d("m5 12.5 4.5 4.5L19 7.5")
            "plus" -> b.d("M12 5v14M5 12h14")
            "menu" -> b.d("M4 7h16M4 12h16M4 17h16")
            "sliders" -> { b.d("M4 7h9M17 7h3M4 17h3M11 17h9"); b.circle(15f, 7f, 2f); b.circle(9f, 17f, 2f) }
            "edit" -> b.d("M4 20h4L19 9l-4-4L4 16zM13.5 6.5l4 4")
            "chart" -> b.d("M4 19V5M4 19h16M8 15l3-4 3 2 5-6")
            "bell" -> b.d("M6 16v-5a6 6 0 0 1 12 0v5l1.5 2h-15zM10 20a2 2 0 0 0 4 0")
            "chat" -> b.d("M4 5h16v11H9l-5 4z")
            "contact" -> { b.circle(12f, 9f, 3.5f); b.d("M5 20a7 7 0 0 1 14 0") }
            "media" -> { b.rect(3.5f, 5f, 17f, 14f, 2.5f); b.d("m10 9 5 3-5 3z") }
            "speaker" -> b.d("M4 10v4h3.5L12 18V6L7.5 10zM15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11")
            "photo" -> { b.rect(3.5f, 5f, 17f, 14f, 2f); b.circle(9f, 10f, 1.6f); b.d("m4 17 5-4.5 4 3 3-2.5 4.5 4") }
            "file" -> b.d("M7 3.5h7l4 4V20a1 1 0 0 1-1 1H7a1 1 0 0 1-1-1V4.5a1 1 0 0 1 1-1zM14 3.5V8h4")
            "clip" -> { b.rect(6f, 5f, 12f, 16f, 2f); b.d("M9.5 5V3.8h5V5M9 11h6M9 15h4") }
            "alert" -> b.d("M12 4 3 19.5h18zM12 10v4.5M12 17.2v.1")
            "refresh" -> b.d("M19 8a7.5 7.5 0 0 0-13-1.5L4 9M4 4v5h5M5 16a7.5 7.5 0 0 0 13 1.5L20 15M20 20v-5h-5")
            "stop" -> b.rect(6.5f, 6.5f, 11f, 11f, 2f)
            "send" -> b.d("M12 19V6M6.5 11.5 12 6l5.5 5.5")
            "link" -> b.d("M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1")
            "info" -> { b.circle(12f, 12f, 9f); b.d("M12 11v5M12 8v.1") }
            "shield" -> b.d("M12 3l7 3v5c0 4.5-3 8-7 10-4-2-7-5.5-7-10V6z")
            "lock" -> { b.rect(5f, 11f, 14f, 9f, 2f); b.d("M8 11V8a4 4 0 0 1 8 0v3") }
            "sun" -> { b.circle(12f, 12f, 4f); b.d("M12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6 7 7M17 17l1.4 1.4M5.6 18.4 7 17M17 7l1.4-1.4") }
            "pad" -> { b.rect(3.5f, 5f, 17f, 14f, 3f); b.d("M8 15h8") }
            "keyboard" -> { b.rect(3f, 6f, 18f, 12f, 2.5f); b.d("M7 10h.1M11 10h.1M15 10h.1M7 14h10") }
            "pin" -> b.d("M9 4h6l-1 5 3 3H7l3-3zM12 12v8")
            "copy" -> { b.rect(8f, 8f, 11f, 12f, 2f); b.d("M5 16V6a2 2 0 0 1 2-2h8") }
            "trash" -> b.d("M5 7h14M10 7V4h4v3M7 7l1 13h8l1-13")
            "helper" -> b.d("M12 3Q13.2 10.8 21 12Q13.2 13.2 12 21Q10.8 13.2 3 12Q10.8 10.8 12 3Z")
            "close" -> b.d("M6 6l12 12M18 6 6 18")
            "attach" -> b.d("M16 7v9.5a4 4 0 0 1-8 0V6a2.5 2.5 0 0 1 5 0v9.5a1 1 0 0 1-2 0V8")
            "list" -> b.d("M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01")
            "checkCircle" -> b.d("M12 3a9 9 0 1 0 .01 0M8 12.5l2.7 2.7L16 9.5")
            "external" -> b.d("M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5")
            else -> return null
        }
        return b.path
    }

    fun view(context: Context, name: String, color: Int): View = ProductGlyphView(context, name, color)
}

internal class ProductGlyphView(context: Context, private val name: String, tint: Int) : View(context) {
    var color: Int = tint
        set(value) { if (field != value) { field = value; invalidate() } }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onDraw(canvas: Canvas) {
        paint.color = color
        ProductGlyphs.draw(canvas, ProductGlyphs.pathFor(name), paint, width.toFloat(), height.toFloat())
    }
}

internal class ProductStatusDot(context: Context, tint: Int, private val ring: Int? = null) : View(context) {
    var color: Int = tint
        set(value) { if (field != value) { field = value; invalidate() } }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val density = resources.displayMetrics.density
        val size = ((if (ring != null) 12f else 8f) * density).toInt()
        setMeasuredDimension(size, size)
    }

    override fun onDraw(canvas: Canvas) {
        val c = width / 2f
        if (ring != null) { paint.color = ring; canvas.drawCircle(c, c, width / 2f, paint) }
        paint.color = color
        canvas.drawCircle(c, c, 4f * resources.displayMetrics.density, paint)
    }
}

internal object SvgPath {
    private sealed class Token {
        data class Command(val letter: Char) : Token()
        data class Number(val value: Float) : Token()
    }

    private fun tokenize(data: String): List<Token> {
        val out = ArrayList<Token>()
        var i = 0
        while (i < data.length) {
            val c = data[i]
            when {
                c.isLetter() -> { out += Token.Command(c); i++ }
                c == ',' || c.isWhitespace() -> i++
                else -> {
                    val start = i
                    if (data[i] == '-' || data[i] == '+') i++
                    var dot = false
                    while (i < data.length && (data[i].isDigit() || (data[i] == '.' && !dot))) { if (data[i] == '.') dot = true; i++ }
                    out += Token.Number(data.substring(start, i).toFloat())
                }
            }
        }
        return out
    }

    fun parseInto(path: Path, data: String) {
        val tokens = tokenize(data)
        var index = 0
        var cmd = 'M'
        var x = 0f; var y = 0f
        var startX = 0f; var startY = 0f
        var lastCx = 0f; var lastCy = 0f
        var lastWasCubic = false
        fun next(): Float = (tokens[index++] as Token.Number).value
        while (index < tokens.size) {
            val token = tokens[index]
            if (token is Token.Command) { cmd = token.letter; index++ }
            val relative = cmd.isLowerCase()
            when (cmd.uppercaseChar()) {
                'Z' -> { path.close(); x = startX; y = startY; lastWasCubic = false; continue }
                'M' -> {
                    val nx = next() + if (relative) x else 0f; val ny = next() + if (relative) y else 0f
                    path.moveTo(nx, ny); x = nx; y = ny; startX = nx; startY = ny
                    cmd = if (relative) 'l' else 'L'; lastWasCubic = false
                }
                'L' -> { val nx = next() + if (relative) x else 0f; val ny = next() + if (relative) y else 0f; path.lineTo(nx, ny); x = nx; y = ny; lastWasCubic = false }
                'H' -> { val nx = next() + if (relative) x else 0f; path.lineTo(nx, y); x = nx; lastWasCubic = false }
                'V' -> { val ny = next() + if (relative) y else 0f; path.lineTo(x, ny); y = ny; lastWasCubic = false }
                'C' -> {
                    val ox = if (relative) x else 0f; val oy = if (relative) y else 0f
                    val x1 = next() + ox; val y1 = next() + oy; val x2 = next() + ox; val y2 = next() + oy
                    val nx = next() + ox; val ny = next() + oy
                    path.cubicTo(x1, y1, x2, y2, nx, ny); lastCx = x2; lastCy = y2; x = nx; y = ny; lastWasCubic = true
                }
                'S' -> {
                    val ox = if (relative) x else 0f; val oy = if (relative) y else 0f
                    val x1 = if (lastWasCubic) 2 * x - lastCx else x; val y1 = if (lastWasCubic) 2 * y - lastCy else y
                    val x2 = next() + ox; val y2 = next() + oy; val nx = next() + ox; val ny = next() + oy
                    path.cubicTo(x1, y1, x2, y2, nx, ny); lastCx = x2; lastCy = y2; x = nx; y = ny; lastWasCubic = true
                }
                'Q' -> {
                    val ox = if (relative) x else 0f; val oy = if (relative) y else 0f
                    val x1 = next() + ox; val y1 = next() + oy; val nx = next() + ox; val ny = next() + oy
                    path.quadTo(x1, y1, nx, ny); x = nx; y = ny; lastWasCubic = false
                }
                'A' -> {
                    val rx = next(); val ry = next(); next()
                    val largeArc = next() != 0f; val sweep = next() != 0f
                    val nx = next() + if (relative) x else 0f; val ny = next() + if (relative) y else 0f
                    arc(path, x, y, rx, ry, largeArc, sweep, nx, ny)
                    x = nx; y = ny; lastWasCubic = false
                }
                else -> index = tokens.size
            }
        }
    }

    private fun arc(path: Path, x1: Float, y1: Float, rxIn: Float, ryIn: Float, large: Boolean, sweep: Boolean, x2: Float, y2: Float) {
        var rx = Math.abs(rxIn.toDouble()); var ry = Math.abs(ryIn.toDouble())
        if (rx == 0.0 || ry == 0.0 || (x1 == x2 && y1 == y2)) { path.lineTo(x2, y2); return }
        val dx = (x1 - x2) / 2.0; val dy = (y1 - y2) / 2.0
        val lambda = dx * dx / (rx * rx) + dy * dy / (ry * ry)
        if (lambda > 1.0) { val s = Math.sqrt(lambda); rx *= s; ry *= s }
        val numerator = rx * rx * ry * ry - rx * rx * dy * dy - ry * ry * dx * dx
        val denominator = rx * rx * dy * dy + ry * ry * dx * dx
        val coefficient = (if (large == sweep) -1.0 else 1.0) * Math.sqrt(Math.max(0.0, numerator / denominator))
        val cxp = coefficient * (rx * dy / ry)
        val cyp = coefficient * -(ry * dx / rx)
        val cx = cxp + (x1 + x2) / 2.0; val cy = cyp + (y1 + y2) / 2.0
        val start = Math.atan2((dy - cyp) / ry, (dx - cxp) / rx)
        val end = Math.atan2((-dy - cyp) / ry, (-dx - cxp) / rx)
        var delta = end - start
        if (!sweep && delta > 0) delta -= 2 * Math.PI
        if (sweep && delta < 0) delta += 2 * Math.PI
        path.arcTo(RectF((cx - rx).toFloat(), (cy - ry).toFloat(), (cx + rx).toFloat(), (cy + ry).toFloat()),
            Math.toDegrees(start).toFloat(), Math.toDegrees(delta).toFloat())
    }
}
