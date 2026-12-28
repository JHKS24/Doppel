package local.androidrelay.companion.helper

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal typealias HelperPhoneShellPrepare = (String,HelperShellPlan,Long)->HelperPhoneShellPreparation

internal class HelperPhoneShellService(
    private val rules:HelperRules,
    private val store:HelperStore,
    private val approvals: suspend (HelperShellApprovalPrompt)->AuthorizationUse,
    private val approvalRecord:(String)->HelperApprovalRecord?,
    private val allowance:suspend (String,String)->Unit,
    private val shell:HelperShell,
    private val bindings:()->HelperShellBindings,
    runner:(()->Boolean)->HelperPhoneShellPrepare,
) {
    private val live=AtomicBoolean(false)
    private val prepare=runner(live::get)
    private val earlier=java.util.concurrent.ConcurrentHashMap<String,String>()

    suspend fun run(question:HelperQuestion,runID:String,callID:String,args:JSONObject,maskedReason:String,maskedExpected:String):JSONObject {
        val command=args.getString("command")
        val timeout=args.getLong("timeout_ms")
        if(command.isEmpty() || command.toByteArray().size>4096 || timeout !in 100..900_000) return obj("ok" to false,"reason" to "invalidCommand")
        val operationID=UUID.randomUUID().toString()
        val preflight=HelperShellContentPolicy.preflight(command)
        if(preflight.disposition==HelperShellPreflightDisposition.REFUSE) {
            val receipt=obj("operationID" to operationID,"kind" to "shell","state" to "denied","errorCode" to preflight.reason,
                "classification" to "unverified","approvedBy" to JSONObject.NULL)
            store.recordUnstartedShell(runID,operationID,receipt)
            return obj("ok" to false,"reason" to preflight.reason,"receipt" to receipt)
        }
        val authority=store.localAuthority()
        if(!authority.effectiveShellEnabled) return obj("ok" to false,"reason" to "shellDisabled")
        allowance(runID,"shell")
        val plan=try {shell.phone(command,bindings())} catch(error:HelperShellRejection) {
            return obj("ok" to false,"reason" to error.reason.wire,"hint" to error.hint)
        }
        live.set(true)
        var preparation:HelperPhoneShellPreparation?=null
        try {
            val prepared=try {
                prepare(command,plan,timeout).also {preparation=it}.ready.awaitValue()
            } catch(error:CancellationException) {
                throw error
            } catch(error:Exception) {
                val receipt=obj("operationID" to operationID,"kind" to "shell","errorCode" to "runnerUnavailable",
                    "state" to if(error is TimeoutException) "expired" else "cancelledBeforeStart",
                    "classification" to plan.classification.wire,"approvedBy" to JSONObject.NULL)
                store.recordUnstartedShell(runID,operationID,receipt)
                return obj("ok" to false,"reason" to "runnerUnavailable","hint" to "continueWithoutShell","receipt" to receipt)
            }
            val context=HelperApprovalContext(store.installationID,HelperPhoneShellProtocol.SHELL_UID.toLong(),plan.shellPath,
                plan.executablePaths,null,"/","phone-shell-v2","phone:${store.installationID}:${question.invocation.target.peerBinding}",
                plan.originalCommandDigest,plan.executionPlanDigest,rules.authorityPolicyHash,rules.shellPolicyHash,timeout,HelperOutputLimits())
            val request=HelperAuthorizationRequest(context,runID,callID,operationID,Long.MAX_VALUE,Long.MAX_VALUE)
            val ownerRequired = preflight.disposition == HelperShellPreflightDisposition.ASK_OWNER
            val judgeRequest = if (ownerRequired) null else HelperJudgeRequest("phone",command,plan.originalCommandDigest,plan.classification,question.text,
                maskedReason,maskedExpected,earlier[runID],question)
            val prompt=HelperShellApprovalPrompt.phone(request,command,plan.canonicalText ?: command,plan.classification,
                plan.redactedCommandLabel,HelperGrantDisplay(store.installationID,"이 폰",null),maskedReason,maskedExpected,
                judgeRequest=judgeRequest,ownerRequired=ownerRequired)
            val use=try {approvals(prompt)} catch(error:HelperFailure) {
                val record=approvalRecord(operationID);val explanation=record?.explanation?.persisted(command)
                val receipt=obj("operationID" to operationID,"kind" to "shell","state" to "denied","errorCode" to error.code.wireCode,
                    "classification" to plan.classification.wire,"approvedBy" to if(error.detail?.optString("approvedBy")=="judge") "judge" else JSONObject.NULL,
                    "judgeModel" to record?.judgeModel,"judgeEffort" to record?.judgeEffort,"judgeDecision" to record?.decision?.wire,
                    "explanation" to explanation?.json())
                store.recordUnstartedShell(runID,operationID,receipt)
                return obj("ok" to false,"reason" to (explanation?.why ?: error.detail?.stringOrNull("reason") ?: error.code.wireCode),"receipt" to receipt)
            }
            store.prepareAuthorizedOperation(use.authorizationID,request)
            val record=approvalRecord(use.authorizationID) ?: HelperApprovalRecord(if(use.grantID==null) "owner" else "standingGrant")
            val receipt=obj("operationID" to operationID,"kind" to "shell",
                "classification" to plan.classification.wire,"route" to plan.route.wire,"label" to plan.redactedCommandLabel,
                "approvedBy" to record.actor,"judgeModel" to record.judgeModel,"judgeEffort" to record.judgeEffort,
                "judgeDecision" to record.decision?.wire,"explanation" to record.explanation?.persisted(command)?.json())
            val result=try {
                store.commitRunOperation(runID,operationID,prepared.identity,start=prepared::commit)
                try {prepared.result.awaitValue()} catch(error:CancellationException) {
                    throw error
                } catch(error:Exception) {
                    val code=(error as? HelperFailure)?.code?.wireCode ?: "runnerUnavailable"
                    receipt.put("state","failed").put("errorCode",code)
                    store.finishRunOperation(runID,operationID,receipt)
                    return obj("ok" to false,"reason" to code,"receipt" to receipt)
                }
            } catch(error:CancellationException) {
                withContext(NonCancellable) {
                    runCatching {store.finishRunOperation(runID,operationID,receipt.put("state","unknown"),unknown=true)}
                }
                throw error
            }
            val metadata=result.metadata
            val state=when(metadata.state) {
                HelperShellResultState.FINISHED->shellExitState(metadata.exitCode,metadata.observedSignal)
                HelperShellResultState.UNKNOWN->"unknown"
                else->"failed"
            }
            val output=result.json
            receipt.put("state",state).put("result",output)
            withContext(NonCancellable) {
                store.finishRunOperation(runID,operationID,receipt,unknown=state=="unknown")
            }
            earlier.clear();earlier[runID]=canonical(output).take(16_384)
            val reason=if(metadata.state==HelperShellResultState.FINISHED) state else metadata.state.wire
            return obj("ok" to (state=="applied"),"reason" to if(state=="applied") null else reason,"receipt" to receipt)
        } finally {
            live.set(false);preparation?.close()
        }
    }

    fun cancel() {live.set(false);HelperPhoneShellCoordinator.cancelAll()}

    private suspend fun <T> CompletableFuture<T>.awaitValue():T=suspendCancellableCoroutine {continuation->
        whenComplete {value,error->
            if(!continuation.isActive) return@whenComplete
            if(error==null) continuation.resume(value) else continuation.resumeWithException(error)
        }
        continuation.invokeOnCancellation {cancel(true)}
    }
}

private fun HelperJudgeExplanation.json()=obj("what" to what,"reads" to reads,"changes" to changes,"undo" to undo,
    "connects" to connects,"risk" to risk.wire,"why" to why)
private fun HelperJudgeExplanation.persisted(command:String):HelperJudgeExplanation {
    val pieces=(listOf(command)+command.split(Regex("\\s+")).filter {piece->piece.any {it in "/=@"}}).map {it.trim('\'', '"', '`')}.filter {it.toByteArray().size>=3}.sortedByDescending {it.length}
    fun scrub(value:String):String {
        var result=value
        for(piece in pieces) result=result.replace(piece,"[명령 인자]",ignoreCase=true)
        return result.take(600)
    }
    return copy(what=scrub(what),reads=scrub(reads),changes=scrub(changes),undo=scrub(undo),connects=scrub(connects),why=scrub(why))
}
