package local.androidrelay.companion.product.v4

import android.app.Activity
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents

internal interface V4DoppHost {
    val opened: MutableSet<String>
    val thumbnails: V4Thumbnails
    fun redraw()
    fun settings(page: String)
    fun showSent(turnId: String)
    fun confirm(proposalId: String)

    fun fold(key: String) {
        if (!opened.add(key)) opened.remove(key)
        redraw()
    }
}

internal class V4DoppTurns(activity: Activity, ui: ProductComponents, private val host: V4DoppHost) : V4DoppParts(activity, ui) {
    private val answers = V4DoppAnswer(activity, ui, host)

    fun view(turn: HelperTurn, state: HelperScreenState): View = stack(20) {
        add(stack(4) {
            add(own(turn.question))
            if (turn.attachments.isNotEmpty()) add(sent(turn.attachments))
        })
        val body = turn.body
        if (body is HelperTurnBody.Working) add(working(body.progress), side = SIDE)
        turn.run?.takeIf { !it.isEmpty || it.canUndo || it.undo != null }?.let { add(run(turn.id, it, body is HelperTurnBody.Working), side = SIDE) }
        when (body) {
            is HelperTurnBody.Working -> Unit
            is HelperTurnBody.Answer -> add(answers.view(turn.id, body.answer), side = SIDE)
            is HelperTurnBody.Failed -> {
                val notice = if (state.turnAtPlanLimit?.id == turn.id) words(HelperWords.failure(body.failure, twentyFour).first)
                    else failed(turn.id, body.failure)
                add(notice, side = SIDE)
            }
        }
    }

    private fun own(question: String) = row {
        gravity = Gravity.END
        contentDescription = UiText.format("질문: {0}", question)
        addView(ui.ownWords(question).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO },
            LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(32) })
    }

    private fun sent(items: List<HelperAttachmentItem>) = row {
        gravity = Gravity.END
        addView(V4FlowLayout(activity, dp(8)).apply {
            items.forEach { item ->
                addView(row {
                    minimumHeight = dp(28)
                    contentDescription = UiText.format("함께 보낸 것: {0}", item.name)
                    addView(host.thumbnails.view(item, 24), LinearLayout.LayoutParams(dp(24), dp(24)))
                    addView(ui.caption(item.name).apply {
                        maxWidth = dp(140)
                        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                })
            }
        }, LinearLayout.LayoutParams(-2, -2))
    }

    private fun working(progress: HelperProgress): View = stack(10) {
        progress.steps.forEach { step ->
            val done = step.state == HelperStep.State.DONE
            add(marked(when (step.state) {
                HelperStep.State.RUNNING -> spinner()
                HelperStep.State.DONE -> glyph("check", theme.secondary)
                HelperStep.State.FAILED -> glyph("alert", theme.warning)
            }, small(HelperWords.step(step), if (done) theme.secondary else theme.label)))
        }
        add(ui.caption(when (progress.route) {
            HelperNextRoute.CHATGPT_PLAN -> UiText.text("ChatGPT 플랜으로 묻는 중")
            HelperNextRoute.MAC -> UiText.text("Mac을 통해 묻는 중")
            HelperNextRoute.API_KEY -> UiText.format("지금까지 {0}", HelperWords.money(progress.spentSoFar))
        }).numbers())
    }

    private fun run(turnId: String, run: HelperRunView, working: Boolean): View = stack(8) {
        if (run.steps.isNotEmpty()) {
            val key = "run:$turnId"
            val open = working || key in host.opened
            if (!working) add(disclosure(UiText.format("한 일 {0}개", run.steps.size), open) { host.fold(key) }, start = true)
            if (open) add(stack(12) { run.steps.forEach { add(step(turnId, it)) } })
        }
        if (run.judgeReviewing) add(marked(spinner(), stack(2) {
            add(small(UiText.text("판정 모델이 이 명령을 살펴보고 있어요"), theme.label))
            add(ui.caption(UiText.text("시간 안에 끝나지 않거나 판정 모델에 문제가 생기면 자동으로 실행하지 않고 나에게 물어요.")))
        }, end = ui.link(UiText.text("중단")) { actions?.stop() }))
        run.pause?.let { pause ->
            add(row {
                addView(words(UiText.text("여기까지 작업한 뒤 잠시 멈췄어요")), LinearLayout.LayoutParams(0, -2, 1f))
                addView(ui.smallButton(UiText.text("계속하기")) { actions?.continueRun(pause.id) }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            })
        }
        if (run.state == HelperRunView.State.CLOSED) HelperAuthorityWords.endNote(run.endReason)?.let { add(small(it)) }
        if (run.undoHere && (run.canUndo || run.undo != null)) undo(turnId, run)
    }

    private fun LinearLayout.undo(turnId: String, run: HelperRunView) {
        val undo = run.undo
        when {
            undo == HelperUndoState.Working -> add(marked(spinner(), small(UiText.text("되돌리는 중"))))
            undo != null -> HelperAuthorityWords.undoResult(undo)?.let {
                add(if (HelperAuthorityWords.undoFailed(undo)) warningLine(it) else small(it))
            }
            else -> add(ui.smallButton(UiText.text("이 질문에서 바꾼 설정 되돌리기")) { actions?.undoQuestion(turnId) }, start = true)
        }
        if (run.ranCommands) add(ui.caption(UiText.text("셸 명령으로 바뀐 것은 되돌리지 않아요.")))
    }

    private fun step(turnId: String, step: HelperRunStepRow): View = stack(4) {
        add(marked(when (step.state) {
            HelperRunStepRow.State.RUNNING, HelperRunStepRow.State.CLEANING -> spinner()
            HelperRunStepRow.State.FINISHED -> glyph("check", theme.secondary)
            HelperRunStepRow.State.FAILED, HelperRunStepRow.State.UNKNOWN -> glyph("alert", theme.warning)
            HelperRunStepRow.State.TIMED_OUT -> glyph("alert", theme.secondary)
            HelperRunStepRow.State.PREPARED -> glyph("info", theme.secondary)
            else -> glyph("stop", theme.secondary)
        }, stack(2) {
            add(small(step.title, theme.label))
            add(ui.caption(listOfNotNull(HelperAuthorityWords.state(step.state), step.commandKind?.let(HelperAuthorityWords::kind),
                step.approver?.let(HelperAuthorityWords::approver)).joinToString(", ")))
        }))
        if (step.state == HelperRunStepRow.State.TIMED_OUT) add(ui.caption(HelperAuthorityWords.timedOut()))
        step.judge?.let { note ->
            val key = "judge:$turnId:${step.id}"
            add(disclosure(UiText.text("판정 모델의 의견"), key in host.opened) { host.fold(key) }, start = true, top = 0)
            if (key in host.opened) add(box(2) {
                add(small(HelperAuthorityWords.risk(note.risk)))
                judgeNote(note) { view, name -> add(view, top = if (name) 10 else 2) }
            })
        }
    }

    private fun failed(turnId: String, failure: HelperFailure): View {
        if (failure == HelperFailure.PlanUsageLimit) return planLimit(HelperScreenModel.state.settings.keySaved, host::settings) {
            actions?.retryPlan()
            actions?.retry(turnId)
        }
        val (line, action) = HelperWords.failure(failure, twentyFour)
        return stack(12) {
            add(words(line, color = if (failure == HelperFailure.Stopped) theme.secondary else theme.label))
            if (action != null) add(ui.enabled(ui.smallButton(action) { act(turnId, failure) },
                action != UiText.text("다시 시도") || HelperScreenModel.state.run { !working && !attachmentsHoldSending }), start = true)
        }
    }

    private fun act(turnId: String, failure: HelperFailure) {
        when (failure) {
            HelperFailure.KeyRejected, HelperFailure.KeyUnreadable, HelperFailure.Forbidden, HelperFailure.PlanNotEligible -> host.settings(V4HelperPages.KEY)
            HelperFailure.CreditExhausted -> actions?.openProvider(HelperProviderPage.BILLING)
            HelperFailure.ProviderLimit -> actions?.openProvider(HelperProviderPage.LIMITS)
            is HelperFailure.PerQuestionCap, is HelperFailure.PerQuestionCapReached, is HelperFailure.MonthRemaining, HelperFailure.InputTooLarge,
            HelperFailure.CredentialRequired -> host.settings(V4HelperPages.MAIN)
            HelperFailure.PriceUnknown, HelperFailure.ModelUnavailable, HelperFailure.UnsupportedEffort -> host.settings(V4HelperPages.MODELS)
            HelperFailure.PlanUsageLimit -> actions?.openProvider(HelperProviderPage.CHATGPT_USAGE)
            HelperFailure.PlanSignInRequired, HelperFailure.PlanScopeMissing, HelperFailure.PlanAuthorizationInvalid -> actions?.signInWithChatGPT()
            HelperFailure.Offline, is HelperFailure.RateLimited, HelperFailure.ProviderError, HelperFailure.Deadline,
            HelperFailure.InvalidAnswer, HelperFailure.ReplyUnreadable, HelperFailure.AppProblem, HelperFailure.AnswerTooLarge,
            HelperFailure.MacRouteUnavailable, HelperFailure.MacRouteLost, is HelperFailure.Other -> actions?.retry(turnId)
            HelperFailure.Redirected, HelperFailure.RequestInvalid, HelperFailure.Busy, HelperFailure.StoreProblem,
            HelperFailure.Stopped -> {}
        }
    }

    private companion object { const val SIDE = 8 }
}
