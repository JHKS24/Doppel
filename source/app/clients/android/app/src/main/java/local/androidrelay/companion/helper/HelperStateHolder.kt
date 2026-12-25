package local.androidrelay.companion.helper

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.Job
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneOffset
import java.util.UUID

internal sealed class HelperPhase { object Ready: HelperPhase(); object Collecting: HelperPhase(); object Working: HelperPhase(); object Answered: HelperPhase(); data class Blocked(val error: HelperError, val reopensAtUtcMs: String? = null): HelperPhase() }
internal enum class HelperKeyStatus { MISSING, AVAILABLE, INACCESSIBLE }
internal enum class HelperKeySaveResult { SAVED_CHECKED, SAVED_UNCHECKED, REJECTED, STORE_ERROR, REFUSED }
internal enum class HelperQuestionUndoOutcome { REVERTED, FAILED }
internal data class HelperQuestionUndoItem(val operationID:String,val receipt:JSONObject?=null,val errorCode:String?=null) {
    val outcome get()=if(receipt?.optString("state")=="reverted") HelperQuestionUndoOutcome.REVERTED else HelperQuestionUndoOutcome.FAILED
}
internal suspend fun StateFlow<List<JSONObject>>.undoResult(initial:JSONObject):JSONObject {
    fun pending(row:JSONObject?)=row?.optString("state") in listOf("accepted","prepared","applying")
    if(!pending(initial)) return initial
    val id=initial.getString("operationID")
    val row=map {rows->rows.firstOrNull {it.optString("operationID")==id}}.first { !pending(it) }
        ?: return initial.copy().put("state","unknown")
    return row.optJSONObject("receipt") ?: row
}
internal data class HelperQuestionUndoResult(val questionID:String,val items:List<HelperQuestionUndoItem>) {
    val revertedCount get()=items.count {it.outcome==HelperQuestionUndoOutcome.REVERTED}
    val failedCount get()=items.count {it.outcome==HelperQuestionUndoOutcome.FAILED}
}
internal class HelperStateHolder(private val scope: CoroutineScope, private val components: suspend () -> HelperRuntime.Components,
    private val target: suspend () -> HelperTarget, private val peerChanged: () -> Unit,
    private val peerState: suspend () -> Pair<Boolean,Boolean> = {false to false},
    private val offers:HelperKeyOffers=HelperKeyOffers(),private val workers:HelperInferenceWorkers=HelperInferenceWorkers(),
    shellApprovals:HelperShellApprovals?=null,
    private val judgeEvaluator:suspend (HelperJudgeRequest,String,String?)->HelperJudgeResult={_,_,_->throw HelperFailure(HelperError.UNAVAILABLE)},
    private val cancelShellSessions:()->Unit=HelperPhoneShellCoordinator::cancelAll) {
    private val shellApprovalController=shellApprovals ?: HelperShellApprovals({components().store},judge=judgeEvaluator)
    private val runAllowanceController=HelperRunAllowances {components().store}
    val pendingShellApproval:StateFlow<HelperPendingShellApproval?> = shellApprovalController.pending
    val judgeReviewInProgress:StateFlow<Boolean> = shellApprovalController.judgeReviewInProgress
    val pendingRunAllowance:StateFlow<HelperPendingRunAllowance?> = runAllowanceController.pending
    val pendingOffer:StateFlow<HelperPendingKeyOffer?> = offers.pending
    val keyOfferEvents:StateFlow<Long> = offers.arrivalEvents
    private val signInMutable=MutableStateFlow<HelperSignInPhase>(HelperSignInPhase.Idle)
    val signIn:StateFlow<HelperSignInPhase> = signInMutable.asStateFlow()
    private val signInURLMutable=MutableStateFlow<String?>(null)
    val signInURL:StateFlow<String?> = signInURLMutable.asStateFlow()
    private val planNoticeMutable=MutableStateFlow(false)
    val planNoticePending:StateFlow<Boolean> = planNoticeMutable.asStateFlow()
    private val phaseMutable = MutableStateFlow<HelperPhase>(HelperPhase.Ready)
    val phase: StateFlow<HelperPhase> = phaseMutable.asStateFlow()
    private val keyMutable=MutableStateFlow(HelperKeyStatus.MISSING);val keyStatus:StateFlow<HelperKeyStatus> = keyMutable.asStateFlow()
    private val credentialsMutable=MutableStateFlow<JSONObject?>(null);val credentials:StateFlow<JSONObject?> = credentialsMutable.asStateFlow()
    private val previewMutable = MutableStateFlow<JSONObject?>(null); val preview = previewMutable.asStateFlow()
    private val answerMutable = MutableStateFlow<JSONObject?>(null); val answer = answerMutable.asStateFlow()
    private val referencesMutable=MutableStateFlow(HelperAnswerReferences());val answerReferences=referencesMutable.asStateFlow()
    private val knownCasesMutable=MutableStateFlow<List<HelperKnowledgeEntry>>(emptyList());val knownCases=knownCasesMutable.asStateFlow()
    private val webSearchMutable=MutableStateFlow(true);val webSearchEnabled=webSearchMutable.asStateFlow()
    private val metaMutable = MutableStateFlow<JSONObject?>(null); val answerMeta = metaMutable.asStateFlow()
    private val retryingMutable = MutableStateFlow<JSONObject?>(null); val retrying = retryingMutable.asStateFlow()
    private val repairingMutable = MutableStateFlow(false); val repairing = repairingMutable.asStateFlow()
    private val failureMutable = MutableStateFlow<JSONObject?>(null); val failureDetail = failureMutable.asStateFlow()
    private val proposalsMutable = MutableStateFlow<List<HelperProposal>>(emptyList()); val proposals = proposalsMutable.asStateFlow()
    private val operationsMutable = MutableStateFlow<List<JSONObject>>(emptyList()); val operations = operationsMutable.asStateFlow()
    private val runStepsMutable=MutableStateFlow<List<HelperRunStep>>(emptyList());val runSteps=runStepsMutable.asStateFlow()
    private val runStateMutable=MutableStateFlow<String?>(null);val currentRunState=runStateMutable.asStateFlow()
    private val runEndReasonMutable=MutableStateFlow<String?>(null);val currentRunEndReason=runEndReasonMutable.asStateFlow()
    private val checksMutable = MutableStateFlow<List<String>>(emptyList()); val checks = checksMutable.asStateFlow()
    private val readResultsMutable = MutableStateFlow<List<JSONObject>>(emptyList()); val readResults = readResultsMutable.asStateFlow()
    private val partialMutable = MutableStateFlow(""); val partialAnswer = partialMutable.asStateFlow()
    private val budgetMutable = MutableStateFlow<JSONObject?>(null); val budgetSummary = budgetMutable.asStateFlow()
    private var localDigest: String? = null
    private val spendMutable = MutableStateFlow("0"); val spendNanoUSD = spendMutable.asStateFlow()
    private val reservedMutable = MutableStateFlow("0"); val reservedNanoUSD = reservedMutable.asStateFlow()
    private val certaintyMutable = MutableStateFlow("reserved"); val costCertainty = certaintyMutable.asStateFlow()
    private val questionUsageMutable = MutableStateFlow<List<JSONObject>>(emptyList()); val usageQuestions = questionUsageMutable.asStateFlow()
    private val settingsMutable = MutableStateFlow<JSONObject?>(null); val sharedSettings = settingsMutable.asStateFlow()
    private val defaultModelMutable=MutableStateFlow<HelperDefaultModelSelection?>(null);val defaultModelSelection=defaultModelMutable.asStateFlow()
    private val modelAccountsMutable=MutableStateFlow<List<HelperModelAccount>>(emptyList());val modelAccounts=modelAccountsMutable.asStateFlow()
    private val authorityMutable=MutableStateFlow<HelperLocalAuthority?>(null);val localAuthority=authorityMutable.asStateFlow()
    private val grantsMutable=MutableStateFlow<List<HelperGrantListItem>>(emptyList());val standingGrants=grantsMutable.asStateFlow()
    private val catalogMutable = MutableStateFlow<JSONObject?>(null); val catalog = catalogMutable.asStateFlow()
    private val catalogRefreshMutable=MutableStateFlow(HelperCatalogRefreshState());val catalogRefresh=catalogRefreshMutable.asStateFlow()
    private val usageMutable = MutableStateFlow<List<JSONObject>>(emptyList()); val usage = usageMutable.asStateFlow()
    private val journalMutable = MutableStateFlow<List<JSONObject>>(emptyList()); val journal = journalMutable.asStateFlow()
    private val notificationMutable = MutableStateFlow<List<JSONObject>>(emptyList()); val notificationChanges = notificationMutable.asStateFlow()
    private val attachmentsMutable=MutableStateFlow<List<HelperAttachmentDescriptor>>(emptyList());val attachments=attachmentsMutable.asStateFlow()
    val purpose = MutableStateFlow("diagnosis")
    val draft = MutableStateFlow(""); val excludedContext = MutableStateFlow<Set<String>>(emptySet())
    val selectedModel = MutableStateFlow<String?>(null); val selectedEffort = MutableStateFlow<String?>(null); val questionCap = MutableStateFlow<String?>(null)
    private var invocation: HelperInvocation? = null; private var conversationID = UUID.randomUUID().toString(); private var question: HelperQuestion? = null
    private var attachmentTurnID=UUID.randomUUID().toString()
    private var lastSentAttachmentTurnID:String?=null
    private var preparedQuestion:HelperQuestion?=null
    private var consumer: Job? = null
    private var waiting: Job? = null
    private data class Opening(val screenID:String,val trigger:String,val errorCode:String?,val newConversation:Boolean,val conversationID:String?)
    @Synchronized fun open(screenID: String, trigger: String, errorCode: String? = null, newConversation: Boolean = false, conversationID: String? = null):Job {
        val opening=Opening(screenID,trigger,errorCode,newConversation,conversationID)
        val working=phaseMutable.value is HelperPhase.Collecting || phaseMutable.value is HelperPhase.Working
        return scope.launch {
            try { if (!working) applyOpening(opening) else reload() } catch (e:Exception) {fail(e)}
        }
    }
    suspend fun clearConversation(attachmentWork:Job?) {
        attachmentWork?.join()
        applyOpening(Opening("phone.helper","newConversation",null,true,null),clear=true)
    }
    private suspend fun applyOpening(opening:Opening,clear:Boolean=false) {
            val nextInvocation=HelperInvocation(opening.screenID, opening.trigger, opening.errorCode, System.currentTimeMillis().toString(), target())
            if (opening.newConversation) {
                val c=components()
                val next=c.store.conversationID(new=true)
                try {
                    if(clear) {
                        c.attachmentStore?.deleteConversation(conversationID)
                        c.store.deleteConversation(conversationID)
                        resetAttachmentTurn()
                    } else discardAttachmentTurn()
                } catch(e:Exception) {c.store.selectConversation(conversationID);throw e}
                conversationID=next;lastSentAttachmentTurnID=null;question=null;preparedQuestion=null
                presentAnswer(null);metaMutable.value=null;previewMutable.value=null;proposalsMutable.value=emptyList()
                excludedContext.value=emptySet();draft.value="";phaseMutable.value=HelperPhase.Ready
            } else if (opening.conversationID != null) {
                discardAttachmentTurn()
                conversationID=opening.conversationID;lastSentAttachmentTurnID=null;question=null;preparedQuestion=null
            }
            invocation = nextInvocation
            if(clear) {
                scope.launch {runCatching {reload()}}
                return
            }
            components().store.conversation(this@HelperStateHolder.conversationID)?.let { saved ->
                val terminal=saved.optJSONObject("terminal")
                if(terminal?.optString("reason")==HelperWebSearch.REJECTION_REASON) {
                    presentAnswer(null);proposalsMutable.value=emptyList();metaMutable.value=saved.optJSONObject("answerMeta")
                    partialMutable.value=HelperWebSearch.REJECTION_MESSAGE
                    failureMutable.value=obj("code" to terminal.optJSONObject("error")?.optString("code"),"reason" to HelperWebSearch.REJECTION_REASON)
                    phaseMutable.value=HelperPhase.Blocked(HelperError.REFUSED)
                } else if(!saved.isNull("answer")) {
                    presentAnswer(saved.getJSONObject("answer"));metaMutable.value=saved.optJSONObject("answerMeta");phaseMutable.value=HelperPhase.Answered
                }
            }
            scope.launch { runCatching { components().catalog.refresh() }; runCatching { reload() } }; reload()
    }
    internal fun resume(conversation:String) {conversationID=conversation}
    suspend fun knownCases(answer:JSONObject)=components().engine.knownCases(answer)
    data class SavedTurn(val data:JSONObject,val attachments:List<HelperAttachmentDescriptor>)
    suspend fun savedTurns():List<SavedTurn> {
        val c=components();val id=conversationID
        val saved=c.store.conversation(id) ?: return emptyList()
        val current=question?.id ?: saved.stringOrNull("questionID")
        val turns=saved.optJSONArray("turns")?.values().orEmpty().filterIsInstance<JSONObject>().mapNotNull { turn ->
            val items=turn.optJSONArray("items")?.values().orEmpty().filterIsInstance<JSONObject>()
            fun parts(item:JSONObject?)=item?.optJSONArray("content")?.values().orEmpty().filterIsInstance<JSONObject>()
            val user=parts(items.firstOrNull {it.optString("role")=="user"})
            val question=user.lastOrNull {it.optString("type")=="input_text"}?.stringOrNull("text")
            val answer=parts(items.lastOrNull {it.optString("role")=="assistant"}).lastOrNull()?.stringOrNull("text")?.let {runCatching {JSONObject(it)}.getOrNull()}
            if (question==null || answer?.stringOrNull("summary")==null) null
            else obj("questionID" to turn.opt("questionID"),"current" to (turn.optString("questionID")==current),"question" to question,"answer" to answer,"answerMeta" to turn.opt("answerMeta"),
                "request" to if (turn.optString("questionID")==saved.optString("questionID")) saved.optJSONArray("sent")?.values()?.lastOrNull() else null) to
                user.mapNotNull {it.stringOrNull(HelperAttachmentReference.ID_KEY)}
        }
        val files=if(turns.all {it.second.isEmpty()}) emptyMap() else try {
            c.attachmentStore?.list(id).orEmpty().associateBy {it.id}
        } catch(_:HelperAttachmentFailure) {emptyMap()}
        return turns.map {(data,ids)->SavedTurn(data,ids.mapNotNull(files::get))}
    }
    fun noteUserAction(id: String) = scope.launch {
        try { components().backend.noteAction(id, System.currentTimeMillis()) }
        catch (_:Exception) { }
    }
    private suspend fun makeQuestion(): HelperQuestion {
        if (purpose.value !in HELPER_PURPOSES) throw HelperFailure(HelperError.INVALID)
        val c = components(); val defaults = c.store.setting("defaultModelEffort") as JSONObject
        return HelperQuestion(conversationID = conversationID, purpose=purpose.value, text = draft.value, model = selectedModel.value ?: defaults.getString("model"), effort = selectedEffort.value ?: defaults.getString("effort"),
            invocation = invocation ?: throw HelperFailure(HelperError.INVALID), capNanoUSD = questionCap.value ?: c.store.setting("perQuestionCap") as String, excludedContext = excludedContext.value,
            attachmentIDs=attachmentsMutable.value.map {it.id})
    }
    fun startAttachmentTurn():Job=scope.launch {try {discardAttachmentTurn();preparedQuestion=null} catch(e:Exception) {fail(e)}}
    private fun resetAttachmentTurn() {attachmentTurnID=UUID.randomUUID().toString();attachmentsMutable.value=emptyList()}
    private suspend fun discardAttachmentTurn() {
        if(attachmentTurnID!=lastSentAttachmentTurnID && attachmentsMutable.value.isNotEmpty())
            components().attachmentStore?.deleteTurn(conversationID,attachmentTurnID)
        resetAttachmentTurn()
    }
    internal fun attachmentReferences()=mapOf(conversationID to attachmentsMutable.value.mapTo(mutableSetOf()) {it.id})
    suspend fun addAttachmentURI(uri:String):HelperAttachmentDescriptor {
        if(phaseMutable.value is HelperPhase.Collecting || phaseMutable.value is HelperPhase.Working) throw HelperFailure(HelperError.UNAVAILABLE)
        if(attachmentTurnID==lastSentAttachmentTurnID) resetAttachmentTurn()
        val c=components();val store=c.attachmentStore ?: throw HelperFailure(HelperError.UNAVAILABLE)
        val defaults=c.store.setting("defaultModelEffort") as JSONObject
        HelperAttachmentSupport.validate(selectedModel.value ?: defaults.getString("model"))
        val addition=store.addURI(uri,conversationID,attachmentTurnID,HelperRedactor(c.store.correspondence(conversationID),source="폰"))
        try {c.store.saveCorrespondence(conversationID,addition.redactor.correspondence)}
        catch(e:Exception) {runCatching {store.remove(conversationID,addition.attachment.id)};throw e}
        attachmentsMutable.value=attachmentsMutable.value+addition.attachment;preparedQuestion=null;return addition.attachment
    }
    suspend fun addAttachmentImage(data:ByteArray,name:String="pasted-image.png"):HelperAttachmentDescriptor {
        if(phaseMutable.value is HelperPhase.Collecting || phaseMutable.value is HelperPhase.Working) throw HelperFailure(HelperError.UNAVAILABLE)
        if(attachmentTurnID==lastSentAttachmentTurnID) resetAttachmentTurn()
        val c=components();val store=c.attachmentStore ?: throw HelperFailure(HelperError.UNAVAILABLE)
        val defaults=c.store.setting("defaultModelEffort") as JSONObject
        HelperAttachmentSupport.validate(selectedModel.value ?: defaults.getString("model"))
        val addition=store.addImageBytes(data,name,conversationID,attachmentTurnID)
        attachmentsMutable.value=attachmentsMutable.value+addition.attachment;preparedQuestion=null;return addition.attachment
    }
    suspend fun removeAttachment(id:String) {
        if(phaseMutable.value is HelperPhase.Collecting || phaseMutable.value is HelperPhase.Working || attachmentsMutable.value.none {it.id==id})
            throw HelperAttachmentFailure.NOT_FOUND
        val store=components().attachmentStore ?: throw HelperFailure(HelperError.UNAVAILABLE)
        store.remove(conversationID,id);attachmentsMutable.value=attachmentsMutable.value.filterNot {it.id==id};preparedQuestion=null
    }
    fun preparePreview() = scope.launch { try { val q = makeQuestion(); preparedQuestion=q; previewMutable.value = components().engine.preview(q,budgetMutable.value?.optString("budgetMode")=="shared") } catch (e: Exception) { fail(e) } }
    @Synchronized fun send(reusingQuestion: Boolean = false):Job = enqueue(reusingQuestion)
    @Synchronized private fun enqueue(reusingQuestion:Boolean=false,fresh:Boolean=false,text:String?=null):Job {
        waiting?.takeIf {it.isActive}?.let {return it}
        val previous=consumer?.takeIf {it.isActive}
        val registration=try {workers.register()} catch (e:HelperFailure) {fail(e);return Job().also {it.complete()}}
        lateinit var launched:Job
        launched=scope.launch(context=registration,start=CoroutineStart.LAZY) {
            try {
                previous?.join();currentCoroutineContext().ensureActive()
                synchronized(this@HelperStateHolder) { waiting=null;consumer=launched }
                if (fresh) {
                    question=null;preparedQuestion=null
                    if(text!=null && attachmentTurnID==lastSentAttachmentTurnID) resetAttachmentTurn()
                }
                if (text!=null) draft.value=text
                val candidate = makeQuestion()
                currentCoroutineContext().ensureActive()
                val q = (if (reusingQuestion) question?.takeIf {it.purpose==candidate.purpose} else preparedQuestion?.takeIf {it.copy(id=candidate.id)==candidate}) ?: candidate
                if(!reusingQuestion) lastSentAttachmentTurnID=attachmentTurnID
                question = q; preparedQuestion=null; phaseMutable.value = HelperPhase.Collecting; checksMutable.value = emptyList(); readResultsMutable.value = emptyList(); partialMutable.value = ""; presentAnswer(null);metaMutable.value=null;retryingMutable.value=null;repairingMutable.value=false;failureMutable.value=null; proposalsMutable.value = emptyList(); operationsMutable.value = emptyList();runStepsMutable.value=emptyList();runStateMutable.value=null;runEndReasonMutable.value=null; spendMutable.value="0";reservedMutable.value="0"
                components().engine.ask(q, longerAnswer = reusingQuestion).collect { consumeDeferred(q,it) }; reload()
            } catch (e:CancellationException) {fail(HelperFailure(HelperError.CANCELLED));throw e}
            catch (e: Exception) { fail(e) }
            finally { synchronized(this@HelperStateHolder) { if (waiting===launched) waiting=null;if (consumer===launched) consumer=null } }
        }
        if (previous!=null) waiting=launched else consumer=launched
        registration.attach {launched.cancel()}
        launched.invokeOnCompletion {registration.finish()}
        launched.start();return launched
    }
    @Synchronized fun stop():Job {
        shellApprovalController.cancel()
        waiting?.cancel()
        consumer?.cancel()
        val running=question
        return scope.launch {
            try {
                cancelShellWork()
                val c=components()
                try {c.store.authorityEvent(HelperAuthorityEvent.STOP)}
                finally {if(running!=null) runCatching {c.engine.cancel(running.id)} else cancelShellWork()}
                reload()
            }
            catch (e:CancellationException) {throw e}
            catch (_:Exception) {phaseMutable.value=HelperPhase.Blocked(HelperError.STORE_ERROR)}
        }
    }
    fun longerAnswer():Job = send(reusingQuestion = true)
    suspend fun longerEstimate(): JSONObject = question?.let { components().engine.longerEstimate(it.id) } ?: obj("available" to false,"nanoUSD" to "0")
    suspend fun sampleCost(modelID: String, output: Long = 7000): JSONObject {
        val c=components();return c.engine.sampleCost(c.catalog.model(modelID),output)
    }
    suspend fun displayText(text: String): String = HelperRedactor(components().store.correspondence(conversationID)).display(text)
    fun retry():Job = enqueue(fresh=true)
    fun followup(text: String):Job = enqueue(fresh=true,text=text)
    fun chooseAskUser(choice:String):Job {
        val ask=answerMutable.value?.optJSONObject("ask_user") ?: throw HelperFailure(HelperError.UNAVAILABLE)
        if(choice !in ask.getJSONArray("choices").values()) throw HelperFailure(HelperError.INVALID)
        purpose.value="followup"
        return followup(choice)
    }
    suspend fun review(id: String): JSONObject {
        val c = components(); val p = c.engine.proposal(id)
        val current = if (p.change.target.installation == c.store.installationID && p.expected != null) c.backend.snapshot(p.expected.groupID, p.change.target) else p.expected
        return obj("proposalID" to id, "device" to ActionRegistry.targetJSON(p.change.target), "current" to current?.json(), "proposed" to p.change.value, "actionID" to p.change.actionID, "reason" to p.reason)
    }
    private suspend fun <T> action(block:suspend () -> T):T = try { block() } catch (e:CancellationException) { throw e } catch (e:Exception) { throw e as? HelperFailure ?: HelperFailure(HelperError.UNAVAILABLE) }
    suspend fun apply(id: String):JSONObject = action { components().engine.apply(id,"manual").also { operationChanged(it);reload() } }
    suspend fun reviewUndo(id: String): SettingBundle = components().sync.reviewUndo(id)
    suspend fun retryOperation(id: String):JSONObject = action { components().sync.retryOperation(id).also { operationChanged(it) } }
    suspend fun undo(id: String, reviewedCurrent: SettingBundle):JSONObject = action {
        val receipt=components().engine.revert(id,reviewedCurrent)
        operationChanged(receipt);reload()
        journal.undoResult(receipt)
    }
    suspend fun undoQuestionChanges():HelperQuestionUndoResult {
        val c=components();val questionID=displayedQuestionID() ?: throw HelperFailure(HelperError.NOT_FOUND)
        val run=c.store.runs().firstOrNull {it.questionID==questionID} ?: throw HelperFailure(HelperError.NOT_FOUND)
        val steps=project(run,c.store.changes(),c.actions);val items=mutableListOf<HelperQuestionUndoItem>()
        for(operationID in HelperRunStep.undoableOperationIDs(steps)) {
            try {
                val current=c.sync.reviewUndo(operationID);val receipt=c.engine.revert(operationID,current)
                operationChanged(receipt);items+=HelperQuestionUndoItem(operationID,receipt.copy())
            } catch(error:Exception) {
                items+=HelperQuestionUndoItem(operationID,
                    errorCode=(error as? HelperFailure)?.code?.wireCode ?: HelperError.UNAVAILABLE.wireCode)
            }
        }
        reload()
        return HelperQuestionUndoResult(questionID,items.map {item->
            if(item.receipt==null) item else item.copy(receipt=journal.undoResult(item.receipt))
        })
    }
    fun observeOperation(id: String) = scope.launch {
        val end = android.os.SystemClock.elapsedRealtime() + 30_000
        do {
            val receipt = runCatching { components().sync.refreshOperation(id) }.getOrNull() ?: break
            operationChanged(receipt); if (receipt.getString("state") !in setOf("accepted", "prepared", "applying")) break
            kotlinx.coroutines.delay(1000)
        } while (android.os.SystemClock.elapsedRealtime() < end)
        reload()
    }
    suspend fun requestShellApproval(prompt:HelperShellApprovalPrompt):AuthorizationUse = shellApprovalController.authorize(prompt)
    fun shellApprovalRecord(authorizationID:String)=shellApprovalController.approvalRecord(authorizationID)
    fun approveShell(id:String,remember:Boolean=false):Boolean = shellApprovalController.approve(id,remember)
    fun declineShell(id:String):Boolean = shellApprovalController.decline(id)
    suspend fun requestRunAllowance(runID:String,kind:String)=runAllowanceController.ensure(runID,kind)
    fun continueRun(id:String):Boolean=runAllowanceController.goOn(id)
    internal fun cancelShellWork() {shellApprovalController.cancel();runAllowanceController.cancel();cancelShellSessions()}
    suspend fun editSetting(name: String,value:Any) = action {
        val cancelsShell=name=="applyMode"
        if(cancelsShell) cancelShellWork()
        val c=components();c.store.editSetting(name,value);c.engine.authorityChanged(cancelsShell);reload();c.sync.exchange();reload()
    }
    suspend fun defaultModelEffort():JSONObject = components().store.setting("defaultModelEffort") as JSONObject
    suspend fun setWebSearchEnabled(enabled:Boolean)=editSetting("webSearchEnabled",enabled)
    suspend fun models(account:HelperBilling):List<JSONObject> = components().catalog.models(account)
    suspend fun displayModels(account:HelperBilling):List<JSONObject> = components().catalog.displayModels(account)
    suspend fun notOffered(account:HelperBilling):List<JSONObject> = components().catalog.notOffered(account)
    suspend fun chooseModel(model:String?,effort:String?,account:HelperBilling?,supported:List<String> = emptyList())=action {
        val c=components();c.store.setDefaultModel(model,effort,account,supported);reload();c.sync.exchange();reload()
    }
    private suspend fun presentAnswer(value:JSONObject?) {
        val references=HelperAnswerReferences.parse(value)
        referencesMutable.value=references
        knownCasesMutable.value=if(value==null) emptyList() else components().engine.knownCases(value)
        answerMutable.value=value?.copy()
    }
    suspend fun selectMode(mode:HelperEffectiveMode)=action {
        val cancelsShell=mode!=HelperEffectiveMode.FULL_AUTHORITY
        if(cancelsShell) cancelShellWork()
        val c=components();try {c.store.selectMode(mode);c.engine.authorityChanged(cancelsShell);if(cancelsShell) c.sync.exchange()} finally {reload()}
    }
    suspend fun acknowledgeAuthorityReset() {components().store.acknowledgeAuthorityReset();reload()}
    suspend fun setShellEnabled(enabled:Boolean)=action {
        if(!enabled) cancelShellWork()
        val c=components();c.store.setShellEnabled(enabled);c.engine.authorityChanged(!enabled);reload()
    }
    suspend fun setApprovalMode(mode:HelperApprovalMode)=action {
        cancelShellWork();val c=components();c.store.setApprovalMode(mode);c.engine.authorityChanged(true);reload()
    }
    suspend fun setJudge(model:String?,effort:String?)=action {
        cancelShellWork();val c=components()
        if(model!=null) {
            val value=c.catalog.model(model)
            if(effort!=null && effort !in value.efforts) throw HelperFailure(HelperError.MODEL_UNAVAILABLE)
        }
        c.store.setJudge(model,effort);c.engine.authorityChanged(true);reload()
    }
    suspend fun revokeStandingGrant(id:String)=action {
        cancelShellWork();val c=components();c.store.revokeStandingGrant(id);c.engine.authorityChanged(true);reload()
    }
    suspend fun revokeAllStandingGrants()=action {
        cancelShellWork();val c=components();c.store.revokeAllStandingGrants();c.engine.authorityChanged(true);reload()
    }
    suspend fun retryPlan() = action { components().engine.retryPlan();reload() }
    suspend fun signInWithChatGPT():String = components().planProvider?.signInWithChatGPT()
        ?: throw HelperSignInException(HelperSignInFailure.STORE_ERROR)
    suspend fun cancelSignIn() {components().planProvider?.cancelSignIn()}
    suspend fun signOutChatGPT():HelperSignOutResult {
        cancelShellWork()
        var authorityFailed=false
        val result=try {changeCredentials {
            try {it.store.authorityEvent(HelperAuthorityEvent.SIGN_OUT);it.engine.authorityChanged(true)} catch (_:Exception) {authorityFailed=true}
            it.planProvider?.signOutChatGPT() ?: HelperSignOutResult.UNCONFIRMED
        }} catch (_:Exception) {HelperSignOutResult.UNCONFIRMED}
        reload();if(authorityFailed) phaseMutable.value=HelperPhase.Blocked(HelperError.STORE_ERROR);return result
    }
    suspend fun acknowledgePlanNotice() {components().planProvider?.acknowledgePlanNotice()}
    private suspend fun <T> validatingKey(block:suspend (HelperInferenceWorkers.Work)->T):T = coroutineScope {
        val work=workers.register()
        val saving=async(context=work,start=CoroutineStart.LAZY) {work.check();block(work)}
        saving.invokeOnCompletion {work.finish()}
        work.attach {saving.cancel()}
        saving.start();saving.await()
    }
    suspend fun saveKey(key:String):HelperKeySaveResult = validatingKey {work->
        val c=components();work.check()
        val keys=c.keys ?: return@validatingKey HelperKeySaveResult.STORE_ERROR
        val http=c.keyHTTP ?: return@validatingKey HelperKeySaveResult.STORE_ERROR
        val (status,count)=HelperKeyValidation.check(http,key,work)
        work.check()
        if (status==401) {keys.rejected(work);work.check();reload();return@validatingKey HelperKeySaveResult.REJECTED}
        try {
            c.store.authorityEvent(HelperAuthorityEvent.KEY_SET);c.engine.authorityChanged();work.check()
            keys.save(key,if (count==null) null else System.currentTimeMillis().toString(),count,work=work)
            work.check();offers.clear();work.check()
            if (count!=null) try {c.catalog.refresh(true)} catch (_:Exception) {work.check()}
            work.check();reload();work.check()
            if (count==null) HelperKeySaveResult.SAVED_UNCHECKED else HelperKeySaveResult.SAVED_CHECKED
        } catch (e:CancellationException) {throw e}
        catch (_:Exception) {work.check();reload();HelperKeySaveResult.STORE_ERROR}
    }
    suspend fun deleteKey():Boolean {
        cancelShellWork()
        var authorityFailed=false
        val deleted=try {changeCredentials {c->
            val keys=c.keys ?: return@changeCredentials false
            try {c.store.authorityEvent(HelperAuthorityEvent.KEY_REMOVAL);c.engine.authorityChanged(true)} catch (_:Exception) {authorityFailed=true}
            keys.delete();offers.clear();true
        }} catch (_:Exception) {false}
        reload();if(authorityFailed) phaseMutable.value=HelperPhase.Blocked(HelperError.STORE_ERROR);return deleted
    }
    private suspend fun <T> changeCredentials(change:suspend (HelperRuntime.Components)->T):T {
        workers.beginCredentialChange()
        var other:HelperInferenceWorkers?=null
        try {
            val c=components()
            if (c.engine.inference.workers !== workers) {other=c.engine.inference.workers;other.beginCredentialChange()}
            return change(c)
        } finally {other?.endCredentialChange();workers.endCredentialChange()}
    }
    suspend fun acceptOffer(id:String):HelperKeySaveResult = validatingKey {work->
        val c=components();work.check()
        val keys=c.keys ?: return@validatingKey HelperKeySaveResult.STORE_ERROR
        val http=c.keyHTTP ?: return@validatingKey HelperKeySaveResult.STORE_ERROR
        try {
            val code=offers.accept(id,{HelperKeyValidation.check(http,it,work)},{value,checked,count->
                work.check();c.store.authorityEvent(HelperAuthorityEvent.KEY_SET);c.engine.authorityChanged();work.check();keys.save(value,checked,count,fromMac=true,work=work)
            })
            work.check()
            if (code=="rejected") keys.rejected(work)
            work.check()
            if (code=="savedChecked") try {c.catalog.refresh(true)} catch (_:Exception) {work.check()}
            work.check();reload();work.check()
            when(code) {"savedChecked"->HelperKeySaveResult.SAVED_CHECKED;"savedUnchecked"->HelperKeySaveResult.SAVED_UNCHECKED;
                "rejected"->HelperKeySaveResult.REJECTED;else->HelperKeySaveResult.REFUSED}
        } catch (e:CancellationException) {throw e}
        catch (_:Exception) {work.check();reload();HelperKeySaveResult.STORE_ERROR}
    }
    suspend fun declineOffer(id:String):Boolean = offers.decline(id)
    suspend fun setUsePeerCredentials(on:Boolean) = action { components().store.setUsePeerCredentials(on);reload() }
    suspend fun refreshModels(force:Boolean=true) = action {
        val catalog=components().catalog;observeCatalog(catalog)
        catalogRefreshMutable.value=catalog.refreshState.value.copy(refreshing=true)
        try {catalog.refresh(force)} finally {catalogRefreshMutable.value=catalog.refreshState.value;reload()}
    }
    suspend fun acceptPrices(id:String) = action { components().catalog.accept(id);reload() }
    fun acknowledgeNotification(id: String) { notificationMutable.value = notificationMutable.value.filter { it.getString("operationID") != id } }
    private fun fail(e: Exception) {
        (e as? HelperFailure)?.detail?.let {failureMutable.value=it}
        val error = (e as? HelperFailure)?.code ?: HelperError.UNAVAILABLE
        val next = if (error == HelperError.MONTHLY_LIMIT) Instant.now().atZone(ZoneOffset.UTC).withDayOfMonth(1).toLocalDate().plusMonths(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli().toString() else null
        phaseMutable.value = HelperPhase.Blocked(error, next)
    }
    internal suspend fun consumeDeferred(q:HelperQuestion,event:HelperEvent) {
        if(event.kind=="operation" || (question?.id==q.id && conversationID==q.conversationID)) consume(event)
    }
    internal suspend fun consume(event:HelperEvent) {
        if (event.kind!="retrying") retryingMutable.value=null
        repairingMutable.value=helperRepairingAfter(event,repairingMutable.value)
        when (event.kind) {
            "collecting" -> phaseMutable.value=HelperPhase.Collecting
            "checking" -> {phaseMutable.value=HelperPhase.Working;checksMutable.value+=event.value as String}
            "preview" -> previewMutable.value=event.value as JSONObject?
            "partial" -> partialMutable.value=event.value as String
            "readResult" -> readResultsMutable.value+=event.value as JSONObject
            "cost" -> {val value=event.value as JSONObject;spendMutable.value=value.getString("spentNanoUSD");reservedMutable.value=value.getString("reservedNanoUSD");certaintyMutable.value=value.getString("certainty")}
            "retrying" -> {retryingMutable.value=event.value as JSONObject;if (!event.value.isNull("route")) partialMutable.value="";refreshCredentials()}
            "answerMeta" -> metaMutable.value=event.value as JSONObject
            "answer" -> {presentAnswer(event.value as JSONObject);phaseMutable.value=HelperPhase.Answered}
            "proposal" -> proposalsMutable.value+=event.value as HelperProposal
            "operation" -> operationChanged(event.value as JSONObject)
            "error" -> {
                failureMutable.value=event.value as? JSONObject
                event.error?.let {fail(HelperFailure(it))}
            }
            "stopped" -> if (phaseMutable.value is HelperPhase.Collecting || phaseMutable.value is HelperPhase.Working) phaseMutable.value=HelperPhase.Ready
        }
    }
    internal suspend fun operationChanged(receipt: JSONObject) {
        operationsMutable.value = operationsMutable.value.filter { it.getString("operationID") != receipt.getString("operationID") } + receipt.copy()
        val c = components(); val row = c.store.change(receipt.getString("operationID"))
        if (row != null && (row.getJSONArray("canonicalGroups").values().contains("phone.debugging") || row.optJSONObject("effects")?.optBoolean("debuggingChanged") == true) && (row.getString("mode") == "auto" || row.getString("originInstallationID") != c.store.installationID) && receipt.getString("state") in setOf("applied", "unknown")) {
            reload()
            notificationMutable.value = notificationMutable.value.filter { it.getString("operationID") != receipt.getString("operationID") } + receipt.copy()
        } else reload()
    }
    internal suspend fun refreshBudget() {
        val (connected,supportsSync)=peerState()
        budgetMutable.value=components().store.spendSummary(connected,supportsSync)
        refreshCredentials()
    }
    private suspend fun displayedQuestionID():String?=question?.id ?: components().store.conversation(conversationID)?.stringOrNull("questionID")
    private fun project(run:HelperRunRecord,changes:List<JSONObject>,actions:ActionRegistry):List<HelperRunStep> {
        return run.operations.map {operation->
            val row=changes.firstOrNull {it.optString("operationID")==operation.operationID}
            val receipt=when {
                row==null->null
                !row.isNull("receipt")->row.getJSONObject("receipt")
                else->actions.receipt(row)
            }
            HelperRunStep.operation(operation,receipt)
        }
    }
    private var credentialInputs:Job?=null
    @Synchronized private fun observeCredentialInputs() {
        if (credentialInputs==null) credentialInputs=scope.launch {kotlinx.coroutines.flow.combine(selectedModel,selectedEffort,questionCap) {_,_,_->Unit}.collect {refreshCredentials()}}
    }
    private var planInputs:Job?=null
    private var catalogInputs:Job?=null
    @Synchronized private fun observeCatalog(value:ModelCatalog) {
        if(catalogInputs==null) catalogInputs=scope.launch {value.refreshState.collect {catalogRefreshMutable.value=it}}
    }
    @Synchronized private fun observePlan(provider:HelperChatGPTProvider?) {
        if (planInputs==null && provider!=null) planInputs=scope.launch {
            launch {provider.signIn.collect {signInMutable.value=it}}
            launch {provider.authorizationURL.collect {signInURLMutable.value=it}}
            launch {provider.planNoticePending.collect {planNoticeMutable.value=it}}
        }
    }
    private suspend fun refreshCredentials() {
        val c=components();val defaults=c.store.setting("defaultModelEffort") as JSONObject
        defaultModelMutable.value=c.store.defaultModelSelection()
        val current=invocation ?: HelperInvocation("helper.settings","settings",null,"0",HelperTarget(c.store.installationID,"phone",""))
        val q=HelperQuestion(conversationID=conversationID,purpose=purpose.value,text=draft.value,model=selectedModel.value ?: defaults.getString("model"),effort=selectedEffort.value ?: defaults.getString("effort"),invocation=current,capNanoUSD=questionCap.value ?: c.store.setting("perQuestionCap") as String)
            .copy(attachmentIDs=attachmentsMutable.value.map {it.id})
        credentialsMutable.value=c.engine.credentials(q,budgetMutable.value?.optString("budgetMode")=="shared")
        modelAccountsMutable.value=c.engine.inference.credentials.accounts()
        val modelAvailability=HelperAttachmentSupport.availability(q.model)
        val peer=credentialsMutable.value?.optJSONObject("peer")
        val oldPeerOnly=attachmentsMutable.value.isNotEmpty() && credentialsMutable.value?.isNull("next")==true &&
            peer?.optBoolean("enabled")==true && peer.optBoolean("connected") && peer.optBoolean("accepts") && !peer.optBoolean("attachments")
        val availability=if(oldPeerOnly) HelperAttachmentAvailability(false,HelperAttachmentFailure.PEER.code,HelperAttachmentFailure.PEER.reason) else modelAvailability
        attachmentsMutable.value=attachmentsMutable.value.map {it.withAvailability(availability)}
        keyMutable.value=when(credentialsMutable.value?.getJSONObject("apiKey")?.getString("state")) {"available","rejected"->HelperKeyStatus.AVAILABLE;"unreadable"->HelperKeyStatus.INACCESSIBLE;else->HelperKeyStatus.MISSING}
    }
    internal suspend fun reload() {
        val c = components();observeCredentialInputs();observePlan(c.planProvider);refreshBudget()
        webSearchMutable.value=c.store.setting("webSearchEnabled") as Boolean
        settingsMutable.value = c.store.sharedSettings(); catalogMutable.value = c.catalog.state(); catalogRefreshMutable.value=c.catalog.refreshState.value;observeCatalog(c.catalog); usageMutable.value = c.store.entries(); journalMutable.value = c.store.changes()
        authorityMutable.value=c.store.localAuthority();grantsMutable.value=c.store.standingGrants()
        questionUsageMutable.value=c.store.questionUsage()
        operationsMutable.value=operationsMutable.value.map { receipt -> journalMutable.value.firstOrNull { it.getString("operationID")==receipt.getString("operationID") }?.let { it.optJSONObject("receipt") ?: c.actions.receipt(it) } ?: receipt }
        val questionID=displayedQuestionID();val run=questionID?.let {id->c.store.runs().firstOrNull {it.questionID==id}}
        if(run!=null) {
            runStateMutable.value=run.state;runEndReasonMutable.value=run.endReason
            val steps=project(run,journalMutable.value,c.actions).toMutableList()
            if(run.state=="waitingApproval") {
                val card=pendingShellApproval.value
                steps+=HelperRunStep(card?.id ?: "${run.runID}:approval","shell",HelperRunStepState.WAITING_APPROVAL,
                    classification=card?.classification?.wire)
            }
            pendingRunAllowance.value?.takeIf {it.runID==run.runID}?.let {card->
                steps+=HelperRunStep(card.id,card.kind,HelperRunStepState.WAITING_ALLOWANCE)
            }
            runStepsMutable.value=steps
        } else {runStateMutable.value=null;runEndReasonMutable.value=null;runStepsMutable.value=emptyList()}
        val digest = c.sync.dirty(); if (localDigest != digest) { localDigest = digest; peerChanged() }
    }
}

internal fun helperRepairingAfter(event: HelperEvent, was: Boolean): Boolean = when (event.kind) {
    "retrying" -> {
        val value = event.value as? JSONObject
        when {
            value?.optString("reason") == HelperModelRepair.REASON -> true
            value != null && !value.isNull("route") -> false
            else -> was
        }
    }
    "collecting", "checking", "answer", "error", "stopped" -> false
    else -> was
}
