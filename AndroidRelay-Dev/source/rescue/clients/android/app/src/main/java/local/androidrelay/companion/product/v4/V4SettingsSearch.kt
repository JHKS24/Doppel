package local.androidrelay.companion.product.v4

import android.text.Editable
import android.text.TextWatcher
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import local.androidrelay.companion.UiText

internal class V4SettingsSearch(private val host: V4PageHost, var query: String) {
    private val ui = host.ui
    private var results: LinearLayout? = null

    fun field(): EditText = ui.composerField().apply {
        val name = UiText.text("설정에서 찾기")
        hint = name
        contentDescription = name
        setSingleLine()
        imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        setText(query)
        setSelection(text.length)
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(words: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(words: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(words: Editable?) {
                query = words.toString()
                show()
            }
        })
        setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_SEARCH) { keyboard(this, false); true } else false }
        if (query.isEmpty()) post { if (requestFocus()) keyboard(this, true) }
    }

    private fun keyboard(field: EditText, open: Boolean) {
        val input = host.activity.getSystemService(InputMethodManager::class.java)
        if (open) input.showSoftInput(field, 0) else input.hideSoftInputFromWindow(field.windowToken, 0)
    }

    fun page(): LinearLayout = ui.column().also { results = it; show() }

    private fun show() {
        val list = results ?: return
        val found = V4SettingsIndex.find(query)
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
