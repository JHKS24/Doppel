package local.androidrelay.companion.guard

import java.util.concurrent.CompletableFuture

internal object GuardReplyDeadline {
    fun <T> arm(result: CompletableFuture<T>, schedule: (() -> Unit) -> (() -> Unit)) {
        val cancel = schedule { result.completeExceptionally(IllegalStateException("guard_result_unconfirmed")) }
        result.whenComplete { _, _ -> cancel() }
    }
}
