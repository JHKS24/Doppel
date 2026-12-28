package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.os.Build
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDraftLayout
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductTheme

internal class V4DoppComposer(activity: Activity, ui: ProductComponents, private val host: V4DoppHost, private val showIncluded: (String) -> Unit) : V4DoppParts(activity, ui) {
    private var models: Dialog? = null
    private var modelList: LinearLayout? = null
    private var context: Dialog? = null
    private var contextList: LinearLayout? = null
    private var ways: Dialog? = null
    private var drawnAttachments: Any? = null

    private val strip = row { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
    private val included = menuButton("", ::showContext).apply {
        maxLines = 1
        ellipsize = android.text.TextUtils.TruncateAt.END
    }
    private val attachments = V4FlowLayout(activity, dp(8))
    private val notes = stack(4) { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
    private val field: EditText = ui.composerField().apply {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        setHorizontallyScrolling(false)
        maxLines = 4
        imeOptions = EditorInfo.IME_ACTION_SEND
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        setText(HelperScreenModel.draft)
        setSelection(text.length)
        setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_SEND) { ask(); true } else false }
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) { HelperScreenModel.draft = s.toString(); drawSend(HelperScreenModel.state) }
        })
        if (Build.VERSION.SDK_INT >= 31) setOnReceiveContentListener(arrayOf("image/*")) { _, payload ->
            val clip = payload.clip
            val picked = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri?.toString() }
            if (picked.isEmpty()) return@setOnReceiveContentListener payload
            if (HelperScreenModel.state.canAttach) actions?.addUris(picked) else ui.toast(UiText.text("답이 끝나면 넣을 수 있어요"))
            null
        }
    }
    private val attach = ui.iconButton("attach", UiText.text("사진이나 파일 넣기"), theme.secondary, action = ::showWays)
    private val send = ui.iconButton("send", UiText.text("보내기")) { if (HelperScreenModel.state.working) actions?.stop() else ask() }
    private val mode = menuButton("") { V4HelperChoices.mode(ui, HelperScreenModel.state.settings.applyMode) }
    private val model = menuButton("", ::showModels)
    private val most = ui.caption("").numbers()
    private val route = ui.caption("")
    private val manage = ui.link(UiText.text("사용량 관리")) { actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) }.apply { translationX = -dp(8).toFloat() }
    private val asking = ui.column().apply {
        addView(strip, spaced(0))
        addView(included, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(12); marginEnd = dp(12) })
        addView(attachments, spaced(8))
        addView(notes, spaced(8))
        addView(inputRow(field, send, attach), LinearLayout.LayoutParams(-1, -2))
        addView(V4FlowLayout(activity, dp(16), 0).apply { listOf(mode, model, most, route, manage).forEach { addView(it) } }, spaced(0))
    }
    private val blocked = stack(8) {
        setPadding(dp(12), dp(8), dp(12), dp(8))
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }

    val view: View = footer(object : ScrollView(activity) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) {
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
                return
            }
            val limit = V4ComposerHeight.limit(MeasureSpec.getSize(heightMeasureSpec))
            ProductDraftLayout.fit(field, limit - dp(ProductTheme.MIN_TARGET_DP), 4)
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(limit, MeasureSpec.AT_MOST))
        }
    }.apply {
        isNestedScrollingEnabled = true
        isVerticalScrollBarEnabled = false
        addView(ui.column().apply {
            setPadding(dp(12), dp(8), dp(12), dp(8))
            addView(asking, LinearLayout.LayoutParams(-1, -2))
            addView(blocked, LinearLayout.LayoutParams(-1, -2))
        })
    })

    private fun spaced(bottom: Int) = LinearLayout.LayoutParams(-1, -2).apply {
        marginStart = dp(12)
        marginEnd = dp(12)
        bottomMargin = dp(bottom)
    }

    fun dismiss() {
        models?.dismiss()
        context?.dismiss()
        ways?.dismiss()
    }

    fun draw(state: HelperScreenState, shown: Boolean) {
        view.visibility = if (shown) View.VISIBLE else View.GONE
        modelList?.let { fillModels(it, state) }
        contextList?.let { fillContext(it, state) }
        val block = state.block
        asking.visibility = if (block == null) View.VISIBLE else View.GONE
        blocked.visibility = if (block == null) View.GONE else View.VISIBLE
        if (block != null) { drawBlocked(state, block); return }
        drawStrip(state)
        included.text = if (state.chips.isEmpty()) UiText.text("함께 보낼 것") else state.chips.joinToString(", ") { it.text }
        included.contentDescription = UiText.format("함께 보낼 것: {0}", state.chips.joinToString(", ") { it.text })
        drawAttachments(state)
        field.hint = UiText.text(if (state.turns.isEmpty()) "Dopp에게 묻기" else "이어서 묻기")
        ui.enabled(attach, state.canAttach)
        drawSend(state)
        mode.text = HelperWords.applyModeShort(state.settings.applyMode)
        mode.contentDescription = UiText.format("적용 방식, {0}", HelperWords.inSentence(mode.text.toString()))
        model.text = HelperWords.chosenModel(state.selectedModelShortName, state)
        model.contentDescription = UiText.format("모델과 추론, {0}", HelperWords.chosenModel(state.selectedModelName, state))
        val next = state.settings.nextRoute
        most.text = state.maxCost?.let { UiText.format("최대 {0}", HelperWords.money(it)) } ?: ""
        most.visibility = if (state.maxCost == null || next != HelperNextRoute.API_KEY) View.GONE else View.VISIBLE
        route.visibility = if (next == HelperNextRoute.CHATGPT_PLAN || next == HelperNextRoute.MAC) View.VISIBLE else View.GONE
        route.text = UiText.text(if (next == HelperNextRoute.MAC) "Mac 계정 함께 쓰는 중" else "ChatGPT 플랜 사용 중")
        manage.visibility = if (next == HelperNextRoute.CHATGPT_PLAN) View.VISIBLE else View.GONE
    }

    private fun drawStrip(state: HelperScreenState) {
        strip.removeAllViews()
        val shown = state.settings.usedShare >= 0.8 && state.settings.nextRoute != HelperNextRoute.CHATGPT_PLAN
        strip.visibility = if (shown) View.VISIBLE else View.GONE
        if (!shown) return
        strip.addView(small(HelperWords.monthLeft(state.settings.monthLeft), theme.warning).numbers(), LinearLayout.LayoutParams(0, -2, 1f))
        strip.addView(ui.link(UiText.text("한도 바꾸기")) { host.settings(V4HelperPages.MAIN) })
    }

    private fun drawSend(state: HelperScreenState) {
        val working = state.working
        val ready = working || (field.text.toString().isNotBlank() && !state.attachmentsHoldSending)
        ui.showIcon(send, if (working) "stop" else "send", UiText.text(if (working) "멈추기" else "보내기"), if (ready && !working) theme.link else theme.label)
        ui.enabled(send, ready)
    }

    private fun ask() {
        val text = field.text.toString().trim()
        val state = HelperScreenModel.state
        if (text.isEmpty() || state.working || state.block != null || state.attachmentsHoldSending) return
        actions?.ask(text, HelperPurpose.FREE)
        field.setText("")
    }

    private fun drawAttachments(state: HelperScreenState) {
        val shown = listOf(state.attachments, state.attachmentsAdding, state.attachmentProblems, state.authorityProblem)
        if (shown == drawnAttachments) return
        drawnAttachments = shown
        attachments.removeAllViews()
        state.attachments.forEach { attachments.addView(attachment(it)) }
        repeat(state.attachmentsAdding) {
            attachments.addView(row {
                minimumHeight = dp(48)
                addView(spinner(), LinearLayout.LayoutParams(dp(16), dp(16)))
                addView(small(UiText.text("넣는 중")), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            })
        }
        attachments.visibility = if (attachments.childCount == 0) View.GONE else View.VISIBLE
        notes.removeAllViews()
        with(notes) {
            state.attachments.mapNotNull { it.blocked }.distinctBy { it.code }.forEach { add(warningLine(it.reason)) }
            state.attachmentProblems.forEach { add(warningLine(HelperEngineWords.attachmentProblem(it))) }
            if (state.authorityProblem) add(warningLine(HelperAuthorityWords.changeFailed()))
            visibility = if (childCount == 0) View.GONE else View.VISIBLE
        }
    }

    private fun attachment(item: HelperAttachmentItem) = row {
        minimumHeight = dp(48)
        setPadding(dp(4), dp(4), 0, dp(4))
        background = theme.rounded(theme.tile, 12, stroke = item.blocked?.let { theme.warning })
        addView(host.thumbnails.view(item, 40), LinearLayout.LayoutParams(dp(40), dp(40)))
        addView(ui.column().apply {
            contentDescription = HelperEngineWords.attachmentDescription(item)
            addView(ui.caption(item.name).apply {
                setTextColor(theme.label)
                maxWidth = dp(140)
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            })
            addView(ui.caption(HelperEngineWords.bytes(item.preparedBytes)).numbers().apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO })
        }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
        addView(ui.iconButton("close", UiText.format("{0} 빼기", item.name), theme.secondary) { actions?.removeAttachment(item.id) })
    }

    private fun showWays() {
        if (ways != null || !HelperScreenModel.state.canAttach) return
        ways = ui.sheet(UiText.text("사진이나 파일 넣기"), content = ui.sheetRows(
            way(UiText.text("사진 보관함에서 고르기")) { V4HelperPick.photos(activity) },
            way(UiText.text("파일 고르기")) { V4HelperPick.files(activity) },
        ), onDismiss = { ways = null })
    }

    private fun way(label: String, pick: () -> Unit) = ui.row(label, mark = ProductMark.NONE, action = {
        ways?.dismiss()
        pick()
    })

    private fun showContext() {
        if (context != null) return
        val list = ui.sheetRows()
        contextList = list
        fillContext(list, HelperScreenModel.state)
        context = ui.sheet(UiText.text("함께 보낼 것"), content = list, onDismiss = { context = null; contextList = null })
    }

    private fun fillContext(list: LinearLayout, state: HelperScreenState) {
        list.removeAllViews()
        state.chips.forEach { chip ->
            list.addView(ui.row(chip.text, trailing = ui.iconButton("close", UiText.format("{0} 빼기", chip.text), theme.secondary) { actions?.removeChip(chip.id) }))
        }
        list.addView(ui.enabled(ui.row(UiText.text("보낼 내용 보기"), action = {
            context?.dismiss()
            showIncluded(field.text.toString().trim())
        }), !state.working && !state.attachmentsHoldSending))
    }

    private fun showModels() {
        if (models != null) return
        val list = ui.column()
        modelList = list
        fillModels(list, HelperScreenModel.state)
        models = ui.sheet(UiText.text("모델과 추론"), content = list, onDismiss = { models = null; modelList = null })
    }

    private fun fillModels(list: LinearLayout, state: HelperScreenState) {
        list.removeAllViews()
        list.addView(V4HelperChoices.models(ui, state, includePrevious = false) { id, account -> actions?.chooseModel(id, account) })
        list.addView(V4HelperChoices.efforts(ui, state) { actions?.chooseEffort(it) }, LinearLayout.LayoutParams(-1, -2))
        list.addView(ui.link(UiText.text("모델 목록 설정")) {
            models?.dismiss()
            host.settings(V4HelperPages.MODELS)
        }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(8); marginStart = -dp(8) })
    }

    private class Way(val label: String, val run: () -> Unit)

    private fun drawBlocked(state: HelperScreenState, block: HelperBlock) {
        blocked.removeAllViews()
        val current = state.settings
        if (current.plan.sign == HelperPlanState.Sign.SIGNING_IN &&
            (block == HelperBlock.CredentialRequired || block == HelperBlock.PlanSignInRequired || block == HelperBlock.PlanScopeMissing)) {
            note(UiText.text("브라우저에서 로그인을 마쳐 주세요"), UiText.text("5분 안에 마치지 않으면 로그인을 취소해요."),
                listOf(Way(UiText.text("그만두기")) { actions?.cancelSignIn() }), main = false)
            return
        }
        val signIn = Way(UiText.text("ChatGPT로 계속하기")) { actions?.signInWithChatGPT() }
        val addKey = Way(UiText.text("API 키 넣기")) { host.settings(V4HelperPages.KEY) }
        when (block) {
            HelperBlock.CredentialRequired -> {
                val mac = current.macRoute
                val useMac = if (mac.macCanAnswer && !mac.enabled) Way(UiText.text("Mac 계정 함께 쓰기")) { actions?.setUseMacCredentials(true) } else null
                note(UiText.text("API 키나 ChatGPT 로그인이 필요해요"), null, listOfNotNull(signIn, addKey, useMac))
            }
            HelperBlock.PlanSignInRequired ->
                note(UiText.text("ChatGPT에 다시 로그인해 주세요"), UiText.text("로그인이 풀려 플랜으로 묻지 못해요."), listOf(signIn, addKey))
            HelperBlock.PlanScopeMissing -> note(UiText.text("ChatGPT 플랜 사용을 허용하지 않았어요"), UiText.text("로그인할 때 플랜 사용도 허용해야 물어볼 수 있어요."),
                listOf(Way(UiText.text("다시 허용하기")) { actions?.signInWithChatGPT() }, addKey))
            HelperBlock.PlanNotEligible ->
                note(UiText.text("이 ChatGPT 계정은 플랜으로 쓸 수 없어요"), UiText.text("OpenAI API 키를 넣으면 물어볼 수 있어요."), listOf(addKey))
            HelperBlock.PlanUsageLimit -> with(blocked) { add(planLimit(current.keySaved, host::settings) {
                actions?.retryPlan()
                state.turnAtPlanLimit?.let { actions?.retry(it.id) }
            }) }
            HelperBlock.MacAway -> note(UiText.text("Mac과 연결되면 물을 수 있어요"),
                UiText.text("이 폰에서 ChatGPT에 로그인하거나 API 키를 넣으면 Mac 없이도 물을 수 있어요."), listOf(signIn, addKey), main = false)
            HelperBlock.KeyUnreadable -> note(UiText.text("키를 읽지 못했어요"), UiText.text("키를 다시 넣으면 물어볼 수 있어요."),
                listOf(addKey))
            is HelperBlock.MonthlyLimit -> note(UiText.format("이번 달 한도를 다 썼어요({0})", HelperWords.money(block.limit)),
                UiText.format("{0}부터 다시 물어볼 수 있어요.", HelperWords.dayAndTime(block.reopensAtMillis, twentyFour = twentyFour)),
                listOf(Way(UiText.text("한도 바꾸기")) { host.settings(V4HelperPages.MAIN) }), main = false)
        }
    }

    private fun note(title: String, detail: String?, ways: List<Way>, main: Boolean = true) = with(blocked) {
        add(words(title, strong = true))
        if (detail != null) add(small(detail), top = 4)
        val buttons = ways.mapIndexed { index, way -> if (main && index == 0) ui.mainButton(way.label, way.run) else ui.ghostButton(way.label, action = way.run) }
        add(ui.actionRow(*buttons.toTypedArray()), top = 14)
    }
}
