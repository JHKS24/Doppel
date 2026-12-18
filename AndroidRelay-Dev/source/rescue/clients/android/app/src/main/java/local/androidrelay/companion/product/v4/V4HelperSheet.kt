package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductGlyphView
import local.androidrelay.companion.product.ProductText
import local.androidrelay.companion.product.ProductTheme

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.os.Build
import android.provider.MediaStore
import android.text.Editable
import android.text.InputType
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextUtils
import android.text.TextWatcher
import android.text.style.ReplacementSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.inputmethod.EditorInfo
import android.widget.CheckBox
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView

internal class V4HelperSheet(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val palette: V4Palette,
    private val openSettings: (String) -> Unit,
) {
    private val theme = ui.theme
    private val ink = theme.accent

    private var dialog: Dialog? = null
    private var stopObserving: (() -> Unit)? = null
    private var modelSheet: Dialog? = null
    private var modelContent: LinearLayout? = null
    private var attachSheet: Dialog? = null
    private var macChat: Dialog? = null
    private var reminders: Dialog? = null
    private val thumbnails = HashMap<String, Bitmap?>()
    private var drawnAttachments: Any? = null

    private val opened = HashSet<String>()
    private var confirming: String? = null
    private var previewing = false
    private var drawnTurns = -1
    private var drawnContent: Any? = null

    private lateinit var head: LinearLayout
    private lateinit var strip: LinearLayout
    private lateinit var scroll: ScrollView
    private lateinit var content: LinearLayout
    private lateinit var hairline: View
    private lateinit var composer: LinearLayout
    private lateinit var chips: V4FlowLayout
    private lateinit var attachmentTiles: V4FlowLayout
    private lateinit var attachmentNotes: LinearLayout
    private lateinit var attach: FrameLayout
    private lateinit var previewLink: TextView
    private lateinit var field: EditText
    private lateinit var send: FrameLayout
    private lateinit var sendGlyph: ProductGlyphView
    private lateinit var modelLabel: TextView
    private lateinit var modelButton: LinearLayout
    private lateinit var maxCost: TextView
    private lateinit var routeRow: LinearLayout
    private lateinit var routeLine: TextView
    private lateinit var routeManage: TextView
    private lateinit var blocked: LinearLayout

    val showing: Boolean get() = dialog?.isShowing == true

    fun show(origin: HelperOrigin) {
        HelperScreenModel.actions?.opened(origin)
        if (showing) return
        opened.clear(); confirming = null; previewing = false; drawnTurns = -1; drawnContent = null; drawnAttachments = null
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        head = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        strip = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(24), 0, dp(12), 0)
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        content = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(8), dp(24), dp(16))
        }
        scroll = ScrollView(activity).apply {
            isVerticalScrollBarEnabled = false
            isFillViewport = false
            addView(content, FrameLayout.LayoutParams(-1, -2))
        }
        hairline = View(activity).apply { setBackgroundColor(palette.line) }
        buildComposer()
        blocked = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(16), dp(24), dp(16)) }
        column.addView(head, LinearLayout.LayoutParams(-1, -2))
        column.addView(strip, LinearLayout.LayoutParams(-1, -2))
        column.addView(scroll, LinearLayout.LayoutParams(-1, -2, 1f))
        column.addView(hairline, LinearLayout.LayoutParams(-1, 1))
        column.addView(composer, LinearLayout.LayoutParams(-1, -2))
        column.addView(blocked, LinearLayout.LayoutParams(-1, -2))
        val shown = V4Sheet.panel(activity, theme, palette.surface, column, onDismiss = {
            stopObserving?.invoke(); stopObserving = null
            modelSheet?.dismiss()
            attachSheet?.dismiss()
            macChat?.dismiss(); macChat = null
            reminders?.dismiss(); reminders = null
            dialog = null
        })
        shown.setOnKeyListener { _, keyCode, event ->
            if (keyCode != KeyEvent.KEYCODE_BACK || !previewing) return@setOnKeyListener false
            if (event.action == KeyEvent.ACTION_UP) { previewing = false; draw(HelperScreenModel.state) }
            true
        }
        dialog = shown
        column.accessibilityPaneTitle = UiText.text("Dopp")
        draw(HelperScreenModel.state)
        stopObserving = HelperScreenModel.observe { draw(it) }
    }

    fun dismiss() { dialog?.dismiss() }

    private fun draw(state: HelperScreenState) {
        if (!showing) return
        drawHead(state)
        drawStrip(state)
        val atEnd = !scroll.canScrollVertically(1)
        val newTurn = state.turns.size != drawnTurns
        drawnTurns = state.turns.size
        val shown = HelperSheetContent.key(state, previewing, confirming, opened)
        if (shown != drawnContent) {
            drawnContent = shown
            content.removeAllViews()
            if (previewing) drawPreview(state) else drawConversation(state)
        }
        drawComposer(state)
        modelContent?.let { fillModels(it, state) }
        if (!previewing && (atEnd || newTurn)) scroll.post { scroll.smoothScrollTo(0, content.height) }
    }

    private fun drawHead(state: HelperScreenState) {
        head.removeAllViews()
        if (previewing) {
            head.setPadding(dp(4), dp(8), dp(20), 0)
            head.minimumHeight = dp(72)
            head.addView(iconButton("back", UiText.text("대화로 돌아가기")) { previewing = false; draw(HelperScreenModel.state) })
            val sent = state.preview?.sent == true
            head.addView(title(UiText.text(if (sent) "보낸 내용" else "이번 질문에 포함")), LinearLayout.LayoutParams(0, -2, 1f))
            state.preview?.takeIf { !state.previewLoading }?.let { preview ->
                val tokens = HelperWords.tokens(preview.estimatedTokens)
                val line = if (preview.sent) tokens else UiText.format("{0}, 최대 {1}", tokens, HelperWords.money(preview.maxCost))
                head.addView(words(line, 13f, theme.secondary).apply { numbers() })
            }
            return
        }
        head.setPadding(dp(24), dp(8), dp(4), 0)
        head.minimumHeight = dp(72)
        head.addView(title(UiText.text("Dopp")), LinearLayout.LayoutParams(0, -2, 1f))
        head.addView(applyModes(state.settings.applyMode))
        head.addView(iconButton("close", UiText.text("Dopp 닫기")) { dismiss() })
    }

    private fun drawStrip(state: HelperScreenState) {
        strip.removeAllViews()
        val shown = !previewing && state.block == null && state.settings.usedShare >= 0.8
        strip.visibility = if (shown) View.VISIBLE else View.GONE
        if (!shown) return
        strip.addView(glyph("alert", palette.warning), LinearLayout.LayoutParams(dp(16), dp(16)))
        strip.addView(words(HelperWords.monthLeft(state.settings.monthLeft), 13f).apply { numbers() },
            LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
        strip.addView(link(UiText.text("한도 바꾸기")) { settings("helper") })
    }

    private fun applyModes(current: HelperApplyChoice) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(dp(2), 0, dp(2), 0)
        background = InsetDrawable(theme.rounded(palette.tile, 18), 0, dp(6), 0, dp(6))
        contentDescription = UiText.text("적용 방식")
        HelperApplyChoice.values().forEach { mode ->
            val on = mode == current
            addView(TextView(activity).apply {
                text = HelperWords.applyModeShort(mode)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                setTextColor(if (on) palette.onFill else theme.secondary)
                gravity = Gravity.CENTER
                maxLines = 1
                setPadding(dp(12), 0, dp(12), 0)
                background = if (on) InsetDrawable(theme.rounded(palette.fill, 16), 0, dp(8), 0, dp(8)) else null
                contentDescription = HelperWords.applyMode(mode) + if (on) ", " + UiText.text("선택됨") else ""
                isClickable = true; isFocusable = true
                setOnClickListener { if (!on) HelperScreenModel.actions?.setApplyMode(mode) }
            }, LinearLayout.LayoutParams(-2, dp(48)))
        }
    }

    private fun drawConversation(state: HelperScreenState) {
        val mac = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            isClickable = true; isFocusable = true
            minimumHeight = dp(48)
            background = theme.ripple(palette.tile, 14, stroke = null)
            setPadding(dp(14), 0, dp(14), 0)
            addView(glyph("computer", theme.label), LinearLayout.LayoutParams(dp(20), dp(20)))
            addView(words(UiText.text("Mac 대화 이어가기"), 15f, theme.label, true),
                LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
            setOnClickListener { macChat = V4DoppConversation(activity, palette).show() }
        }
        addBlock(mac)
        val book = local.androidrelay.companion.product.DoppReminders.book(activity)
        if (book.enabled) {
            val now = System.currentTimeMillis()
            val today = book.visible.count { local.androidrelay.companion.product.DoppReminderRules.today(it.due, now) }
            addBlock(LinearLayout(activity).apply {
                gravity = Gravity.CENTER_VERTICAL
                isClickable = true; isFocusable = true
                minimumHeight = dp(48)
                background = theme.ripple(palette.tile, 14, stroke = null)
                setPadding(dp(14), 0, dp(14), 0)
                addView(glyph("list", theme.label), LinearLayout.LayoutParams(dp(20), dp(20)))
                addView(words(UiText.text("Dopp 알림"), 15f, theme.label, true),
                    LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
                addView(words(UiText.format("오늘 {0}개", today.toString()), 13f, theme.secondary).apply { numbers() })
                setOnClickListener { reminders = V4DoppReminders(activity, palette).show() }
            })
        }
        if (state.turns.isEmpty()) addBlock(quickQuestions(state))
        state.turns.forEach { addBlock(turn(it)) }
    }

    private fun quickQuestions(state: HelperScreenState) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        val resting = state.block != null
        HelperPurpose.quick.forEach { purpose ->
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(64)
                setPadding(dp(16), dp(8), dp(16), dp(8))
                background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
                isClickable = true; isFocusable = true
                isEnabled = !resting
                alpha = if (resting) .45f else 1f
                setOnClickListener {
                    if (HelperScreenModel.state.block == null) HelperScreenModel.actions?.ask(HelperWords.quickTitle(purpose), purpose)
                }
                addView(glyph(HelperWords.quickGlyph(purpose), theme.secondary), LinearLayout.LayoutParams(dp(24), dp(24)))
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    addView(words(HelperWords.quickTitle(purpose)))
                    addView(words(HelperWords.quickDetail(purpose), 13f, theme.secondary))
                }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(16) })
            }, LinearLayout.LayoutParams(-1, -2))
        }
    }.also { it.tag = NEGATIVE_SIDES }

    private fun turn(turn: HelperTurn): View = stack(16) {
        add(stack(4) {
            add(bubble(turn.question))
            if (turn.attachments.isNotEmpty()) add(sentAttachments(turn.attachments))
        })
        when (val body = turn.body) {
            is HelperTurnBody.Working -> {
                add(working(body.progress))
                turn.run?.let { add(runSection(turn.id, it, working = true)) }
            }
            is HelperTurnBody.Answer -> {
                turn.run?.let { add(runSection(turn.id, it, working = false)) }
                add(answer(turn.id, body.answer))
            }
            is HelperTurnBody.Failed -> {
                turn.run?.let { add(runSection(turn.id, it, working = false)) }
                add(failed(turn.id, body.failure))
            }
        }
    }

    private fun runSection(turnId: String, run: HelperRunView, working: Boolean): View = stack(8) {
        if (run.steps.isNotEmpty()) {
            val key = "run:$turnId"
            if (!working) add(disclosure(UiText.format("한 일 {0}개", run.steps.size), key), start = true)
            if (working || key in opened) add(box(gap = 12) { run.steps.forEach { add(stepLine(turnId, it)) } })
        }
        if (run.judgeReviewing) add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(spinner(), LinearLayout.LayoutParams(dp(16), dp(16)))
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(words(UiText.text("판정 모델이 이 명령을 살펴보고 있어요")))
                addView(words(UiText.text("끝나지 않거나 판정 경로에 문제가 생기면 자동 실행하지 않고 나에게 물어요."), 13f, theme.secondary))
            }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
            addView(link(UiText.text("중단")) { HelperScreenModel.actions?.stop() })
        })
        run.pause?.let { pause ->
            add(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(words(UiText.text("여기까지 작업한 뒤 잠시 멈췄어요")), LinearLayout.LayoutParams(0, -2, 1f))
                addView(link(UiText.text("계속하기")) { HelperScreenModel.actions?.continueRun(pause.id) })
            })
        }
        if (run.state == HelperRunView.State.CLOSED) HelperAuthorityWords.endNote(run.endReason)?.let { add(words(it, 13f, theme.secondary)) }
        val undo = run.undo
        if (run.undoHere && (run.canUndo || undo != null)) {
            when {
                undo == HelperUndoState.Working -> add(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    minimumHeight = dp(48)
                    addView(spinner(), LinearLayout.LayoutParams(dp(16), dp(16)))
                    addView(words(UiText.text("되돌리는 중"), 13f, theme.secondary), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                })
                undo != null -> HelperAuthorityWords.undoResult(undo)?.let {
                    add(words(it, 13f, if (HelperAuthorityWords.undoFailed(undo)) palette.warning else theme.secondary))
                }
                else -> add(link(UiText.text("이 질문이 바꾼 것 되돌리기")) { HelperScreenModel.actions?.undoQuestion(turnId) }, start = true)
            }
            if (run.ranCommands) add(words(UiText.text("셸 명령으로 바뀐 것은 되돌리지 않아요."), 13f, theme.secondary))
        }
    }

    private fun stepLine(turnId: String, step: HelperRunStepRow): View = stack(4) {
        add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            val mark: View = when (step.state) {
                HelperRunStepRow.State.RUNNING, HelperRunStepRow.State.CLEANING -> spinner()
                HelperRunStepRow.State.FINISHED -> glyph("checkCircle", theme.secondary)
                HelperRunStepRow.State.FAILED, HelperRunStepRow.State.UNKNOWN -> glyph("alert", palette.warning)
                HelperRunStepRow.State.TIMED_OUT -> glyph("alert", theme.secondary)
                HelperRunStepRow.State.PREPARED -> glyph("info", theme.secondary)
                else -> glyph("stop", theme.secondary)
            }
            addView(mark, LinearLayout.LayoutParams(dp(16), dp(16)))
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(words(step.title))
                addView(words(listOfNotNull(HelperAuthorityWords.state(step.state), step.commandKind?.let(HelperAuthorityWords::kind),
                    step.approver?.let(HelperAuthorityWords::approver)).joinToString(", "), 13f, theme.secondary))
            }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
        })
        if (step.state == HelperRunStepRow.State.TIMED_OUT) add(words(HelperAuthorityWords.timedOut(), 13f, theme.secondary))
        step.judge?.let { note ->
            val key = "judge:$turnId:${step.id}"
            add(disclosure(UiText.text("판정 모델의 의견"), key), start = true)
            if (key in opened) add(stack(4) {
                add(words(HelperAuthorityWords.risk(note.risk), 13f, theme.secondary, medium = true))
                listOf(UiText.text("하는 일") to note.what, UiText.text("읽는 것") to note.reads, UiText.text("바꾸는 것") to note.changes,
                    UiText.text("되돌리기") to note.undo, UiText.text("연결") to note.connects, UiText.text("이유") to note.why)
                    .filter { it.second.isNotBlank() }.forEach { (name, value) ->
                        add(words(name, 13f, theme.secondary))
                        add(words(value), top = 0)
                    }
            })
        }
    }


    private fun bubble(question: String) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.END
        contentDescription = UiText.format("물은 것: {0}", question)
        addView(words(question, 15f, palette.onFill).apply {
            maxWidth = dp(260)
            setPadding(dp(16), dp(8), dp(16), dp(8))
            background = theme.rounded(palette.fill, 16)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(-2, -2))
    }

    private fun sentAttachments(items: List<HelperAttachmentItem>) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.END
        addView(V4FlowLayout(activity, dp(4)).apply {
            items.forEach { item ->
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    minimumHeight = dp(28)
                    setPadding(dp(4), dp(4), dp(12), dp(4))
                    background = theme.rounded(palette.tile, 14)
                    contentDescription = UiText.format("함께 보낸 것: {0}", item.name)
                    addView(thumbnail(item, 20), LinearLayout.LayoutParams(dp(20), dp(20)))
                    addView(words(item.name, 13f, theme.secondary).apply {
                        maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE; maxWidth = dp(140)
                        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                })
            }
        }, LinearLayout.LayoutParams(-2, -2))
    }

    private fun working(progress: HelperProgress): View = stack(16) {
        add(stack(8) {
            progress.steps.forEach { step ->
                add(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    val mark: View = when (step.state) {
                        HelperStep.State.RUNNING -> spinner()
                        HelperStep.State.DONE -> glyph("checkCircle", theme.secondary)
                        HelperStep.State.FAILED -> glyph("alert", palette.warning)
                    }
                    addView(mark, LinearLayout.LayoutParams(dp(16), dp(16)))
                    addView(words(HelperWords.step(step)), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
                })
            }
        })
        val line = when (progress.route) {
            HelperNextRoute.CHATGPT_PLAN -> UiText.text("ChatGPT 플랜으로 묻는 중")
            HelperNextRoute.MAC -> UiText.text("Mac으로 묻는 중")
            HelperNextRoute.API_KEY -> UiText.format("지금까지 {0}", HelperWords.money(progress.spentSoFar))
        }
        add(words(line, 13f, theme.secondary).apply { numbers() })
    }

    private fun failed(turnId: String, failure: HelperFailure): View {
        if (failure == HelperFailure.PlanUsageLimit) return planLimit(HelperScreenModel.state) {
            HelperScreenModel.actions?.retryPlan()
            HelperScreenModel.actions?.retry(turnId)
        }
        val (line, action) = HelperWords.failure(failure)
        return LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(glyph(if (failure == HelperFailure.Stopped) "stop" else "alert", theme.secondary), LinearLayout.LayoutParams(dp(20), dp(20)))
            addView(words(line, 13f, theme.secondary), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
            if (action != null) addView(link(action) { act(turnId, failure) })
        }
    }

    private fun act(turnId: String, failure: HelperFailure) {
        val actions = HelperScreenModel.actions
        when (failure) {
            HelperFailure.KeyRejected, HelperFailure.KeyUnreadable, HelperFailure.Forbidden -> settings(V4HelperPages.KEY)
            HelperFailure.CreditExhausted -> actions?.openProvider(HelperProviderPage.BILLING)
            HelperFailure.ProviderLimit -> actions?.openProvider(HelperProviderPage.LIMITS)
            is HelperFailure.PerQuestionCap, is HelperFailure.PerQuestionCapReached, is HelperFailure.MonthRemaining, HelperFailure.InputTooLarge -> settings(V4HelperPages.MAIN)
            HelperFailure.PriceUnknown, HelperFailure.ModelUnavailable, HelperFailure.UnsupportedEffort -> settings(V4HelperPages.MODELS)
            HelperFailure.CredentialRequired -> settings(V4HelperPages.MAIN)
            HelperFailure.PlanUsageLimit -> actions?.openProvider(HelperProviderPage.CHATGPT_USAGE)
            HelperFailure.PlanNotEligible -> settings(V4HelperPages.KEY)
            HelperFailure.PlanSignInRequired, HelperFailure.PlanScopeMissing, HelperFailure.PlanAuthorizationInvalid ->
                actions?.signInWithChatGPT()
            HelperFailure.Offline, is HelperFailure.RateLimited, HelperFailure.ProviderError, HelperFailure.Deadline,
            HelperFailure.InvalidAnswer, HelperFailure.ReplyUnreadable, HelperFailure.AppProblem, HelperFailure.AnswerTooLarge,
            HelperFailure.MacRouteUnavailable, HelperFailure.MacRouteLost, is HelperFailure.Other -> actions?.retry(turnId)
            HelperFailure.Redirected, HelperFailure.RequestInvalid, HelperFailure.Busy, HelperFailure.StoreProblem,
            HelperFailure.Stopped -> {}
        }
    }

    private fun answer(turnId: String, answer: HelperAnswer): View = stack(16) {
        answer.scopeNote?.let { note ->
            add(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(View(activity).apply { background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(theme.danger) } },
                    LinearLayout.LayoutParams(dp(8), dp(8)))
                addView(words(note, 13f, theme.secondary), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
            })
        }
        add(stack(8) {
            add(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                val tone = when (answer.verdict) {
                    HelperVerdict.FOUND -> theme.success
                    HelperVerdict.LIKELY -> ink
                    HelperVerdict.UNCLEAR, HelperVerdict.NOT_A_PROBLEM -> theme.secondary
                }
                addView(glyph(HelperWords.verdictGlyph(answer.verdict), tone), LinearLayout.LayoutParams(dp(20), dp(20)))
                addView(words(HelperWords.verdict(answer.verdict), 15f, theme.label, medium = true),
                    LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            })
            add(words(answer.summary).selectable())
        })
        if (answer.causes.isNotEmpty()) add(group(UiText.text(if (answer.causes.size == 1) "원인" else "원인 후보")) {
            answer.causes.forEach { add(cause(it, answer.causes.size > 1)) }
        })
        if (answer.userSteps.isNotEmpty()) add(group(UiText.text("직접 할 일")) {
            answer.userSteps.forEachIndexed { index, step ->
                add(words(if (answer.userSteps.size > 1) "${index + 1}. ${step.text}" else step.text).selectable())
                step.systemPage?.let { page -> add(link(HelperWords.systemPage(page)) { HelperScreenModel.actions?.openSystemPage(page) }, start = true) }
            }
        })
        answer.logDigest?.let { digest ->
            add(group(UiText.text("정리한 기록")) { add(box { add(words(digest, 13f).selectable()) }) })
        }
        answer.interruption?.let { interruption ->
            add(stack(0) {
                add(words(HelperWords.interruption(interruption), 13f, theme.secondary))
                val longer = (interruption as? HelperInterruption.OutputLimit)?.longerCost
                val held = HelperSheetContent.attachmentsWaiting(HelperScreenModel.state)
                if (longer != null) add(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    addView(link(UiText.text("더 길게 다시")) { HelperScreenModel.actions?.retryLonger(turnId) }.apply {
                        isEnabled = !held
                        alpha = if (held) .45f else 1f
                    })
                    addView(words(HelperWords.approxMoney(longer), 13f, theme.secondary).apply { numbers() },
                        LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                }, start = true)
                if (longer != null && held) add(words(UiText.text("넣어 둔 사진과 파일을 보내거나 빼면 쓸 수 있어요"), 13f, theme.secondary))
            })
        }
        val changed = answer.proposals.filter { it.state is HelperProposalItem.State.AutoApplied }
        val waiting = answer.proposals.filter { it.state !is HelperProposalItem.State.AutoApplied }
        if (changed.isNotEmpty()) add(group(UiText.text("바꾼 것")) { changed.forEach { add(proposal(it)) } })
        if (waiting.isNotEmpty()) add(group(UiText.text("제안")) { waiting.forEach { add(proposal(it)) } })
        answer.askBack?.let { add(words(it).selectable()) }
        if (answer.knownCases.isNotEmpty()) add(group(UiText.text("비슷한 사례")) {
            answer.knownCases.forEach { add(knownCase(it), top = 0) }
        })
        if (answer.webSources.isNotEmpty()) add(group(UiText.text("찾아본 곳")) {
            answer.webSources.forEach { add(webLink(it), top = 0) }
        })
        answer.effortFallback?.let { add(words(HelperWords.effortFallback(it), 13f, theme.secondary)) }
        answer.fallback?.let { add(words(HelperWords.fallback(it), 13f, theme.secondary)) }
        add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(words(HelperWords.answerFooter(answer), 13f, theme.secondary).apply { numbers() }, LinearLayout.LayoutParams(0, -2, 1f))
            addView(link(UiText.text("보낸 내용")) {
                HelperScreenModel.actions?.showSentPreview(turnId)
                previewing = true
                draw(HelperScreenModel.state)
            })
        }, top = -8)
    }

    private fun cause(cause: HelperCause, showLikelihood: Boolean): View = stack(8) {
        add(words(if (showLikelihood) withNote(cause.title, HelperWords.likelihood(cause.likelihood)) else cause.title,
            15f, theme.label, medium = true))
        if (cause.evidence.isNotEmpty()) {
            val key = "cause:" + cause.id
            add(disclosure(UiText.format("근거 {0}줄", cause.evidence.size), key), top = -4)
            if (key in opened) add(evidence(cause.evidence), top = -4)
        }
    }

    private fun knownCase(case: HelperKnownCase): View {
        val open = if (case.sections.isEmpty()) null else ({ showCase(case) })
        return reference(case.title, null, HelperWords.caseDescription(case), titleLines = Int.MAX_VALUE, action = open)
    }

    private fun webLink(link: HelperWebLink): View =
        reference(link.title, link.host.takeIf { it != link.title }, HelperWords.webLinkDescription(link), titleLines = 2) {
            HelperScreenModel.actions?.openWebPage(link.url)
        }

    private fun reference(title: String, detail: String?, description: String, titleLines: Int, action: (() -> Unit)?): View =
        LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48)
            setPadding(0, dp(8), 0, dp(8))
            contentDescription = description
            if (action != null) {
                isClickable = true; isFocusable = true
                background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
                setOnClickListener { action() }
            }
            addView(words(title, 13f, if (action != null) ink else theme.label, medium = action != null).apply {
                maxLines = titleLines; ellipsize = TextUtils.TruncateAt.END
            })
            detail?.let { addView(words(it, 13f, theme.secondary).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END }) }
        }

    private fun showCase(case: HelperKnownCase) {
        val body = ui.column()
        case.sections.forEachIndexed { index, section ->
            body.addView(words(HelperWords.casePart(section.part), 13f, theme.secondary, medium = true).apply { isAccessibilityHeading = true },
                LinearLayout.LayoutParams(-1, -2).apply { if (index > 0) topMargin = dp(16) })
            section.lines.forEach { line ->
                body.addView(words(line).selectable(), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            }
        }
        ui.dialog(case.title, body)
    }

    private fun proposal(proposal: HelperProposalItem): View = box(16, 16, gap = 8) {
        when (val state = proposal.state) {
            is HelperProposalItem.State.Applied -> applied(proposal, state.result)
            is HelperProposalItem.State.AutoApplied -> applied(proposal, state.result)
            is HelperProposalItem.State.Undone -> {
                add(words(proposal.title, 15f, theme.label, medium = true))
                add(words(UiText.format("{0}, 되돌렸어요", HelperWords.time(state.atMillis)), 13f, theme.secondary).apply { numbers() })
            }
            else -> if (confirming == proposal.id) confirm(proposal) else ready(proposal, state)
        }
    }

    private fun LinearLayout.ready(proposal: HelperProposalItem, state: HelperProposalItem.State) {
        val title = if (proposal.device == HelperDevice.MAC) withNote(proposal.title, HelperWords.device(HelperDevice.MAC)) else proposal.title
        add(words(title, 15f, theme.label, medium = true))
        add(words(proposal.impact, 13f, theme.secondary))
        when (state) {
            is HelperProposalItem.State.Failed -> add(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(glyph("alert", palette.warning), LinearLayout.LayoutParams(dp(16), dp(16)))
                addView(words(HelperWords.applyProblem(state.problem, proposal.device), 13f, palette.warning),
                    LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(6) })
            })
            is HelperProposalItem.State.NotAllowed -> add(words(HelperWords.applyProblem(state.problem, proposal.device), 13f, theme.secondary))
            else -> {}
        }
        if (state is HelperProposalItem.State.NotAllowed) return
        add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            if (state is HelperProposalItem.State.Applying) {
                addView(spinner(), LinearLayout.LayoutParams(dp(20), dp(20)).apply { setMargins(0, dp(14), dp(16), dp(14)) })
            } else {
                addView(pill(UiText.text("적용"), palette.fill, palette.onFill) { confirming = proposal.id; draw(HelperScreenModel.state) }.apply {
                    contentDescription = UiText.format("{0} 적용", proposal.title)
                })
            }
        }, top = -8, bottom = -6)
    }

    private fun LinearLayout.confirm(proposal: HelperProposalItem) {
        val change = proposal.change
        add(words(change.question, 15f, theme.label, medium = true))
        listOf("지금" to change.current, "바꾼 뒤" to change.next, "영향" to change.impact).forEach { (name, value) ->
            add(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                addView(words(UiText.text(name), 13f, theme.secondary), LinearLayout.LayoutParams(dp(56), -2))
                addView(words(value), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
            }, top = 4)
        }
        add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            addView(pill(UiText.text("취소"), palette.surface, theme.label) { confirming = null; draw(HelperScreenModel.state) })
            addView(pill(change.actionTitle, palette.fill, palette.onFill) {
                confirming = null
                HelperScreenModel.actions?.apply(proposal.id)
            }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
        }, top = -2, bottom = -6)
    }

    private fun LinearLayout.applied(proposal: HelperProposalItem, result: HelperAppliedResult) {
        add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(glyph("checkCircle", theme.success), LinearLayout.LayoutParams(dp(20), dp(20)))
            addView(words(result.title, 15f, theme.label, medium = true), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
        })
        val time = HelperWords.time(result.atMillis)
        add(words(result.detail?.let { "$time, $it" } ?: time, 13f, theme.secondary).apply { numbers() })
        result.verification?.let { add(verification(it)) }
        if (result.canUndo) add(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
            addView(pill(UiText.text("되돌리기"), palette.surface, theme.label) { HelperScreenModel.actions?.undo(result.operationId) }.apply {
                contentDescription = UiText.format("{0}, 되돌리기", proposal.title)
            })
        }, top = -8, bottom = -6)
    }

    private fun verification(value: HelperVerification): View = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        when (value) {
            HelperVerification.CHECKING -> {
                addView(spinner(), LinearLayout.LayoutParams(dp(16), dp(16)))
                addView(words(UiText.text("되는지 확인하는 중"), 13f, theme.secondary), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(6) })
            }
            HelperVerification.RESOLVED -> {
                addView(glyph("check", theme.success), LinearLayout.LayoutParams(dp(16), dp(16)))
                addView(words(UiText.text("해결됐어요"), 13f, theme.success, medium = true), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(6) })
            }
            HelperVerification.NOT_YET -> {
                addView(words(UiText.text("아직 안 돼요"), 13f, theme.secondary), LinearLayout.LayoutParams(0, -2, 1f))
                addView(link(UiText.text("다시 묻기")) { HelperScreenModel.actions?.ask(UiText.text("바꿨는데 아직 안 돼요"), HelperPurpose.FREE) })
            }
        }
    }

    private fun drawPreview(state: HelperScreenState) {
        val preview = state.preview
        if (preview == null || state.previewLoading) {
            addBlock(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(spinner(), LinearLayout.LayoutParams(dp(16), dp(16)))
                addView(words(UiText.text("보낼 내용을 모으는 중"), 13f, theme.secondary), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            })
            return
        }
        HelperWords.masked(preview.masked)?.let { addBlock(words(it, 13f, theme.secondary)) }
        preview.sections.forEach { section ->
            addBlock(group(section.title) {
                when (val body = section.body) {
                    is HelperPreviewSection.Body.Text -> add(words(masked(body.text)))
                    is HelperPreviewSection.Body.Lines -> {
                        val key = "lines:" + section.id
                        val shown = if (key in opened) body.lines else body.lines.take(FOLDED_LINES)
                        add(evidence(shown))
                        if (shown.size < body.lines.size) add(disclosure(UiText.format("{0}줄 더 보기", body.lines.size - shown.size), key), top = -4)
                    }
                    is HelperPreviewSection.Body.Values -> {
                        val key = "values:" + section.id
                        val shown = if (key in opened) body.values else body.values.take(FOLDED_VALUES)
                        shown.forEach { value ->
                            add(LinearLayout(activity).apply {
                                orientation = LinearLayout.HORIZONTAL
                                addView(words(value.name), LinearLayout.LayoutParams(0, -2, 1f))
                                addView(words(masked(value.value), 15f, theme.secondary).apply { gravity = Gravity.END },
                                    LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(16) })
                            })
                        }
                        if (shown.size < body.values.size) add(disclosure(UiText.format("{0}개 더 보기", body.values.size - shown.size), key), top = -4)
                    }
                    is HelperPreviewSection.Body.Attachments -> body.items.forEachIndexed { index, item ->
                        add(previewAttachment(item), top = if (index == 0) null else 16)
                    }
                }
            })
        }
    }

    private fun previewAttachment(item: HelperAttachmentItem): View = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        addView(thumbnail(item, 48), LinearLayout.LayoutParams(dp(48), dp(48)))
        addView(stack(4) {
            add(words(item.name, 15f, theme.label, medium = true).apply { maxLines = 2; ellipsize = TextUtils.TruncateAt.MIDDLE })
            add(words(listOfNotNull(HelperEngineWords.attachmentKind(item.kind), HelperEngineWords.pixels(item),
                HelperEngineWords.attachmentSizes(item)).joinToString(", "), 13f, theme.secondary).apply { numbers() })
            if (item.kind == HelperAttachmentItem.Kind.IMAGE && maxOf(item.pixelWidth ?: 0, item.pixelHeight ?: 0) > 2048) {
                add(words(UiText.text("긴 변 2,048 px로 줄여서 보내요"), 13f, theme.secondary))
            }
            add(words(HelperEngineWords.attachmentMasking(item), 13f, theme.secondary))
            item.excerpt?.takeIf { it.isNotEmpty() }?.let { excerpt ->
                add(box(8, 12) {
                    add(words(masked(HelperMaskedText.parse(excerpt)), 13f).apply {
                        typeface = Typeface.MONOSPACE; maxLines = 6; ellipsize = TextUtils.TruncateAt.END
                    })
                }, top = 8)
            }
            item.blocked?.let { add(warningLine(it.reason), top = 4) }
        }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
    }

    private fun buildComposer() {
        chips = V4FlowLayout(activity, dp(8))
        attachmentTiles = V4FlowLayout(activity, dp(8))
        attachmentNotes = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        field = EditText(activity).apply {
            background = null
            setTextColor(theme.label)
            setHintTextColor(theme.secondary)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            setHorizontallyScrolling(false)
            maxLines = 4
            imeOptions = EditorInfo.IME_ACTION_SEND
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            setPadding(0, dp(12), 0, dp(12))
            setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_SEND) { sendQuestion(); true } else false }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) { drawSendButton(HelperScreenModel.state) }
            })
            if (Build.VERSION.SDK_INT >= 31) setOnReceiveContentListener(arrayOf("image/*")) { _, payload ->
                val clip = payload.clip
                val picked = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri?.toString() }
                if (picked.isEmpty()) return@setOnReceiveContentListener payload
                if (HelperScreenModel.state.canAttach) HelperScreenModel.actions?.addUris(picked)
                null
            }
        }
        attach = FrameLayout(activity).apply {
            isClickable = true; isFocusable = true
            contentDescription = UiText.text("사진이나 파일 넣기")
            background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
            addView(glyph("attach", theme.secondary), FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
            setOnClickListener { showAttach() }
        }
        sendGlyph = ProductGlyphView(activity, "send", palette.onFill)
        send = FrameLayout(activity).apply {
            isClickable = true; isFocusable = true
            addView(sendGlyph, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
            setOnClickListener { if (HelperScreenModel.state.working) HelperScreenModel.actions?.stop() else sendQuestion() }
        }
        val input = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48)
            setPadding(0, 0, 0, 0)
            background = theme.rounded(palette.tile, 24)
            addView(attach, LinearLayout.LayoutParams(dp(48), dp(48)))
            addView(field, LinearLayout.LayoutParams(0, -2, 1f))
            addView(send, LinearLayout.LayoutParams(dp(48), dp(48)))
        }
        modelLabel = words("", 13f, theme.label, medium = true).apply { maxLines = 1 }
        modelButton = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), 0, dp(8), 0)
            background = InsetDrawable(theme.ripple(palette.tile, 18, stroke = null), 0, dp(6), 0, dp(6))
            isClickable = true; isFocusable = true
            addView(modelLabel)
            addView(glyph("down", theme.label), LinearLayout.LayoutParams(dp(16), dp(16)).apply { marginStart = dp(4) })
            setOnClickListener { showModels() }
        }
        maxCost = words("", 13f, theme.secondary).apply { numbers(); maxLines = 1 }
        val meta = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(modelButton, LinearLayout.LayoutParams(-2, dp(48)))
            addView(maxCost, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            addView(View(activity), LinearLayout.LayoutParams(0, 1, 1f))
            previewLink = link(UiText.text("포함 항목 확인")) {
                HelperScreenModel.actions?.preparePreview(field.text.toString().trim())
                previewing = true
                draw(HelperScreenModel.state)
            }
            addView(previewLink)
        }
        routeLine = words("", 13f, theme.secondary).apply { maxLines = 1 }
        routeManage = link(UiText.text("사용량 관리")) { HelperScreenModel.actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) }
        routeRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(routeLine, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(4) })
            addView(routeManage, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(4) })
        }
        composer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(12), dp(16), dp(0))
            addView(chips, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })
            addView(attachmentTiles, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })
            addView(attachmentNotes, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })
            addView(input, LinearLayout.LayoutParams(-1, -2))
            addView(meta, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            addView(routeRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = -dp(8) })
        }
    }

    private fun drawComposer(state: HelperScreenState) {
        val block = state.block
        val composing = !previewing && block == null
        composer.visibility = if (composing) View.VISIBLE else View.GONE
        hairline.visibility = if (previewing) View.GONE else View.VISIBLE
        blocked.visibility = if (!previewing && block != null) View.VISIBLE else View.GONE
        if (!previewing && block != null) drawBlocked(state, block)
        if (!composing) return
        chips.removeAllViews()
        state.chips.forEach { chips.addView(chip(it)) }
        chips.visibility = if (state.chips.isEmpty()) View.GONE else View.VISIBLE
        chips.contentDescription = UiText.text("함께 보낼 것")
        field.hint = UiText.text(if (state.turns.isEmpty()) "무엇이 안 되나요?" else "이어서 묻기")
        drawAttachments(state)
        attach.isEnabled = state.canAttach
        attach.alpha = if (state.canAttach) 1f else .45f
        val previewReady = !state.working && !state.attachmentsHoldSending
        previewLink.isEnabled = previewReady
        previewLink.alpha = if (previewReady) 1f else .45f
        drawSendButton(state)
        val effort = HelperWords.effort(state.effort)
        modelLabel.text = state.selectedModelShortName?.let { "$it, $effort" } ?: effort
        modelButton.contentDescription = UiText.format("모델과 추론, {0}", listOfNotNull(state.selectedModelName, effort).joinToString(", "))
        val next = state.settings.nextRoute
        maxCost.text = state.maxCost?.let { UiText.format("최대 {0}", HelperWords.money(it)) } ?: ""
        maxCost.visibility = if (state.maxCost == null || next != HelperNextRoute.API_KEY) View.GONE else View.VISIBLE
        routeRow.visibility = if (next == HelperNextRoute.CHATGPT_PLAN || next == HelperNextRoute.MAC) View.VISIBLE else View.GONE
        routeLine.text = UiText.text(if (next == HelperNextRoute.MAC) "Mac 것 같이 쓰는 중" else "ChatGPT 플랜 사용 중")
        routeManage.visibility = if (next == HelperNextRoute.CHATGPT_PLAN) View.VISIBLE else View.GONE
    }

    private fun drawSendButton(state: HelperScreenState) {
        val working = state.working
        val ready = working || (field.text.toString().isNotBlank() && !state.attachmentsHoldSending)
        send.background = InsetDrawable(GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(if (working) palette.surface else palette.fill)
        }, dp(4))
        sendGlyph.color = if (working) theme.label else palette.onFill
        send.contentDescription = UiText.text(if (working) "멈추기" else "보내기")
        val name = if (working) "stop" else "send"
        if (sendGlyph.tag != name) {
            send.removeView(sendGlyph)
            sendGlyph = ProductGlyphView(activity, name, if (working) theme.label else palette.onFill).apply { tag = name }
            send.addView(sendGlyph, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
        }
        send.isEnabled = ready
        send.alpha = if (ready) 1f else .4f
    }

    private fun sendQuestion() {
        val text = field.text.toString().trim()
        val state = HelperScreenModel.state
        if (text.isEmpty() || state.working || state.block != null || state.attachmentsHoldSending) return
        HelperScreenModel.actions?.ask(text, HelperPurpose.FREE)
        field.setText("")
    }

    private fun drawAttachments(state: HelperScreenState) {
        val shown = Triple(state.attachments, state.attachmentsAdding, state.attachmentProblem)
        if (shown == drawnAttachments) return
        drawnAttachments = shown
        attachmentTiles.removeAllViews()
        state.attachments.forEach { attachmentTiles.addView(attachmentTile(it)) }
        repeat(state.attachmentsAdding) { attachmentTiles.addView(addingTile()) }
        attachmentTiles.visibility = if (attachmentTiles.childCount == 0) View.GONE else View.VISIBLE
        attachmentNotes.removeAllViews()
        state.attachments.mapNotNull { it.blocked }.distinctBy { it.code }.forEach { attachmentNotes.addView(warningLine(it.reason)) }
        state.attachmentProblem?.let { attachmentNotes.addView(warningLine(HelperEngineWords.attachmentProblem(it))) }
        attachmentNotes.visibility = if (attachmentNotes.childCount == 0) View.GONE else View.VISIBLE
        val kept = (state.attachments + state.turns.flatMap { it.attachments } + state.preview?.sections.orEmpty()
            .flatMap { (it.body as? HelperPreviewSection.Body.Attachments)?.items.orEmpty() }).map { it.id }.toSet()
        thumbnails.keys.retainAll(kept)
    }

    private fun attachmentTile(item: HelperAttachmentItem) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(48)
        setPadding(dp(4), dp(4), 0, dp(4))
        background = theme.rounded(palette.tile, 12, stroke = item.blocked?.let { palette.warning })
        addView(thumbnail(item, 40), LinearLayout.LayoutParams(dp(40), dp(40)))
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            contentDescription = HelperEngineWords.attachmentDescription(item)
            addView(words(item.name, 13f).apply {
                maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE; maxWidth = dp(140)
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            })
            addView(words(HelperEngineWords.bytes(item.preparedBytes), 13f, theme.secondary).apply {
                numbers(); maxLines = 1
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            })
        }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
        addView(FrameLayout(activity).apply {
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 18, stroke = null)
            contentDescription = UiText.format("{0} 빼기", item.name)
            setOnClickListener { HelperScreenModel.actions?.removeAttachment(item.id) }
            addView(glyph("close", theme.secondary), FrameLayout.LayoutParams(dp(16), dp(16), Gravity.CENTER))
        }, LinearLayout.LayoutParams(dp(36), dp(36)))
    }

    private fun addingTile() = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(48)
        setPadding(dp(16), 0, dp(16), 0)
        background = theme.rounded(palette.tile, 12)
        addView(spinner(), LinearLayout.LayoutParams(dp(16), dp(16)))
        addView(words(UiText.text("넣는 중"), 13f, theme.secondary), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
    }

    private fun thumbnail(item: HelperAttachmentItem, size: Int): View {
        val picture = item.thumbnail?.let { bytes ->
            thumbnails.getOrPut(item.id) { runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }.getOrNull() }
        }
        val corner = if (size >= 36) 8 else 4
        val mark = if (size >= 40) size / 2 else 12
        if (picture != null) return ImageView(activity).apply {
            setImageBitmap(picture)
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = theme.rounded(palette.surface, corner)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            clipToOutline = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        return FrameLayout(activity).apply {
            background = theme.rounded(palette.surface, corner)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            addView(glyph(if (item.kind == HelperAttachmentItem.Kind.IMAGE) "photo" else "file", theme.secondary),
                FrameLayout.LayoutParams(dp(mark), dp(mark), Gravity.CENTER))
        }
    }

    private fun warningLine(text: String) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        addView(glyph("alert", palette.warning), LinearLayout.LayoutParams(dp(16), dp(16)))
        addView(words(text, 13f), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
    }

    private fun showAttach() {
        if (attachSheet?.isShowing == true || !HelperScreenModel.state.canAttach) return
        val body = ui.column()
        fun way(glyphName: String, label: String, pick: () -> Unit) = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(56)
            setPadding(dp(8), 0, dp(8), 0)
            background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
            isClickable = true; isFocusable = true
            setOnClickListener {
                attachSheet?.dismiss()
                pick()
            }
            addView(glyph(glyphName, theme.label), LinearLayout.LayoutParams(dp(24), dp(24)))
            addView(words(label), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(16) })
        }
        body.addView(way("photo", UiText.text("사진 보관함에서 고르기")) { V4HelperPick.photos(activity) }, LinearLayout.LayoutParams(-1, -2))
        body.addView(way("file", UiText.text("파일 고르기")) { V4HelperPick.files(activity) }, LinearLayout.LayoutParams(-1, -2))
        attachSheet = V4Sheet.show(activity, ui, UiText.text("사진이나 파일 넣기"), body, onDismiss = { attachSheet = null })
    }

    private fun chip(chip: HelperContextChip) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(36)
        setPadding(dp(12), 0, dp(2), 0)
        background = theme.rounded(palette.tile, 18)
        val icon = when (chip.kind) {
            HelperContextChip.Kind.SCREEN -> "phone"
            HelperContextChip.Kind.LOGS -> "list"
            HelperContextChip.Kind.ERROR -> "alert"
        }
        addView(glyph(icon, theme.secondary), LinearLayout.LayoutParams(dp(16), dp(16)))
        addView(words(chip.text, 13f).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END; maxWidth = dp(220) },
            LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(4) })
        addView(FrameLayout(activity).apply {
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
            contentDescription = UiText.format("{0} 빼기", chip.text)
            setOnClickListener { HelperScreenModel.actions?.removeChip(chip.id) }
            addView(glyph("close", theme.secondary), FrameLayout.LayoutParams(dp(16), dp(16), Gravity.CENTER))
        }, LinearLayout.LayoutParams(dp(36), dp(36)))
    }

    private class Way(val label: String, val run: () -> Unit)

    private fun drawBlocked(state: HelperScreenState, block: HelperBlock) {
        blocked.removeAllViews()
        blocked.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        val actions = HelperScreenModel.actions
        val current = state.settings
        if (current.plan.sign == HelperPlanState.Sign.SIGNING_IN && waitsForSignIn(block)) {
            note(UiText.text("브라우저에서 로그인을 마쳐 주세요"), UiText.text("5분 안에 마치지 않으면 그만둬요."),
                listOf(Way(UiText.text("그만두기")) { actions?.cancelSignIn() }), firstFilled = false)
            return
        }
        val signIn = Way(UiText.text("ChatGPT로 계속하기")) { actions?.signInWithChatGPT() }
        val addKey = Way(UiText.text("API 키 넣기")) { settings(V4HelperPages.KEY) }
        when (block) {
            HelperBlock.CredentialRequired -> {
                val mac = current.macRoute
                val useMac = if (mac.macCanAnswer && !mac.enabled) Way(UiText.text("Mac 것 같이 쓰기")) { actions?.setUseMacCredentials(true) } else null
                note(UiText.text("API 키나 ChatGPT 로그인이 필요해요"), UiText.text("ChatGPT 플랜이나 OpenAI API 키로 물어요."),
                    listOfNotNull(signIn, addKey, useMac))
            }
            HelperBlock.PlanSignInRequired ->
                note(UiText.text("ChatGPT에 다시 로그인해 주세요"), UiText.text("로그인이 풀려 플랜으로 묻지 못해요."), listOf(signIn, addKey))
            HelperBlock.PlanScopeMissing -> note(UiText.text("ChatGPT 플랜 쓰기를 허락하지 않았어요"),
                UiText.text("로그인할 때 플랜 쓰기도 허락하면 물어볼 수 있어요."),
                listOf(Way(UiText.text("다시 허락하기")) { actions?.signInWithChatGPT() }, addKey))
            HelperBlock.PlanNotEligible ->
                note(UiText.text("이 ChatGPT 계정은 플랜으로 쓸 수 없어요"), UiText.text("OpenAI API 키를 넣으면 물어볼 수 있어요."), listOf(addKey))
            HelperBlock.PlanUsageLimit ->
                blocked.addView(planLimit(state) { actions?.retryPlan() }, LinearLayout.LayoutParams(-1, -2))
            HelperBlock.MacAway -> note(UiText.text("Mac과 연결되면 물을 수 있어요"),
                UiText.text("이 폰에서 ChatGPT에 로그인하거나 API 키를 넣으면 Mac 없이도 물을 수 있어요."), listOf(signIn, addKey), firstFilled = false)
            HelperBlock.KeyUnreadable -> note(UiText.text("키를 읽지 못했어요"), UiText.text("키를 다시 넣으면 물어볼 수 있어요."),
                listOf(Way(UiText.text("키 넣기")) { settings(V4HelperPages.KEY) }))
            is HelperBlock.MonthlyLimit -> note(UiText.format("이번 달 한도 {0}을 다 썼어요", HelperWords.money(block.limit)),
                UiText.format("{0}부터 다시 물어볼 수 있어요.", HelperWords.dayAndTime(block.reopensAtMillis)),
                listOf(Way(UiText.text("한도 바꾸기")) { settings(V4HelperPages.MAIN) }), firstFilled = false)
        }
    }

    private fun waitsForSignIn(block: HelperBlock) =
        block == HelperBlock.CredentialRequired || block == HelperBlock.PlanSignInRequired || block == HelperBlock.PlanScopeMissing

    private fun note(title: String, detail: String, ways: List<Way>, firstFilled: Boolean = true) {
        blocked.addView(words(title, 15f, theme.label, medium = true))
        blocked.addView(words(detail, 13f, theme.secondary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
        val row = V4FlowLayout(activity, dp(8))
        ways.forEachIndexed { index, way ->
            val filled = firstFilled && index == 0
            row.addView(pill(way.label, if (filled) palette.fill else palette.tile, if (filled) palette.onFill else theme.label) { way.run() })
        }
        blocked.addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
    }

    private fun planLimit(state: HelperScreenState, retry: () -> Unit): View = box(16, 16, gap = 4) {
        add(words("ChatGPT", 13f, theme.secondary, medium = true))
        add(words(UiText.text("사용 한도에 닿았어요"), 15f, theme.label, medium = true))
        add(words(HelperWords.planLimitDetail, 13f, theme.secondary))
        add(V4FlowLayout(activity, dp(8)).apply {
            addView(pill(UiText.text("사용량 관리"), palette.fill, palette.onFill) {
                HelperScreenModel.actions?.openProvider(HelperProviderPage.CHATGPT_USAGE)
            })
            if (!state.settings.keySaved) addView(pill(UiText.text("API 키 넣기"), palette.surface, theme.label) { settings(V4HelperPages.KEY) })
            addView(link(UiText.text("다시 해 보기")) { retry() })
        })
    }.apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }

    private fun showModels() {
        if (modelSheet?.isShowing == true) return
        val body = ui.column()
        modelContent = body
        fillModels(body, HelperScreenModel.state)
        modelSheet = V4Sheet.show(activity, ui, UiText.text("모델과 추론"), body, onDismiss = { modelSheet = null; modelContent = null })
    }

    private fun fillModels(body: LinearLayout, state: HelperScreenState) {
        body.removeAllViews()
        body.addView(V4HelperChoices.models(activity, theme, palette, state, includePrevious = false) { id, account ->
            HelperScreenModel.actions?.chooseModel(id, account)
        })
        body.addView(V4HelperChoices.efforts(activity, theme, palette, state) { HelperScreenModel.actions?.chooseEffort(it) },
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        body.addView(link(UiText.text("목록 고르기")) { modelSheet?.dismiss(); settings(V4HelperPages.MODELS) },
            LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(8) })
        body.addView(link(UiText.text("Dopp 설정")) { modelSheet?.dismiss(); settings("helper") }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(4) })
    }

    private fun settings(page: String) {
        dismiss()
        openSettings(page)
    }

    private fun dp(value: Int) = theme.dp(value)

    private fun words(value: CharSequence, size: Float = 15f, color: Int = theme.label, medium: Boolean = false) = TextView(activity).apply {
        text = value
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        if (medium) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        ProductText.phraseBreaks(this)
    }

    private fun withNote(title: String, note: String): CharSequence = SpannableStringBuilder(title).apply {
        append("  ")
        val start = length
        append(note)
        setSpan(android.text.style.ForegroundColorSpan(theme.secondary), start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        setSpan(android.text.style.AbsoluteSizeSpan(13, true), start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        setSpan(android.text.style.TypefaceSpan("sans-serif"), start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }

    private fun TextView.numbers() = apply { fontFeatureSettings = "tnum" }
    private fun TextView.selectable() = apply { setTextIsSelectable(true) }

    private fun title(value: String) = words(value, 22f, theme.label, medium = true).apply {
        maxLines = 1; ellipsize = TextUtils.TruncateAt.END
    }

    private fun glyph(name: String, color: Int) = ProductGlyphView(activity, name, color)

    private fun spinner() = ProgressBar(activity, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
        indeterminateTintList = ColorStateList.valueOf(theme.secondary)
    }

    private fun iconButton(name: String, label: String, action: () -> Unit) = FrameLayout(activity).apply {
        isClickable = true; isFocusable = true
        contentDescription = label
        background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
        setOnClickListener { action() }
        addView(glyph(name, theme.label), FrameLayout.LayoutParams(dp(24), dp(24), Gravity.CENTER))
        layoutParams = LinearLayout.LayoutParams(dp(48), dp(48))
    }

    private fun pill(label: String, fill: Int, text: Int, action: () -> Unit) = TextView(activity).apply {
        this.text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(text)
        maxLines = 1
        minHeight = dp(48)
        minWidth = dp(48)
        setPadding(dp(16), 0, dp(16), 0)
        background = InsetDrawable(theme.ripple(fill, 18, stroke = null), 0, dp(6), 0, dp(6))
        isClickable = true; isFocusable = true
        setOnClickListener { action() }
    }

    private fun link(label: String, action: () -> Unit) = TextView(activity).apply {
        text = label
        gravity = Gravity.CENTER_VERTICAL
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(ink)
        maxLines = 1
        minHeight = dp(48)
        setPadding(dp(4), 0, dp(4), 0)
        background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
        isClickable = true; isFocusable = true
        setOnClickListener { action() }
    }

    private fun disclosure(label: String, key: String) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(40)
        val open = key in opened
        isClickable = true; isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
        contentDescription = label + ", " + UiText.text(if (open) "펼침" else "접힘")
        setOnClickListener {
            if (!opened.add(key)) opened.remove(key)
            draw(HelperScreenModel.state)
        }
        addView(words(label, 13f, ink, medium = true))
        addView(glyph(if (open) "up" else "down", ink), LinearLayout.LayoutParams(dp(16), dp(16)).apply { marginStart = dp(4) })
    }

    private fun evidence(lines: List<HelperEvidenceLine>): View = box(12, 16) {
        lines.forEach { line ->
            add(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                addView(words(line.time, 13f, theme.secondary).apply { typeface = Typeface.MONOSPACE; numbers() }, LinearLayout.LayoutParams(-2, -2))
                addView(words(masked(line.text), 13f).selectable(), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
            })
        }
    }

    private fun masked(text: HelperMaskedText): CharSequence {
        val out = SpannableStringBuilder()
        text.parts.forEach { part ->
            when (part) {
                is HelperMaskedText.Part.Text -> out.append(part.value)
                is HelperMaskedText.Part.Masked -> {
                    val start = out.length
                    out.append(part.name)
                    out.setSpan(V4MaskedPill(palette.accentSoft, ink, dp(6).toFloat(), dp(6).toFloat()), start, out.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
            }
        }
        return out
    }

    private fun group(label: String, fill: LinearLayout.() -> Unit): View = stack(8) {
        add(words(label, 13f, theme.secondary, medium = true).apply { isAccessibilityHeading = true })
        fill()
    }

    private fun box(vertical: Int = 12, horizontal: Int = 16, gap: Int = 8, fill: LinearLayout.() -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        tag = gap
        setPadding(dp(horizontal), dp(vertical), dp(horizontal), dp(vertical))
        background = theme.rounded(palette.tile, 16)
        fill()
    }

    private fun stack(gap: Int, fill: LinearLayout.() -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        tag = gap
        fill()
    }

    private fun LinearLayout.add(view: View, top: Int? = null, bottom: Int = 0, start: Boolean = false) {
        val gap = top ?: if (childCount == 0) 0 else (tag as? Int ?: 0)
        addView(view, LinearLayout.LayoutParams(if (start) -2 else -1, -2).apply {
            topMargin = dp(gap); bottomMargin = dp(bottom)
        })
    }

    private fun addBlock(view: View) {
        val sides = if (view.tag == NEGATIVE_SIDES) -dp(16) else 0
        content.addView(view, LinearLayout.LayoutParams(-1, -2).apply {
            topMargin = if (content.childCount == 0) 0 else dp(16)
            leftMargin = sides; rightMargin = sides
        })
    }

    private companion object {
        const val NEGATIVE_SIDES = "negativeSides"
        const val FOLDED_LINES = 4
        const val FOLDED_VALUES = 3
    }
}

internal object HelperSheetContent {
    fun key(state: HelperScreenState, previewing: Boolean, confirming: String?, opened: Set<String>): Any = listOf(
        previewing, confirming, opened.toSet(),
        state.copy(chips = emptyList(), models = emptyList(), selectedModelId = null, effort = HelperEffort.MEDIUM,
            efforts = emptyList(), maxCost = null, attachments = emptyList(), attachmentsAdding = 0, attachmentProblem = null),
        longerShown(state) && attachmentsWaiting(state),
    )

    fun attachmentsWaiting(state: HelperScreenState): Boolean = state.attachments.isNotEmpty() || state.attachmentsAdding > 0

    private fun longerShown(state: HelperScreenState): Boolean = state.turns.any { turn ->
        ((turn.body as? HelperTurnBody.Answer)?.answer?.interruption as? HelperInterruption.OutputLimit)?.longerCost != null
    }
}

internal object V4HelperPick {
    const val PHOTOS = 916
    const val FILES = 917
    private const val MOST_PHOTOS = 10

    fun handles(code: Int) = code == PHOTOS || code == FILES

    fun photos(activity: Activity) {
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MOST_PHOTOS)
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        runCatching { activity.startActivityForResult(intent, PHOTOS) }
    }

    fun files(activity: Activity) {
        runCatching {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true), FILES)
        }
    }

    fun picked(data: Intent) {
        val uris = data.clipData?.let { clip -> (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri } } ?: listOfNotNull(data.data)
        val values = uris.map { it.toString() }.distinct()
        if (values.isNotEmpty()) HelperScreenModel.actions?.addUris(values)
    }
}

internal object V4HelperChoices {
    fun models(activity: Activity, theme: ProductTheme, palette: V4Palette, state: HelperScreenState, includePrevious: Boolean,
        previousOpen: Boolean = false, onPrevious: (() -> Unit)? = null, menuToggle: ((String, HelperRoute, Boolean) -> Unit)? = null,
        unofferedOpen: Boolean = false, onUnoffered: (() -> Unit)? = null,
        choose: (String, HelperRoute) -> Unit): View =
        LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            fun card() = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                background = theme.rounded(palette.surface, 16, stroke = palette.line)
            }
            fun fold(label: String, open: Boolean, toggle: () -> Unit) = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = theme.dp(56)
                setPadding(theme.dp(16), 0, theme.dp(12), 0)
                isClickable = true; isFocusable = true
                background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
                contentDescription = label + ", " + UiText.text(if (open) "펼침" else "접힘")
                setOnClickListener { toggle() }
                addView(TextView(activity).apply {
                    text = label
                    setTextColor(theme.label)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                }, LinearLayout.LayoutParams(0, -2, 1f))
                addView(ProductGlyphView(activity, if (open) "up" else "down", theme.secondary), LinearLayout.LayoutParams(theme.dp(20), theme.dp(20)))
            }
            if (state.models.isEmpty()) {
                addView(sectionLabel(activity, theme, UiText.text("모델")))
                addView(card().apply { addView(row(activity, theme, UiText.text("모델 목록을 받기 전이에요"), null, null, false, null)) })
                return@apply
            }
            val gone = state.selectedModelName
            if (state.selectedModelUnavailable && gone != null) {
                addView(sectionLabel(activity, theme, UiText.text("모델")))
                addView(card().apply { addView(row(activity, theme, gone, null, UiText.text("지금 쓸 수 없어요"), true, palette)) })
                if (includePrevious) addView(TextView(activity).apply {
                    text = UiText.text("고른 모델을 지금 쓸 수 없어요. 다른 모델을 골라 주세요.")
                    setTextColor(theme.secondary)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                    setPadding(theme.dp(4), theme.dp(8), theme.dp(4), 0)
                })
            }
            val checked = state.checkedAccount
            state.accounts.forEach { account ->
                val inUse = { option: HelperModelOption -> option.id == state.selectedModelId && account.route == checked }
                val current = if (includePrevious) account.models.filter { !it.previous || inUse(it) } else state.menuModels(account)
                val previous = if (includePrevious) account.models.filter { it.previous && !inUse(it) } else emptyList()
                if (!includePrevious && current.isEmpty()) return@forEach
                addView(accountLabel(activity, theme, palette, account, menu = menuToggle != null && account.models.isNotEmpty()))
                val list = card()
                if (account.models.isEmpty()) list.addView(row(activity, theme, UiText.text("이 계정으로 물을 수 있는 모델이 없어요"), null, null, false, null))
                val shown = if (previousOpen) current + previous else current
                shown.forEachIndexed { index, option ->
                    if (index > 0) list.addView(divider(activity, theme, palette))
                    val selected = option.id == state.selectedModelId && account.route == checked
                    val detail = if (account.route == HelperRoute.API_KEY) option.costPerQuestion?.let { UiText.format("질문 한 번에 {0}", HelperWords.approxMoney(it)) } else null
                    val ends = option.shutdownAtMillis?.let { HelperWords.shutdown(it, option.successorName) }
                    val usable = account.problem == null
                    val box = menuToggle?.let { toggle ->
                        val hidden = option.id in state.menuHidden[account.route].orEmpty()
                        CheckBox(activity).apply {
                            isChecked = selected || !hidden
                            isEnabled = !selected
                            buttonTintList = ColorStateList.valueOf(theme.accent)
                            minimumWidth = theme.dp(48); minimumHeight = theme.dp(48)
                            contentDescription = UiText.format("{0}, 메뉴에 보이기", option.name)
                            setOnCheckedChangeListener { _, on -> toggle(option.id, account.route, on) }
                        }
                    }
                    list.addView(row(activity, theme, option.name, option.badge?.let { HelperWords.badge(it) to (it == HelperModelOption.Badge.NEW) }, detail,
                        selected, palette, ends, enabled = usable, trailing = box, action = if (usable) { { if (!selected) choose(option.id, account.route) } } else null))
                }
                if (previous.isNotEmpty() && onPrevious != null) {
                    if (shown.isNotEmpty()) list.addView(divider(activity, theme, palette))
                    list.addView(fold(UiText.format("이전 모델 {0}개", previous.size), previousOpen, onPrevious))
                }
                if (includePrevious && account.unoffered.isNotEmpty() && onUnoffered != null) {
                    if (list.childCount > 0) list.addView(divider(activity, theme, palette))
                    list.addView(fold(UiText.format("물을 수 없는 모델 {0}개", account.unoffered.size), unofferedOpen, onUnoffered))
                    if (unofferedOpen) account.unoffered.forEach { model ->
                        list.addView(divider(activity, theme, palette))
                        list.addView(LinearLayout(activity).apply {
                            orientation = LinearLayout.VERTICAL
                            minimumHeight = theme.dp(56)
                            gravity = Gravity.CENTER_VERTICAL
                            setPadding(theme.dp(16), theme.dp(10), theme.dp(16), theme.dp(10))
                            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                            val reason = HelperWords.unofferedReason(model)
                            contentDescription = model.name + ", " + reason
                            addView(TextView(activity).apply {
                                text = model.name
                                setTextColor(theme.secondary)
                                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                            })
                            addView(TextView(activity).apply {
                                text = reason
                                setTextColor(theme.secondary)
                                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                            })
                        })
                    }
                }
                addView(list)
            }
        }

    private fun accountLabel(activity: Activity, theme: ProductTheme, palette: V4Palette, account: HelperAccountModels, menu: Boolean) =
        LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.BOTTOM
            addView(sectionLabel(activity, theme, HelperWords.route(account.route)))
            account.problem?.let { problem ->
                addView(TextView(activity).apply {
                    text = problem
                    setTextColor(palette.warning)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                    setPadding(theme.dp(4), theme.dp(16), theme.dp(4), theme.dp(6))
                })
            }
            addView(View(activity), LinearLayout.LayoutParams(0, 1, 1f))
            if (menu) addView(TextView(activity).apply {
                text = UiText.text("메뉴")
                setTextColor(theme.secondary)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                setPadding(theme.dp(4), theme.dp(16), theme.dp(16), theme.dp(6))
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            })
        }

    fun efforts(activity: Activity, theme: ProductTheme, palette: V4Palette, state: HelperScreenState, explain: Boolean = false,
        choose: (HelperEffort) -> Unit): View =
        LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            fun card() = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(theme.dp(16), theme.dp(12), theme.dp(16), theme.dp(16))
                background = theme.rounded(palette.surface, 16, stroke = palette.line)
            }
            fun note(text: String) = TextView(activity).apply {
                this.text = text
                setTextColor(theme.secondary)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            }
            val source = if (explain) HelperWords.effortSource(state.effortSource) else null
            if (state.efforts.isEmpty()) {
                if (source == null || state.effortSource != HelperEffortSource.NONE) { visibility = View.GONE; return@apply }
                addView(sectionLabel(activity, theme, UiText.text("추론")))
                addView(card().apply { addView(note(source)) })
                return@apply
            }
            addView(sectionLabel(activity, theme, UiText.text("추론")))
            val card = card()
            card.addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(theme.dp(2), 0, theme.dp(2), 0)
                background = InsetDrawable(theme.rounded(palette.tile, 20), 0, theme.dp(4), 0, theme.dp(4))
                contentDescription = UiText.text("추론")
                state.efforts.forEach { option ->
                    val on = option.effort == state.effort
                    addView(TextView(activity).apply {
                        text = HelperWords.effort(option.effort)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                        setTextColor(if (on) palette.onFill else theme.secondary)
                        gravity = Gravity.CENTER
                        maxLines = 1
                        background = if (on) InsetDrawable(theme.rounded(palette.fill, 18), 0, theme.dp(6), 0, theme.dp(6)) else null
                        contentDescription = text.toString() + if (on) ", " + UiText.text("선택됨") else ""
                        isClickable = true; isFocusable = true
                        setOnClickListener { if (!on) choose(option.effort) }
                    }, LinearLayout.LayoutParams(0, theme.dp(48), 1f))
                }
            }, LinearLayout.LayoutParams(-1, -2))
            state.efforts.firstOrNull { it.effort == state.effort }?.costPerQuestion?.takeIf { !state.asksOnPlan }?.let { cost ->
                card.addView(TextView(activity).apply {
                    text = UiText.format("질문 한 번에 {0}", HelperWords.approxMoney(cost))
                    setTextColor(theme.secondary)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                    fontFeatureSettings = "tnum"
                }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            }
            if (source != null && state.effortSource == HelperEffortSource.GUIDE) {
                card.addView(note(source), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            }
            addView(card)
        }

    fun sectionLabel(activity: Activity, theme: ProductTheme, text: String) = TextView(activity).apply {
        this.text = text
        setTextColor(theme.secondary)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        letterSpacing = 0.02f
        setPadding(theme.dp(4), theme.dp(16), theme.dp(4), theme.dp(6))
        isAccessibilityHeading = true
    }

    private fun divider(activity: Activity, theme: ProductTheme, palette: V4Palette) = View(activity).apply {
        setBackgroundColor(palette.line)
        layoutParams = LinearLayout.LayoutParams(-1, 1).apply { marginStart = theme.dp(16); marginEnd = theme.dp(16) }
    }

    private fun row(activity: Activity, theme: ProductTheme, name: String, badge: Pair<String, Boolean>?, detail: String?, selected: Boolean,
        palette: V4Palette?, note: String? = null, enabled: Boolean = true, trailing: View? = null, action: (() -> Unit)? = null) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(if (detail == null) 56 else 64)
        setPadding(theme.dp(16), theme.dp(8), theme.dp(12), theme.dp(8))
        if (action != null) {
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
            setOnClickListener { action() }
        }
        val texts = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(TextView(activity).apply {
                    text = name
                    setTextColor(theme.label)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                })
                if (badge != null && palette != null) addView(TextView(activity).apply {
                    text = badge.first
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                    typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                    setTextColor(if (badge.second) theme.accent else theme.secondary)
                    setPadding(theme.dp(6), theme.dp(2), theme.dp(6), theme.dp(2))
                    background = theme.rounded(if (badge.second) palette.accentSoft else palette.tile, 6)
                }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(8) })
            })
            if (detail != null) addView(TextView(activity).apply {
                text = detail
                setTextColor(theme.secondary)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                fontFeatureSettings = "tnum"
            })
            if (note != null) addView(TextView(activity).apply {
                text = note
                setTextColor(palette?.warning ?: theme.secondary)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            })
        }
        if (!enabled) texts.alpha = .45f
        addView(texts, LinearLayout.LayoutParams(0, -2, 1f))
        if (selected) addView(ProductGlyphView(activity, "check", theme.accent), LinearLayout.LayoutParams(theme.dp(20), theme.dp(20)))
        if (trailing != null) addView(trailing, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(4) })
        contentDescription = listOfNotNull(name, badge?.first, detail, note, if (selected) UiText.text("선택됨") else null).joinToString(", ")
    }
}

internal class V4MaskedPill(private val fill: Int, private val ink: Int, private val radius: Float, private val padding: Float) : ReplacementSpan() {
    private fun pen(base: Paint) = Paint(base).apply { typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL) }

    override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int, fm: Paint.FontMetricsInt?): Int {
        if (fm != null) paint.getFontMetricsInt(fm)
        return Math.ceil((pen(paint).measureText(text, start, end) + padding * 2).toDouble()).toInt()
    }

    override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
        val pen = pen(paint)
        val width = pen.measureText(text, start, end) + padding * 2
        val metrics = pen.fontMetrics
        val inset = padding / 3
        pen.color = fill
        canvas.drawRoundRect(RectF(x, y + metrics.ascent - inset, x + width, y + metrics.descent + inset), radius, radius, pen)
        pen.color = ink
        canvas.drawText(text, start, end, x + padding, y.toFloat(), pen)
    }
}

internal class V4FlowLayout(context: Context, private val gap: Int) : ViewGroup(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        var x = 0; var y = 0; var line = 0; var widest = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == GONE) continue
            child.measure(MeasureSpec.makeMeasureSpec(available, MeasureSpec.AT_MOST), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
            if (x > 0 && x + child.measuredWidth > available) { x = 0; y += line + gap; line = 0 }
            x += child.measuredWidth + gap
            line = maxOf(line, child.measuredHeight)
            widest = maxOf(widest, x - gap)
        }
        setMeasuredDimension(resolveSize(widest + paddingLeft + paddingRight, widthMeasureSpec), y + line + paddingTop + paddingBottom)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val available = r - l - paddingLeft - paddingRight
        val rtl = layoutDirection == LAYOUT_DIRECTION_RTL
        var x = 0; var y = 0; var line = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == GONE) continue
            if (x > 0 && x + child.measuredWidth > available) { x = 0; y += line + gap; line = 0 }
            val left = if (rtl) r - l - paddingRight - x - child.measuredWidth else paddingLeft + x
            child.layout(left, paddingTop + y, left + child.measuredWidth, paddingTop + y + child.measuredHeight)
            x += child.measuredWidth + gap
            line = maxOf(line, child.measuredHeight)
        }
    }
}
