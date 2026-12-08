package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal
import java.util.Locale

internal class HelperWebSearch {
    private val calls=linkedSetOf<String>()
    private val citations=linkedSetOf<HelperWebSource>()
    private var reportedCalls:Long?=null
    var observed=false;private set
    val callCount:Long get()=reportedCalls ?: calls.size.toLong()
    val sources:List<HelperWebSource> get()=citations.toList()
    fun consume(event:JSONObject) {
        if(event.optString("type").startsWith("response.web_search_call.")) observed=true
        when(event.optString("type")) {
            "response.output_item.added","response.output_item.done"->event.optJSONObject("item")?.let(::item)
            "response.output_text.annotation.added"->event.optJSONObject("annotation")?.let(::annotation)
        }
        event.optJSONObject("response")?.let(::response)
    }
    fun response(value:JSONObject) {
        val billed=value.optJSONObject("tool_usage")?.optJSONObject("web_search")?.let {count(it,"num_requests")}
            ?: count(value,"web_search_calls")
        if(billed!=null) reportedCalls=billed
        if(value.optBoolean("web_search_observed") || billed!=null) observed=true
        value.optJSONArray("web_sources")?.values()?.filterIsInstance<JSONObject>()?.forEach {citations+=HelperWebSource.parse(it);observed=true}
        value.optJSONArray("output")?.values()?.filterIsInstance<JSONObject>()?.forEach(::item)
    }
    private fun count(value:JSONObject,key:String):Long? {
        if(!value.has(key) || value.isNull(key)) return null
        val raw=value.get(key)
        return try {
            if(raw !is Number) throw IllegalArgumentException()
            BigDecimal(raw.toString()).longValueExact().also {require(it>=0)}
        } catch(_:Exception) {throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
            helperFailureDetail("response.tool_usage","InvalidSearchCount",key))}
    }
    private fun item(value:JSONObject) {
        if(value.optString("type")=="web_search_call") observed=true
        if(value.optString("type")=="web_search_call" && value.optJSONObject("action")?.optString("type")=="search")
            value.stringOrNull("id")?.let(calls::add)
        value.optJSONArray("content")?.values()?.filterIsInstance<JSONObject>()?.filter {it.optString("type")=="output_text"}
            ?.forEach {part->part.optJSONArray("annotations")?.values()?.filterIsInstance<JSONObject>()?.forEach(::annotation)}
    }
    private fun annotation(value:JSONObject) {
        if(value.optString("type")=="url_citation") {citations+=HelperWebSource.parse(value);observed=true}
    }
    fun enrich(value:JSONObject):JSONObject {
        response(value)
        if(reportedCalls!=null || calls.isNotEmpty()) value.put("web_search_calls",callCount)
        if(observed) value.put("web_search_observed",true)
        if(sources.isNotEmpty()) value.put("web_sources",JSONArray(sources.map(HelperWebSource::json)))
        return value
    }
    companion object {
        const val REJECTION_REASON="webSearchRejected"
        const val REJECTION_MESSAGE="OpenAI가 웹 검색 요청을 받지 않아 질문을 마치지 못했어요. 도우미 설정의 ‘웹 검색’을 끄고 다시 물어봐 주세요."
        fun rejected(status:Int,error:JSONObject,request:JSONObject):Boolean {
            if(status !in setOf(400,403)) return false
            val tools=request.optJSONArray("tools")?.values()?.filterIsInstance<JSONObject>().orEmpty()
            if(tools.none {it.optString("type")=="web_search"}) return false
            val detail=error.optJSONObject("error") ?: return false
            val code=detail.optString("code").lowercase(Locale.ROOT)
            val param=detail.optString("param")
            val message=detail.optString("message").lowercase(Locale.ROOT)
            val toolIndex=Regex("^tools(?:\\[(\\d+)\\]|\\.(\\d+))(?:\\.type)?$").matchEntire(param)
                ?.groupValues?.drop(1)?.firstOrNull {it.isNotEmpty()}?.toIntOrNull()
            val indexedSearch=toolIndex?.let {tools.getOrNull(it)?.optString("type")=="web_search"}==true
            val namedSearch=Regex("(?i)\\bweb[_ -]search\\b").containsMatchIn(message) ||
                code=="web_search" || code.startsWith("web_search_") || param=="web_search" || param.startsWith("web_search.")
            if(!indexedSearch && !namedSearch) return false
            val rejectionCode=code in setOf("unsupported_tool","unsupported_tool_type","unsupported_parameter","unsupported_value",
                "subscription_sharing_unsupported_capability","subscription_sharing_route_not_supported","permission_denied","access_denied","forbidden","policy_violation") ||
                code.startsWith("web_search_") && listOf("unsupported","not_supported","not_allowed","disabled","forbidden","denied").any(code::contains)
            return rejectionCode || listOf("not supported","unsupported","not allowed","not permitted","not available","not enabled",
                "disabled","disallowed","blocked","denied","does not support","do not support","cannot be used","can't be used","do not have access","not authorized").any(message::contains)
        }
        fun rejectionTerminal(code:HelperError)=obj("status" to "failed","reason" to REJECTION_REASON,"error" to obj("code" to code.wireCode),
            "output" to JSONArray(listOf(obj("type" to "message","role" to "assistant","content" to JSONArray(listOf(obj("type" to "refusal","refusal" to REJECTION_MESSAGE)))))))
        fun count(response:JSONObject?)=response?.let {value->HelperWebSearch().also {it.response(value)}.callCount} ?: 0L
    }
}
