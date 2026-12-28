package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext

internal class HelperRunContext(val runID:String):AbstractCoroutineContextElement(Key) {
    companion object Key:CoroutineContext.Key<HelperRunContext>
}

internal data class HelperExecutionIdentity(val bootID:String,val pid:Long?=null,val pgid:Long?=null,val sid:Long?=null,
    val processStartedAt:String?=null,val watcher:HelperExecutionIdentity?=null) {
    fun json():JSONObject=obj("bootID" to bootID).apply {
        pid?.let {put("pid",it)};pgid?.let {put("pgid",it)};sid?.let {put("sid",it)}
        processStartedAt?.let {put("processStartedAt",it)};watcher?.let {put("watcher",it.json())}
    }
    companion object {
        fun parse(v:JSONObject,watcherAllowed:Boolean=true):HelperExecutionIdentity {
            runFields(v,setOf("bootID"),setOf("pid","pgid","sid","processStartedAt")+if(watcherAllowed) setOf("watcher") else emptySet())
            return HelperExecutionIdentity(v.runString("bootID"),v.runOptionalLong("pid"),v.runOptionalLong("pgid"),v.runOptionalLong("sid"),
                if(v.has("processStartedAt")) v.runString("processStartedAt") else null,if(v.has("watcher")) parse(v.getJSONObject("watcher"),false) else null)
                .also {require(listOfNotNull(it.pid,it.pgid,it.sid).all {pid->pid>0})}
        }
    }
}

internal fun shellExitState(exitCode:Long?,observedSignal:Long?):String = when {
    observedSignal!=null -> "failed"
    exitCode==null -> "unknown"
    exitCode==0L -> "applied"
    else -> "failed"
}

internal fun JSONObject.receiptState():String {
    val state=optString("state")
    if(state!="applied" || optString("kind")!="shell") return state
    val result=optJSONObject("result")
    return shellExitState(result?.longOrNull("exitCode"),result?.longOrNull("observedSignal"))
}

internal data class HelperRunOperation(val operationID:String,val kind:String,val state:String="ready",val authorizationUse:AuthorizationUse?=null,
    val preparedAtUtcMs:Long,val startedAtUtcMs:Long?=null,val finishedAtUtcMs:Long?=null,val executionIdentity:HelperExecutionIdentity?=null,
    val receipt:JSONObject?=null,val terminationReason:String?=null,val receiptRevision:Long?=null,
    val requestAllowance:Long=1,val requestAttempts:Long?=null) {
    val reserved get()=state=="ready"
    val used get()=startedAtUtcMs!=null
    fun json()=obj("operationID" to operationID,"kind" to kind,"state" to state,"preparedAtUtcMs" to preparedAtUtcMs,"receipt" to receipt).apply {
        authorizationUse?.let {put("authorizationUse",it.json())};startedAtUtcMs?.let {put("startedAtUtcMs",it)}
        finishedAtUtcMs?.let {put("finishedAtUtcMs",it)};executionIdentity?.let {put("executionIdentity",it.json())};terminationReason?.let {put("terminationReason",it)};receiptRevision?.let {put("receiptRevision",it)}
        if(requestAllowance!=1L) put("requestAllowance",requestAllowance)
        requestAttempts?.let {put("requestAttempts",it)}
    }
    fun terminal(state:String,reason:String,now:Long,receipt:JSONObject?=null)=copy(state=state,finishedAtUtcMs=now,terminationReason=reason,
        receipt=receipt?.copy() ?: obj("operationID" to operationID,"state" to state,"terminationReason" to reason))
    companion object {
        fun parse(v:JSONObject):HelperRunOperation {
            runFields(v,setOf("operationID","kind","state","preparedAtUtcMs","receipt"),setOf("authorizationUse","startedAtUtcMs","finishedAtUtcMs","executionIdentity","terminationReason","receiptRevision","requestAllowance","requestAttempts"))
            val result=HelperRunOperation(v.runString("operationID"),v.runString("kind"),v.runString("state"),if(v.has("authorizationUse")) AuthorizationUse.parse(v.getJSONObject("authorizationUse")) else null,
                v.runLong("preparedAtUtcMs"),v.runOptionalLong("startedAtUtcMs"),v.runOptionalLong("finishedAtUtcMs"),if(v.has("executionIdentity")) HelperExecutionIdentity.parse(v.getJSONObject("executionIdentity")) else null,
                if(v.isNull("receipt")) null else v.getJSONObject("receipt").copy(),if(v.has("terminationReason")) v.runString("terminationReason") else null,v.runOptionalLong("receiptRevision"),
                v.runOptionalLong("requestAllowance") ?: 1,v.runOptionalLong("requestAttempts"))
            require(result.kind in setOf("request","mutation","restore","shell") && result.state in setOf("ready","started","finished","cancelledBeforeStart","unknown","expired","denied"))
            require((result.state in setOf("ready","started"))==(result.receipt==null))
            require(result.state!="started" || result.startedAtUtcMs!=null)
            require(result.state!="ready" || result.startedAtUtcMs==null)
            require(result.state!="unknown" || result.startedAtUtcMs!=null)
            require(result.state !in setOf("cancelledBeforeStart","expired","denied") || result.startedAtUtcMs==null)
            require((result.state in setOf("ready","started"))==(result.finishedAtUtcMs==null))
            require(result.receipt==null || result.receipt.optString("operationID")==result.operationID)
            require(result.requestAllowance in 1..24 && (result.requestAttempts==null || result.requestAttempts in 0..result.requestAllowance))
            require(result.kind=="request" || (result.requestAllowance==1L && result.requestAttempts==null))
            return result
        }
    }
}

internal data class HelperRunAllowanceStatus(val runID:String,val questionID:String,val kind:String,val used:Long,val reserved:Long,
    val allowance:Long,val increment:Long) {val needsMore get()=used+reserved>=allowance}

internal enum class HelperRunStepState(val wire:String) {
    WAITING_APPROVAL("waitingApproval"), WAITING_ALLOWANCE("waitingAllowance"), REFUSED("refused"), EXPIRED("expired"),
    PREPARED("prepared"), CANCELLED_BEFORE_START("cancelledBeforeStart"), RUNNING("running"), TIMED_OUT("timedOut"),
    CLEANING("cleaning"), FINISHED("finished"), UNKNOWN("unknown"), FAILED("failed")
}
internal data class HelperRunStep(
    val id:String,val kind:String,val state:HelperRunStepState,val label:String?=null,val classification:String?=null,
    val approvedBy:String?=null,val explanation:HelperJudgeExplanation?=null,val receipt:JSONObject?=null,
    val undoAvailable:Boolean=false,val preparedAtUtcMs:Long?=null,val startedAtUtcMs:Long?=null,val finishedAtUtcMs:Long?=null
) {
    companion object {
        fun operation(value:HelperRunOperation,replacement:JSONObject?=null,closing:Boolean=false):HelperRunStep {
            val receipt=replacement ?: value.receipt
            val state=if(closing && value.kind=="shell" && value.state=="started") HelperRunStepState.UNKNOWN else project(value,receipt)
            return HelperRunStep(value.operationID,value.kind,state,receipt?.stringOrNull("label"),
                receipt?.stringOrNull("classification"),receipt?.stringOrNull("approvedBy"),receipt?.optJSONObject("explanation")?.let(::explanation),
                receipt?.copy(),receipt?.optBoolean("undoAvailable")==true,value.preparedAtUtcMs,value.startedAtUtcMs,value.finishedAtUtcMs)
        }
        private fun project(value:HelperRunOperation,receipt:JSONObject?):HelperRunStepState {
            if(receipt?.optString("state")=="cleaning") return HelperRunStepState.CLEANING
            if(value.kind=="shell") {
                val result=receipt?.optJSONObject("result")
                if(result?.optBoolean("timedOut")==true || result?.optString("state")=="timedOut") return HelperRunStepState.TIMED_OUT
                when(result?.optString("state")) {
                    "cancelledBeforeStart"->return HelperRunStepState.CANCELLED_BEFORE_START
                    "refused"->return HelperRunStepState.REFUSED
                    "expired"->return HelperRunStepState.EXPIRED
                    "unknown"->return HelperRunStepState.UNKNOWN
                }
            }
            if(value.state=="unknown") {
                if(value.kind!="mutation" && value.kind!="restore") return HelperRunStepState.UNKNOWN
                if(receipt==null || receipt.optString("completion")!="confirmed" || receipt.optString("verification")=="pending") return HelperRunStepState.UNKNOWN
                if(receipt.optJSONArray("restore")?.values()?.any {it is JSONObject && (it.optString("state")=="unknown" || it.optString("completion")=="unknown")}==true) return HelperRunStepState.UNKNOWN
            }
            return when(value.state) {
                "ready"->HelperRunStepState.PREPARED
                "started"->when {
                    value.kind!="mutation" && value.kind!="restore"->HelperRunStepState.RUNNING
                    receipt?.optString("state")=="unknown"->HelperRunStepState.UNKNOWN
                    receipt?.optString("state")=="failed"->HelperRunStepState.FAILED
                    else->HelperRunStepState.RUNNING
                }
                "cancelledBeforeStart"->HelperRunStepState.CANCELLED_BEFORE_START
                "expired"->HelperRunStepState.EXPIRED
                "denied"->HelperRunStepState.REFUSED
                else->when(receipt?.receiptState()) {
                    "unknown"->HelperRunStepState.UNKNOWN
                    "cancelledBeforeStart"->HelperRunStepState.CANCELLED_BEFORE_START
                    "denied","refused","refusedBeforeStart","needsUser"->HelperRunStepState.REFUSED
                    "expired"->HelperRunStepState.EXPIRED
                    "failed","conflict"->HelperRunStepState.FAILED
                    "noOp"->if(receipt?.optString("completion")=="partial") HelperRunStepState.FAILED else HelperRunStepState.FINISHED
                    else->HelperRunStepState.FINISHED
                }
            }
        }
        private fun explanation(value:JSONObject)=runCatching {
            HelperJudgeExplanation(value.getString("what"),value.getString("reads"),value.getString("changes"),
                value.getString("undo"),value.getString("connects"),HelperJudgeRisk.entries.first {it.wire==value.getString("risk")},value.getString("why"))
        }.getOrNull()
        fun undoableOperationIDs(steps:List<HelperRunStep>)=steps.asReversed()
            .filter {it.kind=="mutation" && it.undoAvailable}.map {it.id}
    }
}

internal data class HelperRunRecord(val runID:String,val questionID:String,val executionInstallationID:String,val state:String="running",val bootID:String,
    val requestAttemptsUsed:Long=0,val requestAttemptsReserved:Long=0,
    val mutationSlotsUsed:Long=0,val mutationSlotsReserved:Long=0,val shellSlotsUsed:Long=0,val shellSlotsReserved:Long=0,
    val authorityEpoch:Long,val stopEpoch:Long,val credentialEpoch:Long,val peerBinding:String,val progressRevision:Long=0,
    val observationIDs:List<String> = emptyList(),val receiptIDs:List<String> = emptyList(),val endReason:String?=null,val closedAtUtcMs:Long?=null,
    val toolCallsUsed:Long=0,val pathSwitches:List<JSONObject> = emptyList(),val operations:List<HelperRunOperation> = emptyList(),val authorizationReceipts:List<AuthorizationUse> = emptyList(),
    val effectiveMode:HelperEffectiveMode=HelperEffectiveMode.SUGGEST_ONLY,val lastObservationRevision:Long=0,
    val requestAllowance:Long=16,val mutationAllowance:Long=3,val shellAllowance:Long=6) {
    val epochs get()=HelperEpochs(authorityEpoch,stopEpoch,credentialEpoch)
    val open get()=state in setOf("running","waitingApproval","waitingAllowance","waitingLonger")
    fun count(kind:String)=when(kind) {"request"->requestAttemptsUsed+requestAttemptsReserved;"mutation"->mutationSlotsUsed+mutationSlotsReserved;"shell"->shellSlotsUsed+shellSlotsReserved;else->0}
    fun allowance(kind:String)=when(kind) {"request"->requestAllowance;"mutation"->mutationAllowance;"shell"->shellAllowance;else->0}
    fun extended(kind:String,amount:Long):HelperRunRecord {
        require(amount>0)
        return when(kind) {
            "request"->copy(requestAllowance=Math.addExact(requestAllowance,amount))
            "mutation"->copy(mutationAllowance=Math.addExact(mutationAllowance,amount))
            "shell"->copy(shellAllowance=Math.addExact(shellAllowance,amount))
            else->throw IllegalArgumentException("kind")
        }
    }
    fun json()=obj("schemaVersion" to 2,"runID" to runID,"questionID" to questionID,"executionInstallationID" to executionInstallationID,"state" to state,"bootID" to bootID,
        "requestAttemptsUsed" to requestAttemptsUsed,"requestAttemptsReserved" to requestAttemptsReserved,
        "mutationSlotsUsed" to mutationSlotsUsed,"mutationSlotsReserved" to mutationSlotsReserved,"shellSlotsUsed" to shellSlotsUsed,"shellSlotsReserved" to shellSlotsReserved,
        "authorityEpoch" to authorityEpoch,"stopEpoch" to stopEpoch,"credentialEpoch" to credentialEpoch,"peerBinding" to peerBinding,"progressRevision" to progressRevision,
        "observationIDs" to JSONArray(observationIDs),"receiptIDs" to JSONArray(receiptIDs),"toolCallsUsed" to toolCallsUsed,"pathSwitches" to JSONArray(pathSwitches),
        "operations" to JSONArray(operations.map {it.json()}),"authorizationReceipts" to JSONArray(authorizationReceipts.map {it.json()}),"effectiveMode" to effectiveMode.wire,"lastObservationRevision" to lastObservationRevision,
        "requestAllowance" to requestAllowance,"mutationAllowance" to mutationAllowance,"shellAllowance" to shellAllowance).apply {endReason?.let {put("endReason",it)};closedAtUtcMs?.let {put("closedAtUtcMs",it)}}
    val fullAuthority get()=effectiveMode==HelperEffectiveMode.FULL_AUTHORITY
    fun changeBlockReason():String? {
        val changes=operations.filter {it.kind in setOf("mutation","restore")}
        if(changes.any {it.state=="unknown" || it.receipt?.optString("state")=="unknown" || it.receipt?.optString("completion")=="unknown"}) return "unknownOutcome"
        if(changes.any {it.receipt==null || it.receipt.optString("state") in setOf("accepted","prepared","applying")}) return "awaitingReceipt"
        if(changes.any {it.state=="finished" && (it.receiptRevision==null || lastObservationRevision<=it.receiptRevision)}) return "awaitingObservation"
        return null
    }
    fun detached()=parse(json())
    fun replacing(operations:List<HelperRunOperation>)=copy(operations=operations,
        requestAttemptsUsed=if(endReason=="unreadable") requestAttemptsUsed else operations.filter {it.kind=="request" && it.used}.sumOf {it.requestAttempts ?: it.requestAllowance},requestAttemptsReserved=operations.filter {it.kind=="request" && it.reserved}.sumOf {it.requestAllowance},
        mutationSlotsUsed=if(endReason=="unreadable") mutationSlotsUsed else operations.count {it.kind=="mutation" && it.used}.toLong(),mutationSlotsReserved=operations.count {it.kind=="mutation" && it.reserved}.toLong(),
        shellSlotsUsed=if(endReason=="unreadable") shellSlotsUsed else operations.count {it.kind=="shell" && it.used}.toLong(),shellSlotsReserved=operations.count {it.kind=="shell" && it.reserved}.toLong(),
        receiptIDs=operations.filter {it.receipt!=null}.map {it.operationID},progressRevision=progressRevision+1)
    fun closing(reason:String,now:Long,restarting:Boolean=false):HelperRunRecord {
        if(state=="closed") return this
        val next=replacing(operations.map {when {
            it.state=="ready"->it.terminal("cancelledBeforeStart",reason,now)
            restarting && it.state=="started"->it.terminal("unknown",reason,now)
            else->it
        }})
        val terminal=next.operations.none {it.state=="started"}
        return next.copy(state=if(terminal) "closed" else "closing",endReason=reason,closedAtUtcMs=if(terminal) now else null)
    }
    companion object {
        private val required=setOf("schemaVersion","runID","questionID","executionInstallationID","state","bootID","requestAttemptsUsed","requestAttemptsReserved",
            "mutationSlotsUsed","mutationSlotsReserved","shellSlotsUsed","shellSlotsReserved","authorityEpoch","stopEpoch","credentialEpoch","peerBinding","progressRevision","observationIDs","receiptIDs","toolCallsUsed","pathSwitches","operations","authorizationReceipts")
        fun readRows(rows:List<Any>,now:Long,uuid:()->String,closedOnly:Boolean=false):List<HelperRunRecord> {
            val runs=mutableListOf<HelperRunRecord>()
            for(raw in rows) {
                var run=runCatching {parse(raw as JSONObject).also {require(!closedOnly || it.state=="closed")}}
                    .getOrElse {unreadable(raw,now,uuid)}
                val duplicate=runs.indexOfFirst {it.runID==run.runID}
                if(duplicate>=0) {
                    runs[duplicate]=unreadable(rows[duplicate],now,uuid).copy(runID=run.runID)
                    var fresh=uuid();while(runs.any {it.runID==fresh}) fresh=java.util.UUID.randomUUID().toString()
                    run=unreadable(raw,now,uuid).copy(runID=fresh)
                }
                runs+=run
            }
            return runs
        }
        fun parse(v:JSONObject):HelperRunRecord {
            val version=v.runLong("schemaVersion");require(version in 1..2)
            val allowances=setOf("requestAllowance","mutationAllowance","shellAllowance")
            runFields(v,required+(if(version==2L) allowances else emptySet()),setOf("endReason","closedAtUtcMs","effectiveMode","lastObservationRevision","deadlineUtcMs","monotonicDeadlineMs"))
            fun strings(key:String)=v.getJSONArray(key).values().map {require(it is String && it.isNotEmpty());it as String}.also {require(it.distinct().size==it.size)}
            val operations=v.getJSONArray("operations").values().map {HelperRunOperation.parse(it as JSONObject)}
            require(operations.map {it.operationID}.distinct().size==operations.size)
            val switches=v.getJSONArray("pathSwitches").values().map {
                val row=it as JSONObject;runFields(row,setOf("from","to","reason","atUtcMs"));row.runString("from");row.runString("to");row.runString("reason");row.runLong("atUtcMs");row.copy()
            }
            val result=HelperRunRecord(v.runString("runID"),v.runString("questionID"),v.runString("executionInstallationID"),v.runString("state"),v.runString("bootID"),
                v.runLong("requestAttemptsUsed"),v.runLong("requestAttemptsReserved"),v.runLong("mutationSlotsUsed"),v.runLong("mutationSlotsReserved"),
                v.runLong("shellSlotsUsed"),v.runLong("shellSlotsReserved"),v.runLong("authorityEpoch"),v.runLong("stopEpoch"),v.runLong("credentialEpoch"),v.runString("peerBinding",true),v.runLong("progressRevision"),
                strings("observationIDs"),strings("receiptIDs"),if(v.has("endReason")) v.runString("endReason") else null,v.runOptionalLong("closedAtUtcMs"),v.runLong("toolCallsUsed"),switches,operations,
                v.getJSONArray("authorizationReceipts").values().map {AuthorizationUse.parse(it as JSONObject)},
                if(v.has("effectiveMode")) HelperEffectiveMode.values().first {it.wire==v.runString("effectiveMode")} else HelperEffectiveMode.SUGGEST_ONLY,
                v.runOptionalLong("lastObservationRevision") ?: 0,
                v.runOptionalLong("requestAllowance") ?: 16,v.runOptionalLong("mutationAllowance") ?: 3,v.runOptionalLong("shellAllowance") ?: 6)
            require(result.state in setOf("running","waitingApproval","waitingAllowance","waitingLonger","closing","closed"))
            require(result.state!="closed" || (result.endReason!=null && result.closedAtUtcMs!=null && operations.none {it.state in setOf("ready","started")}))
            if(result.endReason=="unreadable") require(result.state=="closed" && operations.isEmpty() && result.receiptIDs.isEmpty() && result.authorizationReceipts.isEmpty() && result.observationIDs.isEmpty() &&
                result.requestAttemptsReserved==0L && result.mutationSlotsReserved==0L && result.shellSlotsReserved==0L)
            val counted=result.replacing(operations)
            require(result.endReason=="unreadable" || listOf(result.requestAttemptsUsed,result.requestAttemptsReserved,result.mutationSlotsUsed,result.mutationSlotsReserved,result.shellSlotsUsed,result.shellSlotsReserved)==
                listOf(counted.requestAttemptsUsed,counted.requestAttemptsReserved,counted.mutationSlotsUsed,counted.mutationSlotsReserved,counted.shellSlotsUsed,counted.shellSlotsReserved))
            require(result.receiptIDs==counted.receiptIDs)
            require(result.authorizationReceipts.map {it.authorizationID}.distinct().size==result.authorizationReceipts.size)
            require(result.endReason=="unreadable" || (result.requestAllowance>=result.count("request") && result.mutationAllowance>=result.count("mutation") && result.shellAllowance>=result.count("shell")))
            return result
        }
        fun unreadable(v:Any,now:Long,uuid:()->String):HelperRunRecord {
            val raw=v as? JSONObject
            fun identifier(name:String)=raw?.opt(name)?.let {it as? String}?.takeIf {it.isNotEmpty()} ?: uuid()
            fun number(name:String)=(raw?.opt(name)?.takeIf {it is Int || it is Long} as? Number)?.toLong()?.takeIf {it>=0} ?: 0
            fun used(kind:String):Long {val used=number(kind+"Used");val reserved=number(kind+"Reserved");return if(used<=Long.MAX_VALUE-reserved) used+reserved else Long.MAX_VALUE}
            return HelperRunRecord(identifier("runID"),identifier("questionID"),identifier("executionInstallationID"),"closed",(raw?.opt("bootID") as? String)?.takeIf {it.isNotEmpty()} ?: "unknown",
                requestAttemptsUsed=used("requestAttempts"),mutationSlotsUsed=used("mutationSlots"),shellSlotsUsed=used("shellSlots"),
                authorityEpoch=number("authorityEpoch"),stopEpoch=number("stopEpoch"),credentialEpoch=number("credentialEpoch"),peerBinding=raw?.opt("peerBinding") as? String ?: "",progressRevision=number("progressRevision"),endReason="unreadable",closedAtUtcMs=now,toolCallsUsed=number("toolCallsUsed"))
        }
    }
}

internal data class HelperRunHistory(val runs:List<HelperRunRecord> = emptyList()) {
    fun json()=obj("schemaVersion" to 1,"runs" to JSONArray(runs.map {it.json()}))
    companion object {
        const val FILE_NAME="run-history.json"
        fun read(bytes:ByteArray?,now:Long,uuid:()->String):HelperRunHistory {
            if(bytes==null) return HelperRunHistory()
            val value=JSONObject(String(bytes,Charsets.UTF_8));runFields(value,setOf("schemaVersion","runs"))
            require(value.runLong("schemaVersion")==1L)
            return HelperRunHistory(HelperRunRecord.readRows(value.getJSONArray("runs").values(),now,uuid,closedOnly=true))
        }
    }
}

private fun runFields(v:JSONObject,required:Set<String>,optional:Set<String> = emptySet()) {require(v.keySet().containsAll(required) && (v.keySet()-required-optional).isEmpty())}
private fun JSONObject.runLong(key:String):Long {val value=get(key);require(value is Int || value is Long);return (value as Number).toLong().also {require(it>=0)}}
private fun JSONObject.runOptionalLong(key:String)=if(has(key)) runLong(key) else null
private fun JSONObject.runString(key:String,empty:Boolean=false)=get(key).also {require(it is String && (empty || it.isNotEmpty()))} as String
