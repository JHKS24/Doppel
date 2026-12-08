package local.androidrelay.companion.relay

import android.content.Context
import android.hardware.display.DisplayManager
import android.view.Display
import local.androidrelay.companion.RelayIdentity
import local.androidrelay.companion.adb.OnDeviceAdb
import local.androidrelay.companion.adb.RetainedShellBrokerOwner
import local.androidrelay.companion.adb.RetainedShellProtocol
import local.androidrelay.companion.product.ProductSettings
import org.json.JSONObject

internal object GatewayUtilities : GatewayUtilitiesRuntime()

internal open class GatewayUtilitiesRuntime {
    protected open fun permitted(context: Context, action: String) = ProductSettings(context).let {
        it.connected && (action == "gatewayDndSettings" || it.allows(if (action == "gatewayFilePicker") "files" else "screen"))
    }
    protected open fun gatewayApproved(context: Context, configuration: RelayConfiguration?) = OnDeviceAdb.gatewayApproved(context, configuration)
    protected open fun readPhoneActivity(context: Context, admitted: () -> Boolean, approval: () -> Boolean) =
        RetainedShellBrokerOwner.phoneActivity(context, admitted, approval)
    protected open fun readShell(context: Context, configuration: RelayConfiguration?, command: String,
        owner: (java.io.Closeable) -> Unit, output: (ByteArray) -> Boolean) {
        val shell = OnDeviceAdb.openGateway(context, 0x01000001, 1048576,
            "host::features=shell_v2;\u0000".toByteArray(Charsets.UTF_8), callerConfiguration = configuration) { owner(it) }
        shell.readShell(command, 5000) { output(it) }
    }
    private val wakeTimer = java.util.concurrent.Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "gateway-wake-deadline").apply { isDaemon = true } }
    val actions = setOf("gatewayWake", "gatewayDndSettings", "gatewayDisplayState", "gatewayFilePicker", "gatewayPhoneActivity")
    internal fun filePickerCommand() = "am start -a local.androidrelay.action.PICK_OUTBOUND_FILE -n ${RelayIdentity.component("MainActivity")}"
    internal fun filePickerLaunchAccepted(output: String): Boolean {
        val lines = output.lineSequence().map(String::trim).filter(String::isNotEmpty).toList()
        if (lines.count { it.startsWith("Starting: Intent {") } != 1) return false
        return lines.filterNot { it.startsWith("Starting: Intent {") }.all { it in setOf(
            "Warning: Activity not started, intent has been delivered to currently running top-most instance.",
            "Warning: Activity not started, its current task has been brought to the front") }
    }
    internal fun phoneActivityReport(output: String): JSONObject {
        require(output.length <= 8192) { "size" }
        val line = Regex("(?:mWakefulness=(?:Awake|Asleep|Dozing|Dreaming|[0-3])|(?:displayGroupId=|groupId: )[0-9]+|lastUserActivityTime(?:NoChangeLights)?=[0-9]+)")
        val filtered = output.lineSequence().map { it.trim().substringBefore(" (") }.filter { line.matches(it) }.joinToString("\n")
        return JSONObject().put("requested", false).put("phoneActivity", filtered)
    }
    fun execute(context: Context, action: String, parameters: Map<String, Any?>, shellAuthority: () -> Boolean = { false },
        callerConfiguration: RelayConfiguration? = RelayConfigurationStore.load(context)): JSONObject {
        require(parameters.isEmpty() && action in actions) { "invalid" }
        check(permitted(context, action)) { "permission" }
        if (action == "gatewayDisplayState") {
            val state = when (context.getSystemService(DisplayManager::class.java).getDisplay(0)?.state) {
                Display.STATE_OFF -> "OFF"; Display.STATE_ON -> "ON"
                Display.STATE_DOZE -> "DOZE"; Display.STATE_DOZE_SUSPEND -> "DOZE_SUSPEND"
                else -> "UNKNOWN"
            }
            return JSONObject().put("requested", false).put("state", state)
        }
        fun approved() = shellAuthority() && gatewayApproved(context, callerConfiguration)
        check(approved()) { "permission" }
        val owned = java.util.concurrent.CopyOnWriteArrayList<java.io.Closeable>()
        val owner = Any()
        val generation = ScreenSharingRevocation.register(owner) { owned.forEach { runCatching { it.close() } } }
        try {
            if (action == "gatewayPhoneActivity") {
                val activity = readPhoneActivity(context, { ScreenSharingRevocation.current(generation) && permitted(context, action) }, ::approved)
                check(ScreenSharingRevocation.current(generation) && approved() && permitted(context, action)) { "permission" }
                val keys = activity.keys().asSequence().toSet()
                val output = if (keys == setOf("unsupported") && activity.get("unsupported") == true) "" else {
                    require(keys == setOf("lastActivityMilliseconds", "awake")) { "invalid" }
                    val time = activity.get("lastActivityMilliseconds")
                    require((time is Long || time is Int) && (time as Number).toLong() >= 0 && activity.get("awake") is Boolean) { "invalid" }
                    "mWakefulness=${if (activity.getBoolean("awake")) "Awake" else "Asleep"}\ngroupId: 0\nlastUserActivityTime=$time\nlastUserActivityTimeNoChangeLights=$time"
                }
                return phoneActivityReport(output)
            }
            if (action == "gatewayWake") {
                val child = RetainedShellBrokerOwner.open(context, RetainedShellProtocol.WAKE, ByteArray(0), shellAuthority, owner = {
                    owned.add(it)
                    if (!ScreenSharingRevocation.current(generation)) { it.close(); error("permission") }
                }, callerApproval = ::approved)
                val timeout = wakeTimer.schedule({ child.close() }, 5, java.util.concurrent.TimeUnit.SECONDS)
                val output = StringBuilder()
                try { child.read { check(output.length + it.size <= 1024) { "size" }; output.append(String(it, Charsets.UTF_8)); false } }
                finally { timeout.cancel(false); child.close() }
                check(ScreenSharingRevocation.current(generation) && JSONObject(output.toString()).optBoolean("ok")) { "permission" }
                return JSONObject().put("requested", true)
            }
            val command = when (action) {
                "gatewayFilePicker" -> filePickerCommand()
                else -> "am start -a android.settings.ZEN_MODE_SETTINGS"
            }
            var size = 0
            val pickerOutput = java.io.ByteArrayOutputStream()
            readShell(context, callerConfiguration, command, owner = {
                owned.add(it)
                if (!ScreenSharingRevocation.current(generation)) { it.close(); error("permission") }
            }) {
                size += it.size; check(size <= 16384) { "size" }
                if (action == "gatewayFilePicker") pickerOutput.write(it)
                false
            }
            check(ScreenSharingRevocation.current(generation) && approved() && permitted(context, action)) { "permission" }
            if (action == "gatewayFilePicker") check(filePickerLaunchAccepted(pickerOutput.toString("UTF-8"))) { "unavailable" }
            return JSONObject().put("requested", true)
        } finally { ScreenSharingRevocation.remove(owner); owned.forEach { runCatching { it.close() } } }
    }
}
