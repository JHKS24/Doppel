package local.androidrelay.companion.product.v4

import android.app.Activity
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import java.math.BigDecimal
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductBasicParts
import local.androidrelay.companion.product.ProductChoice
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductRow
import local.androidrelay.companion.product.ProductType

internal class V4HelperPages(
    activity: Activity,
    ui: ProductComponents,
    private val open: (String) -> Unit,
    private val snack: (String) -> Unit,
) : V4DoppParts(activity, ui) {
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

        val titles = mapOf(MAIN to "Dopp 설정", KEY to "OpenAI API 키", MODELS to "모델과 추론", USAGE to "사용 내역", JOURNAL to "바꾼 기록",
            ALLOW to "허용 목록", GRANTS to "다시 묻지 않는 명령")

        fun owns(id: String) = id in titles

        fun slice(id: String, state: HelperScreenState): Any = when (id) {
            MAIN -> listOf(state.settings, state.selectedModelId, state.selectedModel, state.checkedAccount, state.models.isEmpty(), state.effort,
                state.efforts, state.priceChanges.isNotEmpty(),
                state.authority, state.judgeChoices, state.grants.size, state.authorityProblem, state.canStartConversation)
            MODELS -> listOf(state.models, state.modelProblem, state.selectedModelId, state.accounts, state.checkedAccount, state.menuHidden, state.effort,
                state.efforts, state.effortSource, state.settings.catalogFetchedAtMillis,
                state.settings.catalogRefreshing, state.settings.catalogFailed, state.priceChanges)
            USAGE -> listOf(state.usage, state.settings.monthSpent, state.settings.monthPending, state.settings.monthlyLimit,
                state.settings.monthQuestions, state.settings.monthQuestionsOnMac, state.settings.monthResetsAtMillis, state.settings.budgetMode,
                state.settings.planQuestions, state.settings.plan.signedIn)
            JOURNAL -> state.journal
            ALLOW -> state.allowlist
            GRANTS -> listOf(state.grants, state.authorityProblem)
            else -> state.settings.key
        }
    }

    fun page(id: String): LinearLayout = ui.column().apply {
        if (id == MAIN) actions?.restoreConversation()
        if (id == KEY) {
            val key = V4DoppKeyPage(activity, ui, this, snack)
            live(this, closed = { actions?.keyPageClosed() }, draw = key::update)
            return@apply
        }
        var drawn: Any? = null
        live(this) { state ->
            val slice = slice(id, state)
            if (slice != drawn) {
                drawn = slice
                draw(this, id, state)
            }
        }
    }

    private fun draw(page: LinearLayout, id: String, state: HelperScreenState = HelperScreenModel.state) {
        page.removeAllViews()
        when (id) {
            MAIN -> main(page, state)
            MODELS -> models(page, state)
            USAGE -> usage(page, state)
            JOURNAL -> journal(page, state)
            ALLOW -> allowlist(page, state)
            GRANTS -> grants(page, state)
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

    private fun LinearLayout.section(title: String, vararg rows: View?) {
        val first = childCount == 0
        addView(ui.sectionCaption(UiText.text(title, "page")).apply { if (first) setPadding(paddingLeft, 0, paddingRight, paddingBottom) })
        addView(ui.panel(*rows.filterNotNull().toTypedArray()))
    }

    private fun main(page: LinearLayout, state: HelperScreenState) = with(page) {
        val settings = state.settings
        val both = settings.plan.signedIn && settings.keySaved
        section("연결",
            plan(settings),
            ui.row(UiText.text("OpenAI API 키"), HelperWords.keyStatus(settings.key), action = { open(KEY) }),
            storedSwitch(UiText.text("Mac 계정 함께 쓰기"), settings.macRoute.enabled, HelperWords.macRoute(settings.macRoute)) { actions?.setUseMacCredentials(it) },
            if (both) chosen("먼저 쓸 연결", HelperWords.route(settings.credentialOrder)) { chooseOrder(settings.credentialOrder) } else null)
        if (both) addView(ui.note(UiText.text("먼저 고른 것을 쓸 수 없으면 다른 것으로 물어요. 그때는 답 아래에 알려 드려요.")))
        section("물을 때",
            ui.row(UiText.text("모델과 추론"), HelperWords.modelLine(state), action = { open(MODELS) }).apply { detail.numbers() },
            storedSwitch(UiText.text("웹 검색"), settings.webSearch, HelperWords.webSearchDetail) { actions?.setWebSearchEnabled(it) },
            chosen("보낼 기록", HelperWords.logRange(settings.logRange)) { chooseRange(settings.logRange) })
        section("바꿀 때", *changes(state).toTypedArray())
        listOfNotNull(if (state.authorityProblem) HelperAuthorityWords.changeFailed() else null, HelperAuthorityWords.shellDetail())
            .forEachIndexed { index, line -> addView(ui.note(line).apply { if (index == 0 && state.authorityProblem) setTextColor(theme.warning) }) }
        section("한도와 기록",
            chosen("월 한도", HelperWords.money(settings.monthlyLimit), HelperWords.budgetNote(settings.budgetMode)) {
                askAmount(UiText.text("월 한도"), settings.monthlyLimit) { actions?.setMonthlyLimit(it) }
            },
            chosen("질문당 한도", HelperWords.money(settings.perQuestionCap)) {
                askAmount(UiText.text("질문당 한도"), settings.perQuestionCap) { actions?.setPerQuestionCap(it) }
            },
            spend(settings),
            ui.row(UiText.text("바꾼 기록"), action = { open(JOURNAL) }),
            ui.enabled(ui.row(UiText.text("대화 지우기"), mark = ProductMark.NONE, action = { V4DoppDialogs(activity, ui).endChat(fresh = false) }),
                state.canStartConversation))
    }

    private fun chosen(title: String, value: String, detail: String = "", action: () -> Unit) =
        ui.row(UiText.text(title), detail, value = value, mark = ProductMark.CHOOSE, action = action)

    private fun plan(settings: HelperSettingsState): View = stack(4) {
        setPadding(dp(18), dp(14), dp(14), dp(10))
        val plan = settings.plan
        add(words(HelperWords.planTitle(settings)))
        add(ui.caption(HelperWords.planDetail(plan)).apply { if (plan.signedIn && (plan.paused || plan.notEligible)) setTextColor(theme.warning) })
        plan.problem?.let { add(ui.caption(HelperWords.signInProblem(it)).apply { setTextColor(theme.warning) }) }
        if (plan.signOutUnconfirmed) add(ui.caption(HelperWords.signOutUnconfirmed))
        add(V4FlowLayout(activity, dp(8)).apply {
            when (plan.sign) {
                HelperPlanState.Sign.SIGNING_IN -> {
                    addView(row { minimumHeight = dp(48); addView(spinner(), LinearLayout.LayoutParams(dp(20), dp(20))) })
                    addView(ui.smallButton(UiText.text("그만두기")) { actions?.cancelSignIn() })
                }
                HelperPlanState.Sign.SIGNED_IN -> {
                    if (plan.paused) addView(ui.smallButton(UiText.text("다시 시도")) { actions?.retryPlan() })
                    addView(ui.smallButton(UiText.text("로그아웃")) { actions?.signOutChatGPT() })
                    addView(ui.link(UiText.text("사용량 관리")) { actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) })
                }
                HelperPlanState.Sign.SCOPE_MISSING -> {
                    addView(ui.smallButton(UiText.text("다시 허용하기")) { actions?.signInWithChatGPT() })
                    addView(ui.smallButton(UiText.text("로그아웃")) { actions?.signOutChatGPT() })
                }
                HelperPlanState.Sign.SIGNED_OUT, HelperPlanState.Sign.SIGN_IN_REQUIRED -> {
                    addView(UiText.text("ChatGPT로 계속하기").let { label ->
                        if (settings.keySaved) ui.smallButton(label) { actions?.signInWithChatGPT() } else ui.mainButton(label) { actions?.signInWithChatGPT() }
                    })
                    if (plan.canSignOut) addView(ui.smallButton(UiText.text("로그아웃")) { actions?.signOutChatGPT() })
                }
            }
        }, top = 6)
    }

    private fun chooseOrder(current: HelperRoute) {
        val routes = HelperRoute.entries
        ui.choices(UiText.text("먼저 쓸 연결"), routes.map { HelperWords.route(it) }, routes.indexOf(current)) {
            if (routes[it] != current) actions?.setCredentialOrder(routes[it])
        }
    }

    private fun spend(settings: HelperSettingsState) = ui.column().apply {
        val amounts = UiText.format("{0} / {1}", HelperWords.money(settings.monthSpent), HelperWords.money(settings.monthlyLimit))
        val pending = settings.monthPending.takeIf { it.signum() > 0 }?.let(HelperWords::pending)
        addView(ui.row(UiText.text("사용 내역"), pending.orEmpty(), value = amounts, action = { open(USAGE) }).apply {
            val usage = UiText.format("사용 내역, 이번 달 {0} 중 {1}", HelperWords.money(settings.monthlyLimit), HelperWords.money(settings.monthSpent))
            contentDescription = listOfNotNull(usage, pending).joinToString(", ")
        })
        addView(bar(settings.monthSpent, settings.monthlyLimit), LinearLayout.LayoutParams(-1, dp(4)).apply {
            marginStart = dp(18)
            marginEnd = dp(18)
            bottomMargin = dp(16)
        })
    }

    private fun bar(spent: BigDecimal, limit: BigDecimal) = ui.progress().apply {
        share = if (limit.signum() > 0) spent.divide(limit, 4, java.math.RoundingMode.HALF_UP).toFloat() else 0f
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun storedSwitch(title: String, on: Boolean, detail: CharSequence, change: (Boolean) -> Unit): ProductRow {
        lateinit var row: ProductRow
        row = ui.switchRow(title, on, detail) { wanted ->
            row.toggle?.isChecked = on
            change(wanted)
        }
        return row
    }

    private fun changes(state: HelperScreenState): List<View> {
        val authority = state.authority
        val available = authority.loaded && authority.fullAuthority
        val judge = state.judgeChoices.firstOrNull { it.id == authority.judgeModelId }
        val shell = storedSwitch(HelperAuthorityWords.shellTitle(), authority.shellOn,
            if (available) "" else HelperAuthorityWords.shellNeedsAuthority()) { actions?.setShellEnabled(it) }
        shell.toggle?.isEnabled = available
        val effort = judge?.takeIf { it.efforts.size > 1 }?.let { HelperEngineMapping.judgeEffort(it, authority.judgeEffort) }
        return listOfNotNull(
            if (state.authority.resetNoticePending) ui.row(HelperAuthorityWords.resetTitle(), HelperAuthorityWords.resetDetail(),
                ui.smallButton(UiText.text("확인")) { actions?.acknowledgeAuthorityReset() }) else null,
            chosen("적용 방식", HelperWords.applyMode(state.settings.applyMode)) { V4HelperChoices.mode(ui, state.settings.applyMode) },
            ui.row(UiText.text("허용 목록"), UiText.text("페어링, 키, 보안 설정은 빠져 있어요"), action = { open(ALLOW) }),
            shell,
            if (authority.shellOn) chosen("승인 방식", HelperAuthorityWords.approval(authority.approval)) { chooseApproval(authority) } else null,
            if (authority.shellOn) chosen("판정 모델", judge?.name ?: authority.judgeModelId?.let(HelperEngineMapping::modelName) ?: UiText.text("선택 안 함")) {
                chooseJudge(state)
            }.apply { if (authority.judgeModelId != null && judge == null) showDetail(HelperAuthorityWords.judgeUnavailable(), theme.warning) } else null,
            if (authority.shellOn && judge != null && judge.efforts.size > 1)
                chosen("판정 모델 추론", effort?.let(HelperWords::effort).orEmpty()) { chooseJudgeEffort(judge, effort) } else null,
            ui.row(UiText.text("다시 묻지 않는 명령"), value = HelperAuthorityWords.grantsCount(state.grants.size), action = { open(GRANTS) }),
        )
    }

    private fun chooseApproval(authority: HelperAuthorityState) {
        val values = HelperApproval.entries
        ui.choices(UiText.text("승인 방식"), values.map {
            ProductChoice(HelperAuthorityWords.approval(it), enabled = it != HelperApproval.JUDGE || authority.judgeModelId != null)
        }, values.indexOf(authority.approval), foot = listOfNotNull(HelperAuthorityWords.approvalDetail(),
            if (authority.judgeModelId == null) HelperAuthorityWords.judgeFirst() else null)) {
            if (values[it] != authority.approval) actions?.setApprovalMode(values[it])
        }
    }

    private fun chooseJudge(state: HelperScreenState) {
        val authority = state.authority
        val judges = listOf(null) + state.judgeChoices
        ui.choices(UiText.text("판정 모델"), judges.map { ProductChoice(it?.name ?: UiText.text("선택 안 함")) },
            judges.indexOfFirst { it?.id == authority.judgeModelId }, foot = listOf(HelperAuthorityWords.judgeDetail(authority.approval))) {
            val judge = judges[it]
            if (judge?.id != authority.judgeModelId)
                actions?.setJudge(judge?.id, judge?.let { next -> HelperEngineMapping.judgeEffort(next, authority.judgeEffort) })
        }
    }

    private fun chooseJudgeEffort(judge: HelperJudgeChoice, current: HelperEffort?) {
        ui.choices(UiText.text("판정 모델 추론"), judge.efforts.map { HelperWords.effort(it) }, judge.efforts.indexOf(current)) {
            if (judge.efforts[it] != current) actions?.setJudge(judge.id, judge.efforts[it])
        }
    }

    private fun chooseRange(current: HelperLogRange) {
        val ranges = HelperLogRange.entries
        ui.choices(UiText.text("보낼 기록"), ranges.map { HelperWords.logRange(it) }, ranges.indexOf(current)) {
            if (ranges[it] != current) actions?.setLogRange(ranges[it])
        }
    }

    private fun askAmount(title: String, current: BigDecimal, save: (BigDecimal) -> Unit) {
        val field = ui.field("$").apply {
            inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
            setText(current.stripTrailingZeros().toPlainString())
            setSelection(text.length)
            contentDescription = UiText.format("{0}, 달러", title)
        }
        ui.edit(title, field, validate = { if (HelperWords.parseAmount(it) == null) UiText.text("0보다 큰 금액을 소수 둘째 자리까지 적어 주세요") else null }) {
            HelperWords.parseAmount(it)?.let(save) != null
        }
    }

    private fun grants(page: LinearLayout, state: HelperScreenState) {
        val twentyFour = android.text.format.DateFormat.is24HourFormat(activity)
        if (state.grants.isEmpty()) page.addView(ui.empty(UiText.text("다시 묻지 않는 명령이 없어요")))
        else page.addView(ui.panel(*state.grants.map { grant ->
            val line = HelperAuthorityWords.grantLine(grant, twentyFour = twentyFour)
            ui.row(grant.label, if (grant.usable) line else line + "\n" + UiText.text("지금 규칙과 맞지 않아 쓰지 않아요"),
                ui.iconButton("trash", UiText.format("{0} 삭제", grant.label), theme.secondary) { actions?.revokeGrant(grant.id) })
        }.toTypedArray()))
        if (state.authorityProblem) page.addView(ui.note(HelperAuthorityWords.changeFailed()).apply { setTextColor(theme.warning) })
        page.addView(ui.note(HelperAuthorityWords.grantsRule()))
        if (state.grants.isEmpty()) return
        page.addView(ui.space(16))
        page.addView(ui.panel(ui.row(UiText.text("모두 지우기"), mark = ProductMark.NONE, action = {
            ui.message(UiText.text("다시 묻지 않는 명령을 모두 지울까요?"), UiText.text("지운 뒤에는 같은 명령도 다시 물어요."), listOf(
                ProductDialogAction(UiText.text("취소")),
                ProductDialogAction(UiText.text("모두 지우기"), ProductDialogAction.Role.DANGER) { actions?.revokeAllGrants() },
            ))
        })))
    }

    private fun models(page: LinearLayout, state: HelperScreenState) = with(page) {
        if (state.priceChanges.isNotEmpty()) {
            section("가격이 바뀌었어요", *state.priceChanges.map(::price).toTypedArray())
            addView(ui.note(UiText.text("오른 가격은 이미 한도 계산에 쓰고 있어요. 내린 가격은 반영을 누른 뒤에 써요.")))
            addView(ui.space(26))
        }
        addView(V4HelperChoices.models(ui, state, includePrevious = true, previousOpen = previousModelsOpen,
            onPrevious = { previousModelsOpen = !previousModelsOpen; draw(page, MODELS) },
            menuToggle = { id, account, shown -> actions?.setMenuShown(id, account, shown) },
            unofferedOpen = unofferedModelsOpen, onUnoffered = { unofferedModelsOpen = !unofferedModelsOpen; draw(page, MODELS) }) { id, account ->
            actions?.chooseModel(id, account)
        })
        addView(V4HelperChoices.efforts(ui, state, explain = true) { actions?.chooseEffort(it) })
        val fetched = state.settings.catalogFetchedAtMillis
        val twentyFour = android.text.format.DateFormat.is24HourFormat(activity)
        val failed = state.settings.catalogFailed
        addView(row {
            val inset = dp(ProductBasicParts.TEXT_INSET)
            setPadding(inset, dp(8), inset, 0)
            addView(ui.caption(when {
                state.settings.catalogRefreshing -> UiText.text("가격표를 새로 받는 중")
                failed && fetched == null -> UiText.text("가격표를 받지 못했어요")
                failed -> UiText.format("가격표를 새로 읽지 못해 {0}에 받은 표를 써요", HelperWords.relativeWhen(fetched!!, midSentence = true, twentyFour = twentyFour))
                fetched != null -> UiText.format("가격표는 {0}에 받았어요.", HelperWords.relativeWhen(fetched, midSentence = true, twentyFour = twentyFour))
                else -> UiText.text("가격표를 아직 받지 않았어요.")
            }).apply { if (failed && !state.settings.catalogRefreshing) setTextColor(theme.warning) }, LinearLayout.LayoutParams(0, -2, 1f))
            if (!state.settings.catalogRefreshing) {
                val refresh = ui.link(UiText.text(if (failed) "다시 시도" else "새로고침")) { actions?.refreshModels() }
                addView(refresh, LinearLayout.LayoutParams(-2, -2).apply { marginEnd = -refresh.paddingEnd })
            }
        })
    }

    private fun price(change: HelperPriceChange) = ui.row(change.modelName, HelperWords.priceLines(change),
        ui.smallButton(UiText.text("반영")) { actions?.acceptPrices(change.id) }.apply {
            contentDescription = UiText.format("{0} 새 가격 반영", change.modelName)
        })

    private fun usage(page: LinearLayout, state: HelperScreenState) = with(page) {
        val twentyFour = android.text.format.DateFormat.is24HourFormat(activity)
        val settings = state.settings
        val now = System.currentTimeMillis()
        addView(ui.card(ui.caption(HelperWords.month(now)),
            ui.figure(ui.noted(HelperWords.money(settings.monthSpent), UiText.format("{0} 중", HelperWords.money(settings.monthlyLimit)),
                ProductType.PAGE, ProductType.VALUE)).apply { setPadding(0, dp(4), 0, dp(14)) }).apply {
            val percent = if (settings.monthlyLimit.signum() > 0)
                settings.monthSpent.multiply(BigDecimal(100)).divide(settings.monthlyLimit, 0, java.math.RoundingMode.HALF_UP).toInt() else 0
            addView(bar(settings.monthSpent, settings.monthlyLimit).apply {
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                contentDescription = UiText.format("한도의 {0}% 사용", percent)
            }, LinearLayout.LayoutParams(-1, dp(4)))
            val phone = (settings.monthQuestions - settings.monthQuestionsOnMac).coerceAtLeast(0)
            addView(ui.caption(UiText.format("질문 {0}번, Mac에서 {1}번, 폰에서 {2}번", settings.monthQuestions, settings.monthQuestionsOnMac, phone)).numbers(),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(14) })
            val month = listOfNotNull(settings.monthPending.takeIf { it.signum() > 0 }?.let(HelperWords::pending), settings.monthResetsAtMillis?.let { HelperWords.monthReset(it, twentyFour) })
            if (month.isNotEmpty()) addView(ui.caption(month.joinToString("\n")).numbers(), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
        })
        addView(ui.note(HelperWords.budgetNote(settings.budgetMode)))
        if (settings.plan.signedIn || settings.planQuestions > 0) {
            addView(ui.space(16))
            addView(ui.panel(ui.row(UiText.text("ChatGPT 플랜"),
                UiText.format("이번 달에 {0}번 질문했어요. 사용량과 한도는 ChatGPT 설정에서 확인해 주세요.", settings.planQuestions)),
                ui.row(UiText.text("사용량 관리"), mark = ProductMark.OUTSIDE, action = { actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) })))
        }
        addView(ui.sectionCaption(UiText.text("최근 질문")))
        if (state.usage.isEmpty()) addView(ui.empty(UiText.text("아직 물어본 적이 없어요")))
        else addView(ui.panel(*state.usage.map { row -> ui.column().apply { usageRow(row, now, twentyFour) } }.toTypedArray()))
        addView(ui.space(16))
        addView(ui.panel(ui.row(UiText.text("OpenAI 사용량 열기"), mark = ProductMark.OUTSIDE, action = { actions?.openProvider(HelperProviderPage.USAGE) })))
    }

    private fun LinearLayout.usageRow(row: HelperUsageRow, now: Long, twentyFour: Boolean) {
        removeAllViews()
        val opened = row.id in openUsage
        val device = HelperWords.inSentence(HelperWords.device(row.device), row.device == HelperDevice.PHONE)
        val model = listOfNotNull(row.modelShortName, row.effort?.let { HelperWords.inSentence(HelperWords.effort(it)) }).joinToString(" ")
        val detail = listOf(HelperWords.relativeWhen(row.atMillis, now, twentyFour = twentyFour), device, model).joinToString(", ")
        val cost = when {
            row.billing == HelperRoute.CHATGPT_PLAN && row.cost.signum() == 0 -> UiText.text("플랜")
            row.settled -> HelperWords.money(row.cost)
            else -> HelperWords.approxMoney(row.cost)
        }
        addView(ui.row(row.question, detail, value = cost, mark = ProductMark.FOLD, action = {
            if (!openUsage.add(row.id)) openUsage.remove(row.id)
            usageRow(row, now, twentyFour)
        }).apply {
            showExpanded(opened)
            contentDescription = listOf(row.question, detail, HelperWords.inSentence(cost)).joinToString(", ")
        })
        val lines = ui.column().apply { setPadding(dp(18), 0, dp(14), dp(14)) }
        if (opened && row.parts.isEmpty()) lines.addView(ui.caption(UiText.format("입력 {0}, 캐시 {1}, 출력 {2} 토큰", count(row.inputTokens),
            count(row.cachedTokens), count(row.outputTokens))).apply { numbers() },
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        if (opened) row.parts.forEach { part ->
            val name = HelperAuthorityWords.usagePurpose(part.purpose)
            val head = if (row.billing == HelperRoute.CHATGPT_PLAN && part.cost.signum() == 0) UiText.format("{0}: 요청 {1}번", name, part.attempts)
                else UiText.format("{0}: 요청 {1}번, {2}", name, part.attempts,
                    HelperWords.inSentence(if (part.settled) HelperWords.money(part.cost) else HelperWords.approxMoney(part.cost)))
            lines.addView(small(head, theme.label).apply { numbers() }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
            lines.addView(ui.caption(UiText.format("입력 {0}, 캐시 {1}, 출력 {2} 토큰", count(part.inputTokens), count(part.cachedTokens),
                count(part.outputTokens))).apply { numbers() }, LinearLayout.LayoutParams(-1, -2))
        }
        if (opened) addView(lines)
    }

    private fun count(value: Int) = String.format(if (UiText.language == "en") java.util.Locale.ENGLISH else java.util.Locale.KOREAN, "%,d", value)

    private fun journal(page: LinearLayout, state: HelperScreenState) {
        if (state.journal.isEmpty()) {
            page.addView(ui.empty(UiText.text("Dopp이 바꾼 설정이 없어요")))
            return
        }
        val now = System.currentTimeMillis()
        val twentyFour = android.text.format.DateFormat.is24HourFormat(activity)
        page.addView(ui.panel(*state.journal.map { entry(it, now, twentyFour) }.toTypedArray()))
        page.addView(ui.note(UiText.text("90일 동안 남겨요")))
    }

    private fun entry(entry: HelperJournalRow, now: Long, twentyFour: Boolean): View {
        val end = when {
            entry.undo == HelperOperationUndo.Working -> ui.caption(UiText.text("되돌리는 중"))
            entry.canUndo -> ui.smallButton(UiText.text(if (entry.undo == null) "되돌리기" else "되돌리기 다시 시도")) { actions?.undo(entry.id) }.apply {
                contentDescription = UiText.format("{0}, {1}", entry.title, HelperWords.inSentence(text.toString()))
            }
            entry.note != null -> ui.caption(entry.note).apply { gravity = Gravity.END; maxWidth = dp(112) }
            else -> null
        }
        return ui.row(entry.title, listOfNotNull(entry.change, HelperWords.journalSource(entry, now, twentyFour), entry.undo?.failure).joinToString("\n"), end)
    }

    private fun allowlist(page: LinearLayout, state: HelperScreenState) {
        HelperDevice.entries.forEach { device ->
            val rows = state.allowlist.filter { it.device == device }
            if (rows.isEmpty()) return@forEach
            page.section(HelperWords.device(device), *rows.map { ui.row(it.title, if (it.automatic) "" else UiText.text("늘 먼저 물어요")) }.toTypedArray())
        }
    }
}
