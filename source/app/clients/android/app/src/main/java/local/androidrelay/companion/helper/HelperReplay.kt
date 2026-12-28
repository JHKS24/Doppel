package local.androidrelay.companion.helper

import org.json.JSONObject
import org.json.JSONArray

internal fun providerJSONCopy(value:Any?):Any?=when(value) {
    null,JSONObject.NULL->value
    is JSONObject->JSONObject().also {out->value.keys().forEach {key->out.put(key,providerJSONCopy(value.get(key)))}}
    is JSONArray->JSONArray(value.values().map(::providerJSONCopy))
    else->value
}
internal fun JSONObject.providerCopy()=providerJSONCopy(this) as JSONObject

internal class HelperReplay(val displayedAnswers:List<JSONObject> = emptyList()) {
    private val outputs = linkedMapOf<String, JSONObject>()
    private val calls = linkedSetOf<String>()
    private val facts=linkedMapOf<Pair<String,String>,JSONObject>()
    private val crossedFacts=mutableListOf<JSONObject>()

    fun capture(items: List<JSONObject>) {
        items.forEach { item ->
            val copy = item.providerCopy()
            outputs[canonical(copy)] = copy
            if (copy.optString("type") == "function_call") copy.stringOrNull("call_id")?.let(calls::add)
        }
    }

    fun captureFact(name:String,result:Any,rules:HelperRules,item:JSONObject?=null) {
        val safe=HelperSecretRedaction.apply(result);preserveHelperFactIDs(result,safe,name,rules)
        val key=item?.getString("call_id").orEmpty() to (item?.getString("output") ?: canonical(result))
        facts[key]=obj("tool" to name,"result" to safe)
    }
    fun snapshot() = HelperReplay(displayedAnswers).also { it.capture(outputs.values.toList());it.facts.putAll(facts);it.crossedFacts.addAll(crossedFacts) }
    fun switched()=HelperReplay(displayedAnswers).also {it.crossedFacts.addAll(crossedFacts);it.crossedFacts.addAll(facts.values)}

    fun input(history: List<Any>,rules:HelperRules?=null): List<Any> = HelperHistory.redacted(history,displayedAnswers) { item ->
        val original = item as? JSONObject
        val trusted = original?.takeIf { outputs.isNotEmpty() }?.let { outputs[canonical(it)] }
        if (trusted != null) trusted.providerCopy() else {
            val safe = HelperSecretRedaction.applyProviderInput(item)
            if (original?.optString("type") == "function_call_output" && safe is JSONObject) {
                original.stringOrNull("call_id")?.takeIf { it in calls }?.let { id ->
                    safe.put("call_id",id)
                    if(rules!=null) facts[id to original.optString("output")]?.let {fact ->
                        safe.put("output",canonical(fact.get("result")))
                    }
                }
            }
            safe
        }
    } + crossedFacts.map {obj("role" to "assistant","content" to org.json.JSONArray(listOf(obj("type" to "output_text","text" to canonical(it))))) }
}

internal fun preserveHelperFactIDs(raw:Any,masked:Any,kind:String,rules:HelperRules,evidenceIDs:Collection<String> = emptySet()) {
    if(raw !is JSONObject || masked !is JSONObject) return
    fun copyID(from:JSONObject,to:JSONObject,key:String,valid:(String)->Boolean) {
        (from.opt(key) as? String)?.takeIf(valid)?.let {to.put(key,it)}
    }
    fun uuid(value:String)=runCatching {java.util.UUID.fromString(value).toString()==value}.getOrDefault(false)
    fun proposal(value:String)=uuid(value) || value.substringBeforeLast(":").let {uuid(it) && value.substringAfterLast(":").matches(Regex("[0-9]+"))}
    fun action(value:String)=rules.actions.any {it.getString("id")==value}
    fun observations(from:JSONObject,to:JSONObject,key:String="observationIDs") {
        val ids=from.optJSONArray(key) ?: return
        val safe=to.optJSONArray(key) ?: return
        for(index in 0 until minOf(ids.length(),safe.length())) (ids.opt(index) as? String)
            ?.takeIf { (key!="evidence" || it in evidenceIDs) && uuid(it) }?.let {safe.put(index,it)}
    }
    fun receipt(from:JSONObject,to:JSONObject,restore:Boolean=true) {
        copyID(from,to,"operationID",::uuid);copyID(from,to,"actionID",::action)
        if(from.optInt("schemaVersion")==3) copyID(from,to,"runID",::uuid)
        copyID(from,to,"proposalID",::proposal);observations(from,to)
        if(restore) from.optJSONObject("restore")?.let {source->to.optJSONObject("restore")?.let {receipt(source,it,false)}}
        if(restore) {
            val rows=from.optJSONArray("restore");val safe=to.optJSONArray("restore")
            if(rows!=null && safe!=null) for(index in 0 until minOf(rows.length(),safe.length())) rows.optJSONObject(index)?.let {source->safe.optJSONObject(index)?.let {receipt(source,it,false)}}
        }
    }
    fun summary(from:JSONObject,to:JSONObject) {
        copyID(from,to,"runID",::uuid)
        for(key in listOf("done","failed","notVerified","notDone")) {
            val rows=from.optJSONArray(key) ?: continue;val safe=to.optJSONArray(key) ?: continue
            for(index in 0 until minOf(rows.length(),safe.length())) rows.optJSONObject(index)?.let {source->safe.optJSONObject(index)?.let {receipt(source,it)}}
        }
    }
    when(kind) {
        "answer" -> {
            raw.optJSONObject("run_summary")?.let {source->masked.optJSONObject("run_summary")?.let {summary(source,it)}}
            val rows=raw.optJSONArray("causes") ?: return
            val safe=masked.optJSONArray("causes") ?: return
            for(index in 0 until minOf(rows.length(),safe.length())) rows.optJSONObject(index)?.let {source->
                safe.optJSONObject(index)?.let {observations(source,it,"evidence")}
            }
        }
        "run_shell" -> raw.optJSONObject("receipt")?.let {source->masked.optJSONObject("receipt")?.let {copyID(source,it,"operationID",::uuid)}}
        "do_action" -> {
            copyID(raw,masked,"proposalID",::proposal);observations(raw,masked)
            raw.optJSONObject("receipt")?.let {source->masked.optJSONObject("receipt")?.let {receipt(source,it)}}
            val rows=raw.optJSONArray("restore");val safe=masked.optJSONArray("restore")
            if(rows!=null && safe!=null) for(index in 0 until minOf(rows.length(),safe.length())) rows.optJSONObject(index)?.let {source->safe.optJSONObject(index)?.let {receipt(source,it,false)}}
        }
        "run_probe" -> {
            copyID(raw,masked,"observationID",::uuid)
            copyID(raw,masked,"probeID") {it in rules.probes.definitions}
        }
        "read_events","get_settings","run_check","peer_status" -> {
            copyID(raw,masked,"observationID",::uuid)
            if(kind=="peer_status") {
                val rows=raw.optJSONArray("recentChanges");val safe=masked.optJSONArray("recentChanges")
                if(rows!=null && safe!=null) for(index in 0 until minOf(rows.length(),safe.length())) rows.optJSONObject(index)?.let {source->safe.optJSONObject(index)?.let {target->
                    copyID(source,target,"operationID",::uuid);copyID(source,target,"actionID",::action)
                }}
            }
        }
    }
}
