package local.androidrelay.companion.helper

import local.androidrelay.companion.UiText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.transformWhile
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.io.IOException

internal class HelperEngine(val store: HelperStore, private val rules: HelperRules, private val keys: HelperKeyProvider,
    private val http: HelperTransport, private val backend: HelperBackend, private val scope: CoroutineScope,
    private val clock: HelperClock = HelperClock(), plan:HelperPlanProvider=HelperNoPlanProvider, resolvePlanModel:suspend (String)->HelperPlanModel={throw HelperFailure(HelperError.MODEL_UNAVAILABLE)}, workers:HelperInferenceWorkers=HelperInferenceWorkers(),
    private val attachmentParts:suspend (String,List<String>,String)->List<JSONObject> = {_,_,_->emptyList()}, private val resolveModel: suspend (String) -> HelperModel) {
    val inference=HelperInference(store,rules,keys,plan,http,clock,resolveModel,resolvePlanModel,workers)
    private var activeMeta=JSONObject()
    var peerInference:HelperPeerInferenceClient?=null
    private val gate = Mutex()
    private var active: String? = null
    private var activeRun:String?=null
    private var activeFullAuthority=false
    private var activeInferenceViaPeer=false
    private var sharedBudget=false
    private var activeEndReason="completed"
    private var job: Job? = null
    private val proposals = linkedMapOf<String, HelperProposal>()
    private val loopProposals=linkedMapOf<String,MutableList<HelperProposal>>()
    private data class Prepared(val question: HelperQuestion, val context: HelperContext, val user: JSONObject, val redactor: HelperRedactor, val turns: List<JSONObject>,val fullAuthority:Boolean,val window:String)
    private var prepared: Prepared? = null
    private data class Longer(val frozen: Prepared, val history: List<Any>, val replay: HelperReplay, val turns: List<JSONObject>,
        val rounds: Int, val turnReasoning: Long, val previousOutput: Long, val input: Long, val textEstimate: Long?, val effort: String?, val shared: Boolean,
        val route: String, val payer: String, val viaPeer: Boolean, val work: HelperInferenceWorkers.Work,val runID:String,val repairs:Int,val webSources:List<HelperWebSource>)
    private class RepairableModelFailure(val violation:String,val failure:HelperFailure):Exception(violation)
    private data class ValidatedModelTurn(val output:List<JSONObject>,val calls:List<JSONObject>,val call:JSONObject?,val callID:String?=null,
        val callName:String?=null,val callArguments:JSONObject?=null,val content:List<JSONObject> = emptyList(),val answer:JSONObject?=null,val evidence:Boolean=false)
    private var longer: Longer? = null
    var sync: suspend () -> Boolean = { false }
    var applyProposal: (suspend (HelperProposal, String) -> JSONObject)? = null
    var undoOperation: (suspend (String, SettingBundle) -> JSONObject)? = null
    var localAction: (suspend (HelperProposal,String)->JSONObject)?=null
    var localShell:suspend (HelperQuestion,String,String,JSONObject,String,String)->JSONObject={_,_,_,_,_,_->throw HelperFailure(HelperError.UNAVAILABLE)}
    var peerAction:(suspend (String,Any,String,String)->JSONObject)?=null
    var peerActionsAvailable:suspend ()->Boolean={false}
    var cancelPeerOperations:suspend (String)->Unit={}
    var cancelShellOperations:()->Unit={}
    var awaitAllowance:suspend (String,String)->Unit={_,_->throw HelperFailure(HelperError.AUTO_SLOTS_EXHAUSTED)}
    init {inference.includePeerActions={peerActionsAvailable()}}
    fun knownCases(answer:JSONObject?)=HelperAnswerReferences.parse(answer).knownCases(rules)
    suspend fun sampleCost(model:HelperModel,output:Long):JSONObject {
        val enabled=store.setting("webSearchEnabled") as Boolean
        val searches=if(enabled) rules.webSearchPrice.getLong("estimatedCallsPerRequest") else 0L
        val content=searches*rules.webSearchPrice.getLong("estimatedContentTokensPerCall")
        val usage=HelperUsage(30000+content,15000,if(model.explicitCache) 5000 else 0,output=output,webSearchCalls=searches)
        val price=if(enabled) rules.priceWithWebSearch(model.price) else model.price
        return obj("nanoUSD" to HelperMoney.cost(usage,price).toString(),"usage" to usage.json(),"estimated" to true)
    }
    var probeSource: ((HelperTarget)->HelperProbeSource)?=null
    suspend fun credentials(question:HelperQuestion?=null,shared:Boolean=false):JSONObject {
        val value=inference.snapshot(question,shared);val peer=(peerInference?.status()?.copy() ?: obj("enabled" to false,"connected" to false,"accepts" to false,"apiKey" to false,"plan" to false))
            .put("attachments",peerInference?.supportsAttachments()==true)
        value.put("peer",peer)
        if (peerInference?.available()==true && (question?.attachmentIDs.isNullOrEmpty() || peer.optBoolean("attachments"))) value.put("next","peer").put("blocked",JSONObject.NULL)
        else if (peer.optBoolean("enabled") && value.optString("blocked")==HelperError.CREDENTIAL_REQUIRED.wireCode) value.put("blocked",HelperError.PEER_ROUTE_UNAVAILABLE.wireCode)
        return value
    }
    suspend fun retryPlan()=inference.credentials.retryPlan()
    suspend fun evaluateJudge(request:HelperJudgeRequest,model:String,effort:String?):HelperJudgeResult {
        val peer=if(activeInferenceViaPeer) peerInference?.takeIf {it.available()}
            ?: throw HelperFailure(HelperError.PEER_ROUTE_LOST) else null
        return HelperJudgeInference(inference,store,peer).evaluate(request,model,effort,activeRun,sharedBudget,awaitAllowance)
    }
    suspend fun preview(question:HelperQuestion,shared:Boolean=false):JSONObject {
        if (question.purpose !in HELPER_PURPOSES) throw HelperFailure(HelperError.INVALID)
        gate.withLock { if (active != null && active != question.id) throw HelperFailure(HelperError.BUSY) }
        val previewFullAuthority=currentCoroutineContext()[HelperRunContext]?.let {store.run(it.runID).fullAuthority} ?: (store.localAuthority().effectiveMode==HelperEffectiveMode.FULL_AUTHORITY)
        val window=store.setting("logWindow") as String
        val collected = backend.context(question.invocation, window)
        val peerInstallation = store.peerInstallation(question.invocation.target.peerBinding)
        val context = collected.copy(knownLiterals = collected.knownLiterals + listOfNotNull(peerInstallation?.let { it to "기기" }).toMap())
        val saved = store.conversationTurns(question.conversationID,context.knownLiterals)
        val map = store.correspondence(question.conversationID)
        val redactor = HelperRedactor(map, source = "폰")
        val selected = context.payload.copy().apply { question.excludedContext.forEach(::remove) }
        if ("recentChanges" !in question.excludedContext) selected.put("recentChanges", JSONArray(store.changes().filter { it.uint("acceptedAtUtcMs") >= clock.utc() - 86_400_000 }.take(24).map { row ->
            JSONObject().apply { listOf("actionID", "mode", "value", "state", "verification", "acceptedAtUtcMs").forEach { put(it, row.get(it)) } }
        }))
        val request=obj("purpose" to question.purpose).apply {if(previewFullAuthority) put("effectiveMode","fullAuthority").put("executionDevice","phone")}
        val attached=(HelperAttachmentReference.redactedProviderInput(JSONArray(attachmentParts(question.conversationID,question.attachmentIDs,question.model)),redactor,context.knownLiterals) as JSONArray).values().filterIsInstance<JSONObject>()
        val content=listOf(obj("type" to "input_text", "text" to canonical((redactor.redact(selected, context.knownLiterals) as JSONObject).put("request",request))))+
            attached+listOf(obj("type" to "input_text", "text" to redactor.redact(question.text, context.knownLiterals)))
        val user = obj("role" to "user", "content" to JSONArray(content))
        val allTurns=materializeAttachments(saved,question.conversationID,question.model).filterIsInstance<JSONObject>()
        val replay=HelperReplay(HelperHistory.answers(allTurns))
        val peer=peerInference?.takeIf {it.available() && (question.attachmentIDs.isEmpty() || it.supportsAttachments())}
        val peerBody=try {peer?.preview(question,earlierHistory(allTurns)+user,store.setting("webSearchEnabled") as Boolean,replay)}
            catch(e:HelperFailure) {if(e.code!=HelperError.PEER_ROUTE_UNAVAILABLE) throw e;null}
        val turns:List<JSONObject>;val body:JSONObject
        if (peerBody!=null) {
            turns=allTurns;body=peerBody
        } else {
            val model=try {inference.choose(question,shared,replay=replay) {model->fitted(question,allTurns,user,model,replay,previewFullAuthority).let {it.history to it.reasoning}}}
                catch (e:HelperFailure) {if(e.code==HelperError.CREDENTIAL_REQUIRED && peerInference?.status()?.optBoolean("enabled")==true) throw HelperFailure(HelperError.PEER_ROUTE_UNAVAILABLE,e.detail) else throw e}
            val fitted=fitted(question,allTurns,user,model,replay,previewFullAuthority);turns=fitted.turns
            body=model.body(HelperRequestBuilder(rules,rules.actions.map {it.getString("id")}.toSet(),previewFullAuthority,includePeerActions=peerActionsAvailable(),webSearchEnabled=store.setting("webSearchEnabled") as Boolean),model.effort(question.effort),fitted.history,replay=replay)
        }
        prepared = Prepared(question, context, user, redactor, turns.toList(),previewFullAuthority,window)
        val display=HelperRedactor(redactor.correspondence.toMutableMap(),source=redactor.source)
        return obj("request" to requestPreview(body,display,context.knownLiterals,replay.displayedAnswers), "maskedCounts" to JSONObject(redactor.counts.toMap()), "maximumNanoUSD" to question.capNanoUSD, "retainedTurns" to if(peerBody==null) turns.size else peerTurns(body))
    }

    private fun peerTurns(body:JSONObject):Int {
        val users=body.getJSONArray("items").values().count {(it as? JSONObject)?.optString("role")=="user"}
        return (users-1).coerceAtLeast(0)
    }

    private fun requestPreview(body:JSONObject,display:HelperRedactor,known:Map<String,String>,answers:List<JSONObject>):JSONObject {
        val masked=HelperHistory.redactedRequest(body,answers) {display.redactProviderInput(it,known)}
        body.optJSONArray("input")?.optJSONObject(0)?.takeIf {it.optString("role")=="developer"}?.let {prefix->
            masked.getJSONArray("input").put(0,prefix.copy())
        }
        return helperAttachmentPreview(masked) as JSONObject
    }

    private suspend fun materializeAttachments(values:List<Any>,conversationID:String,model:String):List<Any> =
        values.map {materializeAttachment(it,conversationID,model)}
    private suspend fun materializeAttachment(value:Any,conversationID:String,model:String):Any=when(value) {
        is JSONObject->if(value.has(HelperAttachmentReference.ID_KEY)) {
            val id=value.getString(HelperAttachmentReference.ID_KEY)
            try {
                attachmentParts(conversationID,listOf(id),model).firstOrNull() ?: throw HelperAttachmentFailure.NOT_FOUND
            } catch (_:HelperAttachmentFailure) {
                val text = MISSING_ATTACHMENT + UiText.text("이전 첨부를 보내지 못함")
                HelperAttachmentReference.annotated(obj("type" to "input_text","text" to text),id)
            }
        } else JSONObject().also {out->for(key in value.keys()) out.put(key,materializeAttachment(value.get(key),conversationID,model))}
        is JSONArray->JSONArray(materializeAttachments(value.values(),conversationID,model))
        else->value
    }

    suspend fun longerEstimate(questionID: String): JSONObject {
        val next=gate.withLock { longer?.takeIf { active==null && it.frozen.question.id==questionID && !it.work.cancelled } } ?: return obj("available" to false,"nanoUSD" to "0")
        return try {
            val value=longerQuote(next)
            obj("available" to true,"nanoUSD" to value.second.toString())
        } catch (e:HelperFailure) { if (e.code in setOf(HelperError.QUESTION_LIMIT,HelperError.MONTHLY_LIMIT,HelperError.INPUT_LIMIT,HelperError.UNAVAILABLE)) obj("available" to false,"nanoUSD" to "0") else throw e }
    }
    private suspend fun longerQuote(next:Longer):Pair<Long,Long> {
        if (next.work.cancelled) throw HelperFailure(HelperError.UNAVAILABLE)
        val run=store.run(next.runID)
        if(!run.open) throw HelperFailure(HelperError.UNAVAILABLE)
        val model=resolveModel(next.frozen.question.model);val ceiling=minOf(next.previousOutput*2,model.maxOutput)
        if (next.work.cancelled) throw HelperFailure(HelperError.UNAVAILABLE)
        val builder=HelperRequestBuilder(rules,rules.actions.map {it.getString("id")}.toSet(),run.fullAuthority,includePeerActions=peerActionsAvailable(),webSearchEnabled=store.setting("webSearchEnabled") as Boolean)
        val finalOnly=if(run.fullAuthority) false else next.rounds==4
        val previousTextEstimate=next.textEstimate ?: HelperRequestBuilder.estimate(builder.build(model,next.effort,next.history,next.previousOutput,finalOnly=finalOnly,replay=next.replay),0)
        val (_,input)=builder.fitted(HelperRouteModel.Key(model),next.effort,next.history,historyReasoning=next.turnReasoning,previousInput=next.input,previousTextEstimate=previousTextEstimate,output=ceiling,finalOnly=finalOnly,replay=next.replay)
        return store.estimate(HelperAttemptPlan(next.frozen.question,model,input,next.shared,ceiling,next.previousOutput,webSearchEnabled=builder.searchesEnabled(finalOnly)))
    }
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    fun ask(question: HelperQuestion, longerAnswer: Boolean = false): Flow<HelperEvent> = channelFlow {
        gate.withLock {
            currentCoroutineContext().ensureActive()
            if (active != null) throw HelperFailure(HelperError.BUSY)
            val next=if (longerAnswer) longer?.takeIf { it.frozen.question==question } ?: throw HelperFailure(HelperError.UNAVAILABLE) else null
            if (next?.work?.cancelled==true) {longer=null;throw HelperFailure(HelperError.CANCELLED)}
            if(next==null) longer?.let {store.closeRun(it.runID,"superseded");cancelPeerOperations(it.runID)}
            val record=if(next==null) store.beginRun(question.id,question.invocation.target.peerBinding) else store.resumeRun(next.runID)
            val work=inference.workers.register()
            longer=null;active=question.id;activeRun=record.runID;activeFullAuthority=record.fullAuthority;activeEndReason="completed"
            if(record.fullAuthority) loopProposals.getOrPut(record.runID) {mutableListOf()}
            if(next==null && prepared?.fullAuthority!=record.fullAuthority) prepared=null
            val questionJob = scope.launch(context=work,start=CoroutineStart.ATOMIC) {
                var endReason="completed"
                try {
                    gate.withLock { }
                    work.check();currentCoroutineContext().ensureActive()
                    withContext(HelperRunContext(record.runID)) {run(question, next) { send(it) }}
                    endReason=activeEndReason
                } catch (e: Exception) {
                    val failure=if(e is CancellationException) null else (e as? HelperFailure)
                        ?: HelperFailure(HelperError.UNEXPECTED_LOCAL_FAILURE,helperFailureDetail("engine.ask",e,"$"))
                    val error=if(e is CancellationException) HelperError.CANCELLED else checkNotNull(failure).code
                    endReason=error.wireCode
                    val versionMismatch=failure?.detail?.optString("reason")=="versionMismatch"
                    if(failure?.detail?.optString("reason")==HelperWebSearch.REJECTION_REASON) {
                        trySend(HelperEvent("partial",HelperWebSearch.REJECTION_MESSAGE))
                        trySend(HelperEvent("error",value=failure.detail?.let(HelperSecretRedaction::apply),error=HelperError.REFUSED))
                    } else if(record.fullAuthority && (versionMismatch || error in setOf(HelperError.QUESTION_LIMIT,HelperError.MONTHLY_LIMIT,HelperError.INPUT_LIMIT,HelperError.RESPONSE_TOO_LARGE,HelperError.PEER_ROUTE_LOST) ||
                        activeInferenceViaPeer && error in setOf(HelperError.OFFLINE,HelperError.UNAVAILABLE) && store.run(record.runID).operations.any {it.kind in CHANGING && it.used})) {
                        if(versionMismatch) endReason="versionMismatch"
                        else if(error==HelperError.OFFLINE) endReason="peerOffline"
                        else if(error==HelperError.UNAVAILABLE) endReason=HelperError.PEER_ROUTE_LOST.wireCode
                        withContext(NonCancellable) {finishSummary(question,record.runID,endReason,emit={trySend(it)})}
                    } else if(error!=HelperError.INCOMPLETE) trySend(HelperEvent("error", value=failure?.detail?.let(HelperSecretRedaction::apply), error=error))
                }
                finally {
                    if(record.fullAuthority) runCatching {cancelShellOperations()}
                    withContext(NonCancellable) {
                        try {
                            if(endReason==HelperError.INCOMPLETE.wireCode && longer?.runID==record.runID && store.run(record.runID).open) store.waitForLonger(record.runID)
                            else {longer?.takeIf {it.runID==record.runID}?.let {longer=null};store.closeRun(record.runID,endReason);cancelPeerOperations(record.runID);loopProposals.remove(record.runID)}
                        } catch (_:Exception) {
                            endReason=HelperError.STORE_ERROR.wireCode
                            trySend(HelperEvent("error",error=HelperError.STORE_ERROR))
                        }
                        gate.withLock {
                            active = null; activeRun=null;activeFullAuthority=false;activeInferenceViaPeer=false; job = null
                        }
                    }
                    if(endReason==HelperError.INCOMPLETE.wireCode) trySend(HelperEvent("error",error=HelperError.INCOMPLETE))
                    trySend(HelperEvent("stopped"));close()
                }
            }
            job=questionJob
            work.attach { questionJob.cancel() }
            questionJob.invokeOnCompletion { work.finish() }
        }
        awaitClose { }
    }
    suspend fun cancel(questionID: String) {
        runCatching {cancelShellOperations()}
        gate.withLock {
        val running=active==questionID;val waiting=longer?.takeIf {it.frozen.question.id==questionID}
        val runID=if(running) activeRun else waiting?.runID ?: store.runs().firstOrNull {it.questionID==questionID}?.runID
        try {runID?.let {store.closeRun(it,"stopped")}}
        finally {
            try {runID?.let {cancelPeerOperations(it)}} finally {
                if(running) job?.cancel()
                if(waiting!=null) longer=null
            }
        }
    } }
    suspend fun pairingChanged(binding:String) {
        store.pairingChanged(binding)
        gate.withLock {
            if(activeRun?.let {store.run(it).peerBinding!=binding}==true) job?.cancel()
            longer?.takeIf {it.frozen.question.invocation.target.peerBinding!=binding}?.let {cancelPeerOperations(it.runID);longer=null}
        }
    }
    suspend fun authorityChanged(cancelShell:Boolean=false) {
        if(cancelShell) runCatching {cancelShellOperations()}
        val closed=store.runs().filter {!it.open}.map {it.runID}.toSet()
        gate.withLock {
            if(activeRun in closed) job?.cancel()
            longer?.takeIf {it.runID in closed}?.let {longer=null;loopProposals.remove(it.runID)}
        }
        val pending=store.changes().filter {it.has("peerRunID") && it.getString("originInstallationID")==store.installationID && !it.optBoolean("peerTerminal")}
        for(runID in pending.map {it.getString("peerRunID")}.distinct().filter {it in closed}) cancelPeerOperations(runID)
    }
    fun proposal(id: String) = proposals[id] ?: throw HelperFailure(HelperError.NOT_FOUND)
    suspend fun apply(id: String, intent: String): JSONObject {
        val proposal = proposals[id] ?: throw HelperFailure(HelperError.NOT_FOUND)
        return applyProposal?.invoke(proposal, intent) ?: throw HelperFailure(HelperError.UNAVAILABLE)
    }
    suspend fun revert(id: String, expected: SettingBundle) = undoOperation?.invoke(id, expected) ?: throw HelperFailure(HelperError.UNAVAILABLE)
    private suspend fun run(q: HelperQuestion, next: Longer?, emit: suspend (HelperEvent) -> Unit) {
        val runID=checkNotNull(currentCoroutineContext()[HelperRunContext]).runID
        val record=store.run(runID)
        val fullAuthority=record.fullAuthority
        val peerVersionMismatch=record.pathSwitches.any {it.optString("reason")=="versionMismatch"}
        if (next?.work?.cancelled==true) throw HelperFailure(HelperError.CANCELLED)
        if (q.purpose !in HELPER_PURPOSES) throw HelperFailure(HelperError.INVALID)
        var peer=peerInference?.takeIf {!peerVersionMismatch && it.available() && (q.attachmentIDs.isEmpty() || it.supportsAttachments())}
        activeInferenceViaPeer=peer!=null
        val peerSkipped=if(peer!=null || peerInference?.status()?.optBoolean("enabled")!=true) null else when {
            peerVersionMismatch->"versionMismatch"
            peerInference?.available()==true->"attachmentUnsupported"
            else->HelperError.PEER_ROUTE_UNAVAILABLE.wireCode
        }
        var shared=if (peer==null) sync() else false
        sharedBudget=shared
        inference.credentials.refresh(startingQuestion=true)
        emit(HelperEvent("collecting"))
        if (next==null && (prepared?.question != q || prepared?.window != store.setting("logWindow"))) emit(HelperEvent("preview",preview(q,shared)))
        val frozen=checkNotNull(next?.frozen ?: prepared);prepared=null
        val redactor=frozen.redactor
        val display=HelperRedactor(redactor.correspondence.toMutableMap(),source=redactor.source)
        val completeTurns=(next?.turns ?: frozen.turns).toMutableList()
        val earlier=HelperReplay(HelperHistory.answers(completeTurns))
        var admissionFrom:HelperBilling?=null;var admissionReason:HelperError?=null
        var rounds=record.toolCallsUsed.toInt()
        val outputCeiling=next?.let {if(peer!=null) longerQuote(it).first else it.previousOutput*2} ?: 12000
        var largerThan=next?.previousOutput
        val localPrevious=next?.takeIf {!it.viaPeer && it.payer==store.installationID}
        var model:HelperRouteModel?=if (peer==null) try {inference.choose(q,shared,
            preferred=if(peerVersionMismatch && next?.route==HelperBilling.API_KEY.wire) HelperBilling.API_KEY else null,
            output=outputCeiling,largerThan=largerThan,finalOnly=!fullAuthority && rounds==4,previousRoute=localPrevious?.route,
            previousInput=localPrevious?.input,previousTextEstimate=localPrevious?.textEstimate,historyReasoning=localPrevious?.turnReasoning ?: 0,
            replay=next?.replay ?: earlier,selected={from,reason->admissionFrom=from;admissionReason=reason}) {model->
            if (localPrevious!=null && localPrevious.route==model.billing.wire) localPrevious.history to 0L
            else fitted(q,completeTurns,frozen.user,model,earlier).let {it.history to it.reasoning}
        }} catch(e:HelperFailure) {
            if(e.code==HelperError.CREDENTIAL_REQUIRED && peerSkipped!=null) throw HelperFailure(HelperError.PEER_ROUTE_UNAVAILABLE,e.detail)
            throw e
        } else null
        var fitted=if (model!=null) fitted(q,completeTurns,frozen.user,model,earlier) else Fitted(completeTurns.toList(),earlierHistory(completeTurns)+frozen.user,0)
        val continuing=next?.takeIf {if (peer!=null) it.viaPeer && it.payer==peer?.payer() else !it.viaPeer && it.payer==store.installationID && it.route==model?.billing?.wire}
        val history=(continuing?.history ?: fitted.history).toMutableList()
        val webSources=next?.webSources.orEmpty().toMutableSet()
        var replay=continuing?.replay?.snapshot() ?: next?.replay?.takeIf {fullAuthority}?.switched() ?: HelperReplay(earlier.displayedAnswers)
        var turnReasoning=continuing?.turnReasoning ?: 0L
        var sent=emptyList<JSONObject>()
        var effort:String?=if (continuing==null) {if (model!=null) model.effort(q.effort) else q.effort} else continuing.effort
        var reasoning=if (continuing==null) fitted.reasoning else 0;var previousInput:Long?=continuing?.input;var previousTextEstimate:Long?=continuing?.textEstimate
        val retries=HelperRetryBudget();var fellBack=false;var payer=store.installationID
        var repairs=next?.repairs ?: 0;var repairing:String?=null;var repairNote:JSONObject?=null
        activeMeta=(if (continuing!=null && peer!=null) store.conversation(q.conversationID)?.optJSONObject("answerMeta")?.copy() else null) ?: obj("route" to model?.billing?.wire,"viaPeer" to false,"fellBackFrom" to if(peerSkipped!=null) "peer" else admissionFrom?.wire,"fellBackReason" to (peerSkipped ?: admissionReason?.wireCode))
        if(next!=null && continuing==null) store.recordPathSwitch(runID,if(next.viaPeer) "peer:${next.route}" else next.route,model?.billing?.wire ?: "peer","routeChanged")
        while (true) {
            currentCoroutineContext().ensureActive()
            try {
                var record=store.checkRun(runID)
                if(fullAuthority) {
                    val cost=store.questionCost(q.id)
                    if(cost.uint("spentNanoUSD")+cost.uint("reservedNanoUSD")>=minOf(q.capNanoUSD.toLong(),(store.setting("perQuestionCap") as String).toLong())) throw HelperFailure(HelperError.QUESTION_LIMIT)
                }
                if(fullAuthority && record.count("request")>=record.requestAllowance) {awaitAllowance(runID,"request");record=store.checkRun(runID)}
                val finalOnly=if(fullAuthority) false else rounds==4
                val result=if (peer!=null) {
                    emit(HelperEvent("checking","helperInference"))
                    if(fullAuthority && !peer.supportsBudget()) throw HelperFailure(HelperError.UNSUPPORTED,obj("reason" to "versionMismatch","attemptsUsed" to 0))
                    val ordinal=record.requestAttemptsUsed+record.requestAttemptsReserved+1
                    val protocolMaximum=if(fullAuthority) peer.requestBudgetMaximum().toLong() else 1L
                    val continuedBudget=fullAuthority && peer.supportsBudgetContinuation()
                    if(fullAuthority && !continuedBudget && ordinal>protocolMaximum) throw HelperFailure(HelperError.UNSUPPORTED,obj("reason" to "versionMismatch","attemptsUsed" to 0))
                    val routeAllowance=if(continuedBudget) protocolMaximum else protocolMaximum-ordinal+1
                    val allowance=if(fullAuthority) minOf(record.requestAllowance-record.requestAttemptsUsed-record.requestAttemptsReserved,routeAllowance) else 1
                    val budget=if(fullAuthority) obj("runID" to runID,"requestOrdinal" to ordinal,"attemptAllowance" to allowance) else null
                    val operation=store.prepareRunOperation(runID,"request",requestAllowance=allowance)
                    val caller=CoroutineScope(currentCoroutineContext());val client=peer
                    val remote=try {
                        val value=store.commitRunOperation(runID,operation.operationID) {caller.async(start=CoroutineStart.UNDISPATCHED) {runCatching {
                            currentCoroutineContext().ensureActive();client.perform(q,history,finalOnly,outputCeiling=if(next!=null) outputCeiling else null,replay=replay,requestBudget=budget,
                                settleAttempts={used->store.finishRunOperation(runID,operation.operationID,obj("operationID" to operation.operationID,"state" to "finished","route" to "peer"),attemptsUsed=used)})
                        }}}.await().getOrThrow()
                        store.finishRunOperation(runID,operation.operationID,obj("operationID" to operation.operationID,"state" to "finished","route" to "peer"),attemptsUsed=value.attemptsUsed);value
                    } catch(e:Exception) {
                        withContext(NonCancellable) {
                            val current=store.run(runID).operations.first {it.operationID==operation.operationID}
                            if(current.state=="ready") store.cancelRunOperation(runID,operation.operationID,"cancelled")
                            else if(current.state=="started") {
                                val used=(e as? HelperFailure)?.detail?.longOrNull("attemptsUsed")
                                store.finishRunOperation(runID,operation.operationID,obj("operationID" to operation.operationID,"state" to if(used==null) "unknown" else "finished","route" to "peer").apply {
                                    (e as? HelperFailure)?.detail?.let {put("detail",it.copy())}
                                },unknown=used==null,attemptsUsed=used)
                            }
                        };throw e
                    }
                    val previousRoute=activeMeta.stringOrNull("route");val remoteRoute=remote.metadata.getString("route")
                    if (remoteRoute!=previousRoute && (previousRoute!=null || !remote.metadata.isNull("fellBackFrom"))) {
                        history.clear();history.addAll(earlierHistory(frozen.turns)+frozen.user)
                        replay=if(fullAuthority) replay.switched() else HelperReplay(replay.displayedAnswers)
                        turnReasoning=0;reasoning=0;previousInput=null;previousTextEstimate=null
                        repairNote?.let(history::add)
                        store.recordPathSwitch(runID,previousRoute ?: "peer",remoteRoute,"providerChanged")
                        emit(HelperEvent("retrying",obj("reason" to remote.metadata.opt("fellBackReason"),"route" to remote.metadata.getString("route"))));emit(HelperEvent("text",""))
                    }
                    activeMeta=remote.metadata;payer=remote.payer
                    val refused=remote.terminal.optString("status")=="refused" || remote.terminal.optJSONArray("output")?.values().orEmpty().filterIsInstance<JSONObject>()
                        .flatMap {it.optJSONArray("content")?.values().orEmpty()}.filterIsInstance<JSONObject>().any {it.optString("type")=="refusal"}
                    val actual=remote.request
                    val shown=requestPreview(actual,display,frozen.context.knownLiterals,replay.displayedAnswers)
                    sent=listOf(shown)
                    emit(HelperEvent("preview",obj("request" to shown,"maskedCounts" to JSONObject(redactor.counts.toMap()),"maximumNanoUSD" to q.capNanoUSD,"retainedTurns" to peerTurns(actual))))
                    if(fullAuthority && !peer.supportsBudgetContinuation() && store.run(runID).count("request")>=peer.requestBudgetMaximum()) actual.put("tool_choice","none")
                    HelperInferenceResult(remote.terminal,actual,remote.effort,remote.outputCeiling,refused)
                } else inference.perform(q,model!!,history,effort,shared,retries,reasoning,previousInput,previousTextEstimate,outputCeiling,largerThan,finalOnly=finalOnly,replay=replay,historyReasoning=turnReasoning,runID=runID,
                    allowance=awaitAllowance,
                    onRequest={actual,sentEffort->
                        if (rounds==0) emit(HelperEvent("preview",obj("request" to requestPreview(actual,display,frozen.context.knownLiterals,replay.displayedAnswers),"maskedCounts" to JSONObject(redactor.counts.toMap()),"maximumNanoUSD" to q.capNanoUSD,"retainedTurns" to completeTurns.size)))
                        sent=listOf(actual);save(q,history,sent,redactor,completeTurns,sentEffort,known=frozen.context.knownLiterals)
                    },emit={ event ->
                        if(event.kind=="retrying" && (event.value as? JSONObject)?.optString("code")==HelperError.UNSUPPORTED_EFFORT.wireCode) activeMeta.put("effortRejected",true)
                        emit(if (event.kind=="text" || event.kind=="retrying") event.copy(value=event.value?.let {display.redact(it,frozen.context.knownLiterals)}) else event)
                    })
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                effort=result.effort
                val terminal=result.terminal;val actual=result.body;val status=terminal.optString("status","failed")
                webSources+=HelperWebSearch().also {it.response(terminal)}.sources
                if (status != "completed" || result.refused) {
                    repairNote?.let(history::remove);repairNote=null;repairing=null
                    save(q,history,sent,redactor,completeTurns,effort,terminal=terminal,known=frozen.context.knownLiterals)
                    currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                    emit(HelperEvent("answerMeta",metadata(q,effort)))
                    if (status=="incomplete" && terminal.optJSONObject("incomplete_details")?.optString("reason")=="max_output_tokens" && !result.refused && result.outputCeiling!=null) {
                        val partialUsage=terminal.optJSONObject("usage") ?: throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
                            helperFailureDetail("response.incomplete","MissingField","$.response.usage"))
                        longer=Longer(frozen,history.toList(),replay.snapshot(),completeTurns.toList(),rounds,turnReasoning,result.outputCeiling,providerLong(partialUsage,"input_tokens","$.response.usage.input_tokens","response.incomplete"),if (peer!=null) null else HelperRequestBuilder.estimate(actual,0),effort,shared || peer!=null,activeMeta.getString("route"),payer,peer!=null,checkNotNull(currentCoroutineContext()[HelperInferenceWorkers.Work]),runID,repairs,webSources.toList())
                    }
                    val text = terminal.optJSONArray("output")?.values()?.flatMap { (it as JSONObject).optJSONArray("content")?.values() ?: emptyList() }?.joinToString("") { (it as JSONObject).stringOrNull("text") ?: it.stringOrNull("refusal") ?: "" } ?: ""
                    emit(HelperEvent("partial", display.redact(text, frozen.context.knownLiterals)))
                    throw HelperFailure(if (result.refused) HelperError.REFUSED else HelperError.INCOMPLETE)
                }
                val observedIDs=if(fullAuthority) store.run(runID).observationIDs else emptyList()
                val validated=try {validateModelTurn(terminal,actual,activeMeta.stringOrNull("route"),peer!=null && finalOnly,fullAuthority,rounds,
                    frozen.context.evidenceIDs + observedIDs)}
                catch(violation:RepairableModelFailure) {
                    if(repairing!=null || repairs>=2) throw violation.failure
                    val note=HelperModelRepair.note(violation.violation);history+=note
                    val repairUsage=terminal.optJSONObject("usage") ?: throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
                        helperFailureDetail("response.completed","MissingField","$.response.usage"))
                    val measuredInput=providerLong(repairUsage,"input_tokens","$.response.usage.input_tokens")
                    val measuredTextEstimate=HelperRequestBuilder.estimate(actual,0)
                    try {admitRepair(q,runID,fullAuthority,peer,model,history,effort,shared,
                        0,measuredInput,measuredTextEstimate,outputCeiling,largerThan,turnReasoning,rounds,replay)}
                    catch(e:Exception) {history.remove(note);throw e}
                    repairNote=note;repairing=violation.violation;repairs++
                    previousInput=measuredInput;previousTextEstimate=measuredTextEstimate;reasoning=0
                    emit(HelperEvent("retrying",obj("reason" to HelperModelRepair.REASON,"violation" to violation.violation)))
                    emit(HelperEvent("text",""));continue
                }
                repairNote?.let(history::remove);repairNote=null;repairing=null
                val usage=terminal.optJSONObject("usage") ?: throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
                    helperFailureDetail("response.completed","MissingField","$.response.usage"))
                save(q,history,sent,redactor,completeTurns,effort,terminal=terminal,known=frozen.context.knownLiterals)
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                emit(HelperEvent("answerMeta",metadata(q,effort)))
                val output=validated.output;val calls=validated.calls
                replay.capture(output)
                history.addAll(output.map {it.providerCopy()})
                previousInput = providerLong(usage,"input_tokens","$.response.usage.input_tokens")
                previousTextEstimate = HelperRequestBuilder.estimate(actual,0)
                reasoning = usage.optJSONObject("output_tokens_details")?.longOrNull("reasoning_tokens")
                    ?: providerLong(usage,"output_tokens","$.response.usage.output_tokens")
                turnReasoning += reasoning
                largerThan=null
                val call=validated.call
                if (call != null) {
                    val callID=checkNotNull(validated.callID);val name=checkNotNull(validated.callName);store.recordToolCall(runID);rounds++
                    val result = try {
                        val args=checkNotNull(validated.callArguments)
                        val tool = (if(fullAuthority) rules.tools else rules.toolsFor()).values().map { it as JSONObject }.firstOrNull { it.getString("name") == name } ?: throw HelperFailure(HelperError.UNSUPPORTED)
                        HelperRules.validate(args, tool.getJSONObject("parameters"))
                        emit(HelperEvent("checking", name))
                        if(fullAuthority) executeTool(q,runID,name,callID,args,redactor,emit) else {
                            val read=ValidatedReadCall(name,callID,args,if(name=="peer_status") 10_000L else 2_000L)
                            withTimeout(read.timeoutMs) { backend.read(read,q.invocation.target) }
                        }
                    } catch (e: Exception) {
                        currentCoroutineContext().ensureActive()
                        val failure=when(e) {
                            is HelperFailure -> e
                            is kotlinx.coroutines.TimeoutCancellationException -> HelperFailure(HelperError.UNAVAILABLE)
                            is CancellationException -> throw e
                            else -> throw HelperFailure(HelperError.UNEXPECTED_LOCAL_FAILURE,helperFailureDetail("engine.tool",e,"$.tool"))
                        }
                        obj("ok" to false, "reason" to if(fullAuthority) failure.detail?.stringOrNull("reason") ?: failure.code.wireCode else failure.code.name)
                    }
                    if(fullAuthority && name=="do_action" && !result.optBoolean("ok",true) && !result.has("receipt")) {
                        val id=runCatching {JSONObject(call.getString("arguments")).getJSONObject("action").getString("id")}.getOrNull()
                        if(id!=null && rules.actions.any {it.getString("id")==id}) {
                            val operationID=UUID.randomUUID().toString()
                            val receipt=obj("operationID" to operationID,"actionID" to id,"state" to "denied","completion" to null,"verification" to "notRequested","observedAfter" to null,"errorCode" to result.getString("reason"))
                            result.stringOrNull("proposalID")?.let {receipt.put("proposalID",it)}
                            store.recordRunDenial(runID,operationID,receipt);result.put("receipt",receipt);emit(HelperEvent("operation",receipt))
                        }
                    }
                    val masked = if(fullAuthority && name=="run_probe") result else (if(name=="run_shell") redactor.redactShellResult(result,frozen.context.knownLiterals) else redactor.redact(result, frozen.context.knownLiterals)).also {if(fullAuthority) preserveHelperFactIDs(result,it,name,rules)}
                    val bounded = if (canonical(masked).toByteArray().size <= if (name == "peer_status" || name == "run_shell") 32 * 1024 else 16 * 1024) masked else obj("ok" to false, "reason" to "tooLarge")
                    val item = obj("type" to "function_call_output", "call_id" to callID, "output" to canonical(bounded))
                    if(fullAuthority) replay.captureFact(name,bounded,rules,item)
                    emit(HelperEvent("readResult", obj("name" to name, "result" to bounded)))
                    history += item; save(q, history, sent, redactor, completeTurns, effort,known=frozen.context.knownLiterals)
                    if(fullAuthority && name=="ask_user" && (bounded as? JSONObject)?.optBoolean("ok")==true) {
                        activeEndReason="askUser";finishSummary(q,runID,"askUser",emit,(bounded as JSONObject).getJSONObject("ask_user"));return
                    }
                    continue
                }
                val answer=checkNotNull(validated.answer);val evidence=validated.evidence;val answerID=UUID.randomUUID().toString()
                val references=HelperAnswerReferences(HelperAnswerReferences.parse(answer).knowledgeIds.filter {rules.knowledgeEntry(it)!=null}.distinct(),webSources.toList())
                references.attach(answer)
                if(fullAuthority) answer.put("run_summary",runSummary(store.run(runID),"completed"))
                val accepted = answer.getJSONArray("proposals").values().mapIndexed { index, value ->
                    val row = value as JSONObject; val action = rules.action(row.getString("action_id")); val group = action.getJSONArray("groups").getString(0)
                    val peer = frozen.context.payload.optJSONObject("peer"); val remote = action.getString("owner") != frozen.context.payload.getJSONObject("header").getString("source")
                    val clear = action.getString("id") == "mac.clearScreenNetworkChoice"
                    val observation = peer?.optJSONArray("settings")?.values()?.map { it as JSONObject }?.firstOrNull { it.getString("groupID") == group && (group != "mac.screenRoute" || it.getJSONObject("redactedValues").has("present") == clear) }
                    val target = if (remote) HelperTarget(peer?.optString("installation") ?: "", q.invocation.target.device, q.invocation.target.peerBinding) else q.invocation.target
                    val expected = if (remote) observation?.let { SettingBundle(group, it.getJSONObject("redactedValues")) } else frozen.context.bundles[group]
                    HelperProposal("$answerID:$index", answerID, q.conversationID, display.redact(row.getString("reason"),frozen.context.knownLiterals), ValidatedChange(action.getString("id"), row.get("value"), target), expected, evidence, if (remote) observation?.getJSONObject("expectation") else null)
                }
                accepted.forEach { proposals[it.id] = it }
                val shownAnswer=display.redact(answer,frozen.context.knownLiterals).also {if(fullAuthority) preserveHelperFactIDs(answer,it,"answer",rules,observedIDs)} as JSONObject
                completeTurns.add(obj("questionID" to q.id,"items" to JSONArray(HelperHistory.plain(listOf(frozen.user))+answerMessage(shownAnswer)), "reasoningAllowance" to "0","route" to activeMeta.getString("route"),"payer" to payer,"outputCeiling" to activeMeta.opt("outputCeiling"),"incompleteReason" to activeMeta.opt("incompleteReason")))
                references.attach(shownAnswer)
                save(q, history, sent, redactor, completeTurns, effort, answer = shownAnswer, proposals = accepted,known=frozen.context.knownLiterals)
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                emit(HelperEvent("answer",shownAnswer)); accepted.forEach { emit(HelperEvent("proposal", it)) }
                if (!fullAuthority && store.setting("applyMode") == "auto") for (p in accepted) {
                    currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                    try { val receipt = applyProposal?.invoke(p, "auto") ?: continue; emit(HelperEvent("operation", receipt)); if (receipt.optString("state") == "unknown") break }
                    catch (e: Exception) {
                        currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                        val failure=(e as? HelperFailure) ?: HelperFailure(HelperError.UNEXPECTED_LOCAL_FAILURE,helperFailureDetail("engine.autoApply",e,"$"))
                        emit(HelperEvent("error",value=failure.detail,error=failure.code))
                    }
                }
                return
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (e is CancellationException && e !is kotlinx.coroutines.TimeoutCancellationException) throw e
                val failure=(e as? HelperFailure) ?: HelperFailure(HelperError.UNEXPECTED_LOCAL_FAILURE,helperFailureDetail("engine.run",e,"$"))
                val code=failure.code
                if(failure.detail?.optString("reason")==HelperWebSearch.REJECTION_REASON) {
                    if(peer!=null) activeMeta.put("viaPeer",true)
                    save(q,history,sent,redactor,completeTurns,effort,terminal=HelperWebSearch.rejectionTerminal(code),known=frozen.context.knownLiterals)
                    emit(HelperEvent("answerMeta",metadata(q,effort)))
                    throw failure
                }
                if(fullAuthority && code==HelperError.QUESTION_LIMIT) throw e
                val reason=failure.detail?.optString("reason")
                val versionMismatch=reason=="versionMismatch"
                val attachmentUnsupported=reason=="attachmentUnsupported"
                if (peer!=null && (code==HelperError.PEER_ROUTE_UNAVAILABLE || versionMismatch || attachmentUnsupported)) {
                    if (!fullAuthority && rounds>0) throw HelperFailure(HelperError.PEER_ROUTE_LOST)
                    shared=sync();sharedBudget=shared
                    val replacement=try {inference.choose(q,shared,output=outputCeiling,largerThan=largerThan,finalOnly=!fullAuthority && rounds==4,replay=earlier) {candidate->fitted(q,frozen.turns,frozen.user,candidate,earlier).let {it.history to it.reasoning}}}
                        catch (replacementFailure:HelperFailure) {throw if(versionMismatch || attachmentUnsupported || replacementFailure.code==HelperError.CREDENTIAL_REQUIRED) failure else replacementFailure}
                    peer=null;activeInferenceViaPeer=false;model=replacement;effort=model.effort(q.effort);fitted=fitted(q,frozen.turns,frozen.user,model,earlier)
                    val left=when {versionMismatch->"versionMismatch";attachmentUnsupported->"attachmentUnsupported";else->code.wireCode}
                    store.recordPathSwitch(runID,"peer",replacement.billing.wire,left)
                    completeTurns.clear();completeTurns.addAll(fitted.turns);history.clear();history.addAll(fitted.history);reasoning=fitted.reasoning
                    turnReasoning=0;previousInput=null;previousTextEstimate=null
                    repairNote?.let(history::add)
                    replay=if(fullAuthority) replay.switched() else HelperReplay(replay.displayedAnswers)
                    activeMeta=obj("route" to model.billing.wire,"viaPeer" to false,"fellBackFrom" to "peer","fellBackReason" to left)
                    emit(HelperEvent("retrying",obj("reason" to code.wireCode,"route" to replacement.billing.wire)));emit(HelperEvent("text",""))
                    continue
                }
                if (peer==null && model!=null && !fellBack && HelperCredentials.canFallBack(code,model.billing)) {
                    val other=if (model.billing==HelperBilling.API_KEY) HelperBilling.CHATGPT_PLAN else HelperBilling.API_KEY
                    val replacement=try {inference.choose(q,shared,only=other,output=outputCeiling,largerThan=largerThan,finalOnly=!fullAuthority && rounds==4,replay=earlier) {candidate->fitted(q,frozen.turns,frozen.user,candidate,earlier).let {it.history to it.reasoning}}} catch (_:HelperFailure) {null}
                    if (replacement!=null) {
                        store.recordPathSwitch(runID,model.billing.wire,other.wire,code.wireCode)
                        activeMeta=obj("route" to other.wire,"viaPeer" to false,"fellBackFrom" to model!!.billing.wire,"fellBackReason" to code.wireCode)
                        model=replacement;fellBack=true;effort=model.effort(q.effort)
                        fitted=fitted(q,frozen.turns,frozen.user,model,earlier)
                        completeTurns.clear();completeTurns.addAll(fitted.turns);history.clear();history.addAll(fitted.history)
                        repairNote?.let(history::add)
                        replay=if(fullAuthority) replay.switched() else HelperReplay(replay.displayedAnswers)
                        turnReasoning=0;reasoning=fitted.reasoning;previousInput=null;previousTextEstimate=null
                        emit(HelperEvent("retrying",obj("reason" to code.wireCode,"route" to other.wire)));emit(HelperEvent("text",""));continue
                    }
                }
                throw failure
            }
        }
    }
    private fun modelViolation(violation:String,code:HelperError=HelperError.PROTOCOL_MISMATCH):Nothing =
        throw RepairableModelFailure(violation,HelperFailure(code,obj("violation" to violation)))

    private fun providerLong(value:JSONObject,key:String,path:String,eventType:String="response.completed"):Long {
        val raw=try {value.get(key)} catch(_:Exception) {
            throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(eventType,"MissingField",path))
        }
        if(raw !is Number) throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(eventType,"TypeMismatch",path))
        return try {java.math.BigDecimal(raw.toString()).longValueExact()} catch(_:Exception) {
            throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(eventType,"IntegerOutOfRange",path))
        }
    }

    private fun validateModelTurn(terminal:JSONObject,actual:JSONObject,route:String?,peerFinalOnly:Boolean,fullAuthority:Boolean,rounds:Int,evidenceIDs:Set<String>):ValidatedModelTurn {
        val values=terminal.optJSONArray("output")?.values() ?: modelViolation("invalidFinalJSON",HelperError.INVALID)
        if(values.any {it !is JSONObject}) modelViolation("invalidFinalJSON",HelperError.INVALID)
        val output=values.map {it as JSONObject};val calls=output.filter {it.optString("type")=="function_call"}
        if(route==HelperBilling.CHATGPT_PLAN.wire && calls.any {it.optString("namespace")!="doppel"}) modelViolation("wrongNamespace")
        if(calls.size>1) modelViolation("extraCalls")
        val call=calls.firstOrNull()
        if(call!=null) {
            if((!fullAuthority && rounds>=4) || actual.optString("tool_choice")=="none" || peerFinalOnly) modelViolation("forbiddenCall")
            val callID=try {call.getString("call_id")} catch(_:Exception) {modelViolation("forbiddenCall")}
            val name=try {call.getString("name")} catch(_:Exception) {modelViolation("forbiddenCall")}
            val arguments=try {JSONObject(call.getString("arguments"))} catch(_:Exception) {modelViolation("forbiddenCall")}
            val tools=(if(fullAuthority) rules.tools else rules.toolsFor()).values().filterIsInstance<JSONObject>()
            if(tools.none {it.optString("name")==name}) modelViolation("forbiddenCall")
            if(name=="do_action") {
                val actionID=arguments.optJSONObject("action")?.optString("id")?.takeIf {it.isNotEmpty()} ?: modelViolation("unknownActionID")
                if(runCatching {rules.action(actionID)}.isFailure) modelViolation("unknownActionID")
            }
            return ValidatedModelTurn(output,calls,call,callID,name,arguments)
        }
        val content=output.flatMap {it.optJSONArray("content")?.values().orEmpty()}
        if(content.any {it !is JSONObject}) modelViolation("invalidFinalJSON",HelperError.INVALID)
        val parts=content.map {it as JSONObject}
        if(parts.any {it.optString("type")=="refusal"}) throw HelperFailure(HelperError.REFUSED)
        val text=try {parts.filter {it.optString("type")=="output_text"}.joinToString("") {it.getString("text")}}
            catch(_:Exception) {modelViolation("invalidFinalJSON",HelperError.INVALID)}
        val answer=try {JSONObject(text)} catch(_:Exception) {modelViolation("invalidFinalJSON",HelperError.INVALID)}
        answer.optJSONArray("proposals")?.values()?.filterIsInstance<JSONObject>()?.forEach {proposal->
            val actionID=proposal.opt("action_id") as? String ?: return@forEach
            if(runCatching {rules.action(actionID)}.isFailure) modelViolation("unknownActionID")
        }
        val evidence=try {rules.validateAnswer(answer,evidenceIDs)} catch(e:HelperFailure) {modelViolation("answerValidation",e.code)}
        return ValidatedModelTurn(output,calls,null,content=parts,answer=answer,evidence=evidence)
    }

    private suspend fun admitRepair(q:HelperQuestion,runID:String,fullAuthority:Boolean,peer:HelperPeerInferenceClient?,model:HelperRouteModel?,
        history:List<Any>,effort:String?,shared:Boolean,reasoning:Long,previousInput:Long?,previousTextEstimate:Long?,outputCeiling:Long,
        largerThan:Long?,turnReasoning:Long,rounds:Int,replay:HelperReplay) {
        currentCoroutineContext().ensureActive()
        val run=store.checkRun(runID)
        if(fullAuthority && run.count("request")>=run.requestAllowance) awaitAllowance(runID,"request")
        if(fullAuthority) {
            val cost=store.questionCost(q.id)
            val cap=minOf(q.capNanoUSD.toLong(),(store.setting("perQuestionCap") as String).toLong())
            if(cost.uint("spentNanoUSD")+cost.uint("reservedNanoUSD")>=cap) throw HelperFailure(HelperError.QUESTION_LIMIT)
        }
        if(peer!=null) return
        val route=model ?: throw HelperFailure(HelperError.UNAVAILABLE)
        val finalOnly=if(fullAuthority) false else rounds==4
        val builder=HelperRequestBuilder(rules,rules.actions.map {it.getString("id")}.toSet(),fullAuthority,includePeerActions=peerActionsAvailable(),webSearchEnabled=store.setting("webSearchEnabled") as Boolean)
        val (_,input)=builder.fitted(route,effort,history,reasoning,turnReasoning,previousInput,previousTextEstimate,outputCeiling,finalOnly,replay=replay)
        if(route is HelperRouteModel.Key) store.estimate(HelperAttemptPlan(q,route.model,input,shared,outputCeiling,largerThan,webSearchEnabled=builder.searchesEnabled(finalOnly)))
    }

    private suspend fun executeTool(q:HelperQuestion,runID:String,name:String,callID:String,args:JSONObject,redactor:HelperRedactor,emit:suspend (HelperEvent)->Unit):JSONObject {
        val run=store.checkRun(runID)
        currentCoroutineContext().ensureActive()
        val timeout=when(name) {
            "run_probe" -> 10_000L
            "do_action" -> rules.authority.recovery(args.getJSONObject("action").getString("id"))?.timeoutMs ?: 0
            "ask_user" -> 0L
            "run_shell" -> 0L
            else -> 10_000L
        }
        return when(name) {
            "run_probe" -> {
                val probe=args.getJSONObject("probe");val id=probe.getString("id");val values=probe.getJSONObject("args")
                rules.probes.validate(id,"phone",values)
                val runner=HelperProbeRunner(rules.probes,"phone",store.installationID,probeSource?.invoke(q.invocation.target) ?: throw HelperFailure(HelperError.UNAVAILABLE),store.evidenceForRun(runID),clock)
                val caller=CoroutineScope(currentCoroutineContext())
                val result=store.startRunTool(runID) {caller.async(start=CoroutineStart.UNDISPATCHED) {withTimeout(timeout) {runner.run(id,values,redactor)}}}.await()
                redactor.correspondence.clear();redactor.correspondence.putAll(result.redactor.correspondence)
                redactor.counts.clear();redactor.counts.putAll(result.redactor.counts)
                if(result.observation.optBoolean("ok")) store.useObservation(runID,result.observation.getString("observationID"))
                result.observation
            }
            "do_action" -> {
                val current=store.run(runID)
                if(current.count("mutation")>=current.mutationAllowance) awaitAllowance(runID,"mutation")
                val action=args.getJSONObject("action");val id=action.getString("id");val values=action.getJSONObject("args")
                HelperWire.closed(action,"id","args");HelperWire.closed(values,"value")
                val definition=rules.action(id);rules.validateAction(id,values.get("value"))
                if(definition.getString("id")!=id) return obj("ok" to false,"state" to "notDone","reason" to "unknownAction")
                if(rules.authority.recovery(id)==null) return obj("ok" to false,"state" to "notDone","reason" to "recoveryUnavailable")
                run.changeBlockReason()?.let {return obj("ok" to false,"state" to "notDone","reason" to it)}
                if(definition.getString("owner")!="phone") {
                    if(!peerActionsAvailable()) return obj("ok" to false,"state" to "notDone","reason" to "otherDevice")
                    val receipt=peerAction?.invoke(id,values.get("value"),q.conversationID,runID) ?: throw HelperFailure(HelperError.UNAVAILABLE)
                    emit(HelperEvent("operation",receipt))
                    val applied=resultGroup(receipt) == "done" && receipt.optJSONArray("restore").let {it == null || it.length() == 0}
                    return obj("ok" to applied,"reason" to if(receipt.optString("state")=="needsUser") "needsUserOnPeer" else JSONObject.NULL,
                        "receipt" to receipt,"restore" to (receipt.optJSONArray("restore") ?: JSONArray()),"observationIDs" to (receipt.optJSONArray("observationIDs") ?: JSONArray()))
                }
                val before=if(definition.getString("kind")=="setting") backend.snapshot(definition.getJSONArray("groups").getString(0),q.invocation.target) else null
                val answerID=UUID.randomUUID().toString()
                val proposal=HelperProposal("$answerID:0",answerID,q.conversationID,"전권 실행 중 제안한 변경",ValidatedChange(id,values.get("value"),q.invocation.target),before,true)
                store.checkRun(runID);currentCoroutineContext().ensureActive()
                val receipt=localAction?.invoke(proposal,runID) ?: throw HelperFailure(HelperError.UNAVAILABLE)
                if(receipt.optString("reason")=="needsUser") {
                    proposals[proposal.id]=proposal;loopProposals.getOrPut(runID) {mutableListOf()}.add(proposal);emit(HelperEvent("proposal",proposal))
                    receipt.put("proposalID",proposal.id)
                }
                if(receipt.has("operationID")) {
                    emit(HelperEvent("operation",receipt))
                    obj("ok" to (resultGroup(receipt) == "done"),"receipt" to receipt,"restore" to JSONArray(listOfNotNull(receipt.optJSONObject("restore"))),"observationIDs" to (receipt.optJSONArray("observationIDs") ?: JSONArray()))
                } else receipt
            }
            "ask_user" -> store.startRunTool(runID) {obj("ok" to true,"ask_user" to obj("question" to args.getString("question"),"choices" to args.getJSONArray("choices")))}
            "run_shell" -> {
                val reason=redactor.redact(args.getString("reason")) as String
                val expected=redactor.redact(args.getString("expected")) as String
                localShell(q,runID,callID,args,reason,expected).also {result->
                    result.optJSONObject("receipt")?.let {emit(HelperEvent("operation",it))}
                }
            }
            else -> {
                val caller=CoroutineScope(currentCoroutineContext())
                val result=store.startRunTool(runID) {caller.async(start=CoroutineStart.UNDISPATCHED) {withTimeout(timeout) {backend.read(ValidatedReadCall(name,callID,args,timeout),q.invocation.target)}}}.await()
                if(result.optBoolean("ok")) {
                    val observation=ActionRegistry.ownerObservation(name,q.invocation.target,result,clock);store.recordRunObservation(runID,observation);result.put("observationID",observation.observationID)
                }
                result
            }
        }
    }
    private suspend fun finishSummary(q:HelperQuestion,runID:String,reason:String,emit:suspend (HelperEvent)->Unit,askUser:JSONObject?=null) {
        val run=store.run(runID)
        val summary=runSummary(run,reason)
        val cards=loopProposals[runID].orEmpty()
        val answer=obj("summary" to if(askUser!=null) askUser.getString("question") else "실행을 마쳤어요. 완료 ${summary.getJSONArray("done").length()}건, 실패 ${summary.getJSONArray("failed").length()}건, 확인하지 못한 일 ${summary.getJSONArray("notVerified").length()}건, 시작하지 못한 일 ${summary.getJSONArray("notDone").length()}건이에요.",
            "verdict" to "unclear","causes" to JSONArray(),"user_steps" to JSONArray(),"proposals" to JSONArray(),"log_digest" to null,"ask_back" to askUser?.getString("question"),"run_summary" to summary,"knowledge_ids" to JSONArray(),"web_sources" to JSONArray())
        askUser?.let {answer.put("ask_user",it)}
        val redactor=HelperRedactor(store.correspondence(q.conversationID),source="폰")
        val safe=redactor.redact(answer) as JSONObject
        preserveHelperFactIDs(answer,safe,"answer",rules)
        val saved=store.conversation(q.conversationID)
        val conversation=if(saved?.optString("questionID")==q.id) saved else {
            emit(HelperEvent("preview"))
            obj("version" to 1,"turns" to (saved?.optJSONArray("turns") ?: JSONArray()),"model" to q.model,"effort" to q.effort,
                "sent" to JSONArray(),"history" to JSONArray(),"answerMeta" to obj("model" to q.model,"requestedEffort" to q.effort,"sentEffort" to null))
        }
        val original=conversation.optJSONArray("history")?.values()?.filterIsInstance<JSONObject>()?.lastOrNull {it.optString("role")=="user"}
            ?: prepared?.takeIf {it.question.id==q.id}?.user
            ?: obj("role" to "user","content" to JSONArray(listOf(obj("type" to "input_text","text" to redactor.redact(q.text)))))
        val meta=conversation.optJSONObject("answerMeta") ?: metadata(q,q.effort)
        conversation.put("updatedAtUtcMs",clock.utc().toString()).put("questionID",q.id).put("answer",safe)
        conversation.put("proposals",JSONArray(cards.map {obj("id" to it.id,"actionID" to it.change.actionID,"value" to redactor.redact(it.change.value),"reason" to it.reason)}))
        val turns=conversation.optJSONArray("turns") ?: JSONArray()
        turns.put(obj("questionID" to q.id,"answerMeta" to meta,"items" to JSONArray(HelperHistory.plain(listOf(original))+answerMessage(safe)),"reasoningAllowance" to "0"))
        conversation.put("turns",turns)
        if(askUser!=null) store.finishRunAnswer(runID,q.conversationID,conversation,reason) else store.saveConversation(q.conversationID,conversation)
        store.saveCorrespondence(q.conversationID,redactor.correspondence)
        emit(HelperEvent("answer",safe))
    }
    private fun answerMessage(answer:JSONObject)=obj("role" to "assistant","content" to JSONArray(listOf(obj("type" to "output_text","text" to canonical(answer)))))
    private fun resultGroup(receipt:JSONObject):String {
        val state=receipt.receiptState()
        return when {
            state=="unknown" -> "notVerified"
            state in setOf("accepted","prepared","applying") -> "notDone"
            state in setOf("failed","conflict") || receipt.optString("verification") in setOf("failed","timedOut") -> "failed"
            receipt.optString("completion")=="unknown" || receipt.optString("verification") in setOf("notVerified","unavailable","pending") -> "notVerified"
            state=="noOp" && receipt.optString("completion")=="partial" -> "notDone"
            state in setOf("applied","reverted","noOp") -> "done"
            else -> "notDone"
        }
    }
    private fun runSummary(run:HelperRunRecord,reason:String):JSONObject {
        val summary=obj("runID" to run.runID,"endReason" to reason,"done" to JSONArray(),"failed" to JSONArray(),"notVerified" to JSONArray(),"notDone" to JSONArray())
        for(operation in run.operations.filter {it.kind in CHANGING}) {
            val receipt=operation.receipt ?: obj("operationID" to operation.operationID,"state" to operation.state)
            summary.getJSONArray(resultGroup(receipt)).put(receipt)
        }
        return summary
    }
    private fun earlierInput(item:Any):Any {
        if(item !is JSONObject || item.optString("role")!="user") return item
        val parts=item.optJSONArray("content") ?: return item
        var changed:JSONArray?=null
        for(i in 0 until parts.length()) {
            val part=parts.optJSONObject(i) ?: continue
            if(!part.has(HelperAttachmentReference.ID_KEY)) continue
            val text=part.optString("text")
            if(!text.startsWith(MISSING_ATTACHMENT)) continue
            if(changed==null) changed=JSONArray(parts.values())
            changed.put(i,obj("type" to "input_text","text" to text.removePrefix(MISSING_ATTACHMENT)))
        }
        return if(changed==null) item else item.copy().put("content",changed)
    }
    private fun earlierHistory(turns:List<JSONObject>) = HelperHistory.replay(turns,HelperHistory::displayed).map(::earlierInput)

    private data class Fitted(val turns:List<JSONObject>,val history:List<Any>,val reasoning:Long)
    private suspend fun fitted(q:HelperQuestion,turns:List<JSONObject>,user:JSONObject,model:HelperRouteModel,replay:HelperReplay,fullAuthority:Boolean=activeFullAuthority):Fitted {
        val kept=turns.toMutableList()
        val builder=HelperRequestBuilder(rules,rules.actions.map {it.getString("id")}.toSet(),fullAuthority,includePeerActions=peerActionsAvailable(),webSearchEnabled=store.setting("webSearchEnabled") as Boolean)
        while (true) {
            val history=earlierHistory(kept)+user
            val reasoning=0L
            val body=model.body(builder,model.effort(q.effort),history,replay=replay)
            if (HelperRequestBuilder.estimate(body,reasoning)+builder.estimatedSearchInput()<=model.inputLimit) return Fitted(kept.toList(),history,reasoning)
            if (kept.isEmpty()) throw HelperFailure(HelperError.INPUT_LIMIT);kept.removeAt(0)
        }
    }
    private fun metadata(q: HelperQuestion, effort: String?)=activeMeta.copy().put("model",q.model).put("requestedEffort",q.effort).put("sentEffort",effort ?: JSONObject.NULL)
        .apply {if(!optBoolean("viaPeer")) put("effortRejected",optBoolean("effortRejected"))}
    private suspend fun save(q: HelperQuestion, history: List<Any>, sent: List<JSONObject>, redactor: HelperRedactor, turns: List<JSONObject>, sentEffort: String?, terminal: JSONObject? = null, answer: JSONObject? = null, proposals: List<HelperProposal> = emptyList(), known: Map<String,String> = emptyMap()) {
        val display=HelperRedactor(redactor.correspondence.toMutableMap(),source=redactor.source)
        val answers=HelperHistory.answers(turns)
        fun mask(value:Any)=HelperAttachmentReference.redactedProviderInput(value,display,known)
        val retainedProposals=(activeRun?.let {loopProposals[it]}.orEmpty()+proposals).distinctBy {it.id}
        val savedTurns=turns.map {turn->
            val current=turn.optString("questionID")==q.id
            val items=turn.getJSONArray("items").values().filterIsInstance<JSONObject>()
            val user=HelperHistory.plain(items.filter {it.optString("role")=="user"})
            val saved=HelperAttachmentReference.redactedProviderInput(JSONArray(user),display,known) as JSONArray
            items.lastOrNull {it.optString("role")=="assistant"}?.let {saved.put(it)}
            turn.copy().put("items",saved).put("reasoningAllowance","0").also {if(current) it.put("answerMeta",metadata(q,sentEffort))}
        }
        store.saveCorrespondence(q.conversationID, redactor.correspondence)
        store.saveConversation(q.conversationID, obj("version" to 1, "updatedAtUtcMs" to clock.utc().toString(), "questionID" to q.id,
            "model" to q.model, "effort" to q.effort, "answerMeta" to metadata(q,sentEffort),
            "history" to JSONArray(HelperHistory.redacted(history,answers,::mask)),
            "sent" to JSONArray(sent.map {HelperHistory.redactedRequest(it,answers,::mask)}),
            "turns" to JSONArray(savedTurns), "terminal" to terminal?.let {display.redact(it,known)}, "answer" to answer, "proposals" to JSONArray(retainedProposals.map { obj("id" to it.id, "actionID" to it.change.actionID, "value" to display.redact(it.change.value,known)) })))
    }
}

private val CHANGING = setOf("mutation","restore","shell")
private const val MISSING_ATTACHMENT = "Doppel attachment: \n"

private fun helperAttachmentPreview(value:Any):Any=when(value) {
    is JSONObject-> {
        val type=value.optString("type");val opaque=when(type) {"input_image"->"image_url";"input_file"->"file_data";else->null}
        JSONObject().also {out->value.keys().forEach {key->
            if(key!=HelperAttachmentReference.ID_KEY && key!=HelperAttachmentReference.ESTIMATED_TOKENS_KEY)
                out.put(key,if(key==opaque) "[첨부 바이트는 첨부 목록에서 확인]" else helperAttachmentPreview(value.get(key)))
        }}
    }
    is JSONArray->JSONArray(value.values().map(::helperAttachmentPreview))
    else->value
}
