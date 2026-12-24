package local.androidrelay.companion.helper

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

internal data class HelperPendingShellApproval(
    val id: String,
    val command: String,
    val executionCommand: String?,
    val classification: HelperShellClass,
    val maskedReason: String,
    val maskedExpected: String,
    val connectionTarget: String?,
    val timeoutMs: Long,
    val grantEligible: Boolean,
    val explanation: HelperJudgeExplanation? = null,
    val judgeDecision: HelperJudgeDecision? = null,
    val judgeModel: String? = null,
    val judgeEffort: String? = null,
)

internal enum class HelperJudgeDecision(val wire:String) { ALLOW("allow"), ASK("ask"), REFUSE("refuse") }
internal enum class HelperJudgeRisk(val wire:String) { LOW("low"), MEDIUM("medium"), HIGH("high"), CRITICAL("critical") }
internal data class HelperJudgeExplanation(val what:String,val reads:String,val changes:String,val undo:String,
    val connects:String,val risk:HelperJudgeRisk,val why:String)
internal data class HelperJudgeRequest(val device:String,val command:String,val commandDigest:String,val classification:HelperShellClass,
    val ownerQuestion:String,val helperReason:String,val helperExpectation:String,val earlierOutput:String?=null,
    val question:HelperQuestion?=null)
internal data class HelperJudgeResult(val commandDigest:String,val decision:HelperJudgeDecision,val explanation:HelperJudgeExplanation,
    val model:String,val effort:String?)
internal data class HelperApprovalRecord(val actor:String,val judgeModel:String?=null,val judgeEffort:String?=null,
    val decision:HelperJudgeDecision?=null,val explanation:HelperJudgeExplanation?=null)

internal class HelperShellApprovalPrompt private constructor(
    val card: HelperPendingShellApproval,
    val request: HelperAuthorizationRequest,
    val redactedLabel: String,
    val display: HelperGrantDisplay,
    val judgeRequest: HelperJudgeRequest?,
    val ownerRequired: Boolean,
) {
    companion object {
        fun phone(
            request: HelperAuthorizationRequest,
            originalCommand: String,
            executionCommand: String,
            classification: HelperShellClass,
            redactedLabel: String,
            display: HelperGrantDisplay,
            maskedReason: String,
            maskedExpected: String,
            connectionTarget: String? = null,
            judgeRequest: HelperJudgeRequest? = null,
            ownerRequired: Boolean = false,
        ): HelperShellApprovalPrompt {
            val eligible = classification == HelperShellClass.READ || classification == HelperShellClass.CONNECTIVITY
            return HelperShellApprovalPrompt(
                HelperPendingShellApproval(
                    id = request.operationID,
                    command = visibleCommand(originalCommand),
                    executionCommand = visibleCommand(executionCommand).takeUnless { it == visibleCommand(originalCommand) },
                    classification = classification,
                    maskedReason = maskedReason,
                    maskedExpected = maskedExpected,
                    connectionTarget = connectionTarget,
                    timeoutMs = request.context.timeoutCeilingMs,
                    grantEligible = eligible && !ownerRequired,
                ),
                request,
                redactedLabel,
                display,
                judgeRequest,
                ownerRequired,
            )
        }

        private fun visibleCommand(value: String): String = buildString {
            value.codePoints().forEach { point ->
                when {
                    point == '\t'.code -> append("\\t")
                    Character.isISOControl(point) || Character.getType(point) == Character.FORMAT.toInt() ->
                        append("\\u{").append(point.toString(16).uppercase().padStart(4, '0')).append('}')
                    else -> appendCodePoint(point)
                }
            }
        }
    }
}

internal class HelperShellApprovals(
    private val store: suspend () -> HelperStore,
    private val now: () -> Long = System::currentTimeMillis,
    private val judgeTimeoutMs: Long = 120_000,
    private val judge: suspend (HelperJudgeRequest, String, String?) -> HelperJudgeResult = { _,_,_ -> throw HelperFailure(HelperError.UNAVAILABLE) },
) {
    private sealed interface Decision {
        data class Run(val remember: Boolean) : Decision
        data object Decline : Decision
        data object Cancel : Decision
    }

    private data class Waiting(val card: HelperPendingShellApproval, val decision: CompletableDeferred<Decision>)
    private val lock = Any()
    private var waiting: Waiting? = null
    private val records = java.util.concurrent.ConcurrentHashMap<String,HelperApprovalRecord>()
    private val pendingMutable = MutableStateFlow<HelperPendingShellApproval?>(null)
    val pending: StateFlow<HelperPendingShellApproval?> = pendingMutable.asStateFlow()
    private val judgeReviewMutable = MutableStateFlow(false)
    val judgeReviewInProgress: StateFlow<Boolean> = judgeReviewMutable.asStateFlow()

    suspend fun authorize(prompt: HelperShellApprovalPrompt): AuthorizationUse {
        val current = store()
        val startAuthority=current.localAuthority()
        val saved = if (prompt.ownerRequired) null else current.matchingStandingGrant(prompt.request.context)
        if (saved != null) return current.authorize(prompt.request, saved.grantID, prompt.redactedLabel, startAuthority.epochs).also {
            records[it.authorizationID]=HelperApprovalRecord("standingGrant")
        }
        current.waitForApproval(prompt.request.runID)
        try {
        val authority=startAuthority
        val model=authority.judgeModel
        val request=prompt.judgeRequest
        val analysis=if(!prompt.ownerRequired && model!=null && request!=null && !HelperShellContentPolicy.requiresOwnerReviewForJudge(
                request.command,request.helperReason,request.helperExpectation,request.earlierOutput)) {
            review(request,model,authority.judgeEffort)
        } else null
        if(authority.approvalMode==HelperApprovalMode.JUDGE && analysis!=null) {
            when(analysis.decision) {
                HelperJudgeDecision.ALLOW -> return current.authorize(prompt.request,null,prompt.redactedLabel,startAuthority.epochs).also {
                    records[it.authorizationID]=HelperApprovalRecord("judge",analysis.model,analysis.effort,analysis.decision,analysis.explanation)
                }
                HelperJudgeDecision.REFUSE -> {
                    records[prompt.request.operationID]=HelperApprovalRecord("judge",analysis.model,analysis.effort,analysis.decision,analysis.explanation)
                    throw HelperFailure(HelperError.REFUSED,obj("reason" to analysis.explanation.why,"approvedBy" to "judge"))
                }
                HelperJudgeDecision.ASK -> Unit
            }
        }
        val card=prompt.card.copy(explanation=analysis?.explanation,judgeDecision=analysis?.decision,
            judgeModel=analysis?.model,judgeEffort=analysis?.effort)
        return when (val decision = awaitDecision(card)) {
            is Decision.Run -> {
                val grant = if (decision.remember) {
                    if (!prompt.card.grantEligible) throw HelperFailure(HelperError.FORBIDDEN)
                    current.createStandingGrant(prompt.request.context, prompt.redactedLabel, prompt.display,startAuthority.epochs)
                } else null
                current.authorize(prompt.request, grant?.grantID, prompt.redactedLabel,startAuthority.epochs).also {
                    records[it.authorizationID]=HelperApprovalRecord("owner",analysis?.model,analysis?.effort,analysis?.decision,analysis?.explanation)
                }
            }
            Decision.Decline -> {
                records[prompt.request.operationID]=HelperApprovalRecord("owner",analysis?.model,analysis?.effort,analysis?.decision,analysis?.explanation)
                throw HelperFailure(HelperError.REFUSED)
            }
            Decision.Cancel -> throw HelperFailure(HelperError.CANCELLED)
        }
        } catch(error:Exception) {
            runCatching {current.resumeAfterApproval(prompt.request.runID)}
            throw error
        }
    }

    private suspend fun review(request:HelperJudgeRequest,model:String,effort:String?):HelperJudgeResult? {
        judgeReviewMutable.value=true
        val result=CompletableDeferred<HelperJudgeResult?>()
        val detachedJob=SupervisorJob()
        val reviewScope=CoroutineScope(currentCoroutineContext().minusKey(Job)+detachedJob)
        reviewScope.launch {
            try {result.complete(judge(request,model,effort).takeIf {it.commandDigest==request.commandDigest})}
            catch(_:Exception) {result.complete(null)}
        }
        reviewScope.launch {
            kotlinx.coroutines.delay(judgeTimeoutMs)
            result.complete(null)
        }
        return try {
            val value=result.await()
            currentCoroutineContext().ensureActive()
            value
        } finally {
            detachedJob.cancel()
            judgeReviewMutable.value=false
        }
    }

    fun approvalRecord(authorizationID:String):HelperApprovalRecord?=records[authorizationID]

    fun approve(id: String, remember: Boolean): Boolean = respond(id, Decision.Run(remember)) { card ->
        !remember || card.grantEligible
    }

    fun decline(id: String): Boolean = respond(id, Decision.Decline)

    fun cancel() {
        val answer = synchronized(lock) {
            val current = waiting ?: return
            waiting = null
            pendingMutable.value = null
            current.decision
        }
        answer.complete(Decision.Cancel)
    }

    private fun respond(
        id: String,
        decision: Decision,
        accepts: (HelperPendingShellApproval) -> Boolean = { true },
    ): Boolean {
        val answer = synchronized(lock) {
            val current = waiting?.takeIf { it.card.id == id && accepts(it.card) } ?: return false
            waiting = null
            pendingMutable.value = null
            current.decision
        }
        answer.complete(decision)
        return true
    }

    private suspend fun awaitDecision(card: HelperPendingShellApproval): Decision {
        val answer = CompletableDeferred<Decision>()
        val mine = Waiting(card, answer)
        synchronized(lock) {
            if (waiting != null) throw HelperFailure(HelperError.BUSY)
            waiting = mine
            pendingMutable.value = card
        }
        return try {
            answer.await()
        } finally {
            synchronized(lock) {
                if (waiting === mine) {
                    waiting = null
                    pendingMutable.value = null
                }
            }
        }
    }
}

internal data class HelperPendingRunAllowance(val id:String,val runID:String,val questionID:String,val kind:String,
    val used:Long,val reserved:Long,val allowance:Long,val nextAllowance:Long,
    val spentNanoUSD:String,val reservedNanoUSD:String)

internal class HelperRunAllowances(private val store:suspend ()->HelperStore) {
    private data class Waiting(val card:HelperPendingRunAllowance,val answer:CompletableDeferred<Boolean>)
    private val lock=Any()
    private var waiting:Waiting?=null
    private val pendingMutable=MutableStateFlow<HelperPendingRunAllowance?>(null)
    val pending:StateFlow<HelperPendingRunAllowance?> = pendingMutable.asStateFlow()

    suspend fun ensure(runID:String,kind:String) {
        val current=store()
        var status=current.allowanceStatus(runID,kind)
        if(!status.needsMore) return
        status=current.waitForAllowance(runID,kind)
        val cost=current.questionCost(status.questionID)
        val next=try {Math.addExact(status.allowance,status.increment)} catch(_:ArithmeticException) {throw HelperFailure(HelperError.INVALID)}
        val card=HelperPendingRunAllowance("$runID:$kind:${status.allowance}",runID,status.questionID,kind,status.used,status.reserved,
            status.allowance,next,cost.getString("spentNanoUSD"),cost.getString("reservedNanoUSD"))
        if(!await(card)) throw HelperFailure(HelperError.CANCELLED)
        current.extendRunAllowance(runID,kind)
    }
    fun goOn(id:String):Boolean=respond(id,true)
    fun cancel() {
        val answer=synchronized(lock) {val current=waiting ?: return;waiting=null;pendingMutable.value=null;current.answer}
        answer.complete(false)
    }
    private fun respond(id:String,value:Boolean):Boolean {
        val answer=synchronized(lock) {val current=waiting?.takeIf {it.card.id==id} ?: return false;waiting=null;pendingMutable.value=null;current.answer}
        answer.complete(value);return true
    }
    private suspend fun await(card:HelperPendingRunAllowance):Boolean {
        val answer=CompletableDeferred<Boolean>();val mine=Waiting(card,answer)
        synchronized(lock) {if(waiting!=null) throw HelperFailure(HelperError.BUSY);waiting=mine;pendingMutable.value=card}
        return try {answer.await()} finally {synchronized(lock) {if(waiting===mine) {waiting=null;pendingMutable.value=null}}}
    }
}
