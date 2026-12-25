package local.androidrelay.companion.product

import android.app.Activity
import android.app.Application
import android.os.Bundle
import java.util.Collections
import java.util.IdentityHashMap

internal class ProductAppLifecycle(private val application: Application) : Application.ActivityLifecycleCallbacks {
    private val started = Collections.newSetFromMap(IdentityHashMap<Activity, Boolean>())

    override fun onActivityStarted(activity: Activity) {
        val wasVisible = started.isNotEmpty()
        started.add(activity)
        if (!wasVisible) ProductResourceMonitor.setAppVisible(application, true)
    }

    override fun onActivityStopped(activity: Activity) = retire(activity)
    override fun onActivityDestroyed(activity: Activity) = retire(activity)

    private fun retire(activity: Activity) {
        if (started.remove(activity) && started.isEmpty()) {
            ProductResourceMonitor.setAppVisible(application, false)
        }
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
    override fun onActivityResumed(activity: Activity) = Unit
    override fun onActivityPaused(activity: Activity) = Unit
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
}
