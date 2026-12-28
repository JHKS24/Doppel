package local.androidrelay.companion.product.v4

import android.os.Build
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import local.androidrelay.companion.UiText

internal class V4SettingsSearch(private val host: V4PageHost, var query: String) {
    private val ui = host.ui
    private var results: LinearLayout? = null

    fun field(): EditText = ui.searchField(UiText.text("설정에서 찾기"), query) { query = it; show() }.apply {
        if (query.isEmpty()) post { if (requestFocus()) host.activity.getSystemService(InputMethodManager::class.java).showSoftInput(this, 0) }
    }

    fun page(): LinearLayout = ui.column().also { results = it; show() }

    private fun show() {
        val list = results ?: return
        val found = V4SettingsIndex.find(query, Build.VERSION.SDK_INT)
        list.removeAllViews()
        when {
            query.isBlank() -> list.addView(ui.empty(UiText.text("알림, 캐시, 페어링처럼 찾아 보세요.")))
            found.isEmpty() -> list.addView(ui.empty(UiText.text("찾는 설정이 없어요. 다른 말로 찾아 보세요.")))
            else -> list.addView(ui.panel(*found.map { entry ->
                ui.row(UiText.text(entry.title, "page"), UiText.text(entry.place, "page"), action = { host.go(entry.target) })
            }.toTypedArray()))
        }
    }

    companion object {
        const val ID = "search"
    }
}
