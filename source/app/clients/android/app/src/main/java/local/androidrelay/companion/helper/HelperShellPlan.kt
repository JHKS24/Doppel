package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

internal enum class HelperShellRoute(val wire: String) { PHONE_FIXED("phone.fixed"), MAC_ADB("mac.adb"), MAC_SANDBOX("mac.sandbox") }
internal enum class HelperShellClass(val wire: String) { READ("read"), CONNECTIVITY("connectivity"), MUTATION("mutation"), UNVERIFIED("unverified") }
internal data class HelperShellBindingUse(val kind: String, val value: String)
internal data class HelperShellStage(val path: String, val words: List<String>)
internal data class HelperShellPlan(
    val route: HelperShellRoute, val classification: HelperShellClass, val grantEligible: Boolean,
    val profileID: String?, val filterIDs: List<String>, val stages: List<HelperShellStage>,
    val canonicalText: String?, val bindingUses: List<HelperShellBindingUse>,
    val shellPath: String, val executablePaths: List<String>, val originalCommandDigest: String,
    val executionPlanDigest: String, val redactedCommandLabel: String
) {
    companion object {
        fun digest(text: String): String = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        fun phone(original: String, match: HelperShellFormMatch, canonical: String, mask: HelperShellMask): HelperShellPlan {
            val kind = HelperShellClass.values().single { it.wire == match.profile.getString("classification") }
            return HelperShellPlan(HelperShellRoute.PHONE_FIXED, kind, kind != HelperShellClass.MUTATION,
                match.profile.getString("id"), match.filterIDs, match.stages, canonical, match.bindingUses,
                "/system/bin/sh", match.stages.map { it.path }, digest(original),
                digest("doppel-shell-plan-v1\nphone.fixed\n" + canonical), mask.label(original))
        }
        fun phoneUnverified(original: String, mask: HelperShellMask): HelperShellPlan = HelperShellPlan(
            HelperShellRoute.PHONE_FIXED, HelperShellClass.UNVERIFIED, false,
            "phone.unverified", emptyList(), emptyList(), original, emptyList(),
            "/system/bin/sh", listOf("/system/bin/sh"), digest(original),
            digest("doppel-shell-plan-v1\nphone.fixed\n" + original), mask.label(original)
        )
    }
}
internal data class HelperShellBindings(val values: Map<String, List<String>> = emptyMap()) {
    fun accepts(kind: String, value: String): Boolean {
        if (values[kind]?.contains(value) != true) return false
        if (kind in setOf("P", "port", "userId"))
            return value.isNotEmpty() && (value == "0" || value.first() != '0') && value.all { it in '0'..'9' }
        if (kind == "E") return HelperShellAddress.isCanonicalNumericAddress(value)
        return true
    }
}
internal data class HelperShellFormMatch(val profile: JSONObject, val stages: List<HelperShellStage>,
    val filterIDs: List<String>, val bindingUses: List<HelperShellBindingUse>)
internal sealed class HelperShellFormResult {
    data class Matched(val value: HelperShellFormMatch): HelperShellFormResult()
    data class NotListed(val forms: List<List<String>> = emptyList()): HelperShellFormResult()
    data class Omitted(val reason: String): HelperShellFormResult()
    data class BindingUnavailable(val kind: String): HelperShellFormResult()
    object MutationRemote: HelperShellFormResult()
}
internal class HelperShellForms(private val policy: JSONObject) {
    fun match(commands: List<List<String>>, bindings: HelperShellBindings, remote: Boolean = false): HelperShellFormResult {
        val first = commands.firstOrNull() ?: return HelperShellFormResult.NotListed()
        val name = first.firstOrNull() ?: return HelperShellFormResult.NotListed()
        val candidates = policy.getJSONArray("phoneProfiles").values().map { it as JSONObject }.filter { it.getString("command") == name }
        if (candidates.isEmpty()) {
            val omitted = policy.getJSONArray("phoneOmissions").values().map { it as JSONObject }.firstOrNull {
                val words = it.getString("command").split(" ")
                first.take(words.size) == words
            }
            return if (omitted != null) HelperShellFormResult.Omitted(omitted.getString("reason")) else HelperShellFormResult.NotListed()
        }
        val headArguments = first.drop(1)
        val tail: Pair<List<HelperShellStage>, List<String>>? by lazy(LazyThreadSafetyMode.NONE) {
            if (commands.size == 1) return@lazy emptyList<HelperShellStage>() to emptyList<String>()
            val lookup = mutableMapOf<String, JSONObject>()
            for (row in policy.getJSONArray("stdinFilters").values()) {
                val filter = row as JSONObject
                lookup.putIfAbsent(filter.getString("command"), filter)
            }
            val stages = mutableListOf<HelperShellStage>()
            val ids = mutableListOf<String>()
            for (words in commands.drop(1)) {
                val filter = lookup[words.firstOrNull()] ?: return@lazy null
                val args = words.drop(1)
                if (!filterMatches(args, filter)) return@lazy null
                stages += HelperShellStage(filter.getJSONObject("paths").getString("phone"), args)
                ids += filter.getString("id")
            }
            stages to ids
        }
        var unavailable: String? = null
        for (profile in candidates) for (form in profile.getJSONArray("forms").values()) {
            val args = arguments(headArguments, form as JSONArray, bindings)
            if (args.words == null) { if (unavailable == null) unavailable = args.unavailable; continue }
            val mutation = profile.getString("classification") == "mutation"
            if (mutation && remote) return HelperShellFormResult.MutationRemote
            if (mutation && commands.size > 1) continue
            val (stages, ids) = tail ?: continue
            val head = HelperShellStage(profile.getString("path"), args.words)
            return HelperShellFormResult.Matched(HelperShellFormMatch(profile, listOf(head) + stages, ids, args.uses))
        }
        if (unavailable != null) return HelperShellFormResult.BindingUnavailable(unavailable)
        val forms = candidates.flatMap { profile -> profile.getJSONArray("forms").values().map { form ->
            listOf(name) + (form as JSONArray).values().mapNotNull { token ->
                when {
                    token is String -> token
                    (token as JSONObject).has("insert") -> null
                    token.has("binding") -> "<" + token.getString("binding") + ">"
                    else -> token.getJSONArray("oneOf").values().joinToString("|") { it as String }
                }
            }
        } }
        return HelperShellFormResult.NotListed(forms)
    }
    private data class Arguments(val words: List<String>?, val uses: List<HelperShellBindingUse> = emptyList(), val unavailable: String? = null)
    private fun arguments(args: List<String>, form: JSONArray, bindings: HelperShellBindings): Arguments {
        val supplied = form.values().filter { it !is JSONObject || !it.has("insert") }
        if (args.size != supplied.size) return Arguments(null)
        for ((token, value) in supplied.zip(args)) {
            if (token is String && token != value) return Arguments(null)
            if (token is JSONObject && token.has("oneOf") && !token.getJSONArray("oneOf").values().contains(value)) return Arguments(null)
        }
        var index = 0
        val words = mutableListOf<String>()
        val uses = mutableListOf<HelperShellBindingUse>()
        for (token in form.values()) {
            if (token is JSONObject && token.has("insert")) {
                val inserted = token.getJSONObject("insert")
                if (inserted.has("literal")) words += inserted.getString("literal")
                else {
                    val kind = inserted.getString("binding")
                    val value = bindings.values[kind]?.singleOrNull()
                    if (value == null || !bindings.accepts(kind, value)) return Arguments(null, unavailable = kind)
                    words += value; uses += HelperShellBindingUse(kind, value)
                }
                continue
            }
            if (index >= args.size) return Arguments(null)
            val value = args[index++]
            if (token is JSONObject && token.has("binding")) {
                val kind = token.getString("binding")
                if (!bindings.accepts(kind, value)) return Arguments(null, unavailable = kind)
                uses += HelperShellBindingUse(kind, value)
            }
            words += value
        }
        return if (index == args.size) Arguments(words, uses) else Arguments(null)
    }
    private fun filterMatches(args: List<String>, filter: JSONObject): Boolean =
        filter.getJSONArray("forms").values().any form@ { form ->
            var index = 0
            for (token in (form as JSONArray).values()) {
                val option = token as String
                if (index >= args.size || args[index++] != option) return@form false
                val definition = filter.getJSONObject("valueOptions").optJSONObject(option)
                if (definition != null) {
                    if (index >= args.size) return@form false
                    val value = args[index++]
                    if (definition.getString("type") == "text") {
                        if (value.isEmpty()) return@form false
                    } else {
                        val number = value.toLongOrNull()
                        if (value.isEmpty() || value.first() == '0' || value.any { it !in '0'..'9' } || number == null ||
                            number < definition.getLong("minimum") || number > definition.getLong("maximum")) return@form false
                    }
                }
            }
            index == args.size
        }
}
