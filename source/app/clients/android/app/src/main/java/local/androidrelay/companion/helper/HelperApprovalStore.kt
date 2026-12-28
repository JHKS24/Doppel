package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject

private fun approvalCheck(condition:Boolean, code:HelperError=HelperError.INVALID) {if(!condition) throw HelperFailure(code)}

internal enum class HelperEffectiveMode(val wire:String) { SUGGEST_ONLY("suggestOnly"), AUTO("auto"), FULL_AUTHORITY("fullAuthority") }
internal enum class HelperApprovalMode(val wire:String) { ASK_EACH_TIME("askEachTime"), JUDGE("judge") }
internal enum class HelperAuthorityEvent { STOP, SIGN_IN, SIGN_OUT, ACCOUNT_CHANGE, KEY_SET, KEY_REMOVAL }
internal data class HelperEpochs(val authorityEpoch:Long=0,val stopEpoch:Long=0,val credentialEpoch:Long=0) {
    fun json()=obj("authorityEpoch" to authorityEpoch,"stopEpoch" to stopEpoch,"credentialEpoch" to credentialEpoch)
    companion object {
        fun parse(v:JSONObject):HelperEpochs {
            HelperWire.closed(v,"authorityEpoch","stopEpoch","credentialEpoch")
            return HelperEpochs(v.getLong("authorityEpoch"),v.getLong("stopEpoch"),v.getLong("credentialEpoch")).also {
                approvalCheck(it.authorityEpoch>=0 && it.stopEpoch>=0 && it.credentialEpoch>=0)
            }
        }
    }
}
internal data class HelperOutputLimits(val collectedBytes:Long=65_536,val resultBytes:Long=16_384) {
    fun json()=obj("collectedBytes" to collectedBytes,"resultBytes" to resultBytes)
    companion object {fun parse(v:JSONObject):HelperOutputLimits {HelperWire.closed(v,"collectedBytes","resultBytes");return HelperOutputLimits(v.getLong("collectedBytes"),v.getLong("resultBytes"))}}
}
internal data class HelperApprovalContext(val executionInstallationID:String,val actualUID:Long,val shellPath:String,val executablePaths:List<String>,
    val sandboxPolicyHash:String?,val workingDirectory:String,val environmentVersion:String,val targetBinding:String,
    val originalCommandDigest:String,val executionPlanDigest:String,val authorityPolicyHash:String,val shellPolicyHash:String,
    val timeoutCeilingMs:Long,val outputLimits:HelperOutputLimits) {
    fun json()=obj("executionInstallationID" to executionInstallationID,"actualUID" to actualUID,"shellPath" to shellPath,
        "executablePaths" to JSONArray(executablePaths),"workingDirectory" to workingDirectory,"environmentVersion" to environmentVersion,
        "targetBinding" to targetBinding,"originalCommandDigest" to originalCommandDigest,"executionPlanDigest" to executionPlanDigest,
        "authorityPolicyHash" to authorityPolicyHash,"shellPolicyHash" to shellPolicyHash,"timeoutCeilingMs" to timeoutCeilingMs,
        "outputLimits" to outputLimits.json()).apply {if(sandboxPolicyHash!=null) put("sandboxPolicyHash",sandboxPolicyHash)}
    fun stableContextDigest():String {
        val value=json().put("timeoutCeilingMs",0L)
        if(environmentVersion=="mac-shell-v2") value.put("workingDirectory","ephemeral:mac-shell-v2")
        return digest(value)
    }
    fun validate(installation:String) {
        approvalCheck(executionInstallationID==installation && actualUID>=0 && shellPath.isNotEmpty() && executablePaths.isNotEmpty() && executablePaths.all {it.isNotEmpty()})
        approvalCheck(workingDirectory.isNotEmpty() && environmentVersion.isNotEmpty() && targetBinding.isNotEmpty() && timeoutCeilingMs in 1..900_000)
        approvalCheck(outputLimits.collectedBytes in 1..65_536 && outputLimits.resultBytes in 1..16_384)
        approvalCheck((listOf(originalCommandDigest,executionPlanDigest,authorityPolicyHash,shellPolicyHash)+listOfNotNull(sandboxPolicyHash)).all {it.matches(Regex("[0-9a-f]{64}"))})
    }
    companion object {fun parse(v:JSONObject)=HelperApprovalContext(v.getString("executionInstallationID"),v.getLong("actualUID"),v.getString("shellPath"),
        v.getJSONArray("executablePaths").values().map {it as String},v.stringOrNull("sandboxPolicyHash"),v.getString("workingDirectory"),
        v.getString("environmentVersion"),v.getString("targetBinding"),v.getString("originalCommandDigest"),v.getString("executionPlanDigest"),
        v.getString("authorityPolicyHash"),v.getString("shellPolicyHash"),v.getLong("timeoutCeilingMs"),HelperOutputLimits.parse(v.getJSONObject("outputLimits")))}
}
internal data class HelperAuthorizationRequest(val context:HelperApprovalContext,val runID:String,val stepID:String,val operationID:String,val deadline:Long,val expiresAt:Long) {
    fun validate() {approvalCheck(runID.isNotEmpty() && stepID.isNotEmpty() && operationID.isNotEmpty() && deadline>0 && expiresAt>0 && expiresAt<=deadline)}
    fun digest(epochs:HelperEpochs)=digest(obj("context" to context.json(),"runID" to runID,"stepID" to stepID,"operationID" to operationID,
        "deadline" to deadline,"expiresAt" to expiresAt,"epochs" to epochs.json()))
}
internal data class AuthorizationUse(val authorizationID:String,val grantID:String?,val grantRevision:Long?,val runID:String,val stepID:String,val operationID:String,
    val executionContextDigest:String,val targetBinding:String,val actualUID:Long,val timeoutCeilingMs:Long,val outputLimits:HelperOutputLimits,
    val deadline:Long,val expiresAt:Long,val authorityEpoch:Long,val stopEpoch:Long,val credentialEpoch:Long,
    val originalCommandDigest:String,val executionPlanDigest:String,val redactedCommandLabel:String,val state:String) {
    val epochs get()=HelperEpochs(authorityEpoch,stopEpoch,credentialEpoch)
    fun json()=obj("authorizationID" to authorizationID,"runID" to runID,"stepID" to stepID,"operationID" to operationID,"executionContextDigest" to executionContextDigest,
        "targetBinding" to targetBinding,"actualUID" to actualUID,"timeoutCeilingMs" to timeoutCeilingMs,"outputLimits" to outputLimits.json(),"deadline" to deadline,"expiresAt" to expiresAt,
        "authorityEpoch" to authorityEpoch,"stopEpoch" to stopEpoch,"credentialEpoch" to credentialEpoch,"originalCommandDigest" to originalCommandDigest,
        "executionPlanDigest" to executionPlanDigest,"redactedCommandLabel" to redactedCommandLabel,"state" to state).apply {
        if(grantID!=null) put("grantID",grantID);if(grantRevision!=null) put("grantRevision",grantRevision)
    }
    companion object {
        fun parse(v:JSONObject):AuthorizationUse {
            HelperWire.closed(v,*(listOf("authorizationID","runID","stepID","operationID","executionContextDigest","targetBinding","actualUID","timeoutCeilingMs","outputLimits","deadline","expiresAt",
                "authorityEpoch","stopEpoch","credentialEpoch","originalCommandDigest","executionPlanDigest","redactedCommandLabel","state")+listOf("grantID","grantRevision").filter(v::has)).toTypedArray())
            approvalCheck(v.getString("state") in listOf("pending","consumed","invalidated","expired"))
            return AuthorizationUse(v.getString("authorizationID"),v.stringOrNull("grantID"),v.longOrNull("grantRevision"),v.getString("runID"),v.getString("stepID"),v.getString("operationID"),
                v.getString("executionContextDigest"),v.getString("targetBinding"),v.getLong("actualUID"),v.getLong("timeoutCeilingMs"),HelperOutputLimits.parse(v.getJSONObject("outputLimits")),
                v.getLong("deadline"),v.getLong("expiresAt"),v.getLong("authorityEpoch"),v.getLong("stopEpoch"),v.getLong("credentialEpoch"),
                v.getString("originalCommandDigest"),v.getString("executionPlanDigest"),v.getString("redactedCommandLabel"),v.getString("state"))
        }
    }
}
internal data class StandingGrant(val grantID:String,val grantRevision:Long,val originalCommandDigest:String,val executionPlanDigest:String,val stableContextDigest:String,
    val authorityPolicyHash:String,val shellPolicyHash:String,val createdAtUtcMs:Long,val revokedAtUtcMs:Long?,val redactedLabel:String) {
    fun json()=obj("grantID" to grantID,"grantRevision" to grantRevision,"originalCommandDigest" to originalCommandDigest,"executionPlanDigest" to executionPlanDigest,
        "stableContextDigest" to stableContextDigest,"authorityPolicyHash" to authorityPolicyHash,"shellPolicyHash" to shellPolicyHash,"createdAtUtcMs" to createdAtUtcMs,"redactedLabel" to redactedLabel)
        .apply {if(revokedAtUtcMs!=null) put("revokedAtUtcMs",revokedAtUtcMs)}
    companion object {
        fun parse(v:JSONObject):StandingGrant {
            HelperWire.closed(v,*(listOf("grantID","grantRevision","originalCommandDigest","executionPlanDigest","stableContextDigest","authorityPolicyHash","shellPolicyHash","createdAtUtcMs","redactedLabel")+if(v.has("revokedAtUtcMs")) listOf("revokedAtUtcMs") else emptyList()).toTypedArray())
            return StandingGrant(v.getString("grantID"),v.getLong("grantRevision"),v.getString("originalCommandDigest"),v.getString("executionPlanDigest"),v.getString("stableContextDigest"),
                v.getString("authorityPolicyHash"),v.getString("shellPolicyHash"),v.getLong("createdAtUtcMs"),v.longOrNull("revokedAtUtcMs"),v.getString("redactedLabel"))
        }
    }
}
internal data class HelperGrantDisplay(val executionInstallationID:String,val redactedDeviceLabel:String,val redactedTargetLabel:String?) {
    fun json()=obj("executionInstallationID" to executionInstallationID,"redactedDeviceLabel" to redactedDeviceLabel).apply {if(redactedTargetLabel!=null) put("redactedTargetLabel",redactedTargetLabel)}
    companion object {
        fun parse(v:JSONObject):HelperGrantDisplay {
            HelperWire.closed(v,*(listOf("executionInstallationID","redactedDeviceLabel")+if(v.has("redactedTargetLabel")) listOf("redactedTargetLabel") else emptyList()).toTypedArray())
            return HelperGrantDisplay(v.getString("executionInstallationID"),v.getString("redactedDeviceLabel"),v.stringOrNull("redactedTargetLabel"))
        }
    }
}
internal data class HelperGrantListItem(val grant:StandingGrant,val display:HelperGrantDisplay,val matchesCurrentPolicies:Boolean)
internal data class HelperLocalAuthority(val fullAuthority:Boolean,val shellEnabled:Boolean,val epochs:HelperEpochs,val effectiveMode:HelperEffectiveMode,val resetNoticePending:Boolean,
    val approvalMode:HelperApprovalMode=HelperApprovalMode.ASK_EACH_TIME,val judgeModel:String?=null,val judgeEffort:String?=null) {
    val effectiveShellEnabled get()=fullAuthority && shellEnabled
}

internal data class HelperApprovalState(val fullAuthority:Boolean=false,val shellEnabled:Boolean=false,val epochs:HelperEpochs=HelperEpochs(),
    val approvalMode:HelperApprovalMode=HelperApprovalMode.ASK_EACH_TIME,val judgeModel:String?=null,val judgeEffort:String?=null,
    val uses:List<AuthorizationUse> = emptyList(),val grants:List<StandingGrant> = emptyList(),val grantDisplays:Map<String,HelperGrantDisplay> = emptyMap(),
    val runs:List<HelperRunRecord> = emptyList()) {
    fun json()=obj("schemaVersion" to 2,"fullAuthority" to fullAuthority,"shellEnabled" to shellEnabled,"epochs" to epochs.json(),
        "approvalMode" to approvalMode.wire,"judgeModel" to judgeModel,"judgeEffort" to judgeEffort,
        "uses" to JSONArray(uses.map {it.json()}),"grants" to JSONArray(grants.map {it.json()}),"grantDisplays" to JSONObject(grantDisplays.mapValues {it.value.json()}),"runs" to JSONArray(runs.map {it.json()}))
    fun snapshot(applyMode:String,resetNoticePending:Boolean=false)=HelperLocalAuthority(fullAuthority,shellEnabled,epochs,if(fullAuthority) HelperEffectiveMode.FULL_AUTHORITY else if(applyMode=="auto") HelperEffectiveMode.AUTO else HelperEffectiveMode.SUGGEST_ONLY,resetNoticePending,approvalMode,judgeModel,judgeEffort)
    private fun invalidated()=copy(uses=uses.map {if(it.state=="pending") it.copy(state="invalidated") else it})
    fun setSwitch(authority:Boolean=fullAuthority,shell:Boolean=shellEnabled):HelperApprovalState {
        val changed=(if(authority!=fullAuthority) 1 else 0)+(if(shell!=shellEnabled) 1 else 0)
        if(changed==0) return this
        val stops=(if(!authority && fullAuthority) 1 else 0)+(if(!shell && shellEnabled) 1 else 0)
        return copy(fullAuthority=authority,shellEnabled=shell,epochs=epochs.copy(authorityEpoch=epochs.authorityEpoch+changed,stopEpoch=epochs.stopEpoch+stops)).invalidated()
    }
    fun setApproval(mode:HelperApprovalMode=approvalMode,model:String?=judgeModel,effort:String?=judgeEffort):HelperApprovalState {
        approvalCheck(model==null || model.isNotBlank() && model.toByteArray().size<=128)
        approvalCheck(effort==null || effort.isNotBlank() && effort.toByteArray().size<=64)
        approvalCheck(mode!=HelperApprovalMode.JUDGE || model!=null,HelperError.FORBIDDEN)
        if(mode==approvalMode && model==judgeModel && effort==judgeEffort) return this
        return copy(approvalMode=mode,judgeModel=model,judgeEffort=effort,
            epochs=epochs.copy(authorityEpoch=epochs.authorityEpoch+1)).invalidated()
    }
    fun event(event:HelperAuthorityEvent):HelperApprovalState {
        val stop=event in listOf(HelperAuthorityEvent.STOP,HelperAuthorityEvent.SIGN_OUT,HelperAuthorityEvent.KEY_REMOVAL)
        return copy(epochs=epochs.copy(stopEpoch=epochs.stopEpoch+if(stop) 1 else 0,credentialEpoch=epochs.credentialEpoch+if(event!=HelperAuthorityEvent.STOP) 1 else 0)).invalidated()
    }
    fun createGrant(context:HelperApprovalContext,label:String,display:HelperGrantDisplay,id:String,now:Long):Pair<HelperApprovalState,StandingGrant> {
        approvalCheck(display.executionInstallationID==context.executionInstallationID)
        approvalCheck(fullAuthority && shellEnabled && grants.none {it.grantID==id} && matchingGrant(context)==null,HelperError.FORBIDDEN)
        val grant=StandingGrant(id,1,context.originalCommandDigest,context.executionPlanDigest,context.stableContextDigest(),context.authorityPolicyHash,context.shellPolicyHash,now,null,label)
        return copy(grants=grants+grant,grantDisplays=grantDisplays+(id to display)) to grant
    }
    fun revoke(ids:Set<String>,now:Long):HelperApprovalState {
        if(grants.none {it.grantID in ids && it.revokedAtUtcMs==null}) return this
        return copy(grants=grants.map {if(it.grantID in ids && it.revokedAtUtcMs==null) it.copy(revokedAtUtcMs=now,grantRevision=it.grantRevision+1) else it},
            epochs=epochs.copy(stopEpoch=epochs.stopEpoch+1)).invalidated()
    }
    fun matchingGrant(context:HelperApprovalContext,id:String?=null):StandingGrant? {
        val key=context.stableContextDigest()
        return grants.firstOrNull {(id==null || it.grantID==id) && it.revokedAtUtcMs==null && it.stableContextDigest==key && it.originalCommandDigest==context.originalCommandDigest && it.executionPlanDigest==context.executionPlanDigest && it.authorityPolicyHash==context.authorityPolicyHash && it.shellPolicyHash==context.shellPolicyHash}
    }
    fun authorize(request:HelperAuthorizationRequest,grantID:String?,label:String,id:String,now:Long):Pair<HelperApprovalState,AuthorizationUse> {
        request.validate()
        approvalCheck(fullAuthority && shellEnabled && uses.none {it.authorizationID==id},HelperError.FORBIDDEN)
        val grant=grantID?.let {matchingGrant(request.context,it).also {approvalCheck(it!=null,HelperError.FORBIDDEN)}}
        val c=request.context
        val use=AuthorizationUse(id,grant?.grantID,grant?.grantRevision,request.runID,request.stepID,request.operationID,request.digest(epochs),c.targetBinding,c.actualUID,
            c.timeoutCeilingMs,c.outputLimits,request.deadline,request.expiresAt,epochs.authorityEpoch,epochs.stopEpoch,epochs.credentialEpoch,c.originalCommandDigest,c.executionPlanDigest,label,"pending")
        return copy(uses=uses+use) to use
    }
    fun consume(id:String,request:HelperAuthorizationRequest,now:Long):Pair<HelperApprovalState,AuthorizationUse> {
        request.validate();approvalCheck(fullAuthority && shellEnabled,HelperError.FORBIDDEN)
        val use=uses.firstOrNull {it.authorizationID==id} ?: throw HelperFailure(HelperError.FORBIDDEN)
        approvalCheck(use.state=="pending" && use.epochs==epochs && use.executionContextDigest==request.digest(epochs),HelperError.FORBIDDEN)
        if(use.grantID!=null) {val grant=matchingGrant(request.context,use.grantID);approvalCheck(grant!=null && grant.grantRevision==use.grantRevision,HelperError.FORBIDDEN)}
        val consumed=use.copy(state="consumed")
        return copy(uses=uses.map {if(it.authorizationID==id) consumed else it}) to consumed
    }
    companion object {
        const val FILE_NAME="local-authority.json"
        fun read(bytes:ByteArray?,now:Long=System.currentTimeMillis(),uuid:()->String={java.util.UUID.randomUUID().toString()}):HelperApprovalState {
            if(bytes==null) return HelperApprovalState()
            val v=JSONObject(String(bytes,Charsets.UTF_8));val version=v.getInt("schemaVersion")
            val settings=if(version>=2) listOf("approvalMode","judgeModel","judgeEffort") else emptyList()
            HelperWire.closed(v,*(listOf("schemaVersion","fullAuthority","shellEnabled","epochs","uses","grants","grantDisplays")+settings+if(v.has("runs")) listOf("runs") else emptyList()).toTypedArray())
            approvalCheck(version in 1..2 && v.get("fullAuthority") is Boolean && v.get("shellEnabled") is Boolean)
            val uses=v.getJSONArray("uses").values().map {AuthorizationUse.parse(it as JSONObject)}
            val grants=v.getJSONArray("grants").values().map {StandingGrant.parse(it as JSONObject)}
            val displays=v.getJSONObject("grantDisplays").keySet().associateWith {HelperGrantDisplay.parse(v.getJSONObject("grantDisplays").getJSONObject(it))}
            approvalCheck(uses.map {it.authorizationID}.toSet().size==uses.size && grants.map {it.grantID}.toSet().size==grants.size && displays.keys==grants.map {it.grantID}.toSet())
            val rawRuns=if(v.has("runs")) v.getJSONArray("runs").values() else emptyList()
            val runs=HelperRunRecord.readRows(rawRuns,now,uuid)
            val mode=if(version>=2) HelperApprovalMode.entries.singleOrNull {it.wire==v.getString("approvalMode")} ?: throw HelperFailure(HelperError.INVALID) else HelperApprovalMode.ASK_EACH_TIME
            val model=if(version>=2) v.stringOrNull("judgeModel") else null
            val effort=if(version>=2) v.stringOrNull("judgeEffort") else null
            approvalCheck(mode!=HelperApprovalMode.JUDGE || model!=null)
            return HelperApprovalState(v.getBoolean("fullAuthority"),v.getBoolean("shellEnabled"),HelperEpochs.parse(v.getJSONObject("epochs")),mode,model,effort,uses,grants,displays,runs)
        }
    }
}
