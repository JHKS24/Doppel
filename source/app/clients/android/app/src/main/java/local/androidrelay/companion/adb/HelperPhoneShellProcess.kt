package local.androidrelay.companion.adb

import android.os.Process
import android.system.Os
import android.system.OsConstants
import local.androidrelay.companion.helper.HelperPhoneShellOutputAccumulator
import local.androidrelay.companion.helper.HelperPhoneShellProcessIdentity
import local.androidrelay.companion.helper.HelperPhoneShellProtocol
import local.androidrelay.companion.helper.HelperExecutionIdentity
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal data class HelperPhoneProcStat(
    val pid: Long, val ppid: Long, val pgid: Long, val sid: Long, val startedAt: String
)

internal data class HelperPhoneShellCleanupReceipt(val cleanupConfirmed: Boolean, val signalled: Boolean)

internal class HelperPhoneShellGroupCleaner(
    private val bootID: () -> String?,
    private val stat: (Long) -> HelperPhoneProcStat?,
    private val exists: (Long) -> Boolean,
    private val groupGone: () -> Boolean,
    private val signalGroup: (Long?, Int) -> Boolean,
    private val signalVerifiedGroup: (Int) -> Boolean,
    private val await: (Long) -> Unit
) {
    private data class ParentEvidence(val expectedParent: Long?)

    fun cleanup(child: HelperPhoneShellProcessIdentity, watcher: HelperExecutionIdentity,
                armedWhileLeaderExact: Boolean = false): HelperPhoneShellCleanupReceipt {
        val currentBoot = bootID() ?: return HelperPhoneShellCleanupReceipt(false, false)
        if (child.bootID != watcher.bootID) return HelperPhoneShellCleanupReceipt(false, false)
        if (child.bootID != currentBoot) return HelperPhoneShellCleanupReceipt(true, false)
        if (groupGone()) return HelperPhoneShellCleanupReceipt(true, false)

        fun parentEvidence(): ParentEvidence? {
            val watcherPID = watcher.pid ?: return null
            val currentWatcher = stat(watcherPID)
            val watcherExact = currentWatcher?.let {
                it.pid == watcherPID && it.pgid == watcher.pgid && it.sid == watcher.sid &&
                    it.startedAt == watcher.processStartedAt
            } == true
            val watcherGone = when {
                watcherExact -> false
                currentWatcher != null -> true
                exists(watcherPID) -> return null
                else -> true
            }
            val currentChild = stat(child.pid) ?: return null
            val expectedParent = if (watcherExact) watcherPID else null
            if (!HelperPhoneShellProcess.matchesLeader(child, currentChild, expectedParent)) return null
            if (watcherGone && currentChild.ppid == watcherPID) return null
            return ParentEvidence(expectedParent)
        }

        var evidence = parentEvidence()
        var signalled = evidence?.let { signalGroup(it.expectedParent, OsConstants.SIGTERM) } == true
        if (!signalled && !groupGone()) {
            evidence = parentEvidence()
            signalled = evidence?.let { signalGroup(it.expectedParent, OsConstants.SIGTERM) } == true
        }
        if (!signalled && armedWhileLeaderExact && !groupGone()) {
            signalled = signalVerifiedGroup(OsConstants.SIGTERM)
        }
        if (signalled) {
            await(HelperPhoneShellProtocol.TERM_GRACE_MS)
            if (!groupGone()) signalVerifiedGroup(OsConstants.SIGKILL)
            await(250)
        }
        return HelperPhoneShellCleanupReceipt(groupGone(), signalled)
    }
}

internal object HelperPhoneShellProcess {
    private const val PR_SET_CHILD_SUBREAPER = 36
    fun parseStat(text: String): HelperPhoneProcStat {
        require(text.length in 8..4096) { "proc_stat_size" }
        val open = text.indexOf('('); val close = text.lastIndexOf(')')
        require(open > 0 && close > open) { "proc_stat" }
        val pid = text.substring(0, open).trim().toLong()
        val fields = text.substring(close + 1).trim().split(Regex("\\s+"))
        require(fields.size >= 20) { "proc_stat" }
        return HelperPhoneProcStat(pid, fields[1].toLong(), fields[2].toLong(), fields[3].toLong(), fields[19])
            .also { require(it.pid > 0 && it.ppid >= 0 && it.pgid >= 0 && it.sid >= 0 && it.startedAt.toLong() >= 0) }
    }

    fun bootID(): String = File("/proc/sys/kernel/random/boot_id").readText().trim()
        .also { require(it.matches(Regex("[0-9a-fA-F-]{36}"))) { "boot_id" } }
    fun stat(pid: Long): HelperPhoneProcStat? = if (pid <= 0) null else runCatching {
        parseStat(File("/proc/$pid/stat").readText())
    }.getOrNull()
    fun current(): HelperPhoneShellProcessIdentity {
        val stat = checkNotNull(stat(Process.myPid().toLong())) { "proc_self" }
        return HelperPhoneShellProcessIdentity(bootID(), stat.pid, stat.ppid, stat.pgid, stat.sid, stat.startedAt)
    }

    fun isolateSession() {
        try { Os.setsid() }
        catch (error: android.system.ErrnoException) {
            check(error.errno == OsConstants.EPERM && retainedShellOwnSession(File("/proc/self/stat").readText(), Process.myPid())) {
                "process_owner_only"
            }
        }
    }

    fun enableSubreaper() {
        check(Os.prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) == 0) { "subreaper" }
    }

    fun matchesLeader(identity: HelperPhoneShellProcessIdentity, current: HelperPhoneProcStat, expectedParent: Long?): Boolean =
        current.pid == identity.pid && current.pgid == identity.pgid && current.sid == identity.sid &&
            current.startedAt == identity.processStartedAt && current.ppid > 0 && (expectedParent == null || current.ppid == expectedParent)

    fun exactLeader(identity: HelperPhoneShellProcessIdentity, expectedParent: Long?): Boolean {
        if (identity.bootID != runCatching(::bootID).getOrNull() || identity.pid != identity.pgid || identity.pid != identity.sid) return false
        val current = stat(identity.pid) ?: return false
        return matchesLeader(identity, current, expectedParent)
    }

    internal fun sameBoot(identityBootID: String, currentBootID: String?): Boolean? =
        currentBootID?.let { it == identityBootID }

    private fun groupMembers(identity: HelperPhoneShellProcessIdentity): List<HelperPhoneProcStat>? {
        when (sameBoot(identity.bootID, runCatching(::bootID).getOrNull())) {
            null -> return null
            false -> return emptyList()
            true -> Unit
        }
        val start = identity.processStartedAt.toLongOrNull() ?: return null
        val directories = File("/proc").listFiles() ?: return null
        val result = mutableListOf<HelperPhoneProcStat>()
        for (directory in directories.filter { it.name.isNotEmpty() && it.name.all(Char::isDigit) }) {
            val parsed = stat(directory.name.toLong())
            if (parsed == null) { if (directory.exists()) return null; continue }
            if (parsed.pgid == identity.pgid && parsed.sid == identity.sid &&
                parsed.startedAt.toLongOrNull()?.let { value -> value >= start } == true) result += parsed
        }
        return result
    }

    fun signalGroup(identity: HelperPhoneShellProcessIdentity, expectedParent: Long?, signal: Int): Boolean {
        if (!exactLeader(identity, expectedParent)) return false
        return runCatching { Os.kill(-identity.pgid.toInt(), signal); true }.getOrDefault(false)
    }

    fun signalVerifiedGroup(identity: HelperPhoneShellProcessIdentity, signal: Int): Boolean {
        val members = groupMembers(identity) ?: return false
        if (members.isEmpty()) return false
        if (members.any { it.pid == identity.pid && it.startedAt != identity.processStartedAt }) return false
        return runCatching { Os.kill(-identity.pgid.toInt(), signal); true }.getOrDefault(false)
    }

    fun groupGone(identity: HelperPhoneShellProcessIdentity): Boolean =
        when (sameBoot(identity.bootID, runCatching(::bootID).getOrNull())) {
            null -> false
            false -> true
            true -> try {
                Os.kill(-identity.pgid.toInt(), 0)
                false
            } catch (error: android.system.ErrnoException) {
                error.errno == OsConstants.ESRCH
            }
        }

    internal fun descendants(root: HelperPhoneShellProcessIdentity,
                             processes: Collection<HelperPhoneProcStat>): List<HelperPhoneProcStat>? {
        val rootStat = processes.firstOrNull { it.pid == root.pid } ?: return null
        if (!matchesLeader(root, rootStat, null)) return null
        val owned = mutableSetOf(root.pid)
        var changed = true
        while (changed) {
            changed = false
            for (process in processes) {
                if (process.pid !in owned && process.ppid in owned) {
                    owned += process.pid
                    changed = true
                }
            }
        }
        return processes.filter { it.pid != root.pid && it.pid in owned }
    }

    fun cleanupDescendants(root: HelperPhoneShellProcessIdentity): HelperPhoneShellCleanupReceipt {
        if (root.bootID != runCatching(::bootID).getOrNull()) return HelperPhoneShellCleanupReceipt(false, false)
        fun childPIDs(pid: Long): List<Long>? {
            val process = File("/proc/$pid")
            val text = runCatching { File(process, "task/$pid/children").readText() }.getOrNull()
                ?: return if (process.exists()) null else emptyList()
            if (text.length > 256 * 1024) return null
            if (text.isBlank()) return emptyList()
            return runCatching {
                text.trim().split(Regex("\\s+")).map { value ->
                    value.toLong().also { require(it > 0) { "child_pid" } }
                }.distinct()
            }.getOrNull()
        }
        fun snapshot(): List<HelperPhoneProcStat>? {
            val rootStat = stat(root.pid) ?: return null
            if (!matchesLeader(root, rootStat, null)) return null
            val result = mutableListOf<HelperPhoneProcStat>()
            val pending = java.util.ArrayDeque<HelperPhoneProcStat>()
            val seen = mutableSetOf(root.pid)
            pending.add(rootStat)
            while (pending.isNotEmpty()) {
                val parent = pending.removeFirst()
                for (pid in childPIDs(parent.pid) ?: return null) {
                    if (!seen.add(pid)) continue
                    val child = stat(pid)
                    if (child == null) {
                        if (File("/proc/$pid").exists()) return null
                        continue
                    }
                    if (child.ppid != parent.pid) continue
                    result += child
                    pending.add(child)
                }
            }
            return result
        }
        fun signalExact(process: HelperPhoneProcStat, signal: Int): Boolean {
            val current = stat(process.pid) ?: return false
            if (current.startedAt != process.startedAt) return false
            return runCatching { Os.kill(process.pid.toInt(), signal); true }.getOrDefault(false)
        }

        val first = snapshot() ?: return HelperPhoneShellCleanupReceipt(false, false)
        var signalled = first.fold(false) { any, process -> signalExact(process, OsConstants.SIGTERM) || any }
        if (first.isNotEmpty()) CountDownLatch(1).await(HelperPhoneShellProtocol.TERM_GRACE_MS, TimeUnit.MILLISECONDS)
        repeat(20) {
            val remaining = snapshot() ?: return HelperPhoneShellCleanupReceipt(false, signalled)
            if (remaining.isEmpty()) return HelperPhoneShellCleanupReceipt(true, signalled)
            signalled = remaining.fold(signalled) { any, process -> signalExact(process, OsConstants.SIGKILL) || any }
            CountDownLatch(1).await(100, TimeUnit.MILLISECONDS)
        }
        return HelperPhoneShellCleanupReceipt(snapshot()?.isEmpty() == true, signalled)
    }

    fun cleanupGroup(child: HelperPhoneShellProcessIdentity, watcher: HelperExecutionIdentity,
                     armedWhileLeaderExact: Boolean = false): HelperPhoneShellCleanupReceipt =
        HelperPhoneShellGroupCleaner(
            bootID = { runCatching(::bootID).getOrNull() },
            stat = ::stat,
            exists = { File("/proc/$it").exists() },
            groupGone = { groupGone(child) },
            signalGroup = { parent, signal -> signalGroup(child, parent, signal) },
            signalVerifiedGroup = { signal -> signalVerifiedGroup(child, signal) },
            await = { millis -> CountDownLatch(1).await(millis, TimeUnit.MILLISECONDS) }
        ).cleanup(child, watcher, armedWhileLeaderExact)

    fun instrument(canonical: String, nonce: String): String {
        HelperPhoneShellProtocol.requireNonce(nonce)
        require(canonical.isNotEmpty() && canonical.toByteArray(Charsets.UTF_8).size <= 48 * 1024)
        return canonical + "\nprintf '\\036DOPPEL_" + nonce + ":%s:%s\\037' \"\$?\" \"\${PIPESTATUS[*]}\""
    }

    private fun markerPrefix(nonce: String) = ("\u001eDOPPEL_" + nonce + ":").toByteArray(Charsets.US_ASCII)

    class CommandOutput(private val nonce: String) {
        val content = HelperPhoneShellOutputAccumulator()
        private val prefix = markerPrefix(nonce)
        private var pending = byteArrayOf()

        fun append(stdout: Boolean, bytes: ByteArray): Boolean {
            if (!stdout) return content.append(false, bytes)
            val start = bytes.lastIndexOf(prefix[0])
            if (start < 0 && pending.isEmpty()) return content.append(true, bytes)
            val overflow = start >= 0 && flushPending()
            val candidate = if (start >= 0) bytes.copyOfRange(start, bytes.size) else pending + bytes
            if (candidate.size > prefix.size + "255:255 255 255 255\u001f".length ||
                (0 until minOf(candidate.size, prefix.size)).any { candidate[it] != prefix[it] }) {
                val flushed = flushPending()
                return content.append(true, bytes) || flushed || overflow
            }
            pending = candidate
            return (start > 0 && content.append(true, bytes.copyOf(start))) || overflow
        }

        private fun flushPending(): Boolean {
            if (pending.isEmpty()) return false
            val overflow = content.append(true, pending)
            pending = byteArrayOf()
            return overflow
        }

        fun finish(stages: Int): Telemetry? {
            val result = telemetry(pending, nonce, stages)
            if (result == null) flushPending()
            return result
        }
    }

    data class Telemetry(val stdout: ByteArray, val exitCode: Long, val stageExitCodes: List<Long?>)
    fun telemetry(stdout: ByteArray, nonce: String, stages: Int): Telemetry? {
        HelperPhoneShellProtocol.requireNonce(nonce); require(stages in 1..4)
        val prefix = markerPrefix(nonce)
        val position = stdout.lastIndexOf(prefix[0])
        if (position < 0 || position + prefix.size >= stdout.size || stdout.lastOrNull() != 0x1f.toByte() ||
            prefix.indices.any { stdout[position + it] != prefix[it] }) return null
        val body = runCatching { String(stdout, position + prefix.size, stdout.size - position - prefix.size - 1, Charsets.US_ASCII) }.getOrNull() ?: return null
        val split = body.split(':', limit = 2); if (split.size != 2) return null
        val exit = split[0].toLongOrNull()?.takeIf { it in 0..255 } ?: return null
        val observed = split[1].trim().takeIf { it.isNotEmpty() }?.split(Regex("\\s+"))?.map {
            it.toLongOrNull()?.takeIf { value -> value in 0..255 } ?: return null
        }.orEmpty()
        val codes = when {
            observed.size == stages && observed.last() == exit -> observed.map { it as Long? }
            observed.size == stages -> return null
            stages == 1 -> listOf(exit)
            else -> List(stages) { null }
        }
        return Telemetry(stdout.copyOfRange(0, position), exit, codes)
    }
}
