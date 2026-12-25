package local.androidrelay.companion.product.v4

import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductHomeLayout

internal class V4HomeEdit(private val host: V4Host) {
    private val ui = host.ui

    val view: LinearLayout = ui.column().apply {
        addView(ui.symbolRows(*V4MacButton.available.map { row(it.id, it.title, it.glyph) }.toTypedArray()))
        addView(ui.space(14))
        addView(ui.symbolRows(*V4HomeRow.entries.map { row(it.id, it.title, it.glyph) }.toTypedArray()))
    }

    private fun row(id: String, key: String, glyph: String): View {
        val title = UiText.text(key, "row")
        return ui.switchRow(title, ProductHomeLayout.visible(host.activity, id), leading = ui.rowSymbol(glyph, room = 23)) { ProductHomeLayout.setVisible(host.activity, id, it) }
    }
}
