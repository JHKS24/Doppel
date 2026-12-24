package local.androidrelay.companion.sharing

import local.androidrelay.companion.protocolv2.V2ErrorCode
import java.io.FileNotFoundException
import java.nio.file.AccessDeniedException
import java.nio.file.DirectoryIteratorException
import java.nio.file.NoSuchFileException
import java.nio.file.NotDirectoryException

internal class RecentFolderFailure(val reason: Reason) : Exception(reason.code.wire) {
    enum class Reason(val code: V2ErrorCode, val compatibleCode: V2ErrorCode) {
        PERMISSION_LOST(V2ErrorCode.FOLDER_PERMISSION_LOST, V2ErrorCode.PERMISSION),
        FOLDER_MISSING(V2ErrorCode.FOLDER_MISSING, V2ErrorCode.UNAVAILABLE),
        PROVIDER_ERROR(V2ErrorCode.FOLDER_PROVIDER_ERROR, V2ErrorCode.UNAVAILABLE),
    }
    fun code(capabilities: Collection<String>): V2ErrorCode =
        if (CAPABILITY in capabilities) reason.code else reason.compatibleCode

    companion object {
        const val CAPABILITY = "catalogFolderFailuresV1"
        fun <T> read(check: () -> Unit = {}, operation: () -> T): T = try {
            operation()
        } catch (error: Exception) {
            check()
            if (error is RecentFolderFailure) throw error
            if (error is IllegalArgumentException || error is IllegalStateException) {
                if (error.message in setOf("size", "busy", "expired", "source_changed", "invalid", "permission", "unavailable")) throw error
            }
            val underlying = if (error is DirectoryIteratorException) error.cause else error
            val reason = when (underlying) {
                is SecurityException, is AccessDeniedException -> Reason.PERMISSION_LOST
                is FileNotFoundException, is NoSuchFileException, is NotDirectoryException -> Reason.FOLDER_MISSING
                else -> Reason.PROVIDER_ERROR
            }
            throw RecentFolderFailure(reason)
        }
    }
}
