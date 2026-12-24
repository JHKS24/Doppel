package local.androidrelay.companion.helper

import android.content.Context
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal class HelperPhoneShellService(
    context:Context,
    private val rules:HelperRules,
    private val store:HelperStore,
    private val approvals: suspend (HelperShellApprovalPrompt)->AuthorizationUse,
    private val approvalRecord:(String)->HelperApprovalRecord?,
    private val allowance:suspend (String,String)->Unit,
    private val shell:HelperShell,
    private val bindings:()->HelperShellBindings,
) {
    private val live=AtomicBoolean(false)
    private val executor=HelperPhoneShellExecutor(context,shell,rules.shellPolicyHash,bindings,{live.get()})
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
            store.recordRunShellDenial(runID,operationID,receipt)
            return obj("ok" to false,"reason" to preflight.reason,"receipt" to receipt)
        }
        val authority=store.localAuthority()
        if(!authority.effectiveShellEnabled) return obj("ok" to false,"reason" to "shellDisabled")
        allowance(runID,"shell")
        val plan=try {shell.phone(command,bindings())} catch(error:HelperShellRejection) {
            return obj("ok" to false,"reason" to error.reason.wire,"hint" to error.hint)
        }
        live.set(true)
        val preparation=try {executor.prepare(command,plan,timeout)} catch(error:Exception) {
            live.set(false);return obj("ok" to false,"reason" to "runnerUnavailable")
        }
        try {
            val prepared=preparation.ready.awaitValue()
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
                store.recordRunShellDenial(runID,operationID,receipt)
                return obj("ok" to false,"reason" to (explanation?.why ?: error.detail?.stringOrNull("reason") ?: error.code.wireCode),"receipt" to receipt)
            }
            store.prepareAuthorizedOperation(use.authorizationID,request)
            store.commitRunOperation(runID,operationID,prepared.identity,start={prepared.commit()})
            val result=try {prepared.result.awaitValue()} catch(error:Exception) {
                val record=approvalRecord(use.authorizationID) ?: HelperApprovalRecord(if(use.grantID==null) "owner" else "standingGrant")
                val explanation=record.explanation?.persisted(command)
                val code=(error as? HelperFailure)?.code?.wireCode ?: "runnerUnavailable"
                val receipt=obj("operationID" to operationID,"kind" to "shell","state" to "failed",
                    "classification" to plan.classification.wire,"route" to plan.route.wire,"label" to plan.redactedCommandLabel,
                    "approvedBy" to record.actor,"judgeModel" to record.judgeModel,"judgeEffort" to record.judgeEffort,
                    "judgeDecision" to record.decision?.wire,"explanation" to explanation?.json(),"errorCode" to code)
                runCatching {store.finishRunOperation(runID,operationID,receipt)}
                return obj("ok" to false,"reason" to code,"receipt" to receipt)
            }
            val record=approvalRecord(use.authorizationID) ?: HelperApprovalRecord(if(use.grantID==null) "owner" else "standingGrant")
            val storedExplanation=record.explanation?.persisted(command)
            val receipt=obj("operationID" to operationID,"kind" to "shell",
                "state" to when(result.metadata.state) {HelperShellResultState.FINISHED->"applied";HelperShellResultState.UNKNOWN->"unknown";else->"failed"},
                "classification" to plan.classification.wire,"route" to plan.route.wire,"label" to plan.redactedCommandLabel,
                "approvedBy" to record.actor,"judgeModel" to record.judgeModel,"judgeEffort" to record.judgeEffort,
                "judgeDecision" to record.decision?.wire,"explanation" to storedExplanation?.json(),"result" to result.json)
            val unknown=result.metadata.state==HelperShellResultState.UNKNOWN
            store.finishRunOperation(runID,operationID,receipt,unknown=unknown)
            earlier.clear();earlier[runID]=canonical(result.json).take(16_384)
            return obj("ok" to (result.metadata.state==HelperShellResultState.FINISHED),
                "reason" to if(result.metadata.state==HelperShellResultState.FINISHED) null else result.metadata.state.wire,
                "result" to result.json,"receipt" to receipt)
        } finally {
            live.set(false);preparation.close()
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
    val pieces=(listOf(command)+command.split(Regex("\\s+"))).map {it.trim('\'', '"', '`')}.filter {it.toByteArray().size>=3}.sortedByDescending {it.length}
    fun scrub(value:String):String {
        var result=value
        for(piece in pieces) result=result.replace(piece,"[명령 인자]",ignoreCase=true)
        return result.take(600)
    }
    return copy(what=scrub(what),reads=scrub(reads),changes=scrub(changes),undo=scrub(undo),connects=scrub(connects),why=scrub(why))
}
