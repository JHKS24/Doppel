package local.androidrelay.companion.helper

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.collect
import org.json.JSONObject
import java.io.ByteArrayOutputStream

internal object HelperKeyValidation {
    suspend fun check(http:HelperTransport,key:String,work:HelperInferenceWorkers.Work?=null):Pair<Int?,Int?> {
        val registration=work ?: currentCoroutineContext()[HelperInferenceWorkers.Work]
        suspend fun checkCancellation() {currentCoroutineContext().ensureActive();registration?.check()}
        return try {
            checkCancellation()
            val response=http.open(HelperHttpRequest("https://api.openai.com/v1/models","GET",authorization="Bearer "+key))
            registration?.attach(response.cancel)
            val bytes=ByteArrayOutputStream()
            try {
                checkCancellation()
                response.bytes.collect {checkCancellation();bytes.write(it);if (bytes.size()>4*1024*1024) throw HelperFailure(HelperError.TOO_LARGE)}
                checkCancellation()
            } finally {response.cancel()}
            if (response.status==200) {
                val count=runCatching {JSONObject(bytes.toString("UTF-8")).getJSONArray("data").length()}.getOrNull()
                if (count==null) null to null else 200 to count
            } else response.status to null
        } catch (e:CancellationException) {throw e}
        catch (_:Exception) {checkCancellation();null to null}
    }
}
