package local.androidrelay.companion.product

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioAttributes
import android.provider.Settings
import local.androidrelay.companion.UiText

internal enum class DoppAlertWay(val wire: String, val title: String) {
    SOUND("sound", "소리"), VIBRATE("vibrate", "진동"), SILENT("silent", "무음");

    companion object {
        fun parse(value: String?) = entries.firstOrNull { it.wire == value } ?: VIBRATE
    }
}

internal data class DoppAlertChoice(
    val way: DoppAlertWay = DoppAlertWay.VIBRATE,
    val dnd: Boolean = false,
    val dndSound: Boolean = false,
    val dndAsked: Boolean = false,
)

internal data class DoppChannelPlan(val create: Map<String, Boolean>, val delete: Set<String>)

internal object DoppAlertRules {
    const val LEGACY = "dopp-reminders"
    val retired = listOf(LEGACY, "helper-changes", "helper-card")

    fun wayChannel(way: DoppAlertWay) = "dopp-alert-" + way.wire
    fun dndChannel(sound: Boolean) = if (sound) "dopp-dnd-sound" else "dopp-dnd-vibrate"

    val all: Set<String> = DoppAlertWay.entries.map(::wayChannel).toSet() + setOf(dndChannel(false), dndChannel(true)) + retired

    fun title(id: String): String = when (id) {
        wayChannel(DoppAlertWay.SOUND) -> "Dopp 알림 소리"
        wayChannel(DoppAlertWay.SILENT) -> "Dopp 알림 무음"
        dndChannel(false) -> "방해 금지 중 Dopp 진동"
        dndChannel(true) -> "방해 금지 중 Dopp 소리"
        else -> "Dopp 알림 진동"
    }

    fun wanted(choice: DoppAlertChoice): Set<String> =
        setOf(wayChannel(choice.way)) + if (choice.dnd) setOf(dndChannel(choice.dndSound)) else emptySet()

    fun plan(existing: Map<String, Boolean>, choice: DoppAlertChoice): DoppChannelPlan {
        val mine = existing.filterKeys { it in all }
        val wanted = wanted(choice)
        val create = wanted.filter { it !in mine }.associateWith { id ->
            if (id == dndChannel(choice.dndSound)) mine[dndChannel(!choice.dndSound)] == true
            else mine[LEGACY] == true || DoppAlertWay.entries.any { mine[wayChannel(it)] == true }
        }
        return DoppChannelPlan(create, mine.keys - wanted)
    }

    fun blocked(allowed: Boolean, off: Set<String>, choice: DoppAlertChoice): String? =
        if (!allowed) "" else wanted(choice).firstOrNull { it in off }

    fun quiet(filter: Int) =
        filter != NotificationManager.INTERRUPTION_FILTER_ALL && filter != NotificationManager.INTERRUPTION_FILTER_UNKNOWN

    fun pick(choice: DoppAlertChoice, ring: Boolean, filter: Int): String =
        if (ring && choice.dnd && quiet(filter)) dndChannel(choice.dndSound) else wayChannel(choice.way)

    fun asks(choice: DoppAlertChoice, ring: Boolean, filter: Int) = ring && !choice.dndAsked && !choice.dnd && quiet(filter)

    fun alarmsBlocked(filter: Int, categories: Int) = filter == NotificationManager.INTERRUPTION_FILTER_NONE ||
        (filter != NotificationManager.INTERRUPTION_FILTER_ALARMS &&
            categories and NotificationManager.Policy.PRIORITY_CATEGORY_ALARMS == 0)

    fun answer(choice: DoppAlertChoice, answer: String): DoppAlertChoice = when (answer) {
        "vibrate" -> choice.copy(dnd = true, dndSound = false, dndAsked = true)
        "sound" -> choice.copy(dnd = true, dndSound = true, dndAsked = true)
        else -> choice.copy(dnd = false, dndAsked = true)
    }
}

internal object DoppAlert {
    private const val PREFERENCES = "dopp_alert"
    private val alarmAudio: AudioAttributes by lazy {
        AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
    }

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    fun read(prefs: SharedPreferences) = DoppAlertChoice(DoppAlertWay.parse(prefs.getString("way", null)),
        prefs.getBoolean("dnd", false), prefs.getBoolean("dndSound", false), prefs.getBoolean("dndAsked", false))

    fun write(prefs: SharedPreferences, choice: DoppAlertChoice) {
        prefs.edit().putString("way", choice.way.wire).putBoolean("dnd", choice.dnd).putBoolean("dndSound", choice.dndSound)
            .putBoolean("dndAsked", choice.dndAsked).apply()
    }

    fun choice(context: Context) = read(prefs(context))

    fun lastTravel(context: Context): Int = prefs(context).getInt("lastTravel", 0)
    fun rememberTravel(context: Context, minutes: Int) { if (minutes > 0) prefs(context).edit().putInt("lastTravel", minutes).apply() }

    fun change(context: Context, update: (DoppAlertChoice) -> DoppAlertChoice) {
        val prefs = prefs(context)
        write(prefs, update(read(prefs)))
        ensure(context)
    }

    fun setWay(context: Context, way: DoppAlertWay) = change(context) { it.copy(way = way) }
    fun setDnd(context: Context, on: Boolean) = change(context) { it.copy(dnd = on, dndAsked = true) }
    fun setDndSound(context: Context, sound: Boolean) = change(context) { it.copy(dndSound = sound, dndAsked = true) }
    fun answer(context: Context, answer: String) = change(context) { DoppAlertRules.answer(it, answer) }

    fun filter(context: Context): Int =
        context.getSystemService(NotificationManager::class.java)?.currentInterruptionFilter ?: NotificationManager.INTERRUPTION_FILTER_UNKNOWN

    fun alarmsBlocked(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        val policy = runCatching { manager.notificationPolicy }.getOrNull() ?: return false
        return DoppAlertRules.alarmsBlocked(manager.currentInterruptionFilter, policy.priorityCategories)
    }

    private fun build(id: String, blocked: Boolean) = NotificationChannel(id, UiText.text(DoppAlertRules.title(id)),
        if (blocked) NotificationManager.IMPORTANCE_NONE else NotificationManager.IMPORTANCE_HIGH).apply {
        when (id) {
            DoppAlertRules.wayChannel(DoppAlertWay.SOUND) -> Unit
            DoppAlertRules.wayChannel(DoppAlertWay.SILENT) -> { setSound(null, null); enableVibration(false) }
            DoppAlertRules.dndChannel(false) -> { setSound(null, alarmAudio); enableVibration(true) }
            DoppAlertRules.dndChannel(true) -> { setSound(Settings.System.DEFAULT_NOTIFICATION_URI, alarmAudio); enableVibration(true) }
            else -> { setSound(null, null); enableVibration(true) }
        }
    }

    @Synchronized fun ensure(context: Context): NotificationManager? {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return null
        UiText.initialize(context)
        val existing = manager.notificationChannels.filter { it.id in DoppAlertRules.all }
            .associate { it.id to (it.importance == NotificationManager.IMPORTANCE_NONE) }
        val plan = DoppAlertRules.plan(existing, choice(context))
        plan.create.forEach { (id, blocked) -> manager.createNotificationChannel(build(id, blocked)) }
        plan.delete.forEach { manager.deleteNotificationChannel(it) }
        return manager
    }

    fun blocked(context: Context): Intent? {
        val manager = ensure(context) ?: return null
        val off = manager.notificationChannels.filter { it.importance == NotificationManager.IMPORTANCE_NONE }.map { it.id }.toSet()
        val channel = DoppAlertRules.blocked(manager.areNotificationsEnabled(), off, choice(context)) ?: return null
        val intent = if (channel.isEmpty()) Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            else Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_CHANNEL_ID, channel)
        return intent.putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
    }

    fun channel(context: Context, ring: Boolean): Pair<NotificationManager, String>? {
        val manager = ensure(context) ?: return null
        if (!manager.areNotificationsEnabled()) return null
        val id = DoppAlertRules.pick(choice(context), ring, manager.currentInterruptionFilter)
        if (manager.getNotificationChannel(id)?.importance == NotificationManager.IMPORTANCE_NONE) return null
        return manager to id
    }
}
