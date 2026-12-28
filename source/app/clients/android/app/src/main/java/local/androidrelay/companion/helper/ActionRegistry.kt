package local.androidrelay.companion.helper

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal class ActionRegistry(private val store: HelperStore, private val rules: HelperRules, private val backend: HelperBackend,
    private val scope: CoroutineScope, private val clock: HelperClock = HelperClock()) {
    private val lane = Mutex()
    private val cooldownUntil = mutableMapOf<String, Long>()
    private fun cooling(row: JSONObject): Boolean {
        val id = row.getString("operationID"); val deadline = cooldownUntil.getOrPut(id) { clock.monotonic() + (1_800_000 - (clock.utc() - row.uint("startedAtUtcMs"))).coerceIn(0, 1_800_000) }
        return clock.monotonic() < deadline
    }
    private val apartGroups=setOf("phone.debugging")
    private fun unchanged(row:JSONObject)=
        row.optString("state") in setOf("failed","conflict") && !row.isNull("before") && same(row.get("before"),row.opt("observedAfter"))
    @Volatile private var recovered = false
    var changed: suspend (JSONObject) -> Unit = {}
    var peerStateExpectation:suspend (HelperTarget)->JSONObject={throw HelperFailure(HelperError.UNAVAILABLE)}
    private fun remaining(row: JSONObject): Long {
        val rollback = row.getJSONObject("rollback")
        return if (clock.bootId() != "unknown" && rollback.getString("bootID") == clock.bootId()) rollback.uint("monotonicDeadlineMs")-clock.monotonic() else rollback.uint("deadlineUtcMs")-clock.utc()
    }
    suspend fun reconcileWatches() { store.changes().filter { it.getString("targetInstallationID") == store.installationID && it.optJSONObject("rollback")?.optString("state") == "armed" }.forEach {
        if (remaining(it) in 1..45000) arm(it) else evaluateRollback(it.getString("operationID"))
    } }
    suspend fun submit(p: HelperProposal, intent: String, operationID: String = UUID.randomUUID().toString(), origin: String = store.installationID, slot: Int? = null, accepted: Boolean = false,runID:String?=null,fullAuthority:Boolean=false,peerAdmission:JSONObject?=null): JSONObject {
        val run=if(peerAdmission==null) runID ?: currentCoroutineContext()[HelperRunContext]?.runID else null
        val epochs=store.localAuthority().epochs
        if (!recovered) recover()
        return lane.withLock {
            currentCoroutineContext().ensureActive()
            if(run!=null) {
                val record=store.checkRun(run)
                if(record.peerBinding!=p.change.target.peerBinding || p.change.target.installation!=store.installationID) throw HelperFailure(HelperError.WRONG_PEER)
                if(fullAuthority && !record.fullAuthority) throw HelperFailure(HelperError.FORBIDDEN)
                if(fullAuthority) record.changeBlockReason()?.let {return@withLock obj("ok" to false,"state" to "notDone","reason" to it)}
            }
            val action = rules.action(p.change.actionID); val id = action.getString("id"); val groups = action.getJSONArray("groups").values().map { it as String }
            rules.validateAction(id, p.change.value)
            val payload = proposalJSON(p)
            val previous = store.change(operationID)
            val peerEpochs=previous?.optJSONObject("peerEpochs")?.let(HelperEpochs::parse)
            if (previous != null) {
                if (!same(previous.get("request"), payload)) throw HelperFailure(HelperError.CONFLICT)
                if (!accepted || previous.getString("state") != "accepted") return@withLock receipt(previous)
            }
            val live = backend.liveness(p.change.target)
            if (live.binding != p.change.target.peerBinding) throw HelperFailure(HelperError.WRONG_PEER)
            if (intent == "auto" && !fullAuthority && (store.setting("applyMode") != "auto" || !p.evidenceValid)) throw HelperFailure(HelperError.UNAVAILABLE)
            val current = if (action.getString("kind") == "setting") backend.snapshot(groups[0], p.change.target) else null
            suspend fun checkPeerBefore() {
                val expected=if(current!=null) HelperSync.expectation(backend.snapshot(current.groupID,p.change.target),p.change.target) else peerStateExpectation(p.change.target)
                if(!same(expected,checkNotNull(peerAdmission).getJSONObject("expectedBefore"))) throw HelperFailure(HelperError.CONFLICT)
            }
            if(peerAdmission!=null) {
                store.checkPeerAdmission(peerAdmission,origin,p.change.target.peerBinding,checkNotNull(peerEpochs));checkPeerBefore()
            } else if (!same(current?.json(), p.expected?.json())) throw HelperFailure(HelperError.CONFLICT)
            val intended = backend.intended(p.change, current)
            val recovery=if(fullAuthority) rules.authority.recovery(id) ?: return@withLock obj("ok" to false,"state" to "notDone","reason" to "recoveryUnavailable") else null
            if(fullAuthority) {
                if(action.getString("owner")!="phone" || (run==null && peerAdmission==null)) return@withLock obj("ok" to false,"state" to "notDone","reason" to "otherDevice")
                val decision=rules.authority.classify(id,authorityValue(id,current),authorityValue(id,intended))
                if(decision!=HelperAuthorityDecision.AUTOMATIC) return@withLock obj("ok" to false,"state" to "notDone","reason" to if(decision==HelperAuthorityDecision.ASK_EACH_TIME) "needsUser" else "forbidden")
                if(peerAdmission!=null) store.checkPeerAdmission(peerAdmission,origin,p.change.target.peerBinding,checkNotNull(peerEpochs),checkNotNull(recovery).timeoutMs)
            }
            val noOp = current != null && same(current.json(), intended?.json())
            val now = clock.utc()
            val suppression = digest(obj("target" to p.change.target.peerBinding, "groups" to JSONArray(groups), "value" to (intended?.values ?: p.change.value)))
            var autoSlot: Int? = null
            if (intent == "auto" && !noOp) {
                val changes=store.changes()
                val apart=apartGroups.containsAll(groups)
                val ordinary=if(fullAuthority || !apart) emptySet() else store.changes(excludingFullAuthority=true).map {it.getString("operationID")}.toSet()
                if (changes.any { it.getString("conversationID") == p.conversationID && it.getString("mode") == "undo" && it.getString("suppression") == suppression }) throw HelperFailure(HelperError.USER_UNDONE)
                if (!fullAuthority && changes.any { row -> row.getString("mode") == "auto" && !row.isNull("startedAtUtcMs") && row.getString("targetInstallationID") == p.change.target.installation &&
                    row.getJSONArray("canonicalGroups").values().any { it in groups } &&
                    (!apart || row.getString("actionID")==id || (row.getString("operationID") in ordinary && !unchanged(row))) && cooling(row) }) throw HelperFailure(HelperError.COOLDOWN)
                if(run==null && !fullAuthority) {
                    val used = changes.filter { it.getString("operationID") != operationID && it.getString("answerID") == p.answerID && it.getString("originInstallationID") == origin }.mapNotNull { it.longOrNull("autoSlot")?.toInt() }.toSet()
                    autoSlot = slot ?: (0..2).firstOrNull { it !in used }
                    if (autoSlot == null || autoSlot !in 0..2 || autoSlot in used) throw HelperFailure(HelperError.AUTO_SLOTS_EXHAUSTED)
                }
            }
            val row = obj("v" to 1, "operationID" to operationID, "originInstallationID" to origin, "targetInstallationID" to p.change.target.installation,
                "peerBinding" to p.change.target.peerBinding, "target" to targetJSON(p.change.target), "conversationID" to p.conversationID, "answerID" to p.answerID, "proposalID" to p.id,
                "mode" to intent, "autoSlot" to autoSlot, "actionID" to id, "canonicalGroups" to JSONArray(groups), "value" to p.change.value,
                "before" to current?.json(), "intendedAfter" to intended?.json(), "observedAfter" to null, "state" to "accepted", "completion" to null,
                "verification" to "notRequested", "acceptedAtUtcMs" to now.toString(), "startedAtUtcMs" to null, "appliedAtUtcMs" to null, "resultAtUtcMs" to null,
                "rollback" to null, "undoOf" to null, "errorCode" to null, "request" to payload, "suppression" to suppression)
            previous?.optJSONObject("wireRequest")?.let { row.put("wireRequest", it) }
            if(peerAdmission!=null) row.put("peerRunID",peerAdmission.getString("runID")).put("peerEpochs",checkNotNull(peerEpochs).json()).put("peerFinished",false)
            suspend fun recordBeforeStart() {
                if(peerAdmission!=null) store.preparePeerChange(checkNotNull(peerEpochs),peerAdmission,row) else store.recordChange(row)
            }
            val caller=CoroutineScope(currentCoroutineContext())
            var started:Deferred<JSONObject>?=null
            suspend fun finishMutation():JSONObject {
            if (intent == "auto") cooldownUntil[operationID] = clock.monotonic() + 1_800_000
            var verificationBefore=live
            try {
                if(fullAuthority) verificationBefore=backend.liveness(p.change.target)
                val observed = backend.apply(p.change, current, operationID)
                observed.effects?.let { row.put("effects", it) }
                row.put("state", if (observed.completion == "unknown") "unknown" else if (observed.changed) "applied" else "noOp")
                    .put("observedAfter", observed.observedBundle?.json() ?: JSONObject.NULL).put("completion", observed.completion).put("appliedAtUtcMs", clock.utc().toString())
                if (!observed.changed && observed.completion == "confirmed") {
                    row.put("autoSlot", JSONObject.NULL).put("rollback", JSONObject.NULL)
                    if(peerAdmission==null) row.put("startedAtUtcMs", JSONObject.NULL)
                }
                if (fullAuthority || !action.isNull("check")) row.put("verification", "pending")
            } catch (e: Exception) {
                val actual = runCatching { backend.snapshot(groups[0], p.change.target) }.getOrNull()
                val unchanged=same(actual?.json(),current?.json()) && (!fullAuthority || (actual!=null && current!=null))
                row.put("state", if (ownerError(e) == HelperError.CONFLICT) "conflict" else if (unchanged) "failed" else "unknown")
                    .put("observedAfter", actual?.json() ?: JSONObject.NULL).put("completion", if(fullAuthority && unchanged) "confirmed" else if(!fullAuthority && actual!=null && !same(actual.json(),current?.json())) "partial" else "unknown")
                    .put("errorCode", ownerError(e).wireCode)
            }
            row.put("resultAtUtcMs", clock.utc().toString()); store.recordChange(row)
            var observation:HelperProbeObservation?=null
            if(fullAuthority) observation=verifyAndRestore(row,checkNotNull(recovery),current,intended,verificationBefore,p.change.target,run)
            else if (row.optString("verification") == "pending") verify(operationID, action.getString("check"), p.change.target)
            if (row.getString("state") in setOf("failed", "conflict", "noOp") && !row.isNull("rollback")) { row.getJSONObject("rollback").put("state", "cancelled"); store.recordChange(row) }
            if(peerAdmission!=null) {row.put("peerFinished",true);store.recordChange(row)}
            arm(row);return (if(fullAuthority) loopReceipt(row) else receipt(row)).also {
                if(run!=null) store.finishRunOperation(run,operationID,it,unknown=row.getString("state")=="unknown",observation=observation)
                changed(it)
            }
            }
            try {
                recordBeforeStart()
                if (noOp) {
                    row.put("state", "noOp").put("completion", "confirmed").put("observedAfter", current!!.json())
                    if(peerAdmission==null) {
                        store.recordChange(row)
                        if(run!=null) store.recordRunNoOp(run,operationID,receipt(row))
                    }
                    if(fullAuthority) {
                        val observation=ownerObservation(id,p.change.target,obj("observedAfter" to backend.snapshot(current.groupID,p.change.target).json()),clock)
                        if(run!=null) store.recordRunObservation(run,observation)
                        row.put("observationIDs",JSONArray(listOf(observation.observationID))).put("peerFinished",true).put("resultAtUtcMs",clock.utc().toString());recordBeforeStart()
                    }
                    return@withLock if(fullAuthority) loopReceipt(row) else receipt(row)
                }
                if (intent == "auto" && !fullAuthority && action.getString("rollback") == "connectionLoss" && live.live && live.intended) row.put("rollback", obj(
                    "eligible" to true, "connectedBefore" to true, "peerBinding" to live.binding, "deadlineUtcMs" to (now + 45000).toString(),
                    "bootID" to clock.bootId(), "monotonicDeadlineMs" to (clock.monotonic() + 45000).toString(), "state" to "armed"))
                row.put("state", "prepared"); recordBeforeStart()
                if(run!=null) store.prepareRunOperation(run,"mutation",operationID)
                currentCoroutineContext().ensureActive()
                row.put("state", "applying").put("startedAtUtcMs", clock.utc().toString())
                if(peerAdmission!=null) {
                    checkPeerBefore();currentCoroutineContext().ensureActive()
                    store.commitPeerMutation(checkNotNull(peerEpochs),peerAdmission,row,checkNotNull(recovery).timeoutMs) {started=caller.async(NonCancellable,start=CoroutineStart.UNDISPATCHED) {finishMutation()}}
                }
                else if(run==null) store.commitLocalMutation(epochs,intent=="auto",row) {started=caller.async(NonCancellable,start=CoroutineStart.UNDISPATCHED) {finishMutation()}}
                else store.commitRunOperation(run,operationID,change=row) {started=caller.async(NonCancellable,start=CoroutineStart.UNDISPATCHED) {finishMutation()}}
            } catch(e:Exception) {
                if(started==null) {
                    withContext(NonCancellable) {
                        if(!accepted) failBeforeStart(operationID,e)
                        if(run!=null && store.run(run).operations.any {it.operationID==operationID && it.state=="ready"}) store.cancelRunOperation(run,operationID,"cancelled")
                    }
                    throw e
                }
            }
            withContext(NonCancellable) {checkNotNull(started).await()}
        }
    }
    private suspend fun failBeforeStart(id:String,error:Exception) {
        val row=store.change(id) ?: return
        if(row.getString("state") !in setOf("accepted","prepared")) return
        val code=if(error is CancellationException) HelperError.CANCELLED else ownerError(error)
        row.put("state","failed").put("completion","confirmed").put("startedAtUtcMs",JSONObject.NULL)
            .put("autoSlot",JSONObject.NULL).put("rollback",JSONObject.NULL)
            .put("resultAtUtcMs",clock.utc().toString()).put("errorCode",code.wireCode)
        store.recordChange(row)
        changed(receipt(row))
    }
    private fun authorityValue(id:String,bundle:SettingBundle?):Any = when {
        bundle==null -> JSONObject.NULL
        id=="phone.usbDebugging" -> bundle.values.getBoolean("usb")
        id=="phone.wirelessDebugging" -> bundle.values.getBoolean("wireless")
        id=="phone.wirelessRestoreOnBoot" -> bundle.values.getBoolean("consent")
        id=="phone.contentSync" -> bundle.values
        else -> bundle.values.get("value")
    }
    private suspend fun verifyAndRestore(row:JSONObject,rule:HelperRecoveryRule,before:SettingBundle?,intended:SettingBundle?,liveBefore:HelperPeerLiveness,target:HelperTarget,runID:String?):HelperProbeObservation {
        val check=rule.verification
        val ownedAfter=row.optJSONObject("observedAfter")?.let {SettingBundle.parse(it)}
        var after:SettingBundle?=null
        var reason:String?=if(row.getString("state") in setOf("failed","conflict","unknown")) "ownerError" else null
        val unavailable=try { !backend.verificationAvailable(check,target) || (before!=null && check=="connected30" && !liveBefore.live) } catch(_:Exception) {true}
        var verified=false
        if(!unavailable && reason==null) {
            val end=clock.monotonic()+rule.timeoutMs
            val connectionSetting=before!=null && check in setOf("connected30","debugging20")
            var transitionEvidence=liveBefore.evidence
            var transitionComplete=false
            var connectionLost=false
            suspend fun sample():Boolean {
                after=if(before!=null) backend.snapshot(before.groupID,target) else null
                val settingsMatch=before==null || (after!=null && intended!=null && after!!.matches(intended))
                val health=check=="setting" || backend.verify(check,target)
                val live=backend.liveness(target)
                if(connectionSetting && liveBefore.live && (!live.live || live.lossRevision!=liveBefore.lossRevision || live.connectionOwnerID!=liveBefore.connectionOwnerID)) connectionLost=true
                val ready=backend.verificationTransitionComplete(row.getString("actionID"),row.getString("operationID"),target)
                if(ready && !transitionComplete) {transitionComplete=true;transitionEvidence=live.evidence}
                val fresh=!connectionSetting || !liveBefore.live || (transitionEvidence!=null && live.evidence!=null && live.evidence!=transitionEvidence)
                if(connectionLost && (ready || clock.monotonic()>=end)) reason="connectionLost"
                val connection=check!="debugging20" || !liveBefore.live || live.live
                return settingsMatch && health && connection && ready && fresh && !connectionLost
            }
            verified=try {withTimeoutOrNull(rule.timeoutMs) {
                while(true) {
                    val passed=sample()
                    if(reason=="connectionLost") return@withTimeoutOrNull false
                    if(passed && !connectionSetting || clock.monotonic()>=end) return@withTimeoutOrNull passed
                    clock.sleep(minOf(1000,end-clock.monotonic()))
                }
                @Suppress("UNREACHABLE_CODE") false
            } ?: (connectionSetting && sample())} catch(_:Exception) {reason="ownerError";false}
            if(!verified && reason==null) reason=when {
                liveBefore.live && runCatching {!backend.liveness(target).live}.getOrDefault(false) -> "connectionLost"
                check=="firstFrame15" -> "screenNotRecovered"
                else -> "timeout"
            }
        }
        if(before!=null && after==null) after=runCatching {backend.snapshot(before.groupID,target)}.getOrNull()
        after?.let {row.put("observedAfter",it.json())}
        row.put("verification",if(unavailable) "unavailable" else if(verified) "passed" else "timedOut")
        row.put("verificationReason",if(unavailable) "unavailable" else reason ?: JSONObject.NULL)
        store.recordChange(row)
        if(row.getString("state")!="unknown" && !unavailable && !verified && before!=null && ownedAfter!=null && !ownedAfter.matches(before)) {
            val restored=restoreInLane(row,before,ownedAfter,target,runID)
            row.put("restore",restored);store.recordChange(row)
        }
        val finalAfter=if(before!=null) runCatching {backend.snapshot(before.groupID,target)}.getOrNull() else null
        if(row.has("peerRunID")) row.put("peerObservedAfter",finalAfter?.json() ?: JSONObject.NULL)
        val observation=ownerObservation(row.getString("actionID"),target,obj("observedAfter" to finalAfter?.json(),"verification" to row.get("verification"),"verificationReason" to row.opt("verificationReason"),"restore" to row.optJSONObject("restore")),clock)
        row.put("observationIDs",JSONArray(listOf(observation.observationID)));store.recordChange(row)
        return observation
    }
    private suspend fun restoreInLane(original:JSONObject,before:SettingBundle,expected:SettingBundle,target:HelperTarget,runID:String?):JSONObject {
        val id=UUID.randomUUID().toString()
        val row=original.copy().put("operationID",id).put("mode","autoUndo").put("undoOf",original.getString("operationID"))
            .put("autoSlot",JSONObject.NULL).put("before",expected.json()).put("intendedAfter",before.json()).put("rollback",JSONObject.NULL)
            .put("acceptedAtUtcMs",clock.utc().toString()).put("startedAtUtcMs",clock.utc().toString()).put("state","applying")
            .put("observedAfter",JSONObject.NULL).put("completion",JSONObject.NULL).put("verification","notRequested").put("resultAtUtcMs",JSONObject.NULL).put("errorCode",JSONObject.NULL)
        independentUndoRecord(row)
        store.recordChange(row.copy().put("state","prepared").put("startedAtUtcMs",JSONObject.NULL))
        if(runID!=null) store.startRunRestore(runID,original.getString("operationID"),id,row) {Unit} else store.recordChange(row)
        try {
            val current=backend.snapshot(before.groupID,target)
            if(!current.matches(expected)) throw HelperFailure(HelperError.CONFLICT)
            val result=backend.restore(before,current,id,target,false)
            row.put("state",if(result.completion=="confirmed") "reverted" else "unknown").put("completion",result.completion).put("observedAfter",result.observedBundle?.json() ?: JSONObject.NULL)
        } catch(e:Exception) {row.put("state",if(ownerError(e)==HelperError.CONFLICT) "conflict" else "unknown").put("errorCode",ownerError(e).wireCode)}
        row.put("resultAtUtcMs",clock.utc().toString());store.recordChange(row)
        if(row.getString("state")=="reverted") {original.put("undoneBy",id);store.recordChange(original)}
        return loopReceipt(row).also {if(runID!=null) store.finishRunOperation(runID,id,it,unknown=row.getString("state")=="unknown");changed(it)}
    }
    suspend fun revert(id: String, expected: SettingBundle, automatic: Boolean = false, operationID: String = UUID.randomUUID().toString()): JSONObject {
        val epochs=store.localAuthority().epochs
        return lane.withLock {
        currentCoroutineContext().ensureActive()
        val original = store.change(id) ?: throw HelperFailure(HelperError.NOT_FOUND)
        if (original.isNull("before")) throw HelperFailure(HelperError.UNAVAILABLE)
        val before = SettingBundle.parse(original.getJSONObject("before")); val target = parseTarget(original.getJSONObject("target"))
        val current = backend.snapshot(before.groupID, target)
        if (!current.matches(expected) || !same(current.json(), original.get("observedAfter"))) throw HelperFailure(HelperError.CONFLICT)
        val operation = operationID
        val accepted=store.change(operation)
        accepted?.takeIf { it.getString("state") != "accepted" }?.let { require(it.getString("undoOf") == id); return@withLock receipt(it) }
        val row = original.copy().put("operationID", operation).put("mode", if (automatic) "autoUndo" else "undo").put("undoOf", id)
            .put("autoSlot", JSONObject.NULL).put("before", current.json()).put("intendedAfter", before.json()).put("rollback", JSONObject.NULL)
            .put("acceptedAtUtcMs", clock.utc().toString()).put("state", "prepared")
            .put("observedAfter", JSONObject.NULL).put("completion", JSONObject.NULL).put("verification", "notRequested").put("appliedAtUtcMs", JSONObject.NULL).put("resultAtUtcMs", JSONObject.NULL).put("errorCode", JSONObject.NULL)
        independentUndoRecord(row)
        accepted?.let { row.put("request", it.get("request")); row.put("wireRequest", it.opt("wireRequest") ?: JSONObject.NULL) }
        val caller=CoroutineScope(currentCoroutineContext());var started:Deferred<JSONObject>?=null
        suspend fun finishRestore():JSONObject {
        try {
            val result = backend.restore(before, current, operation, target, automatic)
            row.put("state", if (result.completion == "confirmed") "reverted" else "unknown").put("completion", result.completion).put("observedAfter", result.observedBundle?.json() ?: JSONObject.NULL)
        } catch (e: Exception) { row.put("state", if (ownerError(e) == HelperError.CONFLICT) "conflict" else "unknown").put("errorCode", ownerError(e).wireCode) }
        row.put("resultAtUtcMs", clock.utc().toString()); store.recordChange(row)
        if (row.getString("state") == "reverted") {
            original.put("undoneBy",operation);original.optJSONObject("rollback")?.put("state", if (automatic) "undone" else "cancelled");store.recordChange(original)
        }
        return receipt(row).also { changed(it) }
        }
        try {
            store.recordChange(row.put("startedAtUtcMs",JSONObject.NULL))
            currentCoroutineContext().ensureActive()
            row.put("state", "applying").put("startedAtUtcMs", clock.utc().toString())
            store.commitLocalMutation(if(automatic) null else epochs,false,row) {started=caller.async(NonCancellable,start=CoroutineStart.UNDISPATCHED) {finishRestore()}}
        } catch(e:Exception) {
            if(started==null) {
                if(accepted==null) withContext(NonCancellable) {failBeforeStart(operation,e)}
                throw e
            }
        }
        withContext(NonCancellable) {checkNotNull(started).await()}
    } }
    private fun independentUndoRecord(row:JSONObject) {
        listOf("peerRunID","peerTerminal","peerFinished","peerEpochs","peerObservedAfter","cancelRequested","receipt","restore","observationIDs","verificationReason").forEach(row::remove)
    }
    suspend fun recover() { if(recovered) return;lane.withLock {
        if (!recovered) {
            for (row in store.changes()) {
                if (row.getString("targetInstallationID") != store.installationID) continue
                if(row.has("peerRunID") && !row.optBoolean("peerFinished")) {
                    row.put("state",if(row.isNull("startedAtUtcMs")) "cancelledBeforeStart" else "unknown")
                        .put("completion",if(row.isNull("startedAtUtcMs")) "confirmed" else "unknown").put("verification","unavailable")
                        .put("verificationReason","appRestart").put("peerFinished",true).put("resultAtUtcMs",clock.utc().toString())
                    store.recordChange(row);continue
                }
                if (row.getString("state") in listOf("prepared", "applying", "accepted")) {
                    if (row.isNull("before")) row.put("state", if (row.getString("state") == "accepted") "failed" else "unknown")
                    else {
                        val before = SettingBundle.parse(row.getJSONObject("before")); val target = parseTarget(row.getJSONObject("target"))
                        val actual = runCatching { backend.snapshot(before.groupID, target) }.getOrNull()
                        row.put("state", if (same(actual?.json(), row.get("before"))) "failed" else if (same(actual?.json(), row.get("intendedAfter"))) (if (row.getString("mode") in setOf("undo", "autoUndo")) "reverted" else "applied") else "unknown")
                            .put("observedAfter", actual?.json() ?: JSONObject.NULL)
                    }
                    row.put("completion", if (row.getString("state") in setOf("applied", "reverted")) "confirmed" else "unknown").put("resultAtUtcMs", clock.utc().toString())
                    if (row.getString("state") == "failed") row.optJSONObject("rollback")?.put("state", "cancelled")
                    if (row.getString("state") == "applied") rules.action(row.getString("actionID")).stringOrNull("check")?.let {
                        row.put("verification", "pending"); verify(row.getString("operationID"), it, parseTarget(row.getJSONObject("target")))
                    }
                    store.recordChange(row)
                }
                arm(row)
            }
            recovered = true
        }
    }; reconcileWatches() }
    private val watches = java.util.concurrent.ConcurrentHashMap<String, kotlinx.coroutines.Job>()
    private fun arm(row: JSONObject) {
        val rollback = row.optJSONObject("rollback") ?: return
        if (rollback.optString("state") != "armed") return
        val remaining = remaining(row)
        val id = row.getString("operationID"); watches.remove(id)?.cancel()
        watches[id] = scope.launch { clock.sleep(if (remaining in 0..45000) remaining else 0); runCatching { evaluateRollback(row.getString("operationID")) } }
    }
    suspend fun evaluateRollback(id: String) {
        val row = store.change(id) ?: return; val rollback = row.optJSONObject("rollback") ?: return
        if (rollback.optString("state") != "armed" || remaining(row) in 1..45000) return
        val target = parseTarget(row.getJSONObject("target")); val live = backend.liveness(target)
        val state = when {
            live.binding != target.peerBinding || !live.intended -> "cancelled"
            live.live -> "recovered"
            !row.isNull("observedAfter") -> runCatching { if (revert(id, SettingBundle.parse(row.getJSONObject("observedAfter")), true).getString("state") == "reverted") "undone" else "conflict" }.getOrDefault("conflict")
            else -> "conflict"
        }
        val latest = store.change(id) ?: row
        if (latest.optJSONObject("rollback")?.optString("state") != "armed") return
        latest.getJSONObject("rollback").put("state", state); store.recordChange(latest); changed(receipt(latest))
    }
    private fun verify(id: String, check: String, target: HelperTarget) { scope.launch {
        val seconds = if (check.endsWith("30")) 30 else if (check.endsWith("20")) 20 else 15
        val end = clock.monotonic() + seconds * 1000; var passed = false
        do { if (backend.verify(check, target)) { passed = true; break }; clock.sleep(1000) } while (clock.monotonic() < end)
        store.change(id)?.let { row -> row.put("verification", if (passed) "passed" else "timedOut"); store.recordChange(row); changed(receipt(row)) }
    } }
    private fun ownerError(error: Exception): HelperError = (error as? HelperFailure)?.code ?: when (error) {
        is IllegalStateException -> if (error.message == "conflict") HelperError.CONFLICT else HelperError.UNAVAILABLE
        else -> HelperError.UNAVAILABLE
    }
    fun receipt(row: JSONObject) = obj("operationID" to row.get("operationID"), "state" to row.get("state"), "completion" to row.get("completion"),
        "verification" to row.get("verification"), "actionID" to row.get("actionID"), "observedAfter" to row.get("observedAfter"),
        "undoAvailable" to (row.isNull("undoneBy") && !row.isNull("before") && !row.isNull("observedAfter") && row.getString("state") in listOf("applied", "unknown")),
        "rollbackState" to row.optJSONObject("rollback")?.opt("state"), "resultAtUtcMs" to row.opt("resultAtUtcMs"), "errorCode" to row.get("errorCode"))
    private fun loopReceipt(row:JSONObject)=receipt(row).apply {
        put("verification",when(row.getString("verification")) {"unavailable"->"notVerified";"timedOut"->"failed";else->row.getString("verification")})
        if(row.has("observationIDs")) put("observationIDs",row.get("observationIDs"))
        if(row.has("verificationReason")) put("verificationReason",row.get("verificationReason"))
        if(row.has("restore")) put("restore",row.get("restore"))
    }
    companion object {
        fun ownerObservation(id:String,target:HelperTarget,facts:JSONObject,clock:HelperClock)=HelperProbeObservation(UUID.randomUUID().toString(),"owner.$id",HelperProbeTarget(target.device,target.installation),"local",listOf("owner"),clock.utc(),mapOf("facts" to HelperProbeField.read(canonical(facts))))
        fun targetJSON(t: HelperTarget) = obj("installation" to t.installation, "device" to t.device, "peerBinding" to t.peerBinding, "subject" to t.subject)
        fun parseTarget(o: JSONObject) = HelperTarget(o.getString("installation"), o.getString("device"), o.getString("peerBinding"), o.stringOrNull("subject"))
        fun proposalJSON(p: HelperProposal) = obj("id" to p.id, "answerID" to p.answerID, "conversationID" to p.conversationID, "reason" to p.reason,
            "change" to obj("actionID" to p.change.actionID, "value" to p.change.value, "target" to targetJSON(p.change.target)), "expected" to p.expected?.json(), "evidenceValid" to p.evidenceValid)
    }
}
