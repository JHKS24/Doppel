package local.androidrelay.companion.adb

internal object ShellBootstrapReadiness {
    const val REQUIRED = "shell_bootstrap_required"
    fun requiresBootstrap(approved: Boolean, ready: Boolean, reason: Int): Boolean =
        approved && !ready && reason in setOf(2, 3, 9)
    fun <T> acquire(approved: () -> Boolean, brokerAlive: () -> Boolean, acquire: () -> T): T = try {
        acquire()
    } catch (error: Exception) {
        if (error is ShellBootstrapBusy || error is ShellBootstrapRequired) throw error
        if (requiresBootstrap(approved(), brokerAlive(), shellRecoveryReason(error))) throw ShellBootstrapRequired(error)
        throw error
    }
}

internal class ShellBootstrapRequired(cause: Exception) : IllegalStateException(ShellBootstrapReadiness.REQUIRED, cause)
