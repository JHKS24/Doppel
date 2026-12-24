package local.androidrelay.companion.messages

import org.json.JSONObject

internal enum class MessageSizeSource(val wire: String) {
    APP_ATTACHMENT("appAttachment"), APP_MESSAGE("appMessage"), APP_BODY("appBody"), CARRIER_MESSAGE("carrierMessage")
}
internal class MessageSizeFailure(val source: MessageSizeSource, val maximum: Long, val actual: Long,
    val subscriptionID: Int? = null, val known: Boolean? = null) : IllegalArgumentException("size") {
    fun json(): JSONObject = JSONObject().put("source", source.wire).put("maximum", maximum).put("actual", actual).apply {
        subscriptionID?.let { put("subscriptionID", it) }
        known?.let { put("known", it) }
    }
}
