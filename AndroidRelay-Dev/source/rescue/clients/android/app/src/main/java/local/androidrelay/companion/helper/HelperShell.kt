package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject

internal enum class HelperShellReason(val wire: String) {
    NUL("nul"), TOO_LONG("tooLong"), SYNTAX("syntax"), NOT_LISTED("notListed"),
    OMITTED("omitted"), BINDING_UNAVAILABLE("bindingUnavailable"), MUTATION_REMOTE("mutationRemote"),
    PRIVILEGE_ESCALATION("privilegeEscalation"), SECRET_ACCESS("secretAccess"),
    CLIPBOARD_ACCESS("clipboardAccess"), SCREEN_CAPTURE("screenCapture"), AUTOMATION("automation"),
    EXTERNAL_LAUNCH("externalLaunch"), ADB_ROUTE_REQUIRED("adbRouteRequired"),
    DOPPEL_PREFERENCES("doppelPreferences"), DOPPEL_PROCESS("doppelProcess"), DOPPEL_STORAGE("doppelStorage")
}

internal class HelperShellRejection(
    val reason: HelperShellReason,
    val hint: String,
    val acceptedForms: List<List<String>> = emptyList(),
    val bindingKind: String? = null
) : Exception(hint)

internal class HelperShell(policy: JSONObject, known: List<HelperShellKnownLiteral> = emptyList()) {
    private val maxCommandBytes: Int
    private val maxPipelineCommands: Int
    private val hiddenRanges: List<IntRange>
    private val reservedWords: Set<String>
    private val forms: HelperShellForms
    private val mask: HelperShellMask

    init {
        HelperAuthority.validateShellTable(policy)
        val snapshot = policy.copy()
        val grammar = snapshot.getJSONObject("grammar")
        maxCommandBytes = grammar.getInt("maxCommandBytes")
        maxPipelineCommands = grammar.getInt("maxPipelineCommands")
        hiddenRanges = grammar.getJSONArray("hiddenCodePointRanges").values().map {
            it as JSONArray
            it.getInt(0)..it.getInt(1)
        }
        reservedWords = grammar.getJSONArray("reservedWords").values().map { it as String }.toSet()
        forms = HelperShellForms(snapshot)
        mask = HelperShellMask(hiddenRanges, known)
    }

    private enum class Quote { NONE, SINGLE, DOUBLE }

    fun scan(text: String): List<List<String>> {
        if ('\u0000' in text) throw nul()
        val stages = mutableListOf<List<String>>()
        val words = mutableListOf<String>()
        val word = StringBuilder()
        var wordStarted = false
        var quote = Quote.NONE
        var position = 0

        fun finishWord() {
            if (!wordStarted) return
            if (word.isEmpty()) throw syntax()
            val value = word.toString()
            if (words.isEmpty() && ('=' in value || value in reservedWords)) throw syntax()
            words += value
            word.setLength(0)
            wordStarted = false
        }

        fun finishStage() {
            finishWord()
            if (words.isEmpty()) throw syntax()
            stages += words.toList()
            words.clear()
            if (stages.size > maxPipelineCommands) throw syntax()
        }

        while (position < text.length) {
            val first = text[position++]
            val scalar = when {
                Character.isHighSurrogate(first) -> {
                    if (position == text.length || !Character.isLowSurrogate(text[position])) throw syntax()
                    Character.toCodePoint(first, text[position++])
                }
                Character.isLowSurrogate(first) -> throw syntax()
                else -> first.code
            }
            if (scalar == '\n'.code || scalar == '\r'.code || hiddenRanges.any { scalar in it }) throw syntax()

            when (quote) {
                Quote.SINGLE -> if (scalar == '\''.code) quote = Quote.NONE else word.appendCodePoint(scalar)
                Quote.DOUBLE -> when (scalar) {
                    '"'.code -> quote = Quote.NONE
                    '\\'.code, '$'.code, '`'.code -> throw syntax()
                    else -> word.appendCodePoint(scalar)
                }
                Quote.NONE -> when (scalar) {
                    ' '.code, '\t'.code -> finishWord()
                    '|'.code -> finishStage()
                    '\''.code -> { wordStarted = true; quote = Quote.SINGLE }
                    '"'.code -> { wordStarted = true; quote = Quote.DOUBLE }
                    '\\'.code, '$'.code, '`'.code, ';'.code, '&'.code, '<'.code, '>'.code,
                    '('.code, ')'.code, '{'.code, '}'.code, '['.code, ']'.code,
                    '*'.code, '?'.code, '~'.code, '#'.code, '!'.code -> throw syntax()
                    else -> { wordStarted = true; word.appendCodePoint(scalar) }
                }
            }
        }
        if (quote != Quote.NONE) throw syntax()
        finishStage()
        return stages
    }

    fun rewrite(stages: List<HelperShellStage>): String {
        val commands = stages.map { listOf(it.path) + it.words }
        val canonical = commands.joinToString(" | ") { words ->
            words.joinToString(" ") { "'" + it.replace("'", "'\"'\"'") + "'" }
        }
        if (scan(canonical) != commands) throw syntax()
        return canonical
    }

    fun phone(text: String, bindings: HelperShellBindings = HelperShellBindings()): HelperShellPlan {
        if ('\u0000' in text) throw nul()
        if (text.isEmpty()) throw syntax()
        var index=0
        while(index<text.length) {
            val value=text[index++]
            if(Character.isHighSurrogate(value)) {
                if(index==text.length || !Character.isLowSurrogate(text[index])) throw syntax()
                index++
            } else if(Character.isLowSurrogate(value)) throw syntax()
        }
        if (text.toByteArray(Charsets.UTF_8).size > maxCommandBytes) {
            throw HelperShellRejection(HelperShellReason.TOO_LONG, "Keep the command within $maxCommandBytes UTF-8 bytes.")
        }
        val known = runCatching { forms.match(scan(text), bindings) }.getOrNull()
        return if (known is HelperShellFormResult.Matched) {
            HelperShellPlan.phone(text, known.value, rewrite(known.value.stages), mask)
        } else HelperShellPlan.phoneUnverified(text, mask)
    }

    fun result(stdout: ByteArray, stderr: ByteArray, metadata: HelperShellResultMetadata): HelperShellResult {
        val filtered = HelperShellContentPolicy.filter(stdout, stderr)
        val facts = buildList {
            addAll(metadata.facts)
            if (filtered.protectedContentWithheld) add(HelperShellResultFact.PROTECTED_CONTENT_WITHHELD)
            if (filtered.bulkDataWithheld) add(HelperShellResultFact.BULK_DATA_WITHHELD)
        }
        return HelperShellResult.make(filtered.stdout, filtered.stderr, metadata.copy(facts = facts.distinct()), mask)
    }

    private fun nul() = HelperShellRejection(HelperShellReason.NUL, "NUL is not allowed in shell commands.")
    private fun syntax() = HelperShellRejection(HelperShellReason.SYNTAX,
        "Use non-empty literal words separated by spaces or tabs, with at most $maxPipelineCommands pipeline stages.")
}
