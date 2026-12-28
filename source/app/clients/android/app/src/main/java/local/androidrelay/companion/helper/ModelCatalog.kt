package local.androidrelay.companion.helper

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal

internal data class HelperCatalogEntry(
    val id:String,val pageID:String,val efforts:List<String> = emptyList(),val defaultEffort:String?=null,
    val effortSource:String="none",val context:Long?=null,val maxInput:Long?=null,val maxOutput:Long?=null,
    val price:JSONObject?=null,val snapshots:List<String> = listOf(id),val available:Boolean=false,
    val fetchedAtUtcMs:String="0",val shutdownDate:String?=null,val textConversation:Boolean?=null,val keyFeatures:Boolean=false
) {
    val unknownLimits get()=listOf("context" to context,"maxInput" to maxInput,"maxOutput" to maxOutput).filter {it.second==null}.map {it.first}
    fun reason(route:HelperBilling):String?=when {
        route==HelperBilling.CHATGPT_PLAN->null
        textConversation!=true || (route==HelperBilling.API_KEY && !keyFeatures)->"docsUnreadable"
        route==HelperBilling.API_KEY && !available->"notOpenForKey"
        route==HelperBilling.API_KEY && price==null->"priceUnknown"
        unknownLimits.isNotEmpty()->"docsUnreadable"
        else->null
    }
    fun metadata(route:HelperBilling)=obj("effortSource" to effortSource,"defaultKnown" to (defaultEffort!=null),"pageID" to pageID,
        "contextKnown" to (context!=null),"maxInputKnown" to (maxInput!=null),"maxOutputKnown" to (maxOutput!=null),
        "reason" to reason(route),"unknownLimits" to JSONArray(unknownLimits))
    fun model():HelperModel? {
        if (context==null || maxInput==null || maxOutput==null || price==null || textConversation!=true || !keyFeatures) return null
        return HelperModel(id,efforts,defaultEffort,context,maxInput,maxOutput,!price.isNull("write30m"),price,snapshots,available,fetchedAtUtcMs,shutdownDate)
    }
    fun planModel(displayName:String)=HelperPlanModel(id,displayName,efforts,defaultEffort,context,maxInput,maxOutput)
    fun json()=obj("id" to id,"pageID" to pageID,"efforts" to JSONArray(efforts),"defaultEffort" to defaultEffort,"effortSource" to effortSource,
        "context" to context,"maxInput" to maxInput,"maxOutput" to maxOutput,"price" to price,"snapshots" to JSONArray(snapshots),
        "available" to available,"fetchedAtUtcMs" to fetchedAtUtcMs,"shutdownDate" to shutdownDate,"textConversation" to textConversation,"keyFeatures" to keyFeatures)
    companion object {
        fun fromModel(m:HelperModel)=HelperCatalogEntry(m.id,m.price.optString("source").substringAfterLast('/').removeSuffix(".md").ifEmpty {m.id},
            m.efforts,m.defaultEffort,if(m.efforts.isEmpty()) "none" else "page",m.context,m.maxInput,m.maxOutput,m.price,m.snapshots,m.available,m.fetchedAtUtcMs,m.shutdownDate,true,true)
        fun parse(v:JSONObject)=HelperCatalogEntry(v.getString("id"),v.getString("pageID"),v.getJSONArray("efforts").values().map {it as String},v.stringOrNull("defaultEffort"),v.getString("effortSource"),
            v.longOrNull("context"),v.longOrNull("maxInput"),v.longOrNull("maxOutput"),v.optJSONObject("price"),v.getJSONArray("snapshots").values().map {it as String},
            v.getBoolean("available"),v.getString("fetchedAtUtcMs"),v.stringOrNull("shutdownDate"),if(v.isNull("textConversation")) null else v.getBoolean("textConversation"),v.getBoolean("keyFeatures"))
    }
}

internal object HelperCatalogParser {
    fun section(name: String, page: String, level: Int = 2): String {
        val heading=Regex("(?m)^"+"#".repeat(level)+" "+Regex.escape(name)+"[ \\t]*\\r?$").find(page) ?: throw HelperFailure(HelperError.PRICE_UNKNOWN)
        val rest=page.substring(heading.range.last+1).trimStart('\r','\n')
        val next=Regex("(?m)^#{1,$level} ").find(rest)?.range?.first ?: rest.length
        return rest.substring(0,next)
    }
    private fun optionalSection(name:String,page:String,level:Int=2)=runCatching {section(name,page,level)}.getOrDefault("")
    private fun matches(pattern: String, text: String) = Regex(pattern, RegexOption.DOT_MATCHES_ALL).findAll(text).map { it.groupValues }.toList()
    fun list(value: JSONObject): List<JSONObject> {
        require(value.getString("object") == "list"); val ids = mutableSetOf<String>()
        return value.getJSONArray("data").values().map { raw ->
            val row = raw as JSONObject; HelperWire.bounded(row.get("id")); HelperWire.bounded(row.get("owned_by"))
            require(row.getString("id").matches(Regex("[a-zA-Z0-9._:-]+")) && row.getLong("created") >= 0 && ids.add(row.getString("id")))
            if (!row.isNull("shutdown_date")) require(row.getString("shutdown_date").matches(Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}")))
            obj("id" to row.get("id"), "created" to row.get("created"), "owned_by" to row.get("owned_by"), "shutdown_date" to row.opt("shutdown_date"))
        }
    }
    fun featured(page: String) = pageIDs(optionalSection("Featured models",page))
    fun pageIDs(index: String) = matches("/api/docs/models/([a-zA-Z0-9._-]+)",index).map { it[1].removeSuffix(".md") }.filter { it!="all" }.distinct()
    fun documentedIDs(page:String):List<String> {
        val sections=listOf("Snapshots","Model IDs").mapNotNull {runCatching {section(it,page)}.getOrNull()}
        return if(sections.isEmpty()) matches("Model ID: `([^`]+)`",page).map {it[1]}.distinct()
        else matches("(?m)^- `([^`]+)`",sections.joinToString("\n")).map {it[1]}.distinct()
    }
    fun isConversationID(id:String)=!Regex("(?:^|[-_.:])(?:image|speech|tts|audio|realtime|live|transcribe|transcription|whisper|embedding|moderation|sora|dall-e)(?:$|[-_.:])",RegexOption.IGNORE_CASE).containsMatchIn(id)
    private fun textConversation(page:String):Boolean? {
        val details=optionalSection("Model details",page)
        val modalities=listOf("Input","Output").mapNotNull {direction->
            matches("(?:^|\\n)- $direction modalities: ([^\\r\\n]+)",details).firstOrNull()?.get(1)?.split(',')?.map(String::trim)
        }
        if (modalities.any {"text" !in it}) return false
        return if (modalities.size==2) true else null
    }
    fun hasPageEfforts(page:String)=Regex("`reasoning\\.effort` supports ([^.]+)\\.").containsMatchIn(page)
    private data class Efforts(val values:List<String>,val default:String?,val source:String)
    private fun efforts(id:String,pageID:String,page:String,guide:String?):Efforts {
        val old=matches("`reasoning\\.effort` supports ([^.]+)\\.",page).firstOrNull()?.get(1)
        if (old!=null) return Efforts(matches("`([a-z]+)`",old).map {it[1]}.distinct(),matches("`([a-z]+)` \\(default\\)",old).firstOrNull()?.get(1),"page")
        if (guide==null) return Efforts(emptyList(),null,"none")
        val prose=(optionalSection("Reasoning effort",guide)+"\n"+optionalSection("Reasoning mode",guide)).replace(Regex("```[\\s\\S]*?```"),"")
            .lineSequence().filterNot {it.trimStart().startsWith('|')}.joinToString(" ").replace(Regex("\\[([^]]+)]\\([^)]*\\)"),"$1")
        val general=matches("Supported values are model-dependent and can include ([^.]+)\\.",prose).firstOrNull()?.get(1) ?: return Efforts(emptyList(),null,"none")
        val values=matches("`([a-z]+)`",general).map {it[1]}.distinct()
        val modelID=matches("Model ID: `([^`]+)`",page).firstOrNull()?.get(1) ?: id
        val names=listOf(id,modelID,pageID).distinct().map {name->Regex("(?<![a-zA-Z0-9])"+name.split('-').joinToString("[- ]") {Regex.escape(it)}+"(?![a-zA-Z0-9.-])",RegexOption.IGNORE_CASE)}
        val sentences=prose.split(Regex("(?<=[.!?])\\s+(?=[A-Z`])"))
        val named=sentences.filter {sentence->names.any {it.containsMatchIn(sentence)}}
        if (named.isEmpty()) return Efforts(emptyList(),null,"none")
        val rejected=mutableSetOf<String>();var default:String?=null
        for (sentence in named) {
            for (rule in Regex("(?:does not support|do not support|rejects? requests that set)(.*?)(?=\\.\\s|$)",RegexOption.IGNORE_CASE).findAll(sentence)) {
                val prefix=sentence.substring(0,rule.range.first)
                if (names.none {it.containsMatchIn(prefix)}) continue
                matches("`([a-z]+)`",rule.groupValues[1].substringBefore("defaults")).map {it[1]}.filter {it in values}.forEach(rejected::add)
            }
            for (rule in Regex("defaults? to `([a-z]+)`",RegexOption.IGNORE_CASE).findAll(sentence)) {
                if (names.any {it.containsMatchIn(sentence.substring(0,rule.range.first))} && rule.groupValues[1] in values) default=rule.groupValues[1]
            }
        }
        return Efforts(values.filter {it !in rejected},default?.takeIf {it !in rejected},"guide")
    }
    private fun price(id:String,pageID:String,page:String,pricing:String):JSONObject?=runCatching {
        val pricingPage=optionalSection("Pricing",page);val table=optionalSection("Text tokens",pricingPage,3)
        val rates=mutableMapOf<String,String>()
        for (line in table.lines()) {
            val fields=line.split('|').map(String::trim).filter(String::isNotEmpty);val label=fields.firstOrNull() ?: continue
            if (label !in setOf("Input","Cached input","Cache writes","Output")) continue
            require(fields.size==3 && fields[1].startsWith('$') && fields[2]=="1M tokens")
            val amount=fields[1].drop(1);require(HelperMoney.decimal(amount)<BigDecimal(1000));rates[label]=amount
        }
        val cells=optionalSection("Standard pricing data",pricing,3).lines().map {it.split('|').drop(1).dropLast(1).map(String::trim)}.firstOrNull {it.firstOrNull()==pageID}.orEmpty()
        fun money(index:Int):BigDecimal?=cells.getOrNull(index)?.takeIf {it.startsWith('$')}?.drop(1)?.let {HelperMoney.decimal(it).also {d->require(d<BigDecimal(1000))}}
        for((label,index) in listOf("Input" to 1,"Output" to 2,"Cached input" to 3)) {
            if(rates[label]==null) money(index)?.let {rates[label]=it.toPlainString()}
        }
        if(cells.size==11 && rates["Cache writes"]==null) money(4)?.let {rates["Cache writes"]=it.toPlainString()}
        val input=rates["Input"] ?: throw HelperFailure(HelperError.PRICE_UNKNOWN)
        val output=rates["Output"] ?: throw HelperFailure(HelperError.PRICE_UNKNOWN)
        rates["Cached input"]?.let {require(HelperMoney.decimal(it)<=HelperMoney.decimal(input))}
        val old=matches("more than ([0-9]+)K input tokens are priced at ([0-9.]+)x input and cache rates and ([0-9.]+)x output for the full request",pricingPage).firstOrNull()
        val threshold=matches("more than ([0-9]+(?:\\.[0-9]+)?)K input tokens",pricingPage).firstOrNull()?.get(1)?.toBigDecimal()?.multiply(BigDecimal(1000))?.longValueExact()
        val hasLong=pricingPage.contains("long-context") || pricingPage.contains("more than")
        fun ratio(short:Int,long:Int):String? {
            val a=money(short) ?: return null;val b=money(long) ?: return null
            return if(a.signum()>0) b.divide(a).stripTrailingZeros().toPlainString() else null
        }
        val longInput=if(cells.size==11) ratio(1,6) else null
        val longOutput=if(cells.size==11) ratio(2,7) else null
        val standardLong=cells.size==11 && cells.drop(6).any {it !in setOf("-","\u2014","N/A","")}
        if(standardLong) require(threshold!=null && longInput!=null && longOutput!=null)
        if(standardLong) for((short,long) in listOf(3 to 8,4 to 9,5 to 10)) {
            val a=money(short);val b=money(long)
            require((a==null)==(b==null))
            if(a!=null && b!=null) require(b.compareTo(a.multiply(BigDecimal(longInput!!)))==0)
        }
        if(hasLong) require(threshold!=null && ((longInput!=null && longOutput!=null) || old!=null))
        obj("id" to id,"tier" to "default","input" to input,"output" to output,"cached" to rates["Cached input"],"write30m" to rates["Cache writes"],
            "write12h" to if(cells.size==11) money(5)?.toPlainString() else null,"longThreshold" to threshold,
            "longInputMultiplier" to (longInput ?: old?.get(2) ?: "1"),"longOutputMultiplier" to (longOutput ?: old?.get(3) ?: "1"),
            "source" to "https://developers.openai.com/api/docs/models/$pageID.md")
    }.getOrNull()
    fun entry(id:String,pageID:String,page:String,pricing:String,now:Long,available:Boolean,shutdown:String?=null,guide:String?=null):HelperCatalogEntry {
        val ids=documentedIDs(page);val identified=id in ids
        val details=optionalSection("Model details",page);val features=optionalSection("Supported features",page);val endpoints=optionalSection("Endpoints",page)
        fun count(pattern:String)=matches(pattern,details).firstOrNull()?.get(1)?.replace(",","")?.toLongOrNull()?.takeIf {it>0}
        val reasoning=efforts(id,pageID,page,guide)
        val canonical=matches("Model ID: `([^`]+)`",page).firstOrNull()?.get(1) ?: pageID
        return HelperCatalogEntry(id,pageID,reasoning.values,reasoning.default,reasoning.source,
            count("([0-9,]+) context window"),count("Maximum input tokens: ([0-9,]+)"),count("([0-9,]+) max output tokens"),
            price(id,canonical,page,pricing),ids.ifEmpty {listOf(id)},available,now.toString(),shutdown,
            if(identified) textConversation(page) else null,
            identified && listOf("streaming","function_calling","structured_outputs").all {Regex("(?m)^- $it\\s*$").containsMatchIn(features)} && endpoints.contains("| Responses | `v1/responses` | Supported |"))
    }
    fun parse(id:String,page:String,pricing:String,now:Long,available:Boolean,shutdown:String?=null,guide:String?=null):HelperModel {
        val pageID=matches("Model ID: `([^`]+)`",page).firstOrNull()?.get(1) ?: id
        val entry=entry(id,pageID,page,pricing,now,available,shutdown,guide)
        return entry.model() ?: throw HelperFailure(if(entry.textConversation==true && entry.keyFeatures && entry.price==null) HelperError.PRICE_UNKNOWN else HelperError.MODEL_UNAVAILABLE)
    }
    fun planList(value:JSONObject):List<HelperPlanModel> {
        val seen=mutableSetOf<String>()
        return value.getJSONArray("models").values().map {it as JSONObject}.filter {it.optString("visibility")=="list"}.map {
            HelperWire.bounded(it.get("slug"));val id=it.getString("slug");if (!seen.add(id)) throw HelperFailure(HelperError.PROTOCOL_MISMATCH)
            HelperPlanModel(id,it.getString("display_name"))
        }.filter {isConversationID(it.id)}
    }
    fun applyingPlanMetadata(models:List<HelperPlanModel>,pageID:String,page:String,guide:String?=null):List<HelperPlanModel> {
        val ids=documentedIDs(page)
        return models.mapNotNull {model->
            if (model.id!=pageID && model.id !in ids) model
            else if (textConversation(page)==false) null
            else runCatching {planMetadata(model,page,guide)}.getOrDefault(model)
        }
    }
    fun planMetadata(model:HelperPlanModel,page:String,guide:String?=null):HelperPlanModel {
        if (!isConversationID(model.id) || model.id !in documentedIDs(page) || textConversation(page)!=true) throw HelperFailure(HelperError.MODEL_UNAVAILABLE)
        return entry(model.id,model.id,page,"",0,true,guide=guide).planModel(model.displayName)
    }
    fun merge(old: HelperModel, new: HelperModel): Pair<HelperModel, Boolean> {
        val effective = new.price.copy(); var pending = false
        for (key in listOf("input", "output", "cached", "write30m", "write12h", "longInputMultiplier", "longOutputMultiplier")) {
            val a = old.price.stringOrNull(key)?.let(HelperMoney::decimal); val b = new.price.stringOrNull(key)?.let(HelperMoney::decimal)
            if (a != b) {
                if (a != null && b != null) { if (a.min(b).signum() == 0 || a.max(b) >= a.min(b) * BigDecimal(2)) pending = true; if (b < a) effective.put(key, old.price.get(key)) }
                else { pending = true; if (b == null) effective.put(key, old.price.opt(key) ?: JSONObject.NULL) }
            }
        }
        val a = old.price.longOrNull("longThreshold"); val b = new.price.longOrNull("longThreshold")
        if (a != b) { if (a == null || b == null || maxOf(a, b) >= minOf(a, b) * 2) pending = true; effective.put("longThreshold", minOf(a ?: Long.MAX_VALUE, b ?: Long.MAX_VALUE).takeIf { it != Long.MAX_VALUE } ?: JSONObject.NULL) }
        return (if (pending) new.copy(price = effective) else new) to pending
    }
    fun json(m: HelperModel) = obj("id" to m.id, "efforts" to JSONArray(m.efforts), "defaultEffort" to m.defaultEffort, "context" to m.context, "maxInput" to m.maxInput, "maxOutput" to m.maxOutput, "explicitCache" to m.explicitCache, "price" to m.price, "snapshots" to JSONArray(m.snapshots), "available" to m.available, "fetchedAtUtcMs" to m.fetchedAtUtcMs, "shutdownDate" to m.shutdownDate)
    fun model(v: JSONObject) = HelperModel(v.getString("id"), v.getJSONArray("efforts").values().map { it as String }, v.stringOrNull("defaultEffort"), v.getLong("context"), v.getLong("maxInput"), v.getLong("maxOutput"), v.getBoolean("explicitCache"), v.getJSONObject("price"), v.getJSONArray("snapshots").values().map { it as String }, v.getBoolean("available"), v.getString("fetchedAtUtcMs"), v.stringOrNull("shutdownDate"))
}
internal data class HelperCatalogRefreshState(val refreshing:Boolean=false,val lastRefreshedAtUtcMs:String?=null,val lastRefreshError:HelperError?=null)

internal class ModelCatalog(private val store:HelperStore,private val keys:HelperKeyProvider,private val http:HelperTransport,
    private val docs:HelperTransport,private val scope:CoroutineScope,private val seed:ByteArray,private val clock:HelperClock=HelperClock(),private val plan:HelperPlanProvider=HelperNoPlanProvider,
    private val workers:HelperInferenceWorkers=HelperInferenceWorkers()) {
    companion object {const val FORMAT_VERSION=1}
    private val lock=Mutex();private var refreshTask:Deferred<Unit>?=null
    private val refreshMutable=MutableStateFlow(HelperCatalogRefreshState());val refreshState=refreshMutable.asStateFlow()
    private val models=linkedMapOf<String,HelperModel>();private val entries=linkedMapOf<String,HelperCatalogEntry>()
    private val planEntries=linkedMapOf<String,HelperCatalogEntry>()
    private val pending=linkedMapOf<String,HelperModel>();private val pendingBases=linkedMapOf<String,HelperModel>()
    private var staleModels=emptySet<String>();private var availability=emptyList<JSONObject>();private var featured=emptyList<String>();private var pageOrder=emptyList<String>()
    private var lastRefresh=0L;private var formatVersion=0;private var error:HelperError?=null
    private var planRows=emptyList<HelperPlanModel>();private var planFor:HelperPlanStatus?=null;private var lastPlanRefresh=0L;private var planError:HelperError?=null
    suspend fun load() {val value=store.catalog();lock.withLock {
        (value ?: JSONObject(String(seed))).getJSONArray("models").values().forEach {HelperCatalogParser.model(it as JSONObject).let {m->models[m.id]=m}}
        value?.optJSONArray("pending")?.values()?.forEach {HelperCatalogParser.model(it as JSONObject).let {m->pending[m.id]=m}}
        value?.optJSONArray("pendingBases")?.values()?.forEach {HelperCatalogParser.model(it as JSONObject).let {m->pendingBases[m.id]=m}}
        value?.optJSONArray("entries")?.values()?.forEach {HelperCatalogEntry.parse(it as JSONObject).let {entry->entries[entry.id]=entry}}
        if (entries.isEmpty()) models.values.forEach {entries[it.id]=HelperCatalogEntry.fromModel(it)}
        staleModels=value?.optJSONArray("staleModels")?.values()?.map {it as String}?.toSet() ?: emptySet()
        availability=value?.optJSONArray("availability")?.values()?.map {it as JSONObject} ?: emptyList()
        featured=value?.optJSONArray("featured")?.values()?.map {it as String} ?: emptyList()
        pageOrder=value?.optJSONArray("pageOrder")?.values()?.map {it as String} ?: emptyList()
        lastRefresh=value?.stringOrNull("fetchedAtUtcMs")?.toLong() ?: 0
        lastPlanRefresh=value?.stringOrNull("lastPlanRefreshedAtUtcMs")?.toLong() ?: 0
        formatVersion=value?.optInt("formatVersion") ?: 0
        error=value?.stringOrNull("error")?.let {saved->HelperError.entries.firstOrNull {it.name==saved || it.wireCode==saved}}
        publishRefresh()
    }}
    private fun publishRefresh(refreshing:Boolean=refreshMutable.value.refreshing) {
        refreshMutable.value=HelperCatalogRefreshState(refreshing,maxOf(lastRefresh,lastPlanRefresh).takeIf {it>0}?.toString(),error ?: planError)
    }
    private fun unavailable(entry:HelperCatalogEntry,route:HelperBilling):HelperFailure? {
        val reason=entry.reason(route) ?: return null
        return HelperFailure(if(reason=="priceUnknown") HelperError.PRICE_UNKNOWN else HelperError.MODEL_UNAVAILABLE,
            obj("reason" to reason,"model" to entry.id,"unknownLimits" to JSONArray(entry.unknownLimits)))
    }
    suspend fun model(id:String)=lock.withLock {
        entries[id]?.let {unavailable(it,HelperBilling.API_KEY)?.let {failure->throw failure}}
        models[id] ?: throw HelperFailure(HelperError.MODEL_UNAVAILABLE)
    }
    suspend fun validateJudge(id:String,effort:String?) {
        if(lock.withLock {planRows.any {it.id==id && (effort==null || effort in it.efforts)}}) return
        val key=model(id)
        if(effort!=null && effort !in key.efforts) throw HelperFailure(HelperError.MODEL_UNAVAILABLE)
    }
    private fun ordered(values:Collection<HelperCatalogEntry>):List<HelperCatalogEntry> {
        val order=(featured+pageOrder).distinct().withIndex().associate {it.value to it.index}
        return values.sortedWith(compareBy<HelperCatalogEntry> {order[it.pageID] ?: Int.MAX_VALUE}.thenBy {it.id})
    }
    suspend fun models(route:HelperBilling):List<JSONObject> =lock.withLock {
        val values=when(route) {
            HelperBilling.API_KEY->ordered(entries.values).filter {it.reason(route)==null}.mapNotNull {models[it.id]?.takeIf {m->m.available}?.let(HelperCatalogParser::json)}
            HelperBilling.CHATGPT_PLAN->planRows.map {it.json()}
        }
        values.map {it.put("routes",JSONArray(listOf(route.wire))).put("available",true)}
    }
    private fun displayEntries(route:HelperBilling)=if(route==HelperBilling.API_KEY) ordered(entries.values) else planRows.mapNotNull {planEntries[it.id]}
    private fun displayRows(route:HelperBilling):List<JSONObject> = displayEntries(route).map {entry->
        val value=entry.json();val reason=entry.reason(route)
        value.put("available",reason==null).put("routes",JSONArray(if(reason==null) listOf(route.wire) else emptyList<String>()))
            .put("metadata",entry.metadata(route)).put("notOfferedReason",reason ?: JSONObject.NULL)
        if(route==HelperBilling.CHATGPT_PLAN) value.put("price",JSONObject.NULL).put("displayName",planRows.firstOrNull {it.id==entry.id}?.displayName ?: entry.id)
        value
    }
    suspend fun displayModels(route:HelperBilling):List<JSONObject> =lock.withLock {displayRows(route)}
    private fun notOfferedRows(route:HelperBilling)=displayEntries(route).mapNotNull {entry->
        entry.reason(route)?.let {obj("id" to entry.id,"reason" to it,"unknownLimits" to JSONArray(entry.unknownLimits))}
    }
    suspend fun notOffered(route:HelperBilling):List<JSONObject> =lock.withLock {notOfferedRows(route)}
    suspend fun planModel(id:String):HelperPlanModel {
        val status=plan.status();checkCancellation()
        if (lock.withLock {status!=planFor || clock.utc()-lastPlanRefresh>=86_400_000}) {
            try {refresh()} catch (e:Exception) {checkCancellation(e);if (lock.withLock {planRows.isEmpty() || status!=planFor}) throw e}
        }
        return lock.withLock {
            val model=planRows.firstOrNull {it.id==id && status==planFor && status.state==HelperPlanState.SIGNED_IN}
                ?: throw HelperFailure(planError ?: HelperError.MODEL_UNAVAILABLE)
            when(val error=planError) {
                null,HelperError.OFFLINE,HelperError.UNAVAILABLE,HelperError.DEADLINE,HelperError.SERVER_UNAVAILABLE,
                HelperError.RATE_LIMITED,HelperError.RETRY_LATER,HelperError.PROVIDER_DATA_UNREADABLE,
                HelperError.PROTOCOL_MISMATCH,HelperError.TOO_LARGE->model
                else->throw HelperFailure(error)
            }
        }
    }
    private fun snapshot()=obj("formatVersion" to formatVersion,"models" to JSONArray(models.values.sortedBy {it.id}.map(HelperCatalogParser::json)),
        "entries" to JSONArray(ordered(entries.values).map {it.json()}),"availability" to JSONArray(availability),"staleModels" to JSONArray(staleModels.sorted()),
        "featured" to JSONArray(featured),"pageOrder" to JSONArray(pageOrder),"pendingBases" to JSONArray(pendingBases.values.sortedBy {it.id}.map(HelperCatalogParser::json)),
        "pending" to JSONArray(pending.values.sortedBy {it.id}.map(HelperCatalogParser::json)),"fetchedAtUtcMs" to lastRefresh.toString(),
        "lastPlanRefreshedAtUtcMs" to lastPlanRefresh.toString(),"error" to error?.name)
    suspend fun state()=lock.withLock {
        val keyRows=displayRows(HelperBilling.API_KEY).associateBy {it.getString("id")};val planValues=displayRows(HelperBilling.CHATGPT_PLAN).associateBy {it.getString("id")}
        val all=displayEntries(HelperBilling.CHATGPT_PLAN)+ordered(entries.values.filter {it.id !in planValues})
        val metadata=obj(*HelperBilling.entries.map {route->route.wire to obj(*(if(route==HelperBilling.API_KEY) entries else planEntries).map {(id,entry)->id to entry.metadata(route)}.toTypedArray())}.toTypedArray())
        snapshot().put("models",JSONArray(all.map {entry->
            val key=keyRows[entry.id];val p=planValues[entry.id];val value=(key ?: p!!).copy()
            val routes=listOfNotNull("apiKey".takeIf {key?.optBoolean("available")==true},"chatgptPlan".takeIf {p?.optBoolean("available")==true})
            value.put("routes",JSONArray(routes)).put("available",routes.isNotEmpty()).apply {if(p!=null) put("displayName",p.getString("displayName"))}
        })).put("metadata",metadata).put("notOffered",obj(*HelperBilling.entries.map {it.wire to JSONArray(notOfferedRows(it))}.toTypedArray()))
            .put("refreshing",refreshMutable.value.refreshing).put("lastRefreshedAtUtcMs",refreshMutable.value.lastRefreshedAtUtcMs ?: JSONObject.NULL)
            .put("lastRefreshError",refreshMutable.value.lastRefreshError?.wireCode ?: JSONObject.NULL).put("planError",planError?.wireCode ?: JSONObject.NULL)
    }
    suspend fun accept(id:String) {val state=lock.withLock {
        val next=pending.remove(id) ?: throw HelperFailure(HelperError.NOT_FOUND)
        models[id]=next.copy(available=entries[id]?.reason(HelperBilling.API_KEY)==null)
        entries[id]?.let {if(it.price!=null) entries[id]=it.copy(price=next.price)}
        pendingBases.remove(id);snapshot()
    };try {store.saveCatalog(state)} catch(e:Exception) {load();throw e}}
    suspend fun refreshAfterKeyChange() {
        lock.withLock {refreshTask}?.join()
        refresh(true)
    }
    suspend fun refresh(force:Boolean=false) {
        checkCancellation();val ticket=workers.register();var ownsTicket=false
        val work=try {lock.withLock {
            ticket.check();refreshTask?.takeUnless {it.isCompleted}?.let {return@withLock it}
            scope.async(ticket,start=CoroutineStart.LAZY) {
                lock.withLock {publishRefresh(true)}
                try {refreshIfNeeded(force)}
                catch(e:Exception) {checkCancellation(e);lock.withLock {error=(e as? HelperFailure)?.code ?: HelperError.OFFLINE};throw e}
                finally {withContext(NonCancellable) {lock.withLock {publishRefresh(false)}}}
            }.also {task->ownsTicket=true;task.invokeOnCompletion {ticket.finish()};ticket.attach {task.cancel()};refreshTask=task}
        }} catch(e:Exception) {ticket.finish();throw e}
        if(!ownsTicket) ticket.finish();work.start()
        try {work.await();ticket.check();checkCancellation()}
        finally {withContext(NonCancellable) {lock.withLock {if(refreshTask===work && work.isCompleted) refreshTask=null}}}
    }
    private suspend fun refreshIfNeeded(force:Boolean) {
        checkCancellation();val status=plan.status();val hasKey=keys.status()==HelperKeyState.AVAILABLE;checkCancellation()
        val (keyDue,planDue)=lock.withLock {
            if(status!=planFor) {planRows=emptyList();planEntries.clear();planError=null}
            val keyDue=hasKey && (force || formatVersion<FORMAT_VERSION || clock.utc()-lastRefresh>=86_400_000)
            val planDue=status.state==HelperPlanState.SIGNED_IN && (force || status!=planFor || clock.utc()-lastPlanRefresh>=86_400_000)
            if(status.state!=HelperPlanState.SIGNED_IN) {planRows=emptyList();planEntries.clear();planFor=status}
            if(!keyDue && !planDue) {if(force && !hasKey && status.state!=HelperPlanState.SIGNED_IN) throw HelperFailure(HelperError.NO_KEY);return}
            keyDue to planDue
        }
        fetch(status,keyDue,planDue)
    }
    private suspend fun checkCancellation(error:Exception?=null) {
        val context=currentCoroutineContext();context.ensureActive();context[HelperInferenceWorkers.Work]?.check()
        if (error!=null && (error is CancellationException || (error as? HelperFailure)?.code==HelperError.CANCELLED)) throw error
    }
    private suspend fun get(url:String,api:Boolean=false,planRoute:Boolean=false):ByteArray {
        var refreshed=false
        while (true) {
            checkCancellation()
            val auth=when {planRoute->plan.authorizationHeader();api->keys.authorizationHeader();else->null}
            checkCancellation()
            val response=(if (api || planRoute) http else docs).open(HelperHttpRequest(url,"GET",authorization=auth))
            currentCoroutineContext()[HelperInferenceWorkers.Work]?.attach(response.cancel)
            val bytes=java.io.ByteArrayOutputStream()
            try {checkCancellation();response.bytes.collect {checkCancellation();bytes.write(it);if (bytes.size()>4*1024*1024) throw HelperFailure(HelperError.TOO_LARGE)};checkCancellation()} finally {response.cancel()}
            if (response.status==200) return bytes.toByteArray()
            if (planRoute) {
                val body=runCatching {JSONObject(bytes.toString("UTF-8"))}.getOrDefault(JSONObject())
                val error=HelperRequestBuilder.planFailure(response.status,body).first
                if (error==HelperError.PLAN_SIGN_IN_REQUIRED && !refreshed) {refreshed=true;if (plan.unauthorized()) continue}
                throw HelperFailure(error)
            }
            throw HelperFailure(HelperError.UNAVAILABLE)
        }
    }
    private suspend fun fetch(status:HelperPlanStatus,keyDue:Boolean,planDue:Boolean) {
        var listed:List<JSONObject>?=null;var keyError:HelperError?=null
        if(keyDue) try {listed=HelperCatalogParser.list(JSONObject(String(get("https://api.openai.com/v1/models",api=true))))}
        catch(e:Exception) {checkCancellation(e);keyError=(e as? HelperFailure)?.code ?: HelperError.OFFLINE}
        var plans=lock.withLock {planRows};var fetchedPlan=false
        if(planDue) try {
            plans=HelperCatalogParser.planList(JSONObject(String(get("https://api.openai.com/v1/models",planRoute=true))));fetchedPlan=true
            lock.withLock {planError=null}
        } catch(e:Exception) {checkCancellation(e);lock.withLock {planError=(e as? HelperFailure)?.code ?: HelperError.OFFLINE};if(listed==null) throw e}
        if(listed==null && !fetchedPlan) throw HelperFailure(keyError ?: HelperError.NO_KEY)
        val previous=lock.withLock {models.toMap()};val oldEntries=lock.withLock {entries.toMap()}
        var pricing=""
        if(listed!=null) try {pricing=String(get("https://developers.openai.com/api/docs/pricing.md"))}
        catch(e:Exception) {checkCancellation(e);keyError=(e as? HelperFailure)?.code ?: HelperError.OFFLINE}
        var index="";var indexError:Exception?=null
        try {index=String(get("https://developers.openai.com/api/docs/models.md"));if(HelperCatalogParser.pageIDs(index).isEmpty()) throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE)}
        catch(e:Exception) {checkCancellation(e);indexError=e}
        val groups=if(indexError==null) HelperCatalogParser.featured(index) else lock.withLock {featured}
        val pageIDs=if(indexError==null) (groups+HelperCatalogParser.pageIDs(index)).distinct() else emptyList()
        val listedByID=listed.orEmpty().associateBy {it.getString("id")}
        val updatedEntries=linkedMapOf<String,HelperCatalogEntry>();val updatedPlan=linkedMapOf<String,HelperCatalogEntry>()
        val excluded=mutableSetOf<String>();val planExcluded=mutableSetOf<String>()
        var guide:String?=null;var guideFetched=false
        suspend fun guideFor(page:String):String? {
            if(page.isBlank() || HelperCatalogParser.hasPageEfforts(page)) return null
            if(!guideFetched) {guideFetched=true;try {guide=String(get("https://developers.openai.com/api/docs/guides/reasoning.md"))}
                catch(e:Exception) {checkCancellation(e)}}
            return guide
        }
        for(pageID in pageIDs) {
            val known=oldEntries.values.filter {it.pageID==pageID}.map {it.id}
            val page=try {String(get("https://developers.openai.com/api/docs/models/$pageID.md"))}
            catch(e:Exception) {checkCancellation(e);""}
            val documented=HelperCatalogParser.documentedIDs(page)
            val keyIDs=(documented.filter {it in listedByID}+known.filter {it in listedByID}+listOf(pageID).filter {it in listedByID || it in groups}).distinct().filter(HelperCatalogParser::isConversationID)
            val planIDs=plans.filter {it.id==pageID || it.id in documented}.map {it.id}
            if(keyIDs.isEmpty() && planIDs.isEmpty()) continue
            val reasoning=guideFor(page)
            for(id in keyIDs) {
                val entry=HelperCatalogParser.entry(id,pageID,page,pricing,clock.utc(),id in listedByID,listedByID[id]?.stringOrNull("shutdown_date"),reasoning)
                if(entry.textConversation==false && (id !in previous || id !in listedByID)) {excluded+=id;continue}
                updatedEntries[id]=entry
            }
            for(id in planIDs) {
                val entry=HelperCatalogParser.entry(id,pageID,page,"",clock.utc(),true,guide=reasoning)
                if(entry.textConversation==false) {planExcluded+=id;continue}
                updatedPlan[id]=entry
            }
        }
        if(listed!=null) for((id,old) in oldEntries) {
            if(id in excluded || id in updatedEntries || (id !in listedByID && id !in groups)) continue
            updatedEntries[id]=HelperCatalogEntry(id,old.pageID,available=id in listedByID,fetchedAtUtcMs=clock.utc().toString(),shutdownDate=listedByID[id]?.stringOrNull("shutdown_date"))
        }
        plans=plans.filter {it.id !in planExcluded}.map {model->
            val entry=updatedPlan.getOrPut(model.id) {HelperCatalogEntry(model.id,model.id,available=true,fetchedAtUtcMs=clock.utc().toString())}
            entry.planModel(model.displayName)
        }
        val updated=linkedMapOf<String,HelperModel>();val proposed=lock.withLock {pending.toMutableMap()};val bases=lock.withLock {pendingBases.toMutableMap()}
        val stale=mutableSetOf<String>()
        for((id,entry) in updatedEntries) {
            val next=entry.model()
            if(next==null) {
                previous[id]?.let {old->
                    val listedNow=id in listedByID
                    updated[id]=old.copy(available=listedNow)
                    if(listedNow) {
                        updatedEntries[id]=(oldEntries[id]?.takeIf {it.model()!=null} ?: HelperCatalogEntry.fromModel(old)).copy(available=true)
                        stale+=id
                    }
                }
                continue
            }
            val old=previous[id]
            if(old==null) updated[id]=next
            else {
                val result=HelperCatalogParser.merge(bases[id] ?: old,next)
                if(result.second) {updated[id]=HelperCatalogParser.merge(old,next).first;proposed[id]=next;bases.putIfAbsent(id,old)}
                else {updated[id]=next;proposed.remove(id);bases.remove(id)}
            }
            updatedEntries[id]=entry.copy(price=updated.getValue(id).price)
        }
        val samePlan=status==plan.status();checkCancellation()
        val state=lock.withLock {
            if(samePlan && fetchedPlan && planError==null) {planRows=plans;planEntries.clear();planEntries.putAll(updatedPlan);planFor=status;lastPlanRefresh=clock.utc()}
            if(listed!=null && keyError==null && indexError==null) {
                featured=groups;pageOrder=pageIDs
                models.clear();models.putAll(updated);entries.clear();entries.putAll(updatedEntries)
                pending.clear();pending.putAll(proposed.filterKeys {it in entries});pendingBases.clear();pendingBases.putAll(bases.filterKeys {it in pending})
                availability=listed;staleModels=stale
                lastRefresh=clock.utc();formatVersion=FORMAT_VERSION
            }
            error=keyError ?: indexError?.let {(it as? HelperFailure)?.code ?: HelperError.OFFLINE} ?: if(stale.isNotEmpty()) HelperError.PRICE_UNKNOWN else null
            publishRefresh();snapshot()
        }
        store.saveCatalog(state)
        if(indexError!=null) throw indexError
        if(keyError!=null && lock.withLock {planRows.isEmpty()}) throw HelperFailure(keyError)
    }
}
