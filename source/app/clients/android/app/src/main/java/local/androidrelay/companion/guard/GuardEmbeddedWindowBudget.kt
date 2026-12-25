package local.androidrelay.companion.guard

object GuardEmbeddedWindowBudget {
    fun isCandidate(pkg: String, cls: String, fullscreen: Boolean, locked: Boolean,
                    changes: Int, id: Int, absent: Boolean, metadataReady: Boolean): Boolean =
        pkg == "com.android.systemui" && cls == "android.widget.FrameLayout" && !fullscreen && !locked
            && id >= 0 && absent && metadataReady && changes == 0
}
