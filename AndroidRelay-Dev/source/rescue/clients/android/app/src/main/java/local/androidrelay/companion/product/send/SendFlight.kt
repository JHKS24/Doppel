package local.androidrelay.companion.product.send

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.view.View
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.androidrelay.companion.product.MacKind
import local.androidrelay.companion.product.MacPalette
import local.androidrelay.companion.product.MacWallpaper
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductGlyphDrawable
import local.androidrelay.companion.product.ProductHomeLayout
import local.androidrelay.companion.product.ProductRuntime
import local.androidrelay.companion.product.ProductSendCard
import local.androidrelay.companion.product.ProductSendScene
import local.androidrelay.companion.product.ProductSendSpot
import local.androidrelay.companion.relay.RelayConfigurationStore

internal class SendFlight(private val activity: Activity, private val ui: ProductComponents) {
    private val theme = ui.theme
    private val scene by lazy { ProductSendScene(activity, ui) }
    private var after: (() -> Unit)? = null
    private var paper: Pair<String, Bitmap>? = null
    private val primary get() = RelayConfigurationStore.primaryPairingID(activity)

    fun ready() {
        CoroutineScope(Dispatchers.Main.immediate).launch {
            paper = withContext(Dispatchers.IO) {
                val mac = primary ?: return@withContext null
                val read = MacWallpaper.current(activity)?.let { BitmapFactory.decodeFile(it.path) }
                if (read == null || primary != mac) null else mac to read
            }
        }
    }

    fun fly(from: View, cards: List<Bitmap?>, count: Int, to: String? = null) {
        if (cards.isEmpty() || !from.isAttachedToWindow) return
        val at = scene.where(from)
        val side = theme.px(SIDE)
        val main = primary
        val mac = to ?: main
        val kind = MacKind.of(ProductRuntime.macBattery.takeIf { mac == main }, mac?.let { ProductHomeLayout.macKind(activity, it) }, "")
        scene.closed = { after?.invoke(); after = null }
        scene.launch(null, cards.take(ProductSendScene.MOST).map { ProductSendCard(it) }, count,
            ProductSendSpot(at.x + from.width / 2f, at.y + from.height / 2f, side, side), kind, paper = paper?.takeIf { it.first == mac }?.second)
    }

    fun whenOver(run: () -> Unit): Boolean {
        if (!scene.open) return false
        after = run
        return true
    }

    fun stop() {
        after = null
        if (scene.open) scene.stop()
    }

    fun file(name: String): Bitmap = card(theme.tile) { canvas ->
        val size = theme.dp(GLYPH)
        val words = words(name, theme.label, NAME, 2, Layout.Alignment.ALIGN_CENTER)
        val top = (canvas.height - size - theme.dp(12) - words.height) / 2f
        canvas.save()
        canvas.translate((canvas.width - size) / 2f, top)
        ProductGlyphDrawable("file", theme.secondary, size, activity.resources.displayMetrics.density).draw(canvas)
        canvas.restore()
        canvas.translate((canvas.width - words.width) / 2f, top + size + theme.dp(12))
        words.draw(canvas)
    }

    fun paper(text: String): Bitmap = card(MacPalette.ON_VEIL) { canvas ->
        val words = words(text.trim(), MacPalette.BUTTON_WORDS, WRITING, 5, Layout.Alignment.ALIGN_NORMAL)
        canvas.translate((canvas.width - words.width) / 2f, (canvas.height - words.height) / 2f)
        words.draw(canvas)
    }

    private fun card(color: Int, draw: (Canvas) -> Unit): Bitmap =
        Bitmap.createBitmap(theme.dp(WIDE), theme.dp(TALL), Bitmap.Config.ARGB_8888).also {
            val canvas = Canvas(it)
            canvas.drawColor(color)
            draw(canvas)
        }

    private fun words(text: String, color: Int, size: Float, lines: Int, side: Layout.Alignment): StaticLayout {
        val paint = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply {
            this.color = color
            textSize = theme.px(size)
            typeface = Typeface.DEFAULT_BOLD
        }
        return StaticLayout.Builder.obtain(text, 0, text.length, paint, theme.dp(ROOM)).setAlignment(side).setMaxLines(lines).setEllipsize(TextUtils.TruncateAt.END).build()
    }

    private companion object {
        const val SIDE = 72f
        const val WIDE = 352
        const val TALL = 224
        const val ROOM = 184
        const val GLYPH = 76
        const val NAME = 22f
        const val WRITING = 22f
    }
}
