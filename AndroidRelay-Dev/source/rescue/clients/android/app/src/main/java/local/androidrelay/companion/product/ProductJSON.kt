package local.androidrelay.companion.product
import org.json.JSONObject
import org.json.JSONArray
internal object ProductJSON {
 fun objectValue(value: JSONObject): Map<String, Any?> = objectAt(value, 0)
 private fun objectAt(value: JSONObject, depth: Int): Map<String, Any?> {
  require(depth <= 64) { "size" }
  return value.keys().asSequence().associateWith { convert(value.get(it),depth+1) }
 }
 private fun convert(value: Any?, depth: Int): Any? {
  require(depth <= 64) { "size" }
  return when(value) {
   null, JSONObject.NULL -> null
   is JSONObject -> objectAt(value,depth)
   is JSONArray -> (0 until value.length()).map { convert(value.get(it),depth+1) }
   is String, is Boolean -> value
   is Byte, is Short, is Int, is Long -> (value as Number).toLong()
   is Float, is Double -> (value as Number).toDouble().also { require(it.isFinite()) { "invalid" } }
   else -> error("invalid")
  }
 }
}
