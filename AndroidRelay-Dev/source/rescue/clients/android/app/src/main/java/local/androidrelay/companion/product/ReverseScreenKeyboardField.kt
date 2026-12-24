package local.androidrelay.companion.product

import android.content.Context
import android.text.InputFilter
import android.text.InputType
import android.view.KeyEvent
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText

internal class ReverseScreenKeyboardField(context: Context, private val submit: (String) -> Unit) : EditText(context) {
    init {
        inputType = InputType.TYPE_CLASS_TEXT
        imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        isSingleLine = true
        filters = arrayOf(InputFilter.LengthFilter(ReverseScreenTextPlan.UNICODE_LIMIT))
        setOnEditorActionListener { _, action, event ->
            val enter = event != null && event.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN
            if (action == EditorInfo.IME_ACTION_SEND || action == EditorInfo.IME_ACTION_DONE || enter) { commitNow(); true } else false
        }
    }
    private val keyboard get() = context.getSystemService(InputMethodManager::class.java)

    fun commitNow() {
        val editable = text ?: return
        BaseInputConnection.removeComposingSpans(editable)
        keyboard?.restartInput(this)
        submit(editable.toString())
    }
    fun clearSent() { setText(""); keyboard?.restartInput(this) }
}
