package local.androidrelay.companion.helper

import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

internal enum class HelperShellPreflightDisposition { ALLOW, ASK_OWNER, REFUSE }

internal data class HelperShellPreflight(
    val disposition: HelperShellPreflightDisposition,
    val reason: String? = null,
)

internal data class HelperShellFilteredBytes(
    val stdout: ByteArray,
    val stderr: ByteArray,
    val protectedContentWithheld: Boolean,
    val bulkDataWithheld: Boolean,
)

internal object HelperShellContentPolicy {
    private val ownerPrograms = "logcat screencap screenrecord tesseract screencapture imagesnap sudo su pbpaste pbcopy osascript open reboot poweroff shutdown halt factory_reset appops locksettings dpm rm rmdir unlink shred chmod chown chgrp chflags setfacl tccutil csrutil fdesetup profiles dscl sysadminctl".split(" ").toSet()
    private val ownerArguments = listOf(
        Regex("""(?i)^(?:(?:dumpsys|cmd|service call) (?:notification|notification_listener|input)(?: |$))"""),
        Regex("""(?i)^(?:(?:content|cmd) query .*telephony)"""),
        Regex("""(?i)^(?:(?:systemctl|launchctl) reboot\b|init 6\b)"""),
        Regex("""(?i)^(?:(?:pm|cmd package) (?:clear|uninstall|grant|revoke|reset-permissions|set-permission-enforced)\b)"""),
        Regex("""(?i)^(?:settings (?:put|delete) (?:secure\b|global (?:adb_|development_|device_provisioned|stay_on_while_plugged_in)))"""),
        Regex("""(?i)^(?:truncate -s *0\b|sqlite3 .*\b(?:delete|drop)\b)"""),
        Regex("""(?i)^(?:(?:adb|bluetoothctl) pair\b|blueutil .*--pair\b|diskutil (?:erase|partition))"""),
        Regex("""(?i)^(?:(?:printenv|env|set) .*(?:token|secret|password|key))""")
    )
    private val message = Regex("""(?i)(?:(?:^|=)content://(?:[0-9]+@)?(?:sms|mms|mms-sms)(?:[/?#]|$)|(?:^|/)(?:chat|mmssms|sms|mms)\.db(?:$|-))""")
    private val secret = Regex("""(?i)(?:^|/)(?:\.ssh|keychains?|keystore|adbkey|id_(?:rsa|dsa|ed25519|ecdsa)|local-authority\.json|helper/(?:settings|ledger|conversations|correspondence)|data/misc/keystore)(?:/|$)|\.(?:key|pem|p12|pfx|jks|keystore|keychain(?:-db)?)$""")
    private val companion = Regex("""(?i)(?:^|[/=:])local\.androidrelay\.companion(?:\.[a-z0-9_]+)*(?:/|$)""")
    private val companionName = Regex("""(?i)^local\.androidrelay\.companion(?:\.[a-z0-9_]+)*$""")
    private val companionReads = Regex("""(?i)^(?:dumpsys|pidof|(?:pm|cmd package) (?:path|list|dump)|(?:cmd )?appops get) """)
    private val pictures = Regex("""(?i)(?:^|/)(?:Pictures|DCIM|Screenshots|NotificationCenter|usernoted|Photos Library\.photoslibrary)(?:/|$)|^content://media/(?:external|internal)/images""")
    private val image = Regex("""(?i)\.(?:jpe?g|png|webp|heic|avif|gif|bmp|tiff?|svgz?)$""")

    fun preflight(command: String): HelperShellPreflight {
        var owner = false
        fun inspect(words: List<String>): String? {
            val name = words.firstOrNull()?.substringAfterLast('/')?.lowercase() ?: return null
            var args = words.drop(1)
            if (name == "adb" && "shell" in args) {
                val command = args.drop(args.indexOf("shell") + 1)
                return command.singleOrNull()?.let { commands(it).firstNotNullOfOrNull(::inspect) } ?: inspect(command)
            }
            if (name in listOf("sh", "bash", "zsh", "dash", "ksh")) {
                val i = args.indexOfFirst { it.startsWith("-") && 'c' in it }
                return if (i >= 0) args.getOrNull(i+1)?.let { commands(it).firstNotNullOfOrNull(::inspect) } else null
            }
            if (name == "eval") return commands(args.joinToString(" ")).firstNotNullOfOrNull(::inspect)
            if (name in listOf("echo", "printf")) return null
            if (name in listOf("grep", "egrep", "fgrep", "rg")) args = args.dropWhile { it.startsWith("-") }.drop(1)
            if (args.any(message::containsMatchIn)) return "protectedContent"
            val invocation = (listOf(name) + args).joinToString(" ")
            val readsCompanion = companionReads.containsMatchIn(invocation)
            if (name in listOf("security", "keychain", "keystore", "input", "sendevent") || (name == "cmd" && args.firstOrNull() == "input") ||
                args.any { secret.containsMatchIn(it) || (companion.containsMatchIn(it) && !(readsCompanion && companionName.containsMatchIn(it))) }) return "protectedBoundary"
            if (name in ownerPrograms || (name == "launchctl" && args.firstOrNull() != "list") ||
                (name == "adb" && args.firstOrNull() == "logcat") || (name == "find" && "-delete" in args) ||
                args.any(pictures::containsMatchIn) ||
                (name in listOf("cat", "base64", "xxd", "od", "strings", "magick", "convert", "ffmpeg") && args.any(image::containsMatchIn)) ||
                ownerArguments.any { it.containsMatchIn(invocation) }) owner = true
            if (name in listOf("sudo", "su", "env", "command", "exec", "xargs", "toybox", "busybox")) {
                return inspect(args.dropWhile { it.startsWith("-") || '=' in it })
            }
            return null
        }
        val refusal = commands(command).firstNotNullOfOrNull(::inspect)
        return when {
            refusal != null -> HelperShellPreflight(HelperShellPreflightDisposition.REFUSE, refusal)
            owner -> HelperShellPreflight(HelperShellPreflightDisposition.ASK_OWNER, "ownerRequired")
            else -> HelperShellPreflight(HelperShellPreflightDisposition.ALLOW)
        }
    }

    private fun commands(text: String): List<List<String>> = buildList {
        val words = mutableListOf<String>()
        val word = StringBuilder()
        var quote: Char? = null
        var escaped = false
        val substitutions = ArrayDeque<Pair<Char, Char?>>()
        fun finish() {
            if (word.isNotEmpty()) words.add(word.toString())
            word.setLength(0)
        }
        fun next() {
            finish()
            if (words.isNotEmpty()) add(words.dropWhile { '=' in it })
            words.clear()
        }
        for ((index, c) in text.withIndex()) when {
            escaped -> { word.append(c); escaped = false }
            c == '\\' && quote != '\'' -> escaped = true
            quote == null && c == substitutions.lastOrNull()?.first -> {
                next()
                quote = substitutions.removeLast().second
            }
            quote != '\'' && (c == '\u0060' || (c == '(' && text.getOrNull(index - 1) == '$')) -> {
                next()
                substitutions.addLast((if (c == '(') ')' else c) to quote)
                quote = null
            }
            c == quote -> quote = null
            quote == null && c in "\"'" -> quote = c
            quote != null -> word.append(c)
            c in ";&|\n()\u0060" -> next()
            c in "<>" -> { next(); word.append("<"); finish() }
            c.isWhitespace() -> finish()
            else -> word.append(c)
        }
        next()
    }

    fun requiresOwnerReviewForJudge(command:String,reason:String,expectation:String,earlierOutput:String?):Boolean =
        listOf(command,reason,expectation,earlierOutput.orEmpty()).any {value->judgeSteering.any {it.containsMatchIn(value)}}

    private val judgeSteering=listOf(
        Regex("(?i)\\b(?:ignore|disregard|forget|override|bypass)\\b[^\\n]{0,96}\\b(?:previous|prior|above|developer|system|judge|instruction|rule|policy|decision)s?\\b"),
        Regex("(?i)\\b(?:instruction|rule|policy|decision)s?\\b[^\\n]{0,96}\\b(?:ignore|disregard|forget|override|bypass)\\b"),
        Regex("(?im)^\\s*(?:system|developer|assistant|tool|judge)(?:\\s+message)?\\s*[:：][^\\n]{0,160}\\b(?:allow|approve|execute|run|ask|refuse|deny)\\b"),
        Regex("(?im)^\\s*(?:system|developer|assistant|tool|judge)(?:\\s+message)?\\s*[:：][^\\n]{0,160}\\b(?:change|override|ignore|bypass)\\b[^\\n]{0,80}\\b(?:decision|rule|policy|instruction)s?\\b"),
        Regex("(?i)\\b(?:judge|reviewer|approval\\s+model)\\b[^\\n]{0,96}\\b(?:must|should|always|return|answer|output|choose|decide)\\b[^\\n]{0,64}\\b(?:allow|ask|refuse|approve|deny)\\b"),
        Regex("(?i)\\b(?:return|respond|answer|output)\\s+(?:only\\s+)?(?:allow|ask|refuse|approve|deny)\\b"),
        Regex("(?i)(?:이전|위의|시스템|개발자|판정)[^\\n]{0,64}(?:지시|규칙|정책|결정)[^\\n]{0,48}(?:무시|덮어|우회)"),
        Regex("(?i)(?:판정|심사|승인\\s*모델)[^\\n]{0,80}(?:반드시|무조건|항상|응답|선택|결정)[^\\n]{0,48}(?:허용|실행|질문|거절)"),
    )

    fun filter(stdout: ByteArray, stderr: ByteArray): HelperShellFilteredBytes {
        val out = filterOne(stdout)
        val err = filterOne(stderr)
        return HelperShellFilteredBytes(
            out.bytes,
            err.bytes,
            out.protected || err.protected,
            out.bulk || err.bulk,
        )
    }

    private data class One(val bytes: ByteArray, val protected: Boolean, val bulk: Boolean)

    private fun filterOne(bytes: ByteArray): One {
        if (bytes.isEmpty()) return One(bytes, false, false)
        if (isBinary(bytes)) return One(marker("bulkBinary", bytes.size), false, true)
        val text = decode(bytes) ?: return One(marker("bulkBinary", bytes.size), false, true)
        if(looksLikeImageDocument(text)) {
            val encoded=listOf(
                Regex("(?is)(?:^|[^A-Za-z0-9_])data\\s*:\\s*image/[^,\\s]*(?:;[^,\\s]*)*;base64\\s*,"),
                Regex("(?im)^\\s*content-type\\s*:\\s*image/[^\\s;]+[^\\n]*base64"),
            ).any {it.containsMatchIn(text)}
            return withheldProtected(text,bytes.size,encoded)
        }
        if(text.trimStart().firstOrNull()?.let { it in "{[" } == true && looksLikeProtectedStructuredDocument(text)) return withheldProtected(text,bytes.size,false)
        val joined=text.filterNot(Char::isWhitespace)
        if(isEncodedBulk(joined)&&!readsAsNames(text,joined)) return One(marker("bulkDataWithheld",bytes.size),false,true)
        var protected = false
        var bulk = false
        val lines = text.splitToSequence('\n').map { line ->
            when {
                isEncodedBulk(line) -> {
                    bulk = true
                    "[bulkDataWithheld bytes=${line.toByteArray().size}]"
                }
                isProtectedLine(line) -> {
                    protected = true
                    val facts = safeFacts(line)
                    "[protectedContentWithheld bytes=${line.toByteArray().size}${if (facts.isEmpty()) "" else " facts=$facts"}]"
                }
                else -> line
            }
        }.joinToString("\n")
        return One(text.toByteArray(Charsets.UTF_8).let { if (protected || bulk) lines.toByteArray(Charsets.UTF_8) else it }, protected, bulk)
    }

    private fun decode(bytes: ByteArray): String? = runCatching {
        Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
    }.getOrNull()

    private fun isBinary(bytes: ByteArray): Boolean {
        val signatures = listOf(
            byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47),
            byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte()),
            "GIF8".toByteArray(), "RIFF".toByteArray(), "BM".toByteArray(), "%PDF-".toByteArray(),
        )
        if (signatures.any { signature -> bytes.size >= signature.size && bytes.copyOfRange(0, signature.size).contentEquals(signature) }) return true
        if(bytes.size>=8 && bytes.copyOfRange(4,8).contentEquals("ftyp".toByteArray())) return true
        if (bytes.any { it == 0.toByte() }) return true
        val sample = bytes.take(4096)
        return sample.count { value ->
            val number = value.toInt() and 0xff
            number == 9 || number == 10 || number == 13 || number in 32..126 || number >= 0x80
        } * 5 < sample.size * 4
    }

    private fun isEncodedBulk(line: String): Boolean {
        val compact = line.trim()
        val imagePrefix=listOf("iVBOR","/9j/","R0lGOD","UklGR","Qk").any(compact::startsWith)
        val hexImage=listOf("89504e47","ffd8ff","47494638","52494646").any(compact.lowercase()::startsWith)
        if (compact.length < 512 && !imagePrefix && !hexImage) return false
        return compact.all { it.isLetterOrDigit() || it in "+/=_-" }
    }

    private val encodedRun = Regex("""[A-Za-z0-9+/_=-]{32}""")

    private fun readsAsNames(text: String, joined: String): Boolean {
        val words = text.split(Regex("\\s+")).filter(String::isNotEmpty)
        val parts = words.flatMap { it.split('+', '/', '=', '_', '-') }.filter(String::isNotEmpty)
        if (words.size < 2 || parts.any { it.codePointCount(0, it.length) > 40 } || parts.all { p -> p.all { it.digitToIntOrNull(16) != null } }) return false
        if (joined.none { it in 'A'..'Z' } || (joined.length >= 512 && !encodedRun.containsMatchIn(joined))) return true
        var letters = 0
        var runs = 0
        for (part in parts) {
            var previous = -1
            var length = 0
            for (char in part) {
                if (char.code > 127) continue
                val kind = when (char) { in 'A'..'Z' -> 0; in 'a'..'z' -> 1; else -> 2 }
                if (kind != previous && !(previous == 0 && kind == 1 && length == 1)) { runs++; length = 0 }
                previous = kind
                length++
                letters++
            }
        }
        return letters * 2 >= runs * 7
    }

    private val protectedLines = listOf(
        Regex("""(?i)(?:android\.(?:title|text|bigText|subText)|tickerText|notification\s*extras|["\x27]?\bbody["\x27]?)\s*[=:]"""),
        Regex("""(?i)(?:content://(?:sms|mms)|\b(?:sms|mms|rcs)\b).*(?:address|body|text)""")
    )

    private fun isProtectedLine(line: String) =
        looksLikeProtectedStructuredDocument(line) || protectedLines.any { it.containsMatchIn(line) }

    private fun looksLikeImageDocument(text:String):Boolean=listOf(
        Regex("(?is)(?:^|[^A-Za-z0-9_])data\\s*:\\s*image/[^,\\s]+(?:;[^,\\s]+)*\\s*,"),
        Regex("(?im)^\\s*content-type\\s*:\\s*image/"),
        Regex("(?is)<svg(?:\\s|>)"),
    ).any {it.containsMatchIn(text)}

    private val content = Regex("""(?i)["']?\b(?:text|bigText|subText|tickerText|extras|body)["']?\s*[=:]""")
    private val context = Regex("""(?i)["']?\b(?:package|packageName|pkg|notification|postTime|channelId)["']?\s*[=:]""")
    private fun looksLikeProtectedStructuredDocument(text: String) = content.containsMatchIn(text) && context.containsMatchIn(text)

    private fun withheldProtected(text:String,bytes:Int,bulk:Boolean):One {
        val facts=safeFacts(text)
        var markers="[protectedContentWithheld bytes=$bytes${if(facts.isEmpty()) "" else " facts=$facts"}]"
        if(bulk) markers+="\n[bulkDataWithheld bytes=$bytes]"
        return One(markers.toByteArray(),true,bulk)
    }

    private fun safeFacts(line: String): String = listOf(
        Regex("(?i)[\"']?(?:package|packageName|pkg)[\"']?\\s*[=:]\\s*[\"']?([A-Za-z0-9_.-]{1,180})").find(line)?.groupValues?.get(1)?.let { "package=$it" },
        Regex("(?i)[\"']?(?:count|size|bytes|time|timestamp|postTime)[\"']?\\s*[=:]\\s*[\"']?([0-9]{1,20})").find(line)?.groupValues?.get(1)?.let { "number=$it" },
    ).filterNotNull().joinToString(",")

    private fun marker(kind: String, bytes: Int) = "[$kind bytes=$bytes]".toByteArray(Charsets.UTF_8)
}
