package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.content.Context
import android.view.View
import android.view.animation.AnimationUtils
import android.view.animation.PathInterpolator
import local.androidrelay.companion.UiText
import kotlin.math.abs
import kotlin.math.exp

internal object ProductMotion {
    const val SHORT_MS = 180L
    const val LONG_MS = 420L
    val curve = PathInterpolator(.2f, .8f, .2f, 1f)
    val spring = PathInterpolator(.22f, 1.18f, .36f, 1f)
    val plug = PathInterpolator(.22f, 1.1f, .36f, 1f)
    val look = PathInterpolator(.22f, .9f, .3f, 1f)
    val launch = PathInterpolator(.35f, .05f, .2f, 1f)
    val settle = PathInterpolator(.45f, .02f, .2f, 1f)
    val on get() = ValueAnimator.areAnimatorsEnabled()
}

internal fun ValueAnimator.finish() {
    removeAllUpdateListeners()
    end()
}

internal class ProductSpring(private var pull: Float) {
    private var speed = 0f
    var at = 0f
        private set
    var goal = 0f
        private set
    val still: Boolean get() = at == goal && speed == 0f

    fun aim(to: Float, pull: Float = this.pull) {
        goal = to
        this.pull = pull
    }

    fun jump(to: Float) {
        at = to
        goal = to
        speed = 0f
    }

    fun step(seconds: Float) {
        val far = at - goal
        val push = speed + pull * far
        val fade = exp(-pull * seconds)
        at = goal + (far + push * seconds) * fade
        speed = (speed - pull * push * seconds) * fade
        if (abs(at - goal) < .002f && abs(speed) < .02f) jump(goal)
    }
}

internal class ProductSpringRun(private val view: View, private val spring: ProductSpring, private val moved: () -> Unit) {
    private var last = 0L
    private var going = false
    private val step = object : Runnable {
        override fun run() {
            if (!going) return
            val now = AnimationUtils.currentAnimationTimeMillis()
            spring.step((now - last).coerceIn(0L, LONGEST_MS) / 1_000f)
            last = now
            going = !spring.still
            moved()
            if (going) view.postOnAnimation(this)
        }
    }

    fun to(goal: Float, pull: Float, smooth: Boolean = true) {
        if (goal == spring.goal && (smooth || spring.still)) return
        if (!smooth || !ProductMotion.on || !view.isAttachedToWindow || !view.isShown) return jump(goal)
        spring.aim(goal, pull)
        if (going) return
        going = true
        last = AnimationUtils.currentAnimationTimeMillis()
        view.postOnAnimation(step)
        moved()
    }

    fun jump(goal: Float) {
        going = false
        view.removeCallbacks(step)
        spring.jump(goal)
        moved()
    }

    private companion object { const val LONGEST_MS = 32L }
}

internal object ProductSendPace {
    private const val KEY = "sendPace"
    val choices = listOf(.5f, 1f, 1.5f, 2f)

    fun of(context: Context): Float = prefs(context).getFloat(KEY, 1f).takeIf { it in choices } ?: 1f

    fun set(context: Context, pace: Float) = prefs(context).edit().putFloat(KEY, pace).apply()

    fun words(pace: Float): String = UiText.format("{0}배", if (pace % 1f == 0f) pace.toInt() else pace)

    private fun prefs(context: Context) = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
}
