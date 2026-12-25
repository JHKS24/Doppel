package local.androidrelay.companion.product.v4

import android.app.Activity
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductMark

internal class V4DoppKeyPage(activity: Activity, ui: ProductComponents, page: LinearLayout, private val snack: (String) -> Unit) : V4DoppParts(activity, ui) {
    private val field: EditText = ui.field(UiText.text("sk-로 시작하는 키")).apply {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        isSaveEnabled = false
        imeOptions = EditorInfo.IME_ACTION_DONE
        contentDescription = UiText.text("OpenAI API 키")
        setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_DONE) { save(); true } else false }
    }
    private val statusMark = FrameLayout(activity)
    private val status = ui.caption("")
    private val statusRow = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        addView(statusMark, LinearLayout.LayoutParams(dp(16), dp(16)))
        addView(status, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
    }
    private val delete = ui.ghostButton(UiText.text("키 삭제"), danger = true) { confirmDelete() }
    private val saveButton = ui.mainButton(UiText.text("저장")) { save() }
    private var shownStatus: HelperKeyStatus? = null
    private var shownWork: HelperKeyWork? = null
    private var deleting = false

    init {
        page.addView(ui.card(field).apply {
            addView(statusRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
            addView(ui.actionRow(delete, saveButton), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(14) })
        })
        page.addView(ui.sectionCaption(UiText.text("Mac에서 키 받기")))
        page.addView(ui.panel(ui.row(UiText.text("Mac의 Dopp 설정에서 ‘폰으로 보내기’를 누르면 이 폰에서 받을지 물어요."))))
        page.addView(ui.space(16))
        page.addView(ui.panel(ui.row(UiText.text("OpenAI 키 관리 열기"), UiText.text("폰을 잃어버리면 여기서 이 키를 삭제해 주세요"),
            mark = ProductMark.OUTSIDE, action = { actions?.openProvider(HelperProviderPage.KEYS) })))
        field.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: android.text.Editable?) { buttons(HelperScreenModel.state) }
        })
    }

    fun update(state: HelperScreenState) {
        val key = state.settings.key
        val work = state.keyWork
        if (deleting && work == HelperKeyWork.DELETE_FAILED) deleting = false
        else if (deleting && !stored(key)) { deleting = false; snack(UiText.text("키를 삭제했어요")) }
        if (key == shownStatus && work == shownWork) return
        shownStatus = key
        shownWork = work
        statusMark.removeAllViews()
        val alert = { glyph("alert", theme.warning) }
        val (mark, line) = when {
            work == HelperKeyWork.CHECKING || key == HelperKeyStatus.Checking -> spinner() to UiText.text("키를 확인하는 중")
            work == HelperKeyWork.REJECTED || key == HelperKeyStatus.Rejected ->
                alert() to UiText.text("OpenAI가 이 키를 받지 않았어요. 키를 다시 확인해 주세요.")
            work == HelperKeyWork.SAVE_FAILED -> alert() to UiText.text("키를 저장하지 못했어요. 키를 다시 넣어 주세요.")
            work == HelperKeyWork.DELETE_FAILED -> alert() to UiText.text("키를 삭제하지 못했어요. 다시 시도해 주세요.")
            key == HelperKeyStatus.Unreadable -> alert() to UiText.text("저장된 키를 읽지 못했어요. 다시 넣어 주세요.")
            key is HelperKeyStatus.Saved -> glyph("check", theme.link) to savedLine(key)
            else -> null to UiText.text("platform.openai.com의 API keys에서 만들어요. 키는 이 폰 안에만 저장하고 기록과 대화에는 남기지 않아요.")
        }
        statusMark.visibility = if (mark == null) View.GONE else View.VISIBLE
        mark?.let { statusMark.addView(it, FrameLayout.LayoutParams(dp(16), dp(16))) }
        status.text = line
        buttons(state)
    }

    private fun savedLine(key: HelperKeyStatus.Saved, now: Long = System.currentTimeMillis()): String {
        val checked = key.checkedAtMillis ?: return HelperWords.keyStatus(key)
        if (now - checked in 0 until JUST_CHECKED_MS) return UiText.text("확인했어요. 이 키로 모델 목록을 받았어요.")
        val time = HelperWords.relativeWhen(checked, now, midSentence = true)
        return HelperWords.keyStatus(key) + ", " + HelperWords.inSentence(UiText.format("{0}에 확인", time))
    }

    private fun checking(state: HelperScreenState) =
        state.keyWork == HelperKeyWork.CHECKING || state.settings.key == HelperKeyStatus.Checking

    private fun stored(key: HelperKeyStatus) =
        key is HelperKeyStatus.Saved || key is HelperKeyStatus.Rejected || key is HelperKeyStatus.Unreadable

    private fun buttons(state: HelperScreenState) {
        delete.visibility = if (stored(state.settings.key)) View.VISIBLE else View.GONE
        val typed = field.text.toString().isNotBlank()
        saveButton.isEnabled = typed && !checking(state)
    }

    private fun save() {
        val typed = field.text.toString().trim()
        if (typed.isEmpty() || checking(HelperScreenModel.state)) return
        field.setText("")
        actions?.saveKey(typed)
    }

    private fun confirmDelete() {
        ui.message(UiText.text("OpenAI 키를 삭제할까요?"), UiText.text("이 폰에 저장한 키만 삭제해요. 다시 쓰려면 키를 새로 넣어야 해요."), listOf(
            ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(UiText.text("삭제"), ProductDialogAction.Role.DANGER) { deleting = true; actions?.deleteKey() },
        ))
    }

    private companion object { const val JUST_CHECKED_MS = 2 * 60_000L }
}
