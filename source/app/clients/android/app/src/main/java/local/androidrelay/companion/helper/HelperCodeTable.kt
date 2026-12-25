package local.androidrelay.companion.helper

import org.json.JSONObject

internal class HelperCodeTable(private val load: () -> ByteArray) {
    data class Meaning(val family: String, val meaning: String)
    private data class Field(val name: String, val divisor: Long, val modulus: Long, val labels: Map<String,String>?)
    private data class Rule(val source: String, val family: String, val baseCode: Long, val count: Long,
        val meaningTemplate: String, val fields: List<Field>) {
        fun decode(code: Long): Meaning? {
            val offset=code-baseCode
            if (offset < 0 || offset >= count) return null
            var text=meaningTemplate
            for (field in fields) {
                val number=(offset/field.divisor % field.modulus).toString()
                val value=if (field.labels==null) number else field.labels[number] ?: return null
                text=text.replace("{${field.name}}",value)
            }
            return Meaning(family,text)
        }
    }
    private data class Index(val rows: Map<String,Map<Long,Meaning>>, val ranges: Map<String,List<Rule>>)
    private val index by lazy {
        val document=JSONObject(String(load(),Charsets.UTF_8))
        require(document.getInt("version")==2)
        val rows=document.getJSONArray("entries").values().map {it as JSONObject}.groupBy {it.getString("source")}.mapValues {(_,values)->
            values.associate {it.getLong("code") to Meaning(it.getString("family"),it.getString("meaning"))}
        }
        val ranges=document.getJSONArray("ranges").values().map { value ->
            val row=value as JSONObject
            val fields=row.getJSONArray("fields").values().map { f ->
                val field=f as JSONObject;val labels=field.optJSONObject("labels")
                Field(field.getString("name"),field.getLong("divisor"),field.getLong("modulus"),labels?.keys()?.asSequence()?.associateWith {labels.getString(it)})
            }
            Rule(row.getString("source"),row.getString("family"),row.getLong("baseCode"),row.getLong("count"),row.getString("meaningTemplate"),fields)
        }.groupBy {it.source}.mapValues {(_,values)->values.sortedBy {it.baseCode}}
        Index(rows,ranges)
    }
    fun lookup(source: String,code: Long): Meaning? {
        index.rows[source]?.get(code)?.let {return it}
        val rules=index.ranges[source].orEmpty()
        var low=0;var high=rules.size
        while (low<high) {val mid=(low+high)/2;if (rules[mid].baseCode<=code) low=mid+1 else high=mid}
        return if (low>0) rules[low-1].decode(code) else null
    }
}
