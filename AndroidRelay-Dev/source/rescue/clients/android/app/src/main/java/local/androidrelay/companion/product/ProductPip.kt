package local.androidrelay.companion.product

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.os.Build
import android.os.PowerManager
import android.util.Rational
import android.view.View
import android.widget.LinearLayout

internal object ProductPip {
    fun params(actions: List<RemoteAction> = emptyList()): PictureInPictureParams = PictureInPictureParams.Builder()
        .setAspectRatio(Rational(16, 10))
        .apply {
            if (actions.isNotEmpty()) setActions(actions)
            if (Build.VERSION.SDK_INT >= 31) setSeamlessResizeEnabled(false)
        }.build()

    fun offered(activity: Activity): Boolean = activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    fun enter(activity: Activity, params: PictureInPictureParams): Boolean =
        offered(activity) && runCatching { activity.enterPictureInPictureMode(params) }.getOrDefault(false)

    fun closed(activity: Activity): Boolean =
        activity.isInPictureInPictureMode && activity.getSystemService(PowerManager::class.java).isInteractive

    fun action(activity: Activity, glyph: String, label: String, enabled: Boolean, press: PendingIntent): RemoteAction {
        val density = activity.resources.displayMetrics.density
        val size = (24 * density).toInt()
        val picture = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        ProductGlyphDrawable(glyph, activity.getColor(android.R.color.white), size, density).draw(Canvas(picture))
        return RemoteAction(Icon.createWithBitmap(picture), label, label, press).apply { isEnabled = enabled }
    }

    class Column(activity: Activity, theme: ProductTheme) : LinearLayout(activity) {
        var spares = emptyList<View>()
            set(value) {
                hide(null)
                field = value
            }

        init {
            orientation = VERTICAL
            clipChildren = false
            clipToPadding = false
            background = theme.screen()
        }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            if (spares.isNotEmpty()) for (hidden in listOf(null) + spares) {
                hide(hidden)
                super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
                if (measuredHeight <= MeasureSpec.getSize(heightMeasureSpec)) break
            }
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }

        private fun hide(line: View?) = spares.forEach {
            it.layoutParams.height = if (it === line) 0 else LayoutParams.WRAP_CONTENT
        }
    }
}
