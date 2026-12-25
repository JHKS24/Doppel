package local.androidrelay.companion.product.v4

import android.content.Context
import android.widget.FrameLayout
import android.widget.LinearLayout

internal object V4ViewTags {
    const val ENABLE_ALL = "v4.enableAll"
    const val SEND_PHOTOS = "v4-send-photos"
    const val MAC_BUTTONS = "v4-mac-buttons"
}

internal class V4Root(context: Context) : FrameLayout(context) {
    val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }

    init { addView(column, LayoutParams(-1, -1)) }
}
