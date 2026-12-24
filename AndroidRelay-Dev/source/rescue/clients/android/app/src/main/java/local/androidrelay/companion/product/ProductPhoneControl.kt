package local.androidrelay.companion.product

import android.content.Context
import local.androidrelay.companion.guard.SecurePromptButtons
import org.json.JSONObject

internal interface PhoneControlBackend {
    fun observe(): PhoneControlSnapshot
    fun secureButtons(): JSONObject = SecurePromptButtons.Reading(0, 0, emptyList()).wire()
    fun apply(operation: PhoneControlOperation)
}

internal class ProductPhoneControl(private val backend: PhoneControlBackend) {
    private var revision = 0L
    @Synchronized fun state(parameters: Map<String, Any?>, screenPermitted: () -> Boolean = { true }): JSONObject {
        if (parameters == mapOf(SecurePromptButtons.PARAMETER to "true")) {
            check(screenPermitted()) { "permission" }
            return backend.secureButtons()
        }
        require(parameters.isEmpty()) { "invalid" }
        val snapshot = backend.observe()
        return stateJSON(snapshot, screenPermitted())
    }
    @Synchronized fun execute(parameters: Map<String, Any?>, requestID: String, screenPermitted: () -> Boolean = { true }, authorized: () -> Unit): JSONObject {
        val command = PhoneControlCommand.decode(parameters)
        val snapshot = backend.observe()
        val operation = PhoneControlPolicy.plan(command, snapshot)
        authorized()
        backend.apply(operation)
        val observed = backend.observe()
        val state = stateJSON(observed, screenPermitted())
        return JSONObject(state.toString()).put("requestID", requestID).put("command", command.wire)
            .put("outcome", "dispatched").put("availability", observed.availability(command).wire)
            .put("state", state)
    }
    private fun stateJSON(snapshot: PhoneControlSnapshot, screenPermitted: Boolean = true): JSONObject =
        JSONObject(snapshot.wire()).put("revision", (++revision).toString()).apply {
            if (!screenPermitted) {
                val availability = getJSONObject("availability")
                PhoneControlCommand.entries.filter { it.requiresScreen }.forEach {
                    availability.put(it.wire, PhoneControlAvailability.PERMISSION.wire)
                }
            }
        }
    companion object {
        const val CAPABILITY = "phoneControlV1"
        val actions = setOf("phoneControlState", "phoneControl")
        private var runtime: ProductPhoneControl? = null
        @Synchronized fun forContext(context: Context): ProductPhoneControl = runtime
            ?: ProductPhoneControl(PhoneControlAndroidBackend(context.applicationContext)).also { runtime = it }
    }
}
