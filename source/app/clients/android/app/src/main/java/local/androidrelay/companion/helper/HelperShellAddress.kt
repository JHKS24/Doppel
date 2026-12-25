package local.androidrelay.companion.helper

internal object HelperShellAddress {
    fun parseIPv4(text:String):List<Int>? {
        val parts=text.split('.')
        if(parts.size!=4) return null
        val result=mutableListOf<Int>()
        for(part in parts) {
            if(part.isEmpty() || part.length>3 || (part.length>1 && part[0]=='0') || part.any {it !in '0'..'9'}) return null
            val value=part.toIntOrNull() ?: return null
            if(value>255) return null
            result+=value
        }
        return result
    }
    fun parseIPv6(text:String):List<Int>? {
        if(text.isEmpty() || text.any {it !in '0'..'9' && it !in 'a'..'f' && it !in 'A'..'F' && it!=':' && it!='.'}) return null
        val halves=text.split("::")
        if(halves.size>2) return null
        fun groups(part:String,final:Boolean):List<Int>? {
            if(part.isEmpty()) return emptyList()
            val pieces=part.split(':');val result=mutableListOf<Int>()
            for((index,piece) in pieces.withIndex()) {
                if('.' in piece) {
                    if(!final || index!=pieces.lastIndex) return null
                    val v4=parseIPv4(piece) ?: return null
                    result+=listOf((v4[0] shl 8) or v4[1],(v4[2] shl 8) or v4[3])
                } else {
                    if(piece.isEmpty() || piece.length>4) return null
                    result+=piece.toIntOrNull(16) ?: return null
                }
            }
            return result
        }
        val left=groups(halves[0],halves.size==1) ?: return null
        val words=if(halves.size==2) {
            val right=groups(halves[1],true) ?: return null
            if(left.size+right.size>=8) return null
            left+List(8-left.size-right.size) {0}+right
        } else {if(left.size!=8) return null;left}
        return words.flatMap {listOf(it shr 8,it and 255)}
    }
    fun canonicalIPv4(text:String)=parseIPv4(text)?.joinToString(".")
    fun canonicalIPv6(text:String):String? {
        val bytes=parseIPv6(text) ?: return null
        if(isMappedIPv4(bytes)) return "::ffff:"+bytes.takeLast(4).joinToString(".")
        val words=(0 until 16 step 2).map {(bytes[it] shl 8) or bytes[it+1]}
        var bestStart=-1;var bestCount=1;var index=0
        while(index<words.size) {
            if(words[index]!=0) {index++;continue}
            val start=index
            while(index<words.size && words[index]==0) index++
            if(index-start>bestCount) {bestStart=start;bestCount=index-start}
        }
        val parts=words.map {it.toString(16)}
        return if(bestStart<0) parts.joinToString(":") else parts.take(bestStart).joinToString(":")+"::"+parts.drop(bestStart+bestCount).joinToString(":")
    }
    fun isCanonicalNumericAddress(text:String)=canonicalIPv4(text)==text || canonicalIPv6(text)==text
    internal fun isMappedIPv4(bytes:List<Int>)=bytes.size==16 && bytes.take(10).all {it==0} && bytes[10]==255 && bytes[11]==255
    internal fun keepsIPv4(bytes:List<Int>):Boolean {
        if(bytes.size!=4) return false
        val (a,b,c)=bytes
        return a==0 || a==10 || a==127 || a>=224 || (a==100 && b in 64..127) || (a==169 && b==254)
            || (a==172 && b in 16..31) || (a==192 && b==168) || (a==192 && b==0 && (c==0 || c==2))
            || (a==198 && (b==18 || b==19)) || (a==198 && b==51 && c==100) || (a==203 && b==0 && c==113)
    }
    internal fun ipv6Label(bytes:List<Int>):String? {
        if(isMappedIPv4(bytes)) return if(keepsIPv4(bytes.takeLast(4))) null else "[공인IP]"
        if(bytes.all {it==0} || (bytes.take(15).all {it==0} && bytes[15]==1) || bytes[0]==255 || bytes.take(4)==listOf(0x20,0x01,0x0d,0xb8)) return null
        if(bytes[0]==0xfe && (bytes[1] and 0xc0)==0x80) return "[IPv6 링크]"
        if((bytes[0] and 0xfe)==0xfc) return "[IPv6 사설]"
        return "[공인IP]"
    }
}
