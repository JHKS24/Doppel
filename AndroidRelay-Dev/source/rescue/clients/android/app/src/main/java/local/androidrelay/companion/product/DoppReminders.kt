package local.androidrelay.companion.product

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.UiText
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.UUID

internal data class DoppReminderItem(
    val id: String, val title: String, val due: Long, val hasTime: Boolean, val alarm: Long, val app: String, val sender: String,
    val from: String? = null, val pkg: String? = null, val kind: String? = null,
) {
    fun json(): JSONObject = JSONObject().put("id", id).put("title", title).put("due", due).put("hasTime", hasTime)
        .put("alarm", alarm).put("app", app).put("sender", sender).apply {
            if (from != null) put("from", from)
            if (pkg != null) put("package", pkg)
            if (kind != null) put("kind", kind)
        }

    companion object {
        fun parse(value: JSONObject): DoppReminderItem {
            val id = value.getString("id")
            require(runCatching { UUID.fromString(id) }.isSuccess) { "invalid" }
            val title = value.getString("title")
            require(title.isNotBlank() && title.length <= 200) { "invalid" }
            val app = value.optString("app")
            val sender = value.optString("sender")
            require(app.length <= 200 && sender.length <= 200) { "invalid" }
            val from = value.optString("from").takeIf { value.has("from") && !value.isNull("from") && it.isNotBlank() }?.take(200)
            fun text(key: String) = if (value.has(key) && !value.isNull(key)) value.getString(key).take(200).takeIf { it.isNotBlank() } else null
            return DoppReminderItem(id, title, value.getLong("due"), value.getBoolean("hasTime"), value.getLong("alarm"), app, sender, from,
                text("package"), text("kind"))
        }
    }
}

internal data class DoppSortedRecord(
    val id: String, val group: String, val line: String, val app: String, val sender: String, val pkg: String,
    val date: Long, val did: String, val entry: String?, val ask: Boolean,
    val who: String? = null, val important: Boolean = false, val call: String? = null, val callText: String? = null,
    val detail: String? = null, val meetAt: Long? = null,
    val kind: String? = null, val calling: Boolean = false, val vip: Boolean = false, val mine: Boolean = false,
    val due: Long? = null, val reminded: Boolean = false, val seen: Boolean = false, val undone: Boolean = false,
) {
    val waitsForMe: Boolean get() = findsMe && !seen && !reminded && (entry == null || (did.isEmpty() && !undone && group == "replies"))

    fun level(now: Long): Int = DoppLevel.of(this, now)

    val findsMe: Boolean get() = important && (group == "plans" || group == "replies")

    fun json(): JSONObject = JSONObject().put("id", id).put("group", group).put("line", line).put("app", app)
        .put("sender", sender).put("package", pkg).put("date", date).put("did", did).put("ask", ask)
        .apply {
            if (entry != null) put("entry", entry)
            if (who != null) put("who", who)
            if (important) put("important", true)
            if (call != null) put("call", call)
            if (callText != null) put("callText", callText)
            if (detail != null) put("detail", detail)
            if (meetAt != null) put("meetAt", meetAt)
            if (kind != null) put("kind", kind)
            if (calling) put("calling", true)
            if (vip) put("vip", true)
            if (mine) put("mine", true)
            if (due != null) put("due", due)
            if (reminded) put("reminded", true)
            if (seen) put("seen", true)
            if (undone) put("undone", true)
        }

    companion object {
        fun parse(value: JSONObject): DoppSortedRecord {
            val group = value.getString("group")
            require(group in DoppSortedGroups.order) { "invalid" }
            val line = value.getString("line")
            require(line.length <= 200 && value.optString("app").length <= 200 && value.optString("sender").length <= 200) { "invalid" }
            val entry = if (value.has("entry") && !value.isNull("entry")) value.getString("entry") else null
            require(entry == null || runCatching { UUID.fromString(entry) }.isSuccess) { "invalid" }
            fun text(key: String) = if (value.has(key) && !value.isNull(key)) value.getString(key).take(200) else null
            return DoppSortedRecord(value.getString("id"), group, line, value.optString("app"), value.optString("sender"),
                value.optString("package"), value.getLong("date"), value.optString("did"), entry, value.optBoolean("ask"),
                text("who"), value.optBoolean("important"), text("call"), text("callText"), text("detail"),
                if (value.has("meetAt") && !value.isNull("meetAt")) value.getLong("meetAt") else null,
                text("kind")?.takeIf { it in DoppLevel.kinds }, value.optBoolean("calling"), value.optBoolean("vip"),
                value.optBoolean("mine"), if (value.has("due") && !value.isNull("due")) value.getLong("due") else null,
                value.optBoolean("reminded"), value.optBoolean("seen"), value.optBoolean("undone"))
        }
    }
}

internal object DoppSortedGroups {
    val order = listOf("plans", "replies", "news", "chatter", "ads")
    val folded = setOf("chatter", "ads")
    const val SHOWN = 8

    fun title(group: String): String = when (group) {
        MINE -> "나를 찾는 것"
        "plans" -> "일정"
        "replies" -> "답할 것"
        "news" -> "소식"
        "chatter" -> "잡담"
        else -> "광고"
    }

    fun did(value: String): String? = when (value) {
        "added" -> "미리 알림에 넣음"
        "moved" -> "시각을 옮김"
        "completed" -> "완료로 바꿈"
        "listed" -> "목록에만 둠"
        else -> null
    }

    const val MINE = "mine"

    fun grouped(records: List<DoppSortedRecord>, since: Long, now: Long = System.currentTimeMillis()): List<Pair<String, List<DoppSortedRecord>>> {
        val scoped = records.filter { it.date >= since }
        val mine = DoppLevel.order(scoped.filter { it.findsMe }, now)
        val by = scoped.filter { !it.findsMe }.groupBy { it.group }
        val rest = order.mapNotNull { g -> by[g]?.let { g to DoppLevel.order(it, now) } }
        return if (mine.isNotEmpty()) listOf(MINE to mine) + rest else rest
    }

    fun findsMeToday(records: List<DoppSortedRecord>, items: List<DoppReminderItem>, now: Long, dayStart: Long): List<DoppSortedRecord> {
        val reminded = items.map { it.id }.toSet()
        return DoppLevel.order(records.filter { r ->
            r.waitsForMe && r.date >= dayStart && (r.entry == null || r.entry !in reminded)
        }, now)
    }

    fun calls(records: List<DoppSortedRecord>, alerted: Set<String>, now: Long): List<DoppSortedRecord> =
        records.filter { it.call != null && it.id !in alerted && it.date in (now - CALL_WINDOW)..(now + 60_000L) }

    const val CALL_WINDOW = 15 * 60_000L

    fun counts(records: List<DoppSortedRecord>, since: Long): Map<String, Int> =
        grouped(records, since).associate { it.first to it.second.size }
}

internal object DoppLevel {
    const val LOW = 0
    const val NORMAL = 1
    const val HIGH = 2
    const val SOON = 3 * 3_600_000L
    const val CHANGE_WINDOW = 24 * 3_600_000L
    val kinds = setOf("appointment", "deadline", "changed", "cancelled", "question", "update", "promotion", "chatter")

    fun of(kind: String, calling: Boolean, vip: Boolean, mine: Boolean, due: Long?, now: Long): Int {
        val quiet = kind == "chatter" || kind == "promotion"
        if (calling) return HIGH
        if (vip && !quiet) return HIGH
        if (due != null) {
            val ahead = due - now
            if ((kind == "appointment" || kind == "deadline") && ahead > 0 && ahead <= SOON) return HIGH
            if ((kind == "changed" || kind == "cancelled") && ahead >= 0 && ahead <= CHANGE_WINDOW) return HIGH
        }
        if (quiet) return LOW
        if (mine) return NORMAL
        return when (kind) {
            "appointment", "deadline", "changed", "cancelled", "question" -> NORMAL
            else -> LOW
        }
    }

    fun of(record: DoppSortedRecord, now: Long): Int {
        val kind = record.kind ?: return when (record.group) {
            "plans", "replies" -> NORMAL
            else -> LOW
        }
        val heard = !record.seen
        return of(kind, heard && record.calling, heard && record.vip, heard && record.mine, record.due, now)
    }

    fun of(item: DoppReminderItem, record: DoppSortedRecord?, now: Long): Int =
        if (record?.kind != null) of(record.kind, !record.seen && record.calling, !record.seen && record.vip, !record.seen && record.mine, item.due, now)
        else of(item.kind ?: "appointment", false, false, false, item.due, now)

    fun <T> order(items: List<T>, now: Long, level: (T) -> Int, due: (T) -> Long?, date: (T) -> Long): List<T> =
        items.sortedWith(Comparator { a, b ->
            val la = level(a); val lb = level(b)
            if (la != lb) return@Comparator lb.compareTo(la)
            val da = due(a)?.takeIf { it > now }; val db = due(b)?.takeIf { it > now }
            when {
                da != null && db != null && da != db -> da.compareTo(db)
                da != null && db == null -> -1
                da == null && db != null -> 1
                else -> date(b).compareTo(date(a))
            }
        })

    fun order(records: List<DoppSortedRecord>, now: Long): List<DoppSortedRecord> =
        order(records, now, { of(it, now) }, { it.due }, { it.date })
}

internal data class DoppReminderAction(val actionId: String, val id: String, val kind: String, val at: Long? = null) {
    fun json(): JSONObject = JSONObject().put("actionId", actionId).put("id", id).put("kind", kind).apply { if (at != null) put("at", at) }

    companion object {
        const val DONE = "done"
        const val UNDO = "undo"
        const val REMIND = "remind"
        const val MEET = "meet"
        const val SEEN = "seen"
        fun parse(value: JSONObject) = DoppReminderAction(value.getString("actionId"), value.getString("id"), value.getString("kind"),
            if (value.has("at") && !value.isNull("at")) value.getLong("at") else null)
    }
}

internal data class DoppReminderSnapshot(
    val revision: Long, val enabled: Boolean, val items: List<DoppReminderItem>, val acked: List<String>,
    val sorted: List<DoppSortedRecord>? = null, val today: Map<String, Int>? = null,
) {
    companion object {
        const val MAXIMUM_ITEMS = 200
        const val MAXIMUM_SORTED = 100
        fun parse(value: JSONObject): DoppReminderSnapshot {
            val revision = value.getLong("revision")
            require(revision > 0) { "invalid" }
            val rows = value.getJSONArray("items")
            require(rows.length() <= MAXIMUM_ITEMS) { "size" }
            val items = (0 until rows.length()).map { DoppReminderItem.parse(rows.getJSONObject(it)) }
            require(items.map { it.id }.toSet().size == items.size) { "invalid" }
            val acks = value.optJSONArray("acked") ?: JSONArray()
            require(acks.length() <= 200) { "size" }
            val records = value.optJSONArray("sorted")?.let { rows ->
                require(rows.length() <= MAXIMUM_SORTED) { "size" }
                (0 until rows.length()).map { DoppSortedRecord.parse(rows.getJSONObject(it)) }
            }
            val today = value.optJSONObject("today")?.let { counts ->
                DoppSortedGroups.order.associateWith { counts.optInt(it, 0).coerceAtLeast(0) }
            }
            return DoppReminderSnapshot(revision, value.getBoolean("enabled"), items, (0 until acks.length()).map { acks.getString(it) },
                records, today)
        }
    }
}

internal data class DoppReminderBook(
    val pairing: String = "",
    val revision: Long = 0,
    val enabled: Boolean = false,
    val items: List<DoppReminderItem> = emptyList(),
    val queue: List<DoppReminderAction> = emptyList(),
    val fired: Set<String> = emptySet(),
    val sorted: List<DoppSortedRecord> = emptyList(),
    val today: Map<String, Int> = emptyMap(),
    val alerted: Set<String> = emptySet(),
) {
    val waiting: Set<String> get() = queue.map { it.id }.toSet()
    val visible: List<DoppReminderItem> get() = if (enabled) items.filter { it.id !in waiting } else emptyList()
    val records: List<DoppSortedRecord> get() =
        if (enabled) sorted.map {
            var r = it
            if (r.entry != null && r.entry in waiting) r = r.copy(ask = false)
            if (queue.any { a -> a.id == it.id && a.kind == DoppReminderAction.MEET }) r = r.copy(meetAt = null, seen = true)
            if (queue.any { a -> a.id == it.id && a.kind == DoppReminderAction.SEEN }) r = r.copy(seen = true)
            r
        } else emptyList()

    fun json(): JSONObject = JSONObject().put("pairing", pairing).put("revision", revision).put("enabled", enabled)
        .put("items", JSONArray(items.map { it.json() })).put("queue", JSONArray(queue.map { it.json() }))
        .put("fired", JSONArray(fired.toList())).put("sorted", JSONArray(sorted.map { it.json() }))
        .put("today", JSONObject(today)).put("alerted", JSONArray(alerted.toList()))

    fun reply(): JSONObject = JSONObject().put("revision", revision).put("actions", JSONArray(queue.map { it.json() }))

    companion object {
        fun parse(value: JSONObject): DoppReminderBook {
            val items = value.optJSONArray("items") ?: JSONArray()
            val queue = value.optJSONArray("queue") ?: JSONArray()
            val fired = value.optJSONArray("fired") ?: JSONArray()
            val sorted = value.optJSONArray("sorted") ?: JSONArray()
            val today = value.optJSONObject("today")
            return DoppReminderBook(value.optString("pairing"), value.optLong("revision"), value.optBoolean("enabled"),
                (0 until items.length()).map { DoppReminderItem.parse(items.getJSONObject(it)) },
                (0 until queue.length()).map { DoppReminderAction.parse(queue.getJSONObject(it)) },
                (0 until fired.length()).map { fired.getString(it) }.toSet(),
                (0 until sorted.length()).map { DoppSortedRecord.parse(sorted.getJSONObject(it)) },
                today?.let { t -> DoppSortedGroups.order.filter { t.has(it) }.associateWith { t.optInt(it, 0) } } ?: emptyMap(),
                value.optJSONArray("alerted")?.let { a -> (0 until a.length()).map { a.getString(it) }.toSet() } ?: emptySet())
        }
    }
}

internal sealed interface DoppReminderTiming {
    data class At(val time: Long) : DoppReminderTiming
    data object Now : DoppReminderTiming
    data object Skip : DoppReminderTiming
}

internal data class DoppReminderPlan(val book: DoppReminderBook, val cancel: Set<String>, val applied: Boolean)

internal object DoppReminderRules {
    fun apply(book: DoppReminderBook, pairing: String, snapshot: DoppReminderSnapshot): DoppReminderPlan {
        val sameMac = book.pairing == pairing
        val acked = if (sameMac) book.copy(queue = book.queue.filter { it.actionId !in snapshot.acked }) else book
        if (sameMac && snapshot.revision <= book.revision) return DoppReminderPlan(acked, emptySet(), false)
        val kept = if (sameMac) acked.queue else emptyList()
        val items = if (snapshot.enabled) snapshot.items else emptyList()
        val records = if (!snapshot.enabled) emptyList() else snapshot.sorted ?: if (sameMac) acked.sorted else emptyList()
        val today = if (!snapshot.enabled) emptyMap() else snapshot.today ?: if (sameMac) acked.today else emptyMap()
        val ids = items.map { it.id }.toSet()
        val askable = records.filter { it.ask }.mapNotNull { it.entry }.toSet()
        val next = DoppReminderBook(pairing, snapshot.revision, snapshot.enabled, items,
            kept.filter {
                when (it.kind) {
                    DoppReminderAction.REMIND -> it.id in askable
                    DoppReminderAction.MEET -> records.any { r -> r.id == it.id && r.meetAt != null }
                    DoppReminderAction.SEEN -> records.any { r -> r.id == it.id && !r.seen }
                    else -> it.id in ids
                }
            },
            if (sameMac) acked.fired.filter { it in ids }.toSet() else emptySet(), records, today,
            if (sameMac) acked.alerted.filter { a -> records.any { it.id == a } }.toSet() else emptySet())
        val shown = next.visible.map { it.id }.toSet()
        return DoppReminderPlan(next, book.items.map { it.id }.filter { it !in shown }.toSet(), true)
    }

    fun see(book: DoppReminderBook, id: String, actionId: String): DoppReminderBook? {
        if (book.records.none { it.id == id && !it.seen }) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, id, DoppReminderAction.SEEN))
    }

    fun meet(book: DoppReminderBook, id: String, at: Long, now: Long, actionId: String): DoppReminderBook? {
        if (at <= now || book.records.none { it.id == id && it.meetAt != null }) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, id, DoppReminderAction.MEET, at))
    }

    fun act(book: DoppReminderBook, id: String, kind: String, actionId: String): DoppReminderBook? {
        if (kind == DoppReminderAction.REMIND) {
            if (book.records.none { it.entry == id && it.ask }) return null
            return book.copy(queue = book.queue + DoppReminderAction(actionId, id, kind))
        }
        if (kind != DoppReminderAction.DONE && kind != DoppReminderAction.UNDO) return null
        if (book.visible.none { it.id == id }) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, id, kind))
    }

    fun timing(item: DoppReminderItem, now: Long, dayEnd: (Long) -> Long): DoppReminderTiming = when {
        item.alarm > now -> DoppReminderTiming.At(item.alarm)
        (if (item.hasTime) item.due else dayEnd(item.due)) > now -> DoppReminderTiming.Now
        else -> DoppReminderTiming.Skip
    }

    fun pending(book: DoppReminderBook, now: Long, dayEnd: (Long) -> Long): List<Pair<DoppReminderItem, DoppReminderTiming>> =
        book.visible.filter { it.id !in book.fired }.map { it to timing(it, now, dayEnd) }

    fun dayEnd(at: Long): Long = Calendar.getInstance().run {
        timeInMillis = at
        set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        add(Calendar.DAY_OF_YEAR, 1)
        timeInMillis
    }

    fun today(at: Long, now: Long): Boolean = dayEnd(at) == dayEnd(now)

    fun stamp(at: Long, now: Long, korean: Boolean): String {
        val pattern = when {
            today(at, now) && korean -> "a h:mm"
            today(at, now) -> "h:mm a"
            korean -> "M월 d일 (E)"
            else -> "MMM d (EEE)"
        }
        return SimpleDateFormat(pattern, if (korean) Locale.KOREA else Locale.US).format(Date(at))
    }

    fun words(item: DoppReminderItem, korean: Boolean): String {
        val pattern = when {
            korean && item.hasTime -> "M월 d일 (E) a h:mm"
            korean -> "M월 d일 (E)"
            item.hasTime -> "MMM d (EEE) h:mm a"
            else -> "MMM d (EEE)"
        }
        val due = SimpleDateFormat(pattern, if (korean) Locale.KOREA else Locale.US).format(Date(item.due))
        return if (item.sender.isBlank()) due else "$due, ${item.sender}"
    }
}

internal object DoppReminders {
    const val CAPABILITY = "doppRemindersV1"
    const val ACTION = "doppReminders"
    const val CHANNEL = "dopp-reminders"
    private const val PREFERENCES = "dopp_reminders"
    private const val KEY = "book"
    private const val NOTICE = 5110
    const val ACTION_FIRE = "local.androidrelay.action.DOPP_REMINDER_FIRE"
    const val ACTION_DONE = "local.androidrelay.action.DOPP_REMINDER_DONE"
    const val ACTION_OPEN = "local.androidrelay.action.DOPP_REMINDERS"
    const val ACTION_OPEN_SORTED = "local.androidrelay.action.DOPP_SORTED"
    @Volatile var openSorted = false
    const val EXTRA_ID = "id"
    @Volatile var openRequested = false
    private val listeners = mutableListOf<() -> Unit>()
    private val main by lazy { Handler(Looper.getMainLooper()) }

    @Synchronized fun book(context: Context): DoppReminderBook = runCatching {
        context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(KEY, null)
            ?.let { DoppReminderBook.parse(JSONObject(it)) }
    }.getOrNull() ?: DoppReminderBook()

    @Synchronized private fun save(context: Context, book: DoppReminderBook) {
        context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().putString(KEY, book.json().toString()).commit()
    }

    fun receive(context: Context, pairing: String, payload: JSONObject): JSONObject {
        val app = context.applicationContext
        val snapshot = DoppReminderSnapshot.parse(payload)
        val plan = synchronized(this) {
            val plan = DoppReminderRules.apply(book(app), pairing, snapshot)
            save(app, plan.book)
            plan
        }
        plan.cancel.forEach { cancel(app, it) }
        if (plan.applied) arm(app, plan.book)
        if (plan.applied) alert(app)
        changed()
        return plan.book.reply()
    }

    fun act(context: Context, id: String, kind: String): Boolean {
        val app = context.applicationContext
        val next = synchronized(this) {
            DoppReminderRules.act(book(app), id, kind, UUID.randomUUID().toString().lowercase())?.also { save(app, it) }
        } ?: return false
        cancel(app, id)
        changed()
        main.post { local.androidrelay.companion.maccontrol.MacControlClient.doppRemindersNudge() }
        return next.queue.isNotEmpty()
    }

    fun see(context: Context, id: String): Boolean {
        val app = context.applicationContext
        synchronized(this) {
            DoppReminderRules.see(book(app), id, UUID.randomUUID().toString().lowercase())?.also { save(app, it) }
        } ?: return false
        changed()
        main.post { local.androidrelay.companion.maccontrol.MacControlClient.doppRemindersNudge() }
        return true
    }

    fun meet(context: Context, id: String, at: Long): Boolean {
        val app = context.applicationContext
        synchronized(this) {
            DoppReminderRules.meet(book(app), id, at, System.currentTimeMillis(), UUID.randomUUID().toString().lowercase())?.also { save(app, it) }
        } ?: return false
        changed()
        main.post { local.androidrelay.companion.maccontrol.MacControlClient.doppRemindersNudge() }
        return true
    }

    fun restore(context: Context) = arm(context.applicationContext, book(context))

    private fun alert(context: Context) {
        val due = synchronized(this) {
            val book = book(context)
            val calls = DoppSortedGroups.calls(book.records, book.alerted, System.currentTimeMillis())
            if (calls.isNotEmpty()) save(context, book.copy(alerted = book.alerted + calls.map { it.id }))
            calls
        }
        due.forEach { notifyCall(context, it) }
    }

    private fun notifyCall(context: Context, record: DoppSortedRecord) {
        UiText.initialize(context)
        val manager = channel(context) ?: return
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
            .setContentTitle(record.call)
            .setContentText(record.callText ?: record.line)
            .setStyle(Notification.BigTextStyle().bigText(record.callText ?: record.line))
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setAutoCancel(true)
        dress(context, builder, record.pkg, DoppLevel.HIGH)
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            it.action = ACTION_OPEN_SORTED
            builder.setContentIntent(PendingIntent.getActivity(context, NOTICE + 1, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        runCatching { manager.notify("call:" + record.id, NOTICE, builder.build()) }
    }

    fun fire(context: Context, id: String) {
        val app = context.applicationContext
        val item = synchronized(this) {
            val book = book(app)
            val item = book.visible.firstOrNull { it.id == id && it.id !in book.fired } ?: return
            save(app, book.copy(fired = book.fired + id))
            item
        }
        notify(app, item)
    }

    private fun arm(context: Context, book: DoppReminderBook) {
        val alarm = context.getSystemService(AlarmManager::class.java) ?: return
        val now = System.currentTimeMillis()
        for ((item, timing) in DoppReminderRules.pending(book, now, DoppReminderRules::dayEnd)) {
            when (timing) {
                is DoppReminderTiming.At -> {
                    val intent = fireIntent(context, item.id)
                    if (exactAllowed(context)) alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, timing.time, intent)
                    else alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, timing.time, intent)
                }
                DoppReminderTiming.Now -> fire(context, item.id)
                DoppReminderTiming.Skip -> alarm.cancel(fireIntent(context, item.id))
            }
        }
    }

    fun exactAllowed(context: Context): Boolean =
        Build.VERSION.SDK_INT < 31 || context.getSystemService(AlarmManager::class.java)?.canScheduleExactAlarms() == true

    private fun cancel(context: Context, id: String) {
        context.getSystemService(AlarmManager::class.java)?.cancel(fireIntent(context, id))
        context.getSystemService(NotificationManager::class.java)?.cancel(id, NOTICE)
    }

    private fun fireIntent(context: Context, id: String): PendingIntent = PendingIntent.getBroadcast(context, 0,
        Intent(ACTION_FIRE, Uri.parse("dopp-reminder:$id")).setClass(context, DoppReminderReceiver::class.java).putExtra(EXTRA_ID, id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    fun channel(context: Context): NotificationManager? {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return null
        manager.createNotificationChannel(NotificationChannel(CHANNEL, UiText.text("Dopp 챙긴 일"), NotificationManager.IMPORTANCE_HIGH))
        return manager
    }

    private fun notify(context: Context, item: DoppReminderItem) {
        UiText.initialize(context)
        val manager = channel(context) ?: return
        val done = PendingIntent.getBroadcast(context, 0,
            Intent(ACTION_DONE, Uri.parse("dopp-reminder-done:${item.id}")).setClass(context, DoppReminderReceiver::class.java).putExtra(EXTRA_ID, item.id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val text = DoppReminderRules.words(item, UiText.language == "ko")
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
            .setContentTitle(item.title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_REMINDER)
            .setAutoCancel(true)
            .addAction(Notification.Action.Builder(null, UiText.text("완료"), done).build())
        val record = book(context).records.firstOrNull { it.entry == item.id }
        dress(context, builder, item.pkg ?: record?.pkg, DoppLevel.of(item, record, System.currentTimeMillis()))
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            it.action = ACTION_OPEN
            builder.setContentIntent(PendingIntent.getActivity(context, NOTICE, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        runCatching { manager.notify(item.id, NOTICE, builder.build()) }
    }

    private fun dress(context: Context, builder: Notification.Builder, pkg: String?, level: Int) {
        val dark = (context.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        builder.setColor(DoppLook.bar(context, level, dark) ?: ProductAccent.color(context, dark))
        DoppLook.icon(context, pkg)?.let { builder.setLargeIcon(DoppLook.bitmap(it, context)) }
    }

    fun takeIntent(intent: Intent?) {
        if (intent?.action != ACTION_OPEN && intent?.action != ACTION_OPEN_SORTED) return
        openSorted = intent.action == ACTION_OPEN_SORTED
        openRequested = true
        intent.action = null
    }

    fun observe(listener: () -> Unit): () -> Unit {
        synchronized(listeners) { listeners += listener }
        return { synchronized(listeners) { listeners -= listener } }
    }

    private fun changed() {
        main.post { synchronized(listeners) { listeners.toList() }.forEach { it() } }
    }
}

class DoppReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        when (intent?.action) {
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED -> DoppReminders.restore(context)
            DoppReminders.ACTION_FIRE -> intent.getStringExtra(DoppReminders.EXTRA_ID)?.let { DoppReminders.fire(context, it) }
            DoppReminders.ACTION_DONE -> intent.getStringExtra(DoppReminders.EXTRA_ID)?.let {
                DoppReminders.act(context, it, DoppReminderAction.DONE)
            }
        }
    }
}
