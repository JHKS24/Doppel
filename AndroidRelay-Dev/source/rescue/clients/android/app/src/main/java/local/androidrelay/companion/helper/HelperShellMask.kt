package local.androidrelay.companion.helper

internal enum class HelperShellKnownKind(val wire:String,val label:String) {
    DEVICE("device","[기기 이름]"), ACCOUNT("account","[계정]"), USER("user","[사용자 이름]"), DEVICE_ID("deviceID","[기기 ID]")
}
internal data class HelperShellKnownLiteral(val kind:HelperShellKnownKind,val value:String)
internal data class HelperShellMaskToken(val text:String,val atomic:Boolean=false)

internal class HelperShellMask(private val hiddenRanges:List<IntRange>,known:List<HelperShellKnownLiteral> = emptyList()) {
    private val known=known.filter {it.value.codePointCount(0,it.value.length)>=3}.sortedWith {a,b->
        val left=a.value.codePoints().toArray();val right=b.value.codePoints().toArray()
        if(left.size!=right.size) right.size.compareTo(left.size)
        else {
            var result=0
            for(index in left.indices) {result=left[index].compareTo(right[index]);if(result!=0) break}
            if(result!=0) result else a.kind.ordinal.compareTo(b.kind.ordinal)
        }
    }
    fun mask(text:String)=tokens(text).joinToString("") {it.text}
    fun mask(bytes:ByteArray)=mask(decodeUTF8(bytes))
    fun label(command:String):String {
        val tokens=tokens(command).map {when(it.text) {"\t"->HelperShellMaskToken("\\t",true);"\n"->HelperShellMaskToken("\\n",true);else->it}}
        val text=tokens.joinToString("") {it.text}
        if(text.toByteArray(Charsets.UTF_8).size<=256) return text
        val suffix=" [줄임]";val budget=256-suffix.toByteArray(Charsets.UTF_8).size
        val result=StringBuilder();var used=0
        for(token in tokens) {
            val size=token.text.toByteArray(Charsets.UTF_8).size
            if(used+size>budget) break
            result.append(token.text);used+=size
        }
        return result.append(suffix).toString()
    }
    private fun replace(tokens:List<HelperShellMaskToken>,pattern:String,fold:Boolean=false,transform:(String,IntRange)->List<HelperShellMaskToken>?):List<HelperShellMaskToken> {
        val regex=Regex(pattern)
        return coalesce(tokens.flatMap {token->
            if(token.atomic) listOf(token) else {
                val searched=if(fold) asciiFold(token.text) else token.text
                val result=mutableListOf<HelperShellMaskToken>();var position=0
                for(match in regex.findAll(searched)) {
                    if(match.range.first>position) result+=HelperShellMaskToken(token.text.substring(position,match.range.first))
                    val value=token.text.substring(match.range)
                    result+=transform(value,match.range) ?: listOf(HelperShellMaskToken(value))
                    position=match.range.last+1
                }
                if(position<token.text.length) result+=HelperShellMaskToken(token.text.substring(position))
                result
            }
        })
    }
    private data class IPv6Candidate(val range:IntRange,val body:String,val suffix:String,val bytes:List<Int>)
    private fun secrets(tokens:List<HelperShellMaskToken>,patterns:List<Pair<String,Boolean>>):List<HelperShellMaskToken> {
        val compiled=patterns.map {(pattern,fold)->Regex(pattern) to fold}
        return coalesce(tokens.flatMap {token->
            if(token.atomic) listOf(token) else {
                val folded=asciiFold(token.text)
                val ranges=compiled.flatMap {(regex,fold)->regex.findAll(if(fold) folded else token.text).map {it.range}.toList()}.sortedWith(compareBy<IntRange> {it.first}.thenByDescending {it.last})
                val merged=mutableListOf<IntRange>()
                for(range in ranges) {
                    val last=merged.lastOrNull()
                    if(last!=null && range.first<=last.last) merged[merged.lastIndex]=last.first..maxOf(last.last,range.last)
                    else merged+=range
                }
                val result=mutableListOf<HelperShellMaskToken>();var position=0
                for(range in merged) {
                    if(range.first>position) result+=HelperShellMaskToken(token.text.substring(position,range.first))
                    result+=HelperShellMaskToken("[비밀값 지움]",true);position=range.last+1
                }
                if(position<token.text.length) result+=HelperShellMaskToken(token.text.substring(position))
                result
            }
        })
    }
    private fun normalizeHomes(tokens:List<HelperShellMaskToken>):List<HelperShellMaskToken> {
        val names=labels.joinToString("|") {Regex.escape(it)}
        val regex=Regex("""/(?:Users|home)/(?:(?:$names)|[^/\x09-\x0D ])+/""")
        val text=tokens.joinToString("") {it.text};val matches=regex.findAll(text).toList()
        if(matches.isEmpty()) return tokens
        val result=mutableListOf<HelperShellMaskToken>();var index=0;var offset=0;var position=0
        fun consume(until:Int,copy:Boolean) {
            while(position<until) {
                val token=tokens[index];val count=minOf(until-position,token.text.length-offset)
                if(copy) result+=HelperShellMaskToken(token.text.substring(offset,offset+count),token.atomic)
                position+=count;offset+=count
                if(offset==token.text.length) {index++;offset=0}
            }
        }
        for(match in matches) {consume(match.range.first,true);consume(match.range.last+1,false);result+=HelperShellMaskToken("~/")}
        consume(text.length,true)
        return coalesce(result)
    }
    private fun ipv6Candidates(text:String):List<IPv6Candidate> {
        val pattern="""(?<![A-Za-z0-9_:])(?:[0-9A-Fa-f]*:){2,}[0-9A-Fa-f:.]*(?:%[A-Za-z0-9_.-]+)?(?![A-Za-z0-9_:])"""
        return Regex(pattern).findAll(text).mapNotNull {match->
            val parts=match.value.split('%',limit=2)
            val zone=if(parts.size==2) "%"+parts[1] else ""
            var body=if(zone.isEmpty()) parts[0].trimEnd('.') else parts[0]
            var suffix=zone;var bytes=HelperShellAddress.parseIPv6(body)
            if(bytes==null) {
                val dot=body.lastIndexOf('.')
                if(dot>=0 && body.substring(dot+1).let {it.isNotEmpty() && it.all {digit->digit in '0'..'9'}}) {
                    suffix=body.substring(dot)+suffix
                    body=body.substring(0,dot)
                    bytes=HelperShellAddress.parseIPv6(body)
                }
            }
            IPv6Candidate(match.range.first until match.range.first+body.length+suffix.length,body,suffix,bytes ?: return@mapNotNull null)
        }.toList()
    }
    internal fun tokens(input:String):List<HelperShellMaskToken> {
        val normalized=buildString {input.codePoints().forEach {appendCodePoint(if(it in 0xd800..0xdfff) 0xfffd else it)}}
        var tokens=listOf(HelperShellMaskToken(normalized))
        tokens=replace(tokens,labels.joinToString("|") {Regex.escape(it)}) {text,_->listOf(HelperShellMaskToken(text,true))}
        val secrets=listOf(
            """authorization[ \t]*:[ \t]*bearer[ \t]+[^\x09-\x0D \"'<>]+""" to true,
            """(?<![a-z0-9_])(?:authorizationtoken|encryptionkey|pairingkey|pairingtoken)(?![a-z0-9_])[ \t]*[\"']?[ \t]*[:=][ \t]*[\"']?[^\x09-\x0D \"',}\]]+""" to true,
            """sk-[a-z0-9_-]{8,}""" to true,
            """(?<![A-Za-z0-9+/_=-])[A-Za-z0-9+/_-]{33,}={0,2}(?![A-Za-z0-9+/_=-])""" to false,
            """(?s)-----BEGIN ([A-Z0-9 ]*(?:PRIVATE KEY|CERTIFICATE))-----.*?-----END \1-----""" to false
        )
        tokens=this.secrets(tokens,secrets)
        for(literal in known) tokens=replace(tokens,Regex.escape(asciiFold(literal.value)),true) {_,_->listOf(HelperShellMaskToken(literal.kind.label,true))}
        tokens=replace(tokens,"""(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{1,2}:){5}[0-9A-Fa-f]{1,2}(?![0-9A-Fa-f:])""") {_,_->listOf(HelperShellMaskToken("[MAC]",true))}
        tokens=replace(tokens,"""(?<![0-9])(?:\+82[ -]?10|010)[ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])""") {_,_->listOf(HelperShellMaskToken("[전화]",true))}
        tokens=replace(tokens,"""(?:(?<![A-Za-z0-9._%+-])|\G)[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}""") {_,_->listOf(HelperShellMaskToken("[이메일]",true))}
        tokens=tokens.flatMap {token->
            if(token.atomic) listOf(token) else {
                val protected=ipv6Candidates(token.text).map {it.range}
                replace(listOf(token),"""(?<![0-9.])(?:[0-9]+\.){3}[0-9]+(?:\.[0-9]+)?(?![0-9]|\.[0-9])""") {text,range->
                    if(protected.any {it.first<=range.last && range.first<=it.last}) return@replace null
                    val parts=text.split('.');val octets=parts.take(4)
                    val bytes=octets.mapNotNull {it.toIntOrNull()?.takeIf {value->value in 0..255}}
                    val hasLeadingZero=octets.any {it.length>1 && it.startsWith('0')}
                    if(bytes.size!=4 || !hasLeadingZero && HelperShellAddress.keepsIPv4(bytes)) null
                    else listOf(HelperShellMaskToken("[공인IP]",true),HelperShellMaskToken(if(parts.size==5) "."+parts[4] else ""))
                }
            }
        }
        tokens=tokens.flatMap {token->
            if(token.atomic) listOf(token) else {
                val result=mutableListOf<HelperShellMaskToken>();var position=0
                for(candidate in ipv6Candidates(token.text)) {
                    if(candidate.range.first>position) result+=HelperShellMaskToken(token.text.substring(position,candidate.range.first))
                    val label=HelperShellAddress.ipv6Label(candidate.bytes)
                    if(label==null) result+=HelperShellMaskToken(token.text.substring(candidate.range))
                    else {result+=HelperShellMaskToken(label,true);if(candidate.suffix.isNotEmpty()) result+=HelperShellMaskToken(candidate.suffix)}
                    position=candidate.range.last+1
                }
                if(position<token.text.length) result+=HelperShellMaskToken(token.text.substring(position))
                result
            }
        }
        tokens=normalizeHomes(coalesce(tokens))
        tokens=replace(tokens,"""(?<![A-Za-z0-9_])(?:com|org|net|io|local)\.[A-Za-z0-9_]+(?:\.[A-Za-z0-9_${'$'}]+)+(?![A-Za-z0-9_])""") {text,_->
            if(listOf("local.androidrelay.","com.android.","com.apple.").any {text.startsWith(it)}) null else listOf(HelperShellMaskToken("[앱]",true))
        }
        tokens=tokens.flatMap {token->
            if(token.atomic) listOf(token) else token.text.codePoints().toArray().map {point->
                if(hiddenRanges.any {point in it}) HelperShellMaskToken("\\u{"+point.toString(16).uppercase().padStart(4,'0')+"}",true)
                else HelperShellMaskToken(String(Character.toChars(point)))
            }
        }
        return protectEscapes(tokens)
    }
    companion object {
        internal val labels=listOf("[비밀값 지움]","[기기 이름]","[계정]","[사용자 이름]","[기기 ID]","[MAC]","[전화]","[이메일]","[공인IP]","[IPv6 링크]","[IPv6 사설]","[앱]")
        internal fun asciiFold(text:String)=buildString {for(char in text) append(if(char in 'A'..'Z') char+32 else char)}
        fun decodeUTF8(bytes:ByteArray):String {
            val output=StringBuilder();var index=0
            while(index<bytes.size) {
                val first=bytes[index++].toInt() and 255
                if(first<0x80) {output.append(first.toChar());continue}
                val count:Int;var value:Int
                when(first) {
                    in 0xc2..0xdf->{count=1;value=first and 0x1f}
                    in 0xe0..0xef->{count=2;value=first and 0xf}
                    in 0xf0..0xf4->{count=3;value=first and 7}
                    else->{output.append('\ufffd');continue}
                }
                var consumed=0
                for(part in 0 until count) {
                    if(index>=bytes.size) break
                    val next=bytes[index].toInt() and 255
                    val lower=if(part==0 && first==0xe0) 0xa0 else if(part==0 && first==0xf0) 0x90 else 0x80
                    val upper=if(part==0 && first==0xed) 0x9f else if(part==0 && first==0xf4) 0x8f else 0xbf
                    if(next !in lower..upper) break
                    value=(value shl 6) or (next and 0x3f);index++;consumed++
                }
                output.appendCodePoint(if(consumed==count) value else 0xfffd)
            }
            return output.toString()
        }
        private fun coalesce(tokens:List<HelperShellMaskToken>):List<HelperShellMaskToken> {
            val result=mutableListOf<HelperShellMaskToken>();val pending=StringBuilder()
            for(token in tokens) {
                if(token.text.isEmpty()) continue
                if(token.atomic) {
                    if(pending.isNotEmpty()) {result+=HelperShellMaskToken(pending.toString());pending.setLength(0)}
                    result+=token
                } else pending.append(token.text)
            }
            if(pending.isNotEmpty()) result+=HelperShellMaskToken(pending.toString())
            return result
        }
        private fun protectEscapes(tokens:List<HelperShellMaskToken>):List<HelperShellMaskToken> {
            val result=mutableListOf<HelperShellMaskToken>();var index=0
            while(index<tokens.size) {
                val token=tokens[index]
                if(!token.atomic && token.text=="\\" && index+1<tokens.size && !tokens[index+1].atomic) {
                    val next=tokens[index+1].text
                    if(next in listOf("t","n","r","b","f","\\","\"","'")) {result+=HelperShellMaskToken("\\"+next,true);index+=2;continue}
                    if(next=="u" && index+2<tokens.size && tokens[index+2].text=="{") {
                        var end=index+3
                        while(end<tokens.size && end-index<=8 && !tokens[end].atomic && tokens[end].text.length==1 && tokens[end].text[0].let {it in '0'..'9' || it in 'A'..'F' || it in 'a'..'f'}) end++
                        if(end-index-3 in 4..6 && end<tokens.size && tokens[end].text=="}") {result+=HelperShellMaskToken(tokens.subList(index,end+1).joinToString("") {it.text},true);index=end+1;continue}
                    }
                }
                result+=token;index++
            }
            return result
        }
    }
}
