package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductType
import local.androidrelay.companion.product.place
import local.androidrelay.companion.product.startAt

internal interface V4Chat {
    val page: ProductPage
    val place: Int
    fun save(): Bundle
    fun leave()
    fun back(): Boolean
}

internal class V4DoppPage(
    activity: Activity,
    ui: ProductComponents,
    private val openSettings: (String) -> Unit,
    private val go: (String) -> Unit,
    start: Int,
    saved: Bundle?,
    back: () -> Unit,
) : V4DoppParts(activity, ui), V4DoppHost, V4Chat {
    override val opened: MutableSet<String> = HashSet(saved?.getStringArrayList("opened").orEmpty())
    override val thumbnails = V4Thumbnails(activity, ui)
    private val turns = V4DoppTurns(activity, ui, this)
    private val preview = V4DoppPreview(activity, ui, this)
    private val composer = V4DoppComposer(activity, ui, this) { typed ->
        actions?.preparePreview(typed)
        include()
    }
    private val fresh = ui.iconButton("edit", UiText.text("새 대화")) { V4DoppDialogs(activity, ui).endChat(fresh = true) }
    private val gear = ui.iconButton("settings", UiText.text("Dopp 설정")) { settings(V4HelperPages.MAIN) }
    override val page = ui.page(TITLE, listOf(fresh, gear), headed = false, back = back)
    private val content = ui.column()
    private var previewing = saved?.getBoolean("previewing") == true && HelperScreenModel.state.let { it.preview != null || it.previewLoading }
    private var confirming: String? = null
    private var asked: Dialog? = null
    private var placing = true
    private var drawnTurns = -1
    private var drawnContent: Any? = null
    private val stop: () -> Unit

    override val place: Int get() = page.scroll.place

    init {
        page.body.addView(content, LinearLayout.LayoutParams(-1, -2))
        page.addView(composer.view, LinearLayout.LayoutParams(-1, -2))
        draw(HelperScreenModel.state)
        stop = HelperScreenModel.observe(::draw)
        page.scroll.startAt(if (HelperScreenModel.state.turns.isEmpty()) start.coerceAtLeast(0) else start) { placing = false }
        saved?.getString("confirming")?.let { id -> page.post { confirm(id) } }
    }

    override fun save() = Bundle().apply {
        putStringArrayList("opened", ArrayList(opened))
        putString("confirming", confirming)
        putBoolean("previewing", previewing)
    }

    override fun leave() {
        stop()
        if (previewing && !activity.isChangingConfigurations) actions?.closePreview()
        composer.dismiss()
        asked?.dismiss()
    }

    override fun back(): Boolean {
        if (!previewing) return false
        previewing = false
        actions?.closePreview()
        redraw()
        return true
    }

    override fun redraw() = draw(HelperScreenModel.state)
    override fun settings(page: String) = openSettings(page)

    override fun showSent(turnId: String) {
        actions?.showSentPreview(turnId)
        include()
    }

    private fun include() {
        previewing = true
        opened.removeAll { it.startsWith("lines:") || it.startsWith("values:") }
        redraw()
        page.scroll.scrollTo(0, 0)
    }

    private fun draw(state: HelperScreenState) {
        val atEnd = !page.scroll.canScrollVertically(1)
        val newTurn = state.turns.size != drawnTurns
        drawnTurns = state.turns.size
        page.title = if (previewing) UiText.text(if (state.preview?.sent == true) "보낸 내용" else "보낼 내용") else TITLE
        fresh.visibility = if (previewing || !state.canStartConversation) View.GONE else View.VISIBLE
        gear.visibility = if (previewing) View.GONE else View.VISIBLE
        val shown = HelperChatContent.key(state, previewing, opened)
        if (shown != drawnContent) {
            drawnContent = shown
            content.removeAllViews()
            if (previewing) content.addView(preview.view(state), spaced(8, 8)) else talk(state)
        }
        composer.draw(state, !previewing)
        thumbnails.keep(HelperChatContent.pictures(state))
        if (confirming != null && proposal(state, confirming)?.let(::waits) != true) asked?.dismiss()
        if (!placing && !previewing && state.turns.isNotEmpty() && (atEnd || newTurn)) page.scroll.post { page.scroll.smoothScrollTo(0, page.body.height) }
    }

    private fun talk(state: HelperScreenState) {
        if (state.turns.isEmpty()) {
            content.addView(ui.text(UiText.text("무엇이 안 되나요?"), ProductType.PAGE, strong = true).apply {
                setPadding(dp(8), dp(22), dp(8), dp(20))
                isAccessibilityHeading = true
            })
            content.addView(ui.panel(*HelperPurpose.quick.map { starter(it, state.block == null && !state.attachmentsHoldSending) }.toTypedArray()))
        }
        content.addView(V4Following(activity, ::today, ::links), spaced(0, if (state.turns.isEmpty()) 12 else 0))
        state.turns.forEach { content.addView(turns.view(it, state), spaced(0, 24)) }
    }

    private fun starter(purpose: HelperPurpose, ready: Boolean): View {
        val title = HelperWords.quickTitle(purpose)
        return ui.enabled(ui.row(title, HelperWords.quickDetail(purpose), mark = ProductMark.NONE, action = {
            actions?.ask(title, purpose)
        }), ready)
    }

    private fun today(): Int? = DoppReminders.book(activity).takeIf { it.enabled }?.let { book ->
        val now = System.currentTimeMillis()
        book.visible.count { DoppReminderRules.today(it.due, now) }
    }

    private fun links(holder: LinearLayout) = holder.addView(ui.panel().apply {
        addView(ui.row(UiText.text("Mac 대화 이어가기"), action = { go(V4Destinations.MAC_CHAT) }))
        today()?.let { count -> addView(ui.row(UiText.text("오늘"), value = UiText.format("{0}개", count), action = { go(V4Destinations.TODAY) })) }
    })

    override fun confirm(proposalId: String) {
        val change = proposal(HelperScreenModel.state, proposalId)?.takeIf(::waits)?.change ?: return
        confirming = proposalId
        asked = ui.sheet(change.question, content = stack(10) {
            add(fact(UiText.text("지금"), small(change.current, theme.label)))
            add(fact(UiText.text("바꾼 뒤"), small(change.next, theme.label)))
            add(fact(UiText.text("영향"), small(change.impact, theme.label)))
        }, actions = listOf(
            ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(change.actionTitle, ProductDialogAction.Role.PRIMARY) { actions?.apply(proposalId) },
        ), onDismiss = {
            asked = null
            confirming = null
        })
    }

    private fun proposal(state: HelperScreenState, id: String?) =
        state.turns.firstNotNullOfOrNull { turn -> (turn.body as? HelperTurnBody.Answer)?.answer?.proposals?.firstOrNull { it.id == id } }

    private fun waits(proposal: HelperProposalItem) =
        proposal.state == HelperProposalItem.State.Ready || proposal.state is HelperProposalItem.State.Failed

    private fun spaced(side: Int, top: Int) = LinearLayout.LayoutParams(-1, -2).apply {
        topMargin = dp(top)
        marginStart = dp(side)
        marginEnd = dp(side)
    }

    private companion object { const val TITLE = "Dopp" }
}

internal object HelperChatContent {
    fun key(state: HelperScreenState, previewing: Boolean, opened: Set<String>): Any = listOf(
        previewing, opened.toSet(),
        state.copy(chips = emptyList(), models = emptyList(), selectedModelId = null, effort = HelperEffort.MEDIUM,
            efforts = emptyList(), maxCost = null, attachments = emptyList(), attachmentsAdding = 0, attachmentProblems = emptyList()),
        state.attachmentsHoldSending,
        longerShown(state) && attachmentsWaiting(state),
    )

    fun attachmentsWaiting(state: HelperScreenState): Boolean = state.attachments.isNotEmpty() || state.attachmentsHoldSending

    fun pictures(state: HelperScreenState): Set<String> = (state.attachments + state.turns.flatMap { it.attachments } + state.preview?.sections.orEmpty()
        .flatMap { (it.body as? HelperPreviewSection.Body.Attachments)?.items.orEmpty() }).map { it.id }.toSet()

    private fun longerShown(state: HelperScreenState): Boolean = state.turns.any { turn ->
        ((turn.body as? HelperTurnBody.Answer)?.answer?.interruption as? HelperInterruption.OutputLimit)?.longerCost != null
    }
}
