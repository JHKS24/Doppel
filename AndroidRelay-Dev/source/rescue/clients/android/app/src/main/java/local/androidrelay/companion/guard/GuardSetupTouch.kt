package local.androidrelay.companion.guard

import android.view.MotionEvent

internal object GuardSetupTouch {
    const val REASON = "setup_touch"
    fun cancels(phase: GuardLease.Phase, action: Int): Boolean =
        action == MotionEvent.ACTION_DOWN &&
            (phase == GuardLease.Phase.PREPARING || phase == GuardLease.Phase.VERIFYING)
}
