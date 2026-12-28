package local.androidrelay.companion.helper

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.UUID

internal interface HelperFileIO {
    fun read(name: String): ByteArray?
    fun append(name: String, bytes: ByteArray)
    fun replace(name: String, bytes: ByteArray)
    fun truncate(name: String, length: Int)
    fun remove(name: String)
    fun names(directory: String): List<String>
    fun modifiedAt(name: String): Long? = null
    fun move(name: String, destination: String)
}
internal class HelperDisk(private val root: File) : HelperFileIO {
    init { check(root.isDirectory || root.mkdirs()) }
    override fun read(name: String) = File(root, name).takeIf { it.isFile }?.readBytes()
    override fun append(name: String, bytes: ByteArray) { FileOutputStream(File(root, name), true).use { it.write(bytes); it.fd.sync() } }
    override fun replace(name: String, bytes: ByteArray) {
        val file = File(root, name); check(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs())
        val temporary = File(file.parentFile, file.name + ".tmp")
        FileOutputStream(temporary).use { it.write(bytes); it.fd.sync() }
        check(temporary.renameTo(file))
    }
    override fun truncate(name: String, length: Int) { RandomAccessFile(File(root, name), "rw").use { it.setLength(length.toLong()); it.fd.sync() } }
    override fun names(directory: String) = File(root, directory).list()?.sorted() ?: emptyList()
    override fun modifiedAt(name: String) = File(root, name).lastModified().takeIf { it > 0 }
    override fun remove(name: String) { val f = File(root, name); check(!f.exists() || f.delete()) }
    override fun move(name: String, destination: String) {
        val target=File(root,destination);check(!target.exists() && File(root,name).renameTo(target))
    }
}
internal data class HelperAttemptPlan(val question: HelperQuestion, val model: HelperModel, val input: Long, val shared: Boolean, val outputCeiling: Long = 12000, val largerThan: Long? = null, val askedBy:String?=null,val webSearchEnabled:Boolean=false)
internal data class HelperReservation(val id: String, val event: JSONObject) { val output get() = event.getLong("maxOutputTokens") }
internal data class HelperDefaultModelSelection(val model:String,val effort:String,val account:HelperBilling?)
internal class HelperStore(private val files: HelperFileIO, private val rules: HelperRules, private val clock: HelperClock = HelperClock(), private val uuid: () -> String = { UUID.randomUUID().toString() }) {
    private val lock = Mutex()
    private val ledger = linkedMapOf<String, JSONObject>()
    private val journal = linkedMapOf<String, JSONObject>()
    private val peerCancellations=linkedMapOf<String,JSONObject>()
    private data class PeerAdmission(val request:JSONObject,val deadlineMs:Long)
    private val peerAdmissions=java.util.concurrent.ConcurrentHashMap<String,PeerAdmission>()
    private var highWater = 0L
    private var failed = false
    private var settings: JSONObject
    private var approvalState=HelperApprovalState()
    private var runHistory=HelperRunHistory()
    private val runLimits=rules.authority.limits
    private val runEvidence=mutableMapOf<String,HelperProbeEvidenceStore>()
    private val authorityPolicyHash=rules.authorityPolicyHash
    private val shellPolicyHash=rules.shellPolicyHash
    private var resetNoticePending=false
    val installationID: String
    init {
        val existing = files.read("settings.json")?.let { JSONObject(String(it)) }
        installationID = existing?.getString("installationID") ?: uuid()
        fun field(value: Any) = obj("stamp" to obj("counter" to "0", "writer" to installationID), "value" to value, "editedAtUtcMs" to clock.utc().toString())
        settings = existing ?: obj("version" to 1, "installationID" to installationID, "shared" to obj(
            "monthlyLimit" to field("100000000000"), "perQuestionCap" to field("1000000000"), "applyMode" to field("suggestOnly"),
            "defaultModelEffort" to field(obj("model" to "gpt-6.1-sol", "effort" to "medium")), "logWindow" to field("30m"),"credentialOrder" to field("plan"),"webSearchEnabled" to field(true)), "exchanges" to JSONObject())
        val migrating=!settings.getJSONObject("shared").has("credentialOrder") || !settings.getJSONObject("shared").has("webSearchEnabled")
        if (!settings.getJSONObject("shared").has("credentialOrder")) settings.getJSONObject("shared").put("credentialOrder",field("plan"))
        if (!settings.getJSONObject("shared").has("webSearchEnabled")) settings.getJSONObject("shared").put("webSearchEnabled",field(true))
        if (existing == null || migrating) files.replace("settings.json", canonical(settings).toByteArray())
        highWater = settings.stringOrNull("issuedHighWater")?.toLong() ?: 0L
        val sequences = HashMap<String, String>()
        for (raw in lines("ledger.jsonl")) {
            val (row, other) = normalizedLedger(raw)
            val event = row.getJSONObject("event"); val id = event.getString("id")
            if (ledger[id]?.let { !sameLedger(it, row) } == true) throw HelperFailure(HelperError.CORRUPT_STORE)
            if (sequences.put("${event.getString("issuer")}:${row.uint("sequence")}", id) !in setOf(null, id)) throw HelperFailure(HelperError.CORRUPT_STORE)
            if (other != null) {
                validatePair(event, other.getJSONObject("event"))
                ledger[other.getJSONObject("event").getString("id")] = other
            }
            ledger[id] = row
            if (event.getString("issuer") == installationID) highWater = maxOf(highWater, row.uint("sequence"))
        }
        for (row in lines("journal.jsonl")) {
            validateChange(row, journal[row.optString("operationID")])
            journal[row.getString("operationID")] = row
        }
        for(row in lines("peer-cancellations.jsonl")) {
            HelperWire.closed(row,"operationID","runID","actionID","sender","peerBinding","cancelledAtUtcMs")
            listOf("operationID","runID","sender").forEach {HelperWire.uuid(row.get(it))};HelperWire.bounded(row.get("actionID"));row.uint("cancelledAtUtcMs")
            peerCancellations[row.getString("operationID")]=row
        }
        validateSettings(settings.getJSONObject("shared"))
        var authorityBytes:ByteArray?=null
        try {authorityBytes=files.read(HelperApprovalState.FILE_NAME);approvalState=HelperApprovalState.read(authorityBytes,clock.utc(),uuid)}
        catch (_:Exception) {
            try {
                files.move(HelperApprovalState.FILE_NAME,"local-authority.unreadable-${clock.utc()}.json")
                approvalState=HelperApprovalState()
                authorityBytes=canonical(approvalState.json()).toByteArray(Charsets.UTF_8)
                files.replace(HelperApprovalState.FILE_NAME,authorityBytes)
                resetNoticePending=true
            } catch (_:Exception) {throw HelperFailure(HelperError.STORE_ERROR)}
        }
        val historyBytes=try {files.read(HelperRunHistory.FILE_NAME)} catch (_:Exception) {throw HelperFailure(HelperError.STORE_ERROR)}
        runHistory=try {HelperRunHistory.read(historyBytes,clock.utc(),uuid)} catch (_:Exception) {throw HelperFailure(HelperError.STORE_ERROR)}
        val archivedIDs=runHistory.runs.map {it.runID}.toSet()
        val recovered=approvalState.copy(uses=approvalState.uses.map {if(it.state=="pending") it.copy(state="expired") else it},
            runs=approvalState.runs.filter {it.runID !in archivedIDs}.map {if(it.state!="closed") it.closing("appRestart",clock.utc(),restarting=true) else it})
        saveAuthority(recovered,authorityBytes ?: canonical(HelperApprovalState().json()).toByteArray(Charsets.UTF_8),
            historyBytes ?: canonical(HelperRunHistory().json()).toByteArray(Charsets.UTF_8))
    }
    private suspend fun <T> tx(block: () -> T): T = lock.withLock { withContext(Dispatchers.IO) { block() } }
    private fun lines(name: String): List<JSONObject> {
        val bytes = files.read(name) ?: return emptyList()
        val end = bytes.indexOfLast { it == 10.toByte() } + 1
        val rows = try { if (end == 0) emptyList() else String(bytes, 0, end, Charsets.UTF_8).dropLast(1).split('\n').map(::JSONObject) }
            catch (_: Exception) { throw HelperFailure(HelperError.CORRUPT_STORE) }
        if (end < bytes.size) files.truncate(name, end)
        return rows
    }
    private fun recover() {
        if (!failed) return
        rewrite(ledger.values.sortedBy { it.uint("sequence") }, "ledger.jsonl")
        rewrite(journal.values.toList(), "journal.jsonl")
        rewrite(peerCancellations.values.toList(), "peer-cancellations.jsonl")
        failed = false
    }
    private fun append(row: JSONObject, file: String) {
        recover()
        try { files.append(file, (canonical(row) + "\n").toByteArray()) }
        catch (_: Exception) { failed = true; throw HelperFailure(HelperError.STORE_ERROR) }
    }
    private fun saveSettings(value: JSONObject) {
        recover()
        try { files.replace("settings.json", canonical(value).toByteArray()); settings = value }
        catch (_: Exception) { failed = true; throw HelperFailure(HelperError.STORE_ERROR) }
    }
    private fun saveAuthority(value:HelperApprovalState,originalAuthorityBytes:ByteArray?=null,originalHistoryBytes:ByteArray?=null) {
        recover()
        val normalized=normalizeRuns(value)
        val closed=normalized.runs.filter {it.state=="closed"}
        val nextHistory=if(closed.isNotEmpty() || originalHistoryBytes!=null) HelperRunHistory((runHistory.runs+closed).distinctBy {it.runID}
            .sortedWith(compareByDescending<HelperRunRecord> {it.closedAtUtcMs ?: 0}.thenByDescending {it.runID}).take(runLimits.closedRuns.toInt())) else runHistory
        val archived=(runHistory.runs+closed).flatMap {it.authorizationReceipts.map {use->use.authorizationID}}.toSet()
        val next=normalized.copy(runs=normalized.runs.filter {it.state!="closed"},uses=normalized.uses.filter {it.authorizationID !in archived})
        try {
            if(nextHistory!==runHistory) {
                val bytes=canonical(nextHistory.json()).toByteArray(Charsets.UTF_8)
                val previous=originalHistoryBytes ?: canonical(runHistory.json()).toByteArray(Charsets.UTF_8)
                if(!bytes.contentEquals(previous)) files.replace(HelperRunHistory.FILE_NAME,bytes)
            }
            val bytes=canonical(next.json()).toByteArray(Charsets.UTF_8)
            if(originalAuthorityBytes==null || !bytes.contentEquals(originalAuthorityBytes)) files.replace(HelperApprovalState.FILE_NAME,bytes)
            approvalState=next;runHistory=nextHistory
            runEvidence.keys.filter {id->next.runs.none {it.runID==id && it.open}}.toList().forEach {runEvidence.remove(it)?.close()}
        }
        catch (_:Exception) {failed=true;throw HelperFailure(HelperError.STORE_ERROR)}
    }
    private fun normalizeRuns(value:HelperApprovalState):HelperApprovalState {
        val uses = value.uses.groupBy { it.runID }
        val runs=value.runs.map {original->
            var run=if(original.open && original.epochs!=value.epochs) original.closing(if(original.stopEpoch!=value.epochs.stopEpoch) "stopped" else "epochChanged",clock.utc()) else original
            if(!run.open && run.endReason!="unreadable") {
                val recorded=run.authorizationReceipts.map {it.authorizationID}.toSet()
                val pending=uses[run.runID].orEmpty().filter {it.authorizationID !in recorded}
                if(pending.isNotEmpty()) {
                    val snapshots=pending.map {if(it.state=="pending") it.copy(state="expired") else it}
                    val known = run.operations.mapTo(hashSetOf()) { it.operationID }
                    val missing = snapshots.filter { known.add(it.operationID) }
                    run=run.replacing(run.operations+missing.map {use->HelperRunOperation(use.operationID,"shell","expired",use,clock.utc()).terminal("expired",run.endReason ?: "closed",clock.utc())})
                        .copy(authorizationReceipts=run.authorizationReceipts+snapshots)
                }
            }
            run
        }
        return value.copy(runs=runs)
    }
    private fun storedRun(id:String)=approvalState.runs.firstOrNull {it.runID==id} ?: runHistory.runs.firstOrNull {it.runID==id}
    private fun runValue(id:String)=storedRun(id) ?: throw HelperFailure(HelperError.NOT_FOUND)
    private fun replaceRun(run:HelperRunRecord,state:HelperApprovalState=approvalState)=state.copy(runs=state.runs.map {if(it.runID==run.runID) run else it})
    private fun requireOpen(run:HelperRunRecord) {
        if(failed) throw HelperFailure(HelperError.STORE_ERROR)
        if(!run.open || run.epochs!=approvalState.epochs) throw HelperFailure(HelperError.CANCELLED)
    }
    suspend fun beginRun(questionID:String,peerBinding:String):HelperRunRecord=tx {
        if(questionID.isEmpty()) throw HelperFailure(HelperError.INVALID)
        (approvalState.runs+runHistory.runs).firstOrNull {it.questionID==questionID}?.let {existing->
            if(existing.peerBinding!=peerBinding) {saveAuthority(replaceRun(existing.closing("pairingChanged",clock.utc())));throw HelperFailure(HelperError.WRONG_PEER)}
            requireOpen(existing);return@tx existing.detached()
        }
        val epochs=approvalState.epochs
        val mode=approvalState.snapshot(settingValue("applyMode") as String).effectiveMode
        val run=HelperRunRecord(uuid(),questionID,installationID,bootID=clock.bootId(),
            authorityEpoch=epochs.authorityEpoch,stopEpoch=epochs.stopEpoch,credentialEpoch=epochs.credentialEpoch,peerBinding=peerBinding,effectiveMode=mode,
            requestAllowance=runLimits.requestAttempts,mutationAllowance=runLimits.mutations,shellAllowance=runLimits.shellRuns)
        saveAuthority(approvalState.copy(runs=approvalState.runs+run));run.detached()
    }
    suspend fun run(id:String)=tx {runValue(id).detached()}
    suspend fun checkRun(id:String)=tx {runValue(id).also(::requireOpen).detached()}
    suspend fun runs()=tx {(approvalState.runs+runHistory.runs).map {it.detached()}}
    suspend fun resumeRun(id:String):HelperRunRecord=tx {
        val run=runValue(id);requireOpen(run)
        if(run.state!="waitingLonger") throw HelperFailure(HelperError.CONFLICT)
        val next=run.copy(state="running",progressRevision=run.progressRevision+1);saveAuthority(replaceRun(next));next.detached()
    }
    suspend fun waitForLonger(id:String)=tx {val run=runValue(id);requireOpen(run);saveAuthority(replaceRun(run.copy(state="waitingLonger",progressRevision=run.progressRevision+1)))}
    suspend fun waitForApproval(id:String)=tx {val run=runValue(id);requireOpen(run);saveAuthority(replaceRun(run.copy(state="waitingApproval",progressRevision=run.progressRevision+1)))}
    suspend fun resumeAfterApproval(id:String)=tx {val run=runValue(id);requireOpen(run);if(run.state=="waitingApproval") saveAuthority(replaceRun(run.copy(state="running",progressRevision=run.progressRevision+1)))}
    suspend fun allowanceStatus(id:String,kind:String):HelperRunAllowanceStatus=tx {
        val run=runValue(id);requireOpen(run)
        val increment=when(kind) {"request"->runLimits.requestAttempts;"mutation"->runLimits.mutations;"shell"->runLimits.shellRuns;else->throw HelperFailure(HelperError.INVALID)}
        val reserved=when(kind) {"request"->run.requestAttemptsReserved;"mutation"->run.mutationSlotsReserved;else->run.shellSlotsReserved}
        val used=when(kind) {"request"->run.requestAttemptsUsed;"mutation"->run.mutationSlotsUsed;else->run.shellSlotsUsed}
        HelperRunAllowanceStatus(id,run.questionID,kind,used,reserved,run.allowance(kind),increment)
    }
    suspend fun waitForAllowance(id:String,kind:String):HelperRunAllowanceStatus=tx {
        val run=runValue(id);requireOpen(run)
        val increment=when(kind) {"request"->runLimits.requestAttempts;"mutation"->runLimits.mutations;"shell"->runLimits.shellRuns;else->throw HelperFailure(HelperError.INVALID)}
        val reserved=when(kind) {"request"->run.requestAttemptsReserved;"mutation"->run.mutationSlotsReserved;else->run.shellSlotsReserved}
        val used=when(kind) {"request"->run.requestAttemptsUsed;"mutation"->run.mutationSlotsUsed;else->run.shellSlotsUsed}
        val status=HelperRunAllowanceStatus(id,run.questionID,kind,used,reserved,run.allowance(kind),increment)
        if(status.needsMore) saveAuthority(replaceRun(run.copy(state="waitingAllowance",progressRevision=run.progressRevision+1)))
        status
    }
    suspend fun extendRunAllowance(id:String,kind:String):HelperRunAllowanceStatus=tx {
        val run=runValue(id);requireOpen(run)
        val increment=when(kind) {"request"->runLimits.requestAttempts;"mutation"->runLimits.mutations;"shell"->runLimits.shellRuns;else->throw HelperFailure(HelperError.INVALID)}
        if(run.state!="waitingAllowance" || run.count(kind)<run.allowance(kind)) throw HelperFailure(HelperError.CANCELLED)
        val next=try {run.extended(kind,increment)} catch(_:ArithmeticException) {throw HelperFailure(HelperError.INVALID)}
        val saved=next.copy(state="running",progressRevision=next.progressRevision+1);saveAuthority(replaceRun(saved))
        val reserved=when(kind) {"request"->saved.requestAttemptsReserved;"mutation"->saved.mutationSlotsReserved;else->saved.shellSlotsReserved}
        val used=when(kind) {"request"->saved.requestAttemptsUsed;"mutation"->saved.mutationSlotsUsed;else->saved.shellSlotsUsed}
        HelperRunAllowanceStatus(id,saved.questionID,kind,used,reserved,saved.allowance(kind),increment)
    }
    suspend fun closeRun(id:String,reason:String)=tx {saveAuthority(replaceRun(runValue(id).closing(reason,clock.utc())))}
    suspend fun pairingChanged(binding:String)=tx {
        if(approvalState.runs.any {it.open && it.peerBinding!=binding}) saveAuthority(approvalState.copy(runs=approvalState.runs.map {if(it.open && it.peerBinding!=binding) it.closing("pairingChanged",clock.utc()) else it}))
    }
    suspend fun evidenceForRun(id:String):HelperProbeEvidenceStore=tx {val run=runValue(id);requireOpen(run);runEvidence.getOrPut(id) {HelperProbeEvidenceStore()}}
    suspend fun useObservation(id:String,observationID:String)=tx {
        val run=runValue(id);requireOpen(run)
        if(runEvidence[id]?.observation(observationID)==null) throw HelperFailure(HelperError.NOT_FOUND)
        if(observationID !in run.observationIDs) saveAuthority(replaceRun(run.copy(observationIDs=run.observationIDs+observationID,progressRevision=run.progressRevision+1,lastObservationRevision=run.progressRevision+1)))
    }
    suspend fun recordRunObservation(id:String,observation:HelperProbeObservation)=tx {
        val run=runValue(id);requireOpen(run)
        if(observation.target.installationID!=installationID || !observation.ok) throw HelperFailure(HelperError.INVALID)
        if(observation.observationID !in run.observationIDs) {
            saveAuthority(replaceRun(run.copy(observationIDs=run.observationIDs+observation.observationID,progressRevision=run.progressRevision+1,lastObservationRevision=run.progressRevision+1)))
            runEvidence.getOrPut(id) {HelperProbeEvidenceStore()}.publish(observation)
        }
    }
    suspend fun recordToolCall(id:String)=tx {val run=runValue(id);requireOpen(run);saveAuthority(replaceRun(run.copy(toolCallsUsed=run.toolCallsUsed+1,progressRevision=run.progressRevision+1)))}
    suspend fun <T> startRunTool(id:String,start:()->T):T=tx {
        requireOpen(runValue(id))
        start()
    }
    suspend fun recordPathSwitch(id:String,from:String,to:String,reason:String)=tx {
        val run=runValue(id);requireOpen(run);saveAuthority(replaceRun(run.copy(pathSwitches=run.pathSwitches+obj("from" to from,"to" to to,"reason" to reason,"atUtcMs" to clock.utc()),progressRevision=run.progressRevision+1)))
    }
    private fun preparedRun(run:HelperRunRecord,kind:String,operationID:String,use:AuthorizationUse?=null,requestAllowance:Long=1):HelperRunRecord {
        requireOpen(run)
        if(run.fullAuthority && kind=="mutation") run.changeBlockReason()?.let {throw HelperFailure(HelperError.CONFLICT,obj("reason" to it))}
        if(operationID.isEmpty()) throw HelperFailure(HelperError.INVALID)
        if(run.operations.any {it.operationID==operationID}) throw HelperFailure(if(use==null) HelperError.CONFLICT else HelperError.FORBIDDEN)
        val (count,maximum)=when(kind) {
            "request"->(run.requestAttemptsUsed+run.requestAttemptsReserved) to run.requestAllowance
            "mutation"->(run.mutationSlotsUsed+run.mutationSlotsReserved) to run.mutationAllowance
            "shell"->(run.shellSlotsUsed+run.shellSlotsReserved) to run.shellAllowance
            else->throw HelperFailure(HelperError.INVALID)
        }
        if(requestAllowance<1 || (kind!="request" && requestAllowance!=1L)) throw HelperFailure(HelperError.INVALID)
        if(requestAllowance>maximum-count) throw HelperFailure(HelperError.AUTO_SLOTS_EXHAUSTED,obj("kind" to kind))
        return run.replacing(run.operations+HelperRunOperation(operationID,kind,authorizationUse=use,preparedAtUtcMs=clock.utc(),requestAllowance=requestAllowance)).copy(state="running")
    }
    suspend fun prepareRunOperation(id:String,kind:String,operationID:String=uuid(),requestAllowance:Long=1):HelperRunOperation=tx {
        if(kind=="shell") throw HelperFailure(HelperError.FORBIDDEN)
        val next=preparedRun(runValue(id),kind,operationID,requestAllowance=requestAllowance);saveAuthority(replaceRun(next));next.operations.last()
    }
    suspend fun prepareAuthorizedOperation(id:String,request:HelperAuthorizationRequest):HelperRunOperation=tx {
        request.context.validate(installationID);request.validate()
        if(failed) throw HelperFailure(HelperError.STORE_ERROR)
        val run=try {runValue(request.runID).also(::requireOpen)} catch(e:HelperFailure) {throw if(e.code==HelperError.STORE_ERROR) e else HelperFailure(HelperError.FORBIDDEN)}
        val (state,use)=approvalState.consume(id,request,clock.utc())
        val next=preparedRun(run,"shell",request.operationID,use)
        saveAuthority(replaceRun(next,state));next.operations.last()
    }
    suspend fun <T> commitRunOperation(id:String,operationID:String,identity:HelperExecutionIdentity?=null,change:JSONObject?=null,peerChange:JSONObject?=null,start:()->T):T=tx {
        val run=runValue(id);val operation=run.operations.firstOrNull {it.operationID==operationID} ?: throw HelperFailure(HelperError.NOT_FOUND)
        if(operation.state!="ready") throw HelperFailure(HelperError.CANCELLED)
        try {requireOpen(run)} catch(e:HelperFailure) {
            if(e.code!=HelperError.STORE_ERROR) {
                val latest=runValue(id)
                if(latest.operations.any {it.operationID==operationID && it.state=="ready"}) saveAuthority(replaceRun(latest.replacing(latest.operations.map {if(it.operationID==operationID) it.terminal("cancelledBeforeStart",e.code.wireCode,clock.utc()) else it})))
            }
            throw e
        }
        if(change!=null) {
            if(change.optString("targetInstallationID")!=installationID || change.optString("peerBinding")!=run.peerBinding) throw HelperFailure(HelperError.WRONG_PEER)
            validateChange(change,journal[operationID])
        }
        if(run.fullAuthority && operation.kind=="mutation") run.copy(operations=run.operations.filter {it.operationID!=operationID}).changeBlockReason()?.let {throw HelperFailure(HelperError.CONFLICT,obj("reason" to it))}
        val started=operation.copy(state="started",startedAtUtcMs=clock.utc(),executionIdentity=identity)
        saveAuthority(replaceRun(run.replacing(run.operations.map {if(it.operationID==operationID) started else it})))
        if(change!=null) {append(change,"journal.jsonl");journal[operationID]=change.copy()}
        if(peerChange!=null) {
            validateChange(peerChange,journal[operationID]);append(peerChange,"journal.jsonl");journal[operationID]=peerChange.copy()
        }
        start()
    }
    suspend fun recordRunNoOp(id:String,operationID:String,receipt:JSONObject)=tx {
        if(receipt.optString("operationID")!=operationID) throw HelperFailure(HelperError.INVALID)
        val run=runValue(id);requireOpen(run)
        if(run.operations.any {it.operationID==operationID}) throw HelperFailure(HelperError.CONFLICT)
        val operation=HelperRunOperation(operationID,"mutation",preparedAtUtcMs=clock.utc()).terminal("finished","noOp",clock.utc(),receipt).copy(receiptRevision=run.progressRevision+1)
        saveAuthority(replaceRun(run.replacing(run.operations+operation)))
    }
    suspend fun recordRunDenial(id:String,operationID:String,receipt:JSONObject)=tx {
        val run=runValue(id);requireOpen(run)
        if(receipt.optString("operationID")!=operationID || run.operations.any {it.operationID==operationID}) throw HelperFailure(HelperError.INVALID)
        val operation=HelperRunOperation(operationID,"mutation",preparedAtUtcMs=clock.utc()).terminal("denied",receipt.getString("errorCode"),clock.utc(),receipt).copy(receiptRevision=run.progressRevision+1)
        saveAuthority(replaceRun(run.replacing(run.operations+operation)))
    }
    suspend fun recordUnstartedShell(id:String,operationID:String,receipt:JSONObject)=tx {
        val run=runValue(id);requireOpen(run)
        if(receipt.optString("operationID")!=operationID || run.operations.any {it.operationID==operationID}) throw HelperFailure(HelperError.INVALID)
        val operation=HelperRunOperation(operationID,"shell",preparedAtUtcMs=clock.utc()).terminal(receipt.getString("state"),receipt.getString("errorCode"),clock.utc(),receipt).copy(receiptRevision=run.progressRevision+1)
        saveAuthority(replaceRun(run.replacing(run.operations+operation)))
    }
    suspend fun cancelRunOperation(id:String,operationID:String,reason:String)=tx {
        val run=runValue(id);val operation=run.operations.firstOrNull {it.operationID==operationID} ?: throw HelperFailure(HelperError.NOT_FOUND)
        if(operation.state=="ready") saveAuthority(replaceRun(run.replacing(run.operations.map {if(it.operationID==operationID) it.terminal("cancelledBeforeStart",reason,clock.utc()) else it})))
    }
    suspend fun finishRunOperation(id:String,operationID:String,receipt:JSONObject,unknown:Boolean=false,observation:HelperProbeObservation?=null,attemptsUsed:Long?=null)=tx {
        if(receipt.optString("operationID")!=operationID) throw HelperFailure(HelperError.INVALID)
        val run=runValue(id);val operation=run.operations.firstOrNull {it.operationID==operationID} ?: throw HelperFailure(HelperError.NOT_FOUND)
        if(operation.state!="started") {if(operation.receipt!=null) return@tx;throw HelperFailure(HelperError.CONFLICT)}
        if(attemptsUsed!=null && (operation.kind!="request" || attemptsUsed !in 0..operation.requestAllowance)) throw HelperFailure(HelperError.INVALID)
        var next=run.replacing(run.operations.map {if(it.operationID==operationID) it.terminal(if(unknown) "unknown" else "finished",if(unknown) "unknown" else "completed",clock.utc(),receipt).copy(receiptRevision=run.progressRevision+1,requestAttempts=attemptsUsed) else it})
        if(observation!=null) {
            if(observation.target.installationID!=installationID || !observation.ok) throw HelperFailure(HelperError.INVALID)
            next=next.copy(observationIDs=(next.observationIDs+observation.observationID).distinct(),lastObservationRevision=next.progressRevision+1,progressRevision=next.progressRevision+1)
        }
        if(next.state=="closing" && next.operations.none {it.state=="started"}) next=next.copy(state="closed",closedAtUtcMs=clock.utc())
        saveAuthority(replaceRun(next))
        if(observation!=null && next.open) runEvidence.getOrPut(id) {HelperProbeEvidenceStore()}.publish(observation)
    }
    suspend fun <T> startRunRestore(id:String,parentOperationID:String,operationID:String,change:JSONObject,start:()->T):T=tx {
        val run=runValue(id)
        if(run.operations.none {it.operationID==parentOperationID && it.kind=="mutation" && it.state=="started"} || run.operations.any {it.operationID==operationID}) throw HelperFailure(HelperError.CONFLICT)
        validateChange(change,journal[operationID])
        val operation=HelperRunOperation(operationID,"restore",state="started",preparedAtUtcMs=clock.utc(),startedAtUtcMs=clock.utc())
        saveAuthority(replaceRun(run.replacing(run.operations+operation)))
        append(change,"journal.jsonl");journal[operationID]=change.copy();start()
    }
    suspend fun <T> commitLocalMutation(epochs:HelperEpochs?,automatic:Boolean,row:JSONObject,start:()->T):T=tx {
        if((epochs!=null && epochs!=approvalState.epochs) || (automatic && settingValue("applyMode")!="auto")) throw HelperFailure(HelperError.CANCELLED)
        validateChange(row,journal[row.getString("operationID")]);append(row,"journal.jsonl");journal[row.getString("operationID")]=row.copy();start()
    }
    fun notePeerAdmission(admission:JSONObject,sender:String,receivedAtMs:Long) {
        val key="$sender:${admission.getString("operationID")}"
        val prior=peerAdmissions.putIfAbsent(key,PeerAdmission(admission.copy(),receivedAtMs+admission.uint("remainingMs")))
        if(prior!=null && !same(prior.request,admission)) throw HelperFailure(HelperError.INVALID)
    }
    private fun requirePeerAdmission(admission:JSONObject,sender:String,binding:String,epochs:HelperEpochs?=null,minimumRemainingMs:Long=0) {
        val cancelled=peerCancellations[admission.getString("operationID")]
        if(cancelled!=null) {
            if(cancelled.getString("sender")!=sender || cancelled.getString("runID")!=admission.getString("runID") || cancelled.getString("peerBinding")!=binding || cancelled.getString("actionID")!=admission.getString("actionID")) throw HelperFailure(HelperError.WRONG_PEER)
            throw HelperFailure(HelperError.CANCELLED)
        }
        if(!approvalState.fullAuthority) throw HelperFailure(HelperError.FORBIDDEN)
        if(admission.getLong("authorityEpoch")!=approvalState.epochs.authorityEpoch || (epochs!=null && epochs!=approvalState.epochs)) throw HelperFailure(HelperError.CANCELLED)
        val remaining=(peerAdmissions["$sender:${admission.getString("operationID")}"]?.deadlineMs ?: throw HelperFailure(HelperError.DEADLINE))-clock.monotonic()
        if(remaining<=0 || remaining<minimumRemainingMs) throw HelperFailure(HelperError.DEADLINE)
    }
    suspend fun acceptPeerChange(row:JSONObject,admission:JSONObject):JSONObject=tx {
        val id=row.getString("operationID");val prior=journal[id]
        if(prior!=null) {
            if(prior.getString("originInstallationID")!=row.getString("originInstallationID") || prior.getString("peerBinding")!=row.getString("peerBinding")) throw HelperFailure(HelperError.WRONG_PEER)
            if(!same(prior.get("wireRequest"),admission)) throw HelperFailure(HelperError.INVALID)
            prior.copy()
        }
        else {
            requirePeerAdmission(admission,row.getString("originInstallationID"),row.getString("peerBinding"))
            val accepted=row.copy().put("peerEpochs",approvalState.epochs.json());validateChange(accepted,null)
            append(accepted,"journal.jsonl");journal[id]=accepted.copy();accepted
        }
    }
    suspend fun checkPeerAdmission(admission:JSONObject,sender:String,binding:String,epochs:HelperEpochs,minimumRemainingMs:Long=0)=tx {
        requirePeerAdmission(admission,sender,binding,epochs,minimumRemainingMs)
    }
    suspend fun preparePeerChange(epochs:HelperEpochs,admission:JSONObject,row:JSONObject)=tx {
        requirePeerAdmission(admission,row.getString("originInstallationID"),row.getString("peerBinding"),epochs)
        validateChange(row,journal[row.getString("operationID")]);append(row,"journal.jsonl");journal[row.getString("operationID")]=row.copy()
    }
    suspend fun <T> commitPeerMutation(epochs:HelperEpochs,admission:JSONObject,row:JSONObject,minimumRemainingMs:Long,start:()->T):T=tx {
        requirePeerAdmission(admission,row.getString("originInstallationID"),row.getString("peerBinding"),epochs,minimumRemainingMs)
        validateChange(row,journal[row.getString("operationID")]);append(row,"journal.jsonl");journal[row.getString("operationID")]=row.copy();start()
    }
    private fun finishPeerBeforeStart(id:String,state:String,error:String):JSONObject? {
        val current=journal[id] ?: return null
        if(!current.isNull("startedAtUtcMs") || current.getString("state") !in setOf("accepted","prepared")) return current.copy()
        val cancelled=peerCancellations.containsKey(id)
        val finished=current.copy().put("state",if(cancelled) "cancelledBeforeStart" else state).put("completion","confirmed")
            .put("errorCode",if(cancelled) "cancelled" else error).put("resultAtUtcMs",clock.utc().toString()).put("peerFinished",true)
        saveChange(finished,current);return finished
    }
    suspend fun finishPeerChangeBeforeStart(id:String,state:String,error:String):JSONObject=tx {
        finishPeerBeforeStart(id,state,error) ?: throw HelperFailure(HelperError.NOT_FOUND)
    }
    suspend fun persistPeerCancellation(body:JSONObject,sender:String,binding:String):JSONObject=tx {
        val id=body.getString("operationID")
        journal[id]?.let {if(it.getString("originInstallationID")!=sender || it.optString("peerRunID")!=body.getString("runID") || it.getString("peerBinding")!=binding || it.getString("actionID")!=body.getString("actionID")) throw HelperFailure(HelperError.WRONG_PEER)}
        val prior=peerCancellations[id]
        val cancellation=if(prior!=null) {
            if(prior.getString("sender")!=sender || prior.getString("peerBinding")!=binding || prior.getString("runID")!=body.getString("runID") || prior.getString("actionID")!=body.getString("actionID")) throw HelperFailure(HelperError.WRONG_PEER)
            prior.copy()
        } else {
            val row=obj("operationID" to id,"runID" to body.getString("runID"),"actionID" to body.getString("actionID"),"sender" to sender,"peerBinding" to binding,"cancelledAtUtcMs" to clock.utc().toString())
            append(row,"peer-cancellations.jsonl");peerCancellations[id]=row;row.copy()
        }
        finishPeerBeforeStart(id,"cancelledBeforeStart","cancelled")
        cancellation
    }
    suspend fun peerCancellation(id:String)=tx {peerCancellations[id]?.copy()}
    suspend fun finishPeerRunOperation(id:String,operationID:String,receipt:JSONObject)=tx {
        val run=runValue(id);val operation=run.operations.firstOrNull {it.operationID==operationID} ?: throw HelperFailure(HelperError.NOT_FOUND)
        if(operation.state!="started") return@tx
        val state=receipt.getString("state")
        if(state in setOf("accepted","prepared","applying","cancelling")) return@tx
        val unknown=state=="unknown" || receipt.stringOrNull("completion")=="unknown" || receipt.getJSONArray("restore").values().filterIsInstance<JSONObject>().any {it.optString("state")=="unknown" || it.optString("completion")=="unknown"}
        val notStarted=state in setOf("refusedBeforeStart","cancelledBeforeStart","needsUser")
        val terminal=operation.terminal(if(unknown) "unknown" else if(notStarted) "denied" else "finished",if(unknown) "unknown" else state,clock.utc(),receipt)
            .copy(startedAtUtcMs=if(notStarted) null else operation.startedAtUtcMs,receiptRevision=run.progressRevision+1)
        val operations=run.operations.map {if(it.operationID==operationID) terminal else it}.toMutableList()
        val known=operations.mapTo(mutableSetOf()) {it.operationID};val now=clock.utc()
        for(restore in receipt.getJSONArray("restore").values().filterIsInstance<JSONObject>()) {
            val restoreID=restore.getString("operationID");if(!known.add(restoreID)) continue
            val restoreUnknown=restore.getString("state")=="unknown" || restore.optString("completion")=="unknown"
            operations+=HelperRunOperation(restoreID,"restore",if(restoreUnknown) "unknown" else "finished",preparedAtUtcMs=now,
                startedAtUtcMs=now,finishedAtUtcMs=now,receipt=restore.copy(),terminationReason=restore.getString("state"),receiptRevision=run.progressRevision+1)
        }
        var next=run.replacing(operations)
        val observations=receipt.getJSONArray("observationIDs").values().map {it as String}
        if(observations.isNotEmpty()) next=next.copy(observationIDs=(next.observationIDs+observations).distinct(),lastObservationRevision=next.progressRevision+1,progressRevision=next.progressRevision+1)
        if(next.state=="closing" && next.operations.none {it.state=="started"}) next=next.copy(state="closed",closedAtUtcMs=clock.utc())
        saveAuthority(replaceRun(next))
    }
    suspend fun localAuthority()=tx {approvalState.snapshot(settingValue("applyMode") as String,resetNoticePending)}
    suspend fun acknowledgeAuthorityReset()=tx {resetNoticePending=false}
    suspend fun selectMode(mode:HelperEffectiveMode) {
        if(mode==HelperEffectiveMode.FULL_AUTHORITY) setFullAuthority(true) else editSetting("applyMode",mode.wire)
    }
    suspend fun setFullAuthority(enabled:Boolean)=tx {if(approvalState.fullAuthority!=enabled) saveAuthority(approvalState.setSwitch(authority=enabled))}
    suspend fun setShellEnabled(enabled:Boolean)=tx {if(approvalState.shellEnabled!=enabled) saveAuthority(approvalState.setSwitch(shell=enabled))}
    suspend fun setApprovalMode(mode:HelperApprovalMode)=tx {saveAuthority(approvalState.setApproval(mode=mode))}
    suspend fun setJudge(model:String?,effort:String?)=tx {
        val mode=if(model==null) HelperApprovalMode.ASK_EACH_TIME else approvalState.approvalMode
        saveAuthority(approvalState.setApproval(mode,model,effort.takeIf {model!=null}))
    }
    suspend fun authorityEvent(event:HelperAuthorityEvent)=tx {saveAuthority(approvalState.event(event))}
    suspend fun standingGrants()=tx {approvalState.grants.filter {it.revokedAtUtcMs==null}.map {
        HelperGrantListItem(it,approvalState.grantDisplays.getValue(it.grantID),it.authorityPolicyHash==authorityPolicyHash && it.shellPolicyHash==shellPolicyHash)
    }}
    suspend fun authorizationUses()=tx {approvalState.uses.toList()}
    suspend fun createStandingGrant(context:HelperApprovalContext,redactedLabel:String,display:HelperGrantDisplay,expectedEpochs:HelperEpochs?=null)=tx {
        context.validate(installationID)
        if(expectedEpochs!=null && expectedEpochs!=approvalState.epochs) throw HelperFailure(HelperError.CANCELLED)
        val (next,grant)=approvalState.createGrant(context,redactedLabel,display,uuid(),clock.utc());saveAuthority(next);grant
    }
    suspend fun revokeStandingGrant(id:String)=tx {saveAuthority(approvalState.revoke(setOf(id),clock.utc()))}
    suspend fun revokeAllStandingGrants()=tx {saveAuthority(approvalState.revoke(approvalState.grants.map {it.grantID}.toSet(),clock.utc()))}
    suspend fun matchingStandingGrant(context:HelperApprovalContext)=tx {context.validate(installationID);approvalState.matchingGrant(context)}
    suspend fun authorize(request:HelperAuthorizationRequest,grantID:String?=null,redactedLabel:String,expectedEpochs:HelperEpochs?=null)=tx {
        request.context.validate(installationID);request.validate()
        if(failed) throw HelperFailure(HelperError.STORE_ERROR)
        val run=try {runValue(request.runID).also(::requireOpen)} catch(e:HelperFailure) {throw if(e.code==HelperError.STORE_ERROR) e else HelperFailure(HelperError.FORBIDDEN)}
        if(expectedEpochs!=null && expectedEpochs!=approvalState.epochs) throw HelperFailure(HelperError.CANCELLED)
        val (next,use)=approvalState.authorize(request,grantID,redactedLabel,uuid(),clock.utc())
        saveAuthority(replaceRun(run.copy(state="waitingApproval",progressRevision=run.progressRevision+1),next));use
    }
    suspend fun consumeAuthorization(id:String,request:HelperAuthorizationRequest)=prepareAuthorizedOperation(id,request).authorizationUse!!
    private fun settingValue(key: String): Any = settings.getJSONObject("shared").getJSONObject(key).get("value")
    suspend fun setting(key: String): Any = tx { settingValue(key).let { if (it is JSONObject) it.copy() else it } }
    suspend fun sharedSettings(minor:Int=1): JSONObject = tx { settings.getJSONObject("shared").copy().apply {if (minor<1) {remove("credentialOrder");remove("webSearchEnabled")}} }
    suspend fun usePeerCredentials():Boolean=tx {settings.optBoolean("usePeerCredentials",false)}
    suspend fun setUsePeerCredentials(on:Boolean)=tx {saveSettings(settings.copy().put("usePeerCredentials",on))}
    private fun defaultAccountValue()=HelperBilling.entries.firstOrNull {it.wire==settings.stringOrNull("defaultAccount")}
    suspend fun defaultAccount():HelperBilling?=tx {defaultAccountValue()}
    suspend fun firstAccount():HelperBilling=tx {defaultAccountValue() ?: if(settingValue("credentialOrder")=="apiKey") HelperBilling.API_KEY else HelperBilling.CHATGPT_PLAN}
    suspend fun defaultModelSelection():HelperDefaultModelSelection=tx {
        val pair=settingValue("defaultModelEffort") as JSONObject
        HelperDefaultModelSelection(pair.getString("model"),pair.getString("effort"),defaultAccountValue())
    }
    suspend fun setDefaultModel(model:String?,effort:String?,account:HelperBilling?,supported:List<String> = emptyList())=tx {
        val current=settingValue("defaultModelEffort") as JSONObject
        val chosen=effort ?: current.getString("effort").takeIf {it in supported}
            ?: "medium".takeIf {it in supported} ?: supported.firstOrNull() ?: "medium"
        val next=editedSettings("defaultModelEffort",obj("model" to (model ?: current.getString("model")),"effort" to chosen))
        if(model!=null) {
            if(account==null) next.remove("defaultAccount") else next.put("defaultAccount",account.wire)
        }
        saveSettings(next)
    }
    private fun editedSettings(key:String,value:Any):JSONObject {
        val shared = settings.getJSONObject("shared").copy()
        if (!shared.has(key)) throw HelperFailure(HelperError.INVALID)
        val maximum = shared.keys().asSequence().maxOf { shared.getJSONObject(it).getJSONObject("stamp").uint("counter") }
        shared.put(key, obj("stamp" to obj("counter" to (maximum + 1).toString(), "writer" to installationID), "value" to value, "editedAtUtcMs" to clock.utc().toString()))
        validateSettings(shared)
        return settingsApplying(shared)
    }
    suspend fun editSetting(key: String, value: Any) = tx {
        val next=editedSettings(key,value)
        if(key=="applyMode" && approvalState.fullAuthority) saveAuthority(approvalState.setSwitch(authority=false))
        saveSettings(next)
    }
    suspend fun mergeSettings(peer: JSONObject) = tx {
        validateSettings(peer); val shared = settings.getJSONObject("shared").copy()
        peer.keys().forEach { key ->
            val remote = peer.getJSONObject(key); val local = shared.getJSONObject(key)
            val r = remote.getJSONObject("stamp"); val l = local.getJSONObject("stamp")
            if (r.uint("counter") > l.uint("counter") || (r.uint("counter") == l.uint("counter") && r.getString("writer") > l.getString("writer"))) shared.put(key, remote)
        }
        if (!same(shared, settings.getJSONObject("shared"))) saveSettings(settingsApplying(shared))
    }
    private fun settingsApplying(shared: JSONObject): JSONObject {
        val cap = shared.getJSONObject("perQuestionCap").uint("value")
        val caps = settings.optJSONObject("questionCaps")?.copy() ?: JSONObject()
        caps.keys().asSequence().toList().forEach { caps.put(it, minOf(caps.uint(it), cap).toString()) }
        val next=settings.copy().put("shared", shared).put("questionCaps", caps)
        val order=shared.getJSONObject("credentialOrder").getJSONObject("stamp")
        if(order.uint("counter")>0 && !same(order,settings.getJSONObject("shared").getJSONObject("credentialOrder").getJSONObject("stamp"))) next.remove("defaultAccount")
        return next
    }
    private fun contribution(event: JSONObject, month: String? = null, issuer: String? = null, question: String? = null): Long {
        if (billing(event) != "apiKey" || !event.has("reservedNanoUSD") ||
            (month != null && event.getString("month") != month) || (issuer != null && event.getString("issuer") != issuer) ||
            (question != null && event.getString("questionID") != question)) return 0L
        return ledger[event.getString("attemptID") + ":settle"]?.getJSONObject("event")?.uint("chargedNanoUSD")
            ?: event.uint("reservedNanoUSD")
    }
    private fun total(month: String? = null, issuer: String? = null, question: String? = null): Long = ledger.values.sumOf { row ->
        contribution(row.getJSONObject("event"), month, issuer, question)
    }
    suspend fun contributions(month: String? = null, issuer: String? = null, question: String? = null) = tx { total(month, issuer, question) }
    private fun available(month: String, shared: Boolean): Long {
        val limit = (settingValue("monthlyLimit") as String).toLong()
        if (shared) return limit - total(month)
        val baseline = settings.getJSONObject("exchanges").optJSONObject(month)
        return (limit - (baseline?.uint("total") ?: 0)) / 2 - (total(month, installationID) - (baseline?.uint("own") ?: 0))
    }
    suspend fun remaining(month: String, shared: Boolean) = tx { available(month, shared) }
    suspend fun finishExchange(month: String) = tx {
        val exchanges = settings.getJSONObject("exchanges").copy().put(month, obj("total" to total(month).toString(), "own" to total(month, installationID).toString(), "atUtcMs" to clock.utc().toString()))
        saveSettings(settings.copy().put("exchanges", exchanges))
    }
    private fun questionCap(plan: HelperAttemptPlan) = minOf(plan.question.capNanoUSD.toLong(), (settingValue("perQuestionCap") as String).toLong(), settings.optJSONObject("questionCaps")?.stringOrNull(plan.question.id)?.toLong() ?: Long.MAX_VALUE)
    private fun estimatedInput(plan:HelperAttemptPlan)=if(plan.input<0) plan.input else plan.input+if(plan.webSearchEnabled)
        rules.webSearchPrice.getLong("estimatedCallsPerRequest")*rules.webSearchPrice.getLong("estimatedContentTokensPerCall") else 0L
    private fun rateSnapshot(plan:HelperAttemptPlan)=if(plan.webSearchEnabled) rules.priceWithWebSearch(plan.model.price) else plan.model.price.copy()
    private fun quote(plan: HelperAttemptPlan): Pair<Long, Long> {
        val budget = available(clock.month(), plan.shared); val left = questionCap(plan) - total(question = plan.question.id)
        val price=rateSnapshot(plan)
        val searchCost=HelperMoney.nano(HelperMoney.webSearchCost(if(plan.webSearchEnabled) rules.webSearchPrice.getLong("estimatedCallsPerRequest") else 0,price))
        val result = try { HelperMoney.reservation(estimatedInput(plan), plan.model.copy(price=price), minOf(budget, left)-searchCost, plan.outputCeiling).let {it.first to it.second+searchCost} }
            catch (e: HelperFailure) { if (e.code == HelperError.QUESTION_LIMIT) throw HelperFailure(if (budget <= left) HelperError.MONTHLY_LIMIT else HelperError.QUESTION_LIMIT) else throw e }
        if (plan.largerThan != null && result.first <= plan.largerThan) throw HelperFailure(HelperError.UNAVAILABLE)
        return result
    }
    suspend fun estimate(plan: HelperAttemptPlan) = tx { quote(plan) }
    suspend fun reserveForInference(plan:HelperAttemptPlan,allowTools:Boolean):HelperReservation?=tx {
        val current=quote(plan)
        if (allowTools) {
            val left=questionCap(plan)-total(question=plan.question.id)-current.second
            try {HelperMoney.reservation(plan.input,plan.model,left,4000)}
            catch (e:HelperFailure) {if (e.code==HelperError.QUESTION_LIMIT) return@tx null else throw e}
        }
        reserveLocked(plan)
    }
    suspend fun reserve(plan: HelperAttemptPlan): HelperReservation = tx {
        reserveLocked(plan)
    }
    private fun reserveLocked(plan:HelperAttemptPlan):HelperReservation {
        if (plan.question.purpose !in HELPER_PURPOSES) throw HelperFailure(HelperError.INVALID)
        val now = clock.utc(); val month = clock.month(now)
        val caps = settings.optJSONObject("questionCaps")?.copy() ?: JSONObject()
        val cap = questionCap(plan)
        if (caps.stringOrNull(plan.question.id) != cap.toString()) saveSettings(settings.copy().put("questionCaps", caps.put(plan.question.id, cap.toString())))
        val (output, amount) = quote(plan)
        val id = uuid(); val rate = rateSnapshot(plan)
        val event = obj("v" to 1, "id" to "$id:reserve", "attemptID" to id, "issuer" to installationID, "month" to month,
            "billing" to "apiKey","askedBy" to (plan.askedBy ?: installationID),"questionID" to plan.question.id, "conversationID" to plan.question.conversationID, "purpose" to plan.question.purpose,
            "admittedAtUtcMs" to now.toString(), "model" to plan.model.id, "effort" to plan.question.effort.takeIf {it.isNotEmpty() && plan.model.efforts.isNotEmpty()}, "tier" to "default",
            "rateVersion" to ledgerPriceVersion(rate), "rateSnapshot" to rate, "maxOutputTokens" to output, "inputBound" to plan.input,
            "inputBoundProven" to false, "reservedNanoUSD" to amount.toString())
        issue(event); return HelperReservation(id, event)
    }
    suspend fun reservePlan(question:HelperQuestion,input:Long,effort:String?,askedBy:String?=null):HelperReservation=tx {
        if (question.purpose !in HELPER_PURPOSES || input !in 0..HelperLimits.INPUT_TOKENS) throw HelperFailure(HelperError.INVALID)
        val id=uuid();val now=clock.utc()
        val event=obj("v" to 1,"id" to "$id:reserve","attemptID" to id,"issuer" to installationID,"month" to clock.month(now),
            "billing" to "chatgptPlan","askedBy" to (askedBy ?: installationID),"questionID" to question.id,"conversationID" to question.conversationID,"purpose" to question.purpose,
            "admittedAtUtcMs" to now.toString(),"model" to question.model,"effort" to effort,"tier" to null,"rateVersion" to "chatgptPlan","rateSnapshot" to null,
            "maxOutputTokens" to null,"inputBound" to input,"inputBoundProven" to false,"reservedNanoUSD" to "0")
        issue(event);HelperReservation(id,event)
    }
    suspend fun settlePlan(id:String,response:JSONObject?,outcome:String)=tx {
        val reserve=ledger["$id:reserve"]?.getJSONObject("event")?.takeIf {billing(it)=="chatgptPlan"} ?: throw HelperFailure(HelperError.NOT_FOUND)
        val usage=response?.optJSONObject("usage")?.let {runCatching {HelperMoney.usage(it,false).copy(webSearchCalls=HelperWebSearch.count(response))}.getOrNull()}
        val event=obj("v" to 1,"id" to "$id:settle","attemptID" to id,"issuer" to installationID,"month" to reserve.getString("month"),
            "billing" to "chatgptPlan","askedBy" to askedBy(reserve),"purpose" to reserve.get("purpose"),"responseID" to response?.opt("id"),"finishedAtUtcMs" to clock.utc().toString(),"outcome" to outcome,
            "responseModel" to response?.opt("model"),"responseTier" to response?.opt("service_tier"),"usage" to usage?.json(),"chargedNanoUSD" to "0","rateVersion" to reserve.getString("rateVersion"))
        val previous=ledger["$id:settle"]?.getJSONObject("event")
        if (previous!=null) {if (!same(previous.opt("usage"),event.opt("usage")) || !same(previous.opt("responseID"),event.opt("responseID"))) throw HelperFailure(HelperError.CORRUPT_STORE)} else issue(event)
    }
    private fun issue(event: JSONObject) {
        val row = obj("sequence" to (highWater + 1).toString(), "event" to event)
        append(row, "ledger.jsonl"); highWater++; ledger[event.getString("id")] = row
    }
    suspend fun settle(id: String, response: JSONObject?, outcome: String, model: HelperModel, rejected: Boolean = false) = tx {
        val reserve = ledger["$id:reserve"]?.getJSONObject("event") ?: throw HelperFailure(HelperError.NOT_FOUND)
        val usage: HelperUsage?; val cost: Long
        if (rejected) { usage = null; cost = 0 }
        else {
            if (response == null || response.optString("model") !in model.snapshots + model.id || response.optString("service_tier") != "default") throw HelperFailure(HelperError.PRICE_UNKNOWN)
            usage = HelperMoney.usage(response.getJSONObject("usage"), model.explicitCache).copy(webSearchCalls=HelperWebSearch.count(response))
            cost = HelperMoney.cost(usage, reserve.getJSONObject("rateSnapshot"))
        }
        val event = obj("v" to 1, "id" to "$id:settle", "attemptID" to id, "issuer" to installationID, "month" to reserve.getString("month"),
            "billing" to billing(reserve),"askedBy" to askedBy(reserve),"purpose" to reserve.get("purpose"),"responseID" to response?.opt("id"), "finishedAtUtcMs" to clock.utc().toString(), "outcome" to outcome,
            "responseModel" to response?.opt("model"), "responseTier" to response?.opt("service_tier"), "usage" to usage?.json(),
            "chargedNanoUSD" to cost.toString(), "rateVersion" to reserve.getString("rateVersion"))
        val prior = ledger["$id:settle"]?.getJSONObject("event")
        if (prior != null) {
            if (listOf("usage", "chargedNanoUSD", "responseID").any { !same(prior.get(it), event.get(it)) }) throw HelperFailure(HelperError.CORRUPT_STORE)
        } else issue(event)
    }
    private fun normalizedLedger(raw: JSONObject): Pair<JSONObject, JSONObject?> {
        validateLedgerFields(raw)
        val event = raw.getJSONObject("event")
        val reserve = event.has("reservedNanoUSD")
        val other = ledger[event.getString("attemptID") + if (reserve) ":settle" else ":reserve"]
        val rate = (if (reserve) event else other?.getJSONObject("event"))?.optJSONObject("rateSnapshot")
        val version = rate?.let { ledgerPriceVersion(it) }
        fun normalize(row: JSONObject): JSONObject {
            if (rate == null || version == null) return row
            val actual = row.getJSONObject("event").getString("rateVersion")
            if (actual == version) return row
            if (actual != ledgerPriceVersion(rate, escaped = true)) throw HelperFailure(HelperError.CORRUPT_STORE)
            return row.copy().apply { getJSONObject("event").put("rateVersion", version) }
        }
        val row = normalize(raw)
        val matched = other?.let(::normalize)
        return row to matched
    }
    suspend fun merge(rows: List<JSONObject>, issuer: String, month: String) = tx {
        if (rows.size > 32) throw HelperFailure(HelperError.TOO_LARGE)
        for (raw in rows) {
            val (row, other) = normalizedLedger(raw)
            val e = row.getJSONObject("event"); val id = e.getString("id")
            if (e.getString("issuer") != issuer || e.getString("month") != month) throw HelperFailure(HelperError.WRONG_PEER)
            val previous = ledger[id]
            if (previous != null) {
                if (!sameLedger(previous,row)) throw HelperFailure(HelperError.CORRUPT_STORE)
                val enriched=previous.copy();e.keys().forEach {key->if (!enriched.getJSONObject("event").has(key)) enriched.getJSONObject("event").put(key,e.get(key))}
                if (other != null) validatePair(enriched.getJSONObject("event"), other.getJSONObject("event"))
                if (!same(previous,enriched)) {append(enriched,"ledger.jsonl");ledger[id]=enriched};continue
            }
            if (other != null) validatePair(e, other.getJSONObject("event"))
            if (ledger.values.any { it.getJSONObject("event").getString("issuer") == issuer && it.uint("sequence") == row.uint("sequence") }) throw HelperFailure(HelperError.CORRUPT_STORE)
            append(row, "ledger.jsonl"); ledger[id] = row.copy()
            if (other != null) ledger[other.getJSONObject("event").getString("id")] = other
        }
    }
    private fun projectLedger(row:JSONObject,minor:Int):JSONObject=row.copy().apply {
        if (minor==0) getJSONObject("event").apply {remove("billing");remove("askedBy");if (!has("reservedNanoUSD")) remove("purpose")}
    }
    private fun sameLedger(a:JSONObject,b:JSONObject):Boolean {
        if (billing(a.getJSONObject("event"))!=billing(b.getJSONObject("event"))) return false
        val left=a.copy();val right=b.copy()
        listOf("billing","askedBy","purpose").forEach {key->
            val l=left.getJSONObject("event");val r=right.getJSONObject("event")
            if (!l.has(key) && r.has(key)) l.put(key,r.get(key));if (!r.has(key) && l.has(key)) r.put(key,l.get(key))
        }
        listOf(left,right).forEach {it.getJSONObject("event").optJSONObject("usage")?.let {usage->if(usage.optLong("webSearchCalls")==0L) usage.remove("webSearchCalls")}}
        return same(left,right)
    }
    suspend fun page(month: String, after: Long, limit: Int = 32,minor:Int=1): List<JSONObject> = tx {
        val result = mutableListOf<JSONObject>()
        for (raw in ledger.values.filter { (minor>=1 || billing(it.getJSONObject("event"))=="apiKey") && it.getJSONObject("event").getString("issuer") == installationID && it.getJSONObject("event").getString("month") == month && it.uint("sequence") > after }.sortedBy { it.uint("sequence") }.take(limit)) {
            val row=projectLedger(raw,minor)
            if (canonical(JSONArray(result + row)).toByteArray().size > 40 * 1024) break
            result += row.copy()
        }; result
    }
    suspend fun openReservationMonths(issuer: String): Set<String> = tx {
        ledger.values.map { it.getJSONObject("event") }.filter {
            it.has("reservedNanoUSD") && it.getString("issuer") == issuer && !ledger.containsKey(it.getString("attemptID") + ":settle")
        }.map { it.getString("month") }.toSet()
    }
    suspend fun months() = tx { ledger.values.map { it.getJSONObject("event").getString("month") }.distinct().sorted() }
    suspend fun entries() = tx { ledger.values.sortedBy { it.uint("sequence") }.map {row->row.copy().apply {val e=getJSONObject("event");e.put("billing",billing(e));e.put("askedBy",askedBy(e))}} }
    suspend fun changes(excludingFullAuthority:Boolean=false) = tx {
        val rows=if(excludingFullAuthority) {
            val operations=(approvalState.runs+runHistory.runs).asSequence().filter {it.fullAuthority}
                .flatMap {it.operations.asSequence()}.map {it.operationID}.toSet()
            journal.values.filter {it.isNull("peerRunID") && it.getString("operationID") !in operations}
        } else journal.values
        rows.sortedByDescending {it.uint("acceptedAtUtcMs")}.map {it.copy()}
    }
    suspend fun change(id: String) = tx { journal[id]?.copy() }
    suspend fun recordChange(value: JSONObject) = tx {
        val previous=journal[value.optString("operationID")]
        if(previous?.optBoolean("cancelRequested")==true && value.has("peerRunID")) {
            value.put("cancelRequested",true)
            if(value.getString("state") in setOf("accepted","prepared","applying") && value.optJSONObject("receipt")?.optBoolean("cancellationAcknowledged")!=true) value.put("state","cancelling")
        }
        saveChange(value,previous)
    }
    private fun saveChange(value:JSONObject,previous:JSONObject?) {
        validateChange(value,previous)
        val id=value.getString("operationID")
        try {append(value,"journal.jsonl")} catch(e:Exception) {
            if(previous!=null) {
                val owner=previous.optString("targetInstallationID")==installationID
                val peerWork=owner && previous.has("peerRunID") && !previous.optBoolean("peerFinished")
                if(previous.getString("state") in setOf("accepted","prepared","applying") || previous.optString("verification")=="pending" || peerWork) {
                    val closed=unconfirmed(previous,HelperError.STORE_ERROR)
                    if(owner && previous.isNull("startedAtUtcMs")) closed.put("state",if(peerWork) "refusedBeforeStart" else "failed")
                        .put("completion","confirmed").put("rollback",JSONObject.NULL).put("autoSlot",JSONObject.NULL)
                    if(peerWork) closed.put("peerFinished",true)
                    journal[id]=closed
                }
            }
            throw e
        }
        journal[id]=value.copy()
    }
    private fun unconfirmed(row:JSONObject,code:HelperError):JSONObject {
        val ended=clock.utc().toString()
        fun unknown(value:JSONObject)=value.put("state","unknown").put("completion","unknown").put("verification","unavailable")
            .put("errorCode",code.wireCode).put("resultAtUtcMs",ended)
        val result=unknown(row.copy())
        result.optJSONObject("receipt")?.let(::unknown)
        return result
    }
    suspend fun unconfirmedUndo(id:String):JSONObject=tx {
        val row=journal[id] ?: throw HelperFailure(HelperError.NOT_FOUND)
        if(row.getString("state") !in setOf("accepted","prepared","applying")) return@tx row.getJSONObject("receipt").copy()
        val ended=unconfirmed(row,HelperError.UNAVAILABLE)
        saveChange(ended,row)
        ended.getJSONObject("receipt")
    }
    suspend fun beginPeerCancellation(operationID:String):JSONObject=tx {
        val current=journal[operationID] ?: throw HelperFailure(HelperError.NOT_FOUND)
        if(current.optBoolean("peerTerminal") || current.optJSONObject("receipt")?.optBoolean("cancellationAcknowledged")==true || current.getString("state") !in setOf("accepted","prepared","applying","cancelling","unknown")) return@tx current.copy()
        val value=current.copy().put("state","cancelling").put("cancelRequested",true)
        validateChange(value,current);append(value,"journal.jsonl");journal[operationID]=value.copy();value
    }
    suspend fun importPeerReceipt(operationID:String,receipt:JSONObject,fromPeer:Boolean=true):JSONObject=tx {
        val current=journal[operationID] ?: throw HelperFailure(HelperError.NOT_FOUND)
        val previous=current.optJSONObject("receipt")
        val waiting=setOf("accepted","prepared","applying","cancelling")
        val terminal=receipt.getString("state") !in waiting
        val oldTerminal=previous!=null && previous.getString("state") !in waiting
        val effective=if(oldTerminal && !terminal) previous!!.copy() else receipt.copy()
        effective.put("cancellationAcknowledged",previous?.optBoolean("cancellationAcknowledged")==true || receipt.getBoolean("cancellationAcknowledged"))
        if(!terminal && !oldTerminal && current.getString("state")=="applying" && effective.getString("state") in setOf("accepted","prepared")) effective.put("state","applying")
        val cancelling=current.optBoolean("cancelRequested") && !effective.getBoolean("cancellationAcknowledged") && effective.getString("state") in waiting
        val result=current.copy().put("receipt",effective)
        listOf("state","verification","completion","resultAtUtcMs").forEach {result.put(it,effective.get(it))}
        if(cancelling) result.put("state","cancelling")
        if(terminal && fromPeer) result.put("peerTerminal",true)
        if(effective.getString("state")=="noOp") result.put("autoSlot",JSONObject.NULL)
        saveChange(result,current);result
    }
    private fun readConversation(id:String):JSONObject? {
        UUID.fromString(id)
        return files.read("conversations/$id.json")?.let {JSONObject(String(it))}
    }
    private fun displayAnswer(raw:Any,questionID:String,known:Map<String,String> = emptyMap()):Any {
        val safe=HelperRedactor().redact(raw,known)
        if(raw is JSONObject) raw.optJSONObject("run_summary")?.let {summary->
            val run=storedRun(summary.optString("runID"))?.takeIf {it.questionID==questionID}
            preserveHelperFactIDs(raw,safe,"answer",rules,run?.observationIDs.orEmpty())
        }
        return safe
    }
    suspend fun conversation(id: String) = tx {
        readConversation(id)?.also {value->
            if(!value.isNull("answer")) value.put("answer",displayAnswer(value.get("answer"),value.optString("questionID")))
        }
    }
    suspend fun conversationTurns(id:String,known:Map<String,String>)=tx {
        readConversation(id)?.optJSONArray("turns")?.values().orEmpty().filterIsInstance<JSONObject>().map {turn->
            val items=turn.getJSONArray("items").values().filterIsInstance<JSONObject>()
            val user=items.firstOrNull {it.optString("role")=="user"}
            val assistant=items.lastOrNull {it.optString("role")=="assistant"}?.let {message->
                val parts=message.optJSONArray("content")?.values().orEmpty().filterIsInstance<JSONObject>()
                val content=parts.filter {it.optString("type")=="output_text"}.map {part->
                    val text=part.getString("text")
                    val raw=runCatching {JSONObject(text)}.getOrNull() ?: text
                    val safe=displayAnswer(raw,turn.optString("questionID"),known)
                    obj("type" to "output_text","text" to if(safe is String) safe else canonical(safe))
                }
                obj("role" to "assistant","content" to JSONArray(content))
            }
            turn.put("items",JSONArray(listOfNotNull(user,assistant)))
        }
    }
    suspend fun conversationID(new: Boolean = false): String {
        val saved=if (new) null else tx { settings.stringOrNull("conversationID") }
        if (saved!=null && runCatching { correspondence(saved);conversation(saved) }.getOrNull()!=null) return saved
        val id=UUID.randomUUID().toString()
        selectConversation(id)
        return id
    }
    suspend fun selectConversation(id:String) = tx {
        UUID.fromString(id)
        saveSettings(settings.copy().put("conversationID",id))
    }
    suspend fun deleteConversation(id:String) = tx {
        UUID.fromString(id)
        for (suffix in listOf(".json.tmp", ".map.json.tmp", ".json", ".map.json")) files.remove("conversations/$id$suffix")
    }
    suspend fun saveConversation(id: String, value: JSONObject) = tx {
        UUID.fromString(id)
        val stored=HelperAttachmentReference.storageCopy(value) as JSONObject
        files.replace("conversations/$id.json", canonical(stored).toByteArray())
    }
    suspend fun conversationAttachmentReferences():Map<String,Set<String>?> = tx {
        fun references(value:Any?):Set<String> = when(value) {
            is JSONObject->buildSet {
                value.stringOrNull(HelperAttachmentReference.ID_KEY)?.let(::add)
                value.keys().forEach {addAll(references(value.get(it)))}
            }
            is JSONArray->value.values().flatMapTo(mutableSetOf()) {references(it)}
            else->emptySet()
        }
        files.names("conversations").mapNotNull {name->
            val id=name.removeSuffix(".json")
            if(!name.endsWith(".json") || name.endsWith(".map.json") || runCatching {UUID.fromString(id)}.isFailure) null
            else files.read("conversations/$name")?.let {bytes->id to runCatching {references(JSONObject(String(bytes)))}.getOrNull()}
        }.toMap()
    }
    suspend fun finishRunAnswer(runID:String,conversationID:String,value:JSONObject,reason:String)=tx {
        val run=runValue(runID);requireOpen(run);UUID.fromString(conversationID)
        files.replace("conversations/$conversationID.json",canonical(HelperAttachmentReference.storageCopy(value)).toByteArray())
        saveAuthority(replaceRun(run.closing(reason,clock.utc())))
    }
    suspend fun peerInstallation(binding: String): String? = tx { settings.optJSONObject("peers")?.stringOrNull(binding) }
    suspend fun learnPeer(installation: String, binding: String) = tx {
        HelperWire.uuid(installation); val peers = settings.optJSONObject("peers")?.copy() ?: JSONObject()
        if (peers.stringOrNull(binding) != installation) saveSettings(settings.copy().put("peers", peers.put(binding, installation)))
    }
    suspend fun cursor(issuer: String, month: String, direction: String,minor:Int=0): Long = tx { settings.optJSONObject("syncCursors")?.stringOrNull((if (minor>=1) "minor1:" else "")+"$direction:$issuer:$month")?.toLong() ?: 0L }
    suspend fun acknowledge(issuer: String, month: String, sequence: Long, direction: String,minor:Int=0) = tx {
        val key = (if (minor>=1) "minor1:" else "")+"$direction:$issuer:$month"; val cursors = settings.optJSONObject("syncCursors")?.copy() ?: JSONObject()
        val current = cursors.stringOrNull(key)?.toLong() ?: 0
        if (direction == "sent" && sequence > highWater) throw HelperFailure(HelperError.INVALID)
        if (sequence > current || direction == "sent" && sequence < current) saveSettings(settings.copy().put("syncCursors", cursors.put(key, sequence.toString())))
    }
    suspend fun acceptChange(row: JSONObject): JSONObject = tx {
        val id = row.getString("operationID"); val prior = journal[id]
        if (prior != null) { if (!same(prior.get("request"), row.get("request"))) throw HelperFailure(HelperError.CONFLICT); prior.copy() }
        else { append(row, "journal.jsonl"); journal[id] = row.copy(); row.copy() }
    }
    suspend fun correspondence(id: String): MutableMap<String, String> = tx {
        UUID.fromString(id); val value = files.read("conversations/$id.map.json")?.let { JSONObject(String(it)) } ?: JSONObject()
        value.keys().asSequence().associateWith { value.getString(it) }.toMutableMap()
    }
    suspend fun saveCorrespondence(id: String, map: Map<String, String>) = tx {
        UUID.fromString(id); files.replace("conversations/$id.map.json", canonical(JSONObject(map)).toByteArray())
    }
    suspend fun questionUsage(): List<JSONObject> = tx {
        ledger.values.map { it.getJSONObject("event") }.filter { it.has("reservedNanoUSD") }.groupBy { it.getString("questionID") }.map { (id,attempts) ->
            fun summary(rows:List<JSONObject>):JSONObject {
                var charged=0L;var reserved=0L;var known=true;val usage=mutableMapOf<String,Long>()
                for (attempt in rows) {
                    val settlement=ledger[attempt.getString("attemptID")+":settle"]?.getJSONObject("event")
                    if (settlement==null) {reserved+=attempt.uint("reservedNanoUSD");known=false} else {
                        charged+=settlement.uint("chargedNanoUSD")
                        for (key in listOf("input","cached","write30m","write12h","output","reasoning")) usage[key]=(usage[key] ?: 0)+(settlement.optJSONObject("usage")?.getLong(key) ?: 0)
                    }
                }
                return obj("attempts" to rows.size,"chargedNanoUSD" to charged.toString(),"reservedNanoUSD" to reserved.toString(),"usageKnown" to known,"usage" to JSONObject(usage))
            }
            val total=summary(attempts);val helper=attempts.filter {it.getString("purpose")!="judge"};val judge=attempts.filter {it.getString("purpose")=="judge"};val primary=helper.firstOrNull() ?: attempts[0]
            obj("questionID" to id,"purpose" to primary.get("purpose"),"billings" to JSONArray(attempts.map(::billing).toSet().sorted()),"askedBy" to askedBy(primary),"model" to primary.get("model"),"effort" to primary.get("effort"),
                "attempts" to total.get("attempts"),"admittedAtUtcMs" to attempts.minOf {it.uint("admittedAtUtcMs")}.toString(),"chargedNanoUSD" to total.get("chargedNanoUSD"),"reservedNanoUSD" to total.get("reservedNanoUSD"),
                "usageKnown" to total.get("usageKnown"),"usage" to total.get("usage"),"usageByPurpose" to obj("helper" to summary(helper),"judge" to summary(judge)))
        }.sortedByDescending {it.uint("admittedAtUtcMs")}
    }
    private var lastExchangeResult:Pair<String,Boolean>? = null
    suspend fun noteExchangeResult(completed:Boolean) = tx { lastExchangeResult=clock.month() to completed }
    suspend fun spendSummary(peerConnected:Boolean=false,peerSupportsSync:Boolean=false): JSONObject = tx {
            val lifetime = lifetimeTotal()
            val month = clock.month()
            val finished=settings.getJSONObject("exchanges").has(month) && lastExchangeResult==(month to true)
            val mode=if (peerConnected && !peerSupportsSync) "peerOutdated" else if (peerConnected && peerSupportsSync && finished) "shared" else "offline"
            val pending = ledger.values.map { it.getJSONObject("event") }.filter { it.has("reservedNanoUSD") && !ledger.containsKey(it.getString("attemptID")+":settle") }
            val monthReserved = pending.filter { it.getString("month") == month }.sumOf { it.uint("reservedNanoUSD") }
            val lifetimeReserved = pending.sumOf { it.uint("reservedNanoUSD") }
            obj("month" to month,"planQuestionsThisMonth" to ledger.values.map {it.getJSONObject("event")}.filter {it.has("reservedNanoUSD") && billing(it)=="chatgptPlan" && it.getString("month")==month}.map {it.getString("questionID")}.toSet().size, "budgetMode" to mode,"budgetRemainingNanoUSD" to available(month,mode=="shared").toString(), "chargedNanoUSD" to (total(month)-monthReserved).toString(), "reservedNanoUSD" to monthReserved.toString(), "appChargedNanoUSD" to (lifetime-lifetimeReserved).toString(), "appReservedNanoUSD" to lifetimeReserved.toString())
    }
    suspend fun questionCost(id: String): JSONObject {
        val row = questionUsage().firstOrNull { it.getString("questionID") == id }
        val charged = row?.uint("chargedNanoUSD") ?: 0; val reserved = row?.uint("reservedNanoUSD") ?: 0
        return obj("spentNanoUSD" to charged.toString(), "reservedNanoUSD" to reserved.toString(), "certainty" to if (reserved > 0) "reserved" else "settled")
    }
    suspend fun issuedHead() = tx { highWater }
    suspend fun lifetimeContribution() = tx { lifetimeTotal() }
    private fun lifetimeTotal(): Long {
        val present = ledger.values.map { it.getJSONObject("event").let { e -> e.getString("issuer")+":"+e.getString("month") } }.toSet()
        val retired = settings.optJSONObject("retiredContributions") ?: JSONObject()
        return total() + retired.keys().asSequence().filter { it !in present }.sumOf { retired.uint(it) }
    }
    suspend fun prune(starting:Boolean=false):List<String> = tx {
        val deletedConversations=mutableListOf<String>()
        val now = clock.utc()
        val cutoff = java.time.Instant.ofEpochMilli(now).atZone(java.time.ZoneOffset.UTC).minusMonths(13).let { "%04d-%02d".format(it.year, it.monthValue) }
        val totals = mutableMapOf<String, MutableMap<String, Long>>()
        val unresolved = mutableSetOf<String>()
        for (row in ledger.values) {
            val event = row.getJSONObject("event")
            val month = event.getString("month")
            if (month >= cutoff || month in unresolved) continue
            val id = event.getString("attemptID")
            if ("$id:reserve" !in ledger || "$id:settle" !in ledger) {
                unresolved += month
                totals.remove(month)
                continue
            }
            val issuers = totals.getOrPut(month) { mutableMapOf() }
            val issuer = event.getString("issuer")
            issuers[issuer] = (issuers[issuer] ?: 0L) + contribution(event)
        }
        if (totals.isNotEmpty()) {
            val retired = settings.optJSONObject("retiredContributions")?.copy() ?: JSONObject()
            for ((month, issuers) in totals) for ((issuer, amount) in issuers) {
                retired.put("$issuer:$month", amount.toString())
            }
            saveSettings(settings.copy().put("issuedHighWater", highWater.toString()).put("retiredContributions", retired))
            val retained = ledger.values.filter { it.getJSONObject("event").getString("month") !in totals }.sortedBy { it.uint("sequence") }
            rewrite(retained, "ledger.jsonl"); ledger.clear(); retained.forEach { ledger[it.getJSONObject("event").getString("id")] = it }
        }
        val questions = ledger.values.mapNotNull { it.getJSONObject("event").stringOrNull("questionID") }.toSet()
        settings.optJSONObject("questionCaps")?.let { previous ->
            val caps = previous.copy(); caps.keys().asSequence().filter { it !in questions }.toList().forEach(caps::remove)
            if (!same(caps, previous)) saveSettings(settings.copy().put("questionCaps", caps))
        }
        val expired = journal.values.filter { it.uint("acceptedAtUtcMs") < now - 90 * 86_400_000L }.map { it.getString("operationID") }.toSet()
        if (expired.isNotEmpty()) { rewrite(lines("journal.jsonl").filter { it.getString("operationID") !in expired }, "journal.jsonl"); expired.forEach(journal::remove) }
        val stopped = peerCancellations.values.filter { it.uint("cancelledAtUtcMs") < now - 90 * 86_400_000L }
        if (stopped.isNotEmpty()) {
            rewrite(peerCancellations.values - stopped.toSet(), "peer-cancellations.jsonl")
            stopped.forEach { peerCancellations.remove(it.getString("operationID")) }
        }
        val names = files.names("conversations").toSet()
        if (starting) names.filter { it.endsWith(".map.json") && it.removeSuffix(".map.json") + ".json" !in names }.forEach { files.remove("conversations/$it") }
        for (name in names.filter { it.endsWith(".json") && !it.endsWith(".map.json") }) {
            val updated = runCatching { JSONObject(String(files.read("conversations/$name")!!)).uint("updatedAtUtcMs") }.getOrNull() ?: files.modifiedAt("conversations/$name") ?: continue
            if (updated < now - 30 * 86_400_000L) {
                files.remove("conversations/$name");files.remove("conversations/"+name.removeSuffix(".json")+".map.json")
                deletedConversations+=name.removeSuffix(".json")
            }
        }
        deletedConversations
    }
    private fun rewrite(rows: List<JSONObject>, file: String) {
        try { files.replace(file, rows.joinToString("") { canonical(it)+"\n" }.toByteArray()) }
        catch (_: Exception) { failed = true; throw HelperFailure(HelperError.STORE_ERROR) }
    }
    suspend fun catalog() = tx { files.read("catalog.json")?.let { JSONObject(String(it)) } }
    suspend fun saveCatalog(value: JSONObject) = tx { files.replace("catalog.json", canonical(value).toByteArray()) }
    companion object {
        private fun validateChange(row: JSONObject, previous: JSONObject?) {
            try {
                val required=listOf("v","operationID","originInstallationID","targetInstallationID","peerBinding","target","request","conversationID","answerID","proposalID","mode","autoSlot","actionID","canonicalGroups","value","before","observedAfter","state","completion","verification","acceptedAtUtcMs","startedAtUtcMs","resultAtUtcMs","rollback","undoOf","errorCode")
                require(required.all(row::has) && row.longOrNull("v")==1L && row.optJSONObject("request")!=null)
                row.uint("acceptedAtUtcMs");require(row.getString("mode") in setOf("manual","auto","undo","autoUndo"))
                val groups=row.getJSONArray("canonicalGroups").values();require(groups.isNotEmpty() && groups.all { it is String })
                listOf("operationID","originInstallationID","targetInstallationID").forEach { HelperWire.uuid(row.get(it)) }
                listOf("conversationID","answerID","undoOf","undoneBy").filter { row.has(it) && !row.isNull(it) }.forEach { HelperWire.uuid(row.get(it)) }
                val target=row.getJSONObject("target");require(target.get("installation")==row.get("targetInstallationID") && target.get("peerBinding")==row.get("peerBinding") && target.get("device") is String)
                if (!row.isNull("autoSlot")) require(row.longOrNull("autoSlot") in 0L..2L)
                listOf("startedAtUtcMs","appliedAtUtcMs","resultAtUtcMs").filter { row.has(it) && !row.isNull(it) }.forEach { row.uint(it) }
                listOf("before","intendedAfter","observedAfter").filter { row.has(it) && !row.isNull(it) }.forEach {
                    val bundle=row.getJSONObject(it);require(bundle.longOrNull("schemaVersion")==1L && bundle.get("groupID") is String && bundle.getString("groupID").isNotEmpty() && bundle.get("values") is JSONObject)
                    require(bundle.isNull("ownerRevision") || bundle.get("ownerRevision") is String)
                }
                val rollback=row.optJSONObject("rollback")
                if (!row.isNull("rollback")) {
                    require(rollback!=null && rollback.get("eligible") is Boolean && rollback.get("connectedBefore") is Boolean && rollback.get("peerBinding") is String && rollback.get("bootID") is String && rollback.get("state") is String)
                    rollback.uint("deadlineUtcMs");rollback.uint("monotonicDeadlineMs")
                }
                val receipt=JSONObject();listOf("operationID","state","completion","verification","actionID","resultAtUtcMs","errorCode").forEach { receipt.put(it,row.get(it)) }
                if(row.has("peerRunID") && receipt.getString("state") in setOf("refusedBeforeStart","cancelledBeforeStart","cancelling","needsUser")) receipt.put("state","failed")
                receipt.put("observedAfter",JSONObject.NULL).put("undoAvailable",false).put("rollbackState",rollback?.get("state") ?: JSONObject.NULL)
                HelperWire.receipt(receipt)
                if (previous!=null) require(listOf("originInstallationID","targetInstallationID","peerBinding","target","actionID","mode","undoOf").all { same(previous.get(it),row.get(it)) })
            } catch (_: Exception) { throw HelperFailure(HelperError.CORRUPT_STORE) }
        }
        fun billing(event:JSONObject)=event.stringOrNull("billing") ?: "apiKey"
        fun askedBy(event:JSONObject)=event.stringOrNull("askedBy") ?: event.getString("issuer")
        private fun validateLedgerFields(row: JSONObject) {
            try {
                HelperWire.closed(row, "sequence", "event"); require(row.uint("sequence") > 0)
                val e = row.getJSONObject("event"); val id = e.getString("id"); val attempt = e.getString("attemptID")
                HelperWire.uuid(attempt); HelperWire.uuid(e.get("issuer")); HelperWire.month(e.getString("month")); require(e.getInt("v") == 1); HelperWire.bounded(e.get("rateVersion"))
                val plan=billing(e)=="chatgptPlan"
                require(billing(e) in listOf("apiKey","chatgptPlan"))
                if (e.has("billing")) require(e.get("billing") is String)
                if (e.has("askedBy")) HelperWire.uuid(e.get("askedBy"))
                val fields=e.copy().apply {remove("billing");remove("askedBy");if (id.endsWith(":settle")) remove("purpose")}
                if (id == "$attempt:reserve") {
                    HelperWire.closed(fields, "v", "id", "attemptID", "issuer", "month", "questionID", "conversationID", "purpose", "admittedAtUtcMs", "model", "effort", "tier", "rateVersion", "rateSnapshot", "maxOutputTokens", "inputBound", "inputBoundProven", "reservedNanoUSD")
                    HelperWire.uuid(e.get("questionID")); HelperWire.uuid(e.get("conversationID")); HelperWire.bounded(e.get("model")); if (!e.isNull("effort")) HelperWire.bounded(e.get("effort"))
                    require(e.getString("purpose") in HELPER_PURPOSES && e.get("inputBoundProven") is Boolean)
                    e.uint("admittedAtUtcMs");e.uint("reservedNanoUSD");require(e.getLong("inputBound") in 0..HelperLimits.INPUT_TOKENS)
                    if (plan) require(e.uint("reservedNanoUSD")==0L && e.isNull("maxOutputTokens") && e.isNull("tier") && e.isNull("rateSnapshot") && e.getString("rateVersion")=="chatgptPlan")
                    else {
                        require(e.getLong("maxOutputTokens")>=4000 && e.getString("tier")=="default")
                        val rate=e.getJSONObject("rateSnapshot");HelperMoney.rates(rate,e.getLong("inputBound"));require(rate.getString("id")==e.getString("model") && rate.getString("tier")=="default")
                    }
                } else if (id == "$attempt:settle") {
                    HelperWire.closed(fields, "v", "id", "attemptID", "issuer", "month", "responseID", "finishedAtUtcMs", "outcome", "responseModel", "responseTier", "usage", "chargedNanoUSD", "rateVersion")
                    e.uint("chargedNanoUSD"); e.uint("finishedAtUtcMs"); require(e.getString("outcome") in setOf("completed", "incomplete", "refused", "failed", "rejectedBeforeGeneration"))
                    listOf("responseID", "responseModel", "responseTier").filter { !e.isNull(it) }.forEach { HelperWire.bounded(e.get(it)) }
                    if (plan) require(e.uint("chargedNanoUSD")==0L)
                    if (e.has("purpose")) require(e.getString("purpose") in HELPER_PURPOSES)
                    if (e.isNull("usage")) require(plan || (e.getString("outcome") == "rejectedBeforeGeneration" && e.uint("chargedNanoUSD") == 0L))
                    else {
                        val u = e.getJSONObject("usage"); HelperWire.closed(u, "input", "cached", "write30m", "write12h", "output", "reasoning",*(if(u.has("webSearchCalls")) arrayOf("webSearchCalls") else emptyArray()))
                        require(u.keys().asSequence().all { u.get(it) is Number && u.getLong(it) in 0..10000000 })
                        require(u.getLong("cached") + u.getLong("write30m") + u.getLong("write12h") <= u.getLong("input") && u.getLong("reasoning") <= u.getLong("output"))
                    }
                } else error("record")
            } catch (_: Exception) { throw HelperFailure(HelperError.CORRUPT_STORE) }
        }
        private fun validatePair(a: JSONObject, b: JSONObject) {
            if (listOf("issuer", "month", "rateVersion").any { !same(a.get(it), b.get(it)) } || billing(a)!=billing(b) || (a.has("askedBy") && b.has("askedBy") && askedBy(a)!=askedBy(b))) throw HelperFailure(HelperError.CORRUPT_STORE)
            val reserve = if (a.has("reservedNanoUSD")) a else b; val settle = if (a.has("chargedNanoUSD")) a else b
            if (settle.has("purpose") && !same(settle.get("purpose"),reserve.get("purpose"))) throw HelperFailure(HelperError.CORRUPT_STORE)
            if (billing(a)=="chatgptPlan") {if (reserve.uint("reservedNanoUSD")!=0L || settle.uint("chargedNanoUSD")!=0L) throw HelperFailure(HelperError.CORRUPT_STORE);return}
            if (!settle.isNull("usage")) {
                val u = settle.getJSONObject("usage"); val usage = HelperUsage(u.getLong("input"), u.getLong("cached"), u.getLong("write30m"), u.getLong("write12h"), u.getLong("output"), u.getLong("reasoning"),u.optLong("webSearchCalls"))
                if (settle.getString("responseTier") != "default" || HelperMoney.cost(usage, reserve.getJSONObject("rateSnapshot")) != settle.uint("chargedNanoUSD")) throw HelperFailure(HelperError.CORRUPT_STORE)
            }
        }
        fun validateSettings(shared: JSONObject) {
            val legacy=setOf("monthlyLimit","perQuestionCap","applyMode","defaultModelEffort","logWindow")
            require(shared.keySet().containsAll(legacy) && shared.keySet().all {it in legacy+setOf("credentialOrder","webSearchEnabled")})
            if (shared.has("credentialOrder")) require(shared.getJSONObject("credentialOrder").getString("value") in listOf("plan","apiKey"))
            if (shared.has("webSearchEnabled")) require(shared.getJSONObject("webSearchEnabled").get("value") is Boolean)
            shared.keys().forEach { key -> shared.getJSONObject(key).let { HelperWire.closed(it, "stamp", "value", "editedAtUtcMs"); HelperWire.closed(it.getJSONObject("stamp"), "counter", "writer"); it.getJSONObject("stamp").uint("counter"); HelperWire.uuid(it.getJSONObject("stamp").get("writer")); it.uint("editedAtUtcMs") } }
            shared.getJSONObject("monthlyLimit").uint("value"); shared.getJSONObject("perQuestionCap").uint("value")
            require(shared.getJSONObject("applyMode").getString("value") in listOf("suggestOnly", "auto"))
            require(shared.getJSONObject("logWindow").getString("value") in listOf("30m", "2h", "today"))
            val pair = shared.getJSONObject("defaultModelEffort").getJSONObject("value")
            require(pair.getString("model").toByteArray().size <= 128 && pair.getString("effort").toByteArray().size <= 128)
        }
    }
}
