package local.androidrelay.companion.product.v4

import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductChoice
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductPlace
import local.androidrelay.companion.product.ProductToggleGeometry
import local.androidrelay.companion.product.ProductType

internal object V4HelperChoices {
    fun mode(ui: ProductComponents, current: HelperApplyChoice) = HelperApplyChoice.entries.let { modes ->
        ui.choices(UiText.text("적용 방식"), modes.map { ProductChoice(HelperWords.applyMode(it), HelperAuthorityWords.modeDetail(it)) },
            modes.indexOf(current), foot = listOf(HelperAuthorityWords.scopeNote())) {
            if (modes[it] != current) HelperScreenModel.actions?.setApplyMode(modes[it])
        }
    }

    fun models(ui: ProductComponents, state: HelperScreenState, includePrevious: Boolean,
        previousOpen: Boolean = false, onPrevious: (() -> Unit)? = null, menuToggle: ((String, HelperRoute, Boolean) -> Unit)? = null,
        unofferedOpen: Boolean = false, onUnoffered: (() -> Unit)? = null,
        choose: (String, HelperRoute) -> Unit): View =
        ui.column().apply {
            val sheet = !includePrevious
            if (sheet) ui.toEdges(this)
            state.modelProblem?.let { addView(ui.body(it, ui.theme.warning)) }
            if (state.models.isEmpty()) {
                addView(caption(ui, sheet, childCount == 0, UiText.text("모델")))
                addView(rows(ui, sheet, ui.row(UiText.text("아직 모델 목록을 불러오지 않았어요"), "")))
                return@apply
            }
            val gone = state.selectedModelName
            if (state.selectedModelUnavailable && gone != null) {
                addView(caption(ui, sheet, childCount == 0, UiText.text("모델")))
                addView(rows(ui, sheet, row(ui, gone, null, UiText.text("지금 쓸 수 없어요"), true)))
                if (includePrevious) addView(ui.note(UiText.text("고른 모델을 지금 쓸 수 없어요. 다른 모델을 골라 주세요.")))
            }
            val checked = state.checkedAccount
            state.accounts.forEach { account ->
                val inUse = { option: HelperModelOption -> option.id == state.selectedModelId && account.route == checked }
                val current = if (includePrevious) account.models.filter { !it.previous || inUse(it) } else state.menuModels(account)
                val previous = if (includePrevious) account.models.filter { it.previous && !inUse(it) } else emptyList()
                if (!includePrevious && current.isEmpty()) return@forEach
                val menu = menuToggle != null && account.models.isNotEmpty()
                val heading = caption(ui, sheet, childCount == 0, HelperWords.route(account.route))
                if (!menu) addView(heading) else addView(LinearLayout(context).apply {
                    gravity = Gravity.CENTER_VERTICAL
                    layoutParams = heading.layoutParams
                    addView(heading, LinearLayout.LayoutParams(0, -2, 1f))
                    val width = ProductPlace.PANEL.end * 2 + ProductToggleGeometry.TRACK_WIDTH
                    addView(ui.caption(UiText.text("모델 목록에 보이기")).apply {
                        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                        gravity = Gravity.CENTER
                        setPadding(0, heading.paddingTop, 0, heading.paddingBottom)
                    }, LinearLayout.LayoutParams(ui.theme.dp(width), -2))
                })
                account.problem?.let { problem ->
                    addView(ui.caption(problem).apply { setTextColor(ui.theme.warning) })
                    addView(ui.space(8))
                }
                val list = rows(ui, sheet)
                if (account.models.isEmpty()) list.addView(ui.row(UiText.text("이 계정으로 쓸 수 있는 모델이 없어요"), ""))
                val shown = if (previousOpen) current + previous else current
                shown.forEach { option ->
                    val selected = inUse(option)
                    val detail = if (account.route == HelperRoute.API_KEY) option.costPerQuestion?.let { UiText.format("질문 한 번에 {0}", HelperWords.approxMoney(it)) } else null
                    val ends = option.shutdownAtMillis?.let { HelperWords.shutdown(it, option.successorName) }
                    val usable = account.problem == null
                    val box = menuToggle?.takeIf { !selected && !option.previous }?.let { toggle ->
                        val hidden = option.id in state.menuHidden[account.route].orEmpty()
                        ui.toggle(!hidden, UiText.format("{0}, 모델 목록에 보이기", option.name)) { on ->
                            toggle(option.id, account.route, on)
                        }
                    }
                    list.addView(row(ui, option.name, option.badge?.let { HelperWords.badge(it) to (it == HelperModelOption.Badge.NEW) }, detail,
                        selected, ends, enabled = usable, trailing = box, action = if (usable) { { if (!selected) choose(option.id, account.route) } } else null))
                }
                if (previous.isNotEmpty() && onPrevious != null) {
                    list.addView(ui.foldRow(UiText.format("이전 모델 {0}개", previous.size), previousOpen, action = onPrevious))
                }
                if (includePrevious && account.unoffered.isNotEmpty() && onUnoffered != null) {
                    list.addView(ui.foldRow(UiText.format("쓸 수 없는 모델 {0}개", account.unoffered.size), unofferedOpen, action = onUnoffered))
                    if (unofferedOpen) account.unoffered.forEach { model ->
                        list.addView(ui.enabled(ui.row(model.name, HelperWords.unofferedReason(model)), false))
                    }
                }
                addView(list)
            }
        }

    fun efforts(ui: ProductComponents, state: HelperScreenState, explain: Boolean = false, choose: (HelperEffort) -> Unit): View =
        ui.column().apply {
            val source = if (explain) HelperWords.effortSource(state.effortSource) else null
            if (!explain) ui.toEdges(this)
            if (state.efforts.isEmpty()) {
                if (source == null || state.effortSource != HelperEffortSource.NONE) { visibility = View.GONE; return@apply }
                addView(caption(ui, !explain, false, UiText.text("추론")))
                addView(ui.card().apply { addView(ui.caption(source)) })
                return@apply
            }
            addView(caption(ui, !explain, false, UiText.text("추론")))
            val card = if (explain) ui.card() else ui.column()
            card.addView(ui.segments(state.efforts.map { HelperWords.effort(it.effort).replace(' ', '\u00a0') },
                state.efforts.indexOfFirst { it.effort == state.effort }, UiText.text("추론")) { choose(state.efforts[it].effort) })
            state.efforts.firstOrNull { it.effort == state.effort }?.costPerQuestion?.takeIf { state.paysWith == HelperRoute.API_KEY }?.let { cost ->
                card.addView(ui.note(UiText.format("질문 한 번에 {0}", HelperWords.approxMoney(cost))).apply {
                    fontFeatureSettings = "tnum"
                    setPadding(0, paddingTop, 0, 0)
                })
            }
            if (source != null && state.effortSource == HelperEffortSource.GUIDE) card.addView(ui.note(source))
            addView(card)
        }

    private fun caption(ui: ProductComponents, sheet: Boolean, first: Boolean, title: String) = ui.sectionCaption(title).apply {
        if (sheet) setPadding(0, paddingTop, 0, paddingBottom) else if (first) setPadding(paddingLeft, 0, paddingRight, paddingBottom)
    }

    private fun rows(ui: ProductComponents, sheet: Boolean, vararg rows: View) = if (sheet) ui.sheetRows(*rows) else ui.panel(*rows)

    private fun row(ui: ProductComponents, name: String, badge: Pair<String, Boolean>?, detail: String?, selected: Boolean,
        note: String? = null, enabled: Boolean = true, trailing: View? = null, action: (() -> Unit)? = null) =
        ui.row(name, detail.orEmpty(), trailing, mark = if (selected) ProductMark.CHOSEN else ProductMark.NONE, action = action).apply {
            val theme = ui.theme
            if (badge != null) title.text = android.text.SpannableStringBuilder(name).append("  ").append(badge.first).apply {
                val start = name.length + 2
                setSpan(android.text.style.ForegroundColorSpan(if (badge.second) theme.link else theme.secondary), start, length,
                    android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                setSpan(android.text.style.RelativeSizeSpan(ProductType.CAPTION / ProductType.BODY), start, length,
                    android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            if (selected) title.setTextColor(theme.link)
            if (!enabled) title.setTextColor(theme.secondary)
            this.detail.fontFeatureSettings = "tnum"
            if (note != null) (title.parent as LinearLayout).addView(ui.caption(note).apply {
                setTextColor(theme.warning)
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(3) })
            isSelected = selected
            contentDescription = listOfNotNull(name, badge?.first, this.detail.text.takeIf { it.isNotEmpty() }, note, if (selected) UiText.text("선택됨") else null).joinToString(", ")
        }
}
