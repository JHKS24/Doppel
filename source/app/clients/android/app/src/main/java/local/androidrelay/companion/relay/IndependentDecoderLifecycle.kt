package local.androidrelay.companion.relay

internal class IndependentDecoderLifecycle<Config, Codec>(private val create: (Config) -> Codec,
    private val release: (Codec) -> Unit) {
    var value: Codec? = null; private set
    private var configuration: Config? = null
    private var recoveryEpisode = false
    private var initialRecoverySignal = false
    val needsRecovery get() = configuration != null && !recoveryEpisode
    fun replace(config: Config): Codec {
        recoveryEpisode = false
        initialRecoverySignal = true
        return connect(config)
    }
    fun acceptRecoverySignal(): Boolean {
        if (!initialRecoverySignal) return true
        initialRecoverySignal = false
        return false
    }
    private fun connect(config: Config): Codec {
        val old = value; value = null
        if (old != null) release(old)
        configuration = config
        return create(config).also { value = it }
    }
    fun recover() {
        initialRecoverySignal = false
        val config = configuration ?: return
        if (recoveryEpisode) return
        recoveryEpisode = true; connect(config)
    }
    fun keyframeAdmitted() { recoveryEpisode = false }
    fun close() {
        val old = value; value = null; configuration = null; recoveryEpisode = false; initialRecoverySignal = false
        if (old != null) release(old)
    }
}
