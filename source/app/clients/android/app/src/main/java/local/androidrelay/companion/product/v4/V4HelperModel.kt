package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.helper.HelperError
import local.androidrelay.companion.product.DoppReminderRules

import android.os.Handler
import android.os.Looper
import java.math.BigDecimal
import java.math.RoundingMode
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.concurrent.CopyOnWriteArraySet

internal enum class HelperApplyChoice { PROPOSE_ONLY, AUTO_APPLY, FULL_AUTHORITY }
internal enum class HelperDevice { MAC, PHONE }

internal enum class HelperPurpose {
    WHY_NOT, TIDY_LOGS, CHECK_SETTINGS, FREE;
    companion object { val quick = listOf(WHY_NOT, TIDY_LOGS, CHECK_SETTINGS) }
}

internal enum class HelperEffort { LOW, MEDIUM, HIGH, XHIGH, MAX }

internal enum class HelperLogRange { THIRTY_MINUTES, TWO_HOURS, TODAY }

internal enum class HelperProviderPage { USAGE, KEYS, BILLING, LIMITS, LIMITS_GUIDE, CHATGPT_USAGE }

internal enum class HelperRoute { CHATGPT_PLAN, API_KEY }

internal enum class HelperNextRoute { CHATGPT_PLAN, API_KEY, MAC }

internal enum class HelperSignInProblem { CANCELLED, DENIED, TIMED_OUT, FAILED, OFFLINE }

internal data class HelperPlanState(
    val sign: Sign = Sign.SIGNED_OUT,
    val email: String? = null,
    val paused: Boolean = false,
    val notEligible: Boolean = false,
    val problem: HelperSignInProblem? = null,
    val signOutUnconfirmed: Boolean = false,
) {
    enum class Sign { SIGNED_OUT, SIGNING_IN, SIGNED_IN, SIGN_IN_REQUIRED, SCOPE_MISSING }
    val signedIn: Boolean get() = sign == Sign.SIGNED_IN
    val canSignOut: Boolean get() = sign != Sign.SIGNED_OUT && sign != Sign.SIGNING_IN
}

internal data class HelperMacRoute(
    val enabled: Boolean = false,
    val connected: Boolean = false,
    val accepts: Boolean = false,
    val macHasKey: Boolean = false,
    val macHasPlan: Boolean = false,
) {
    val macCanAnswer: Boolean get() = accepts && (macHasKey || macHasPlan)
}

internal data class HelperFallback(val from: HelperNextRoute, val to: HelperRoute, val reason: String)

internal enum class HelperBudgetMode { SHARED, OFFLINE, PEER_OUTDATED }

internal sealed class HelperOrigin {
    data class Screen(val destination: String, val title: String) : HelperOrigin()
    data class Problem(val text: String) : HelperOrigin()
}

internal data class HelperModelOption(
    val id: String,
    val name: String,
    val shortName: String,
    val costPerQuestion: BigDecimal?,
    val previous: Boolean,
    val inputPerMillion: BigDecimal? = null,
    val outputPerMillion: BigDecimal? = null,
    val badge: Badge? = null,
    val shutdownAtMillis: Long? = null,
    val successorName: String? = null,
    val planOnly: Boolean = false,
    val onPlan: Boolean = false,
) { enum class Badge { RECOMMENDED, NEW } }

internal data class HelperAccountModels(
    val route: HelperRoute,
    val problem: String?,
    val models: List<HelperModelOption>,
    val unoffered: List<HelperUnofferedModel> = emptyList(),
)

internal data class HelperUnofferedModel(val id: String, val name: String, val reason: Reason, val unknownLimits: List<Limit> = emptyList()) {
    enum class Reason {
        NOT_OPEN_FOR_KEY,
        PRICE_UNKNOWN,
        DOCS_UNREADABLE,
    }
    enum class Limit { CONTEXT, MAX_INPUT, MAX_OUTPUT }
}

internal enum class HelperEffortSource { PAGE, GUIDE, NONE }

internal data class HelperPriceChange(val id: String, val modelName: String, val lines: List<Line>) {
    enum class Kind { INPUT, CACHED_INPUT, OUTPUT }
    data class Line(val kind: Kind, val old: BigDecimal, val new: BigDecimal)
}

internal data class HelperEffortOption(val effort: HelperEffort, val costPerQuestion: BigDecimal?)

internal data class HelperContextChip(val id: String, val kind: Kind, val text: String) {
    enum class Kind { SCREEN, LOGS, ERROR }
}

internal data class HelperMaskedText(val parts: List<Part>) {
    sealed class Part {
        data class Text(val value: String) : Part()
        data class Masked(val name: String) : Part()
    }

    companion object {
        fun plain(value: String) = HelperMaskedText(listOf(Part.Text(value)))

        private val PILL = Regex("\\[(?:[폰맥]:)?(?:(전화|이메일|BT|IP|공인IP|앱|기기|창|Mac|폰|Wi-Fi)[0-9]+|비밀값 지움)]")

        fun parse(value: String): HelperMaskedText {
            val parts = mutableListOf<Part>()
            var at = 0
            for (match in PILL.findAll(value)) {
                if (match.range.first > at) parts += Part.Text(value.substring(at, match.range.first))
                parts += Part.Masked(HelperEngineWords.maskKind(match.groupValues[1].ifEmpty { "비밀값 지움" }))
                at = match.range.last + 1
            }
            if (at < value.length) parts += Part.Text(value.substring(at))
            return HelperMaskedText(parts)
        }
    }
}

internal sealed class HelperStepKind {
    object Collecting : HelperStepKind()
    data class ReadLogs(val device: HelperDevice, val range: HelperLogRange) : HelperStepKind()
    data class PeerState(val device: HelperDevice) : HelperStepKind()
    object Settings : HelperStepKind()
    data class Check(val name: String) : HelperStepKind()
    object ReadingMore : HelperStepKind()
    object WaitingRetry : HelperStepKind()
    object Repairing : HelperStepKind()
    data class Switching(val route: HelperRoute) : HelperStepKind()
    object Writing : HelperStepKind()
}

internal data class HelperStep(val id: String, val kind: HelperStepKind, val state: State) {
    enum class State { RUNNING, DONE, FAILED }
}

internal data class HelperProgress(val steps: List<HelperStep>, val spentSoFar: BigDecimal,
    val route: HelperNextRoute = HelperNextRoute.API_KEY)

internal enum class HelperVerdict { FOUND, LIKELY, UNCLEAR, NOT_A_PROBLEM }
internal enum class HelperLikelihood { HIGH, MEDIUM, LOW }
internal enum class HelperSystemPage { BATTERY, APP_PERMISSIONS, APP_SETTINGS }

internal data class HelperEvidenceLine(val id: String, val time: String, val text: HelperMaskedText)
internal data class HelperCause(val id: String, val title: String, val likelihood: HelperLikelihood, val evidence: List<HelperEvidenceLine>)
internal data class HelperUserStep(val id: String, val text: String, val systemPage: HelperSystemPage?)

internal data class HelperKnownCase(val id: String, val sections: List<Section>) {
    val title: String get() = HelperWords.caseTitle(id).orEmpty()
    enum class Part { SYMPTOMS, CAUSE, FIXES, HISTORY }
    data class Section(val part: Part, val lines: List<String>)
}

internal data class HelperWebLink(val url: String, val title: String, val host: String)

internal data class HelperChangePreview(val question: String, val current: String, val next: String, val impact: String, val actionTitle: String)

internal enum class HelperVerification { CHECKING, RESOLVED, NOT_YET }

internal data class HelperAppliedResult(
    val operationId: String,
    val title: String,
    val atMillis: Long,
    val detail: String?,
    val canUndo: Boolean,
    val verification: HelperVerification? = null,
    val undo: HelperOperationUndo? = null,
)

internal sealed class HelperOperationUndo {
    object Working : HelperOperationUndo()
    data class Failed(val problem: HelperApplyProblem) : HelperOperationUndo()

    val failure: String? get() = when (this) {
        Working -> null
        is Failed -> UiText.text(when (problem) {
            HelperApplyProblem.CONFLICT -> "지금 값이 바뀌어서 되돌리지 않았어요"
            HelperApplyProblem.WRONG_PEER -> "연결된 기기가 바뀌어서 되돌리지 않았어요"
            HelperApplyProblem.UNAVAILABLE -> "기기와 연결되지 않아 되돌리지 못했어요"
            HelperApplyProblem.UNKNOWN -> "되돌렸는지 확인하지 못했어요"
            else -> "되돌리지 못했어요"
        })
    }

    companion object {
        fun of(state: String?, error: HelperError?): HelperOperationUndo? = when (state) {
            "reverted" -> null
            "conflict" -> Failed(HelperApplyProblem.CONFLICT)
            "accepted", "prepared", "applying" -> Working
            "unknown" -> Failed(HelperApplyProblem.UNKNOWN)
            else -> Failed(error?.let(HelperEngineMapping::applyProblem) ?: HelperApplyProblem.FAILED)
        }
    }
}

internal enum class HelperApplyProblem {
    CONFLICT,
    UNAVAILABLE,
    NOT_NOW,
    WRONG_PEER,
    UNSUPPORTED,
    COOLDOWN,
    USER_UNDONE,
    AUTO_SLOTS_EXHAUSTED,
    NOT_FOUND,
    FAILED,
    UNKNOWN,
}

internal data class HelperProposalItem(
    val id: String,
    val title: String,
    val device: HelperDevice,
    val impact: String,
    val change: HelperChangePreview,
    val state: State,
    val action: String = "",
) {
    sealed class State {
        object Ready : State()
        object Applying : State()
        data class Applied(val result: HelperAppliedResult) : State()
        data class AutoApplied(val result: HelperAppliedResult) : State()
        data class Undone(val atMillis: Long) : State()
        data class Failed(val problem: HelperApplyProblem) : State()
        data class NotAllowed(val problem: HelperApplyProblem) : State()
    }
}

internal data class HelperAnswer(
    val verdict: HelperVerdict,
    val summary: String,
    val scopeNote: String?,
    val causes: List<HelperCause>,
    val userSteps: List<HelperUserStep>,
    val proposals: List<HelperProposalItem>,
    val logDigest: String?,
    val askBack: String?,
    val interruption: HelperInterruption?,
    val modelName: String,
    val effort: HelperEffort?,
    val cost: BigDecimal,
    val costSettled: Boolean,
    val effortFallback: HelperEffortFallback? = null,
    val route: HelperRoute = HelperRoute.API_KEY,
    val viaMac: Boolean = false,
    val fallback: HelperFallback? = null,
    val knownCases: List<HelperKnownCase> = emptyList(),
    val webSources: List<HelperWebLink> = emptyList(),
    val sentKept: Boolean = true,
)

internal sealed class HelperInterruption {
    data class OutputLimit(val longerCost: BigDecimal?) : HelperInterruption()
    object Refused : HelperInterruption()
    object WebSearchRejected : HelperInterruption()
    object CutOff : HelperInterruption()
}

internal data class HelperEffortFallback(val asked: HelperEffort, val sent: HelperEffort?)

internal sealed class HelperFailure {
    object Offline : HelperFailure()
    object KeyRejected : HelperFailure()
    object KeyUnreadable : HelperFailure()
    object Forbidden : HelperFailure()
    object CreditExhausted : HelperFailure()
    object ProviderLimit : HelperFailure()
    data class RateLimited(val retryAtMillis: Long?) : HelperFailure()
    object ProviderError : HelperFailure()
    object Redirected : HelperFailure()
    object RequestInvalid : HelperFailure()
    object InputTooLarge : HelperFailure()
    object AnswerTooLarge : HelperFailure()
    object PriceUnknown : HelperFailure()
    object ModelUnavailable : HelperFailure()
    object UnsupportedEffort : HelperFailure()
    object Deadline : HelperFailure()
    object Busy : HelperFailure()
    object StoreProblem : HelperFailure()
    data class PerQuestionCap(val cap: BigDecimal) : HelperFailure()
    data class PerQuestionCapReached(val cap: BigDecimal, val left: BigDecimal) : HelperFailure()
    data class MonthRemaining(val left: BigDecimal) : HelperFailure()
    object InvalidAnswer : HelperFailure()
    object ReplyUnreadable : HelperFailure()
    object AppProblem : HelperFailure()
    object Stopped : HelperFailure()
    object CredentialRequired : HelperFailure()
    object PlanUsageLimit : HelperFailure()
    object PlanNotEligible : HelperFailure()
    object PlanSignInRequired : HelperFailure()
    object PlanScopeMissing : HelperFailure()
    object PlanAuthorizationInvalid : HelperFailure()
    object MacRouteUnavailable : HelperFailure()
    object MacRouteLost : HelperFailure()
    data class Other(val text: String) : HelperFailure()
}

internal sealed class HelperTurnBody {
    data class Working(val progress: HelperProgress) : HelperTurnBody()
    data class Answer(val answer: HelperAnswer) : HelperTurnBody()
    data class Failed(val failure: HelperFailure) : HelperTurnBody()

    fun withoutLonger(): HelperTurnBody =
        if (this is Answer && answer.interruption is HelperInterruption.OutputLimit) Answer(answer.copy(interruption = HelperInterruption.OutputLimit(null))) else this
}

internal class HelperAttachmentItem(
    val id: String,
    val name: String,
    val kind: Kind,
    val sourceBytes: Int,
    val preparedBytes: Int,
    val pixelWidth: Int?,
    val pixelHeight: Int?,
    val thumbnail: ByteArray?,
    val excerpt: String?,
    val masking: Masking,
    val blocked: Blocked?,
) {
    enum class Kind { IMAGE, TEXT, FILE }
    enum class Masking { MASKED, IMAGE_AS_IS, FILE_AS_IS }
    data class Blocked(val code: String, val reason: String)

    private fun fields() = listOf(id, name, kind, sourceBytes, preparedBytes, pixelWidth, pixelHeight, excerpt, masking, blocked)
    override fun equals(other: Any?): Boolean {
        if (other !is HelperAttachmentItem || fields() != other.fields()) return false
        val mine = thumbnail
        val theirs = other.thumbnail
        return if (mine == null || theirs == null) mine === theirs else mine.contentEquals(theirs)
    }
    override fun hashCode() = fields().hashCode() * 31 + (thumbnail?.contentHashCode() ?: 0)
}

internal data class HelperAttachmentProblem(val name: String?, val code: String, val reason: String)

internal data class HelperTurn(val id: String, val question: String, val body: HelperTurnBody,
    val attachments: List<HelperAttachmentItem> = emptyList(),
    val run: HelperRunView? = null)

internal sealed class HelperBlock {
    object CredentialRequired : HelperBlock()
    object PlanUsageLimit : HelperBlock()
    object PlanSignInRequired : HelperBlock()
    object PlanScopeMissing : HelperBlock()
    object PlanNotEligible : HelperBlock()
    object MacAway : HelperBlock()
    object KeyUnreadable : HelperBlock()
    data class MonthlyLimit(val limit: BigDecimal, val reopensAtMillis: Long) : HelperBlock()
}

internal data class HelperPreviewValue(val id: String, val name: String, val value: HelperMaskedText)
internal data class HelperMaskedCount(val kind: String, val count: Int)

internal data class HelperPreviewSection(val id: String, val title: String, val body: Body) {
    sealed class Body {
        data class Text(val text: HelperMaskedText) : Body()
        data class Lines(val lines: List<HelperEvidenceLine>) : Body()
        data class Values(val values: List<HelperPreviewValue>) : Body()
        data class Attachments(val items: List<HelperAttachmentItem>) : Body()
    }
}

internal data class HelperPreview(
    val estimatedTokens: Int,
    val maxCost: BigDecimal,
    val masked: List<HelperMaskedCount>,
    val sections: List<HelperPreviewSection>,
    val sent: Boolean,
)

internal sealed class HelperKeyStatus {
    object None : HelperKeyStatus()
    object Checking : HelperKeyStatus()
    data class Saved(val suffix: String, val checkedAtMillis: Long?, val fromMac: Boolean = false) : HelperKeyStatus()
    object Rejected : HelperKeyStatus()
    object Unreadable : HelperKeyStatus()
}

internal enum class HelperShellKind { READ, CONNECTIVITY, MUTATION, UNVERIFIED }

internal data class HelperShellApproval(
    val id: String,
    val command: String,
    val executionCommand: String?,
    val kind: HelperShellKind,
    val reason: String,
    val expected: String,
    val connectionTarget: String?,
    val timeoutSeconds: Long,
    val grantEligible: Boolean,
    val expiresAtMillis: Long,
    val judge: HelperJudgeNote? = null,
    val decision: HelperJudgeDecision? = null,
    val judgeName: String? = null,
)

internal data class HelperKeyOffer(val id: String, val fromName: String, val suffix: String)

internal enum class HelperKeyWork { CHECKING, REJECTED, SAVE_FAILED, DELETE_FAILED }

internal enum class HelperOfferOutcome { SAVED, REJECTED, FAILED, GONE }
internal data class HelperKeyOfferResult(val offerId: String, val outcome: HelperOfferOutcome)

internal data class HelperUsageRow(
    val id: String,
    val atMillis: Long,
    val question: String,
    val device: HelperDevice,
    val modelShortName: String,
    val effort: HelperEffort?,
    val cost: BigDecimal,
    val settled: Boolean,
    val inputTokens: Int,
    val cachedTokens: Int,
    val outputTokens: Int,
    val billing: HelperRoute = HelperRoute.API_KEY,
    val parts: List<HelperUsagePart> = emptyList(),
)

internal data class HelperJournalRow(
    val id: String,
    val atMillis: Long,
    val title: String,
    val change: String?,
    val device: HelperDevice,
    val origin: HelperDevice,
    val automatic: Boolean,
    val canUndo: Boolean,
    val note: String?,
    val undo: HelperOperationUndo? = null,
)

internal data class HelperAllowRow(val id: String, val title: String, val device: HelperDevice, val automatic: Boolean)

internal data class HelperSettingsState(
    val key: HelperKeyStatus = HelperKeyStatus.None,
    val applyMode: HelperApplyChoice = HelperApplyChoice.PROPOSE_ONLY,
    val logRange: HelperLogRange = HelperLogRange.THIRTY_MINUTES,
    val monthlyLimit: BigDecimal = BigDecimal(100),
    val perQuestionCap: BigDecimal = BigDecimal.ONE,
    val monthSpent: BigDecimal = BigDecimal.ZERO,
    val monthPending: BigDecimal = BigDecimal.ZERO,
    val monthQuestions: Int = 0,
    val monthQuestionsOnMac: Int = 0,
    val monthResetsAtMillis: Long? = null,
    val budgetMode: HelperBudgetMode = HelperBudgetMode.SHARED,
    val catalogFetchedAtMillis: Long? = null,
    val catalogFailed: Boolean = false,
    val catalogRefreshing: Boolean = false,
    val monthRemaining: BigDecimal? = null,
    val planQuestions: Int = 0,
    val plan: HelperPlanState = HelperPlanState(),
    val credentialOrder: HelperRoute = HelperRoute.CHATGPT_PLAN,
    val nextRoute: HelperNextRoute? = null,
    val macRoute: HelperMacRoute = HelperMacRoute(),
    val webSearch: Boolean = true,
) {
    val keySaved: Boolean get() = key is HelperKeyStatus.Saved

    val usedShare: Double get() =
        if (monthlyLimit.signum() > 0) (monthSpent + monthPending).divide(monthlyLimit, 4, RoundingMode.HALF_UP).toDouble() else 1.0

    val monthLeft: BigDecimal get() = (monthRemaining ?: (monthlyLimit - monthSpent - monthPending)).max(BigDecimal.ZERO)
}

internal data class HelperScreenState(
    val turns: List<HelperTurn> = emptyList(),
    val planLimitTurnId: String? = null,
    val block: HelperBlock? = null,
    val chips: List<HelperContextChip> = emptyList(),
    val models: List<HelperModelOption> = emptyList(),
    val selectedModelId: String? = null,
    val modelProblem: String? = null,
    val accounts: List<HelperAccountModels> = emptyList(),
    val selectedAccount: HelperRoute? = null,
    val menuHidden: Map<HelperRoute, Set<String>> = emptyMap(),
    val effort: HelperEffort = HelperEffort.MEDIUM,
    val efforts: List<HelperEffortOption> = HelperEffort.values().map { HelperEffortOption(it, null) },
    val effortSource: HelperEffortSource = HelperEffortSource.PAGE,
    val maxCost: BigDecimal? = null,
    val preview: HelperPreview? = null,
    val previewLoading: Boolean = false,
    val settings: HelperSettingsState = HelperSettingsState(),
    val usage: List<HelperUsageRow> = emptyList(),
    val journal: List<HelperJournalRow> = emptyList(),
    val allowlist: List<HelperAllowRow> = emptyList(),
    val shellApproval: HelperShellApproval? = null,
    val keyOffer: HelperKeyOffer? = null,
    val keyWork: HelperKeyWork? = null,
    val keyOfferResult: HelperKeyOfferResult? = null,
    val priceChanges: List<HelperPriceChange> = emptyList(),
    val planNoticePending: Boolean = false,
    val attachments: List<HelperAttachmentItem> = emptyList(),
    val attachmentsAdding: Int = 0,
    val attachmentProblems: List<HelperAttachmentProblem> = emptyList(),
    val authority: HelperAuthorityState = HelperAuthorityState(),
    val judgeChoices: List<HelperJudgeChoice> = emptyList(),
    val grants: List<HelperGrantRow> = emptyList(),
    val authorityProblem: Boolean = false,
    val runPause: HelperPauseCard? = null,
    val changingConversation: Boolean = false,
) {
    val selectedModel: HelperModelOption? get() = models.firstOrNull { it.id == selectedModelId }
    val selectedModelName: String? get() = selectedModel?.name ?: selectedModelId?.let(HelperEngineMapping::modelName)
    val selectedModelShortName: String? get() = selectedModel?.shortName ?: selectedModelId?.let(HelperEngineMapping::shortModelName)
    val selectedModelUnavailable: Boolean get() = selectedModelId != null && models.isNotEmpty() && selectedModel == null
    val checkedAccount: HelperRoute? get() {
        val id = selectedModelId ?: return null
        val order = if (settings.credentialOrder == HelperRoute.API_KEY) listOf(HelperRoute.API_KEY, HelperRoute.CHATGPT_PLAN)
            else listOf(HelperRoute.CHATGPT_PLAN, HelperRoute.API_KEY)
        val offering = order.firstOrNull { route -> accounts.firstOrNull { it.route == route }?.models?.any { it.id == id } == true }
        val listed = accounts.firstOrNull { it.route == selectedAccount }?.models.orEmpty()
        val awaitingList = listed.isEmpty() && when (selectedAccount) {
            HelperRoute.CHATGPT_PLAN -> settings.plan.signedIn
            HelperRoute.API_KEY -> settings.keySaved
            null -> false
        }
        return if (awaitingList || listed.any { it.id == id }) selectedAccount else offering ?: selectedAccount
    }
    val paysWith: HelperRoute? get() = when (settings.nextRoute) {
        HelperNextRoute.CHATGPT_PLAN -> HelperRoute.CHATGPT_PLAN
        HelperNextRoute.API_KEY -> HelperRoute.API_KEY
        HelperNextRoute.MAC -> with(settings.macRoute) {
            if (macHasPlan == macHasKey) null else if (macHasPlan) HelperRoute.CHATGPT_PLAN else HelperRoute.API_KEY
        }
        null -> if (checkedAccount == HelperRoute.CHATGPT_PLAN || selectedModel?.planOnly == true) HelperRoute.CHATGPT_PLAN else HelperRoute.API_KEY
    }
    val turnAtPlanLimit: HelperTurn? get() = turns.takeIf { block == HelperBlock.PlanUsageLimit }?.firstOrNull {
        it.id == planLimitTurnId && (it.body as? HelperTurnBody.Failed)?.failure == HelperFailure.PlanUsageLimit
    }
    fun menuModels(account: HelperAccountModels): List<HelperModelOption> {
        val hidden = menuHidden[account.route].orEmpty()
        val checked = checkedAccount
        return account.models.filter { option ->
            (option.id == selectedModelId && account.route == checked) || (!option.previous && option.id !in hidden)
        }
    }
    val working: Boolean get() = turns.any { it.body is HelperTurnBody.Working }
    val canStartConversation: Boolean get() = !changingConversation && turns.isNotEmpty() && !working
    val attachmentsHoldSending: Boolean get() = changingConversation || attachmentsAdding > 0 || attachments.any { it.blocked != null }
    val canAttach: Boolean get() = block == null && !working && !changingConversation
}

internal interface HelperScreenActions {
    fun opened(origin: HelperOrigin)
    fun restoreConversation()
    fun ask(text: String, purpose: HelperPurpose)
    fun stop()
    fun newConversation()
    fun removeChip(id: String)
    fun addUris(uris: List<String>) {}
    fun removeAttachment(id: String) {}
    fun setApplyMode(mode: HelperApplyChoice)
    fun chooseModel(id: String, account: HelperRoute)
    fun setMenuShown(id: String, account: HelperRoute, shown: Boolean)
    fun chooseEffort(effort: HelperEffort)
    fun preparePreview(text: String)
    fun closePreview()
    fun showSentPreview(turnId: String)
    fun apply(proposalId: String)
    fun undo(operationId: String)
    fun retry(turnId: String)
    fun retryLonger(turnId: String)
    fun openSystemPage(page: HelperSystemPage)
    fun saveKey(key: String)
    fun deleteKey()
    fun keyPageClosed() {}
    fun approveShell(id: String, remember: Boolean)
    fun declineShell(id: String)
    fun acceptKeyOffer(offerId: String)
    fun declineKeyOffer(offerId: String)
    fun refreshModels()
    fun acceptPrices(id: String)
    fun setLogRange(range: HelperLogRange)
    fun setMonthlyLimit(value: BigDecimal)
    fun setPerQuestionCap(value: BigDecimal)
    fun openProvider(page: HelperProviderPage)
    fun signInWithChatGPT()
    fun cancelSignIn()
    fun signOutChatGPT()
    fun retryPlan()
    fun setCredentialOrder(route: HelperRoute)
    fun setUseMacCredentials(on: Boolean)
    fun acknowledgePlanNotice()
    fun acknowledgeAuthorityReset() {}
    fun setShellEnabled(on: Boolean) {}
    fun setApprovalMode(approval: HelperApproval) {}
    fun setJudge(model: String?, effort: HelperEffort?) {}
    fun continueRun(id: String) {}
    fun undoQuestion(turnId: String) {}
    fun revokeGrant(id: String) {}
    fun revokeAllGrants() {}
    fun setWebSearchEnabled(on: Boolean) {}
    fun openWebPage(url: String) {}
}

internal object HelperScreenModel {
    @Volatile var state = HelperScreenState()
        private set
    @Volatile var actions: HelperScreenActions? = null
    @Volatile var draft = ""
    @Volatile var macDraft = ""

    fun saveDrafts(put: (String, String) -> Unit) {
        if (draft.isNotEmpty()) put(V4Destinations.DOPP, draft)
        if (macDraft.isNotEmpty()) put(V4Destinations.MAC_CHAT, macDraft)
    }

    fun restoreDrafts(saved: (String) -> String?) {
        saved(V4Destinations.DOPP)?.let { draft = it }
        saved(V4Destinations.MAC_CHAT)?.let { macDraft = it }
    }

    @Volatile var macWaiting: local.androidrelay.companion.maccontrol.DoppChatQuery? = null
    @Volatile var macPage: local.androidrelay.companion.maccontrol.DoppChatPage? = null
    @Volatile var inFront = false
        set(value) {
            val came = value && !field
            field = value
            if (came) onFront?.invoke()
        }
    @Volatile var onFront: (() -> Unit)? = null
    @Volatile var offerResultSaid: String? = null
    @Volatile var openedCard: String? = null
    private val listeners = CopyOnWriteArraySet<(HelperScreenState) -> Unit>()
    private val main by lazy { Handler(Looper.getMainLooper()) }

    fun update(transform: (HelperScreenState) -> HelperScreenState) {
        val apply = Runnable {
            val next = transform(state)
            if (next == state) return@Runnable
            state = next
            listeners.forEach { it(next) }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) apply.run() else main.post(apply)
    }

    fun observe(listener: (HelperScreenState) -> Unit): () -> Unit {
        listeners += listener
        return { listeners -= listener }
    }
}

internal object HelperWords {
    fun device(device: HelperDevice) = if (device == HelperDevice.MAC) UiText.text("Mac") else UiText.text("폰")

    fun inSentence(label: String, followsText: Boolean = true): String =
        if (followsText && UiText.language == "en") label.replaceFirstChar(Char::lowercaseChar) else label
    fun applyMode(mode: HelperApplyChoice) = UiText.text(when (mode) {
        HelperApplyChoice.PROPOSE_ONLY -> "제안만"
        HelperApplyChoice.AUTO_APPLY -> "자동 적용"
        HelperApplyChoice.FULL_AUTHORITY -> "전권"
    })
    fun applyModeShort(mode: HelperApplyChoice) = when (mode) {
        HelperApplyChoice.PROPOSE_ONLY -> UiText.text("제안만", "header")
        HelperApplyChoice.AUTO_APPLY -> UiText.text("자동 적용", "header")
        HelperApplyChoice.FULL_AUTHORITY -> UiText.text("전권", "header")
    }

    fun effort(effort: HelperEffort) = UiText.text(when (effort) {
        HelperEffort.LOW -> "낮음"
        HelperEffort.MEDIUM -> "보통"
        HelperEffort.HIGH -> "높음"
        HelperEffort.XHIGH -> "매우 높음"
        HelperEffort.MAX -> "최대"
    })

    fun quickTitle(purpose: HelperPurpose) = when (purpose) {
        HelperPurpose.WHY_NOT -> UiText.text("문제 진단")
        HelperPurpose.TIDY_LOGS -> UiText.text("기록 요약", "starter")
        HelperPurpose.CHECK_SETTINGS -> UiText.text("설정 점검", "starter")
        HelperPurpose.FREE -> ""
    }

    fun quickDetail(purpose: HelperPurpose) = when (purpose) {
        HelperPurpose.WHY_NOT -> UiText.text("지금 화면과 최근 기록으로 원인을 찾아요")
        HelperPurpose.TIDY_LOGS -> UiText.text("최근 기록을 시간 순서로 묶어 보여 줘요")
        HelperPurpose.CHECK_SETTINGS -> UiText.text("바꾸면 좋은 설정을 찾아요")
        HelperPurpose.FREE -> ""
    }

    fun step(step: HelperStep): String {
        val done = step.state == HelperStep.State.DONE
        val failed = step.state == HelperStep.State.FAILED
        return when (val kind = step.kind) {
            HelperStepKind.Collecting -> UiText.text(if (done) "현재 상태를 확인했어요" else "현재 상태 확인 중")
            HelperStepKind.ReadingMore -> UiText.text(if (done) "기록을 더 읽었어요" else "기록 더 읽는 중")
            HelperStepKind.WaitingRetry -> UiText.text(when { failed -> "다시 보내지 못했어요"; done -> "다시 보냈어요"; else -> "잠시 뒤 다시 보낼게요" })
            HelperStepKind.Repairing -> UiText.text(when { failed -> "답을 다시 받지 못했어요"; done -> "답을 다시 받았어요"; else -> "답 다시 받는 중" })
            is HelperStepKind.ReadLogs -> {
                val place = logs(kind.device, kind.range)
                UiText.format(when { failed -> "{0}을 읽지 못했어요"; done -> "{0}을 읽었어요"; else -> "{0}을 읽는 중" }, place)
            }
            is HelperStepKind.PeerState -> {
                val place = UiText.text(if (kind.device == HelperDevice.MAC) "Mac 상태" else "폰 상태")
                UiText.format(when { failed -> "{0}를 받지 못했어요"; done -> "{0}를 받았어요"; else -> "{0}를 받는 중" }, place)
            }
            HelperStepKind.Settings -> UiText.text(when { failed -> "설정 값을 보지 못했어요"; done -> "설정 값을 봤어요"; else -> "설정 값을 보는 중" })
            is HelperStepKind.Check ->
                UiText.format(when { failed -> "{0} 확인하지 못했어요"; done -> "{0} 확인했어요"; else -> "{0} 확인하는 중" }, kind.name)
            is HelperStepKind.Switching -> UiText.text(if (kind.route == HelperRoute.API_KEY) {
                if (done) "API 키로 다시 물었어요" else "API 키로 다시 묻는 중"
            } else {
                if (done) "ChatGPT 플랜으로 다시 물었어요" else "ChatGPT 플랜으로 다시 묻는 중"
            })
            HelperStepKind.Writing -> UiText.text(if (done) "답을 정리했어요" else "답 정리하는 중")
        }
    }

    fun verdict(verdict: HelperVerdict) = UiText.text(when (verdict) {
        HelperVerdict.FOUND -> "원인 찾음"
        HelperVerdict.LIKELY -> "원인으로 보여요"
        HelperVerdict.UNCLEAR -> "아직 모름"
        HelperVerdict.NOT_A_PROBLEM -> "문제 아님"
    })

    fun likelihood(value: HelperLikelihood) = UiText.text(when (value) {
        HelperLikelihood.HIGH -> "가능성 높음"
        HelperLikelihood.MEDIUM -> "가능성 중간"
        HelperLikelihood.LOW -> "가능성 낮음"
    })

    fun systemPage(page: HelperSystemPage) = UiText.text(when (page) {
        HelperSystemPage.BATTERY -> "배터리 설정 열기"
        HelperSystemPage.APP_PERMISSIONS -> "앱 권한 열기"
        HelperSystemPage.APP_SETTINGS -> "앱 설정 열기"
    })

    fun logRange(range: HelperLogRange) = UiText.text(when (range) {
        HelperLogRange.THIRTY_MINUTES -> "최근 30분"
        HelperLogRange.TWO_HOURS -> "최근 2시간"
        HelperLogRange.TODAY -> "오늘"
    })

    fun logs(device: HelperDevice, range: HelperLogRange) = UiText.text(when (device) {
        HelperDevice.MAC -> when (range) {
            HelperLogRange.THIRTY_MINUTES -> "Mac 기록 30분"
            HelperLogRange.TWO_HOURS -> "Mac 기록 2시간"
            HelperLogRange.TODAY -> "오늘 Mac 기록"
        }
        HelperDevice.PHONE -> when (range) {
            HelperLogRange.THIRTY_MINUTES -> "폰 기록 30분"
            HelperLogRange.TWO_HOURS -> "폰 기록 2시간"
            HelperLogRange.TODAY -> "오늘 폰 기록"
        }
    })

    fun failure(failure: HelperFailure, twentyFour: Boolean = false): Pair<String, String?> = when (failure) {
        HelperFailure.Offline -> UiText.text("인터넷에 연결되지 않아 보내지 못했어요") to UiText.text("다시 시도")
        HelperFailure.KeyRejected -> UiText.text("키가 맞지 않아요") to UiText.text("키 바꾸기")
        HelperFailure.KeyUnreadable -> UiText.text("키를 읽지 못했어요. 다시 넣어 주세요") to UiText.text("API 키 넣기")
        HelperFailure.Forbidden -> UiText.text("이 키로는 이 요청을 보낼 수 없어요. 키나 모델을 바꿔 주세요.") to UiText.text("키 바꾸기")
        HelperFailure.CreditExhausted -> UiText.text("OpenAI 크레딧이 떨어졌어요") to UiText.text("결제 열기")
        HelperFailure.ProviderLimit -> UiText.text("OpenAI 쪽 지출 한도에 도달했어요") to UiText.text("한도 열기")
        is HelperFailure.RateLimited -> (failure.retryAtMillis?.let {
            UiText.format("OpenAI가 요청을 잠시 막았어요. {0}부터 다시 보낼 수 있어요", time(it, twentyFour))
        } ?: UiText.text("OpenAI가 요청을 잠시 막았어요")) to UiText.text("다시 시도")
        HelperFailure.ProviderError -> UiText.text("OpenAI가 응답하지 않아요") to UiText.text("다시 시도")
        HelperFailure.Redirected -> UiText.text("OpenAI가 다른 주소로 보내서 멈췄어요") to null
        HelperFailure.RequestInvalid -> UiText.text("요청을 준비하지 못했어요") to null
        HelperFailure.InputTooLarge -> UiText.text("보낼 내용이 너무 많아 보내지 않았어요") to UiText.text("보낼 기록 바꾸기")
        HelperFailure.PriceUnknown -> UiText.text("가격을 몰라서 보내지 않았어요") to UiText.text("가격 보기")
        HelperFailure.ModelUnavailable -> UiText.text("이 모델을 아직 못 써요") to UiText.text("모델 바꾸기")
        HelperFailure.UnsupportedEffort -> UiText.text("이 모델은 고른 추론 단계를 지원하지 않아요") to UiText.text("추론 바꾸기")
        HelperFailure.Deadline -> UiText.text("시간이 너무 오래 걸려 멈췄어요") to UiText.text("다시 시도")
        HelperFailure.Busy -> UiText.text("다른 질문에 답하는 중이에요") to null
        HelperFailure.StoreProblem -> UiText.text("사용량 기록을 읽지 못해 보내지 않았어요") to null
        is HelperFailure.PerQuestionCap ->
            UiText.format("질문당 한도({0})로는 이 질문을 보낼 수 없어요", money(failure.cap)) to UiText.text("질문당 한도 바꾸기")
        is HelperFailure.PerQuestionCapReached ->
            UiText.format("질문당 한도({0})에서 남은 금액({1})으로는 다음 요청을 보낼 수 없어 멈췄어요", money(failure.cap), money(failure.left)) to UiText.text("질문당 한도 바꾸기")
        is HelperFailure.MonthRemaining ->
            UiText.format("이번 달 한도가 {0}만 남아 보내지 않았어요", money(failure.left)) to UiText.text("한도 바꾸기")
        HelperFailure.InvalidAnswer -> UiText.text("답의 형식이 맞지 않아 보여 주지 않았어요") to UiText.text("다시 시도")
        HelperFailure.ReplyUnreadable -> UiText.text("OpenAI의 응답을 읽지 못했어요") to UiText.text("다시 시도")
        HelperFailure.AppProblem -> UiText.text("앱에서 문제가 생겨 답변을 마치지 못했어요") to UiText.text("다시 시도")
        HelperFailure.AnswerTooLarge -> UiText.text("받은 답이 너무 커서 보여 주지 않았어요") to UiText.text("다시 시도")
        HelperFailure.Stopped -> UiText.text("멈췄어요") to null
        HelperFailure.CredentialRequired -> UiText.text("API 키나 ChatGPT 로그인이 필요해요") to UiText.text("Dopp 설정")
        HelperFailure.PlanUsageLimit -> UiText.text("사용 한도에 도달했어요") to UiText.text("사용량 관리")
        HelperFailure.PlanNotEligible -> UiText.text("이 ChatGPT 계정은 플랜으로 쓸 수 없어요") to UiText.text("API 키 넣기")
        HelperFailure.PlanSignInRequired -> UiText.text("ChatGPT에 다시 로그인해 주세요") to UiText.text("ChatGPT로 계속하기")
        HelperFailure.PlanScopeMissing -> UiText.text("ChatGPT 플랜 사용을 허용하지 않았어요") to UiText.text("다시 허용하기")
        HelperFailure.PlanAuthorizationInvalid -> UiText.text("필요한 로그인 권한이 없어요. 다시 로그인해 주세요.") to UiText.text("ChatGPT로 계속하기")
        HelperFailure.MacRouteUnavailable -> UiText.text("Mac과 연결되지 않아 보내지 못했어요") to UiText.text("다시 시도")
        HelperFailure.MacRouteLost -> UiText.text("Mac과 끊겨서 마치지 못했어요") to UiText.text("다시 시도")
        is HelperFailure.Other -> failure.text to UiText.text("다시 시도")
    }

    val planLimitDetail: String get() = UiText.text("ChatGPT 설정에서 플랜이나 이 앱의 한도를 확인해 주세요.")

    fun route(route: HelperRoute) = UiText.text(if (route == HelperRoute.CHATGPT_PLAN) "ChatGPT 플랜" else "API 키")

    fun nextRoute(settings: HelperSettingsState): String = when (settings.nextRoute) {
        HelperNextRoute.CHATGPT_PLAN -> route(HelperRoute.CHATGPT_PLAN)
        HelperNextRoute.API_KEY -> route(HelperRoute.API_KEY)
        HelperNextRoute.MAC -> UiText.text("Mac 계정")
        null -> UiText.text(if (settings.plan.signedIn || settings.keySaved || settings.macRoute.enabled) "지금 쓸 수 없어요" else "로그인 필요")
    }

    fun accountProblem(error: HelperError): String = UiText.text(when (error) {
        HelperError.CREDENTIAL_REQUIRED, HelperError.NO_KEY -> "키가 없어요"
        HelperError.KEY_UNAVAILABLE -> "키를 읽지 못했어요"
        HelperError.UNAUTHORIZED -> "키가 맞지 않아요"
        HelperError.PLAN_SIGN_IN_REQUIRED, HelperError.PLAN_AUTHORIZATION_INVALID -> "로그인이 필요해요"
        HelperError.PLAN_SCOPE_MISSING -> "다시 로그인해야 해요"
        HelperError.PLAN_NOT_ELIGIBLE -> "이 플랜으로는 쓸 수 없어요"
        HelperError.PLAN_USAGE_LIMIT -> "사용 한도에 도달했어요"
        else -> "지금 쓸 수 없어요"
    })

    fun fallback(fallback: HelperFallback): String = UiText.text(if (fallback.from == HelperNextRoute.MAC) {
        val key = fallback.to == HelperRoute.API_KEY
        when (fallback.reason) {
            "versionMismatch" -> if (key) "Mac과 폰의 앱 버전이 달라 이 폰의 API 키로 보냈어요. 두 앱을 업데이트해 주세요."
                else "Mac과 폰의 앱 버전이 달라 이 폰의 ChatGPT 플랜으로 보냈어요. 두 앱을 업데이트해 주세요."
            "attachmentUnsupported" -> if (key) "Mac 앱이 사진과 파일을 받지 못해 이 폰의 API 키로 보냈어요. Mac 앱을 업데이트해 주세요."
                else "Mac 앱이 사진과 파일을 받지 못해 이 폰의 ChatGPT 플랜으로 보냈어요. Mac 앱을 업데이트해 주세요."
            else -> if (key) "Mac 계정을 쓸 수 없어 이 폰의 API 키로 보냈어요" else "Mac 계정을 쓸 수 없어 이 폰의 ChatGPT 플랜으로 보냈어요"
        }
    } else if (fallback.to == HelperRoute.API_KEY) when (fallback.reason) {
        "planUsageLimit" -> "플랜 한도에 도달해 API 키로 보냈어요"
        "planNotEligible" -> "이 계정은 플랜으로 쓸 수 없어 API 키로 보냈어요"
        "planSignInRequired", "planScopeMissing", "planAuthorizationInvalid" -> "ChatGPT 로그인을 쓸 수 없어 API 키로 보냈어요"
        "modelUnavailable" -> "이 모델은 플랜으로 쓸 수 없어 API 키로 보냈어요"
        else -> "ChatGPT 플랜을 쓸 수 없어 API 키로 보냈어요"
    } else when (fallback.reason) {
        "monthlyLimit" -> "API 키 월 한도에 도달해 ChatGPT 플랜으로 보냈어요"
        "questionLimit" -> "질문당 한도를 넘어 ChatGPT 플랜으로 보냈어요"
        "creditExhausted" -> "OpenAI 크레딧이 떨어져 ChatGPT 플랜으로 보냈어요"
        "unauthorized", "rejected" -> "키가 맞지 않아 ChatGPT 플랜으로 보냈어요"
        "modelUnavailable", "priceUnknown" -> "이 모델은 API 키로 쓸 수 없어 ChatGPT 플랜으로 보냈어요"
        else -> "API 키를 쓸 수 없어 ChatGPT 플랜으로 보냈어요"
    })

    fun planTitle(settings: HelperSettingsState) = UiText.text(when (settings.plan.sign) {
        HelperPlanState.Sign.SIGNED_OUT -> "ChatGPT 플랜 사용"
        HelperPlanState.Sign.SIGNING_IN -> "브라우저에서 로그인을 마쳐 주세요"
        HelperPlanState.Sign.SIGNED_IN -> if (settings.nextRoute == HelperNextRoute.CHATGPT_PLAN) "ChatGPT 플랜 사용 중" else "ChatGPT 플랜"
        HelperPlanState.Sign.SIGN_IN_REQUIRED -> "ChatGPT에 다시 로그인해 주세요"
        HelperPlanState.Sign.SCOPE_MISSING -> "ChatGPT 플랜 사용을 허용하지 않았어요"
    })

    fun planDetail(plan: HelperPlanState): String = when (plan.sign) {
        HelperPlanState.Sign.SIGNED_OUT ->
            UiText.text("Dopp 질문을 ChatGPT 플랜이나 크레딧 사용량으로 처리해요. API 키 요금과는 별개예요.")
        HelperPlanState.Sign.SIGNING_IN -> UiText.text("5분 안에 마치지 않으면 로그인을 취소해요")
        HelperPlanState.Sign.SIGNED_IN -> when {
            plan.notEligible -> UiText.text("이 계정은 플랜으로 쓸 수 없어요")
            plan.paused -> UiText.text("사용 한도에 도달해 플랜으로 묻지 않고 있어요")
            else -> plan.email ?: UiText.text("로그인했어요")
        }
        HelperPlanState.Sign.SIGN_IN_REQUIRED -> plan.email ?: UiText.text("로그인이 풀렸어요")
        HelperPlanState.Sign.SCOPE_MISSING -> UiText.text("로그인할 때 플랜 사용도 허용해야 물어볼 수 있어요")
    }

    fun offerOutcome(outcome: HelperOfferOutcome) = UiText.text(when (outcome) {
        HelperOfferOutcome.SAVED -> "키를 저장했어요"
        HelperOfferOutcome.REJECTED -> "OpenAI가 이 키를 받지 않았어요. 키를 다시 확인해 주세요."
        HelperOfferOutcome.FAILED -> "키를 저장하지 못했어요. 다시 시도해 주세요."
        HelperOfferOutcome.GONE -> "키를 받지 못했어요. Mac에서 다시 보내 주세요."
    })

    fun signInProblem(problem: HelperSignInProblem) = UiText.text(when (problem) {
        HelperSignInProblem.CANCELLED -> "로그인을 취소했어요"
        HelperSignInProblem.DENIED -> "OpenAI 화면에서 허용하지 않아 로그인하지 못했어요. 다시 로그인해 주세요."
        HelperSignInProblem.TIMED_OUT -> "5분 안에 마치지 않아 로그인을 취소했어요"
        HelperSignInProblem.FAILED -> "로그인을 마치지 못했어요. 다시 시도해 주세요."
        HelperSignInProblem.OFFLINE -> "인터넷에 연결되지 않아 로그인하지 못했어요"
    })

    val signOutUnconfirmed: String get() =
        UiText.text("OpenAI 쪽 연결 해제는 확인하지 못했어요. ChatGPT 설정에서 Doppel 연결을 끊을 수 있어요.")

    fun macRoute(route: HelperMacRoute) = UiText.text(when {
        !route.connected -> "Mac과 연결되면 쓸 수 있어요"
        !route.accepts -> "Mac 앱을 업데이트하면 쓸 수 있어요"
        route.macHasPlan && route.macHasKey -> "Mac의 ChatGPT 로그인이나 API 키로 대신 보내요"
        route.macHasPlan -> "Mac의 ChatGPT 로그인으로 대신 보내요"
        route.macHasKey -> "Mac의 API 키로 대신 보내요"
        else -> "Mac에 API 키나 ChatGPT 로그인이 없어요"
    })

    fun keyStatus(status: HelperKeyStatus) = when (status) {
        HelperKeyStatus.None -> UiText.text("없음")
        HelperKeyStatus.Checking -> UiText.text("확인하는 중")
        is HelperKeyStatus.Saved ->
            if (status.fromMac) UiText.format("저장됨, 끝자리 {0}, Mac에서 받음", status.suffix) else UiText.format("저장됨, 끝자리 {0}", status.suffix)
        HelperKeyStatus.Rejected -> UiText.text("OpenAI가 받지 않은 키")
        HelperKeyStatus.Unreadable -> UiText.text("키를 읽지 못했어요")
    }

    fun applyProblem(problem: HelperApplyProblem, device: HelperDevice, action: String = "") = UiText.text(when (problem) {
        HelperApplyProblem.NOT_NOW -> HelperActionWords.notNow(action)
        HelperApplyProblem.CONFLICT -> "지금 값이 바뀌어서 적용하지 않았어요"
        HelperApplyProblem.UNAVAILABLE ->
            if (device == HelperDevice.MAC) "Mac과 연결되지 않아 적용하지 못했어요" else HelperActionWords.notNow(action)
        HelperApplyProblem.WRONG_PEER -> "다른 기기로 연결이 바뀌어서 적용하지 않았어요"
        HelperApplyProblem.UNSUPPORTED ->
            if (device == HelperDevice.MAC) "Mac 앱을 업데이트하면 바꿀 수 있어요" else "폰 앱을 업데이트하면 바꿀 수 있어요"
        HelperApplyProblem.COOLDOWN -> "30분 안에 같은 설정을 다시 바꾸지 않아요"
        HelperApplyProblem.USER_UNDONE -> "되돌린 설정이라 다시 바꾸지 않았어요"
        HelperApplyProblem.AUTO_SLOTS_EXHAUSTED -> "자동으로는 한 답에 세 개까지만 바꿔요"
        HelperApplyProblem.NOT_FOUND -> "이 제안을 찾지 못했어요"
        HelperApplyProblem.FAILED -> "적용하지 못했어요"
        HelperApplyProblem.UNKNOWN -> "적용됐는지 확인하지 못했어요"
    })

    fun budgetNote(mode: HelperBudgetMode) = UiText.text(when (mode) {
        HelperBudgetMode.SHARED -> "Mac과 폰이 한도를 같이 써요"
        HelperBudgetMode.OFFLINE -> "Mac과 사용량을 맞추지 못해 남은 한도의 절반까지만 써요"
        HelperBudgetMode.PEER_OUTDATED -> "Mac 앱을 업데이트하면 사용량이 합쳐져요. 그때까지는 남은 한도의 절반까지만 써요"
    })

    fun interruption(interruption: HelperInterruption): String? = when (interruption) {
        is HelperInterruption.OutputLimit -> UiText.text("답이 길어 중간에 끊겼어요")
        HelperInterruption.Refused -> UiText.text("모델이 답을 거절했어요")
        HelperInterruption.WebSearchRejected -> null
        HelperInterruption.CutOff -> UiText.text("답이 끝까지 오지 않았어요")
    }

    fun effortFallback(fallback: HelperEffortFallback): String = fallback.sent?.let {
        UiText.format("이 모델은 ‘{0}’ 추론 단계를 지원하지 않아 ‘{1}’ 단계로 보냈어요", inSentence(effort(fallback.asked)), inSentence(effort(it)))
    } ?: UiText.format("이 모델은 ‘{0}’ 추론 단계를 지원하지 않아 모델 기본값으로 보냈어요", inSentence(effort(fallback.asked)))

    fun effortSource(source: HelperEffortSource): String? = when (source) {
        HelperEffortSource.PAGE -> null
        HelperEffortSource.GUIDE -> UiText.text("모델이 지원하지 않는 단계를 고르면 모델 기본값으로 보내고 알려 드려요.")
        HelperEffortSource.NONE -> UiText.text("문서에 이 모델의 추론 단계가 없어 모델 기본값으로 물어요.")
    }

    fun unofferedReason(model: HelperUnofferedModel): String = when (model.reason) {
        HelperUnofferedModel.Reason.NOT_OPEN_FOR_KEY -> UiText.text("이 키로는 아직 쓸 수 없어요")
        HelperUnofferedModel.Reason.PRICE_UNKNOWN -> UiText.text("가격을 몰라 키로는 물을 수 없어요")
        HelperUnofferedModel.Reason.DOCS_UNREADABLE -> if (model.unknownLimits.isEmpty()) UiText.text("OpenAI 문서를 읽지 못했어요")
            else UiText.format("문서에서 한도({0})를 읽지 못했어요", model.unknownLimits.joinToString(", ") {
                when (it) {
                    HelperUnofferedModel.Limit.CONTEXT -> UiText.text("문맥 길이")
                    HelperUnofferedModel.Limit.MAX_INPUT -> UiText.text("최대 입력")
                    HelperUnofferedModel.Limit.MAX_OUTPUT -> UiText.text("최대 출력")
                }
            })
    }

    fun priceLines(change: HelperPriceChange) = if (change.lines.isEmpty()) UiText.text("긴 입력 요금") else change.lines.mapIndexed { index, line ->
        val price = UiText.format(when (line.kind) {
            HelperPriceChange.Kind.INPUT -> "입력 {0} → {1}"
            HelperPriceChange.Kind.CACHED_INPUT -> "캐시 입력 {0} → {1}"
            HelperPriceChange.Kind.OUTPUT -> "출력 {0} → {1}"
        }, money(line.old), money(line.new))
        inSentence(price, index > 0)
    }.joinToString(", ")

    fun shutdown(atMillis: Long, successor: String?): String {
        val day = SimpleDateFormat(if (UiText.language == "en") "MMM d" else "M월 d일", locale()).format(Date(atMillis))
        return successor?.let { UiText.format("{0}에 종료돼요. 다음 모델: {1}", day, it) } ?: UiText.format("{0}에 종료돼요", day)
    }

    fun pending(amount: BigDecimal) = UiText.format("미확정 금액 {0}", money(amount))
    fun monthReset(atMillis: Long, twentyFour: Boolean) = UiText.format("한도는 {0}에 새로 시작해요", dayAndTime(atMillis, twentyFour = twentyFour))

    fun monthLeft(amount: BigDecimal) = UiText.format("이번 달 한도가 {0} 남았어요", money(amount))

    fun masked(counts: List<HelperMaskedCount>): String? {
        val items = counts.filter { it.count > 0 }.map { UiText.format("{0} {1}개", it.kind, it.count) }
        return if (items.isEmpty()) null else UiText.format("가린 것: {0}", items.joinToString(", "))
    }

    fun journalSource(row: HelperJournalRow, now: Long = System.currentTimeMillis(), twentyFour: Boolean = false): String {
        val fromMac = row.origin == HelperDevice.MAC
        val who = UiText.text(when {
            row.automatic && fromMac -> "Mac Dopp이 자동으로"
            row.automatic -> "Dopp이 자동으로"
            fromMac -> "Mac에서 내가 적용"
            else -> "내가 적용"
        })
        val device = if (row.device == HelperDevice.MAC) UiText.text("Mac") else null
        val parts = listOfNotNull(device, inSentence(who, device != null), relativeWhen(row.atMillis, now, midSentence = true, twentyFour = twentyFour))
        return parts.joinToString(", ")
    }

    fun looksLikeFailure(message: String): Boolean {
        val text = message.trim()
        return text.contains("못했어요") || text.contains("못 했어요") || text.contains("실패했어요") ||
            text.startsWith("Couldn't", ignoreCase = true) || text.startsWith("Could not", ignoreCase = true) ||
            text.contains(" failed", ignoreCase = true)
    }

    fun price(input: BigDecimal, output: BigDecimal) = UiText.format("100만 토큰에 입력 {0}, 출력 {1}", money(input), money(output))
    fun badge(badge: HelperModelOption.Badge) = UiText.text(if (badge == HelperModelOption.Badge.RECOMMENDED) "기본" else "새 모델")

    fun modelLine(state: HelperScreenState): String {
        val cost = state.efforts.firstOrNull { it.effort == state.effort }?.costPerQuestion
        val name = state.selectedModelName
        val summary = listOfNotNull(name, if (state.selectedModelUnavailable) inSentence(UiText.text("지금 쓸 수 없어요")) else null,
            chosenEffort(state, name != null), when (state.paysWith) {
                HelperRoute.CHATGPT_PLAN -> UiText.text("ChatGPT 플랜")
                HelperRoute.API_KEY -> cost?.let { inSentence(UiText.format("질문 한 번에 {0}", approxMoney(it))) }
                null -> null
            }).joinToString(", ")
        val notice = if (state.priceChanges.isNotEmpty()) UiText.text("가격이 바뀌었어요") else null
        return listOfNotNull(summary.takeIf { it.isNotEmpty() }, notice).joinToString("\n")
    }

    fun chosenEffort(state: HelperScreenState, followsText: Boolean = true): String? =
        if (state.efforts.isEmpty()) null else inSentence(effort(state.effort), followsText)

    fun chosenModel(name: String?, state: HelperScreenState): String = listOfNotNull(name, chosenEffort(state, name != null)).joinToString(", ")

    fun answerFooter(answer: HelperAnswer): String {
        val plan = answer.route == HelperRoute.CHATGPT_PLAN
        val cost = when {
            plan && answer.cost.signum() == 0 -> null
            answer.costSettled -> inSentence(money(answer.cost))
            else -> inSentence(approxMoney(answer.cost))
        }
        return listOfNotNull(answer.modelName, answer.effort?.let { inSentence(effort(it)) }, if (plan) route(HelperRoute.CHATGPT_PLAN) else null, cost, if (answer.viaMac) inSentence(UiText.text("Mac을 통해 보냄")) else null).joinToString(", ")
    }

    val webSearchDetail: String get() = UiText.text("필요할 때 웹에서 찾아봐요. 검색할 때마다 비용이 조금 더 들어요.")

    fun caseTitle(id: String): String? {
        val title = when (id) {
            "android-restricted-settings" -> "Android의 ‘제한된 설정’이 접근성과 알림 접근 허용을 막을 수 있어요"
            "cover-needs-android-14" -> "화면 가리기는 Android 14 이상에서 쓸 수 있어요"
            "cover-could-not-confirm" -> "연결이 불안정하면 폰 화면을 가렸는지 확인하지 못할 수 있어요"
            "install-unknown-apps" -> "폰에서 앱 설치를 허용해야 Doppel을 업데이트할 수 있어요"
            "wireless-debugging-needs-wifi" -> "Wi-Fi가 끊기거나 바뀌면 무선 디버깅이 꺼질 수 있어요"
            "clipboard-detection-after-debugging-off" -> "디버깅을 끄면 폰에서 복사한 글이 Mac으로 자동으로 오지 않을 수 있어요"
            "mac-local-network-privacy" -> "Mac에서 로컬 네트워크 접근을 막으면 같은 Wi-Fi에서도 바로 연결되지 않을 수 있어요"
            "mdns-or-client-isolation" -> "기기끼리 통신을 막는 Wi-Fi에서는 폰을 찾지 못할 수 있어요"
            "mobile-data-relay-latency" -> "폰이 모바일 데이터를 쓰면 조작이 늦고 화면이 가끔 멈출 수 있어요"
            "network-change-screen-restart" -> "폰이 다른 네트워크로 옮기면 폰 화면이 다시 시작돼요"
            "battery-optimization" -> "폰의 절전 설정이 연결을 끊거나 알림을 늦출 수 있어요"
            "samsung-auto-blocker" -> "삼성 ‘보안 위험 자동 차단’이 앱 설치와 업데이트를 막을 수 있어요"
            "off-timer-blocks-connection" -> "폰에서 Doppel을 꺼 두면 다시 켤 때까지 연결되지 않아요"
            "auto-reconnect-fixed-in-automatic-mode" -> "연결 방식이 자동이면 자동 다시 연결은 늘 켜져 있어요"
            "controls-after-mac-update" -> "Mac 앱을 업데이트한 뒤에는 다시 연결해야 새 조작이 폰에 보여요"
            "bank-app-debugging-off" -> "은행 앱 때문에 디버깅을 끄면 화면 조작과 자동 클립보드가 멈춰요"
            "android-clipboard-background" -> "Android 10부터는 디버깅 없이 폰의 클립보드를 자동으로 읽을 수 없어요"
            "mac-call-audio-sco" -> "일부 Mac에서는 통화 소리를 Mac으로 들을 수 없어요"
            "mediaprojection-consent-per-session" -> "화면 공유는 시작할 때마다 폰에서 허용해야 해요"
            "mediaprojection-service-and-stop" -> "폰을 잠그면 화면 공유가 끝날 수 있어요"
            "screen-capture-protected-content" -> "비밀번호 입력처럼 보호된 화면은 Mac에서 비어 보일 수 있어요"
            "accessibility-overlay-service-connection" -> "폰에서 접근성을 허용해야 화면 가리기를 쓸 수 있어요"
            "notification-listener-user-access" -> "폰에서 알림 접근을 허용해야 다른 앱의 알림이 Mac에 와요"
            "notification-otp-redaction-android-15" -> "Android 15부터는 알림의 인증번호가 가려질 수 있어요"
            "dopp-cannot-read-hidden-previews" -> "알림 미리보기를 숨기면 Dopp이 그 알림을 읽지 못해요"
            "dopp-phone-reminders-do-not-ring" -> "폰 알림이 꺼져 있으면 Dopp 미리 알림이 폰에서 울리지 않아요"
            "dopp-own-notifications-on-the-mac" -> "Dopp이 보내는 알림은 폰 알림과 따로 설정해요"
            "relay-host-python-pin" -> "Mac의 릴레이 파일이 바뀌면 다시 설치해야 해요"
            "message-journal-recovered" -> "문자 전송 기록을 읽지 못하면 따로 보관하고 새로 시작해요"
            else -> return null
        }
        return UiText.text(title)
    }

    fun casePart(part: HelperKnownCase.Part) = UiText.text(when (part) {
        HelperKnownCase.Part.SYMPTOMS -> "증상"
        HelperKnownCase.Part.CAUSE -> "원인"
        HelperKnownCase.Part.FIXES -> "해결 방법"
        HelperKnownCase.Part.HISTORY -> "있었던 일"
    })

    fun caseDescription(case: HelperKnownCase) =
        if (case.sections.isEmpty()) case.title else UiText.format("{0}, 자세히 보기", case.title)

    fun webLinkDescription(link: HelperWebLink) =
        UiText.format("{0}, 브라우저에서 열기", listOf(link.title, link.host).distinct().joinToString(", "))

    fun money(value: BigDecimal): String {
        if (value.signum() > 0 && value < BigDecimal("0.001")) return UiText.format("{0} 미만", "$0.001")
        val scale = when {
            value.signum() > 0 && value < BigDecimal("0.01") -> 3
            value >= BigDecimal.ONE && value.stripTrailingZeros().scale() <= 0 -> 0
            else -> 2
        }
        return "$" + value.setScale(scale, RoundingMode.HALF_UP).toPlainString()
    }

    fun approxMoney(value: BigDecimal) =
        if (value.signum() > 0 && value < BigDecimal("0.001")) money(value) else UiText.format("약 {0}", money(value))

    fun parseAmount(text: String): BigDecimal? {
        val plain = text.trim().removePrefix("$").replace(",", "").trim()
        if (plain.isEmpty() || !plain.matches(Regex("[0-9]+(\\.[0-9]{1,2})?|\\.[0-9]{1,2}"))) return null
        return BigDecimal(plain).takeIf { it.signum() > 0 }
    }

    fun tokens(count: Int) = UiText.format("약 {0}토큰", String.format(locale(), "%,d", count))

    private fun locale(): Locale = if (UiText.language == "en") Locale.ENGLISH else Locale.KOREAN

    fun time(millis: Long, twentyFour: Boolean = false): String = DoppReminderRules.clock(millis, UiText.language == "ko", twentyFour)

    fun dayAndTime(millis: Long, now: Long = System.currentTimeMillis(), twentyFour: Boolean = false): String {
        val years = listOf(millis, now).map { Calendar.getInstance().apply { timeInMillis = it }.get(Calendar.YEAR) }.distinct()
        val pattern = if (UiText.language == "en") (if (years.size == 1) "MMM d," else "MMM d, yyyy,")
            else (if (years.size == 1) "M월 d일" else "yyyy년 M월 d일")
        return SimpleDateFormat(pattern, locale()).format(Date(millis)) + " " + time(millis, twentyFour)
    }

    fun relativeWhen(millis: Long, now: Long = System.currentTimeMillis(), midSentence: Boolean = false, twentyFour: Boolean = false): String {
        val day = Calendar.getInstance().apply { timeInMillis = millis }
        val today = Calendar.getInstance().apply { timeInMillis = now }
        fun same(a: Calendar, b: Calendar) = a.get(Calendar.YEAR) == b.get(Calendar.YEAR) && a.get(Calendar.DAY_OF_YEAR) == b.get(Calendar.DAY_OF_YEAR)
        if (same(day, today)) return inSentence(UiText.format("오늘 {0}", time(millis, twentyFour)), midSentence)
        today.add(Calendar.DAY_OF_YEAR, -1)
        if (same(day, today)) return inSentence(UiText.format("어제 {0}", time(millis, twentyFour)), midSentence)
        return dayAndTime(millis, now, twentyFour)
    }

    fun month(millis: Long): String = SimpleDateFormat(if (UiText.language == "en") "MMMM" else "M월", locale())
        .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }.format(Date(millis))
}
