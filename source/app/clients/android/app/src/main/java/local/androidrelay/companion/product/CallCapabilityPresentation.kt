package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import org.json.JSONObject

internal enum class CallCapability(val key: String) {
    OBSERVE("observe"), HISTORY("history"), DIAL("dial"), CONTROL("control"), HEADSET("headset"), CONTACTS("contacts")
}

internal object CallCapabilityPresentation {
    val optional = setOf(CallCapability.CONTACTS, CallCapability.HEADSET)

    fun ready(snapshot: JSONObject): Map<CallCapability, Boolean> =
        CallCapability.values().associateWith { snapshot.optBoolean(it.key, false) }

    fun missing(ready: Map<CallCapability, Boolean>): List<CallCapability> =
        CallCapability.values().filter { it !in optional && ready[it] != true }

    fun label(capability: CallCapability): String = when (capability) {
        CallCapability.OBSERVE -> UiText.text("수신 전화 확인")
        CallCapability.HISTORY -> UiText.text("최근 통화")
        CallCapability.DIAL -> UiText.text("전화 걸기")
        CallCapability.CONTROL -> UiText.text("전화 받기와 거절")
        CallCapability.HEADSET -> UiText.text("헤드셋 확인")
        CallCapability.CONTACTS -> UiText.text("연락처 이름")
    }

    fun summary(missing: List<CallCapability>): String? =
        missing.takeIf { it.isNotEmpty() }?.let { UiText.format("{0}에 권한이 필요해요", it.joinToString(", ") { value -> label(value) }) }

    fun contactsNote(ready: Map<CallCapability, Boolean>): String? =
        if (ready[CallCapability.CONTACTS] == true) null else UiText.text("연락처 권한 없이도 통화를 사용할 수 있어요")
}
