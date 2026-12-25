package local.androidrelay.companion.guard

class GuardPresentation(private val now: () -> Long = System::currentTimeMillis) {
    enum class Stage { HIDDEN, BLACK, GUIDANCE }

    var stage = Stage.HIDDEN
        private set
    private var visibleUntil = 0L
    private var interacting = false

    fun protect() { stage = Stage.BLACK; visibleUntil = 0; interacting = false }

    fun reveal(): Boolean {
        if (stage != Stage.BLACK) return false
        stage = Stage.GUIDANCE
        visibleUntil = now() + 5_000
        return true
    }

    fun interaction(active: Boolean) {
        if (stage != Stage.GUIDANCE || interacting == active) return
        interacting = active
        if (!active) visibleUntil = now() + 5_000
    }

    fun expire(): Boolean {
        if (stage != Stage.GUIDANCE || interacting || now() < visibleUntil) return false
        stage = Stage.BLACK; visibleUntil = 0
        return true
    }

    fun release() { stage = Stage.HIDDEN; visibleUntil = 0; interacting = false }
}
