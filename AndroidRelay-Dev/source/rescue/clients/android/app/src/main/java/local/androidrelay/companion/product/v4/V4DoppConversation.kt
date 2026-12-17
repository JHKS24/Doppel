package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.DoppChatLine
import local.androidrelay.companion.maccontrol.DoppChatQuery
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.product.ProductGlyphView

internal class V4DoppConversation(private val activity: Activity, private val palette: V4Palette) {
    private val theme = palette.theme
    private fun dp(n: Int) = theme.dp(n)
    private fun text(value: String, size: Float, color: Int) = TextView(activity).apply {
        text = value
        textSize = size
        setTextColor(color)
    }
    private fun button(glyph: String, label: String, click: () -> Unit) = FrameLayout(activity).apply {
        contentDescription = UiText.text(label)
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 24, stroke = null)
        setOnClickListener { click() }
        isFocusable = true
        addView(ProductGlyphView(activity, glyph, theme.label), FrameLayout.LayoutParams(dp(22), dp(22), Gravity.CENTER))
        layoutParams = LinearLayout.LayoutParams(dp(48), dp(48))
    }

    private val subtitle = text("", 13f, theme.secondary).apply {
        maxLines = 2
        ellipsize = TextUtils.TruncateAt.END
    }
    private val messages = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(248)
        setPadding(dp(20), dp(12), dp(20), dp(16))
    }
    private val scroll = ScrollView(activity).apply { addView(messages, FrameLayout.LayoutParams(-1, -2)) }
    private val field = EditText(activity).apply {
        hint = UiText.text("이 대화에 이어서 질문")
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        background = null
        maxLines = 5
        setTextColor(theme.label)
        setHintTextColor(theme.secondary)
        textSize = 16f
        setPadding(dp(16), dp(10), dp(4), dp(10))
        setOnEditorActionListener { _, id, _ ->
            if (id == EditorInfo.IME_ACTION_SEND) { submit(); true } else false
        }
    }
    private val send = button("send", "보내기") { submit() }
    private lateinit var input: LinearLayout
    private val note = text("", 13f, theme.secondary).apply {
        setPadding(dp(20), dp(8), dp(20), dp(8))
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private var cursor: String? = null
    private var loading = false
    private var working = false
    private var closed = false
    private val refresh = object : Runnable {
        override fun run() {
            if (messages.hasWindowFocus()) request() else if (!closed) messages.postDelayed(this, 2_000L)
        }
    }

    fun show(): Dialog {
        val title = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(text(UiText.text("Mac 대화"), 20f, theme.label))
            addView(subtitle)
        }
        lateinit var dialog: Dialog
        val header = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(20), dp(12), dp(4), dp(12))
            addView(title, LinearLayout.LayoutParams(0, -2, 1f))
            addView(button("refresh", "새로고침") { request() })
            addView(button("close", "닫기") { dialog.dismiss() })
        }
        field.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: android.text.Editable?) { updateSend() }
        })
        updateSend()
        input = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            background = theme.rounded(palette.tile, 22)
            addView(field, LinearLayout.LayoutParams(0, -2, 1f))
            addView(send)
        }
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(header)
            addView(View(activity).apply { setBackgroundColor(palette.line) }, LinearLayout.LayoutParams(-1, 1))
            addView(scroll, LinearLayout.LayoutParams(-1, -2, 1f))
            addView(note, LinearLayout.LayoutParams(-1, -2))
            addView(input, LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(16), dp(4), dp(16), dp(16)) })
        }
        dialog = V4Sheet.panel(activity, theme, palette.surface, column, onDismiss = {
            closed = true
            messages.removeCallbacks(refresh)
        })
        request()
        return dialog
    }

    private fun updateSend() {
        send.isEnabled = cursor != null && !loading && !working && field.text.isNotBlank()
        send.alpha = if (send.isEnabled) 1f else .38f
    }

    private fun submit() {
        val question = field.text.toString().trim()
        if (working || loading || cursor == null || question.isEmpty()) return
        if (question.toByteArray().size > 16_384) {
            note.text = UiText.text("질문이 길어요. 두 번에 나눠 보내세요.")
            note.visibility = View.VISIBLE
            return
        }
        request(question)
    }

    private fun request(question: String? = null) {
        if (closed || loading) return
        messages.removeCallbacks(refresh)
        MacControlClient.doppUnavailable()?.let { unavailable(it); return }
        loading = true
        send.isEnabled = false
        if (question != null) field.isEnabled = false
        if (cursor == null) {
            subtitle.text = UiText.text("대화 확인 중")
            subtitle.visibility = View.VISIBLE
        }
        MacControlClient.doppRequest(DoppChatQuery(cursor, question)) { response ->
            if (closed) return@doppRequest
            loading = false
            field.isEnabled = true
            val page = response?.dopp
            if (page == null) {
                val explanation = when (response?.error) {
                    MacControlRemoteError.SHARING_OFF -> "Mac의 Dopp 설정에서 이 대화 이어가기를 켜세요."
                    MacControlRemoteError.LOCKED -> "Mac 잠금을 해제한 뒤 새로고침하세요."
                    MacControlRemoteError.LEASE_BUSY -> "Mac에서 작성 중인 질문을 마친 뒤 다시 보내세요."
                    MacControlRemoteError.STALE -> "Mac 대화가 바뀌었어요. 새로고침한 뒤 질문을 확인하세요."
                    MacControlRemoteError.UNSUPPORTED -> "Mac의 Dopp에서 대화 서비스를 연결하세요."
                    else -> "Mac에 연결하지 못했어요. 새로고침해 전송 여부를 확인하세요."
                }
                unavailable(UiText.text(explanation))
                return@doppRequest
            }
            cursor = page.cursor
            working = page.working
            if (question != null) field.text.clear()
            subtitle.text = page.provider
            scroll.visibility = View.VISIBLE
            input.visibility = View.VISIBLE
            note.setPadding(dp(20), dp(8), dp(20), dp(8))
            if (page.lines != null) showLines(page.lines, question != null)
            note.text = if (working) UiText.text("답변을 기다리는 중") else ""
            note.visibility = if (working) View.VISIBLE else View.GONE
            updateSend()
            messages.postDelayed(refresh, if (working) 1_100L else 4_000L)
        }
    }

    private fun unavailable(reason: String) {
        cursor = null
        messages.removeAllViews()
        subtitle.visibility = View.GONE
        scroll.visibility = View.GONE
        input.visibility = if (field.text.isEmpty()) View.GONE else View.VISIBLE
        note.setPadding(dp(20), dp(20), dp(20), dp(20))
        note.text = reason
        note.visibility = View.VISIBLE
        updateSend()
    }

    private fun showLines(lines: List<DoppChatLine>, sent: Boolean) {
        val follow = sent || !scroll.canScrollVertically(1)
        messages.removeAllViews()
        if (lines.isEmpty()) messages.addView(text(UiText.text("첫 질문을 입력하세요."), 15f, theme.secondary))
        for (row in lines) {
            val own = row.speaker == "user"
            val info = row.speaker == "summary" || row.speaker == "status"
            val label = if (row.speaker == "summary") UiText.text("이전 대화 요약") + "\n" + row.text else row.text
            val bubble = text(label, if (info) 14f else 16f, if (info) theme.secondary else theme.label).apply {
                setLineSpacing(dp(3).toFloat(), 1f)
                setTextIsSelectable(true)
                if (own || info) {
                    background = theme.rounded(if (own) palette.accentSoft else palette.tile, 16)
                    setPadding(dp(14), dp(10), dp(14), dp(10))
                }
            }
            messages.addView(bubble, LinearLayout.LayoutParams(-2, -2).apply {
                gravity = if (own) Gravity.END else Gravity.START
                topMargin = dp(12)
                if (own) marginStart = dp(36) else marginEnd = dp(16)
            })
        }
        if (follow) scroll.post { scroll.fullScroll(View.FOCUS_DOWN) }
    }
}
