package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal
import java.math.RoundingMode
import java.net.InetAddress
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset

internal fun obj(vararg entries: Pair<String, Any?>) = JSONObject().also { o -> entries.forEach { o.put(it.first, it.second ?: JSONObject.NULL) } }
internal fun JSONObject.keySet(): Set<String> = keys().asSequence().toSet()
internal fun JSONObject.copy() = JSONObject(toString())
internal fun JSONObject.stringOrNull(key: String) = if (isNull(key)) null else getString(key)
internal fun JSONObject.longOrNull(key: String) = if (isNull(key)) null else (get(key) as? Number)?.toLong()
internal fun JSONObject.uint(key: String): Long {
    val s = get(key) as? String ?: throw HelperFailure(HelperError.INVALID)
    require(s.matches(Regex("0|[1-9][0-9]*")))
    return s.toLong().also { require(it >= 0) }
}
internal fun JSONArray.values() = (0 until length()).map { get(it) }
internal fun canonical(value: Any?): String = when (value) {
    null, JSONObject.NULL -> "null"
    is JSONObject -> value.keys().asSequence().sorted().joinToString(",", "{", "}") { JSONObject.quote(it) + ":" + canonical(value.get(it)) }
    is JSONArray -> value.values().joinToString(",", "[", "]", transform = ::canonical)
    is String -> JSONObject.quote(value)
    is Boolean, is Int, is Long -> value.toString()
    is HelperRawNumber -> value.token
    is Number -> runCatching {JSONObject.numberToString(value)}.getOrElse {throw HelperFailure(HelperError.INVALID)}
    else -> throw HelperFailure(HelperError.INVALID)
}
internal fun same(a: Any?, b: Any?) = canonical(a) == canonical(b)
private fun encodedDigest(text: String) = MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }
internal fun digest(value: Any?) = encodedDigest(canonical(value))
internal fun ledgerPriceVersion(rate: JSONObject, escaped: Boolean = false): String {
    val encoded = canonical(rate)
    val plain = if (JSONObject.quote("/").contains("\\/")) encoded.replace("\\/", "/") else encoded
    return encodedDigest(if (escaped) plain.replace("/", "\\/") else plain)
}
internal object HelperLimits {
    const val INPUT_TOKENS=200_000L
    const val ANSWER_BYTES=256*1024
    const val ANSWER_STRING_BYTES=128*1024
}
internal enum class HelperError { NO_KEY, KEY_UNAVAILABLE, BUSY, STORE_ERROR, CORRUPT_STORE, CONFLICT, UNAVAILABLE, WRONG_PEER,
    UNSUPPORTED, INVALID, TOO_LARGE, MODEL_UNAVAILABLE, PRICE_UNKNOWN, MONTHLY_LIMIT, QUESTION_LIMIT, INPUT_LIMIT, RESPONSE_TOO_LARGE, DEADLINE,
    CANCELLED, OFFLINE, UNAUTHORIZED, FORBIDDEN, CREDIT_EXHAUSTED, PROVIDER_LIMIT, RATE_LIMITED, RETRY_LATER,
    UNSUPPORTED_EFFORT, REQUEST_INVALID, REDIRECTED, SERVER_UNAVAILABLE, PROVIDER_DATA_UNREADABLE, UNEXPECTED_LOCAL_FAILURE, PROTOCOL_MISMATCH, INCOMPLETE, REFUSED,
    UNCERTAIN_COST, COOLDOWN, USER_UNDONE, AUTO_SLOTS_EXHAUSTED, PENDING_EXTERNAL, NOT_FOUND, CREDENTIAL_REQUIRED, PLAN_SIGN_IN_REQUIRED, PLAN_SCOPE_MISSING,
    PLAN_NOT_ELIGIBLE, PLAN_USAGE_LIMIT, PLAN_AUTHORIZATION_INVALID, PEER_ROUTE_UNAVAILABLE, PEER_ROUTE_LOST;
    val wireCode: String get() = name.lowercase(java.util.Locale.ROOT).split('_').mapIndexed { index, part -> if (index == 0) part else part.replaceFirstChar { it.uppercaseChar() } }.joinToString("")
    companion object { fun fromWire(code: String) = values().firstOrNull { it.wireCode == code } ?: INVALID }
}
internal class HelperFailure(val code: HelperError, val detail: JSONObject? = null) : Exception(code.name)
internal fun HelperError.peerCompatibleWireCode(minor:Int):String {
    val compatible=when(this) {
        HelperError.CORRUPT_STORE->HelperError.STORE_ERROR
        HelperError.RESPONSE_TOO_LARGE->HelperError.TOO_LARGE
        else->this
    }
    if(minor>=1) return compatible.wireCode
    return when(compatible) {
        HelperError.UNSUPPORTED,HelperError.INVALID,HelperError.TOO_LARGE,HelperError.WRONG_PEER,
        HelperError.BUSY,HelperError.STORE_ERROR,HelperError.NOT_FOUND->compatible.wireCode
        HelperError.PROTOCOL_MISMATCH->HelperError.INVALID.wireCode
        else->HelperError.STORE_ERROR.wireCode
    }
}
internal fun helperPeerErrorFromWire(code:String)=
    HelperError.entries.firstOrNull {it.wireCode==code} ?: HelperError.UNEXPECTED_LOCAL_FAILURE
private val HELPER_DETAIL_EVENT=Regex("[A-Za-z0-9._-]{1,64}")
internal fun helperFailureDetail(eventType:String,errorKind:String,codingPath:String)=obj(
    "eventType" to eventType.takeIf(HELPER_DETAIL_EVENT::matches).orEmpty().ifEmpty {"unknown"},
    "errorKind" to errorKind.take(64),"codingPath" to codingPath.take(160))
internal fun helperFailureDetail(eventType:String,error:Throwable,codingPath:String)=
    helperFailureDetail(eventType,error::class.java.simpleName.ifEmpty {"Exception"},codingPath)

internal object HelperModelRepair {
    const val REASON="modelRepair"
    const val PREFIX="Doppel model repair: "
    val violations=setOf("invalidFinalJSON","answerValidation","extraCalls","forbiddenCall","wrongNamespace","unknownActionID")
    fun note(violation:String):JSONObject {
        require(violation in violations)
        return obj("role" to "developer","content" to JSONArray(listOf(obj("type" to "input_text","text" to PREFIX+violation))))
    }
    fun violation(item:Any):String? {
        val value=item as? JSONObject ?: return null
        if(value.optString("role") !in setOf("developer","user") || value.keySet()!=setOf("role","content")) return null
        val content=value.optJSONArray("content") ?: return null
        if(content.length()!=1) return null
        val part=content.optJSONObject(0) ?: return null
        if(part.keySet()!=setOf("type","text") || part.optString("type")!="input_text") return null
        val text=part.optString("text");if(!text.startsWith(PREFIX)) return null
        return text.removePrefix(PREFIX).takeIf {it in violations}
    }
    fun peerSafe(item:Any):Any {
        val value=item as? JSONObject ?: return item
        if(value.optString("role")!="developer" || violation(value)==null) return item
        return value.copy().put("role","user")
    }
}
internal data class HelperClock(val utc: () -> Long = System::currentTimeMillis, val monotonic: () -> Long = { System.nanoTime() / 1_000_000 },
    val bootId: () -> String = { "unknown" },
    val sleep: suspend (Long) -> Unit = { kotlinx.coroutines.delay(it) }) {
    fun month(at: Long = utc()) = Instant.ofEpochMilli(at).atZone(ZoneOffset.UTC).let { "%04d-%02d".format(it.year, it.monthValue) }
}
internal data class HelperTarget(val installation: String, val device: String, val peerBinding: String, val subject: String? = null)
internal data class HelperInvocation(val screenID: String, val trigger: String, val errorCode: String?, val atUtcMs: String, val target: HelperTarget)
internal val HELPER_PURPOSES=setOf("diagnosis","digest","settings","followup","judge")
internal data class HelperQuestion(val id: String = java.util.UUID.randomUUID().toString(), val conversationID: String,
    val purpose: String = "diagnosis", val text: String, val model: String = "gpt-6.1-sol", val effort: String = "medium",
    val invocation: HelperInvocation, val capNanoUSD: String = "1000000000", val excludedContext: Set<String> = emptySet(),
    val attachmentIDs: List<String> = emptyList())
internal data class SettingBundle(val groupID: String, val values: JSONObject, val ownerRevision: String? = null) {
    fun json() = obj("schemaVersion" to 1, "groupID" to groupID, "values" to values, "ownerRevision" to ownerRevision)
    fun matches(other: SettingBundle) = same(json(), other.json())
    companion object { fun parse(v: JSONObject) = SettingBundle(v.getString("groupID"), v.getJSONObject("values"), v.stringOrNull("ownerRevision")) }
}
internal data class HelperContext(val payload: JSONObject, val bundles: Map<String, SettingBundle> = emptyMap(),
    val evidenceIDs: Set<String> = emptySet(), val knownLiterals: Map<String, String> = emptyMap())
internal data class ValidatedReadCall(val name: String, val callID: String, val arguments: JSONObject, val timeoutMs:Long=2_000)
internal data class ValidatedChange(val actionID: String, val value: Any, val target: HelperTarget)
internal data class ObservedChange(val changed: Boolean, val observedBundle: SettingBundle?, val completion: String = "confirmed", val verification: String = "notRequested", val effects: JSONObject? = null)
internal data class HelperPeerLiveness(val binding: String, val live: Boolean, val intended: Boolean, val evidence: String? = null, val lossRevision:Long = 0,val connectionOwnerID:String?=null)
internal data class HelperProposal(val id: String, val answerID: String, val conversationID: String, val reason: String,
    val change: ValidatedChange, val expected: SettingBundle?, val evidenceValid: Boolean, val remoteExpectation: JSONObject? = null)
internal data class HelperEvent(val kind: String, val value: Any? = null, val error: HelperError? = null)
internal data class HelperModel(val id: String, val efforts: List<String>, val defaultEffort: String?, val context: Long,
    val maxInput: Long, val maxOutput: Long, val explicitCache: Boolean, val price: JSONObject, val snapshots: List<String>,
    val available: Boolean, val fetchedAtUtcMs: String, val shutdownDate: String? = null)
internal data class HelperUsage(val input: Long, val cached: Long = 0, val write30m: Long = 0, val write12h: Long = 0, val output: Long, val reasoning: Long = 0, val webSearchCalls:Long = 0) {
    fun json() = obj("input" to input, "cached" to cached, "write30m" to write30m, "write12h" to write12h, "output" to output, "reasoning" to reasoning)
        .apply {if(webSearchCalls>0) put("webSearchCalls",webSearchCalls)}
}
internal enum class HelperKeyState(val wire:String) { MISSING("missing"), AVAILABLE("available"), UNREADABLE("unreadable") }
internal interface HelperKeyProvider { suspend fun status():HelperKeyState; suspend fun authorizationHeader(): String }
internal data class HelperKeyDetails(val state:HelperKeyState,val suffix:String?=null,val checkedAtUtcMs:String?=null,val modelCount:Int?=null,val fromMac:Boolean=false,val validationRejected:Boolean=false)
internal interface HelperKeyDetailsProvider:HelperKeyProvider { suspend fun details():HelperKeyDetails }
internal object HelperNoKeyProvider : HelperKeyProvider {
    override suspend fun status()=HelperKeyState.MISSING
    override suspend fun authorizationHeader(): String = throw HelperFailure(HelperError.NO_KEY)
}
internal enum class HelperPlanState(val wire:String) { SIGNED_OUT("signedOut"), SIGNED_IN("signedIn"), SIGN_IN_REQUIRED("signInRequired"), SCOPE_MISSING("scopeMissing") }
internal data class HelperPlanStatus(val state:HelperPlanState,val email:String?=null)
internal interface HelperPlanProvider {
    suspend fun status():HelperPlanStatus
    suspend fun authorizationHeader():String
    suspend fun unauthorized():Boolean
}
internal object HelperNoPlanProvider:HelperPlanProvider {
    override suspend fun status()=HelperPlanStatus(HelperPlanState.SIGNED_OUT)
    override suspend fun authorizationHeader():String=throw HelperFailure(HelperError.PLAN_SIGN_IN_REQUIRED)
    override suspend fun unauthorized()=false
}
internal enum class HelperBilling(val wire:String) { API_KEY("apiKey"), CHATGPT_PLAN("chatgptPlan") }
internal data class HelperPlanModel(val id:String,val displayName:String,val efforts:List<String> = emptyList(),val defaultEffort:String?=null,
    val context:Long?=null,val maxInput:Long?=null,val maxOutput:Long?=null) {
    fun json()=obj("id" to id,"displayName" to displayName,"efforts" to JSONArray(efforts),"defaultEffort" to defaultEffort,"context" to context,"maxInput" to maxInput,"maxOutput" to maxOutput)
    companion object {fun parse(v:JSONObject)=HelperPlanModel(v.getString("id"),v.getString("displayName"),v.getJSONArray("efforts").values().map {it as String},v.stringOrNull("defaultEffort"),v.longOrNull("context"),v.longOrNull("maxInput"),v.longOrNull("maxOutput"))}
}
internal interface HelperBackend {
    fun noteAction(id: String, at: Long)
    suspend fun context(invocation: HelperInvocation, window: String): HelperContext
    suspend fun read(call: ValidatedReadCall, target: HelperTarget): JSONObject
    suspend fun snapshot(group: String, target: HelperTarget): SettingBundle
    suspend fun apply(change: ValidatedChange, expected: SettingBundle?, operationId: String): ObservedChange
    suspend fun restore(before: SettingBundle, expected: SettingBundle, operationId: String, target: HelperTarget, connectionRollback: Boolean): ObservedChange
    suspend fun intended(change: ValidatedChange, before: SettingBundle?): SettingBundle?
    suspend fun liveness(target: HelperTarget): HelperPeerLiveness
    suspend fun verify(check: String, target: HelperTarget): Boolean
    suspend fun verificationAvailable(check:String,target:HelperTarget):Boolean=true
    suspend fun verificationTransitionComplete(actionID:String,operationID:String,target:HelperTarget):Boolean=true
}
internal class HelperRules(load: (String) -> ByteArray) {
    val rulesHash=JSONObject(String(load("manifest.json"))).getString("rulesHash")
    val actions = JSONObject(String(load("allowlist.json"))).getJSONArray("actions").values().map { it as JSONObject }
    private val authorityBytes=load("authority.json")
    private val shellBytes=load("shell-policy.json")
    val authority=HelperAuthority(JSONObject(String(authorityBytes,Charsets.UTF_8)),actions)
    val authorityPolicyHash=MessageDigest.getInstance("SHA-256").digest(authorityBytes).joinToString("") {"%02x".format(it)}
    val shellPolicyHash=MessageDigest.getInstance("SHA-256").digest(shellBytes).joinToString("") {"%02x".format(it)}
    init {HelperAuthority.validateShellTable(JSONObject(String(shellBytes,Charsets.UTF_8)))}
    private val probeBytes=load("probes.json")
    val probes=HelperProbeCatalog(JSONObject(String(probeBytes,Charsets.UTF_8)))
    val probesHash=MessageDigest.getInstance("SHA-256").digest(probeBytes).joinToString("") {"%02x".format(it)}
    val tools = JSONArray(String(load("tools.json")))
    fun toolsFor(fullAuthority:Boolean=false,device:String="phone",includePeerActions:Boolean=false):JSONArray = JSONArray(tools.values().map {it as JSONObject}.filter {
        fullAuthority || it.getString("name") in setOf("read_events","get_settings","run_check","peer_status")
    }.map {tool -> tool.copy().also {copy ->
        val key=when(copy.getString("name")) {"run_probe"->"probe";"do_action"->"action";else->null}
        if(key!=null) {
            val branches=copy.getJSONObject("parameters").getJSONObject("properties").getJSONObject(key)
            val allowed=if(key=="probe") probes.definitions.values.filter {device in it.devices}.map {it.id}.toSet()
                else actions.filter {(includePeerActions || it.getString("owner")==device) && authority.recovery(it.getString("id"))!=null}.map {it.getString("id")}.toSet()
            if(branches.has("anyOf")) branches.put("anyOf",JSONArray(branches.getJSONArray("anyOf").values().filter {
                (it as JSONObject).getJSONObject("properties").getJSONObject("id").getJSONArray("enum").getString(0) in allowed
            }))
        }
    }})
    val answerSchema = JSONObject(String(load("answer.schema.json")))
    private val priceDocument=JSONObject(String(load("prices.json")))
    val prices = priceDocument.getJSONArray("models").values().map { it as JSONObject }
    val webSearchPrice=priceDocument.getJSONObject("webSearch")
    val redaction = JSONObject(String(load("redaction.json")))
    val aliases = JSONObject(String(load("aliases.json")))
    val knowledge = String(load("doppel_knowledge.json"),Charsets.UTF_8)
    val knowledgeRules = String(load("knowledge-rules.md"),Charsets.UTF_8)
    val knowledgeEntries=JSONObject(knowledge).getJSONArray("entries").values().map {
        val entry=it as JSONObject;HelperKnowledgeEntry(entry.getString("id"),entry.getString("title"),entry)
    }
    private val knowledgeIndex=knowledgeEntries.associateBy {it.id}
    fun knowledgeEntry(id:String)=knowledgeIndex[id]
    fun priceWithWebSearch(price:JSONObject)=price.copy().put("webSearchUSDPerCall",webSearchPrice.getString("callUSD"))
    fun canonical(id: String) = aliases.optString(id, id)
    fun action(id: String) = actions.firstOrNull { it.getString("id") == canonical(id) } ?: throw HelperFailure(HelperError.UNSUPPORTED)
    fun validateAction(id: String, value: Any) = validate(value, action(id).getJSONObject("valueSchema"))
    fun validateAnswer(value: JSONObject, evidence: Set<String>): Boolean {
        if (canonical(value).toByteArray().size > HelperLimits.ANSWER_BYTES) throw HelperFailure(HelperError.RESPONSE_TOO_LARGE)
        val compatible=if(value.isNull("knowledge_ids")) value.copy().put("knowledge_ids",JSONArray()) else value
        validate(compatible, answerSchema)
        fun bounds(v: Any) { when (v) {
            is String -> if (v.toByteArray().size > HelperLimits.ANSWER_STRING_BYTES) throw HelperFailure(HelperError.RESPONSE_TOO_LARGE)
            is JSONObject -> v.keys().forEach { bounds(v.get(it)) }
            is JSONArray -> v.values().forEach(::bounds)
        } }
        bounds(value)
        return value.getJSONArray("causes").values().flatMap { (it as JSONObject).getJSONArray("evidence").values() }.all { it in evidence }
    }
    fun validateCompleteAnswer(terminal:JSONObject,refused:Boolean=false) {
        HelperResponseAccumulator.validateOutput(terminal)
        if (terminal.optString("status")!="completed" || refused) return
        val output=terminal.optJSONArray("output")?.values().orEmpty().filterIsInstance<JSONObject>()
        if (output.any {it.optString("type")=="function_call"}) return
        val content=output.flatMap {it.optJSONArray("content")?.values().orEmpty()}.filterIsInstance<JSONObject>()
        if (content.any {it.optString("type")=="refusal"}) return
        val answer=JSONObject(content.filter {it.optString("type")=="output_text"}.joinToString("") {it.getString("text")})
        validateAnswer(answer,emptySet())
    }
    companion object {
        fun validate(value: Any, schema: JSONObject, root: JSONObject = schema) {
            fun invalid(): Nothing = throw HelperFailure(HelperError.INVALID)
            if (schema.has("\$ref")) {
                var resolved = root
                schema.getString("\$ref").split('/').drop(1).forEach { resolved = resolved.getJSONObject(it) }
                validate(value, resolved, root); return
            }
            if (schema.has("anyOf")) {
                if (schema.getJSONArray("anyOf").values().none { runCatching { validate(value, it as JSONObject, root) }.isSuccess }) invalid()
                return
            }
            val types = when (val t = schema.get("type")) { is JSONArray -> t.values(); else -> listOf(t) }
            val type = when (value) { JSONObject.NULL -> "null"; is Boolean -> "boolean"; is Int, is Long -> "integer"; is String -> "string"; is JSONArray -> "array"; is JSONObject -> "object"; else -> "unknown" }
            if (type !in types || (schema.has("enum") && schema.getJSONArray("enum").values().none { same(it, value) })) invalid()
            if (value is Number) {
                if (schema.has("minimum") && value.toLong() < schema.getLong("minimum")) invalid()
                if (schema.has("maximum") && value.toLong() > schema.getLong("maximum")) invalid()
            }
            if (value is JSONArray) {
                if (value.length() < schema.optInt("minItems", 0) || value.length() > schema.optInt("maxItems", Int.MAX_VALUE)) invalid()
                value.values().forEach { validate(it, schema.getJSONObject("items"), root) }
            }
            if (value is JSONObject) {
                val props = schema.getJSONObject("properties")
                if (schema.optBoolean("additionalProperties", true) || !value.keySet().containsAll(schema.getJSONArray("required").values()) || !props.keySet().containsAll(value.keySet())) invalid()
                value.keys().forEach { validate(value.get(it), props.getJSONObject(it), root) }
            }
        }
    }
}
internal object HelperMoney {
    private val countsAllowed = 0L..10_000_000L
    fun decimal(s: String): BigDecimal {
        if (!s.matches(Regex("(0|[1-9][0-9]*)(\\.[0-9]+)?"))) throw HelperFailure(HelperError.PRICE_UNKNOWN)
        return s.toBigDecimal()
    }
    fun nano(value: BigDecimal) = value.multiply(BigDecimal(1_000_000_000)).setScale(0, RoundingMode.CEILING).longValueExact()
    fun rates(price: JSONObject, input: Long): List<BigDecimal?> {
        val long = input > (price.longOrNull("longThreshold") ?: Long.MAX_VALUE)
        return listOf("input", "cached", "write30m", "write12h", "output").mapIndexed { i, key ->
            price.stringOrNull(key)?.let { s -> val d = decimal(s); if (d >= BigDecimal(1000)) throw HelperFailure(HelperError.PRICE_UNKNOWN)
                d * if (long) decimal(price.getString(if (i == 4) "longOutputMultiplier" else "longInputMultiplier")) else BigDecimal.ONE }
        }
    }
    fun cost(u: HelperUsage, price: JSONObject): Long {
        if (listOf(u.input, u.cached, u.write30m, u.write12h, u.output, u.reasoning, u.webSearchCalls).any { it !in countsAllowed } || u.cached + u.write30m + u.write12h > u.input || u.reasoning > u.output) throw HelperFailure(HelperError.UNCERTAIN_COST)
        val tokens = listOf(u.input - u.cached - u.write30m - u.write12h, u.cached, u.write30m, u.write12h, u.output)
        val rates = rates(price, u.input)
        return nano(tokens.indices.fold(BigDecimal.ZERO) { sum, i -> sum + if (tokens[i] == 0L) BigDecimal.ZERO else BigDecimal(tokens[i]).multiply(rates[i] ?: throw HelperFailure(HelperError.PRICE_UNKNOWN)).movePointLeft(6) } + webSearchCost(u.webSearchCalls,price))
    }
    fun webSearchCost(calls:Long,price:JSONObject):BigDecimal = if(calls==0L) BigDecimal.ZERO else
        BigDecimal(calls).multiply(decimal(price.stringOrNull("webSearchUSDPerCall") ?: throw HelperFailure(HelperError.PRICE_UNKNOWN)))
    fun usage(value: JSONObject, explicitCache: Boolean, single30m: Boolean = true): HelperUsage {
        try {
            val input = value.getLong("input_tokens"); val output = value.getLong("output_tokens")
            val d = value.getJSONObject("input_tokens_details"); val cached = d.getLong("cached_tokens")
            val reasoning = value.getJSONObject("output_tokens_details").getLong("reasoning_tokens")
            val w = d.longOrNull("cache_write_tokens") ?: if (explicitCache) throw HelperFailure(HelperError.UNCERTAIN_COST) else 0
            val split = d.optJSONObject("cache_write_tokens_details")
            val w30 = split?.longOrNull("ttl_30m_tokens") ?: if (single30m) w else -1
            val w12 = split?.longOrNull("ttl_12h_tokens") ?: if (single30m) 0 else -1
            if (w30 !in countsAllowed || w12 !in countsAllowed || w30 + w12 != w || cached !in countsAllowed || cached + w > input || reasoning !in 0..output) throw HelperFailure(HelperError.UNCERTAIN_COST)
            return HelperUsage(input, cached, w30, w12, output, reasoning)
        } catch (_: Exception) { throw HelperFailure(HelperError.UNCERTAIN_COST) }
    }
    fun reservation(input: Long, model: HelperModel, available: Long, outputCeiling: Long = 12000): Pair<Long, Long> {
        if (input !in 0..HelperLimits.INPUT_TOKENS || input > model.maxInput || input > model.context-4000) throw HelperFailure(HelperError.INPUT_LIMIT)
        val r = rates(model.price, input); val inputCost = BigDecimal(input).multiply(maxOf(r[0]!!, r[2] ?: r[0]!!)).movePointLeft(6)
        val left = BigDecimal(available).divide(BigDecimal(1_000_000_000)) - inputCost
        if (left.signum() < 0) throw HelperFailure(HelperError.QUESTION_LIMIT)
        val affordable = if (r[4]!!.signum() == 0) outputCeiling else left.multiply(BigDecimal(1_000_000)).divide(r[4], 0, RoundingMode.FLOOR).longValueExact()
        val output = minOf(outputCeiling, model.maxOutput, model.context - input, affordable)
        if (output < 4000) throw HelperFailure(HelperError.QUESTION_LIMIT)
        return output to nano(inputCost + BigDecimal(output).multiply(r[4]!!).movePointLeft(6))
    }
}
internal class HelperRedactor(val correspondence: MutableMap<String, String> = linkedMapOf(), val source: String? = null) {
    val counts = linkedMapOf<String, Int>()
    private val networks = linkedMapOf<String, String>()
    private fun placeholder(raw: String, key: String, category: String): String {
        counts[category] = (counts[category] ?: 0) + 1
        return correspondence.getOrPut("$category:$key") {
            val n = correspondence.keys.count { it.startsWith("$category:") } + 1
            "[${source?.let { "$it:" } ?: ""}$category$n]".also { correspondence["inverse:$it"] = raw }
        }
    }
    private fun replace(text: String, pattern: String, transform: (String) -> String): String {
        val markers=correspondence.keys.filter {it.startsWith("inverse:")}.map {Regex.escape(it.removePrefix("inverse:"))}+Regex.escape("[비밀값 지움]")
        val protected = Regex((markers+"\\[(?:(?:폰|맥):)?(?:전화|이메일|BT|IP|공인IP|앱|기기|창|Mac|폰|Wi-Fi)[0-9]+]"+"망[A-Z]+\\.[0-9]+").joinToString("|")).findAll(text).map { it.range }.toList()
        return Regex(pattern).replace(text) { m -> if (protected.any { it.first <= m.range.last && m.range.first <= it.last }) m.value else transform(m.value) }
    }
    fun redact(text: String, known: Map<String, String> = emptyMap()): String {
        var v = text
        SECRET_PATTERNS.forEach { pattern -> v = pattern.replace(v) {
            counts["비밀값"] = (counts["비밀값"] ?: 0) + 1
            "[비밀값 지움]"
        } }
        v = redactNames(v, known)
        v = replace(v, "(?i)\\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\\b") { placeholder(it, it.lowercase(), "BT") }
        v = replace(v, "(?<![0-9])(?:\\+82[ -]?10|010)[ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])") { raw ->
            val digits = raw.filter(Char::isDigit); placeholder(raw, if (digits.startsWith("82")) "0" + digits.drop(2) else digits, "전화") }
        v = replace(v, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}") { placeholder(it, it.lowercase(), "이메일") }
        v = replace(v, "(?<![0-9.])(?:[0-9]{1,3}\\.){3}[0-9]{1,3}(?![0-9.])") { raw ->
            val p = raw.split('.').map(String::toInt)
            if (p.any { it > 255 }) raw
            else if (p[0] == 10 || (p[0] == 172 && p[1] in 16..31) || (p[0] == 192 && p[1] == 168)) {
                val net = correspondence.getOrPut("network:" + p.take(3).joinToString(".")) { "망${('A'.code + correspondence.keys.count { it.startsWith("network:") } % 26).toChar()}" }
                counts["IP"] = (counts["IP"] ?: 0) + 1
                "$net.${p[3]}".also { correspondence["inverse:$it"] = raw }
            } else placeholder(raw, p.joinToString("."), "공인IP") }
        v = replace(v, "(?i)(?<![a-z0-9:])(?:[0-9a-f]{0,4}:){2,}[0-9a-f]{0,4}(?:%[a-z0-9]+)?(?![a-z0-9:])") { raw ->
            runCatching { val bytes = InetAddress.getByName(raw.substringBefore('%')).address
                placeholder(raw, bytes.joinToString("") { "%02x".format(it) }, "IP") }.getOrDefault(raw) }
        v = replace(v, "/(?:Users|home)/[^/\\s]+/") { counts["경로"] = (counts["경로"] ?: 0) + 1; "~/" }
        v = replace(v, "\\b(?:com|org|net|io|local)\\.[A-Za-z0-9_]+(?:\\.[A-Za-z0-9_$]+)+\\b") { raw ->
            if (raw.startsWith("local.androidrelay.") || raw.startsWith("com.android.")) raw else placeholder(raw, raw, "앱") }
        return v
    }
    private fun redactNames(text: String, known: Map<String, String>): String =
        known.entries.sortedWith(compareByDescending<Map.Entry<String,String>> { it.key.length }.thenBy { it.key }).filter { it.key.isNotEmpty() }
            .fold(text) { value, (raw, category) -> replace(value, Regex.escape(raw)) { placeholder(it, it, category) } }
    private fun redactNames(value: Any, known: Map<String, String>): Any = when (value) {
        is String -> redactNames(value, known)
        is JSONArray -> JSONArray(value.values().map { redactNames(it, known) })
        is JSONObject -> JSONObject().also { out -> value.keys().forEach { key -> out.put(key, redactNames(value.get(key), known)) } }
        else -> value
    }
    fun redactShellResult(value: JSONObject, known: Map<String, String> = emptyMap()): JSONObject {
        val output = value.optJSONObject("result"); val receipt = value.optJSONObject("receipt"); val recorded = receipt?.optJSONObject("result")
        val rest = value.copy()
        if (output != null) rest.remove("result")
        if (recorded != null) rest.put("receipt", receipt.copy().apply { remove("result") })
        val safe = redact(rest, known) as JSONObject
        if (output != null) safe.put("result", redactNames(output, known))
        if (recorded != null) safe.getJSONObject("receipt").put("result", redactNames(recorded, known))
        return safe
    }
    fun redact(value: Any, known: Map<String,String> = emptyMap()): Any = when (value) {
        is String -> redact(value, known)
        is JSONArray -> JSONArray(value.values().map { redact(it, known) })
        is JSONObject -> JSONObject().also { out -> value.keys().forEach { key -> if (key.lowercase() !in SECRET_FIELDS) out.put(key, redact(value.get(key), known)) } }
        else -> value
    }
    fun redactProviderInput(value:Any,known:Map<String,String> = emptyMap()):Any {
        if(value is JSONObject && value.optString("type") in setOf("input_image","input_file")) {
            val opaque=if(value.optString("type")=="input_image") "image_url" else "file_data"
            return JSONObject().also {out->value.keys().forEach {key->
                if(key.lowercase() !in SECRET_FIELDS) out.put(key,if(key==opaque) value.get(key) else redactProviderInput(value.get(key),known))
            }}
        }
        return when(value) {
            is String->redact(value,known)
            is JSONArray->JSONArray(value.values().map {redactProviderInput(it,known)})
            is JSONObject->JSONObject().also {out->value.keys().forEach {key->if(key.lowercase() !in SECRET_FIELDS) out.put(key,redactProviderInput(value.get(key),known))}}
            else->value
        }
    }
    fun display(text: String) = correspondence.entries.filter { it.key.startsWith("inverse:") }.sortedByDescending { it.key.length }.fold(text) { value, entry -> value.replace(entry.key.removePrefix("inverse:"), entry.value) }
    companion object {
        internal val SECRET_FIELDS = setOf("authorizationtoken","encryptionkey","pairingkey","pairingtoken","refreshtoken","accesstoken","idtoken","password","encrypted_content")
        private const val PATH_ROOT = "(?:Applications|Library|System|Users|Volumes|apex|bin|data|dev|etc|home|mnt|opt|private|proc|sbin|sdcard|storage|system|tmp|usr|var|vendor)"
        private const val PATH_PART = "/(?![A-Za-z0-9_-]{32})(?:[A-Za-z_-]+[0-9]*|[0-9]+)"
        internal const val OPAQUE_SECRET = "(?<![A-Za-z0-9+/_=-])(?=[A-Za-z/_-]*[0-9+=])" +
            "(?!/$PATH_ROOT(?:$PATH_PART){2,}+/?(?![A-Za-z0-9+/_=-]))[A-Za-z0-9+/_-]{33,}={0,2}(?![A-Za-z0-9+/_=-])"
        internal val SECRET_PATTERNS = listOf(
            "(?i)Authorization[ \\t]*:[ \\t]*Bearer[ \\t]+[^\\s\\\"'<>]+",
            "(?i)\\b(?:authorizationToken|encryptionKey|pairingKey|pairingToken)\\b[ \\t]*[\\\"']?[ \\t]*[:=][ \\t]*[\\\"']?[^\\s\\\"',}\\]]+",
            "(?i)sk-[A-Za-z0-9_-]{8,}",
            OPAQUE_SECRET,
            "(?s)-----BEGIN ([A-Z0-9 ]*(?:PRIVATE KEY|CERTIFICATE))-----.*?-----END \\1-----"
        ).map { Regex(it) }
    }
}
internal object HelperSecretRedaction {
    fun apply(value:Any):Any = when(value) {
        is String -> HelperRedactor.SECRET_PATTERNS.fold(value) {text,pattern->pattern.replace(text,"[비밀값 지움]")}
        is JSONArray -> JSONArray(value.values().map(::apply))
        is JSONObject -> JSONObject().also {out->value.keys().forEach {key->
            if (key.lowercase() !in HelperRedactor.SECRET_FIELDS) out.put(key,apply(value.get(key)))
        }}
        else -> value
    }
    fun applyProviderInput(value:Any):Any {
        if(value is JSONObject && value.optString("type") in setOf("input_image","input_file")) {
            val opaque=if(value.optString("type")=="input_image") "image_url" else "file_data"
            return JSONObject().also {out->value.keys().forEach {key->
                if(key.lowercase() !in HelperRedactor.SECRET_FIELDS) out.put(key,if(key==opaque) value.get(key) else applyProviderInput(value.get(key)))
            }}
        }
        return when(value) {
            is String->HelperRedactor.SECRET_PATTERNS.fold(value) {text,pattern->pattern.replace(text,"[비밀값 지움]")}
            is JSONArray->JSONArray(value.values().map(::applyProviderInput))
            is JSONObject->JSONObject().also {out->value.keys().forEach {key->if(key.lowercase() !in HelperRedactor.SECRET_FIELDS) out.put(key,applyProviderInput(value.get(key)))}}
            else->value
        }
    }
}
internal class HelperSSEDecoder {
    private var buffer = byteArrayOf(); private var total = 0; private var event = "message"; private val lines = mutableListOf<String>()
    fun feed(bytes: ByteArray): List<Pair<String, String>> {
        total += bytes.size; if (total > 4 * 1024 * 1024) throw HelperFailure(HelperError.RESPONSE_TOO_LARGE)
        buffer += bytes; val events = mutableListOf<Pair<String, String>>()
        while (true) {
            val newline = buffer.indexOf(10); if (newline < 0) break
            val end = if (newline > 0 && buffer[newline - 1] == 13.toByte()) newline - 1 else newline
            val line = Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(buffer, 0, end)).toString()
            buffer = buffer.copyOfRange(newline + 1, buffer.size)
            when { line.isEmpty() -> { if (lines.isNotEmpty()) events += event to lines.joinToString("\n"); lines.clear(); event = "message" }
                line.startsWith("data:") -> lines += line.drop(5).removePrefix(" ")
                line.startsWith("event:") -> event = line.drop(6).trim() }
        }
        return events
    }
}
internal class HelperResponseAccumulator {
    private val written = StringBuilder(); private var settledChars = 0; private var settledBytes = 0
    val text: String get() = written.toString()
    var terminal: JSONObject? = null; private set
    var refused = false; private set
    val arguments = linkedMapOf<String,String>()
    val webSearch=HelperWebSearch()
    fun consume(json: JSONObject) {
        webSearch.consume(json)
        when (json.optString("type")) {
            "response.output_text.delta" -> append(json.optString("delta"))
            "response.refusal.delta" -> { refused = true; append(json.optString("delta")) }
            "response.function_call_arguments.delta" -> json.getString("item_id").let { arguments[it] = (arguments[it] ?: "") + json.optString("delta") }
            "response.completed", "response.incomplete", "response.failed" -> {
                val response = webSearch.enrich(json.getJSONObject("response"))
                if (terminal != null && !same(terminal, response)) throw HelperFailure(HelperError.PROTOCOL_MISMATCH)
                terminal = response }
            "error" -> terminal=obj("status" to "failed","output" to JSONArray(),"error" to providerError(json))
        }
        terminal?.let(webSearch::enrich)
        terminal?.optJSONObject("error")?.let {error->terminal?.put("error",obj("code" to error.stringOrNull("code"),"param" to error.stringOrNull("param")))}
        if (settledBytes + written.length - settledChars > HelperLimits.ANSWER_BYTES) throw HelperFailure(HelperError.RESPONSE_TOO_LARGE)
        terminal?.let {
            if (it.optJSONArray("output")?.values().orEmpty().filterIsInstance<JSONObject>().flatMap {item->item.optJSONArray("content")?.values().orEmpty()}.filterIsInstance<JSONObject>().any {part->part.optString("type")=="refusal"}) refused=true
            validateOutput(it)
        }
    }
    private fun append(delta: String) {
        written.append(delta)
        val end = if (written.isNotEmpty() && written.last().isHighSurrogate()) written.length - 1 else written.length
        settledBytes += written.substring(settledChars, end).toByteArray().size; settledChars = end
    }
    companion object {
        fun providerError(event:JSONObject)=event.optJSONObject("error") ?: event.takeIf {it.optString("type")=="error"}
        fun validateOutput(terminal:JSONObject) {
            val bytes=terminal.optJSONArray("output")?.values().orEmpty().filterIsInstance<JSONObject>()
                .flatMap {it.optJSONArray("content")?.values().orEmpty()}.filterIsInstance<JSONObject>()
                .sumOf {(it.stringOrNull("text") ?: it.stringOrNull("refusal") ?: "").toByteArray().size.toLong()}
            if (bytes>HelperLimits.ANSWER_BYTES) throw HelperFailure(HelperError.RESPONSE_TOO_LARGE)
        }
    }
}
