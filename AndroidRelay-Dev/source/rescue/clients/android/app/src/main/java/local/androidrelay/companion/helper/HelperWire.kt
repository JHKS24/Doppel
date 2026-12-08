package local.androidrelay.companion.helper

import org.json.JSONObject
import java.util.UUID

class HelperWireRequest(val value: JSONObject) { init { HelperWire.request(value) } }
class HelperWireReply(val value: JSONObject) { init { HelperWire.reply(value) } }
internal object HelperWire {
    private val shapes = JSONObject("""{"state":{"type":"object","properties":{"source":{"type":"string","enum":["mac","phone"]},"observedAtUtcMs":{"type":"string"},"appVersion":{"type":"string"},"osVersion":{"anyOf":[{"type":"string"},{"type":"null"}]},"connectionPhase":{"anyOf":[{"type":"string"},{"type":"null"}]},"activeRoutes":{"type":"array","items":{"type":"string"},"maxItems":8},"peerLive":{"type":"boolean"},"connectionIntended":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"pausedUntilUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"offUntilUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"debugging":{"anyOf":[{"type":"object","properties":{"usb":{"type":"boolean"},"wireless":{"type":"boolean"},"requestedUSB":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"requestedWireless":{"anyOf":[{"type":"boolean"},{"type":"null"}]}},"required":["usb","wireless","requestedUSB","requestedWireless"],"additionalProperties":false},{"type":"null"}]},"permissions":{"type":"object","properties":{"developerMode":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"debugWriteGranted":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"paired":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"notificationAccess":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"notificationFeatureEnabled":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"screenGuardGranted":{"anyOf":[{"type":"boolean"},{"type":"null"}]}},"required":["developerMode","debugWriteGranted","paired","notificationAccess","notificationFeatureEnabled","screenGuardGranted"],"additionalProperties":false},"readiness":{"type":"object","properties":{"shellReady":{"anyOf":[{"type":"boolean"},{"type":"null"}]},"notificationsConnected":{"anyOf":[{"type":"boolean"},{"type":"null"}]}},"required":["shellReady","notificationsConnected"],"additionalProperties":false},"screen":{"anyOf":[{"type":"object","properties":{"requested":{"type":"boolean"},"firstFrame":{"type":"boolean"},"preparationStage":{"anyOf":[{"type":"string"},{"type":"null"}]},"errorCode":{"anyOf":[{"type":"string"},{"type":"null"}]}},"required":["requested","firstFrame","preparationStage","errorCode"],"additionalProperties":false},{"type":"null"}]}},"required":["source","observedAtUtcMs","appVersion","osVersion","connectionPhase","activeRoutes","peerLive","connectionIntended","pausedUntilUtcMs","offUntilUtcMs","debugging","permissions","readiness","screen"],"additionalProperties":false},"event":{"type":"object","properties":{"id":{"type":"string"},"source":{"type":"string","enum":["mac","phone"]},"segment":{"type":"integer"},"code":{"type":"integer"},"firstUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"lastUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"count":{"type":"integer","minimum":1},"timeQuality":{"type":"string","enum":["anchored","uncertain"]}},"required":["id","source","segment","code","firstUtcMs","lastUtcMs","count","timeQuality"],"additionalProperties":false},"coverage":{"type":"object","properties":{"requestedStart":{"type":"string"},"requestedEnd":{"type":"string"},"oldestKnownUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"overwrittenCount":{"type":"integer","minimum":0},"timeQuality":{"type":"string","enum":["anchored","uncertain"]},"truncated":{"type":"boolean"}},"required":["requestedStart","requestedEnd","oldestKnownUtcMs","overwrittenCount","timeQuality","truncated"],"additionalProperties":false},"change":{"type":"object","properties":{"operationID":{"type":"string"},"actionID":{"type":"string"},"startedAtUtcMs":{"anyOf":[{"type":"string"},{"type":"null"}]},"state":{"type":"string","enum":["accepted","prepared","applying","applied","noOp","conflict","failed","unknown","reverted"]},"verification":{"type":"string","enum":["notRequested","pending","passed","timedOut","unavailable"]}},"required":["operationID","actionID","startedAtUtcMs","state","verification"],"additionalProperties":false},"groups":{"mac.routing":{"type":"object","properties":{"automaticTransport":{"type":"boolean"},"connectionMode":{"type":"string","enum":["local","mobileData"]}},"required":["automaticTransport","connectionMode"],"additionalProperties":false},"mac.screenRoute":{"anyOf":[{"type":"object","properties":{"network":{"type":"string"},"present":{"type":"boolean"},"transport":{"anyOf":[{"type":"string","enum":["automatic","realtime","directStream","relay"]},{"type":"null"}]}},"required":["network","present","transport"],"additionalProperties":false},{"type":"object","properties":{"transport":{"type":"string","enum":["automatic","realtime","directStream","relay"]},"choices":{"type":"array","items":{"type":"object","properties":{"network":{"type":"string"},"transport":{"type":"string","enum":["automatic","realtime","directStream","relay"]}},"required":["network","transport"],"additionalProperties":false},"maxItems":32}},"required":["transport","choices"],"additionalProperties":false}]},"mac.internetQuality":{"type":"object","properties":{"profile":{"type":"string","enum":["automatic","saver","balanced","responsive","quality","custom"]},"size":{"type":"integer"},"bitrate":{"type":"integer"},"fps":{"type":"integer"},"codec":{"type":"string","enum":["h264","h265"]}},"required":["profile","size","bitrate","fps","codec"],"additionalProperties":false},"mac.localQuality":{"type":"object","properties":{"size":{"type":"integer"},"bitrate":{"type":"integer"},"fps":{"type":"integer"},"codec":{"type":"string","enum":["h264","h265"]}},"required":["size","bitrate","fps","codec"],"additionalProperties":false},"mac.clipboard":{"type":"object","properties":{"automatic":{"type":"boolean"},"macToPhone":{"type":"boolean"},"phoneToMac":{"type":"boolean"}},"required":["automatic","macToPhone","phoneToMac"],"additionalProperties":false},"mac.developerScreenMode":{"type":"object","properties":{"value":{"type":"string","enum":["automatic","wirelessADB"]}},"required":["value"],"additionalProperties":false},"mac.idleSleep":{"type":"object","properties":{"value":{"type":"integer"}},"required":["value"],"additionalProperties":false},"mac.loginItem":{"type":"object","properties":{"requestedEnabled":{"type":"boolean"},"status":{"type":"string","enum":["checking","enabled","disabled","requiresApproval","unavailable","failed"]}},"required":["requestedEnabled","status"],"additionalProperties":false},"phone.debugging":{"type":"object","properties":{"usb":{"type":"boolean"},"wireless":{"type":"boolean"},"managed":{"type":"boolean"},"managedValue":{"type":"boolean"},"requestedUSB":{"type":"boolean"},"requestedWireless":{"type":"boolean"},"beforeStop":{"anyOf":[{"type":"string"},{"type":"null"}]}},"required":["usb","wireless","managed","managedValue","requestedUSB","requestedWireless","beforeStop"],"additionalProperties":false},"phone.contentSync":{"type":"object","properties":{"automatic":{"type":"boolean"},"cellular":{"type":"boolean"},"metered":{"type":"boolean"}},"required":["automatic","cellular","metered"],"additionalProperties":false},"phone.wirelessRestoreOnBoot":{"type":"object","properties":{"pairingID":{"type":"string"},"consent":{"type":"boolean"},"boot":{"type":"integer"},"armed":{"type":"boolean"},"pending":{"type":"boolean"},"wifiInterrupted":{"type":"boolean"},"blockedThisBoot":{"type":"boolean"}},"required":["pairingID","consent","boot","armed","pending","wifiInterrupted","blockedThisBoot"],"additionalProperties":false},"mac.autoReconnect":{"type":"object","properties":{"value":{"type":"boolean"}},"required":["value"],"additionalProperties":false},"phone.mobileData":{"type":"object","properties":{"value":{"type":"boolean"}},"required":["value"],"additionalProperties":false},"phone.pauseNotificationsOnCellular":{"type":"object","properties":{"value":{"type":"boolean"}},"required":["value"],"additionalProperties":false}}}""")
    fun selectedState(payload: JSONObject): JSONObject {
        val s = payload.getJSONObject("state"); val h = payload.getJSONObject("header")
        val routes = s.optJSONArray("activeRoutes")?.values() ?: listOfNotNull(s.stringOrNull("controlRoute"), s.stringOrNull("bulkRoute"), s.stringOrNull("screenRoute"))
        return obj("source" to h.get("source"), "observedAtUtcMs" to (h.stringOrNull("observedAtUtcMs") ?: "0"), "appVersion" to h.get("appVersion"), "osVersion" to h.opt("osVersion"), "connectionPhase" to s.opt("phase"), "activeRoutes" to org.json.JSONArray(routes.map { it as String }.distinct().sorted()), "peerLive" to s.get("peerLive"), "connectionIntended" to s.opt("connectionIntended"), "pausedUntilUtcMs" to s.opt("pausedUntilUtcMs"), "offUntilUtcMs" to s.opt("offUntilUtcMs"),
            "debugging" to if (s.isNull("usbDebugging")) null else obj("usb" to s.get("usbDebugging"), "wireless" to s.get("wirelessDebugging"), "requestedUSB" to s.opt("requestedUSB"), "requestedWireless" to s.opt("requestedWireless")),
            "permissions" to JSONObject().apply { listOf("developerMode", "debugWriteGranted", "paired", "notificationAccess", "notificationFeatureEnabled", "screenGuardGranted").forEach { put(it, s.opt(it) ?: JSONObject.NULL) } },
            "readiness" to obj("shellReady" to s.opt("shellReady"), "notificationsConnected" to s.opt("notificationsConnected")),
            "screen" to if (s.isNull("screenRequested")) null else obj("requested" to s.get("screenRequested"), "firstFrame" to s.get("firstFrame"), "preparationStage" to s.opt("preparationStage"), "errorCode" to s.opt("screenErrorCode")))
    }
    private fun contextDetails(b: JSONObject) {
        HelperRules.validate(b.getJSONObject("state"), shapes.getJSONObject("state")); HelperRules.validate(b.getJSONObject("coverage"), shapes.getJSONObject("coverage"))
        listOf("requestedStart", "requestedEnd", "oldestKnownUtcMs").filter { !b.getJSONObject("coverage").isNull(it) }.forEach { b.getJSONObject("coverage").uint(it) }
        b.getJSONArray("events").values().forEach { value -> val e = value as JSONObject; HelperRules.validate(e, shapes.getJSONObject("event")); bounded(e.get("id")); listOf("firstUtcMs", "lastUtcMs").filter { !e.isNull(it) }.forEach { e.uint(it) } }
        b.getJSONArray("recentChanges").values().forEach { value -> val e = value as JSONObject; HelperRules.validate(e, shapes.getJSONObject("change")); uuid(e.get("operationID")); bounded(e.get("actionID")); if (!e.isNull("startedAtUtcMs")) e.uint("startedAtUtcMs") }
    }
    const val CAPABILITY = "helperSyncV1"
    const val MINOR_CAPABILITY="helperSyncV1Minor1"
    const val AUTHORITY_CAPABILITY="helperSyncV1Minor2"
    const val JUDGE_CAPABILITY="helperSyncV1Minor3"
    const val INFERENCE_BYTES=393216
    val inferenceKinds=setOf("inference","inferenceResult","inferenceCancel")
    val actions = setOf("helperSync", "helperContext", "helperApply","helperInference","helperInferenceResult","helperInferenceCancel")
    fun closed(v: JSONObject, vararg keys: String) { require(v.keySet() == keys.toSet()) }
    fun uuid(v: Any?) { require(v is String && runCatching { UUID.fromString(v).toString() == v }.getOrDefault(false)) }
    fun bounded(v: Any?, maximum: Int = 128) { require(v is String && v.isNotEmpty() && v.toByteArray().size <= maximum) }
    fun cap(v: JSONObject, maximum: Int, failure:HelperError=HelperError.TOO_LARGE) { if (canonical(v).toByteArray().size > maximum) throw HelperFailure(failure) }
    fun month(v: String) { require(v.matches(Regex("[0-9]{4}-(0[1-9]|1[0-2])"))) }
    fun expectation(v: JSONObject) {
        closed(v, "groupID", "sha256", "subjectHash"); bounded(v.get("groupID"))
        listOf("sha256", "subjectHash").filter { it == "sha256" || !v.isNull(it) }.forEach { require(v.getString(it).matches(Regex("[0-9a-f]{64}"))) }
    }
    fun acknowledgement(v: Any?) { if (v == null || v == JSONObject.NULL) return; require(v is JSONObject); closed(v, "issuer", "month", "sequence"); uuid(v.get("issuer")); month(v.getString("month")); v.uint("sequence") }
    private fun integer(v:JSONObject,key:String):Long {
        val n=v.get(key)
        if (n !is Int && n !is Long) throw HelperFailure(HelperError.INVALID)
        return (n as Number).toLong()
    }
    fun request(v: JSONObject) {
        val isInference=v.optString("kind") in inferenceKinds
        cap(v,if (isInference) INFERENCE_BYTES else 65536,if (isInference) HelperError.INPUT_LIMIT else HelperError.TOO_LARGE); closed(v, "protocol", "minor", "requestID", "sender", "recipient", "kind", "body")
        if (integer(v,"protocol") != 1L || integer(v,"minor") !in setOf(0L,1L,2L,3L)) throw HelperFailure(HelperError.UNSUPPORTED)
        listOf("requestID", "sender", "recipient").forEach { uuid(v.get(it)) }; val b = v.getJSONObject("body")
        if (v.getString("kind") in inferenceKinds && v.getInt("minor")<1) throw HelperFailure(HelperError.UNSUPPORTED)
        when (v.getString("kind")) {
            "inference"->inference(b,v.getInt("minor"))
            "inferenceResult"->{closed(b,"questionID","attempt");uuid(b.get("questionID"));uuid(b.get("attempt"))}
            "inferenceCancel"->{closed(b,"questionID");uuid(b.get("questionID"))}

            "sync" -> {
                cap(b, 49152); closed(b, "ruleVersion", "settings", "ledger", "more", "receivedThrough", "wantMonth", "wantAfter", "wantOperations", *(if (b.has("registration")) arrayOf("registration") else emptyArray())); version(b)
                if (b.has("registration")) {require(v.getInt("minor")>=1);registration(b.getJSONObject("registration"))}
                if (v.getInt("minor")==0 && b.getJSONObject("settings").has("credentialOrder")) throw HelperFailure(HelperError.UNSUPPORTED)
                month(b.getString("wantMonth")); b.uint("wantAfter"); require(b.get("more") is Boolean); acknowledgement(b.get("receivedThrough")); b.getJSONObject("settings")
                val rows = b.getJSONArray("ledger"); require(rows.length() <= 32)
                for (i in 0 until rows.length()) { val r = rows.getJSONObject(i); closed(r, "sequence", "event"); r.uint("sequence"); r.getJSONObject("event") }
                val ops = b.getJSONArray("wantOperations"); require(ops.length() <= 16); for (i in 0 until ops.length()) uuid(ops.get(i))
            }
            "context" -> {
                closed(b, "ruleVersion", "windowStartUtcMs", "windowEndUtcMs", "maxEvents", "groups"); version(b)
                require(b.uint("windowStartUtcMs") <= b.uint("windowEndUtcMs") && b.longOrNull("maxEvents")?.let { it in 0L..256L } == true)
                val groups = b.getJSONArray("groups"); require(groups.length() <= 40); for (i in 0 until groups.length()) bounded(groups.get(i))
            }
            "apply" -> {
                cap(b, 8192); uuid(b.get("operationID"))
                when (b.getString("operation")) {
                    "submitV3" -> {
                        if (v.getInt("minor")<2) throw HelperFailure(HelperError.UNSUPPORTED)
                        closed(b,"operation","operationID","runID","questionID","conversationID","actionID","value","authorityEpoch","expectedBefore","remainingMs")
                        listOf("runID","questionID","conversationID").forEach {uuid(b.get(it))};bounded(b.get("actionID"));expectation(b.getJSONObject("expectedBefore"))
                        require(integer(b,"authorityEpoch")?.let {it>=0}==true && b.uint("remainingMs")<=600000)
                    }
                    "cancelV3","statusV3" -> {
                        if (v.getInt("minor")<2) throw HelperFailure(HelperError.UNSUPPORTED)
                        closed(b,"operation","operationID","runID","actionID");uuid(b.get("runID"));bounded(b.get("actionID"))
                    }
                    "status" -> closed(b, "operation", "operationID")
                    "revert" -> { closed(b, "operation", "operationID", "undoOf", "expectedCurrent"); uuid(b.get("undoOf")); expectation(b.getJSONObject("expectedCurrent")) }
                    "submit" -> {
                        closed(b, "operation", "operationID", "ruleVersion", "answerID", "proposalID", "conversationID", "mode", "autoSlot", "actionID", "value", "expectedBefore"); version(b)
                        listOf("answerID", "conversationID").forEach { uuid(b.get(it)) }; listOf("proposalID", "actionID").forEach { bounded(b.get(it)) }
                        require(b.getString("mode") in setOf("auto", "manual"))
                        if (b.getString("mode") == "auto") require(b.longOrNull("autoSlot")?.let { it in 0L..2L } == true) else require(b.isNull("autoSlot"))
                        if (!b.isNull("expectedBefore")) expectation(b.getJSONObject("expectedBefore"))
                    }
                    else -> throw HelperFailure(HelperError.UNSUPPORTED)
                }
            }
            else -> throw HelperFailure(HelperError.UNSUPPORTED)
        }
    }
    fun inference(b:JSONObject,minor:Int=1) {
        if(b.has("attachmentChunk")) {
            if(minor<2) throw HelperFailure(HelperError.UNSUPPORTED)
            closed(b,"attachmentChunk");val a=b.getJSONObject("attachmentChunk")
            closed(a,"questionID","attempt","attachmentID","kind","filename","mimeType","sha256","size","chunkIndex","chunkCount","data")
            listOf("questionID","attempt","attachmentID").forEach {uuid(a.get(it))};bounded(a.get("filename"),180);bounded(a.get("mimeType"),128)
            val size=integer(a,"size");val index=integer(a,"chunkIndex");val count=integer(a,"chunkCount");val encoded=a.getString("data")
            require(a.getString("kind") in setOf("image","file","text") && a.getString("sha256").matches(Regex("[0-9a-f]{64}")) &&
                size in 1L..40L*1024*1024 && count in 1..256 && index in 0 until count && encoded.isNotEmpty() && encoded.toByteArray().size<=300_000)
            runCatching {java.util.Base64.getDecoder().decode(encoded)}.getOrElse {throw HelperFailure(HelperError.INVALID)}
            return
        }
        closed(b,"questionID","conversationID","attempt","purpose","model","effort","finalOnly","capNanoUSD","rulesHash","items","outputCeiling",*listOf("requestBudget","webSearchEnabled").filter(b::has).toTypedArray())
        if(b.has("webSearchEnabled")) require(b.get("webSearchEnabled") is Boolean)
        if (b.has("requestBudget")) {if (minor<2) throw HelperFailure(HelperError.UNSUPPORTED);requestBudget(b.getJSONObject("requestBudget"),minor)}
        listOf("questionID","conversationID","attempt").forEach {uuid(b.get(it))};bounded(b.get("model"));if (!b.isNull("effort")) bounded(b.get("effort"))
        if (!b.isNull("outputCeiling")) require(b.get("outputCeiling") is Int || b.get("outputCeiling") is Long)
        require(b.getString("purpose") in HELPER_PURPOSES && (b.getString("purpose")!="judge" || minor>=3) && b.get("finalOnly") is Boolean);b.uint("capNanoUSD")
        require(b.getString("rulesHash").matches(Regex("[0-9a-f]{64}")) && b.getJSONArray("items").values().all {it is JSONObject && it.optString("role") !in setOf("developer","system") && it.optString("type")!="additional_tools"})
    }
    fun requestBudget(b:JSONObject,minor:Int=2) {
        closed(b,"runID","requestOrdinal","attemptAllowance",*(if(b.has("remainingMs")) arrayOf("remainingMs") else emptyArray()));uuid(b.get("runID"))
        val ordinal=integer(b,"requestOrdinal");val allowance=integer(b,"attemptAllowance")
        if(minor>=3) require(ordinal>=1 && allowance in 1L..24 && ordinal<=Long.MAX_VALUE-allowance+1)
        else require(ordinal in 1L..16 && allowance in 1L..16 && ordinal+allowance<=17)
        if(b.has("remainingMs")) require(b.uint("remainingMs")<=600000L)
    }
    fun inferenceReply(b:JSONObject,minor:Int=1) {
        closed(b,"inference","result",*(if (b.has("attemptsUsed")) arrayOf("attemptsUsed") else emptyArray()))
        if (b.has("attemptsUsed")) {val maximum=if(minor>=3) 24L else 16L;require(minor>=2 && integer(b,"attemptsUsed") in 0L..maximum)}
        require(b.getString("inference") in setOf("accepted","pending","cancelled","done"))
        if (b.getString("inference")!="done") {require(b.isNull("result"));return}
        val r=b.getJSONObject("result");val optional=listOf("outputCeiling","incompleteReason","web_search_calls","web_sources").filter {r.has(it)}
        closed(r,*(listOf("route","fellBackFrom","fellBackReason","status","output","usage","sentEffort")+optional).toTypedArray())
        if (!r.isNull("outputCeiling")) require(r.get("outputCeiling") is Int || r.get("outputCeiling") is Long)
        if (!r.isNull("incompleteReason")) bounded(r.get("incompleteReason"))
        require(r.getString("route") in setOf("apiKey","chatgptPlan") && r.getString("status") in setOf("completed","incomplete","failed","refused"));r.getJSONArray("output")
        if (!r.isNull("usage")) r.getJSONObject("usage")
        if(r.has("web_search_calls")) require(integer(r,"web_search_calls")>=0)
        if(r.has("web_sources")) r.getJSONArray("web_sources").values().forEach {value->
            val source=value as JSONObject
            closed(source,"url","title",*listOf("start_index","end_index").filter(source::has).toTypedArray())
            require(source.get("url") is String && source.get("title") is String)
            listOf("start_index","end_index").filter {source.has(it) && !source.isNull(it)}.forEach {require(integer(source,it)>=0)}
        }
        if (!r.isNull("fellBackFrom")) require(r.getString("fellBackFrom") in setOf("apiKey","chatgptPlan"))
        if (!r.isNull("fellBackReason")) require(HelperError.entries.any {it.wireCode==r.getString("fellBackReason")})
        if (!r.isNull("sentEffort")) bounded(r.get("sentEffort"))
    }
    private fun version(v: JSONObject) { if (v.longOrNull("ruleVersion") != 1L) throw HelperFailure(HelperError.UNSUPPORTED) }
    fun observation(v: JSONObject) {
        closed(v, "schemaVersion", "groupID", "redactedValues", "expectation"); require(integer(v,"schemaVersion") == 1L)
        val shape = shapes.getJSONObject("groups").optJSONObject(v.getString("groupID")) ?: throw HelperFailure(HelperError.INVALID)
        HelperRules.validate(v.getJSONObject("redactedValues"), shape); expectation(v.getJSONObject("expectation")); require(v.getString("groupID") == v.getJSONObject("expectation").getString("groupID"))
    }
    fun receipt(v: JSONObject,v3:Boolean=false) {
        cap(v, 8192); closed(v, "operationID", "state", "completion", "verification", "actionID", "observedAfter", "undoAvailable", "rollbackState", "resultAtUtcMs", "errorCode",*(if (v3) arrayOf("schemaVersion","runID","restore","observationIDs","verificationReason","cancellationAcknowledged") else emptyArray()))
        uuid(v.get("operationID")); bounded(v.get("actionID"))
        require(v.getString("state") in (setOf("accepted", "prepared", "applying", "applied", "noOp", "conflict", "failed", "unknown", "reverted") + if (v3) setOf("refusedBeforeStart","cancelledBeforeStart","cancelling","needsUser") else emptySet()))
        require(v.getString("verification") in setOf("notRequested", "pending", "passed", "timedOut", "unavailable") && v.get("undoAvailable") is Boolean)
        if (!v.isNull("completion")) require(v.getString("completion") in setOf("confirmed", "pendingExternal", "partial", "unknown"))
        if (!v.isNull("rollbackState")) require(v.getString("rollbackState") in setOf("armed", "cancelled", "recovered", "undone", "conflict"))
        if (!v.isNull("observedAfter")) observation(v.getJSONObject("observedAfter"))
        if (!v.isNull("resultAtUtcMs")) v.uint("resultAtUtcMs"); if (!v.isNull("errorCode")) bounded(v.get("errorCode"))
        if (v3) {
            require(integer(v,"schemaVersion")==3L && v.get("cancellationAcknowledged") is Boolean);uuid(v.get("runID"))
            v.getJSONArray("restore").values().forEach {receipt(it as JSONObject)}
            v.getJSONArray("observationIDs").values().forEach {uuid(it)}
            require(v.isNull("verificationReason") || v.getString("verificationReason") in setOf("ownerError","connectionLost","screenNotRecovered","timeout","conflict","unavailable","appRestart"))
        }
    }
    fun receiptV3(v:JSONObject) = receipt(v,true)
    fun peerAuthority(v:JSONObject) {
        closed(v,"fullAuthority","authorityEpoch","stateDigest")
        require(v.get("fullAuthority") is Boolean && integer(v,"authorityEpoch")?.let {it>=0}==true && v.getString("stateDigest").matches(Regex("[0-9a-f]{64}")))
    }
    fun reply(v: JSONObject) {
        val isInference=v.optJSONObject("body")?.has("inference")==true
        cap(v,if (isInference) INFERENCE_BYTES else 65536,if (isInference) HelperError.RESPONSE_TOO_LARGE else HelperError.TOO_LARGE); closed(v, "protocol", "minor", "requestID", "sender", "ok", "error", "body")
        require(integer(v,"protocol") == 1L && integer(v,"minor") in setOf(0L,1L,2L,3L) && v.get("ok") is Boolean); uuid(v.get("requestID")); uuid(v.get("sender"))
        if (!v.getBoolean("ok")) {
            require(if (v.getInt("minor")>=1) HelperError.entries.any {it.wireCode==v.getString("error")} else v.getString("error") in setOf("unsupported", "invalid", "tooLarge", "wrongPeer", "busy", "storeError", "notFound"))
            if (!v.isNull("body")) {
                val minor=v.getInt("minor");val b=v.getJSONObject("body");closed(b,"attemptsUsed","reason")
                val searchRejected=v.getString("error") in setOf("requestInvalid","forbidden") && b.optString("reason")==HelperWebSearch.REJECTION_REASON
                require(minor>=2 || minor==1 && searchRejected && integer(b,"attemptsUsed")==0L)
                val maximum=if(minor>=3) 24L else 16L
                require(integer(b,"attemptsUsed") in 0L..maximum && (b.isNull("reason") || searchRejected || (v.getString("error")=="unsupported" && b.getString("reason")=="versionMismatch")))
            };return
        }
        require(v.isNull("error")); val b = v.getJSONObject("body")
        if (b.has("inference")) {if (v.getInt("minor")<1) throw HelperFailure(HelperError.UNSUPPORTED);inferenceReply(b,v.getInt("minor"))}
        else if (b.has("operationID")) {
            if (b.has("schemaVersion")) {require(v.getInt("minor")>=2);receiptV3(b)} else receipt(b)
        }
        else if (b.has("ledger")) {
            cap(b, 49152); closed(b, "ruleVersion", "settings", "ledger", "receivedThrough", "nextAfter", "more", "operations", *(if (b.has("registration")) arrayOf("registration") else emptyArray())); version(b)
            if (b.has("registration")) {require(v.getInt("minor")>=1);registration(b.getJSONObject("registration"))}
            b.getJSONObject("settings"); require(b.getJSONArray("ledger").length() <= 32 && b.get("more") is Boolean); b.uint("nextAfter"); acknowledgement(b.get("receivedThrough"))
            val ops = b.getJSONArray("operations"); require(ops.length() <= 16); for (i in 0 until ops.length()) receipt(ops.getJSONObject(i))
        } else {
            cap(b, 32768); closed(b, "ruleVersion", "installation", "appVersion", "observedAtUtcMs", "available", "ageMs", "state", "settings", "events", "coverage", "supportedActions", "recentChanges",*(if (v.getInt("minor")>=2) arrayOf("peerAuthority") else emptyArray()))
            if (v.getInt("minor")>=2) peerAuthority(b.getJSONObject("peerAuthority")); version(b)
            uuid(b.get("installation")); bounded(b.get("appVersion")); b.uint("observedAtUtcMs"); require(b.get("available") is Boolean); if (!b.isNull("ageMs")) b.uint("ageMs")
            b.getJSONObject("state"); b.getJSONObject("coverage"); val groups = b.getJSONArray("settings"); require(groups.length() <= 40)
            for (i in 0 until groups.length()) observation(groups.getJSONObject(i))
            require(b.getJSONArray("events").length() <= 256 && b.getJSONArray("supportedActions").length() <= 40 && b.getJSONArray("recentChanges").length() <= 24)
            b.getJSONArray("supportedActions").values().forEach { bounded(it) }; contextDetails(b)
        }
    }
    private fun registration(value:JSONObject) {
        closed(value,"clientID","email","sub")
        require(value.getString("clientID").startsWith("oaiapp_") && value.getString("clientID").toByteArray().size<=256)
        require(value.getString("email").isNotEmpty() && value.getString("email").toByteArray().size<=320)
        require(value.getString("sub").isNotEmpty() && value.getString("sub").toByteArray().size<=512)
    }
}
