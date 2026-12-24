package local.androidrelay.companion.protocolv2

import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

interface V2Wire { fun validate(); fun toMap(): Map<String, Any?> }
internal fun v2String(v: Any?): String = v as? String ?: error("invalid")
internal fun v2Long(v: Any?): Long = when (v) {
    is Long -> v
    is Double -> { require(v.isFinite() && v >= -9007199254740991.0 && v <= 9007199254740991.0 && v == kotlin.math.floor(v)); v.toLong() }
    else -> error("invalid")
}
internal fun v2Boolean(v: Any?): Boolean = v as? Boolean ?: error("invalid")
internal fun v2List(v: Any?): List<*> = v as? List<*> ?: error("invalid")
@Suppress("UNCHECKED_CAST")
internal fun v2Object(v: Any?): Map<String, Any?> {
    require(v is Map<*, *> && v.keys.all { it is String }) { "invalid" }
    return v as Map<String, Any?>
}

object V2JSON {
    const val MAXIMUM_BYTES = 737280
    fun decode(schema: String, bytes: ByteArray): V2Wire = V2FixtureCodec.decode(schema, parse(bytes))
    fun encode(value: V2Wire): ByteArray { value.validate(); return encodeObject(value.toMap()) }
    fun parse(bytes: ByteArray): Map<String, Any?> {
        require(bytes.size <= MAXIMUM_BYTES) { "size" }
        val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
        return v2Object(Parser(text).parse())
    }
    fun encodeObject(value: Map<String, Any?>): ByteArray {
        fun write(v: Any?, depth: Int): String {
            require(depth <= 32)
            return when (v) {
                null -> "null"
                is String -> buildString {
                    append('"'); v.forEachIndexed { index, c -> when (c) {
                        '"' -> append("\\\""); '\\' -> append("\\\\")
                        '\b' -> append("\\b"); '\u000c' -> append("\\f"); '\n' -> append("\\n")
                        '\r' -> append("\\r"); '\t' -> append("\\t")
                        else -> when {
                            c.isHighSurrogate() && (index + 1 == v.length || !v[index + 1].isLowSurrogate()) -> append('\ufffd')
                            c.isLowSurrogate() && (index == 0 || !v[index - 1].isHighSurrogate()) -> append('\ufffd')
                            c.code < 32 || c.isSurrogate() -> append("\\u%04x".format(c.code))
                            else -> append(c)
                        }
                    } }; append('"')
                }
                is Boolean, is Long, is Int -> v.toString()
                is Double -> { require(v.isFinite()); v.toString() }
                is List<*> -> v.joinToString(",", "[", "]") { write(it, depth + 1) }
                is Map<*, *> -> v.entries.sortedBy { v2String(it.key) }.joinToString(",", "{", "}") {
                    write(v2String(it.key), depth + 1) + ":" + write(it.value, depth + 1)
                }
                else -> error("invalid")
            }
        }
        return write(value, 0).toByteArray(Charsets.UTF_8).also { require(it.size <= MAXIMUM_BYTES) { "size" } }
    }
    private class Parser(val s: String) {
        var p = 0
        fun ws() { while (p < s.length && s[p] in " \t\r\n") p++ }
        fun parse(): Any? { val v = value(0); ws(); require(p == s.length); return v }
        fun take(c: Char): Boolean { ws(); if (p < s.length && s[p] == c) { p++; return true }; return false }
        fun value(depth: Int): Any? {
            require(depth <= 32); ws(); require(p < s.length)
            return when (s[p]) {
                '"' -> string()
                '{' -> {
                    p++; val out = linkedMapOf<String, Any?>()
                    if (!take('}')) { do { ws(); val k = string(); require(!out.containsKey(k)); require(take(':')); out[k] = value(depth+1) } while (take(',')); require(take('}')) }; out
                }
                '[' -> {
                    p++; val out = mutableListOf<Any?>()
                    if (!take(']')) { do { out += value(depth+1) } while(take(',')); require(take(']')) }; out
                }
                't' -> { literal("true"); true }
                'f' -> { literal("false"); false }
                'n' -> { literal("null"); null }
                else -> number()
            }
        }
        fun literal(t: String) { require(s.startsWith(t,p)); p += t.length }
        fun string(): String {
            require(p < s.length && s[p++] == '"'); val out = StringBuilder()
            while(p < s.length) {
                val c = s[p++]
                if(c == '"') {
                    val value = out.toString(); var j = 0
                    while (j < value.length) {
                        val d = value[j++]
                        if (d.isHighSurrogate()) { require(j < value.length && value[j].isLowSurrogate()); j++ }
                        else require(!d.isLowSurrogate())
                    }
                    return value
                }
                require(c.code >= 32)
                if(c != '\\') out.append(c) else {
                    require(p < s.length)
                    out.append(when(val e=s[p++]) {
                        '"','\\','/' -> e; 'b' -> '\b'; 'f' -> '\u000c'; 'n' -> '\n'; 'r' -> '\r'; 't' -> '\t'
                        'u' -> { require(p+4 <= s.length); val h=s.substring(p,p+4); require(h.all { it in "0123456789abcdefABCDEF" }); p += 4; h.toInt(16).toChar() }
                        else -> error("invalid")
                    })
                }
            }; error("invalid")
        }
        fun number(): Any {
            val start=p
            if(p<s.length && s[p]=='-')p++
            require(p<s.length)
            if(s[p]=='0')p++ else { require(s[p] in '1'..'9'); while(p<s.length && s[p].isDigit())p++ }
            if(p<s.length && s[p]=='.') { p++; val q=p; while(p<s.length && s[p].isDigit())p++; require(p>q) }
            if(p<s.length && s[p] in "eE") { p++; if(p<s.length && s[p] in "+-")p++; val q=p; while(p<s.length && s[p].isDigit())p++; require(p>q) }
            val token=s.substring(start,p)
            return if(token.any { it in ".eE" }) token.toDouble().also { require(it.isFinite()) }
                else token.toLongOrNull() ?: token.toDouble().also { require(it.isFinite()) }
        }
    }
}

object V2Bytes {
    private const val HEX = "0123456789abcdef"
    fun hex(bytes: ByteArray): String = buildString(bytes.size * 2) {
        for (byte in bytes) {
            val x = byte.toInt() and 255
            append(HEX[x ushr 4]); append(HEX[x and 15])
        }
    }
    fun unhex(value: String): ByteArray {
        require(value.length % 2 == 0 && value.all { it in "0123456789abcdef" })
        return ByteArray(value.length/2) { value.substring(it*2,it*2+2).toInt(16).toByte() }
    }
    internal fun be(value: ULong, count: Int): ByteArray = ByteArray(count) { (value shr ((count-it-1)*8)).toByte() }
    internal fun uint(bytes: ByteArray, offset: Int, count: Int): ULong = (offset until offset+count).fold(0uL) { acc, i -> (acc shl 8) or (bytes[i].toInt() and 255).toULong() }
}
