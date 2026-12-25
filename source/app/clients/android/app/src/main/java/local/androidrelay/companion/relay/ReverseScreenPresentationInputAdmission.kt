package local.androidrelay.companion.relay

internal object ReverseScreenPresentationInputAdmission {
    data class Admission(val wire: ReverseScreenInputDraft, val stale: Boolean)
    fun admit(draft: ReverseScreenInputDraft, displayedGeneration: Long): Admission {
        if (draft.action == "cancel" || displayedGeneration > 0 && draft.generation == displayedGeneration) return Admission(draft, false)
        return Admission(ReverseScreenInputDraft(draft.generation, "cancel"), true)
    }
}
