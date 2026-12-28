package local.androidrelay.companion.product.v4

import android.app.Activity
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.DoppChatLine
import local.androidrelay.companion.maccontrol.DoppChatPage
import local.androidrelay.companion.maccontrol.DoppChatQuery
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlReply
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.readDoppChat
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDraftLayout
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.place
import local.androidrelay.companion.product.startAt

internal class V4MacDelivery {
    var sending = false
    var resolved: ((String?) -> Unit)? = null
}

internal class V4DoppChat(
    private val unavailable: () -> String?,
    private val ask: (DoppChatQuery, (MacControlReply?) -> Unit) -> Unit,
    private val again: (Long) -> Unit,
    private val changed: () -> Unit,
    last: DoppChatPage? = null,
    pending: DoppChatQuery? = null,
    private val delivery: V4MacDelivery = V4MacDelivery(),
) {
    var lines: List<DoppChatLine>? = last?.lines
        private set
    var provider = last?.provider.orEmpty()
        private set
    var working = last?.working == true
        private set
    var accepted: String? = null
        private set
    var closed = false
        private set
    private var cursor: String? = last?.cursor
    private var reading = false
    var waiting: DoppChatQuery? = pending
        private set
    private var problem: String? = null
    private var refused: String? = null

    init {
        delivery.resolved = { question ->
            accepted = question
            changed()
            accepted = null
        }
    }

    val canSend get() = cursor != null && !working && waiting == null && !delivery.sending
    val note get() = refused ?: problem ?: if (working && lines?.lastOrNull()?.speaker != "status") UiText.text("답변을 기다리는 중") else null

    fun send(question: String) {
        if (!canSend) return
        if (question.toByteArray().size > 16_384) {
            refused = UiText.text("질문이 길어요. 두 번에 나눠 보내 주세요.")
            changed()
            return
        }
        refused = null
        if (reading) { waiting = DoppChatQuery(cursor, question); changed() } else request(question)
    }

    fun read() { if (!reading) request(null) }

    fun undo(id: String) {
        if (!canSend || lines?.lastOrNull()?.undo != id) return
        if (reading) waiting = DoppChatQuery(cursor, undo = id) else request(null, id)
    }

    fun typed() { if (refused != null) { refused = null; changed() } }

    fun close() {
        closed = true
        delivery.resolved = null
    }

    fun last(): DoppChatPage? = lines?.let { shown -> cursor?.let { DoppChatPage(it, provider, working, shown) } }

    private fun request(question: String?, undo: String? = null) {
        if (closed) return
        val away = unavailable()
        if (away != null) {
            val stopped = question ?: waiting?.question
            waiting = null
            failed(stopped, away, IDLE_MS)
            return
        }
        reading = true
        if (question != null || undo != null) delivery.sending = true
        changed()
        var unconfirmed = question
        readDoppChat(DoppChatQuery(cursor, question, undo = undo), { received(unconfirmed, it) }) { request, receive ->
            ask(request) { response ->
                if (request.question != null || request.undo != null) {
                    delivery.sending = false
                    val taken = request.question.takeIf { response?.dopp != null }
                    if (taken != null) {
                        unconfirmed = null
                        if (HelperScreenModel.macDraft.trim() == taken) HelperScreenModel.macDraft = ""
                    }
                    delivery.resolved?.invoke(taken)
                }
                if (!closed) receive(response)
            }
        }
    }

    private fun received(question: String?, response: MacControlReply?) {
        reading = false
        val next = waiting
        waiting = null
        val page = response?.dopp
        if (page == null) {
            val error = response?.error
            if (error == MacControlRemoteError.SHARING_OFF) lines = null
            if (error == MacControlRemoteError.SHARING_OFF || error == MacControlRemoteError.STALE) cursor = null
            val stopped = question ?: next?.question
            failed(stopped, words(error, stopped != null), if (error == MacControlRemoteError.STALE) WORKING_MS else IDLE_MS)
            return
        }
        cursor = page.cursor
        provider = page.provider
        working = page.working
        page.lines?.let { lines = it }
        problem = null
        if (next != null) {
            if (working) refused = words(MacControlRemoteError.LEASE_BUSY, true)
            else if (next.cursor != cursor) refused = words(MacControlRemoteError.STALE, true)
        }
        changed()
        if (next != null && !working && next.cursor == cursor) request(next.question, next.undo)
        else again(if (working) WORKING_MS else IDLE_MS)
    }

    private fun failed(question: String?, words: String?, delay: Long) {
        if (question != null) refused = words else problem = words
        changed()
        again(delay)
    }

    private fun words(error: MacControlRemoteError?, sent: Boolean): String? = when (error) {
        MacControlRemoteError.SHARING_OFF -> UiText.text("Mac의 Dopp 설정에서 ‘Mac에서 하던 대화를 폰에서도 보기’를 켜 주세요.")
        MacControlRemoteError.LOCKED -> if (sent) UiText.text("Mac 잠금을 해제한 뒤 다시 보내 주세요.") else UiText.text("Mac 잠금을 해제하면 대화를 불러와요.")
        MacControlRemoteError.LEASE_BUSY -> UiText.text("Mac에서 작성 중인 질문을 마친 뒤 다시 보내 주세요.")
        MacControlRemoteError.STALE -> if (sent) UiText.text("Mac 대화가 바뀌었어요. 바뀐 내용을 보고 다시 보내 주세요.") else null
        MacControlRemoteError.UNSUPPORTED -> UiText.text("Mac의 Dopp에서 대화 서비스를 연결해 주세요.")
        else -> if (sent) UiText.text("Mac에 연결하지 못했어요. 연결되면 보냈는지 확인해 주세요.") else UiText.text("Mac에 연결하지 못했어요. 연결되면 대화를 불러와요.")
    }

    companion object {
        const val WORKING_MS = 1_100L
        const val IDLE_MS = 4_000L
    }
}

internal class V4MacChat(activity: Activity, ui: ProductComponents, start: Int, back: () -> Unit) : V4DoppParts(activity, ui), V4Chat {
    override val page: ProductPage = ui.page(UiText.text("Mac 대화"), listOf(ui.iconButton("refresh", UiText.text("새로고침")) { chat.typed(); chat.read() }), headed = false, back = back)
    private val messages = ui.column()
    private val note = small("").apply {
        setPadding(dp(12), dp(8), dp(12), dp(8))
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val field: EditText = ui.composerField().apply {
        hint = UiText.text("이어서 묻기")
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        maxLines = 5
        setText(HelperScreenModel.macDraft)
        setSelection(text.length)
        setOnEditorActionListener { _, id, _ -> if (id == EditorInfo.IME_ACTION_SEND) { submit(); true } else false }
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) { HelperScreenModel.macDraft = s.toString(); chat.typed(); drawSend() }
        })
    }
    private val send = ui.iconButton("send", UiText.text("보내기"), action = ::submit)
    private val input = inputRow(field, send)
    private val refresh: Runnable = object : Runnable {
        override fun run() {
            if (messages.hasWindowFocus()) chat.read() else if (!chat.closed) messages.postDelayed(this, 2_000L)
        }
    }
    private val chat: V4DoppChat = V4DoppChat(MacControlClient::doppUnavailable, MacControlClient::doppRequest, again = { delay ->
        messages.removeCallbacks(refresh)
        messages.postDelayed(refresh, delay)
    }, changed = ::draw, last = HelperScreenModel.macPage, pending = HelperScreenModel.macWaiting, delivery = delivery)
    private var drawn: List<DoppChatLine>? = null
    private var placing = true
    private var followSent = false

    private companion object { val delivery = V4MacDelivery() }
    override val place: Int get() = page.scroll.place

    init {
        HelperScreenModel.macWaiting = null
        page.body.addView(messages, LinearLayout.LayoutParams(-1, -2))
        page.addView(footer(composer()), LinearLayout.LayoutParams(-1, -2))
        page.scroll.startAt(start) { placing = false }
        draw()
        chat.read()
    }

    private fun composer() = object : LinearLayout(activity) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val limit = V4ComposerHeight.limit(MeasureSpec.getSize(heightMeasureSpec))
            super.onMeasure(widthMeasureSpec, if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) heightMeasureSpec
                else MeasureSpec.makeMeasureSpec(limit, MeasureSpec.AT_MOST))
        }
    }.apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(12), dp(8), dp(12), dp(8))
        addView(object : ScrollView(activity) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val line = maxOf(input.minimumHeight, ProductDraftLayout.oneLineHeight(field))
                val space = V4ComposerHeight.noteSpace(MeasureSpec.getSize(heightMeasureSpec), line)
                super.onMeasure(widthMeasureSpec, if (input.visibility == GONE || MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) heightMeasureSpec
                    else MeasureSpec.makeMeasureSpec(space, MeasureSpec.AT_MOST))
            }
        }.apply {
            isNestedScrollingEnabled = true
            addView(note)
        }, LinearLayout.LayoutParams(-1, -2))
        addView(input, LinearLayout.LayoutParams(-1, -2))
    }

    override fun save() = Bundle()
    override fun back() = false

    override fun leave() {
        HelperScreenModel.macPage = if (activity.isChangingConfigurations) chat.last() else null
        HelperScreenModel.macWaiting = if (activity.isChangingConfigurations) chat.waiting else null
        chat.close()
        messages.removeCallbacks(refresh)
    }

    private fun drawSend() = ui.enabled(send, chat.canSend && field.text.isNotBlank())

    private fun submit() {
        val question = field.text.toString().trim()
        if (!chat.canSend || question.isEmpty()) return
        chat.send(question)
    }

    private fun draw() {
        val lines = chat.lines
        val problem = chat.note
        page.beside(if (lines == null) "" else chat.provider)
        if (chat.accepted != null) followSent = true
        if (chat.accepted != null && field.text.toString().trim() == chat.accepted) field.text.clear()
        input.visibility = if (lines == null && problem != null && field.text.isEmpty()) View.GONE else View.VISIBLE
        if (note.text.toString() != problem.orEmpty()) note.text = problem.orEmpty()
        note.visibility = if (problem == null) View.GONE else View.VISIBLE
        if (lines == null) {
            drawn = null
            messages.removeAllViews()
            if (problem == null) messages.addView(ui.empty(UiText.text("대화 확인 중")))
        } else if (lines != drawn) {
            drawn = lines
            showLines(lines, followSent)
            followSent = false
        }
        drawSend()
    }

    private fun showLines(lines: List<DoppChatLine>, sent: Boolean) {
        val follow = sent || !page.scroll.canScrollVertically(1)
        messages.removeAllViews()
        if (lines.isEmpty()) messages.addView(ui.empty(UiText.text("첫 질문을 입력해 주세요.")))
        for (row in lines) {
            val own = row.speaker == "user"
            val shown = when (row.speaker) {
                "user" -> ui.ownWords(row.text).selectable()
                "summary" -> group(UiText.text("이전 대화 요약"), gap = 4) { add(small(row.text).selectable()) }
                "status" -> small(if (row.needsDecision) UiText.text("Mac에서 계속할지 골라 주세요") else row.text).selectable()
                else -> words(row.text).selectable()
            }
            messages.addView(shown, LinearLayout.LayoutParams(-2, -2).apply {
                gravity = if (own) Gravity.END else Gravity.START
                topMargin = dp(18)
                marginStart = dp(if (own) 32 else 8)
                marginEnd = dp(if (own) 0 else 8)
            })
            row.undo?.let { id ->
                messages.addView(ui.link(UiText.text("되돌리기")) { chat.undo(id) },
                    LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            }
        }
        if (follow && !placing) page.scroll.post { page.scroll.fullScroll(View.FOCUS_DOWN) }
    }
}
