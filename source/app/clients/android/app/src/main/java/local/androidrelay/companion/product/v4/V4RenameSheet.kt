package local.androidrelay.companion.product.v4

import android.app.Dialog
import android.text.InputFilter
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductMacConnectionPresentation
import local.androidrelay.companion.relay.RelayPairingProfile

internal class V4RenameSheet(private val host: V4Host, private val profile: RelayPairingProfile, typed: String?, private val closed: () -> Unit) {
    private val ui = host.ui
    private val settings = host.settings
    private val before = profile.displayName
    private val input: EditText = ui.field(UiText.text("Mac 이름")).apply {
        filters = arrayOf(InputFilter.LengthFilter(80))
        imeOptions = EditorInfo.IME_ACTION_DONE
        contentDescription = UiText.text("Mac 이름")
        setText(typed ?: before)
        if (typed == null) selectAll() else setSelection(text.length)
        setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_DONE) { save(); true } else false }
    }
    private val error = ui.fieldError()
    private val sheet: Dialog

    val mac get() = profile.pairingID
    val typed get() = input.text.toString()

    init {
        val content = ui.column().apply {
            addView(input, LinearLayout.LayoutParams(-1, -2))
            addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.theme.dp(8) })
            val own = profile.name.trim()
            if (profile.alias != null && own.isNotEmpty()) addView(ui.link(UiText.format("원래 이름으로 되돌리기: {0}", own)) { reset() }, LinearLayout.LayoutParams(-2, -2).apply {
                topMargin = ui.theme.dp(8)
                marginStart = -ui.theme.dp(8)
            })
        }
        sheet = ui.sheet(UiText.text("Mac 이름 바꾸기"), content = content, input = true, onDismiss = closed, actions = listOf(
            ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(UiText.text("저장"), ProductDialogAction.Role.PRIMARY, keepOpen = true) { save() },
        ))
        input.requestFocus()
    }

    fun dismiss() = sheet.dismiss()

    private fun save() {
        val name = typed.trim()
        if (!ProductMacConnectionPresentation.validName(name)) {
            error.text = UiText.text("1~80자의 Mac 이름을 입력해 주세요.")
            error.visibility = View.VISIBLE
            input.requestFocus()
            return
        }
        sheet.dismiss()
        if (name == before) return
        val old = profile.alias
        change({ settings.renameMac(mac, name) }) {
            host.say(UiText.format("Mac 이름을 바꿨어요: {0}", name), UiText.text("되돌리기")) {
                change({ if (old == null) settings.resetMacName(mac) else settings.renameMac(mac, old) }) {}
            }
        }
    }

    private fun reset() {
        sheet.dismiss()
        change({ settings.resetMacName(mac) }) { host.say(UiText.text("Mac이 알려 준 이름으로 돌렸어요")) }
    }

    private fun change(run: () -> Unit, done: () -> Unit) {
        if (runCatching(run).isSuccess) done() else host.say(UiText.text("이름을 바꾸지 못했어요. 다시 시도해 주세요."))
        host.refresh()
    }
}
