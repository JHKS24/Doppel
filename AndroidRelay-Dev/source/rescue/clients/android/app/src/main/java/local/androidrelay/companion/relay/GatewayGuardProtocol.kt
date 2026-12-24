package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.io.InputStream
import java.io.OutputStream

internal class GatewayGuardProtocol(private val input: InputStream, private val output: OutputStream) {
    private var phase: V2GuardPhase? = null
    private var sequence = 0L
    private var released: V2GatewayResult? = null
    @Synchronized fun exchange(command: V2GatewayOperation): V2GatewayResult {
        GatewayProtocol.validate(command)
        val line = when (command.operation) {
            V2HelperOperation.GUARDACQUIRE -> when (command.parameters["proof"]) {
                "begin" -> { check(phase == null) { "invalid" }; null }
                "visible" -> { check(phase == V2GuardPhase.PROBE_VISIBLE) { "invalid" }; "PROBE_OK" }
                "physical" -> { check(phase == V2GuardPhase.PROBE_PHYSICAL) { "invalid" }; "PHYSICAL_OK" }
                "hidden" -> { check(phase == V2GuardPhase.PROBE_HIDDEN) { "invalid" }; "CAPTURE_OK" }
                else -> error("invalid")
            }
            V2HelperOperation.GUARDRENEW -> {
                released?.let { return it.copy(requestID = command.requestID, resourceID = command.resourceID) }
                check(phase == V2GuardPhase.ACTIVE) { "expired" }
                "PULSE ${++sequence}"
            }
            V2HelperOperation.GUARDRELEASE -> {
                released?.let { return it.copy(requestID = command.requestID, resourceID = command.resourceID) }
                "STOP"
            }
            else -> error("unsupported_operation")
        }
        val writeFailed = if (line == null) false else try {
            output.write((line + "\n").toByteArray(Charsets.US_ASCII)); output.flush(); false
        } catch (_: java.io.IOException) { true }
        var receipt = readReceipt()
        var failureReason: String? = null
        var notices = 0
        while (receipt["phase"] in setOf("error", "restore_pending")) {
            check(++notices <= 2) { "unavailable" }
            val noticeReason = (receipt["reason"] as? String)?.takeIf { it in failures || it in reasons } ?: "helper_error"
            if (failureReason == null || noticeReason in reasons) failureReason = noticeReason
            receipt = readReceipt()
        }
        if (notices > 0) check(receipt["phase"] == V2GuardPhase.RELEASED.wire) { "unavailable" }
        val next = V2GuardPhase.entries.firstOrNull { it.wire == receipt["phase"] } ?: error("unavailable")
        if (writeFailed) check(next == V2GuardPhase.RELEASED) { "unavailable" }
        if (next != V2GuardPhase.RELEASED) {
            if (command.operation == V2HelperOperation.GUARDRELEASE) error("unavailable")
            else if (command.operation == V2HelperOperation.GUARDRENEW) check(next == V2GuardPhase.ACTIVE) { "invalid" }
            else check(next in when (line) {
                null -> setOf(V2GuardPhase.ACTIVE, V2GuardPhase.PROBE_VISIBLE, V2GuardPhase.PROBE_PHYSICAL)
                "CAPTURE_OK" -> setOf(V2GuardPhase.ACTIVE)
                else -> setOf(V2GuardPhase.PROBE_HIDDEN)
            }) { "invalid" }
        }
        phase = next
        val releaseReason = (receipt["reason"] as? String)?.takeIf { it in reasons || it in failures } ?: "unavailable"
        val reason = if (releaseReason in setOf("restored", "desktop_stop", "unavailable")) failureReason ?: releaseReason else releaseReason
        return V2GatewayResult(requestID = command.requestID, ok = true, resourceID = command.resourceID,
            guardPhase = next, guardReason = reason).also { if (next == V2GuardPhase.RELEASED) released = it }
    }
    private fun readReceipt(): Map<String, Any?> {
        val bytes = java.io.ByteArrayOutputStream()
        while (true) {
            val b = input.read(); check(b >= 0) { "unavailable" }
            if (b == 10) return V2JSON.parse(bytes.toByteArray())
            check(bytes.size() < 1024) { "size" }; bytes.write(b)
        }
    }
    companion object {
        fun authenticate(input: InputStream, output: OutputStream, token: ByteArray) {
            output.write(token); output.write(0); output.flush()
            check(input.read() == 1) { "unavailable" }
        }
        private val failures = setOf("provider_context_unavailable", "provider_acquire_unavailable",
            "verification_unavailable", "double_tap_unavailable",
            "physical_input_unavailable", "surface_call_unavailable", "surface_bundle_unavailable",
            "surface_flags_unavailable", "cover_unavailable", "physical_root_unavailable",
            "visible_probe_unavailable", "exclude_unavailable", "hidden_probe_unavailable",
            "panel_off_unavailable", "panel_power_unavailable", "arm_unavailable", "panel_active_unavailable", "panel_interrupted")
        private val reasons = setOf("verify_mirror", "protected", "restored", "display_changed", "drag", "local_release", "disabled",
            "locked", "call", "call_state_unavailable", "screen_off", "phone_permission_revoked", "system_interruption", "heartbeat_lost", "session_limit",
            "ui_timeout", "service_reconnected", "setup_touch", "desktop_stop", "permission_revoked", "service_lost", "input_incompatible",
            "surface_unavailable", "accessibility_conflict")
    }
}
