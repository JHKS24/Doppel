package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject

internal data class HelperKnowledgeEntry(val id:String,val title:String,val content:JSONObject)
internal data class HelperWebSource(val url:String,val title:String,val startIndex:Long?=null,val endIndex:Long?=null) {
    fun json()=obj("url" to url,"title" to title,"start_index" to startIndex,"end_index" to endIndex)
    companion object {
        fun parse(value:JSONObject)=HelperWebSource(value.getString("url"),value.getString("title"),
            value.longOrNull("start_index"),value.longOrNull("end_index"))
    }
}
internal data class HelperAnswerReferences(val knowledgeIds:List<String> = emptyList(),val webSources:List<HelperWebSource> = emptyList()) {
    fun knownCases(rules:HelperRules)=knowledgeIds.mapNotNull(rules::knowledgeEntry)
    fun attach(answer:JSONObject):JSONObject=answer.put("knowledge_ids",JSONArray(knowledgeIds))
        .put("web_sources",JSONArray(webSources.map(HelperWebSource::json)))
    companion object {
        fun parse(answer:JSONObject?)=HelperAnswerReferences(
            answer?.optJSONArray("knowledge_ids")?.values().orEmpty().filterIsInstance<String>(),
            answer?.optJSONArray("web_sources")?.values().orEmpty().filterIsInstance<JSONObject>().map(HelperWebSource::parse))
    }
}
