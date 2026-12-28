package local.androidrelay.companion.product.v4

import android.app.Activity
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductType

internal class V4DoppAnswer(activity: Activity, ui: ProductComponents, private val host: V4DoppHost) : V4DoppParts(activity, ui) {
    fun view(turnId: String, answer: HelperAnswer): View = stack(20) {
        answer.scopeNote?.let { add(small(it)) }
        add(stack(6) {
            add(words(HelperWords.verdict(answer.verdict), strong = true))
            add(words(answer.summary).selectable())
        })
        if (answer.causes.isNotEmpty()) add(group(UiText.text(if (answer.causes.size == 1) "원인" else "원인 후보")) {
            answer.causes.forEach { add(cause(it, answer.causes.size > 1)) }
        })
        if (answer.userSteps.isNotEmpty()) add(group(UiText.text("직접 할 일")) {
            answer.userSteps.forEachIndexed { index, step ->
                add(words(if (answer.userSteps.size > 1) "${index + 1}. ${step.text}" else step.text).selectable())
                step.systemPage?.let { page -> add(ui.smallButton(HelperWords.systemPage(page)) { actions?.openSystemPage(page) }, start = true) }
            }
        })
        answer.logDigest?.let { digest -> add(group(UiText.text("정리한 기록")) { add(box { add(small(digest, theme.label).selectable()) }) }) }
        answer.interruption?.let { stop -> HelperWords.interruption(stop)?.let { add(interruption(turnId, stop, it)) } }
        val changed = answer.proposals.filter { it.state is HelperProposalItem.State.AutoApplied }
        val waiting = answer.proposals.filter { it.state !is HelperProposalItem.State.AutoApplied }
        if (changed.isNotEmpty()) add(group(UiText.text("바꾼 것")) { changed.forEach { add(proposal(it)) } })
        if (waiting.isNotEmpty()) add(group(UiText.text("제안")) { waiting.forEach { add(proposal(it)) } })
        answer.askBack?.let { add(words(it).selectable()) }
        if (answer.knownCases.isNotEmpty()) add(group(UiText.text("비슷한 사례")) { add(ui.linesInside(*answer.knownCases.map(::knownCase).toTypedArray()), side = -8) })
        if (answer.webSources.isNotEmpty()) add(group(UiText.text("찾아본 곳")) { add(ui.linesInside(*answer.webSources.map(::webLink).toTypedArray()), side = -8) })
        add(footer(turnId, answer))
    }

    private fun footer(turnId: String, answer: HelperAnswer) = stack(4) {
        answer.effortFallback?.let { add(ui.caption(HelperWords.effortFallback(it))) }
        answer.fallback?.let { add(ui.caption(HelperWords.fallback(it))) }
        add(V4FlowLayout(activity, dp(4)).apply {
            addView(ui.caption(HelperWords.answerFooter(answer)).numbers())
            if (answer.sentKept) addView(ui.link(UiText.text("보낸 내용")) { host.showSent(turnId) })
        })
    }

    private fun cause(cause: HelperCause, showLikelihood: Boolean): View = stack(0) {
        add(words(if (showLikelihood) ui.noted(cause.title, HelperWords.likelihood(cause.likelihood)) else cause.title))
        if (cause.evidence.isEmpty()) return@stack
        val key = "cause:" + cause.id
        add(disclosure(UiText.format("근거 {0}줄", cause.evidence.size), key in host.opened) { host.fold(key) }, start = true)
        if (key in host.opened) add(evidence(cause.evidence))
    }

    private fun interruption(turnId: String, interruption: HelperInterruption, line: String): View = stack(4) {
        add(small(line))
        val longer = (interruption as? HelperInterruption.OutputLimit)?.longerCost ?: return@stack
        val held = HelperChatContent.attachmentsWaiting(HelperScreenModel.state)
        add(V4FlowLayout(activity, dp(8)).apply {
            addView(ui.enabled(ui.smallButton(UiText.text("더 길게 다시 묻기")) { actions?.retryLonger(turnId) }, !held))
            addView(ui.caption(HelperWords.approxMoney(longer)).numbers())
        })
        if (held) add(ui.caption(UiText.text("넣어 둔 사진과 파일을 보내거나 빼면 쓸 수 있어요")))
    }

    private fun knownCase(case: HelperKnownCase): View = ui.row(case.title, mark = ProductMark.NONE,
        action = if (case.sections.isEmpty()) null else ({ showCase(case) })).apply {
        contentDescription = HelperWords.caseDescription(case)
        if (case.sections.isNotEmpty()) title.setTextColor(theme.link)
    }

    private fun webLink(link: HelperWebLink): View = ui.row(link.title, link.host.takeIf { it != link.title }.orEmpty(), mark = ProductMark.OUTSIDE,
        action = { actions?.openWebPage(link.url) }).apply { contentDescription = HelperWords.webLinkDescription(link) }

    private fun showCase(case: HelperKnownCase) {
        ui.sheet(case.title, content = stack(16) {
            case.sections.forEach { section ->
                add(group(HelperWords.casePart(section.part), gap = 4) { section.lines.forEach { add(words(it).selectable()) } })
            }
        })
    }

    private fun proposal(proposal: HelperProposalItem): View = box(4) {
        when (val state = proposal.state) {
            is HelperProposalItem.State.Applied -> applied(proposal, state.result)
            is HelperProposalItem.State.AutoApplied -> applied(proposal, state.result)
            is HelperProposalItem.State.Undone -> {
                add(words(proposal.title))
                add(ui.caption(UiText.format("{0}, 되돌렸어요", HelperWords.time(state.atMillis, twentyFour))).numbers())
            }
            else -> ready(proposal, state)
        }
    }

    private fun LinearLayout.ready(proposal: HelperProposalItem, state: HelperProposalItem.State) {
        add(words(if (proposal.device == HelperDevice.MAC) ui.noted(proposal.title, HelperWords.device(HelperDevice.MAC)) else proposal.title))
        add(small(proposal.impact))
        when (state) {
            is HelperProposalItem.State.Failed -> add(warningLine(HelperWords.applyProblem(state.problem, proposal.device, proposal.action)), top = 8)
            is HelperProposalItem.State.NotAllowed -> {
                add(small(HelperWords.applyProblem(state.problem, proposal.device, proposal.action)), top = 8)
                return
            }
            is HelperProposalItem.State.Applying -> {
                add(marked(spinner(), small(UiText.text("적용 중"))), top = 14)
                return
            }
            else -> Unit
        }
        add(ui.smallButton(UiText.text("적용")) { host.confirm(proposal.id) }.apply {
            contentDescription = UiText.format("{0} 적용", proposal.title)
        }, top = 8, start = true)
    }

    private fun LinearLayout.applied(proposal: HelperProposalItem, result: HelperAppliedResult) {
        add(words(result.title))
        val time = HelperWords.time(result.atMillis, twentyFour)
        add(ui.caption(result.detail?.let { "$time, $it" } ?: time).numbers())
        result.verification?.let { add(verification(it), top = 8) }
        if (result.undo == HelperOperationUndo.Working) {
            add(marked(spinner(), small(UiText.text("되돌리는 중"))), top = 14)
            return
        }
        result.undo?.failure?.let { add(warningLine(it), top = 8) }
        if (result.canUndo) add(ui.smallButton(UiText.text(if (result.undo == null) "되돌리기" else "되돌리기 다시 시도")) { actions?.undo(result.operationId) }.apply {
            contentDescription = UiText.format("{0}, {1}", proposal.title, HelperWords.inSentence(text.toString()))
        }, top = 8, start = true)
    }

    private fun verification(value: HelperVerification): View = when (value) {
        HelperVerification.CHECKING -> marked(spinner(), small(UiText.text("되는지 확인하는 중")))
        HelperVerification.RESOLVED -> marked(glyph("check", theme.link), small(UiText.text("해결됐어요"), theme.link))
        HelperVerification.NOT_YET -> row {
            addView(small(UiText.text("아직 안 돼요"), theme.label), LinearLayout.LayoutParams(0, -2, 1f))
            addView(ui.smallButton(UiText.text("다시 묻기")) { actions?.ask(UiText.text("바꿨는데 아직 안 돼요"), HelperPurpose.FREE) }
                .also { ui.enabled(it, HelperScreenModel.state.run { !working && !attachmentsHoldSending }) })
        }
    }.apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
}

internal class V4DoppPreview(activity: Activity, ui: ProductComponents, private val host: V4DoppHost) : V4DoppParts(activity, ui) {
    fun view(state: HelperScreenState): View {
        if (state.previewLoading) return marked(spinner(), small(UiText.text("보낼 내용을 모으는 중")))
        val preview = state.preview ?: return warningLine(HelperWords.failure(HelperFailure.RequestInvalid).first)
        return stack(20) {
            val tokens = HelperWords.tokens(preview.estimatedTokens)
            add(stack(4) {
                add(small(if (preview.sent || state.settings.nextRoute != HelperNextRoute.API_KEY) tokens else UiText.format("{0}, 최대 {1}", tokens, HelperWords.money(preview.maxCost))).numbers())
                HelperWords.masked(preview.masked)?.let { add(small(it)) }
            })
            preview.sections.forEach { section -> add(group(section.title) { fill(section) }) }
        }
    }

    private fun LinearLayout.fill(section: HelperPreviewSection) {
        when (val body = section.body) {
            is HelperPreviewSection.Body.Text -> add(small(masked(body.text), theme.label))
            is HelperPreviewSection.Body.Lines -> {
                val key = "lines:" + section.id
                val shown = if (key in host.opened) body.lines else body.lines.take(FOLDED_LINES)
                add(evidence(shown))
                more("{0}줄 더 보기", body.lines.size, FOLDED_LINES, key)
            }
            is HelperPreviewSection.Body.Values -> {
                val key = "values:" + section.id
                val shown = if (key in host.opened) body.values else body.values.take(FOLDED_VALUES)
                shown.forEach { value ->
                    add(LinearLayout(activity).apply {
                        addView(small(value.name, theme.label), LinearLayout.LayoutParams(0, -2, 1f))
                        addView(small(masked(value.value)).apply { maxWidth = dp(192); gravity = Gravity.END }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(16) })
                    })
                }
                more("{0}개 더 보기", body.values.size, FOLDED_VALUES, key)
            }
            is HelperPreviewSection.Body.Attachments -> body.items.forEach { add(attachment(it)) }
        }
    }

    private fun LinearLayout.more(label: String, total: Int, folded: Int, key: String) {
        val open = key in host.opened
        if (total > folded) add(disclosure(if (open) UiText.text("접기") else UiText.format(label, total - folded), open) { host.fold(key) }, top = 0, start = true)
    }

    private fun attachment(item: HelperAttachmentItem): View = LinearLayout(activity).apply {
        addView(host.thumbnails.view(item, 48), LinearLayout.LayoutParams(dp(48), dp(48)))
        addView(stack(4) {
            add(words(item.name))
            add(ui.caption(listOfNotNull(HelperEngineWords.attachmentKind(item.kind), HelperEngineWords.pixels(item),
                HelperEngineWords.attachmentSizes(item)).joinToString(", ")).numbers())
            if (item.kind == HelperAttachmentItem.Kind.IMAGE && maxOf(item.pixelWidth ?: 0, item.pixelHeight ?: 0) > 2048)
                add(ui.caption(UiText.text("긴 변 2,048 px로 줄여서 보내요")))
            add(ui.caption(HelperEngineWords.attachmentMasking(item)))
            item.excerpt?.takeIf { it.isNotEmpty() }?.let { excerpt ->
                add(box { add(words(masked(HelperMaskedText.parse(excerpt)), ProductType.CAPTION).apply { typeface = android.graphics.Typeface.MONOSPACE }) }, top = 8)
            }
            item.blocked?.let { add(warningLine(it.reason)) }
        }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
    }

    private companion object {
        const val FOLDED_LINES = 4
        const val FOLDED_VALUES = 3
    }
}
