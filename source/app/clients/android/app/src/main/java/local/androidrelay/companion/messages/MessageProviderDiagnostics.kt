package local.androidrelay.companion.messages

import android.database.sqlite.SQLiteException
import android.os.OperationCanceledException
import local.androidrelay.companion.relay.RelayFailureDiagnostics
import java.io.IOException
import java.util.concurrent.CancellationException

internal object MessageProviderDiagnostics {
    enum class Stage(val code: Int) {
        OTHER(0), SMS_METADATA(1), MMS_METADATA(2), CONVERSATIONS(3), SMS_PREVIEW(4),
        MMS_PREVIEW(5), MMS_PARTS(6), CANONICAL_ADDRESS(7), MMS_PART_STREAM(8),
        THREAD_SUMMARY(9), THREAD_INVENTORY(10), CONTACT_NAME(11), THREAD_ENCODING(12)
    }
    enum class Failure(val code: Int) {
        NULL_RESULT(1), INVALID_QUERY(2), PERMISSION(3), CANCELLED(4), DATABASE(5), IO(6), OTHER(7),
        DEADLINE(8), UNAVAILABLE(9), SIZE(10)
    }
    fun stage(uri: String, projection: Array<String>): Stage = when {
        uri == "content://sms" -> if ("body" in projection) Stage.SMS_PREVIEW else Stage.SMS_METADATA
        uri == "content://mms" -> if ("thread_id" in projection) Stage.MMS_METADATA else Stage.MMS_PREVIEW
        uri == "content://mms-sms/conversations?simple=true" -> Stage.CONVERSATIONS
        uri == "content://mms/part" -> Stage.MMS_PARTS
        (uri == "content://mms-sms/canonical-addresses" || uri.startsWith("content://mms-sms/canonical-address/")) -> Stage.CANONICAL_ADDRESS
        else -> Stage.OTHER
    }
    fun code(stage: Stage, failure: Failure): Long = 970_000_000L + stage.code * 100 + failure.code
    private fun classify(error: Exception): Failure = when (error) {
        is local.androidrelay.companion.relay.RelayRefusal -> when (error.code) {
            local.androidrelay.companion.protocolv2.V2ErrorCode.EXPIRED -> Failure.DEADLINE
            local.androidrelay.companion.protocolv2.V2ErrorCode.SIZE -> Failure.SIZE
            else -> Failure.OTHER
        }
        is SecurityException -> Failure.PERMISSION
        is OperationCanceledException, is CancellationException -> Failure.CANCELLED
        is SQLiteException -> Failure.DATABASE
        is IllegalArgumentException -> Failure.INVALID_QUERY
        is IOException -> Failure.IO
        is IllegalStateException -> when (error.message) {
            "unavailable" -> Failure.UNAVAILABLE
            "size" -> Failure.SIZE
            else -> Failure.OTHER
        }
        else -> Failure.OTHER
    }
    private fun record(stage: Stage, failure: Failure, report: (Stage, Failure) -> Unit) {
        try { report(stage, failure) } catch (_: Exception) { }
    }
    fun failed(stage: Stage, error: Exception) = record(stage, classify(error), RelayFailureDiagnostics::messageProvider)
    fun <T> observe(stage: Stage,
                    report: (Stage, Failure) -> Unit = RelayFailureDiagnostics::messageProvider,
                    operation: () -> T?): T? {
        val result = try { operation() } catch (error: Exception) {
            record(stage, classify(error), report)
            throw error
        }
        if (result == null) record(stage, Failure.NULL_RESULT, report)
        return result
    }
}
