package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductGlyphView
import local.androidrelay.companion.product.ProductText

import android.app.Activity
import android.app.Dialog
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.text.InputType
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import java.math.BigDecimal

internal class V4HelperPages(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val palette: V4Palette,
    private val label: (String) -> View,
    private val group: (List<View>) -> View,
    private val open: (String) -> Unit,
    private val snack: (String) -> Unit,
) {
    private val theme = ui.theme
    private var previousModelsOpen = false
    private var unofferedModelsOpen = false
    private val openUsage = HashSet<String>()

    companion object {
        const val MAIN = "helper"
        const val KEY = "helper-key"
        const val MODELS = "helper-models"
        const val USAGE = "helper-usage"
        const val JOURNAL = "helper-journal"
        const val ALLOW = "helper-allow"
        const val GRANTS = "helper-grants"
        private const val JUST_CHECKED_MS = 2 * 60_000L

        val titles = mapOf(MAIN to "Dopp", KEY to "OpenAI API 키", MODELS to "모델과 추론", USAGE to "사용 내역", JOURNAL to "바꾼 기록",
            ALLOW to "허용 목록", GRANTS to "다시 묻지 않는 명령")

        fun owns(id: String) = id in titles

        fun slice(id: String, state: HelperScreenState): Any = when (id) {
            MAIN -> listOf(state.settings, state.selectedModelId, state.selectedModel, state.checkedAccount, state.models.isEmpty(), state.effort,
                state.efforts, state.priceChanges.isNotEmpty(),
                state.authority, state.judgeChoices, state.grants.size, state.authorityProblem)
            MODELS -> listOf(state.models, state.selectedModelId, state.accounts, state.checkedAccount, state.menuHidden, state.effort,
                state.efforts, state.effortSource, state.settings.catalogFetchedAtMillis,
                state.settings.catalogRefreshing, state.settings.catalogFailed, state.priceChanges)
            USAGE -> listOf(state.usage, state.settings.monthSpent, state.settings.monthPending, state.settings.monthlyLimit,
                state.settings.monthQuestions, state.settings.monthQuestionsOnMac, state.settings.monthResetsAtMillis, state.settings.budgetMode,
                state.settings.planQuestions, state.settings.plan.signedIn)
            JOURNAL -> state.journal
            ALLOW -> state.allowlist
            GRANTS -> state.grants
            else -> state.settings.key
        }
    }

    fun page(id: String): LinearLayout = ui.column().apply {
        val holder = this
        if (id == KEY) {
            val key = KeyPage(holder)
            live(holder, closed = { actions?.keyPageClosed() }) { state -> key.update(state) }
            return@apply
        }
        var drawn: Any? = null
        live(holder) { state ->
            val slice = slice(id, state)
            if (slice != drawn) {
                drawn = slice
                holder.removeAllViews()
                when (id) {
                    MAIN -> main(holder, state)
                    MODELS -> models(holder, state)
                    USAGE -> usage(holder, state)
                    JOURNAL -> journal(holder, state)
                    ALLOW -> allowlist(holder, state)
                    GRANTS -> grants(holder, state)
                }
            }
        }
    }

    private fun live(view: View, closed: (() -> Unit)? = null, draw: (HelperScreenState) -> Unit) {
        var stop: (() -> Unit)? = null
        draw(HelperScreenModel.state)
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) {
                if (stop == null) stop = HelperScreenModel.observe(draw)
                draw(HelperScreenModel.state)
            }
            override fun onViewDetachedFromWindow(v: View) { stop?.invoke(); stop = null; closed?.invoke() }
        })
    }

    private val actions get() = HelperScreenModel.actions

    private fun main(page: LinearLayout, state: HelperScreenState) {
        val settings = state.settings
        val both = settings.plan.signedIn && settings.keySaved
        page.addView(label(UiText.text("OpenAI 연결")))
        page.addView(group(listOfNotNull(
            planRow(settings),
            row(UiText.text("OpenAI API 키"), HelperWords.keyStatus(settings.key)) { open(KEY) },
            if (both) row(UiText.text("먼저 쓸 것"), value = HelperWords.route(settings.credentialOrder)) { chooseOrder(settings.credentialOrder) } else null,
            macRow(settings),
        )))
        if (both) page.addView(words(UiText.text("먼저 고른 것을 쓸 수 없으면 다른 것으로 물어요. 그때는 답 아래에 알려 드려요."), 13f,
            theme.secondary).apply { setPadding(dp(4), dp(8), dp(4), 0) })
        page.addView(label(UiText.text("물을 때")))
        page.addView(group(listOf(
            row(UiText.text("모델과 추론"), HelperWords.modelLine(state)) { open(MODELS) },
            webSearchRow(settings),
            row(UiText.text("보낼 기록"), value = HelperWords.logRange(settings.logRange)) { chooseRange(settings.logRange) },
        )))
        page.addView(label(UiText.text("바꿀 때")))
        if (state.authority.resetNoticePending) {
            page.addView(resetNotice(), LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })
        }
        page.addView(group(listOf(
            row(UiText.text("Dopp이 바꿀 때"), value = HelperWords.applyMode(settings.applyMode)) { chooseMode(settings.applyMode) },
            row(UiText.text("허용 목록"), UiText.text("페어링, 키, 보안 설정은 빠져 있어요")) { open(ALLOW) },
            row(UiText.text("바꾼 기록")) { open(JOURNAL) },
        )))
        page.addView(note(HelperAuthorityWords.modeDetail(settings.applyMode)))
        page.addView(note(HelperAuthorityWords.scopeNote()))
        shell(page, state)
        page.addView(label(UiText.text("API 키 사용 한도")))
        page.addView(group(listOf(
            row(UiText.text("월 한도"), value = HelperWords.money(settings.monthlyLimit), strongValue = true) {
                askAmount(UiText.text("월 한도"), settings.monthlyLimit) { actions?.setMonthlyLimit(it) }
            },
            row(UiText.text("한 번에 최대"), value = HelperWords.money(settings.perQuestionCap), strongValue = true) {
                askAmount(UiText.text("한 번에 최대"), settings.perQuestionCap) { actions?.setPerQuestionCap(it) }
            },
            spend(settings),
        )))
    }

    private fun planRow(settings: HelperSettingsState): View = LinearLayout(activity).apply {
        val plan = settings.plan
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(12), dp(12), dp(4))
        addView(words(HelperWords.planTitle(plan)))
        val warn = plan.signedIn && (plan.paused || plan.notEligible)
        addView(words(HelperWords.planDetail(plan), 13f, if (warn) palette.warning else theme.secondary))
        plan.problem?.let { addView(words(HelperWords.signInProblem(it), 13f, palette.warning)) }
        if (plan.signOutUnconfirmed) addView(words(HelperWords.signOutUnconfirmed, 13f, theme.secondary))
        val ways = V4FlowLayout(activity, dp(8))
        when (plan.sign) {
            HelperPlanState.Sign.SIGNING_IN -> {
                ways.addView(FrameLayout(activity).apply {
                    minimumWidth = dp(28); minimumHeight = dp(48)
                    addView(spinner(), FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
                })
                ways.addView(pill(UiText.text("그만두기")) { actions?.cancelSignIn() })
            }
            HelperPlanState.Sign.SIGNED_IN -> {
                if (plan.paused) ways.addView(pill(UiText.text("다시 해 보기")) { actions?.retryPlan() })
                ways.addView(pill(UiText.text("로그아웃")) { actions?.signOutChatGPT() })
                ways.addView(link(UiText.text("사용량 관리")) { actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) })
            }
            HelperPlanState.Sign.SCOPE_MISSING ->
                ways.addView(pill(UiText.text("다시 허락하기"), filled = true) { actions?.signInWithChatGPT() })
            HelperPlanState.Sign.SIGNED_OUT, HelperPlanState.Sign.SIGN_IN_REQUIRED ->
                ways.addView(pill(UiText.text("ChatGPT로 계속하기"), filled = !settings.keySaved) { actions?.signInWithChatGPT() })
        }
        addView(ways, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
    }

    private fun macRow(settings: HelperSettingsState): View {
        val mac = settings.macRoute
        val switch = ui.toggle(mac.enabled, UiText.text("Mac 것 같이 쓰기")) { on -> actions?.setUseMacCredentials(on) }
        return row(UiText.text("Mac 것 같이 쓰기"), HelperWords.macRoute(mac), trailing = switch) { switch.toggle() }
    }

    private fun webSearchRow(settings: HelperSettingsState): View {
        val switch = ui.toggle(settings.webSearch, UiText.text("웹 검색")) { on -> actions?.setWebSearchEnabled(on) }
        return row(UiText.text("웹 검색"), HelperWords.webSearchDetail, trailing = switch) { switch.toggle() }
    }

    private fun chooseOrder(current: HelperRoute) {
        val body = ui.column()
        var sheet: Dialog? = null
        HelperRoute.values().forEach { route ->
            body.addView(radio(HelperWords.route(route), route == current) {
                if (route != current) actions?.setCredentialOrder(route)
                sheet?.dismiss()
            })
        }
        sheet = V4Sheet.show(activity, ui, UiText.text("먼저 쓸 것"), body)
    }

    private fun spend(settings: HelperSettingsState) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(16), dp(12), dp(16))
        isClickable = true; isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
        setOnClickListener { open(USAGE) }
        val amounts = UiText.format("{0} / {1}", HelperWords.money(settings.monthSpent), HelperWords.money(settings.monthlyLimit))
        contentDescription = UiText.format("사용 내역, 이번 달 {0} 중 {1}", HelperWords.money(settings.monthlyLimit), HelperWords.money(settings.monthSpent))
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(words(UiText.text("사용 내역")), LinearLayout.LayoutParams(0, -2, 1f))
            addView(words(amounts, 13f, theme.secondary).apply { numbers() })
            addView(glyph("chev", theme.secondary), LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginStart = dp(4) })
        })
        addView(bar(settings.monthSpent, settings.monthlyLimit), LinearLayout.LayoutParams(-1, dp(6)).apply { topMargin = dp(12) })
        if (settings.monthPending.signum() > 0) {
            addView(words(HelperWords.pending(settings.monthPending), 13f, theme.secondary).apply { numbers() },
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        }
        addView(words(HelperWords.budgetNote(settings.budgetMode), 13f, theme.secondary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
    }

    private fun bar(spent: BigDecimal, limit: BigDecimal) = object : View(activity) {
        val share = if (limit.signum() > 0) spent.divide(limit, 4, java.math.RoundingMode.HALF_UP).toFloat().coerceIn(0f, 1f) else 0f
        val track = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = palette.tile }
        val fill = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = palette.fill }
        override fun onDraw(canvas: android.graphics.Canvas) {
            val r = height / 2f
            canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), r, r, track)
            if (share > 0f) canvas.drawRoundRect(0f, 0f, maxOf(height.toFloat(), width * share), height.toFloat(), r, r, fill)
        }
    }.apply {
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun note(text: String) = words(text, 13f, theme.secondary).apply { setPadding(dp(4), dp(8), dp(4), 0) }

    private fun resetNotice() = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(12), dp(8), dp(4))
        background = theme.rounded(palette.tile, 16)
        addView(words(HelperAuthorityWords.resetTitle(), 15f, theme.label, medium = true))
        addView(words(HelperAuthorityWords.resetDetail(), 13f, theme.secondary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
        addView(link(UiText.text("확인")) { actions?.acknowledgeAuthorityReset() },
            LinearLayout.LayoutParams(-2, -2).apply { gravity = Gravity.END })
    }

    private fun choice(title: String, detail: String?, selected: Boolean, enabled: Boolean = true, action: () -> Unit) =
        LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(if (detail == null) 56 else 64)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            isClickable = enabled; isFocusable = enabled; isEnabled = enabled
            if (!enabled) alpha = .45f
            background = theme.ripple(Color.TRANSPARENT, 14, stroke = null)
            setOnClickListener { action() }
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(words(title))
                detail?.let { addView(words(it, 13f, theme.secondary)) }
            }, LinearLayout.LayoutParams(0, -2, 1f))
            if (selected) addView(glyph("check", theme.accent), LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginStart = dp(8) })
            contentDescription = listOfNotNull(title, detail).joinToString(", ") + if (selected) ", " + UiText.text("선택됨") else ""
        }

    private fun chooseMode(current: HelperApplyChoice) {
        val body = ui.column()
        var sheet: Dialog? = null
        HelperApplyChoice.values().forEach { mode ->
            body.addView(choice(HelperWords.applyMode(mode), HelperAuthorityWords.modeDetail(mode), mode == current) {
                if (mode != current) actions?.setApplyMode(mode)
                sheet?.dismiss()
            })
        }
        body.addView(note(HelperAuthorityWords.scopeNote()))
        sheet = V4Sheet.show(activity, ui, UiText.text("Dopp이 바꿀 때"), body)
    }

    private fun shell(page: LinearLayout, state: HelperScreenState) {
        val authority = state.authority
        val available = authority.loaded && authority.fullAuthority
        page.addView(label(UiText.text("셸")))
        val switch = ui.toggle(authority.shellOn, HelperAuthorityWords.shellTitle()) { on -> actions?.setShellEnabled(on) }
        switch.isEnabled = available
        val rows = mutableListOf<View>(
            row(HelperAuthorityWords.shellTitle(), if (available) null else HelperAuthorityWords.shellNeedsAuthority(), trailing = switch) {
                if (available) switch.toggle()
            },
        )
        val judge = state.judgeChoices.firstOrNull { it.id == authority.judgeModelId }
        if (authority.shellOn) {
            rows += row(UiText.text("승인 방식"), value = HelperAuthorityWords.approval(authority.approval)) { chooseApproval(authority) }
            rows += row(UiText.text("판정 모델"), HelperAuthorityWords.judgeDetail(authority.approval),
                value = judge?.name ?: authority.judgeModelId?.let(HelperEngineMapping::modelName) ?: UiText.text("고르지 않음")) {
                chooseJudge(state)
            }
            if (judge != null && judge.efforts.size > 1) {
                val effort = authority.judgeEffort ?: HelperEngineMapping.judgeEffort(judge, null)
                rows += row(UiText.text("판정 강도"), value = effort?.let(HelperWords::effort)) { chooseJudgeEffort(judge, effort) }
            }
        }
        rows += row(UiText.text("다시 묻지 않는 명령"), value = HelperAuthorityWords.grantsCount(state.grants.size)) { open(GRANTS) }
        page.addView(group(rows))
        listOfNotNull(
            HelperAuthorityWords.shellDetail(),
            if (authority.shellOn) HelperAuthorityWords.approvalDetail() else null,
            if (authority.shellOn && authority.judgeModelId == null) HelperAuthorityWords.judgeFirst() else null,
            if (authority.shellOn && authority.judgeModelId != null && judge == null) HelperAuthorityWords.judgeUnavailable() else null,
            if (state.authorityProblem) HelperAuthorityWords.changeFailed() else null,
            HelperAuthorityWords.contentRule(),
        ).forEach { page.addView(note(it)) }
    }

    private fun chooseApproval(authority: HelperAuthorityState) {
        val body = ui.column()
        var sheet: Dialog? = null
        HelperApproval.values().forEach { value ->
            val enabled = value != HelperApproval.JUDGE || authority.judgeModelId != null
            body.addView(choice(HelperAuthorityWords.approval(value), null, value == authority.approval, enabled) {
                if (value != authority.approval) actions?.setApprovalMode(value)
                sheet?.dismiss()
            })
        }
        body.addView(note(HelperAuthorityWords.approvalDetail()))
        if (authority.judgeModelId == null) body.addView(note(HelperAuthorityWords.judgeFirst()))
        sheet = V4Sheet.show(activity, ui, UiText.text("승인 방식"), body)
    }

    private fun chooseJudge(state: HelperScreenState) {
        val authority = state.authority
        val body = ui.column()
        var sheet: Dialog? = null
        body.addView(radio(UiText.text("고르지 않음"), authority.judgeModelId == null) {
            if (authority.judgeModelId != null) actions?.setJudge(null, null)
            sheet?.dismiss()
        })
        state.judgeChoices.forEach { judge ->
            body.addView(radio(judge.name, judge.id == authority.judgeModelId) {
                if (judge.id != authority.judgeModelId) actions?.setJudge(judge.id, HelperEngineMapping.judgeEffort(judge, authority.judgeEffort))
                sheet?.dismiss()
            })
        }
        body.addView(note(HelperAuthorityWords.judgeDetail(authority.approval)))
        sheet = V4Sheet.show(activity, ui, UiText.text("판정 모델"), body)
    }

    private fun chooseJudgeEffort(judge: HelperJudgeChoice, current: HelperEffort?) {
        val body = ui.column()
        var sheet: Dialog? = null
        judge.efforts.forEach { effort ->
            body.addView(radio(HelperWords.effort(effort), effort == current) {
                if (effort != current) actions?.setJudge(judge.id, effort)
                sheet?.dismiss()
            })
        }
        sheet = V4Sheet.show(activity, ui, UiText.text("판정 강도"), body)
    }

    private fun grants(page: LinearLayout, state: HelperScreenState) {
        if (state.grants.isEmpty()) {
            page.addView(note(UiText.text("다시 묻지 않는 명령이 없어요")))
        } else {
            page.addView(group(state.grants.map { grant ->
                val line = HelperAuthorityWords.grantLine(grant)
                row(grant.label, if (grant.usable) line else line + "\n" + UiText.text("지금 규칙과 맞지 않아 쓰지 않아요"),
                    value = UiText.text("지우기"), chevron = "trash") { actions?.revokeGrant(grant.id) }
            }))
        }
        page.addView(note(HelperAuthorityWords.grantsRule()))
        if (state.grants.isEmpty()) return
        page.addView(View(activity), LinearLayout.LayoutParams(1, dp(16)))
        page.addView(group(listOf(row(UiText.text("모두 지우기"), chevron = "trash") {
            ui.message(UiText.text("다시 묻지 않는 명령을 모두 지울까요?"), UiText.text("지운 뒤에는 같은 명령도 다시 물어요."), listOf(
                ProductDialogAction(UiText.text("취소"), ProductDialogAction.Role.SECONDARY),
                ProductDialogAction(UiText.text("모두 지우기"), ProductDialogAction.Role.DANGER) { actions?.revokeAllGrants() },
            ))
        })))
    }

    private fun chooseRange(current: HelperLogRange) {
        val body = ui.column()
        var sheet: Dialog? = null
        HelperLogRange.values().forEach { range ->
            body.addView(radio(HelperWords.logRange(range), range == current) {
                if (range != current) actions?.setLogRange(range)
                sheet?.dismiss()
            })
        }
        sheet = V4Sheet.show(activity, ui, UiText.text("보낼 기록"), body)
    }

    private fun askAmount(title: String, current: BigDecimal, save: (BigDecimal) -> Unit) {
        val field = ui.field("$").apply {
            inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
            setText(current.stripTrailingZeros().toPlainString())
            setSelection(text.length)
            contentDescription = UiText.format("{0}, 달러", title)
        }
        val error = ui.fieldError()
        val content = ui.column().apply {
            addView(field, LinearLayout.LayoutParams(-1, -2))
            addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        }
        ui.dialog(title, content, input = true, actions = listOf(
            ProductDialogAction(UiText.text("취소"), ProductDialogAction.Role.SECONDARY),
            ProductDialogAction(UiText.text("저장"), ProductDialogAction.Role.PRIMARY, keepOpen = true) { dialog ->
                val value = HelperWords.parseAmount(field.text.toString())
                if (value == null) {
                    error.text = UiText.text("0보다 큰 금액을 숫자로 적어 주세요")
                    error.visibility = View.VISIBLE
                } else {
                    save(value)
                    dialog.dismiss()
                }
            },
        ))
    }

    private fun models(page: LinearLayout, state: HelperScreenState) {
        if (state.priceChanges.isNotEmpty()) {
            page.addView(label(UiText.text("가격이 바뀌었어요")))
            page.addView(group(state.priceChanges.map(::priceRow)))
            page.addView(words(UiText.text("오른 가격은 이미 한도 계산에 쓰고 있어요. 내린 가격은 반영을 누른 뒤에 써요."), 13f, theme.secondary).apply {
                setPadding(dp(4), dp(8), dp(4), 0)
            })
        }
        page.addView(V4HelperChoices.models(activity, theme, palette, state, includePrevious = true, previousOpen = previousModelsOpen,
            onPrevious = { previousModelsOpen = !previousModelsOpen; redraw(page, MODELS) },
            menuToggle = { id, account, shown -> actions?.setMenuShown(id, account, shown) },
            unofferedOpen = unofferedModelsOpen, onUnoffered = { unofferedModelsOpen = !unofferedModelsOpen; redraw(page, MODELS) }) { id, account ->
            actions?.chooseModel(id, account)
        })
        page.addView(V4HelperChoices.efforts(activity, theme, palette, state, explain = true) { actions?.chooseEffort(it) })
        val fetched = state.settings.catalogFetchedAtMillis
        page.addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(8), 0, 0)
            val failed = state.settings.catalogFailed && fetched != null
            val line = when {
                state.settings.catalogRefreshing -> UiText.text("가격표를 새로 받는 중")
                failed -> UiText.format("가격표를 새로 읽지 못해 {0}에 받은 표를 써요", HelperWords.relativeWhen(fetched!!))
                fetched != null -> UiText.format("가격표는 {0}에 받았어요.", HelperWords.relativeWhen(fetched))
                else -> UiText.text("가격표를 아직 받지 않았어요.")
            }
            addView(words(line, 13f, if (failed && !state.settings.catalogRefreshing) palette.warning else theme.secondary),
                LinearLayout.LayoutParams(0, -2, 1f))
            if (!state.settings.catalogRefreshing) addView(link(UiText.text("지금 새로 고침")) { actions?.refreshModels() })
        })
    }

    private fun priceRow(change: HelperPriceChange) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(64)
        setPadding(dp(16), dp(8), dp(8), dp(8))
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(words(change.modelName))
            addView(words(HelperWords.priceLines(change), 13f, theme.secondary).apply { numbers() })
        }, LinearLayout.LayoutParams(0, -2, 1f))
        addView(pill(UiText.text("반영")) { actions?.acceptPrices(change.id) }.apply {
            contentDescription = UiText.format("{0} 새 가격 반영", change.modelName)
        }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
    }

    private fun redraw(page: LinearLayout, id: String) {
        page.removeAllViews()
        if (id == MODELS) models(page, HelperScreenModel.state)
        if (id == USAGE) usage(page, HelperScreenModel.state)
    }

    private fun usage(page: LinearLayout, state: HelperScreenState) {
        val settings = state.settings
        val now = System.currentTimeMillis()
        page.addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = theme.rounded(palette.surface, 16, stroke = palette.line)
            addView(words(HelperWords.month(now), 13f, theme.secondary))
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.BOTTOM
                addView(words(HelperWords.money(settings.monthSpent), 22f, theme.label, medium = true).apply { numbers() })
                addView(words(UiText.format("{0} 중", HelperWords.money(settings.monthlyLimit)), 15f, theme.secondary),
                    LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8); bottomMargin = dp(2) })
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            val percent = if (settings.monthlyLimit.signum() > 0)
                settings.monthSpent.multiply(BigDecimal(100)).divide(settings.monthlyLimit, 0, java.math.RoundingMode.HALF_UP).toInt() else 0
            addView(bar(settings.monthSpent, settings.monthlyLimit).apply {
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                contentDescription = UiText.format("한도의 {0}% 사용", percent)
            }, LinearLayout.LayoutParams(-1, dp(6)).apply { topMargin = dp(12) })
            val phone = (settings.monthQuestions - settings.monthQuestionsOnMac).coerceAtLeast(0)
            addView(words(UiText.format("질문 {0}번, Mac에서 {1}번, 폰에서 {2}번", settings.monthQuestions, settings.monthQuestionsOnMac, phone),
                13f, theme.secondary).apply { numbers() }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
            val month = listOfNotNull(settings.monthPending.takeIf { it.signum() > 0 }?.let(HelperWords::pending),
                settings.monthResetsAtMillis?.let(HelperWords::monthReset))
            if (month.isNotEmpty()) addView(words(month.joinToString(", "), 13f, theme.secondary).apply { numbers() },
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            addView(words(HelperWords.budgetNote(settings.budgetMode), 13f, theme.secondary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
        })
        if (settings.plan.signedIn || settings.planQuestions > 0) {
            page.addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(16), dp(12), dp(8), dp(12))
                background = theme.rounded(palette.surface, 16, stroke = palette.line)
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    addView(words(UiText.text("ChatGPT 플랜"), 15f, theme.label, medium = true))
                    addView(words(UiText.format("이번 달 질문 {0}번이에요. 쓴 양과 한도는 ChatGPT 설정에서 확인해요.", settings.planQuestions), 13f,
                        theme.secondary).apply { numbers() })
                }, LinearLayout.LayoutParams(0, -2, 1f))
                addView(link(UiText.text("사용량 관리")) { actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) },
                    LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(4) })
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        }
        page.addView(label(UiText.text("최근 질문")))
        if (state.usage.isEmpty()) {
            page.addView(words(UiText.text("아직 물어본 적이 없어요"), 15f, theme.secondary).apply { setPadding(dp(4), dp(4), dp(4), dp(4)) })
        } else {
            page.addView(group(state.usage.map { usageRow(page, it, now) }))
        }
        page.addView(View(activity), LinearLayout.LayoutParams(1, dp(16)))
        page.addView(group(listOf(row(UiText.text("OpenAI 사용량 열기"), chevron = "external") { actions?.openProvider(HelperProviderPage.USAGE) })))
    }

    private fun usageRow(page: LinearLayout, row: HelperUsageRow, now: Long) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(10), dp(16), dp(10))
        minimumHeight = dp(64)
        isClickable = true; isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
        val opened = row.id in openUsage
        setOnClickListener {
            if (!openUsage.add(row.id)) openUsage.remove(row.id)
            redraw(page, USAGE)
        }
        val detail = listOf(HelperWords.relativeWhen(row.atMillis, now), HelperWords.device(row.device),
            "${row.modelShortName} ${HelperWords.effort(row.effort)}").joinToString(", ")
        val cost = when {
            row.billing == HelperRoute.CHATGPT_PLAN -> UiText.text("플랜")
            row.settled -> HelperWords.money(row.cost)
            else -> HelperWords.approxMoney(row.cost)
        }
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(words(row.question).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
                addView(words(detail, 13f, theme.secondary).apply { numbers() })
            }, LinearLayout.LayoutParams(0, -2, 1f))
            addView(words(cost).apply { numbers() }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(12) })
        })
        if (opened && row.parts.isEmpty()) addView(words(UiText.format("입력 {0}, 캐시 {1}, 출력 {2} 토큰", count(row.inputTokens),
            count(row.cachedTokens), count(row.outputTokens)), 13f, theme.secondary).apply { numbers() },
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        if (opened) row.parts.forEach { part ->
            val name = HelperAuthorityWords.usagePurpose(part.purpose)
            val head = if (row.billing == HelperRoute.CHATGPT_PLAN) UiText.format("{0}: 요청 {1}번", name, part.attempts)
                else UiText.format("{0}: 요청 {1}번, {2}", name, part.attempts,
                    if (part.settled) HelperWords.money(part.cost) else HelperWords.approxMoney(part.cost))
            addView(words(head, 13f).apply { numbers() }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
            addView(words(UiText.format("입력 {0}, 캐시 {1}, 출력 {2} 토큰", count(part.inputTokens), count(part.cachedTokens),
                count(part.outputTokens)), 13f, theme.secondary).apply { numbers() }, LinearLayout.LayoutParams(-1, -2))
        }
        contentDescription = listOf(row.question, detail, cost).joinToString(", ")
        describeState(UiText.text(if (opened) "펼침" else "접힘"))
    }

    private fun count(value: Int) = String.format(if (UiText.language == "en") java.util.Locale.ENGLISH else java.util.Locale.KOREAN, "%,d", value)

    private fun journal(page: LinearLayout, state: HelperScreenState) {
        page.addView(words(UiText.text("90일 동안 남겨요"), 13f, theme.secondary).apply { setPadding(dp(4), 0, dp(4), dp(10)) })
        if (state.journal.isEmpty()) {
            page.addView(words(UiText.text("Dopp이 바꾼 설정이 없어요"), 15f, theme.secondary).apply { setPadding(dp(4), dp(4), dp(4), dp(4)) })
            return
        }
        val now = System.currentTimeMillis()
        page.addView(group(state.journal.map { entry ->
            LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(76)
                setPadding(dp(16), dp(10), dp(12), dp(10))
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    addView(words(entry.title, 15f, theme.label, medium = true))
                    entry.change?.let { addView(words(it, 13f)) }
                    addView(words(HelperWords.journalSource(entry, now), 13f, theme.secondary).apply { numbers() })
                }, LinearLayout.LayoutParams(0, -2, 1f))
                when {
                    entry.canUndo -> addView(pill(UiText.text("되돌리기")) { actions?.undo(entry.id) }.apply {
                        contentDescription = UiText.format("{0}, 되돌리기", entry.title)
                    }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                    entry.note != null -> addView(words(entry.note, 13f, theme.secondary).apply {
                        gravity = Gravity.END
                        maxWidth = dp(112)
                    }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                }
            }
        }))
    }

    private fun allowlist(page: LinearLayout, state: HelperScreenState) {
        HelperDevice.values().forEach { device ->
            val rows = state.allowlist.filter { it.device == device }
            if (rows.isEmpty()) return@forEach
            page.addView(label(HelperWords.device(device)))
            page.addView(group(rows.map { row(it.title, if (it.automatic) null else UiText.text("늘 먼저 물어요"), action = null) }))
        }
        page.addView(words(UiText.text("페어링, 키, 보안 설정은 들어 있지 않아요."), 13f, theme.secondary).apply {
            setPadding(dp(4), dp(12), dp(4), 0)
        })
    }

    private inner class KeyPage(page: LinearLayout) {
        private val field: EditText = ui.field(UiText.text("sk-로 시작하는 키")).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            isSaveEnabled = false
            imeOptions = EditorInfo.IME_ACTION_DONE
            contentDescription = UiText.text("OpenAI API 키")
            setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_DONE) { save(); true } else false }
        }
        private val statusMark = FrameLayout(activity)
        private val status = words("", 13f, theme.secondary)
        private val statusRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            addView(statusMark, LinearLayout.LayoutParams(dp(16), dp(16)))
            addView(status, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(6) })
        }
        private val delete = pill(UiText.text("키 지우기"), danger = true) { confirmDelete() }
        private val saveButton = pill(UiText.text("저장"), filled = true) { save() }
        private var shownStatus: HelperKeyStatus? = null
        private var shownWork: HelperKeyWork? = null
        private var deleting = false

        init {
            page.addView(LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(16), dp(16), dp(16), dp(4))
                background = theme.rounded(palette.surface, 16, stroke = palette.line)
                addView(field, LinearLayout.LayoutParams(-1, -2))
                addView(statusRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    addView(delete)
                    addView(View(activity), LinearLayout.LayoutParams(0, 1, 1f))
                    addView(saveButton)
                }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            })
            page.addView(label(UiText.text("Mac에서 받기")))
            page.addView(LinearLayout(activity).apply {
                setPadding(dp(16), dp(16), dp(16), dp(16))
                background = theme.rounded(palette.surface, 16, stroke = palette.line)
                addView(words(UiText.text("Mac의 Dopp 설정에서 폰으로 보내기를 누르면, 이 폰에서 받을지 물어요.")))
            })
            page.addView(View(activity), LinearLayout.LayoutParams(1, dp(16)))
            page.addView(group(listOf(row(UiText.text("OpenAI 키 관리 열기"), UiText.text("폰을 잃어버리면 여기서 이 키를 지워요"),
                chevron = "external") { actions?.openProvider(HelperProviderPage.KEYS) })))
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
            else if (deleting && !stored(key)) { deleting = false; snack(UiText.text("키를 지웠어요")) }
            if (key == shownStatus && work == shownWork) return
            shownStatus = key
            shownWork = work
            statusMark.removeAllViews()
            val alert = { glyph("alert", palette.warning) }
            val (mark, line) = when {
                work == HelperKeyWork.CHECKING || key == HelperKeyStatus.Checking -> spinner() to UiText.text("키를 확인하는 중")
                work == HelperKeyWork.REJECTED || key == HelperKeyStatus.Rejected ->
                    alert() to UiText.text("OpenAI가 이 키를 받지 않았어요. 키를 다시 확인해 주세요.")
                work == HelperKeyWork.SAVE_FAILED -> alert() to UiText.text("키를 저장하지 못했어요. 다시 해 주세요.")
                work == HelperKeyWork.DELETE_FAILED -> alert() to UiText.text("키를 지우지 못했어요. 다시 해 주세요.")
                key == HelperKeyStatus.Unreadable -> alert() to UiText.text("저장된 키를 읽지 못했어요. 다시 넣어 주세요.")
                key is HelperKeyStatus.Saved -> glyph("check", theme.success) to savedLine(key)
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
            return HelperWords.keyStatus(key) + ", " + UiText.format("{0}에 확인", HelperWords.relativeWhen(checked, now))
        }

        private fun checking(state: HelperScreenState) =
            state.keyWork == HelperKeyWork.CHECKING || state.settings.key == HelperKeyStatus.Checking

        private fun stored(key: HelperKeyStatus) =
            key is HelperKeyStatus.Saved || key is HelperKeyStatus.Rejected || key is HelperKeyStatus.Unreadable

        private fun buttons(state: HelperScreenState) {
            delete.visibility = if (stored(state.settings.key)) View.VISIBLE else View.INVISIBLE
            val typed = field.text.toString().isNotBlank()
            saveButton.isEnabled = typed && !checking(state)
            saveButton.alpha = if (saveButton.isEnabled) 1f else .45f
        }

        private fun save() {
            val typed = field.text.toString().trim()
            if (typed.isEmpty() || checking(HelperScreenModel.state)) return
            field.setText("")
            actions?.saveKey(typed)
        }

        private fun confirmDelete() {
            ui.message(UiText.text("OpenAI 키를 지울까요?"), UiText.text("이 폰에 저장한 키만 지워요. 다시 쓰려면 키를 새로 넣어야 해요."), listOf(
                ProductDialogAction(UiText.text("취소"), ProductDialogAction.Role.SECONDARY),
                ProductDialogAction(UiText.text("지우기"), ProductDialogAction.Role.DANGER) { deleting = true; actions?.deleteKey() },
            ))
        }
    }

    fun offerKey(offer: HelperKeyOffer): Dialog {
        val content = ui.column().apply {
            addView(words(UiText.text("이 폰 안에만 저장하고, 기록과 대화에는 남기지 않아요."), 15f, theme.secondary))
            listOf(UiText.text("보낸 곳") to offer.fromName, UiText.text("키 끝") to offer.suffix).forEach { (name, value) ->
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    minimumHeight = dp(48)
                    addView(words(name, 15f, theme.secondary), LinearLayout.LayoutParams(0, -2, 1f))
                    addView(words(value, 15f, theme.label, medium = true).apply { numbers() })
                }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(if (name == UiText.text("보낸 곳")) 12 else 0) })
            }
        }
        return ui.dialog(UiText.text("OpenAI 키를 받을까요?"), content, onCancel = { actions?.declineKeyOffer(offer.id) }, actions = listOf(
            ProductDialogAction(UiText.text("받지 않기"), ProductDialogAction.Role.SECONDARY) { actions?.declineKeyOffer(offer.id) },
            ProductDialogAction(UiText.text("저장"), ProductDialogAction.Role.PRIMARY) { actions?.acceptKeyOffer(offer.id) },
        ))
    }

    fun shellApproval(card: HelperShellApproval): Dialog {
        var remember = false
        fun code(value: String) = words(value, 15f, theme.label).apply {
            typeface = Typeface.MONOSPACE
            setTextIsSelectable(true)
            background = theme.rounded(theme.withAlpha(theme.label, if (theme.dark) 18 else 10), 12)
            setPadding(dp(12), dp(12), dp(12), dp(12))
        }
        fun section(name: String, value: View) = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(words(name, 13f, theme.secondary, medium = true))
            addView(value, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
        }
        val facts = mutableListOf(
            UiText.text("등급") to HelperAuthorityWords.kind(card.kind),
            UiText.text("어디서") to UiText.text("이 폰, 셸 권한"),
            UiText.text("Dopp이 말한 목적") to card.reason,
            UiText.text("Dopp의 예상") to card.expected,
        )
        card.connectionTarget?.let { facts += UiText.text("연결 대상") to it }
        facts += UiText.text("시간 상한") to UiText.format("최대 {0}초", card.timeoutSeconds)
        val content = ui.column().apply {
            addView(section(UiText.text("명령"), code(card.command)), LinearLayout.LayoutParams(-1, -2))
            card.executionCommand?.let { execution ->
                addView(folded(UiText.text("실제로 실행할 형태"), code(execution)), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            }
            facts.forEach { (name, value) ->
                addView(section(name, words(value, 15f, theme.label)), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
            }
            judgeOpinion(card)?.let { addView(it, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) }) }
            addView(words(UiText.text("정한 명령만 돌릴 수 있어요. 키와 문자, 알림 내용, Dopp 권한에 닿는 명령은 목록에 없어요."), 13f, theme.secondary),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })
            addView(words(UiText.text("출력에서 개인정보를 가리지만, 모두 찾아내지는 못할 수 있어요."), 13f, theme.secondary),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
            if (card.kind == HelperShellKind.MUTATION || card.kind == HelperShellKind.UNVERIFIED) {
                addView(words(UiText.text("앱이 이 명령의 변경을 되돌릴 수 없어요."), 13f, theme.secondary),
                    LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
            }
            if (card.grantEligible) {
                addView(LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    minimumHeight = dp(56)
                    addView(words(UiText.text("이 폰에서 다시 묻지 않기")), LinearLayout.LayoutParams(0, -2, 1f))
                    addView(ui.toggle(false, UiText.text("이 폰에서 다시 묻지 않기")) { remember = it })
                }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
                addView(words(UiText.text("같은 기기와 같은 읽기 또는 연결 확인에만 적용돼요. 설정에서 언제든 지울 수 있어요."), 13f, theme.secondary),
                    LinearLayout.LayoutParams(-1, -2))
            }
        }
        return ui.dialog(UiText.text("이 명령을 실행할까요?"), content, onCancel = { actions?.declineShell(card.id) }, actions = listOf(
            ProductDialogAction(UiText.text("안 함"), ProductDialogAction.Role.SECONDARY) { actions?.declineShell(card.id) },
            ProductDialogAction(UiText.text("실행"), ProductDialogAction.Role.PRIMARY) { actions?.approveShell(card.id, remember) },
        ))
    }

    private fun folded(title: String, inner: View) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        inner.visibility = View.GONE
        val mark = glyph("down", theme.accent)
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(40)
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
            addView(words(title, 13f, theme.accent, medium = true))
            addView(mark, LinearLayout.LayoutParams(dp(16), dp(16)).apply { marginStart = dp(4) })
            contentDescription = title + ", " + UiText.text("접힘")
            setOnClickListener {
                val open = inner.visibility != View.VISIBLE
                inner.visibility = if (open) View.VISIBLE else View.GONE
                mark.rotation = if (open) 180f else 0f
                contentDescription = title + ", " + UiText.text(if (open) "펼침" else "접힘")
            }
        }, LinearLayout.LayoutParams(-2, -2))
        addView(inner, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
    }

    private fun judgeOpinion(card: HelperShellApproval): View? {
        val note = card.judge ?: return card.judgeName?.let { words(UiText.text("판정 모델의 의견 없이 물어요."), 13f, theme.secondary) }
        return LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(12), dp(12), dp(12))
            background = theme.rounded(palette.tile, 12)
            addView(words(listOfNotNull(UiText.text("판정 모델의 의견"), card.judgeName).joinToString(", "), 13f, theme.secondary, medium = true))
            card.decision?.let {
                addView(words(HelperAuthorityWords.decision(it), 15f, theme.label, medium = true), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            }
            addView(words(HelperAuthorityWords.risk(note.risk), 13f, theme.secondary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            listOf(UiText.text("하는 일") to note.what, UiText.text("읽는 것") to note.reads, UiText.text("바꾸는 것") to note.changes,
                UiText.text("되돌리기") to note.undo, UiText.text("연결") to note.connects, UiText.text("이유") to note.why)
                .filter { it.second.isNotBlank() }.forEach { (name, value) ->
                    addView(words(name, 13f, theme.secondary), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
                    addView(words(value, 15f, theme.label), LinearLayout.LayoutParams(-1, -2))
                }
        }
    }

    fun pause(card: HelperPauseCard): Dialog {
        val content = ui.column().apply {
            addView(words(UiText.text("한 일과 사용량을 확인하고 같은 질문을 계속할 수 있어요."), 15f, theme.secondary))
            listOfNotNull(HelperAuthorityWords.pauseUsed(card), HelperAuthorityWords.pauseNext(card), HelperAuthorityWords.pauseSpend(card))
                .forEach { addView(words(it, 15f, theme.label).apply { numbers() }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) }) }
        }
        return ui.dialog(UiText.text("여기까지 작업한 뒤 잠시 멈췄어요"), content, actions = listOf(
            ProductDialogAction(UiText.text("그만두기"), ProductDialogAction.Role.SECONDARY) { actions?.stop() },
            ProductDialogAction(UiText.text("계속하기"), ProductDialogAction.Role.PRIMARY) { actions?.continueRun(card.id) },
        ))
    }

    fun planNotice(closed: () -> Unit): Dialog {
        fun read() { actions?.acknowledgePlanNotice(); closed() }
        return ui.message(UiText.text("ChatGPT 플랜을 쓰고 있어요"),
            UiText.text("Dopp 질문은 ChatGPT 플랜의 사용량으로 처리해요. 사용량은 ChatGPT 설정에서 관리해요."),
            listOf(ProductDialogAction(UiText.text("확인"), ProductDialogAction.Role.PRIMARY) { read() }), onCancel = { read() })
    }

    private fun dp(value: Int) = theme.dp(value)

    private fun words(value: CharSequence, size: Float = 15f, color: Int = theme.label, medium: Boolean = false) = TextView(activity).apply {
        text = value
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        if (medium) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        ProductText.phraseBreaks(this)
    }

    private fun TextView.numbers() = apply { fontFeatureSettings = "tnum" }

    private fun View.describeState(text: String) {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) stateDescription = text
    }

    private fun glyph(name: String, color: Int) = ProductGlyphView(activity, name, color)

    private fun spinner() = ProgressBar(activity, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
        indeterminateTintList = ColorStateList.valueOf(theme.secondary)
    }

    private fun row(title: String, subtitle: String? = null, value: String? = null, strongValue: Boolean = false, trailing: View? = null,
        chevron: String = "chev", action: (() -> Unit)?) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(if (subtitle == null) 56 else 64)
        setPadding(dp(16), dp(8), dp(if (trailing != null) 8 else 12), dp(8))
        if (action != null) {
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 16, stroke = null)
            setOnClickListener { action() }
        }
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(words(title))
            subtitle?.let { addView(words(it, 13f, theme.secondary).apply { numbers() }) }
        }, LinearLayout.LayoutParams(0, -2, 1f))
        value?.let {
            addView(words(it, if (strongValue) 15f else 13f, if (strongValue) theme.label else theme.secondary).apply { numbers(); maxLines = 1 },
                LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
        }
        when {
            trailing != null -> addView(trailing, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            action != null -> addView(glyph(chevron, theme.secondary), LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginStart = dp(4) })
        }
        contentDescription = listOfNotNull(title, subtitle, value).joinToString(", ")
        if (trailing != null) {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            trailing.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            describeState(UiText.text(if ((trailing as? android.widget.CompoundButton)?.isChecked == true) "켜짐" else "꺼짐"))
        }
    }

    private fun radio(title: String, selected: Boolean, action: () -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(56)
        setPadding(dp(12), 0, dp(12), 0)
        isClickable = true; isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 14, stroke = null)
        setOnClickListener { action() }
        addView(words(title), LinearLayout.LayoutParams(0, -2, 1f))
        if (selected) addView(glyph("check", theme.accent), LinearLayout.LayoutParams(dp(20), dp(20)))
        contentDescription = title + if (selected) ", " + UiText.text("선택됨") else ""
    }

    private fun link(label: String, action: () -> Unit) = TextView(activity).apply {
        text = label
        gravity = Gravity.CENTER_VERTICAL
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(theme.accent)
        minHeight = dp(48)
        setPadding(dp(8), 0, dp(8), 0)
        background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
        isClickable = true; isFocusable = true
        setOnClickListener { action() }
    }

    private fun pill(label: String, filled: Boolean = false, danger: Boolean = false, action: () -> Unit) = TextView(activity).apply {
        text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(when { filled -> palette.onFill; danger -> theme.danger; else -> theme.label })
        maxLines = 1
        minHeight = dp(48)
        setPadding(dp(16), 0, dp(16), 0)
        background = android.graphics.drawable.InsetDrawable(theme.ripple(if (filled) palette.fill else if (danger) Color.TRANSPARENT else palette.tile, 18,
            stroke = null), 0, dp(6), 0, dp(6))
        isClickable = true; isFocusable = true
        setOnClickListener { action() }
    }
}

internal data class HelperDebugChange(
    val operationId: String,
    val setting: String,
    val turnedOn: Boolean,
    val byMac: Boolean,
    val reason: String?,
    val canUndo: Boolean,
)

internal object V4HelperBrowser {
    private const val SESSION = "android.support.customtabs.extra.SESSION"

    fun isSignInPage(url: String): Boolean = runCatching {
        val uri = java.net.URI(url)
        uri.scheme == "https" && uri.host == "auth.openai.com" && (uri.port == -1 || uri.port == 443) &&
            uri.rawPath == "/api/accounts/authorize" && uri.rawUserInfo == null
    }.getOrDefault(false)

    fun open(context: Context, url: String): Boolean {
        if (!isSignInPage(url)) return false
        val intent = Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
            .putExtras(android.os.Bundle().apply { putBinder(SESSION, null) })
        if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { context.startActivity(intent) }.isSuccess
    }
}

internal object V4HelperNotice {
    const val CHANNEL = "helper-changes"
    const val ACTION_UNDO = "local.androidrelay.action.HELPER_UNDO"
    const val ACTION_KEEP = "local.androidrelay.action.HELPER_KEEP"
    const val EXTRA_OPERATION = "operationId"
    private const val ID = 5101

    @Volatile var undo: ((Context, String, () -> Unit) -> Unit)? = null

    fun title(change: HelperDebugChange): String = UiText.format(when {
        change.byMac && change.turnedOn -> "Mac Dopp이 {0}을 켰어요"
        change.byMac -> "Mac Dopp이 {0}을 껐어요"
        change.turnedOn -> "Dopp이 {0}을 켰어요"
        else -> "Dopp이 {0}을 껐어요"
    }, change.setting)

    fun text(change: HelperDebugChange): String {
        val follow = UiText.text(if (change.turnedOn) "은행 앱이 안 열리면 되돌려요." else "Mac과 연결이 안 되면 되돌려요.")
        return listOfNotNull(change.reason?.takeIf { it.isNotBlank() }, if (change.canUndo) follow else null).joinToString(" ")
    }

    fun post(context: Context, change: HelperDebugChange) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, UiText.text("Dopp이 바꾼 설정"), NotificationManager.IMPORTANCE_HIGH))
        fun action(name: String, label: String, code: Int) = Notification.Action.Builder(null, label,
            PendingIntent.getBroadcast(context, change.operationId.hashCode() * 4 + code,
                Intent(name).setClass(context, HelperNoticeReceiver::class.java).putExtra(EXTRA_OPERATION, change.operationId),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)).build()
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            PendingIntent.getActivity(context, ID, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
            .setContentTitle(title(change))
            .setContentText(text(change))
            .setStyle(Notification.BigTextStyle().bigText(text(change)))
            .setCategory(Notification.CATEGORY_STATUS)
            .setAutoCancel(true)
        open?.let { builder.setContentIntent(it) }
        if (change.canUndo) builder.addAction(action(ACTION_UNDO, UiText.text("되돌리기"), 1))
        builder.addAction(action(ACTION_KEEP, UiText.text("그대로 두기"), 2))
        runCatching { manager.notify(change.operationId, ID, builder.build()) }
    }

    fun clear(context: Context, operationId: String) {
        context.getSystemService(NotificationManager::class.java)?.cancel(operationId, ID)
    }

    const val CARD_CHANNEL = "helper-card"
    const val ACTION_OPEN_CARD = "local.androidrelay.action.HELPER_CARD"
    const val EXTRA_CARD = "cardId"
    private const val CARD_ID = 5103

    fun postCard(context: Context, cardId: String, command: Boolean) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(CARD_CHANNEL, UiText.text("Dopp이 묻는 것"), NotificationManager.IMPORTANCE_HIGH))
        val icon = local.androidrelay.companion.R.drawable.product_notification
        val hidden = Notification.Builder(context, CARD_CHANNEL).setSmallIcon(icon).setContentTitle(UiText.text("Dopp")).build()
        val title = UiText.text(if (command) "Dopp이 명령을 실행해도 되는지 물어요" else "Dopp이 잠시 멈췄어요")
        val text = UiText.text(if (command) "열어서 명령을 보고 실행할지 정해 주세요." else "열어서 한 일을 보고 계속할지 정해 주세요.")
        val builder = Notification.Builder(context, CARD_CHANNEL)
            .setSmallIcon(icon)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .setAutoCancel(true)
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            it.action = ACTION_OPEN_CARD
            it.putExtra(EXTRA_CARD, cardId)
            builder.setContentIntent(PendingIntent.getActivity(context, CARD_ID, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        runCatching { manager.notify(CARD_ID, builder.build()) }
    }

    fun clearCard(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(CARD_ID)
    }

    fun takeCardIntent(intent: Intent?) {
        if (intent?.action != ACTION_OPEN_CARD) return
        HelperScreenModel.openedCard = intent.getStringExtra(EXTRA_CARD) ?: ""
        intent.action = null
    }

    const val KEY_CHANNEL = "helper-key"
    private const val KEY_ID = 5102

    fun postKeyOffer(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(KEY_CHANNEL, UiText.text("OpenAI 키 받기"), NotificationManager.IMPORTANCE_HIGH))
        val icon = local.androidrelay.companion.R.drawable.product_notification
        val hidden = Notification.Builder(context, KEY_CHANNEL).setSmallIcon(icon).setContentTitle(UiText.text("Dopp")).build()
        val builder = Notification.Builder(context, KEY_CHANNEL)
            .setSmallIcon(icon)
            .setContentTitle(UiText.text("Mac에서 OpenAI 키를 보냈어요"))
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .setAutoCancel(true)
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            builder.setContentIntent(PendingIntent.getActivity(context, KEY_ID, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        runCatching { manager.notify(KEY_ID, builder.build()) }
    }

    fun clearKeyOffer(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(KEY_ID)
    }
}

class HelperNoticeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val operation = intent.getStringExtra(V4HelperNotice.EXTRA_OPERATION) ?: return
        V4HelperNotice.clear(context, operation)
        if (intent.action != V4HelperNotice.ACTION_UNDO) return
        val undo = V4HelperNotice.undo ?: return
        val pending = goAsync()
        undo(context, operation) { pending.finish() }
    }
}
