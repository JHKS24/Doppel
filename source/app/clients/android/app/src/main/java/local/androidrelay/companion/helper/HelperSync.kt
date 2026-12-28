package local.androidrelay.companion.helper

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import local.androidrelay.companion.relay.RelayFailureDiagnostics
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class HelperPeer(val installation: String, val target: HelperTarget,val minor:Int=0)
internal class HelperSync(private val store: HelperStore, private val rules: HelperRules, private val actions: ActionRegistry,
    private val backend: HelperBackend, private val scope: CoroutineScope, private val clock: HelperClock = HelperClock(),
    private val localTarget: suspend () -> HelperTarget, private val peer: suspend () -> HelperPeer?,
    private val collectLocal: suspend (HelperInvocation, Long, Long) -> HelperContext,
    private val send: suspend (HelperWireRequest) -> HelperWireReply,
    private val plan:HelperChatGPTProvider?=null,
    private val exchangeFailed:(HelperExchangeFailure)->Unit=RelayFailureDiagnostics::helperExchange) {
    val schedule=HelperExchangeSchedule { clock.monotonic() }
    private val gate = Mutex()
    private var exchangeTask: Deferred<Boolean>? = null
    private val queued = mutableSetOf<String>()
    private val peerJobs=mutableMapOf<String,Job>()
    init {actions.peerStateExpectation={stateExpectation(it)}}
    suspend fun learnPeer(installation: String, binding: String): Boolean {
        if (binding.isEmpty() || binding != localTarget().peerBinding || runCatching { UUID.fromString(installation).toString() == installation }.getOrDefault(false).not()) return false
        if (store.peerInstallation(binding) == installation) return false
        store.learnPeer(installation, binding)
        lastPeerContext=null;lastPeerBinding=null;return true
    }
    private suspend fun wireReceipt(row: JSONObject): JSONObject {
        val result=baseWireReceipt(row)
        if(row.has("peerRunID")) {
            if(row.has("peerObservedAfter")) result.put("observedAfter",row.optJSONObject("peerObservedAfter")?.let {observation(SettingBundle.parse(it),ActionRegistry.parseTarget(row.getJSONObject("target")))} ?: JSONObject.NULL)
            result.put("schemaVersion",3).put("runID",row.getString("peerRunID"))
                .put("observationIDs",row.optJSONArray("observationIDs") ?: JSONArray())
                .put("verificationReason",row.opt("verificationReason") ?: JSONObject.NULL)
                .put("cancellationAcknowledged",store.peerCancellation(row.getString("operationID"))!=null)
            if(!row.isNull("startedAtUtcMs") && !row.optBoolean("peerFinished")) result.put("state","applying")
            val restore=row.optJSONObject("restore")?.stringOrNull("operationID")?.let {store.change(it)}
            result.put("restore",JSONArray(listOfNotNull(restore?.let {baseWireReceipt(it)})))
        }
        HelperWire.receipt(result,row.has("peerRunID")); return result
    }
    private fun baseWireReceipt(row:JSONObject):JSONObject {
        val result=actions.receipt(row)
        if (!row.isNull("observedAfter")) result.put("observedAfter", observation(SettingBundle.parse(row.getJSONObject("observedAfter")), ActionRegistry.parseTarget(row.getJSONObject("target"))))
        return result
    }
    suspend fun receive(request: HelperWireRequest, authorized: () -> Boolean): HelperWireReply {
        val receivedAtMs=clock.monotonic()
        val v = request.value
        val result = try {
            if (!authorized() || v.getString("recipient") != store.installationID) throw HelperFailure(HelperError.WRONG_PEER)
            if(v.getString("kind")=="apply" && v.getJSONObject("body").getString("operation")=="submitV3")
                store.notePeerAdmission(v.getJSONObject("body"),v.getString("sender"),receivedAtMs)
            val remote = peer() ?: throw HelperFailure(HelperError.WRONG_PEER)
            if (v.getString("sender") != remote.installation) throw HelperFailure(HelperError.WRONG_PEER)
            val target = localTarget()
            if (v.getInt("minor")>remote.minor) throw HelperFailure(HelperError.UNSUPPORTED)
            val body = when (v.getString("kind")) {
                "sync" -> receivePage(v.getJSONObject("body"), remote.installation,v.getInt("minor"))
                "context" -> contextReply(v.getJSONObject("body"), target,v.getInt("minor"))
                "apply" -> if(v.getJSONObject("body").getString("operation").endsWith("V3")) receiveApplyV3(v.getJSONObject("body"),remote.installation,target) else receiveApply(v.getJSONObject("body"), remote.installation, target)
                else -> throw HelperFailure(HelperError.UNSUPPORTED)
            }
            if (!authorized()) throw HelperFailure(HelperError.WRONG_PEER)
            obj("protocol" to 1, "minor" to v.getInt("minor"), "requestID" to v.get("requestID"), "sender" to store.installationID, "ok" to true, "error" to null, "body" to body)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val failure=e as? HelperFailure
            val code=(failure?.code ?: HelperError.UNEXPECTED_LOCAL_FAILURE).peerCompatibleWireCode(v.getInt("minor"))
            obj("protocol" to 1, "minor" to v.getInt("minor"), "requestID" to v.get("requestID"), "sender" to store.installID(), "ok" to false, "error" to code, "body" to null)
        }
        return HelperWireReply(result)
    }
    private fun HelperStore.installID() = installationID
    private fun ack(issuer: String, month: String, sequence: Long) = obj("issuer" to issuer, "month" to month, "sequence" to sequence.toString())
    private suspend fun importPage(rows: List<JSONObject>, sender: String, month: String,minor:Int): Long {
        val ordered = rows.map { it.uint("sequence") }; require(ordered == ordered.sorted() && ordered.distinct().size == ordered.size)
        store.merge(rows, sender, month)
        val cursor = maxOf(store.cursor(sender, month, "received",minor), ordered.lastOrNull() ?: 0)
        store.acknowledge(sender, month, cursor, "received",minor); return cursor
    }
    private suspend fun receivePage(b: JSONObject, sender: String,minor:Int): JSONObject {
        if (minor>=1) plan?.learnPeerRegistration(b.optJSONObject("registration"))
        val month = b.getString("wantMonth"); store.mergeSettings(b.getJSONObject("settings"))
        val received = importPage(b.getJSONArray("ledger").values().map { it as JSONObject }, sender, month,minor)
        b.optJSONObject("receivedThrough")?.let {
            require(it.getString("issuer") == store.installationID && it.getString("month") == month)
            store.acknowledge(sender, month, it.uint("sequence"), "sent",minor)
        }
        val page = store.page(month, b.uint("wantAfter"),minor=minor); val next = page.lastOrNull()?.uint("sequence") ?: b.uint("wantAfter")
        val operations = mutableListOf<JSONObject>()
        for (id in b.getJSONArray("wantOperations").values()) store.change(id as String)?.takeIf { it.getString("originInstallationID") == sender && !it.has("peerRunID") }?.let { operations += wireReceipt(it) }
        return obj("ruleVersion" to 1, "settings" to store.sharedSettings(minor), "ledger" to JSONArray(page), "receivedThrough" to ack(sender, month, received), "nextAfter" to next.toString(), "more" to store.page(month, next, 1,minor).isNotEmpty(), "operations" to JSONArray(operations)).apply {
            if (minor>=1) plan?.registration()?.let {put("registration",it)}
        }
    }
    private suspend fun contextReply(b: JSONObject, target: HelperTarget,minor:Int): JSONObject {
        val start = b.uint("windowStartUtcMs"); val end = b.uint("windowEndUtcMs"); val maximum = b.getInt("maxEvents")
        val c = collectLocal(HelperInvocation("peer", if(maximum==0) "helperSettings" else "helperContext", null, clock.utc().toString(), target),start,end)
        val events = c.payload.getJSONArray("events").values().map { it as JSONObject }.filter { PhoneHelperBackend.overlaps(it,start,end) }
        val groups = b.getJSONArray("groups").values().mapNotNull { c.bundles[it as String]?.let { bundle -> observation(bundle, target, c.knownLiterals) } }
        val supported = rules.actions.filter { it.getString("owner") == c.payload.getJSONObject("header").getString("source") }.map { it.getString("id") }.sorted()
        val changes = if(maximum==0) emptyList() else store.changes().filter { it.uint("acceptedAtUtcMs") >= clock.utc() - 86_400_000 }.take(24).map { row -> JSONObject().apply {
            listOf("operationID", "actionID", "startedAtUtcMs", "state", "verification").forEach { put(it, row.get(it)) }
            if(row.has("peerRunID") && getString("state") in setOf("refusedBeforeStart","cancelledBeforeStart","cancelling","needsUser")) put("state",if(getString("state")=="cancelling") "accepted" else "failed")
        } }
        val selected = events.takeLast(maximum).map { row -> JSONObject().apply { listOf("id", "source", "segment", "code", "firstUtcMs", "lastUtcMs", "count", "timeQuality").forEach { put(it, row.opt(it) ?: JSONObject.NULL) } } }
        return obj("ruleVersion" to 1, "installation" to store.installationID, "appVersion" to c.payload.getJSONObject("header").get("appVersion"), "observedAtUtcMs" to clock.utc().toString(), "available" to true, "ageMs" to "0",
            "state" to HelperRedactor(source = "폰").redact(HelperWire.selectedState(c.payload), c.knownLiterals), "settings" to JSONArray(groups), "events" to JSONArray(selected),
            "coverage" to c.payload.getJSONObject("coverage").copy().put("requestedStart", start.toString()).put("requestedEnd", end.toString()).put("truncated", events.size > maximum || c.payload.getJSONObject("coverage").optBoolean("truncated")),
            "supportedActions" to JSONArray(supported), "recentChanges" to JSONArray(changes)).apply {
                if(minor>=2) {val authority=store.localAuthority();put("peerAuthority",obj("fullAuthority" to authority.fullAuthority,"authorityEpoch" to authority.epochs.authorityEpoch,"stateDigest" to stateDigest(c)))}
            }
    }
    private suspend fun stateExpectation(target:HelperTarget):JSONObject {
        val now=clock.utc();val context=collectLocal(HelperInvocation("peer","helperSettings",null,now.toString(),target),now,now)
        return obj("groupID" to "state","sha256" to stateDigest(context),"subjectHash" to null)
    }
    private suspend fun receiveApply(b: JSONObject, sender: String, target: HelperTarget): JSONObject {
        actions.recover()
        val id = b.getString("operationID")
        store.change(id)?.let { prior ->
            if (prior.getString("originInstallationID") != sender) throw HelperFailure(HelperError.WRONG_PEER)
            if (b.getString("operation") != "status" && !same(prior.opt("wireRequest"), b)) throw HelperFailure(HelperError.INVALID)
            return wireReceipt(prior)
        }
        if (b.getString("operation") == "status") throw HelperFailure(HelperError.NOT_FOUND)
        val proposal: HelperProposal?; val expected: SettingBundle?; val action: JSONObject
        if (b.getString("operation") == "submit") {
            action = rules.action(b.getString("actionID")); if (action.getString("owner") != "phone") throw HelperFailure(HelperError.UNSUPPORTED); rules.validateAction(b.getString("actionID"), b.get("value"))
            if (action.getString("kind") == "setting") {
                expected = backend.snapshot(action.getJSONArray("groups").getString(0), target)
                if (!same(expectation(expected, target), b.get("expectedBefore"))) throw HelperFailure(HelperError.CONFLICT)
            } else { require(b.isNull("expectedBefore")); expected = null }
            proposal = HelperProposal(b.getString("proposalID"), b.getString("answerID"), b.getString("conversationID"), "", ValidatedChange(b.getString("actionID"), b.get("value"), target), expected, true)
        } else {
            val old = store.change(b.getString("undoOf")) ?: throw HelperFailure(HelperError.NOT_FOUND)
            if (old.getString("originInstallationID") != sender || old.isNull("before")) throw HelperFailure(HelperError.NOT_FOUND)
            action = rules.action(old.getString("actionID")); expected = backend.snapshot(old.getJSONObject("before").getString("groupID"), target)
            if (!same(expectation(expected, target), b.get("expectedCurrent"))) throw HelperFailure(HelperError.CONFLICT)
            proposal = null
        }
        val row = obj("v" to 1, "operationID" to id, "originInstallationID" to sender, "targetInstallationID" to store.installationID, "peerBinding" to target.peerBinding, "target" to ActionRegistry.targetJSON(target), "request" to (proposal?.let(ActionRegistry::proposalJSON) ?: b), "wireRequest" to b,
            "conversationID" to b.opt("conversationID"), "answerID" to b.opt("answerID"), "proposalID" to b.opt("proposalID"), "mode" to (b.stringOrNull("mode") ?: "undo"), "autoSlot" to b.opt("autoSlot"), "actionID" to action.get("id"), "canonicalGroups" to action.get("groups"), "value" to b.opt("value"),
            "before" to expected?.json(), "intendedAfter" to null, "observedAfter" to null, "state" to "accepted", "completion" to null, "verification" to "notRequested", "acceptedAtUtcMs" to clock.utc().toString(), "startedAtUtcMs" to null, "appliedAtUtcMs" to null, "resultAtUtcMs" to null, "rollback" to null, "undoOf" to b.opt("undoOf"), "errorCode" to null)
        val accepted = store.acceptChange(row)
        if (gate.withLock { queued.add(id) }) scope.launch {
            try {
                if (proposal != null) actions.submit(proposal, b.getString("mode"), id, sender, b.longOrNull("autoSlot")?.toInt(), accepted = true)
                else actions.revert(b.getString("undoOf"), expected!!, operationID = id)
            } catch (e: Exception) {
                withContext(NonCancellable) {
                    val current=store.change(id) ?: return@withContext
                    if(current.getString("state") in setOf("accepted","prepared")) {
                        val code=(e as? HelperFailure)?.code ?: HelperError.UNAVAILABLE
                        runCatching {store.recordChange(accepted.copy().put("state",if(code==HelperError.CONFLICT) "conflict" else "failed")
                            .put("errorCode",code.wireCode).put("resultAtUtcMs",clock.utc().toString()))}
                    }
                }
            } finally { withContext(NonCancellable) {gate.withLock {queued.remove(id)}} }
        }
        return wireReceipt(accepted)
    }
    private fun peerOperation(operation:String,row:JSONObject)=obj("operation" to operation,"operationID" to row.getString("operationID"),"runID" to row.getString("peerRunID"),"actionID" to row.getString("actionID"))
    private fun peerTerminal(b:JSONObject,state:String,error:String?,acknowledged:Boolean=false)=obj(
        "schemaVersion" to 3,"operationID" to b.getString("operationID"),"runID" to b.getString("runID"),"actionID" to b.getString("actionID"),
        "state" to state,"completion" to if(state=="unknown") "unknown" else "confirmed","verification" to "notRequested","observedAfter" to null,
        "undoAvailable" to false,"rollbackState" to null,"resultAtUtcMs" to clock.utc().toString(),"errorCode" to error,
        "restore" to JSONArray(),"observationIDs" to JSONArray(),"verificationReason" to null,"cancellationAcknowledged" to acknowledged)
    private suspend fun continuePeerChange(b:JSONObject,sender:String,target:HelperTarget,accepted:JSONObject):JSONObject {
        val id=b.getString("operationID")
        val proposal=HelperProposal(id,b.getString("questionID"),b.getString("conversationID"),"",ValidatedChange(b.getString("actionID"),b.get("value"),target),null,true)
        val work=gate.withLock {peerJobs[id] ?: scope.launch(start=CoroutineStart.LAZY) {
            try {
                val result=actions.submit(proposal,"auto",id,sender,accepted=true,fullAuthority=true,peerAdmission=b)
                if(!result.has("operationID")) {
                    store.finishPeerChangeBeforeStart(id,if(result.optString("reason")=="needsUser") "needsUser" else "refusedBeforeStart",result.optString("reason","unavailable"))
                }
            } catch(e:Exception) {
                withContext(NonCancellable) {
                    val code=if(e is CancellationException) HelperError.CANCELLED else (e as? HelperFailure)?.code ?: HelperError.UNAVAILABLE
                    runCatching {
                        val current=store.finishPeerChangeBeforeStart(id,if(e is CancellationException) "cancelledBeforeStart" else "refusedBeforeStart",code.wireCode)
                        if(!current.optBoolean("peerFinished")) store.recordChange(current.put("state","unknown").put("completion","unknown")
                            .put("verification","unavailable").put("peerFinished",true).put("errorCode",code.wireCode).put("resultAtUtcMs",clock.utc().toString()))
                    }
                }
            } finally {withContext(NonCancellable) {gate.withLock {peerJobs.remove(id)}}}
        }.also {peerJobs[id]=it}}
        work.start()
        return wireReceipt(store.change(id) ?: accepted)
    }
    private suspend fun receiveApplyV3(b:JSONObject,sender:String,target:HelperTarget):JSONObject {
        val id=b.getString("operationID");val operation=b.getString("operation")
        val prior=store.change(id)
        if(prior!=null && (prior.getString("originInstallationID")!=sender || prior.getString("peerBinding")!=target.peerBinding || prior.optString("peerRunID")!=b.getString("runID") || prior.getString("actionID")!=b.getString("actionID"))) throw HelperFailure(HelperError.WRONG_PEER)
        if(prior!=null && operation=="submitV3" && !same(prior.opt("wireRequest"),b)) throw HelperFailure(HelperError.INVALID)
        if(operation=="cancelV3") {
            store.persistPeerCancellation(b,sender,target.peerBinding)
            val latest=store.change(id)
            if(latest==null) return peerTerminal(b,"cancelledBeforeStart","cancelled",true)
            if(latest.getString("state")=="cancelledBeforeStart") gate.withLock {peerJobs[id]}?.cancel()
            return wireReceipt(store.change(id) ?: latest)
        }
        store.peerCancellation(id)?.let {cancelled->
            if(cancelled.getString("sender")!=sender || cancelled.getString("peerBinding")!=target.peerBinding || cancelled.getString("runID")!=b.getString("runID") || cancelled.getString("actionID")!=b.getString("actionID")) throw HelperFailure(HelperError.WRONG_PEER)
            return store.change(id)?.let {wireReceipt(it)} ?: peerTerminal(b,"cancelledBeforeStart","cancelled",true)
        }
        if(prior!=null) {
            actions.recover()
            val current=store.change(id) ?: prior
            return if(operation=="submitV3" && current.getString("state")=="accepted" && current.isNull("startedAtUtcMs") && !current.optBoolean("peerFinished"))
                continuePeerChange(b,sender,target,current) else wireReceipt(current)
        }
        if(operation=="statusV3") throw HelperFailure(HelperError.NOT_FOUND)
        val definition=try {rules.action(b.getString("actionID"))} catch(e:HelperFailure) {
            if(e.code!=HelperError.UNSUPPORTED) throw e
            return peerTerminal(b,"refusedBeforeStart",e.code.wireCode)
        }
        rules.validateAction(b.getString("actionID"),b.get("value"))
        if(definition.getString("owner")!="phone") return peerTerminal(b,"refusedBeforeStart","unsupported")
        try {actions.recover()} catch(e:Exception) {
            store.change(id)?.let {return wireReceipt(it)}
            return peerTerminal(b,"refusedBeforeStart",(e as? HelperFailure)?.code?.wireCode ?: "unavailable")
        }
        val proposal=HelperProposal(id,b.getString("questionID"),b.getString("conversationID"),"",ValidatedChange(b.getString("actionID"),b.get("value"),target),null,true)
        val row=obj("v" to 1,"operationID" to id,"originInstallationID" to sender,"targetInstallationID" to store.installationID,"peerBinding" to target.peerBinding,"target" to ActionRegistry.targetJSON(target),
            "request" to ActionRegistry.proposalJSON(proposal),"wireRequest" to b,"peerRunID" to b.getString("runID"),"peerFinished" to false,
            "conversationID" to b.getString("conversationID"),"answerID" to b.getString("questionID"),"proposalID" to id,"mode" to "auto","autoSlot" to null,"actionID" to b.getString("actionID"),"canonicalGroups" to definition.getJSONArray("groups"),"value" to b.get("value"),
            "before" to null,"intendedAfter" to null,"observedAfter" to null,"state" to "accepted","completion" to null,"verification" to "notRequested","acceptedAtUtcMs" to clock.utc().toString(),"startedAtUtcMs" to null,"resultAtUtcMs" to null,"rollback" to null,"undoOf" to null,"errorCode" to null)
        val accepted=try {store.acceptPeerChange(row,b)} catch(e:HelperFailure) {
            if(e.code in setOf(HelperError.INVALID,HelperError.WRONG_PEER)) throw e
            store.change(id)?.let {return wireReceipt(it)}
            if(e.code !in setOf(HelperError.FORBIDDEN,HelperError.CANCELLED,HelperError.DEADLINE,HelperError.STORE_ERROR)) throw e
            val cancelled=store.peerCancellation(id)!=null
            return peerTerminal(b,if(cancelled) "cancelledBeforeStart" else "refusedBeforeStart",e.code.wireCode,cancelled)
        }
        if(accepted.getString("state")!="accepted") return wireReceipt(accepted)
        return continuePeerChange(b,sender,target,accepted)
    }
    suspend fun peerActionsAvailable()=(peer()?.minor ?: 0)>=2
    suspend fun applyLoop(actionID:String,value:Any,conversationID:String,runID:String):JSONObject {
        val remote=peer()?.takeIf {it.minor>=2} ?: throw HelperFailure(HelperError.UNSUPPORTED)
        var run=store.checkRun(runID)
        if(!run.fullAuthority || run.peerBinding!=remote.target.peerBinding) throw HelperFailure(HelperError.FORBIDDEN)
        val action=rules.action(actionID);rules.validateAction(actionID,value)
        if(action.getString("owner")=="phone" || rules.authority.recovery(actionID)==null) throw HelperFailure(HelperError.UNSUPPORTED)
        val context=changeContext(action.getJSONArray("groups").getString(0))
        if(!context.optBoolean("available") || context.optString("installation")!=remote.installation) throw HelperFailure(HelperError.UNAVAILABLE)
        val authority=context.optJSONObject("peerAuthority") ?: throw HelperFailure(HelperError.UNSUPPORTED)
        if(!authority.getBoolean("fullAuthority")) throw HelperFailure(HelperError.FORBIDDEN,obj("reason" to "needsUserOnPeer"))
        val before=if(action.getString("kind")=="setting") context.getJSONArray("settings").values().filterIsInstance<JSONObject>().firstOrNull {
            it.getString("groupID")==action.getJSONArray("groups").getString(0) &&
                (it.getString("groupID")!="mac.screenRoute" || it.getJSONObject("redactedValues").has("present")==(actionID=="mac.clearScreenNetworkChoice"))
        } ?: throw HelperFailure(HelperError.UNAVAILABLE) else null
        val expected=before?.getJSONObject("expectation") ?: obj("groupID" to "state","sha256" to authority.getString("stateDigest"),"subjectHash" to null)
        store.recordRunObservation(runID,ActionRegistry.ownerObservation("peer_status",localTarget(),context,clock))
        run=store.checkRun(runID)
        val recoveryMs=checkNotNull(rules.authority.recovery(actionID)).timeoutMs
        val id=UUID.randomUUID().toString();val target=remote.target
        val body=obj("operation" to "submitV3","operationID" to id,"runID" to runID,"questionID" to run.questionID,"conversationID" to conversationID,"actionID" to actionID,"value" to value,
            "authorityEpoch" to authority.getLong("authorityEpoch"),"expectedBefore" to expected,"remainingMs" to recoveryMs.toString())
        val proposal=HelperProposal(id,run.questionID,conversationID,"",ValidatedChange(actionID,value,target),before?.let {SettingBundle(it.getString("groupID"),it.getJSONObject("redactedValues"))},true,expected)
        val row=obj("v" to 1,"operationID" to id,"originInstallationID" to store.installationID,"targetInstallationID" to remote.installation,"peerBinding" to target.peerBinding,"target" to ActionRegistry.targetJSON(target),
            "request" to ActionRegistry.proposalJSON(proposal),"wireRequest" to body,"peerRunID" to runID,"conversationID" to conversationID,"answerID" to run.questionID,"proposalID" to id,"mode" to "auto","autoSlot" to null,
            "actionID" to actionID,"canonicalGroups" to action.getJSONArray("groups"),"value" to value,"before" to proposal.expected?.json(),"observedAfter" to null,"state" to "accepted","completion" to null,"verification" to "notRequested",
            "acceptedAtUtcMs" to clock.utc().toString(),"startedAtUtcMs" to null,"resultAtUtcMs" to null,"rollback" to null,"undoOf" to null,"errorCode" to null)
        store.prepareRunOperation(runID,"mutation",id);store.recordChange(row)
        try {
            val caller=CoroutineScope(currentCoroutineContext())
            var receipt=store.commitRunOperation(runID,id,peerChange=row) {caller.async(start=CoroutineStart.UNDISPATCHED) {runCatching {request("apply",body)}}}.await().getOrThrow()
            receipt=importReceipt(receipt,row)
            while(receipt.getString("state") in setOf("accepted","prepared","applying","cancelling")) {
                currentCoroutineContext().ensureActive();store.checkRun(runID);clock.sleep(250)
                receipt=refreshOperation(id)
            }
            return receipt
        } catch(e:Exception) {
            return withContext(NonCancellable) {
                val latest=store.change(id) ?: row
                if(e is CancellationException || !store.run(runID).open) {
                    cancelPeerChange(latest);throw e
                }
                val operation=store.run(runID).operations.first {it.operationID==id}
                if(operation.state=="ready") {store.cancelRunOperation(runID,id,"cancelled");throw e}
                val receipt=peerTerminal(body,"unknown",(e as? HelperFailure)?.code?.wireCode ?: "unavailable")
                importReceipt(receipt,latest,fromPeer=false)
            }
        }
    }
    private suspend fun cancelPeerChange(row:JSONObject):JSONObject {
        val cancelling=store.beginPeerCancellation(row.getString("operationID"))
        if(cancelling.getString("state")!="cancelling" || cancelling.optJSONObject("receipt")?.optBoolean("cancellationAcknowledged")==true) return cancelling.optJSONObject("receipt") ?: actions.receipt(cancelling)
        actions.changed(actions.receipt(cancelling))
        val remote=peer()
        if(remote?.installation!=cancelling.getString("targetInstallationID") || remote.target.peerBinding!=cancelling.getString("peerBinding")) return actions.receipt(cancelling)
        return try {importReceipt(request("apply",peerOperation("cancelV3",cancelling)),cancelling).also {actions.changed(it)}}
        catch(_:Exception) {actions.receipt(cancelling)}
    }
    suspend fun cancelRun(runID:String) {
        for(row in store.changes().filter {it.optString("peerRunID")==runID && it.getString("originInstallationID")==store.installationID}) cancelPeerChange(row)
    }
    suspend fun currentPeer()=peer()
    suspend fun request(kind: String, body: JSONObject): JSONObject {
        val inference=kind in HelperWire.inferenceKinds
        val remote = peer() ?: throw HelperFailure(if(inference) HelperError.PEER_ROUTE_LOST else HelperError.UNAVAILABLE)
        val id = UUID.randomUUID().toString()
        if (inference && remote.minor<1) throw HelperFailure(HelperError.UNSUPPORTED)
        val minor=when {
            inference -> remote.minor
            kind=="context" || kind=="apply" && body.optString("operation").endsWith("V3") -> minOf(remote.minor,2)
            else -> minOf(remote.minor,1)
        }
        val request=HelperWireRequest(obj("protocol" to 1, "minor" to minor, "requestID" to id, "sender" to store.installationID, "recipient" to remote.installation, "kind" to kind, "body" to body))
        val result=try {send(request).value} catch(e:HelperFailure) {
            if(inference && (e.code==HelperError.UNAVAILABLE || e.code==HelperError.OFFLINE)) throw HelperFailure(HelperError.PEER_ROUTE_LOST,e.detail)
            throw e
        }
        if (result.getString("requestID") != id || result.getString("sender") != remote.installation || result.getInt("minor")!=minor) throw HelperFailure(HelperError.WRONG_PEER)
        if (!result.getBoolean("ok")) throw HelperFailure(helperPeerErrorFromWire(result.getString("error")),result.optJSONObject("body"))
        return result.getJSONObject("body")
    }
    suspend fun exchange(): Boolean {
        val work = gate.withLock { exchangeTask ?: scope.async {
            val result=performExchange()
            if(result) schedule.succeeded()
            store.noteExchangeResult(result)
            result
        }.also { exchangeTask = it } }
        return try { work.await() } finally { gate.withLock { if (exchangeTask === work) exchangeTask = null } }
    }
    suspend fun settleExchange() {
        val work=gate.withLock {exchangeTask} ?: return
        work.join()
        gate.withLock {if(exchangeTask===work) exchangeTask=null}
    }
    private suspend fun performExchange(): Boolean {
        val remote = peer() ?: return false
        return try {
            val settledMonths = schedule.settledMonths
            val current = clock.month(clock.utc()); val open = store.openReservationMonths(remote.installation)
            val months = (store.months() + current).distinct().filter { month ->
                month == current || month in open || settledMonthKey(remote, month) !in settledMonths ||
                    store.page(month, store.cursor(remote.installation, month, "sent", remote.minor), 1, remote.minor).isNotEmpty()
            }.sortedWith(compareByDescending<String> { it == current }.thenByDescending { it })
            for (month in months) {
                var sent = store.cursor(remote.installation, month, "sent",remote.minor); var received = store.cursor(remote.installation, month, "received",remote.minor)
                var confirmCursor = true
                while (true) {
                    val page = if (confirmCursor) emptyList() else store.page(month, sent,minor=remote.minor)
                    val last = page.lastOrNull()?.uint("sequence") ?: sent; val more = store.page(month, last, 1,remote.minor).isNotEmpty()
                    val waiting = store.changes().filter { it.getString("originInstallationID") == store.installationID && it.getString("targetInstallationID") == remote.installation && !it.has("peerRunID") && (it.getString("state") in setOf("accepted", "prepared", "applying", "unknown") || it.getString("verification") == "pending" || it.optJSONObject("receipt")?.optString("rollbackState") == "armed") }
                    val body=obj("ruleVersion" to 1, "settings" to store.sharedSettings(remote.minor), "ledger" to JSONArray(page), "more" to more, "receivedThrough" to ack(remote.installation, month, received), "wantMonth" to month, "wantAfter" to received.toString(), "wantOperations" to JSONArray(waiting.take(16).map { it.getString("operationID") }))
                    if (remote.minor>=1) plan?.registration()?.let {body.put("registration",it)}
                    val result = request("sync", body)
                    if (remote.minor>=1) plan?.learnPeerRegistration(result.optJSONObject("registration"))
                    store.mergeSettings(result.getJSONObject("settings"))
                    for (receipt in result.getJSONArray("operations").values().map { it as JSONObject }) {
                        store.change(receipt.getString("operationID"))?.takeIf { it.getString("targetInstallationID") == remote.installation }?.let { importReceipt(receipt, it) }
                    }
                    received = importPage(result.getJSONArray("ledger").values().map { it as JSONObject }, remote.installation, month,remote.minor)
                    val ack = result.getJSONObject("receivedThrough"); require(result.uint("nextAfter") == received && ack.getString("issuer") == store.installationID && ack.getString("month") == month && (confirmCursor || ack.uint("sequence") >= last))
                    confirmCursor = false
                    sent = ack.uint("sequence"); store.acknowledge(remote.installation, month, sent, "sent",remote.minor)
                    if (!more && !result.getBoolean("more") && store.page(month, sent, 1,remote.minor).isEmpty()) break
                }
                store.finishExchange(month)
                if (month < clock.month(clock.utc() - 86_400_000)) settledMonths += settledMonthKey(remote, month)
            }
            if(remote.minor>=2) for(row in store.changes().filter {it.has("peerRunID") && !it.optBoolean("peerTerminal") && it.getString("originInstallationID")==store.installationID && it.getString("targetInstallationID")==remote.installation && it.getString("state") in setOf("accepted","prepared","applying","cancelling","unknown")}) {
                if(row.optBoolean("cancelRequested") && row.optJSONObject("receipt")?.optBoolean("cancellationAcknowledged")!=true) cancelPeerChange(row)
                else runCatching {refreshOperation(row.getString("operationID"))}
            }
            true
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            schedule.failed(); exchangeFailed(HelperExchangeFailure.of(e))
            false
        }
    }
    private fun settledMonthKey(remote: HelperPeer, month: String) = "${remote.installation}:${remote.minor}:$month"
    @Volatile private var lastPeerContext: JSONObject? = null
    @Volatile private var lastPeerBinding: String? = null
    private suspend fun changeContext(group:String):JSONObject {
        val now=clock.utc().toString()
        return request("context",obj("ruleVersion" to 1,"windowStartUtcMs" to now,"windowEndUtcMs" to now,
            "maxEvents" to 0,"groups" to JSONArray(listOf(group))))
    }
    suspend fun peerContext(start: Long? = null, end: Long? = null, timeoutMs:Long=2_000): JSONObject {
        val now = clock.utc()
        return try { withTimeout(timeoutMs) { request("context", obj("ruleVersion" to 1, "windowStartUtcMs" to (start ?: (now - 1_800_000)).toString(), "windowEndUtcMs" to (end ?: now).toString(), "maxEvents" to 128,
            "groups" to JSONArray(rules.actions.flatMap { it.getJSONArray("groups").values().map { group -> group as String } }.distinct().sorted()))) }.also { lastPeerContext = it.copy();lastPeerBinding=localTarget().peerBinding } }
        catch (_: Exception) {
            val old = lastPeerContext
            if (old != null && lastPeerBinding == localTarget().peerBinding) old.copy().put("available", false).put("ageMs", maxOf(0, now-old.uint("observedAtUtcMs")).toString()).put("settings", JSONArray())
            else obj("available" to false, "ageMs" to null, "observedAtUtcMs" to now.toString())
        }
    }
    suspend fun apply(p: HelperProposal, intent: String): JSONObject {
        if (p.change.target.installation == store.installationID) return actions.submit(p, intent)
        val remote = peer()?.takeIf { it.installation == p.change.target.installation } ?: throw HelperFailure(HelperError.UNAVAILABLE)
        if (intent == "auto" && (!p.evidenceValid || store.setting("applyMode") != "auto")) throw HelperFailure(HelperError.UNAVAILABLE)
        val used = store.changes().filter { it.stringOrNull("answerID") == p.answerID && it.getString("originInstallationID") == store.installationID }.mapNotNull { it.longOrNull("autoSlot")?.toInt() }.toSet()
        val slot = if (intent == "auto") (0..2).firstOrNull { it !in used } else null
        if (intent == "auto" && slot == null) throw HelperFailure(HelperError.AUTO_SLOTS_EXHAUSTED)
        val id = UUID.randomUUID().toString(); val action = rules.action(p.change.actionID)
        val body = obj("operation" to "submit", "operationID" to id, "ruleVersion" to 1, "answerID" to p.answerID, "proposalID" to p.id, "conversationID" to p.conversationID, "mode" to intent, "autoSlot" to slot, "actionID" to p.change.actionID, "value" to p.change.value, "expectedBefore" to p.remoteExpectation)
        val row = obj("v" to 1, "operationID" to id, "originInstallationID" to store.installationID, "targetInstallationID" to remote.installation, "peerBinding" to p.change.target.peerBinding, "target" to ActionRegistry.targetJSON(p.change.target), "request" to ActionRegistry.proposalJSON(p), "wireRequest" to body,
            "conversationID" to p.conversationID, "answerID" to p.answerID, "proposalID" to p.id, "mode" to intent, "autoSlot" to slot, "actionID" to action.get("id"), "canonicalGroups" to action.get("groups"), "value" to p.change.value, "before" to p.expected?.json(), "observedAfter" to null, "state" to "accepted", "completion" to null, "verification" to "notRequested", "acceptedAtUtcMs" to clock.utc().toString(), "startedAtUtcMs" to null, "resultAtUtcMs" to null, "rollback" to null, "undoOf" to null, "errorCode" to null)
        return submitRemote(row)
    }
    private suspend fun submitRemote(row: JSONObject): JSONObject {
        val body = row.getJSONObject("wireRequest")
        store.recordChange(row)
        var answered = false
        return try { val receipt = request("apply", body); answered = true; importReceipt(receipt, row) } catch (e: Exception) {
            val refusal = (e as? HelperFailure)?.code?.takeIf { !answered && it in setOf(HelperError.CONFLICT, HelperError.FORBIDDEN, HelperError.UNSUPPORTED, HelperError.NOT_FOUND) }
            val ended = row.copy().put("state", if (refusal == null) "unknown" else if (refusal == HelperError.CONFLICT) "conflict" else "failed")
                .put("errorCode", refusal?.wireCode ?: "unavailable").put("completion", if (refusal == null) "unknown" else "confirmed")
                .put("resultAtUtcMs", clock.utc().toString())
            withContext(NonCancellable) {store.recordChange(ended)}
            if(e is CancellationException) throw e
            actions.receipt(ended)
        }
    }
    private suspend fun importReceipt(receipt: JSONObject, row: JSONObject,fromPeer:Boolean=true): JSONObject {
        HelperWire.receipt(receipt,row.has("peerRunID")); require(receipt.getString("operationID") == row.getString("operationID") && receipt.getString("actionID") == row.getString("actionID"))
        val result = row.copy().put("receipt", receipt)
        listOf("state", "verification", "completion", "resultAtUtcMs").forEach { result.put(it, receipt.get(it)) }
        if (receipt.getString("state") == "noOp") result.put("autoSlot", JSONObject.NULL)
        if(row.has("peerRunID")) {
            require(receipt.optInt("schemaVersion")==3 && receipt.getString("runID")==row.getString("peerRunID"))
            val current=store.importPeerReceipt(row.getString("operationID"),receipt,fromPeer)
            val effective=current.getJSONObject("receipt")
            store.finishPeerRunOperation(row.getString("peerRunID"),row.getString("operationID"),effective)
            return effective.copy().put("state",current.getString("state"))
        }
        store.recordChange(result)
        if (receipt.getString("state") == "reverted") row.stringOrNull("undoOf")?.let { store.change(it) }?.let { original ->
            original.optJSONObject("receipt")?.put("undoAvailable", false)
            store.recordChange(original.put("undoneBy", row.getString("operationID")))
        }
        return receipt
    }
    suspend fun refreshOperation(id: String): JSONObject {
        val row = store.change(id) ?: throw HelperFailure(HelperError.NOT_FOUND)
        if (row.getString("targetInstallationID") == store.installationID) return if(row.has("peerRunID")) wireReceipt(row) else actions.receipt(row)
        if (peer()?.installation != row.getString("targetInstallationID")) throw HelperFailure(HelperError.WRONG_PEER)
        return importReceipt(request("apply",if(row.has("peerRunID")) peerOperation("statusV3",row) else obj("operation" to "status", "operationID" to id)), row)
    }
    suspend fun retryOperation(id: String): JSONObject {
        try { return refreshOperation(id) } catch (e: HelperFailure) {
            if (e.code != HelperError.NOT_FOUND) throw e
            val row = store.change(id) ?: throw e
            if(row.has("peerRunID") && (row.optBoolean("peerTerminal") || row.getString("state") in setOf("unknown","cancelling","cancelledBeforeStart") || row.optBoolean("cancelRequested") || !store.run(row.getString("peerRunID")).open)) throw e
            if (peer()?.installation != row.getString("targetInstallationID")) throw HelperFailure(HelperError.WRONG_PEER)
            return importReceipt(request("apply", row.getJSONObject("wireRequest")), row)
        }
    }
    private val undoReviews = java.util.concurrent.ConcurrentHashMap<String, JSONObject>()
    suspend fun reviewUndo(id: String): SettingBundle {
        val row = store.change(id) ?: throw HelperFailure(HelperError.NOT_FOUND)
        if (row.isNull("before")) throw HelperFailure(HelperError.UNAVAILABLE)
        val target = ActionRegistry.parseTarget(row.getJSONObject("target")); val group = row.getJSONObject("before").getString("groupID")
        if (target.installation == store.installationID) return backend.snapshot(group, target)
        if (peer()?.installation != target.installation) throw HelperFailure(HelperError.WRONG_PEER)
        val context = changeContext(group); val subject = row.getJSONObject("wireRequest").optJSONObject("expectedBefore")?.opt("subjectHash") ?: JSONObject.NULL
        val observation = context.optJSONArray("settings")?.values()?.map { it as JSONObject }?.firstOrNull { it.getString("groupID") == group && same(it.getJSONObject("expectation").get("subjectHash"), subject) }
        if (!context.optBoolean("available") || observation == null) throw HelperFailure(HelperError.UNAVAILABLE)
        if (!same(observation.get("expectation"), row.optJSONObject("receipt")?.optJSONObject("observedAfter")?.opt("expectation"))) throw HelperFailure(HelperError.CONFLICT)
        undoReviews[id] = observation; return SettingBundle(group, observation.getJSONObject("redactedValues"))
    }
    suspend fun undo(id: String, expected: SettingBundle): JSONObject {
        val row = store.change(id) ?: throw HelperFailure(HelperError.NOT_FOUND)
        if (row.getString("targetInstallationID") == store.installationID) return actions.revert(id, expected)
        if (peer()?.installation != row.getString("targetInstallationID")) throw HelperFailure(HelperError.WRONG_PEER)
        val review = undoReviews[id] ?: row.optJSONObject("receipt")?.optJSONObject("observedAfter") ?: throw HelperFailure(HelperError.UNAVAILABLE)
        if (!same(review.getJSONObject("redactedValues"), expected.values)) throw HelperFailure(HelperError.CONFLICT)
        val expectation = review.getJSONObject("expectation")
        val operation = UUID.randomUUID().toString(); val body = obj("operation" to "revert", "operationID" to operation, "undoOf" to id, "expectedCurrent" to expectation)
        val undo = row.copy().put("operationID", operation).put("undoOf", id).put("mode", "undo").put("autoSlot", JSONObject.NULL).put("state", "accepted").put("wireRequest", body).put("acceptedAtUtcMs", clock.utc().toString())
        listOf("peerRunID","peerTerminal","peerFinished","peerEpochs","peerObservedAfter","cancelRequested","receipt","observationIDs","verificationReason").forEach(undo::remove)
        val receipt=submitRemote(undo)
        val pending=setOf("accepted","prepared","applying")
        if(receipt.optString("state") !in pending) return receipt
        val end=clock.monotonic()+30_000
        try {
            do {
                val result=try {refreshOperation(operation)} catch(e:Exception) {
                    currentCoroutineContext().ensureActive()
                    if((e as? HelperFailure)?.code==HelperError.STORE_ERROR) break
                    null
                }
                if(result!=null && result.optString("state") !in pending) return result
                clock.sleep(1000)
            } while(clock.monotonic()<end)
        } catch(e:CancellationException) {
            withContext(NonCancellable) {store.unconfirmedUndo(operation)}
            throw e
        }
        return store.unconfirmedUndo(operation)
    }
    suspend fun dirty(): String {
        val settings = store.sharedSettings(); val stamps = JSONObject().apply { settings.keys().forEach { put(it, settings.getJSONObject(it).get("stamp")) } }
        val head = store.issuedHead()
        val results = store.changes().map { obj("id" to it.get("operationID"), "state" to it.get("state"), "verification" to it.get("verification"), "rollback" to it.optJSONObject("rollback")?.opt("state")) }
        return "1:" + digest(obj("stamps" to stamps, "head" to head.toString(), "operations" to JSONArray(results)))
    }
    companion object {
        fun stateDigest(context:HelperContext):String {
            val state=HelperWire.selectedState(context.payload)
            return digest(JSONObject().apply {
                for(key in listOf("source","peerLive","connectionIntended","pausedUntilUtcMs","offUntilUtcMs","permissions")) put(key,state.get(key))
            })
        }
        fun expectation(bundle: SettingBundle, target: HelperTarget) = obj("groupID" to bundle.groupID, "sha256" to digest(bundle.values), "subjectHash" to target.subject?.let(::digest))
        fun observation(bundle: SettingBundle, target: HelperTarget, known: Map<String, String> = emptyMap()): JSONObject {
            val literals = known.toMutableMap(); target.subject?.let { literals[it] = "Wi-Fi" }
            bundle.values.optJSONArray("choices")?.values()?.forEach { (it as JSONObject).stringOrNull("network")?.let { network -> literals[network] = "Wi-Fi" } }
            return obj("schemaVersion" to 1, "groupID" to bundle.groupID, "redactedValues" to HelperRedactor(source = if (bundle.groupID.startsWith("mac.")) "맥" else "폰").redact(bundle.values, literals), "expectation" to expectation(bundle, target))
        }
    }
}
