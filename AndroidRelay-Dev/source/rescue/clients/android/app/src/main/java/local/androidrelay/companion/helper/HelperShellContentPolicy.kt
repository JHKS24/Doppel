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
    private val protectedContent = listOf(
        Regex("(?i)content://(?:sms|mms|mms-sms)(?:/|\\b)"),
        Regex("(?i)\\b(?:dumpsys|cmd|service\\s+call)\\s+(?:notification|notification_listener)\\b"),
        Regex("(?i)\\blogcat\\b"),
        Regex("(?i)\\b(?:screencap|screenrecord)\\b"),
        Regex("(?i)(?:^|[\\s'\"])/(?:sdcard|storage/[^/]+)/(?:DCIM|Pictures|Screenshots)(?:/|[\\s'\"]|$)"),
        Regex("(?i)\\b(?:content|cmd)\\s+query\\b[^\\n]*(?:telephony|media/(?:external|internal)/images)"),
        Regex("(?i)(?:sms|mms|notification)[^\\n]*(?:body|title|text|extras)"),
        Regex("(?i)(?:Library/Messages|chat\\.db|mmssms\\.db|sms\\.db|NotificationCenter|usernoted|Photos Library\\.photoslibrary|/(?:Pictures|DCIM|Screenshots)(?:/|\\b))"),
        Regex("(?i)\\b(?:tesseract|screencapture|imagesnap)\\b|\\b(?:cat|base64|xxd|od|strings|sips|magick|convert|ffmpeg)\\b[^\\n]*\\.(?:jpe?g|png|webp|heic|avif|gif|bmp|tiff?|svgz?)\\b"),
    )
    private val forbiddenAuthority = listOf(
        Regex("(?i)\\b(?:run-as|am|cmd|content)\\b[^\\n]*local\\.androidrelay\\.companion"),
        Regex("(?i)(?:local-authority\\.json|helper/(?:settings|ledger|conversations|correspondence))"),
        Regex("(?i)\\b(?:input|sendevent)\\b"),
        Regex("(?i)\\b(?:security|keychain|keystore)\\b|/(?:data/misc/keystore|\\.ssh)(?:/|\\b)"),
        Regex("(?i)\\b(?:printenv|env|set)\\b[^\\n]*(?:token|secret|password|key)"),
    )
    private val ownerOnly = listOf(
        Regex("(?i)\\b(?:reboot|poweroff|shutdown|halt|factory_reset)\\b|\\b(?:systemctl|launchctl)\\s+reboot\\b|\\binit\\s+6\\b"),
        Regex("(?i)\\b(?:pm|cmd\\s+package)\\s+(?:clear|uninstall|grant|revoke|reset-permissions|set-permission-enforced)\\b"),
        Regex("(?i)\\b(?:appops|locksettings|dpm)\\s+"),
        Regex("(?i)\\bsettings\\s+(?:put|delete)\\s+secure\\b|\\bsettings\\s+(?:put|delete)\\s+global\\s+(?:adb_|development_|device_provisioned|stay_on_while_plugged_in)"),
        Regex("(?i)\\b(?:rm|rmdir|unlink|shred)\\b|\\bfind\\b[^\\n]*\\s-delete\\b|\\btruncate\\s+-s\\s*0\\b|\\bsqlite3\\b[^\\n]*\\b(?:delete|drop)\\b"),
        Regex("(?i)\\b(?:chmod|chown|chgrp|chflags|setfacl|tccutil|csrutil|fdesetup|profiles|dscl|sysadminctl)\\b"),
        Regex("(?i)\\badb\\s+pair\\b|\\bbluetoothctl\\s+pair\\b|\\bblueutil\\b[^\\n]*--pair\\b"),
        Regex("(?i)\\b(?:diskutil\\s+(?:erase|partition)|rm\\s+-[^\\n]*r[^\\n]*/Applications/)"),
    )

    fun preflight(command: String): HelperShellPreflight = when {
        protectedContent.any { it.containsMatchIn(command) } -> HelperShellPreflight(
            HelperShellPreflightDisposition.REFUSE, "protectedContent"
        )
        forbiddenAuthority.any { it.containsMatchIn(command) } -> HelperShellPreflight(
            HelperShellPreflightDisposition.REFUSE, "protectedBoundary"
        )
        ownerOnly.any { it.containsMatchIn(command) } -> HelperShellPreflight(
            HelperShellPreflightDisposition.ASK_OWNER, "ownerRequired"
        )
        else -> HelperShellPreflight(HelperShellPreflightDisposition.ALLOW)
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
        if(looksLikeProtectedStructuredDocument(text)) return withheldProtected(text,bytes.size,false)
        val joined=text.filterNot(Char::isWhitespace)
        if(isEncodedBulk(joined)) return One(marker("bulkDataWithheld",bytes.size),false,true)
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
            number == 9 || number == 10 || number == 13 || number in 32..126 || number >= 0xc2
        } * 5 < sample.size * 4
    }

    private fun isEncodedBulk(line: String): Boolean {
        val compact = line.trim()
        val imagePrefix=listOf("iVBOR","/9j/","R0lGOD","UklGR","Qk").any(compact::startsWith)
        val hexImage=listOf("89504e47","ffd8ff","47494638","52494646").any(compact.lowercase()::startsWith)
        if (compact.length < 512 && !imagePrefix && !hexImage) return false
        return compact.all { it.isLetterOrDigit() || it in "+/=_-" }
    }

    private fun isProtectedLine(line: String): Boolean {
        val lower = line.lowercase()
        if (Regex("(?i)(?:android\\.(?:title|text|bigText|subText)|tickerText|notification\\s*extras|\\bbody\\s*[=:])").containsMatchIn(line)) return true
        if (Regex("(?i)(?:content://(?:sms|mms)|\\b(?:sms|mms|rcs)\\b).*(?:address|body|text)").containsMatchIn(line)) return true
        if (Regex("(?i)(?:^|[\\s/])(?:dcim|pictures|screenshots)/[^\\n]+\\.(?:jpe?g|png|webp|heic|avif|gif|bmp|svgz?)\\b").containsMatchIn(line)) return true
        if (Regex("(?i)(?:content://media/(?:external|internal)/images|\\.(?:jpe?g|png|webp|heic|avif|gif|bmp|tiff?|svgz?)\\b)").containsMatchIn(line)) return true
        return lower.startsWith("image:") || lower.startsWith("photo:") || lower.contains("data:image/")
    }

    private fun looksLikeImageDocument(text:String):Boolean=listOf(
        Regex("(?is)(?:^|[^A-Za-z0-9_])data\\s*:\\s*image/[^,\\s]+(?:;[^,\\s]+)*\\s*,"),
        Regex("(?im)^\\s*content-type\\s*:\\s*image/"),
        Regex("(?is)<svg(?:\\s|>)"),
    ).any {it.containsMatchIn(text)}

    private fun looksLikeProtectedStructuredDocument(text:String):Boolean {
        val content=listOf(
            Regex("(?i)[\"'](?:title|text|bigText|subText|tickerText|extras)[\"']\\s*:"),
            Regex("(?i)\\b(?:title|text|bigText|subText|tickerText|extras)\\s*[=:]"),
        ).any {it.containsMatchIn(text)}
        val context=listOf(
            Regex("(?i)[\"'](?:package|packageName|pkg|notification|postTime|channelId)[\"']\\s*:"),
            Regex("(?i)\\b(?:package|packageName|pkg|notification|postTime|channelId)\\s*[=:]"),
        ).any {it.containsMatchIn(text)}
        return content && context
    }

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
