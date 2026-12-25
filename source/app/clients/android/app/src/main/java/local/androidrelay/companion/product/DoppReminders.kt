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
import android.util.Log
import local.androidrelay.companion.UiText
import local.androidrelay.companion.notifications.NotificationPostingApp
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.relay.DoppPhoneFailure
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.UUID

private fun JSONObject.priorityWeight(): Int? = if (isNull("weight")) null else getInt("weight").coerceIn(-3, 3)

private fun String.doppText() = take(200).trimEnd { it.isHighSurrogate() }

internal enum class DoppAppPriority(val title: String) {
    HIGHEST("매우 높음"), HIGHER("높음"), NORMAL("보통"), LOWER("낮음"), LOWEST("매우 낮음"), EXCLUDED("이 앱 제외");

    val wire get() = name.lowercase()

    companion object {
        fun parse(value: String) = requireNotNull(entries.firstOrNull { it.wire == value }) { "invalid" }
    }
}

internal data class DoppPhoneApp(val id: String, val pkg: String, val name: String, val profile: String?, val priority: DoppAppPriority,
    val chosenAt: Long? = null) {
    val enabled get() = priority != DoppAppPriority.EXCLUDED
    val lookupProfile get() = if (profile == null) null else id.removePrefix("$pkg/")

    fun json(): JSONObject = JSONObject().put("id", id).put("package", pkg).put("name", name)
        .put("profile", profile).put("priority", priority.wire).put("chosenAt", chosenAt)
}

private fun <T : Any> JSONArray.rows(saved: Boolean, read: (JSONObject) -> T) = (0 until length()).mapNotNull { i ->
    if (saved) DoppPhoneFailure.LOAD.attempt { read(getJSONObject(i)) }.getOrNull() else read(getJSONObject(i))
}

private fun JSONObject.doppApps(saved: Boolean = false): List<DoppPhoneApp>? {
    if (isNull("apps")) return null
    val values = getJSONArray("apps")
    require(values.length() <= 300) { "size" }
    val ids = mutableSetOf<String>()
    return values.rows(saved) { app ->
        val id = app.getString("id")
        require(id.isNotBlank() && ids.add(id)) { "invalid" }
        val pkg = app.getString("package")
        DoppPhoneApp(id, pkg, NotificationPostingApp.name(pkg, app.getString("name")), if (app.isNull("profile")) null else app.getString("profile"),
            DoppAppPriority.parse(app.getString("priority")), if (app.isNull("chosenAt")) null else app.getLong("chosenAt"))
    }
}

internal data class DoppRing(val at: Long, val kind: String) {
    fun json(): JSONObject = JSONObject().put("at", at).put("kind", kind)

    companion object {
        const val BEFORE = "before"
        const val LEAVE_SOON = "leaveSoon"
        const val LEAVE = "leave"
        const val DUE = "due"
        const val ALARM = "alarm"
        const val SNOOZE = "snooze"
        private val kinds = setOf(BEFORE, LEAVE_SOON, LEAVE, DUE, ALARM)
        const val MAXIMUM = 8

        fun parse(value: JSONObject) = DoppRing(value.getLong("at"), value.optString("kind").takeIf { it in kinds } ?: BEFORE)
    }
}

internal data class DoppReminderItem(
    val id: String, val title: String, val due: Long, val hasTime: Boolean, val alarm: Long, val app: String, val sender: String,
    val from: String? = null, val pkg: String? = null, val kind: String? = null,
    val weight: Int? = null, val date: Long? = null, val appID: String? = null,
    val rings: List<DoppRing>? = null, val travel: Int? = null,
) {
    val ringList: List<DoppRing> get() = (rings ?: listOf(DoppRing(alarm, DoppRing.ALARM))).sortedBy { it.at }

    fun key(ring: DoppRing) = "$id@${ring.at}"

    val leaves: Boolean get() = hasTime && kind != "deadline" && sender != "Dopp" && rings != null

    fun json(): JSONObject = JSONObject().put("id", id).put("title", title).put("due", due).put("hasTime", hasTime)
        .put("alarm", alarm).put("app", app).put("sender", sender).apply {
            if (from != null) put("from", from)
            if (pkg != null) put("package", pkg)
            if (date != null) put("date", date)
            if (kind != null) put("kind", kind)
            if (appID != null) put("appID", appID)
            if (weight != null) put("weight", weight)
            if (rings != null) put("rings", JSONArray(rings.map { it.json() }))
            if (travel != null) put("travel", travel)
        }

    companion object {
        fun parse(value: JSONObject): DoppReminderItem {
            val id = value.getString("id")
            require(runCatching { UUID.fromString(id) }.isSuccess) { "invalid" }
            val title = value.getString("title").doppText()
            require(title.isNotBlank()) { "invalid" }
            val pkg = value.optString("package")
            val app = NotificationPostingApp.name(pkg, value.optString("app")).doppText()
            val sender = NotificationPostingApp.sender(pkg, value.optString("sender"), app).doppText()
            fun text(key: String) = if (value.isNull(key)) null else value.getString(key).doppText().takeIf { it.isNotBlank() }
            val rings = value.optJSONArray("rings")?.let { list ->
                require(list.length() <= DoppRing.MAXIMUM) { "size" }
                (0 until list.length()).map { DoppRing.parse(list.getJSONObject(it)) }
            }
            val travel = if (value.has("travel") && !value.isNull("travel")) value.getInt("travel").takeIf { it in 1..1440 } else null
            return DoppReminderItem(id, title, value.getLong("due"), value.getBoolean("hasTime"), value.getLong("alarm"), app, sender, text("from"),
                text("package"), text("kind"), value.priorityWeight(), if (value.isNull("date")) null else value.getLong("date"),
                if (value.isNull("appID")) null else value.getString("appID"), rings, travel)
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
    val weight: Int? = null, val appID: String? = null, val askTime: Boolean = false, val noTime: Boolean = false,
) {
    val takesTime: Boolean get() = askTime || noTime

    val effectiveWeight: Int get() {
        val points = weight ?: if (vip) 3 else 0
        return if (seen || kind == "chatter") minOf(0, points) else points
    }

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
            if (appID != null) put("appID", appID)
            if (weight != null) put("weight", weight)
            if (calling) put("calling", true)
            if (vip) put("vip", true)
            if (mine) put("mine", true)
            if (due != null) put("due", due)
            if (reminded) put("reminded", true)
            if (seen) put("seen", true)
            if (undone) put("undone", true)
            if (askTime) put("askTime", true)
            if (noTime) put("noTime", true)
        }

    companion object {
        fun parse(value: JSONObject): DoppSortedRecord {
            val group = value.getString("group")
            require(group in DoppSortedGroups.wireGroups) { "invalid" }
            val line = value.getString("line").doppText()
            val entry = if (value.has("entry") && !value.isNull("entry")) value.getString("entry") else null
            require(entry == null || runCatching { UUID.fromString(entry) }.isSuccess) { "invalid" }
            fun text(key: String) = if (value.isNull(key)) null else value.getString(key).doppText()
            val pkg = value.optString("package")
            val app = NotificationPostingApp.name(pkg, value.optString("app")).doppText()
            val sender = NotificationPostingApp.sender(pkg, value.optString("sender"), app).doppText()
            return DoppSortedRecord(value.getString("id"), group, line, app, sender,
                pkg, value.getLong("date"), value.optString("did"), entry, value.optBoolean("ask"),
                text("who"), value.optBoolean("important"), text("call"), text("callText"), text("detail"),
                if (value.has("meetAt") && !value.isNull("meetAt")) value.getLong("meetAt") else null,
                text("kind")?.takeIf { it in DoppLevel.kinds }, value.optBoolean("calling"), value.optBoolean("vip"),
                value.optBoolean("mine"), if (value.has("due") && !value.isNull("due")) value.getLong("due") else null,
                value.optBoolean("reminded"), value.optBoolean("seen"), value.optBoolean("undone"), value.priorityWeight(),
                if (value.isNull("appID")) null else value.getString("appID"), value.optBoolean("askTime"),
                value.optBoolean("noTime"))
        }
    }
}

internal object DoppSortedGroups {
    val wireGroups = listOf("plans", "replies", "news", "chatter", "ads")
    val order = wireGroups + "spam"
    val folded = setOf("chatter", "ads", "spam")
    const val SHOWN = 8

    fun title(group: String): String = when (group) {
        MINE -> "나를 찾는 알림"
        "plans" -> "일정"
        "replies" -> "답할 것"
        "news" -> "소식"
        "chatter" -> "잡담"
        "spam" -> "스팸"
        else -> "광고"
    }

    fun did(value: String): String? = when (value) {
        "added" -> "미리 알림에 추가됨"
        "moved" -> "시각 바뀜"
        "completed" -> "완료됨"
        "listed" -> "미리 알림 없음"
        else -> null
    }

    const val MINE = "mine"

    fun grouped(records: List<DoppSortedRecord>, since: Long, now: Long = System.currentTimeMillis()): List<Pair<String, List<DoppSortedRecord>>> {
        val scoped = records.filter { it.date >= since }
        val mine = DoppLevel.order(scoped.filter { it.findsMe }, now)
        val by = scoped.filter { !it.findsMe }.groupBy { if (it.kind == "spam") "spam" else it.group }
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
        records.filter { it.group != "ads" && !it.seen && it.call != null && it.id !in alerted && it.date in (now - CALL_WINDOW)..(now + 60_000L) }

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
    val kinds = setOf("appointment", "deadline", "changed", "cancelled", "question", "update", "promotion", "chatter", "spam")

    fun of(kind: String, calling: Boolean, weight: Int, mine: Boolean, due: Long?, now: Long): Int {
        var points = when (kind) {
            "promotion", "spam" -> return LOW
            "appointment", "deadline", "changed", "cancelled", "question" -> 2
            "update" -> 1
            else -> 0
        }
        if (calling) points += 4
        if (mine) points += 1
        if (due != null) {
            val ahead = due - now
            if ((kind == "appointment" || kind == "deadline") && ahead > 0 && ahead <= SOON) points += 3
            if ((kind == "changed" || kind == "cancelled") && ahead >= 0 && ahead <= CHANGE_WINDOW) points += 3
        }
        if (kind != "chatter" || weight < 0) points += weight
        return when {
            points >= 4 -> HIGH
            points >= 2 -> NORMAL
            else -> LOW
        }
    }

    fun of(record: DoppSortedRecord, now: Long, due: Long? = record.due): Int {
        val kind = record.kind ?: return when (record.group) {
            "plans", "replies" -> NORMAL
            else -> LOW
        }
        return of(kind, !record.seen && record.calling, record.effectiveWeight, !record.seen && record.mine, due, now)
    }

    fun of(item: DoppReminderItem, record: DoppSortedRecord?, now: Long): Int =
        if (record?.kind != null) of(record, now, item.due)
        else of(item.kind ?: "appointment", false, item.weight ?: 0, false, item.due, now)

    fun <T> order(items: List<T>, now: Long, level: (T) -> Int, due: (T) -> Long?, weight: (T) -> Int, date: (T) -> Long): List<T> =
        items.sortedWith(compareByDescending(level)
            .thenBy { due(it)?.takeIf { time -> time > now } ?: Long.MAX_VALUE }
            .thenByDescending(weight)
            .thenByDescending(date))

    fun order(records: List<DoppSortedRecord>, now: Long): List<DoppSortedRecord> =
        order(records, now, { of(it, now) }, { it.due }, { it.effectiveWeight }, { it.date })
}

internal data class DoppReminderAction(val actionId: String, val id: String, val kind: String, val at: Long? = null,
    val priority: DoppAppPriority? = null, val pickedAt: Long = 0) {
    fun json(saved: Boolean = false): JSONObject = JSONObject().put("actionId", actionId).put("id", id).put("kind", kind).apply {
        if (saved && pickedAt != 0L) put("pickedAt", pickedAt)
        if (at != null) put("at", at)
        if (priority != null) put("priority", priority.wire)
    }

    companion object {
        const val DONE = "done"
        const val UNDO = "undo"
        const val REMIND = "remind"
        const val MEET = "meet"
        const val SEEN = "seen"
        const val APP = "app"
        const val TRAVEL = "travel"
        const val REMIND_AT = "remindAt"
        fun parse(value: JSONObject) = DoppReminderAction(value.getString("actionId"), value.getString("id"), value.getString("kind"),
            if (value.isNull("at")) null else value.getLong("at"),
            if (value.isNull("priority")) null else DoppAppPriority.parse(value.getString("priority")), value.optLong("pickedAt"))
    }
}

internal data class DoppReminderSnapshot(
    val revision: Long, val enabled: Boolean, val items: List<DoppReminderItem>, val acked: List<String>,
    val sorted: List<DoppSortedRecord>? = null, val today: Map<String, Int>? = null,
    val apps: List<DoppPhoneApp>? = null, val features: Set<String> = emptySet(),
    val base: Long? = null, val gone: Set<String>? = null,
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
                DoppSortedGroups.wireGroups.associateWith { counts.optInt(it, 0).coerceAtLeast(0) }
            }
            val features = value.optJSONArray("features")?.let { list -> (0 until minOf(list.length(), 20)).map { list.getString(it) }.toSet() }
            return DoppReminderSnapshot(revision, value.getBoolean("enabled"), items, (0 until acks.length()).map { acks.getString(it) },
                records, today, value.doppApps(), features ?: emptySet(),
                if (value.isNull("base")) null else value.getLong("base"),
                value.optJSONArray("gone")?.let { list ->
                    require(list.length() <= MAXIMUM_SORTED) { "size" }
                    (0 until list.length()).map { list.getString(it) }.toSet()
                })
        }
    }
}

internal fun doppKindCounts(parts: JSONObject): String {
    val counts = parts.keys().asSequence().map { parts.getString(it) }.groupingBy { it }.eachCount()
    val missing = counts["unknown"] ?: 0
    val kinds = listOf("clock", "leisure", "device", "mail", "none", "unknown")
    return "apps=${parts.length()} lookedUp=${parts.length() - missing} notFound=$missing " +
        kinds.joinToString(" ") { "$it=${counts[it] ?: 0}" }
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
    val apps: List<DoppPhoneApp>? = null,
    val armed: Set<String> = emptySet(),
    val missed: Set<String> = emptySet(),
    val snoozed: Map<String, Long> = emptyMap(),
    val asked: Set<String> = emptySet(),
    val features: Set<String> = emptySet(),
    val chosen: List<DoppReminderItem> = emptyList(),
) {
    val waiting = queue.filter { it.kind != DoppReminderAction.APP && it.kind != DoppReminderAction.TRAVEL }.map { it.id }.toSet()
    private val excluded = apps.orEmpty().filterNot { it.enabled }.map { it.id }.toSet()
    private val ended = queue.filter { it.kind == DoppReminderAction.DONE || it.kind == DoppReminderAction.UNDO }.map { it.id }.toSet()
    private val travel = queue.filter { it.kind == DoppReminderAction.TRAVEL }.associateBy { it.id }
    val active: List<DoppReminderItem> get() {
        if (!enabled) return emptyList()
        val rows = items.filter { it.id !in waiting } + chosen.filter { it.id !in ended }
        return if (travel.isEmpty()) rows else rows.map { item ->
            travel[item.id]?.let { DoppReminderRules.leaving(item, it) } ?: item
        }
    }
    val visible: List<DoppReminderItem> get() = active
    val records: List<DoppSortedRecord> get() =
        if (enabled) sorted.filter { it.appID !in excluded }.map {
            var r = it
            if (r.entry != null && r.entry in waiting) r = r.copy(ask = false, askTime = false, noTime = false)
            if (queue.any { a -> a.id == it.id && a.kind == DoppReminderAction.MEET }) r = r.copy(meetAt = null, seen = true)
            if (queue.any { a -> a.id == it.id && a.kind == DoppReminderAction.SEEN }) r = r.copy(seen = true)
            r
        } else emptyList()

    fun travelPending(id: String): Int? = travel[id]?.at?.toInt()

    fun json(): JSONObject = JSONObject().put("pairing", pairing).put("revision", revision).put("enabled", enabled)
        .put("items", JSONArray(items.map { it.json() })).put("queue", JSONArray(queue.map { it.json(saved = true) }))
        .put("fired", JSONArray(fired.toList())).put("sorted", JSONArray(sorted.map { it.json() }))
        .put("today", JSONObject(today)).put("alerted", JSONArray(alerted.toList()))
        .put("apps", apps?.let { JSONArray(it.map(DoppPhoneApp::json)) })
        .put("armed", JSONArray(armed.toList())).put("missed", JSONArray(missed.toList()))
        .put("snoozed", JSONObject().apply { snoozed.forEach { (k, v) -> put(k, v) } }).put("asked", JSONArray(asked.toList()))
        .put("features", JSONArray(features.toList())).put("chosen", JSONArray(chosen.map { it.json() }))

    fun reply(requested: List<DoppPhoneApp>? = apps, lookup: ((DoppPhoneApp) -> NotificationPostingApp?)? = null): JSONObject {
        val result = JSONObject().put("revision", revision)
            .put("actions", JSONArray(queue.filter { it.kind != DoppReminderAction.APP || requested != null }.map { it.json() }))
        if (requested != null && lookup != null) {
            val parts = JSONObject()
            for (app in requested) {
                val found = lookup(app)
                parts.put(app.id, if (found == null) "unknown" else found.part ?: "none")
            }
            result.put("appParts", parts)
        }
        return result
    }

    companion object {
        private fun JSONObject.strings(key: String): Set<String> =
            optJSONArray(key)?.let { a -> (0 until a.length()).map { a.getString(it) }.toSet() } ?: emptySet()

        fun parse(value: JSONObject): DoppReminderBook {
            val items = value.optJSONArray("items") ?: JSONArray()
            val queue = value.optJSONArray("queue") ?: JSONArray()
            val sorted = value.optJSONArray("sorted") ?: JSONArray()
            val today = value.optJSONObject("today")
            val chosen = value.optJSONArray("chosen") ?: JSONArray()
            val list = items.rows(true, DoppReminderItem::parse)
            val byId = list.associateBy { it.id }
            val fired = value.strings("fired").map { key ->
                if (key.contains('@')) key else byId[key]?.let { "${it.id}@${it.alarm}" } ?: key
            }.toSet()
            val snoozed = value.optJSONObject("snoozed")?.let { o ->
                o.keys().asSequence().mapNotNull { id -> DoppPhoneFailure.LOAD.attempt { id to o.getLong(id) }.getOrNull() }.toMap()
            } ?: emptyMap()
            return DoppReminderBook(value.optString("pairing"), value.optLong("revision"), value.optBoolean("enabled"),
                list,
                queue.rows(true, DoppReminderAction::parse),
                fired,
                sorted.rows(true, DoppSortedRecord::parse),
                today?.let { t -> DoppSortedGroups.wireGroups.filter { t.has(it) }.associateWith { t.optInt(it, 0) } } ?: emptyMap(),
                value.strings("alerted"),
                value.doppApps(saved = true), value.strings("armed"), value.strings("missed"), snoozed, value.strings("asked"),
                value.strings("features"), chosen.rows(true, DoppReminderItem::parse))
        }
    }
}

internal data class DoppRingTask(val item: DoppReminderItem, val key: String, val ring: DoppRing, val step: Step, val late: Boolean = false) {
    enum class Step { ARM, FIRE, MISS, SKIP }
}

internal data class DoppReminderPlan(val book: DoppReminderBook, val cancel: Set<String>, val applied: Boolean,
    val cancelKeys: Set<String> = emptySet())

internal object DoppReminderRules {
    const val LATE_LIMIT = 2 * 3_600_000L
    const val LATE_MARK = 60_000L
    const val SNOOZE = 10 * 60_000L
    private const val MAX_ARMED = 400
    private const val ASK_WINDOW = 12 * 3_600_000L
    private const val LEAVE_WARNING = 10 * 60_000L
    private const val MERGE = 5 * 60_000L
    const val TRAVEL = "travel"
    const val REMIND_AT = "remindAt"

    fun snoozeKey(id: String, at: Long) = "$id@s$at"

    fun notices(book: DoppReminderBook): Set<String> = (book.items + book.chosen).map { it.id }.toSet() +
        book.alerted.map { "call:$it" } + book.asked.map { "ask:$it" }

    fun keys(book: DoppReminderBook, now: Long = System.currentTimeMillis()): Set<String> {
        val active = book.active
        val rings = active.flatMap { item -> item.ringList.map { item.key(it) to it.at } } +
            active.mapNotNull { item -> book.snoozed[item.id]?.let { snoozeKey(item.id, it) to it } }
        val (due, future) = rings.partition { it.second <= now }
        val upcoming = future.filterNot { it.first in book.fired }.sortedBy { it.second }.take(MAX_ARMED)
        return (due + upcoming).mapTo(mutableSetOf()) { it.first }
    }

    private fun DoppReminderAction.makes(): String? = when (kind) {
        DoppReminderAction.REMIND, DoppReminderAction.REMIND_AT -> id
        DoppReminderAction.MEET -> actionId
        else -> null
    }

    private fun chosen(record: DoppSortedRecord, id: String, at: Long) = DoppReminderItem(id, record.line.ifBlank { record.app }, at, true, at,
        record.app, record.sender, pkg = record.pkg.ifBlank { null }, kind = record.kind, weight = record.weight, date = record.date,
        appID = record.appID, rings = listOf(DoppRing(at, DoppRing.DUE)))

    fun leaving(item: DoppReminderItem, choice: DoppReminderAction): DoppReminderItem {
        val minutes = choice.at?.toInt() ?: return item
        if (minutes == (item.travel ?: 0)) return item
        val leave = item.due - minutes * 60_000L
        val soon = leave - LEAVE_WARNING
        val rest = item.ringList.filter { it.kind != DoppRing.LEAVE && it.kind != DoppRing.LEAVE_SOON }
        val rings = if (minutes == 0) rest else rest.filter {
            when (it.kind) {
                DoppRing.BEFORE -> it.at < soon - MERGE
                DoppRing.DUE -> it.at > leave + MERGE
                else -> true
            }
        } + listOf(DoppRing(soon, DoppRing.LEAVE_SOON), DoppRing(leave, DoppRing.LEAVE))
        return item.copy(travel = minutes.takeIf { it > 0 },
            rings = rings.filter { it.at > choice.pickedAt }.ifEmpty { listOf(DoppRing(item.due, DoppRing.DUE)) }.sortedBy { it.at })
    }

    fun limit(item: DoppReminderItem, dayEnd: (Long) -> Long = ::dayEnd) = if (item.hasTime) item.due + LATE_LIMIT else dayEnd(maxOf(item.due, item.ringList.maxOfOrNull { it.at } ?: item.due))

    fun whole(book: DoppReminderBook, pairing: String, snapshot: DoppReminderSnapshot): DoppReminderSnapshot? {
        val base = snapshot.base ?: return snapshot
        if (book.pairing != pairing || book.revision != base) return null
        val changed = snapshot.sorted.orEmpty()
        val sorted = snapshot.gone?.let { gone ->
            val known = book.sorted.map { it.id }.toSet()
            val updates = changed.associateBy { it.id }
            changed.filter { it.id !in known } + book.sorted.filter { it.id !in gone }.map { updates[it.id] ?: it }
        } ?: snapshot.sorted
        return snapshot.copy(sorted = sorted, apps = snapshot.apps ?: book.apps, base = null, gone = null)
    }

    fun apply(book: DoppReminderBook, pairing: String, snapshot: DoppReminderSnapshot, now: Long = System.currentTimeMillis(),
        dayEnd: (Long) -> Long = ::dayEnd): DoppReminderPlan {
        val sameMac = book.pairing == pairing
        val acked = if (sameMac) book.copy(queue = book.queue.filter { it.actionId !in snapshot.acked }) else book
        if (sameMac && snapshot.revision < book.revision) return DoppReminderPlan(acked, emptySet(), false)
        val kept = when {
            !sameMac -> emptyList()
            "rings" in snapshot.features -> acked.queue
            else -> {
                val ended = acked.queue.filter { it.kind == DoppReminderAction.DONE || it.kind == DoppReminderAction.UNDO }.map { it.id }.toSet()
                val cancelled = acked.queue.filter { it.kind == DoppReminderAction.MEET && it.actionId in ended }.map { it.actionId }.toSet()
                acked.queue.filterNot { it.actionId in cancelled || it.id in cancelled }
            }
        }
        val records = if (!snapshot.enabled) emptyList() else snapshot.sorted ?: if (sameMac) acked.sorted else emptyList()
        val today = if (!snapshot.enabled) emptyMap() else snapshot.today ?: if (sameMac) acked.today else emptyMap()
        val changes = kept.filter { it.kind == DoppReminderAction.APP }.associateBy { it.id }
        val priorApps = if (sameMac) book.apps?.associateBy { it.id } else null
        val apps = snapshot.apps?.map { app ->
            val change = changes[app.id]
            val priority = change?.priority ?: app.priority
            val last = app.chosenAt ?: priorApps?.get(app.id)?.takeIf { it.priority == priority }?.chosenAt
            app.copy(priority = priority, chosenAt = change?.at?.let { maxOf(it, last ?: 0) } ?: last)
        }
        val made = snapshot.items.map { it.id }.toSet()
        val open = kept.mapNotNull { it.makes() }.toSet() - made
        val chosen = if (snapshot.enabled && sameMac) book.chosen.filter { it.id in open } else emptyList()
        val previous = if (sameMac) book.active.associateBy { it.id } else emptyMap()
        val fired = if (sameMac) book.fired.toMutableSet() else mutableSetOf()
        val moved = mutableSetOf<String>()
        val items = (if (snapshot.enabled) snapshot.items else emptyList()).map { item ->
            val old = previous[item.id]
            val rings = item.ringList
            if (old == null || old.due != item.due || old.hasTime != item.hasTime) {
                if (old != null) moved += item.id
                val past = rings.filter { it.at <= now }
                val ahead = limit(item, dayEnd) > now
                val silent = if (ahead && past.size == rings.size) past.dropLast(1) else past
                silent.forEach { fired += item.key(it) }
                item
            } else {
                val oldKeys = old.ringList.map { old.key(it) }.toSet()
                val carry = old.ringList.filter { r ->
                    r.at <= now && old.key(r) !in book.fired && rings.none { it.at == r.at }
                }
                val next = if (carry.isEmpty()) item else item.copy(rings = (rings + carry).sortedBy { it.at })
                rings.filter { it.at <= now && item.key(it) !in oldKeys }.forEach { fired += item.key(it) }
                next
            }
        }
        val originals = (items + chosen).flatMap { item -> item.ringList.map { item.key(it) } }.toSet()
        val next = DoppReminderBook(pairing, snapshot.revision, snapshot.enabled, items,
            kept.filter {
                when (it.kind) {
                    DoppReminderAction.APP -> true
                    DoppReminderAction.REMIND, DoppReminderAction.REMIND_AT, DoppReminderAction.MEET -> snapshot.enabled && it.makes() in open
                    DoppReminderAction.TRAVEL -> (items + chosen).any { item -> item.id == it.id }
                    DoppReminderAction.SEEN -> records.any { r -> r.id == it.id && !r.seen }
                    DoppReminderAction.DONE, DoppReminderAction.UNDO -> snapshot.enabled
                    else -> false
                }
            },
            fired, records, today,
            if (sameMac) acked.alerted.filter { a -> !snapshot.enabled || records.any { it.id == a } }.toSet() else emptySet(), apps,
            snoozed = if (sameMac) book.snoozed - moved else emptyMap(), chosen = chosen)
        val shown = next.active.map { it.id }.toSet()
        val activeKeys = keys(next, now)
        val result = next.copy(
            fired = if (snapshot.enabled) fired.filterTo(mutableSetOf()) { it in originals || it in activeKeys } else fired,
            armed = if (sameMac) book.armed.intersect(activeKeys) else emptySet(),
            missed = if (sameMac) book.missed.intersect(shown) - moved else emptySet(),
            snoozed = next.snoozed.filterKeys { it in shown },
            asked = if (sameMac) book.asked else emptySet(),
            features = snapshot.features)
        return DoppReminderPlan(result, (book.items + book.chosen).map { it.id }.filter { it !in shown }.toSet() + answered(book, result),
            true, book.armed - activeKeys)
    }

    fun answered(before: DoppReminderBook, after: DoppReminderBook): Set<String> {
        if (before.asked.isEmpty() && before.alerted.isEmpty()) return emptySet()
        val records = after.records.associateBy { it.id }
        return buildSet {
            for (row in before.records) {
                if (row.id in before.asked && row.takesTime && records[row.id]?.takesTime != true) add("ask:" + row.id)
                if (row.id in before.alerted && !row.seen && records[row.id]?.seen != false) add("call:" + row.id)
            }
        }
    }

    fun tasks(book: DoppReminderBook, now: Long, dayEnd: (Long) -> Long = ::dayEnd): List<DoppRingTask> {
        val out = ArrayList<DoppRingTask>()
        for (item in book.active) {
            val open = item.ringList.filter { item.key(it) !in book.fired }
            val (past, future) = open.partition { it.at <= now }
            past.dropLast(1).forEach { out += DoppRingTask(item, item.key(it), it, DoppRingTask.Step.SKIP) }
            past.lastOrNull()?.let { r ->
                val step = if (now <= limit(item, dayEnd)) DoppRingTask.Step.FIRE else DoppRingTask.Step.MISS
                out += DoppRingTask(item, item.key(r), r, step, step == DoppRingTask.Step.FIRE && now - r.at > LATE_MARK)
            }
            future.filter { item.key(it) !in book.armed }.forEach { out += DoppRingTask(item, item.key(it), it, DoppRingTask.Step.ARM) }
            book.snoozed[item.id]?.let { at ->
                val ring = DoppRing(at, DoppRing.SNOOZE)
                val key = snoozeKey(item.id, at)
                if (at > now) { if (key !in book.armed) out += DoppRingTask(item, key, ring, DoppRingTask.Step.ARM) }
                else out += DoppRingTask(item, key, ring, DoppRingTask.Step.FIRE, now - at > LATE_MARK)
            }
        }
        if (out.size + book.armed.size <= MAX_ARMED) return out
        val selected = keys(book, now)
        return out.filter { it.step != DoppRingTask.Step.ARM || it.key in selected }
    }

    fun execute(book: DoppReminderBook, tasks: List<DoppRingTask>, schedule: (String, Long) -> Unit,
        fire: (DoppRingTask) -> Boolean): DoppReminderBook {
        var next = book
        for (task in tasks) {
            val snooze = task.ring.kind == DoppRing.SNOOZE
            when (task.step) {
                DoppRingTask.Step.ARM -> {
                    DoppPhoneFailure.ALARM.attempt { schedule(task.key, task.ring.at) }.getOrThrow()
                    next = next.copy(armed = next.armed + task.key)
                }
                DoppRingTask.Step.FIRE -> if (fire(task)) next = if (snooze) next.copy(snoozed = next.snoozed - task.item.id,
                    armed = next.armed - task.key) else next.copy(fired = next.fired + task.key, armed = next.armed - task.key)
                DoppRingTask.Step.MISS -> next = next.copy(fired = next.fired + task.key, armed = next.armed - task.key,
                    missed = next.missed + task.item.id)
                DoppRingTask.Step.SKIP -> next = next.copy(fired = next.fired + task.key, armed = next.armed - task.key)
            }
        }
        return next
    }

    fun snooze(book: DoppReminderBook, id: String, now: Long): DoppReminderBook? {
        if (book.active.none { it.id == id }) return null
        return book.copy(snoozed = book.snoozed + (id to now + SNOOZE), missed = book.missed - id)
    }

    fun look(book: DoppReminderBook, id: String): DoppReminderBook? =
        if (id in book.missed) book.copy(missed = book.missed - id) else null

    fun travel(book: DoppReminderBook, id: String, minutes: Int, now: Long, actionId: String): DoppReminderBook? {
        if (TRAVEL !in book.features || minutes !in 0..1440) return null
        val item = book.active.firstOrNull { it.id == id && it.leaves } ?: return null
        if (minutes == (item.travel ?: 0)) return book
        return book.copy(queue = book.queue.filterNot { it.kind == DoppReminderAction.TRAVEL && it.id == id } +
            DoppReminderAction(actionId, id, DoppReminderAction.TRAVEL, minutes.toLong(), pickedAt = now))
    }

    fun remindAt(book: DoppReminderBook, entry: String, at: Long, now: Long, actionId: String): DoppReminderBook? {
        val record = book.records.firstOrNull { it.entry == entry && it.takesTime }
        if (REMIND_AT !in book.features || at <= now || record == null) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, entry, DoppReminderAction.REMIND_AT, at),
            chosen = book.chosen + chosen(record, entry, at))
    }

    fun askable(book: DoppReminderBook, now: Long): List<DoppSortedRecord> = if (REMIND_AT !in book.features) emptyList() else
        book.records.filter { it.askTime && it.entry != null && it.id !in book.asked && it.date >= now - ASK_WINDOW }

    fun askAgain(book: DoppReminderBook, entry: String, now: Long, pressed: Boolean): DoppSortedRecord? = book.records.firstOrNull {
        it.entry == entry && if (pressed) it.takesTime else it.askTime && it.date >= now - ASK_WINDOW
    }

    fun choices(now: Long): List<Pair<String, Long>> {
        val base = Calendar.getInstance().apply { timeInMillis = now; set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0) }
        val late = base.get(Calendar.HOUR_OF_DAY) >= 19
        val hour = (base.clone() as Calendar).apply { add(Calendar.HOUR_OF_DAY, 1) }.timeInMillis
        val next = (base.clone() as Calendar).apply {
            if (late) { add(Calendar.DAY_OF_YEAR, 1); set(Calendar.HOUR_OF_DAY, 9) } else set(Calendar.HOUR_OF_DAY, 20)
            set(Calendar.MINUTE, 0)
        }.timeInMillis
        return listOf("1시간 뒤" to hour, (if (late) "내일 아침 9시" else "오늘 저녁 8시") to next)
    }

    fun choose(book: DoppReminderBook, id: String, priority: DoppAppPriority, at: Long, actionId: String): DoppReminderBook? {
        val apps = book.apps ?: return null
        if (!book.enabled) return null
        val app = apps.firstOrNull { it.id == id } ?: return null
        val time = maxOf(at, minOf(app.chosenAt ?: 0, Long.MAX_VALUE - 1) + 1)
        val action = DoppReminderAction(actionId, id, DoppReminderAction.APP, time, priority)
        return book.copy(apps = apps.map { if (it.id == id) it.copy(priority = priority, chosenAt = time) else it },
            queue = book.queue.filterNot { it.kind == DoppReminderAction.APP && it.id == id } + action)
    }

    fun see(book: DoppReminderBook, id: String, actionId: String): DoppReminderBook? {
        if (book.records.none { it.id == id && !it.seen }) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, id, DoppReminderAction.SEEN))
    }

    fun meet(book: DoppReminderBook, id: String, at: Long, now: Long, actionId: String): DoppReminderBook? {
        val record = book.records.firstOrNull { it.id == id && it.meetAt != null }
        if (at <= now || record == null) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, id, DoppReminderAction.MEET, at),
            chosen = book.chosen + chosen(record, actionId, at))
    }

    fun act(book: DoppReminderBook, id: String, kind: String, actionId: String): DoppReminderBook? {
        if (kind == DoppReminderAction.REMIND) {
            val record = book.records.firstOrNull { it.entry == id && it.ask } ?: return null
            val local = record.due?.let { book.chosen + chosen(record, id, it) } ?: book.chosen
            return book.copy(queue = book.queue + DoppReminderAction(actionId, id, kind), chosen = local)
        }
        if (kind != DoppReminderAction.DONE && kind != DoppReminderAction.UNDO) return null
        if (book.active.none { it.id == id }) return null
        return book.copy(queue = book.queue + DoppReminderAction(actionId, id, kind))
    }

    fun dayStart(at: Long, offset: Int = 0): Long = Calendar.getInstance().run {
        timeInMillis = at
        add(Calendar.DAY_OF_YEAR, offset)
        set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        timeInMillis
    }

    fun dayEnd(at: Long) = dayStart(at, 1)

    fun today(at: Long, now: Long): Boolean = dayEnd(at) == dayEnd(now)

    fun stamp(at: Long, now: Long, korean: Boolean, twentyFour: Boolean = false): String =
        if (today(at, now)) clock(at, korean, twentyFour) else date(at, korean)

    fun date(at: Long, korean: Boolean): String =
        SimpleDateFormat(if (korean) "M월 d일 (E)" else "EEE, MMM d", if (korean) Locale.KOREA else Locale.US).format(Date(at))

    private fun clockPattern(korean: Boolean, twentyFour: Boolean) = if (twentyFour) "HH:mm" else if (korean) "a h:mm" else "h:mm a"

    fun clock(at: Long, korean: Boolean, twentyFour: Boolean = false): String =
        SimpleDateFormat(clockPattern(korean, twentyFour), if (korean) Locale.KOREA else Locale.US).format(Date(at))

    fun travelWords(minutes: Int): String {
        val hours = minutes / 60
        val rest = minutes % 60
        return when {
            hours == 0 -> UiText.format("{0}분", minutes)
            rest == 0 -> UiText.format("{0}시간", hours)
            else -> UiText.format("{0}시간 {1}분", hours, rest)
        }
    }

    fun ringText(item: DoppReminderItem, ring: DoppRing, late: Boolean, korean: Boolean, twentyFour: Boolean = false): Pair<String, String?> {
        val way = item.travel?.let { UiText.format("가는 데 {0}", travelWords(it)) }
        val second = listOfNotNull(clock(item.due, korean, twentyFour), way).joinToString(", ")
        return when {
            ring.kind == DoppRing.LEAVE -> UiText.text("지금 출발할 시간이에요") to second
            ring.kind == DoppRing.LEAVE_SOON && late ->
                UiText.format("{0}에 출발하면 제시간에 도착해요", clock(ring.at + LEAVE_WARNING, korean, twentyFour)) to second
            ring.kind == DoppRing.LEAVE_SOON -> UiText.text("10분 뒤에 출발하면 제시간에 도착해요") to second
            late -> UiText.format("{0} 미리 알림이에요", clock(ring.at, korean, twentyFour)) to words(item, korean, twentyFour)
            else -> words(item, korean, twentyFour) to null
        }
    }

    fun words(item: DoppReminderItem, korean: Boolean, twentyFour: Boolean = false): String {
        val day = date(item.due, korean)
        val due = if (item.hasTime) day + (if (korean) " " else ", ") + clock(item.due, korean, twentyFour) else day
        return if (item.sender.isBlank()) due else "$due, ${item.sender}"
    }
}

internal object DoppReminders {
    const val CAPABILITY = "doppRemindersV1"
    const val ACTION = "doppReminders"
    private const val PREFERENCES = "dopp_reminders"
    private const val KEY = "book"
    private const val NOTICE = 5110
    const val ACTION_FIRE = "local.androidrelay.action.DOPP_REMINDER_FIRE"
    const val ACTION_DONE = "local.androidrelay.action.DOPP_REMINDER_DONE"
    const val ACTION_SNOOZE = "local.androidrelay.action.DOPP_REMINDER_SNOOZE"
    const val ACTION_DND = "local.androidrelay.action.DOPP_REMINDER_DND"
    const val ACTION_ASK_AT = "local.androidrelay.action.DOPP_REMINDER_ASK_AT"
    const val ACTION_ASK_AGAIN = "local.androidrelay.action.DOPP_REMINDER_ASK_AGAIN"
    const val ACTION_OPEN = "local.androidrelay.action.DOPP_REMINDERS"
    const val ACTION_OPEN_SORTED = "local.androidrelay.action.DOPP_SORTED"
    @Volatile var openSorted = false
    const val EXTRA_ID = "id"
    const val EXTRA_AT = "at"
    const val EXTRA_RECORD = "record"
    const val EXTRA_TRAVEL = "travel"
    const val EXTRA_PICK = "pick"
    @Volatile var openRequested = false
    @Volatile var openTravel: String? = null
    @Volatile var openPick: String? = null
    private val listeners = mutableListOf<() -> Unit>()
    private val main by lazy { Handler(Looper.getMainLooper()) }

    private var committed: DoppReminderBook? = null

    @Synchronized fun book(context: Context): DoppReminderBook = committed ?: (DoppPhoneFailure.LOAD.attempt {
        context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(KEY, null)
            ?.let { DoppReminderBook.parse(JSONObject(it)) }
    }.getOrNull() ?: DoppReminderBook()).also { committed = it }

    @Synchronized private fun save(context: Context, book: DoppReminderBook): Boolean {
        val saved = DoppPhoneFailure.STORE.attempt {
            context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().putString(KEY, book.json().toString()).commit()
        }.getOrThrow()
        if (saved) committed = book else DoppPhoneFailure.STORE.record()
        return saved
    }

    fun receive(context: Context, pairing: String, payload: JSONObject): JSONObject {
        val app = context.applicationContext
        val sent = DoppReminderSnapshot.parse(payload)
        val plan = synchronized(this) {
            val snapshot = DoppReminderRules.whole(book(app), pairing, sent)
                ?: return JSONObject().put("revision", book(app).revision).put("actions", JSONArray()).put("full", true)
            val plan = DoppReminderRules.apply(book(app), pairing, snapshot)
            check(save(app, plan.book)) { "unavailable" }
            plan
        }
        plan.cancelKeys.forEach { cancelAlarm(app, it) }
        plan.cancel.forEach { cancelNotice(app, it) }
        if (plan.applied) restore(app)
        changed()
        val reply = if (sent.base != null && sent.apps == null) plan.book.reply() else plan.book.reply(sent.apps) { source ->
            val profile = source.lookupProfile
            NotificationPostingApp.resolve(app, source.pkg, profile) {
                RelayNotificationListenerService.iconOrigin(source.pkg, profile)?.application
            }
        }
        reply.optJSONObject("appParts")?.let { Log.i("DoppKinds", doppKindCounts(it)) }
        return reply.put("canAlert", DoppAlert.blocked(app) == null).put("partial", true)
    }

    fun forget(context: Context, pairing: String) {
        val app = context.applicationContext
        val gone = synchronized(this) {
            val book = book(app)
            if (book.pairing != pairing) return
            check(save(app, DoppReminderBook())) { "unavailable" }
            book
        }
        gone.armed.forEach { cancelAlarm(app, it) }
        DoppReminderRules.notices(gone).forEach { cancelNotice(app, it) }
        changed()
    }

    @Synchronized fun appChanged(pkg: String?) {
        if (committed?.apps?.any { pkg == null || it.pkg == pkg } == true) {
            main.post { local.androidrelay.companion.maccontrol.MacControlClient.doppRemindersNudge() }
        }
    }

    private fun change(context: Context, cancelID: String? = null, update: (DoppReminderBook, String) -> DoppReminderBook?): DoppPhoneFailure? {
        val app = context.applicationContext
        val lost: Set<String>
        val withdrawn: Set<String>
        synchronized(this) {
            val before = book(app)
            val next = update(before, UUID.randomUUID().toString()) ?: return DoppPhoneFailure.ACTION.record()
            withdrawn = if (before.apps != next.apps) DoppReminderRules.answered(before, next) else emptySet()
            lost = next.armed - DoppReminderRules.keys(next)
            if (!save(app, next.copy(armed = next.armed - lost))) return DoppPhoneFailure.STORE
        }
        lost.forEach { cancelAlarm(app, it) }
        withdrawn.forEach { cancelNotice(app, it) }
        if (cancelID != null) cancelNotice(app, cancelID)
        arm(app)
        changed()
        main.post { local.androidrelay.companion.maccontrol.MacControlClient.doppRemindersNudge() }
        return null
    }

    fun act(context: Context, id: String, kind: String) =
        change(context, id) { book, action -> DoppReminderRules.act(book, id, kind, action) }

    fun see(context: Context, id: String) = change(context, "call:$id") { book, action -> DoppReminderRules.see(book, id, action) }

    fun meet(context: Context, id: String, at: Long) =
        change(context, "call:$id") { book, action -> DoppReminderRules.meet(book, id, at, System.currentTimeMillis(), action) }

    fun choose(context: Context, id: String, priority: DoppAppPriority) =
        change(context) { book, action -> DoppReminderRules.choose(book, id, priority, System.currentTimeMillis(), action) }

    fun travel(context: Context, id: String, minutes: Int): DoppPhoneFailure? {
        val failure = change(context) { book, action -> DoppReminderRules.travel(book, id, minutes, System.currentTimeMillis(), action) }
        if (failure == null) DoppAlert.rememberTravel(context, minutes)
        return failure
    }

    fun remindAt(context: Context, entry: String, at: Long): DoppPhoneFailure? {
        val failure = change(context) { book, action -> DoppReminderRules.remindAt(book, entry, at, System.currentTimeMillis(), action) }
        if (failure == null) book(context).records.filter { it.entry == entry }.forEach { cancelNotice(context.applicationContext, "ask:" + it.id) }
        return failure
    }

    fun askAgain(context: Context, entry: String, pressed: Boolean) {
        val app = context.applicationContext
        DoppReminderRules.askAgain(book(app), entry, System.currentTimeMillis(), pressed)?.let { notifyAsk(app, it, again = true) }
    }

    fun snooze(context: Context, id: String): DoppPhoneFailure? {
        val app = context.applicationContext
        synchronized(this) {
            val next = DoppReminderRules.snooze(book(app), id, System.currentTimeMillis()) ?: return DoppPhoneFailure.ACTION.record()
            if (!save(app, next)) return DoppPhoneFailure.STORE
        }
        cancelNotice(app, id)
        restore(app)
        changed()
        return null
    }

    fun look(context: Context, id: String) {
        val app = context.applicationContext
        synchronized(this) { if (!save(app, DoppReminderRules.look(book(app), id) ?: return)) return }
        changed()
    }

    fun restore(context: Context) {
        val app = context.applicationContext
        arm(app)
        alert(app)
        ask(app)
    }

    @Synchronized fun invalidateAlarms(app: Context, updated: Boolean) {
        val book = book(app)
        if (updated) book.items.forEach { cancelLegacy(app, it.id) }
        committed = book.copy(armed = emptySet())
    }

    fun rearm(context: Context, updated: Boolean) {
        val app = context.applicationContext
        invalidateAlarms(app, updated)
        DoppAlert.ensure(app)
        restore(app)
    }

    fun timeZoneChanged(context: Context) {
        rearm(context, updated = false)
        changed()
        main.post { local.androidrelay.companion.maccontrol.MacControlClient.doppRemindersNudge() }
    }

    @Synchronized private fun alert(context: Context) {
        val book = book(context)
        val posted = DoppSortedGroups.calls(book.records, book.alerted, System.currentTimeMillis())
            .filter { notifyCall(context, it) }.map { it.id }
        if (posted.isNotEmpty()) save(context, book.copy(alerted = book.alerted + posted))
    }

    @Synchronized private fun ask(context: Context) {
        val book = book(context)
        val posted = DoppReminderRules.askable(book, System.currentTimeMillis()).filter { notifyAsk(context, it) }.map { it.id }
        if (posted.isNotEmpty()) save(context, book.copy(asked = (book.asked + posted).toList().takeLast(2 * DoppReminderSnapshot.MAXIMUM_SORTED).toSet()))
    }

    private fun notifyCall(context: Context, record: DoppSortedRecord): Boolean {
        val (manager, channel) = DoppAlert.channel(context, ring = true) ?: return false
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
            .setContentTitle(if (record.calling) UiText.text("나를 찾는 메시지") else record.call)
            .setContentText(record.callText ?: record.line)
            .setStyle(Notification.BigTextStyle().bigText(record.callText ?: record.line))
            .setCategory(if (channel.startsWith("dopp-dnd")) Notification.CATEGORY_ALARM else Notification.CATEGORY_MESSAGE)
            .setAutoCancel(true)
        dress(context, builder, record.pkg, record.appID, DoppLevel.HIGH)
        builder.setContentIntent(AppEntry.open(context, NOTICE + 1, ACTION_OPEN_SORTED))
        return post(manager, "call:" + record.id, builder)
    }

    private fun notifyAsk(context: Context, record: DoppSortedRecord, again: Boolean = false): Boolean {
        val entry = record.entry ?: return false
        val (manager, channel) = DoppAlert.channel(context, ring = false) ?: return false
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
            .setContentTitle(record.line)
            .setContentText(UiText.text("언제 알릴까요?"))
            .setCategory(Notification.CATEGORY_REMINDER)
            .setAutoCancel(true)
        if (again) builder.setGroup("dopp-ask").setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
        dress(context, builder, record.pkg, record.appID, DoppLevel.NORMAL)
        val now = System.currentTimeMillis()
        val choices = DoppReminderRules.choices(now)
        val last = choices.last().second
        builder.setTimeoutAfter(last - now + 1_000).setDeleteIntent(PendingIntent.getBroadcast(context, 0,
            Intent(ACTION_ASK_AGAIN, Uri.parse("dopp-ask:$entry")).setClass(context, DoppReminderReceiver::class.java)
                .putExtra(EXTRA_ID, entry).putExtra(EXTRA_AT, last), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        choices.forEachIndexed { i, (label, at) ->
            val intent = Intent(ACTION_ASK_AT, Uri.parse("dopp-ask:$entry/$i")).setClass(context, DoppReminderReceiver::class.java)
                .putExtra(EXTRA_ID, entry).putExtra(EXTRA_AT, at)
            builder.addAction(Notification.Action.Builder(null, UiText.text(label),
                PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)).build())
        }
        val pick = AppEntry.open(context, NOTICE + 2, ACTION_OPEN, Uri.parse("dopp-pick:$entry"), EXTRA_PICK to entry)
        builder.setContentIntent(pick)
        builder.addAction(Notification.Action.Builder(null, UiText.text("시간 직접 고르기"), pick).build())
        return post(manager, "ask:" + record.id, builder)
    }

    @Synchronized private fun arm(context: Context) {
        val book = book(context)
        val now = System.currentTimeMillis()
        val tasks = DoppReminderRules.tasks(book, now)
        if (tasks.isEmpty()) return
        val alarm = context.getSystemService(AlarmManager::class.java)
        if (alarm == null) {
            DoppPhoneFailure.ALARM.record()
            return
        }
        val next = DoppReminderRules.execute(book, tasks, schedule = { key, time ->
            val intent = fireIntent(context, key)
            if (exactAllowed(context)) alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, intent)
            else alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, intent)
        }, fire = { notify(context, it, now) })
        if (next != book) save(context, next)
        if (next.missed != book.missed) changed()
    }

    fun exactAllowed(context: Context): Boolean =
        Build.VERSION.SDK_INT < 31 || context.getSystemService(AlarmManager::class.java)?.canScheduleExactAlarms() == true

    private fun cancelAlarm(context: Context, key: String) {
        DoppPhoneFailure.CANCEL.attempt { context.getSystemService(AlarmManager::class.java)?.cancel(fireIntent(context, key)) }.getOrThrow()
    }

    private fun cancelNotice(context: Context, tag: String) {
        DoppPhoneFailure.CANCEL.attempt { context.getSystemService(NotificationManager::class.java)?.cancel(tag, NOTICE) }.getOrThrow()
    }

    private fun cancelLegacy(context: Context, id: String) {
        val legacy = PendingIntent.getBroadcast(context, 0,
            Intent(ACTION_FIRE, Uri.parse("dopp-reminder:$id")).setClass(context, DoppReminderReceiver::class.java).putExtra(EXTRA_ID, id),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE) ?: return
        context.getSystemService(AlarmManager::class.java)?.cancel(legacy)
        legacy.cancel()
    }

    private fun fireIntent(context: Context, key: String): PendingIntent = PendingIntent.getBroadcast(context, 0,
        Intent(ACTION_FIRE, Uri.parse("dopp-ring:$key")).setClass(context, DoppReminderReceiver::class.java).putExtra(EXTRA_ID, key),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun post(manager: NotificationManager, tag: String, builder: Notification.Builder): Boolean = try {
        manager.notify(tag, NOTICE, builder.build())
        true
    } catch (error: RuntimeException) {
        if (error !is java.util.concurrent.CancellationException) DoppPhoneFailure.NOTIFY.record()
        false
    }

    private fun broadcast(context: Context, action: String, id: String, scheme: String): PendingIntent = PendingIntent.getBroadcast(context, 0,
        Intent(action, Uri.parse("$scheme:$id")).setClass(context, DoppReminderReceiver::class.java).putExtra(EXTRA_ID, id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun notify(context: Context, task: DoppRingTask, now: Long): Boolean {
        val item = task.item
        val (manager, channel) = DoppAlert.channel(context, ring = true) ?: return false
        val korean = UiText.language == "ko"
        val twentyFour = android.text.format.DateFormat.is24HourFormat(context)
        val words = DoppReminderRules.words(item, korean, twentyFour)
        val (line, more) = DoppReminderRules.ringText(item, task.ring, task.late, korean, twentyFour)
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
            .setContentTitle(item.title)
            .setContentText(line)
            .setStyle(Notification.BigTextStyle().bigText(listOfNotNull(line, more ?: words.takeIf { it != line }).joinToString("\n")))
            .setCategory(if (channel.startsWith("dopp-dnd")) Notification.CATEGORY_ALARM else Notification.CATEGORY_REMINDER)
            .setAutoCancel(true)
            .addAction(Notification.Action.Builder(null, UiText.text("완료로 표시"), broadcast(context, ACTION_DONE, item.id, "dopp-reminder-done")).build())
            .addAction(Notification.Action.Builder(null, UiText.text("10분 뒤 다시 알림"), broadcast(context, ACTION_SNOOZE, item.id, "dopp-reminder-snooze")).build())
        val choice = DoppAlert.choice(context)
        val book = book(context)
        if (DoppAlertRules.asks(choice, ring = true, filter = DoppAlert.filter(context))) {
            builder.addAction(Notification.Action.Builder(null, UiText.text("방해 금지 중에도 진동"),
                broadcast(context, ACTION_DND, item.id, "dopp-reminder-dnd")).build())
        } else if (DoppReminderRules.TRAVEL in book.features && item.leaves && item.travel == null && item.due > now &&
            task.ring.kind != DoppRing.LEAVE && task.ring.kind != DoppRing.LEAVE_SOON) {
            builder.addAction(Notification.Action.Builder(null, UiText.text("출발 알림"),
                AppEntry.open(context, NOTICE + 3, ACTION_OPEN, Uri.parse("dopp-travel:${item.id}"), EXTRA_TRAVEL to item.id)).build())
        }
        val record = book.records.firstOrNull { it.entry == item.id }
        dress(context, builder, item.pkg ?: record?.pkg, item.appID, DoppLevel.of(item, record, now))
        builder.setContentIntent(AppEntry.open(context, NOTICE, ACTION_OPEN))
        return post(manager, item.id, builder)
    }

    fun vibrateInDnd(context: Context, id: String?) {
        DoppAlert.answer(context, "vibrate")
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val shown = manager.activeNotifications.firstOrNull { it.tag == id && it.id == NOTICE }?.notification ?: return
        val pressed = UiText.text("방해 금지 중에도 진동")
        val words = listOfNotNull(shown.extras.getCharSequence(Notification.EXTRA_BIG_TEXT), UiText.text("이제 방해 금지 중에도 진동해요"))
        post(manager, id ?: return, Notification.Builder.recoverBuilder(context, shown)
            .setOnlyAlertOnce(true)
            .setStyle(Notification.BigTextStyle().bigText(words.joinToString("\n")))
            .setActions(*shown.actions.orEmpty().filter { it.title?.toString() != pressed }.toTypedArray()))
    }

    private fun dress(context: Context, builder: Notification.Builder, pkg: String?, appID: String?, level: Int) {
        val dark = (context.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        builder.setColor(DoppLook.bar(context, level, dark) ?: ProductAccent.current(context).link(dark))
        DoppLook.icon(context, pkg, appID)?.let { builder.setLargeIcon(DoppLook.bitmap(it, context)) }
    }

    fun takeIntent(intent: Intent?) {
        if (intent?.action != ACTION_OPEN && intent?.action != ACTION_OPEN_SORTED) return
        openSorted = intent.action == ACTION_OPEN_SORTED
        openTravel = intent.getStringExtra(EXTRA_TRAVEL)
        openPick = intent.getStringExtra(EXTRA_PICK)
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
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED -> DoppReminders.rearm(context, updated = false)
            Intent.ACTION_BOOT_COMPLETED -> DoppReminders.rearm(context, updated = false)
            Intent.ACTION_TIMEZONE_CHANGED -> DoppReminders.timeZoneChanged(context)
            Intent.ACTION_MY_PACKAGE_REPLACED -> DoppReminders.rearm(context, updated = true)
            DoppReminders.ACTION_FIRE -> DoppReminders.restore(context)
            DoppReminders.ACTION_DONE -> intent.getStringExtra(DoppReminders.EXTRA_ID)?.let {
                DoppReminders.act(context, it, DoppReminderAction.DONE)
            }
            DoppReminders.ACTION_SNOOZE -> intent.getStringExtra(DoppReminders.EXTRA_ID)?.let { DoppReminders.snooze(context, it) }
            DoppReminders.ACTION_DND -> DoppReminders.vibrateInDnd(context, intent.getStringExtra(DoppReminders.EXTRA_ID))
            DoppReminders.ACTION_ASK_AT -> {
                val entry = intent.getStringExtra(DoppReminders.EXTRA_ID) ?: return
                val at = if (intent.dataString == "dopp-ask:$entry/0")
                    DoppReminderRules.choices(System.currentTimeMillis()).first().second else intent.getLongExtra(DoppReminders.EXTRA_AT, 0L)
                if (at > System.currentTimeMillis()) {
                    DoppReminders.remindAt(context, entry, at)?.let {
                        android.widget.Toast.makeText(context, UiText.text("처리하지 못했어요. 다시 시도해 주세요.") + " (" + it.code + ")", android.widget.Toast.LENGTH_SHORT).show()
                    }
                } else {
                    android.widget.Toast.makeText(context, UiText.text("이미 지난 시각이에요. 다시 골라 주세요."), android.widget.Toast.LENGTH_SHORT).show()
                    DoppReminders.askAgain(context, entry, pressed = true)
                }
            }
            DoppReminders.ACTION_ASK_AGAIN -> intent.getStringExtra(DoppReminders.EXTRA_ID)?.let {
                if (System.currentTimeMillis() >= intent.getLongExtra(DoppReminders.EXTRA_AT, 0L))
                    DoppReminders.askAgain(context, it, pressed = false)
            }
        }
    }
}
