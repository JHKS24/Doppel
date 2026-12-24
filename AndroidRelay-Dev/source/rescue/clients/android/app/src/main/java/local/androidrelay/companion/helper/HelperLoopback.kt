package local.androidrelay.companion.helper

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

internal enum class HelperSignInFailure { CANCELLED, DENIED, TIMED_OUT, STATE_MISMATCH, INVALID_GRANT, INVALID_CLIENT, ID_TOKEN_INVALID, OFFLINE, SERVER_UNAVAILABLE, STORE_ERROR }
internal class HelperSignInException(val code:HelperSignInFailure):Exception(code.name)

internal class HelperLoopback(private val now:()->Long=System::currentTimeMillis) {
    private val server=ServerSocket(0,1,InetAddress.getByName("127.0.0.1")).apply {soTimeout=500}
    val redirectURI="http://127.0.0.1:${server.localPort}/auth/callback"
    val expiresAt=now()+300_000
    @Volatile private var cancelled=false
    fun cancel() {cancelled=true;server.close()}
    suspend fun await(state:String):Map<String,String> = withContext(Dispatchers.IO) {
        try {
            while (!cancelled && now()<expiresAt) {
                val socket=try {server.accept()} catch (_:SocketTimeoutException) {continue}
                val peer=socket
                try {
                    peer.soTimeout=3000
                    if (!peer.inetAddress.isLoopbackAddress || peer.localAddress.hostAddress!="127.0.0.1") continue
                    val input=peer.getInputStream()
                    val line=StringBuilder()
                    while (line.length<8192) {
                        val byte=input.read()
                        if (byte<0 || byte==10) break
                        if (byte!=13) line.append(byte.toChar())
                    }
                    val parts=line.toString().split(' ')
                    val uri=runCatching {URI(parts.getOrNull(1) ?: "")}.getOrNull()
                    if (parts.size!=3 || parts[0]!="GET" || uri?.isAbsolute!=false || uri.rawAuthority!=null ||
                        uri.path!="/auth/callback" || uri.rawFragment!=null) {
                        answer(peer,"404 Not Found","Not found");continue
                    }
                    val values=uri.rawQuery.orEmpty().split('&').filter {it.isNotEmpty()}.associate {part->
                        val pair=part.split('=',limit=2)
                        URLDecoder.decode(pair[0],"UTF-8") to URLDecoder.decode(pair.getOrElse(1){""},"UTF-8")
                    }
                    if (values["state"]!=state) {answer(peer,"400 Bad Request","로그인을 마치지 못했어요. Doppel에서 다시 해 주세요.<br>Sign-in did not finish. Try again in Doppel.");throw HelperSignInException(HelperSignInFailure.STATE_MISMATCH)}
                    answer(peer,"200 OK","Doppel로 돌아가세요.<br>Return to Doppel.")
                    return@withContext values
                } finally {peer.close()}
            }
            throw HelperSignInException(if (cancelled) HelperSignInFailure.CANCELLED else HelperSignInFailure.TIMED_OUT)
        } catch (_:SocketException) {throw HelperSignInException(if (cancelled) HelperSignInFailure.CANCELLED else HelperSignInFailure.SERVER_UNAVAILABLE)}
        finally {server.close()}
    }
    private fun answer(peer:java.net.Socket,status:String,message:String) {
        val body="<!doctype html><meta charset=\"utf-8\"><p>$message</p>".toByteArray(StandardCharsets.UTF_8)
        val head="HTTP/1.1 $status\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        peer.getOutputStream().write(head.toByteArray(StandardCharsets.US_ASCII)+body)
    }
}
