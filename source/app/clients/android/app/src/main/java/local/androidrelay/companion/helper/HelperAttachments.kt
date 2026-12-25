package local.androidrelay.companion.helper

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.net.Uri
import android.provider.OpenableColumns
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.roundToInt

internal enum class HelperAttachmentKind { IMAGE, TEXT, FILE }
internal enum class HelperAttachmentRedaction { APPLIED_TO_TEXT, UNAVAILABLE_FOR_IMAGE, UNAVAILABLE_FOR_BINARY_FILE }

internal data class HelperAttachmentAvailability(val ready:Boolean, val code:String?=null, val reason:String?=null)
internal data class HelperAttachmentPreview(val imageBytes:ByteArray?=null,val text:String?=null)
internal data class HelperAttachmentDescriptor(
    val id:String,val conversationID:String,val turnID:String,val name:String,val kind:HelperAttachmentKind,
    val sourceBytes:Int,val preparedBytes:Int,val pixelWidth:Int?,val pixelHeight:Int?,
    val preview:HelperAttachmentPreview,val redaction:HelperAttachmentRedaction,
    val availability:HelperAttachmentAvailability=HelperAttachmentAvailability(true)
) {
    fun withAvailability(value:HelperAttachmentAvailability)=copy(availability=value)
}

internal sealed class HelperAttachmentPayload {
    data class Image(val filename:String,val mimeType:String,val data:ByteArray,val width:Int,val height:Int):HelperAttachmentPayload()
    data class Text(val filename:String,val text:String):HelperAttachmentPayload()
    data class FileInput(val filename:String,val mimeType:String,val data:ByteArray):HelperAttachmentPayload()
}

internal data class HelperAttachmentAddition(val attachment:HelperAttachmentDescriptor,val redactor:HelperRedactor)

internal class HelperAttachmentFailure(val code:String,val reason:String):Exception(reason) {
    companion object {
        val EMPTY=HelperAttachmentFailure("attachment_empty","파일에 보낼 내용이 없어요.")
        val UNREADABLE=HelperAttachmentFailure("attachment_unreadable","파일을 읽지 못했어요.")
        val UNSUPPORTED=HelperAttachmentFailure("attachment_unsupported","이 파일 형식은 도우미에게 보낼 수 없어요.")
        val INVALID_IMAGE=HelperAttachmentFailure("attachment_invalid_image","이미지 파일을 읽지 못했어요.")
        val IMAGE_TOO_LARGE=HelperAttachmentFailure("attachment_image_too_large","이미지 크기가 너무 커요.")
        val TEXT_TOO_LARGE=HelperAttachmentFailure("attachment_text_too_large","텍스트 파일이 너무 커요.")
        val FILE_TOO_LARGE=HelperAttachmentFailure("attachment_file_too_large","파일이 너무 커요.")
        val INVALID_TEXT=HelperAttachmentFailure("attachment_invalid_text","UTF-8 텍스트 파일만 보낼 수 있어요.")
        val TURN_TOO_LARGE=HelperAttachmentFailure("attachment_turn_too_large","질문에 첨부한 파일의 전체 크기가 너무 커요.")
        val NOT_FOUND=HelperAttachmentFailure("attachment_not_found","첨부 파일을 찾지 못했어요.")
        val STORE=HelperAttachmentFailure("attachment_store_failed","첨부 파일을 저장하지 못했어요.")
        val MODEL=HelperAttachmentFailure("attachment_model_unsupported","선택한 모델은 사진이나 파일을 받을 수 없어요.")
        val PEER=HelperAttachmentFailure("attachment_peer_unsupported","연결된 Mac을 업데이트하거나 이 기기의 AI 연결을 선택해야 첨부 파일을 보낼 수 있어요.")
    }
}

internal object HelperAttachmentSupport {
    fun validate(model:String) {if(listOf("gpt-4o","gpt-4.1","gpt-5","gpt-6").none(model::startsWith)) throw HelperAttachmentFailure.MODEL}
    fun availability(model:String)=try {validate(model);HelperAttachmentAvailability(true)}
        catch(failure:HelperAttachmentFailure) {HelperAttachmentAvailability(false,failure.code,failure.reason)}
}

internal object HelperAttachmentReference {
    const val ID_KEY="_doppel_attachment_id"
    const val ESTIMATED_TOKENS_KEY="_doppel_estimated_tokens"
    fun annotated(part:JSONObject,id:String,estimatedTokens:Long?=null)=part.apply {
        put(ID_KEY,id);estimatedTokens?.let {put(ESTIMATED_TOKENS_KEY,it)}
    }
    fun providerCopy(value:Any?):Any?=when(value) {
        is JSONObject->JSONObject().also {out->value.keys().forEach {key->
            if(key!=ID_KEY && key!=ESTIMATED_TOKENS_KEY) out.put(key,providerCopy(value.get(key)))
        }}
        is JSONArray->JSONArray(value.values().map(::providerCopy))
        else->value
    }
    fun redactedProviderInput(value:Any,redactor:HelperRedactor,known:Map<String,String> = emptyMap()):Any {
        fun stripped(item:Any?):Any?=when(item) {
            is JSONObject->JSONObject().also {out->item.keys().forEach {key->
                if(key!=ID_KEY && key!=ESTIMATED_TOKENS_KEY) out.put(key,stripped(item.get(key)))
            }}
            is JSONArray->JSONArray(item.values().map(::stripped))
            else->item
        }
        fun restoring(original:Any?,masked:Any?):Any?=when {
            original is JSONObject && masked is JSONObject->masked.copy().also {out->
                listOf(ID_KEY,ESTIMATED_TOKENS_KEY).forEach {key->if(original.has(key)) out.put(key,original.get(key))}
                original.keys().forEach {key->if(key!=ID_KEY && key!=ESTIMATED_TOKENS_KEY && out.has(key)) out.put(key,restoring(original.get(key),out.get(key)))}
            }
            original is JSONArray && masked is JSONArray && original.length()==masked.length()->JSONArray((0 until original.length()).map {restoring(original.get(it),masked.get(it))})
            else->masked
        }
        return restoring(value,redactor.redactProviderInput(stripped(value)!!,known))!!
    }
    fun storageCopy(value:Any?):Any?=when(value) {
        is JSONObject->if(value.has(ID_KEY)) JSONObject().apply {
            put("type",value.optString("type","input_file"));put(ID_KEY,value.getString(ID_KEY))
            listOf("filename","detail",ESTIMATED_TOKENS_KEY).forEach {key->if(value.has(key)) put(key,value.get(key))}
        } else JSONObject().also {out->value.keys().forEach {key->out.put(key,storageCopy(value.get(key)))}}
        is JSONArray->JSONArray(value.values().map(::storageCopy))
        else->value
    }
}

internal data class HelperPreparedImage(
    val data:ByteArray,val preview:ByteArray,val width:Int,val height:Int,
    val sourceWidth:Int,val sourceHeight:Int,val mimeType:String="image/jpeg",val filenameExtension:String="jpg")

internal fun interface HelperAttachmentImagePreparer { fun prepare(data:ByteArray):HelperPreparedImage }

internal class HelperAndroidAttachmentImagePreparer:HelperAttachmentImagePreparer {
    override fun prepare(data:ByteArray):HelperPreparedImage {
        if(data.isEmpty()) throw HelperAttachmentFailure.EMPTY
        if(data.size>MAXIMUM_INPUT_BYTES) throw HelperAttachmentFailure.FILE_TOO_LARGE
        var sourceWidth=0;var sourceHeight=0
        val bitmap=try {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) {decoder,info,_ ->
                sourceWidth=info.size.width;sourceHeight=info.size.height
                val pixels=sourceWidth.toLong()*sourceHeight.toLong()
                if(sourceWidth<=0 || sourceHeight<=0 || sourceWidth>MAXIMUM_SOURCE_EDGE || sourceHeight>MAXIMUM_SOURCE_EDGE || pixels>MAXIMUM_SOURCE_PIXELS)
                    throw HelperAttachmentFailure.IMAGE_TOO_LARGE
                val scale=minOf(1.0, LARGEST_EDGE.toDouble()/maxOf(sourceWidth,sourceHeight))
                decoder.setTargetSize(maxOf(1,(sourceWidth*scale).roundToInt()),maxOf(1,(sourceHeight*scale).roundToInt()))
                decoder.allocator=ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } catch(failure:HelperAttachmentFailure) {throw failure}
        catch(_:OutOfMemoryError) {throw HelperAttachmentFailure.IMAGE_TOO_LARGE}
        catch(_:Exception) {throw HelperAttachmentFailure.INVALID_IMAGE}
        try {
            val candidates=listOf(2048 to 88,2048 to 78,1600 to 82,1280 to 80,1024 to 78)
            var prepared:Triple<ByteArray,Int,Int>?=null
            for((edge,quality) in candidates) {
                val encoded=jpeg(bitmap,edge,quality)
                if(encoded.first.size<=MAXIMUM_OUTPUT_BYTES) {prepared=Triple(encoded.first,encoded.second.first,encoded.second.second);break}
            }
            val result=prepared ?: throw HelperAttachmentFailure.IMAGE_TOO_LARGE
            val preview=jpeg(bitmap,PREVIEW_EDGE,72).first
            return HelperPreparedImage(result.first,preview,result.second,result.third,sourceWidth,sourceHeight)
        } catch(_:OutOfMemoryError) {throw HelperAttachmentFailure.IMAGE_TOO_LARGE}
        finally {bitmap.recycle()}
    }
    private fun jpeg(input:Bitmap,maximumEdge:Int,quality:Int):Pair<ByteArray,Pair<Int,Int>> {
        val scale=minOf(1.0,maximumEdge.toDouble()/maxOf(input.width,input.height))
        val width=maxOf(1,(input.width*scale).roundToInt());val height=maxOf(1,(input.height*scale).roundToInt())
        val scaled=if(width==input.width && height==input.height) input else Bitmap.createScaledBitmap(input,width,height,true)
        val flattened=Bitmap.createBitmap(width,height,Bitmap.Config.ARGB_8888)
        Canvas(flattened).apply {drawColor(Color.WHITE);drawBitmap(scaled,0f,0f,null)}
        if(scaled!==input) scaled.recycle()
        return try {
            val output=ByteArrayOutputStream()
            if(!flattened.compress(Bitmap.CompressFormat.JPEG,quality,output)) throw HelperAttachmentFailure.INVALID_IMAGE
            output.toByteArray() to (width to height)
        } finally {flattened.recycle()}
    }
    companion object {
        const val MAXIMUM_INPUT_BYTES=32*1024*1024
        const val MAXIMUM_SOURCE_EDGE=30_000
        const val MAXIMUM_SOURCE_PIXELS=120_000_000L
        const val MAXIMUM_OUTPUT_BYTES=4*1024*1024
        const val LARGEST_EDGE=2_048
        const val PREVIEW_EDGE=256
    }
}

internal data class HelperAttachmentSourceData(val data:ByteArray,val name:String,val mimeType:String?)
internal fun interface HelperAttachmentURIReader { fun read(uri:String,maximumBytes:Int):HelperAttachmentSourceData }

internal class HelperContentResolverAttachmentReader(private val resolver:ContentResolver):HelperAttachmentURIReader {
    override fun read(uri:String,maximumBytes:Int):HelperAttachmentSourceData {
        val parsed=runCatching {Uri.parse(uri)}.getOrElse {throw HelperAttachmentFailure.UNREADABLE}
        var name:String?=null
        runCatching {resolver.query(parsed,arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)?.use {cursor->
            if(cursor.moveToFirst()) name=cursor.getString(0)
        }}
        return try {
            val stream=resolver.openInputStream(parsed) ?: throw HelperAttachmentFailure.UNREADABLE
            val bytes=stream.use {readBounded(it,maximumBytes)}
            HelperAttachmentSourceData(bytes,name ?: "attachment",resolver.getType(parsed))
        } catch(failure:HelperAttachmentFailure) {throw failure}
        catch(_:Exception) {throw HelperAttachmentFailure.UNREADABLE}
    }
    private fun readBounded(input:InputStream,maximum:Int):ByteArray {
        val output=ByteArrayOutputStream();val buffer=ByteArray(16*1024)
        while(true) {
            val count=input.read(buffer);if(count<0) break
            if(output.size()+count>maximum) throw HelperAttachmentFailure.FILE_TOO_LARGE
            output.write(buffer,0,count)
        }
        return output.toByteArray()
    }
}

internal data class HelperAttachmentPolicy(
    val maximumTextBytes:Int=40*1024*1024,val maximumFileBytes:Int=40*1024*1024,
    val maximumPreparedBytesPerTurn:Int=40*1024*1024) {
    companion object {
        val TEXT_EXTENSIONS=setOf("asm","astro","awk","bat","c","cc","clj","cljs","cmake","conf","cpp","cs","css","cxx","dart","def","dic","diff","dockerfile",
            "eex","el","eml","erb","erl","ex","exs","go","gradle","graphql","groovy","h","hbs","hcl","hh","hs","htm","html","ics","ifb","in","ini","java","js","json","json5","jsx","kt","ksh","kts","less","liquid","list","log","lua","markdown",
            "md","mht","mhtml","mime","mjs","m","mm","mustache","nws","ndjson","patch","php","pl","properties","proto","ps1","pug","py","r","rb","rst","rs","s","sass","scala","scss","sh","sql",
            "srt","swift","tex","text","toml","ts","tsx","twig","txt","vcf","vtt","xml","yaml","yml","zsh","csv","tsv")
        val BINARY_MIME_TYPES=mapOf("pdf" to "application/pdf","doc" to "application/msword","dot" to "application/msword",
            "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document","rtf" to "application/rtf",
            "odt" to "application/vnd.oasis.opendocument.text","ppt" to "application/vnd.ms-powerpoint","pot" to "application/vnd.ms-powerpoint",
            "ppa" to "application/vnd.ms-powerpoint","pps" to "application/vnd.ms-powerpoint","pwz" to "application/vnd.ms-powerpoint","wiz" to "application/vnd.ms-powerpoint",
            "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation","xls" to "application/vnd.ms-excel","xla" to "application/vnd.ms-excel",
            "xlb" to "application/vnd.ms-excel","xlc" to "application/vnd.ms-excel","xlm" to "application/vnd.ms-excel","xlt" to "application/vnd.ms-excel","xlw" to "application/vnd.ms-excel",
            "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet","pages" to "application/vnd.apple.pages",
            "key" to "application/vnd.apple.keynote","iif" to "application/x-iif")
    }
}

internal class HelperAttachmentStore(
    root:File,private val uriReader:HelperAttachmentURIReader?=null,
    private val imagePreparer:HelperAttachmentImagePreparer=HelperAndroidAttachmentImagePreparer(),
    private val policy:HelperAttachmentPolicy=HelperAttachmentPolicy(),
    private val makeID:()->String={UUID.randomUUID().toString().lowercase()}) {
    private val root=File(root,"attachments").also {if(!it.exists() && !it.mkdirs()) throw HelperAttachmentFailure.STORE}
    private val lock=Mutex()

    suspend fun addURI(uri:String,conversationID:String,turnID:String,redactor:HelperRedactor=HelperRedactor()):HelperAttachmentAddition=
        withContext(Dispatchers.IO) {lock.withLock {
            val source=(uriReader ?: throw HelperAttachmentFailure.UNREADABLE).read(uri,maxOf(policy.maximumFileBytes,HelperAndroidAttachmentImagePreparer.MAXIMUM_INPUT_BYTES))
            addLocked(source.data,source.name,source.mimeType,conversationID,turnID,redactor,false)
        }}

    suspend fun addImageBytes(data:ByteArray,name:String,conversationID:String,turnID:String):HelperAttachmentAddition=
        withContext(Dispatchers.IO) {lock.withLock {addLocked(data,name,"image/unknown",conversationID,turnID,HelperRedactor(),true)}}

    suspend fun add(data:ByteArray,name:String,mimeType:String?,conversationID:String,turnID:String,
                    redactor:HelperRedactor=HelperRedactor()):HelperAttachmentAddition=
        withContext(Dispatchers.IO) {lock.withLock {addLocked(data,name,mimeType,conversationID,turnID,redactor,false)}}

    suspend fun list(conversationID:String,turnID:String?=null):List<HelperAttachmentDescriptor> = withContext(Dispatchers.IO) {lock.withLock {
        val directory=conversationDirectory(conversationID,false)
        records(conversationID).filter {turnID==null || it.turnID==turnID}.map {descriptor(it,directory)}
    }}

    suspend fun payload(conversationID:String,attachmentID:String):HelperAttachmentPayload=withContext(Dispatchers.IO) {lock.withLock {
        val record=records(conversationID).firstOrNull {it.id==attachmentID} ?: throw HelperAttachmentFailure.NOT_FOUND
        payload(record,conversationDirectory(conversationID,false))
    }}

    private fun payload(record:Record,directory:File):HelperAttachmentPayload {
        val data=runCatching {File(directory,record.dataFilename).readBytes()}.getOrElse {throw HelperAttachmentFailure.STORE}
        return when(record.kind) {
            HelperAttachmentKind.IMAGE->HelperAttachmentPayload.Image(record.payloadFilename,record.mimeType,data,record.preparedWidth ?: 0,record.preparedHeight ?: 0)
            HelperAttachmentKind.TEXT->HelperAttachmentPayload.Text(record.payloadFilename,data.toString(Charsets.UTF_8))
            HelperAttachmentKind.FILE->HelperAttachmentPayload.FileInput(record.payloadFilename,record.mimeType,data)
        }
    }

    suspend fun providerParts(conversationID:String,attachmentIDs:List<String>,model:String):List<JSONObject> {
        if(attachmentIDs.isEmpty()) return emptyList()
        HelperAttachmentSupport.validate(model)
        if(attachmentIDs.distinct().size!=attachmentIDs.size) throw HelperAttachmentFailure.NOT_FOUND
        val loaded=withContext(Dispatchers.IO) {lock.withLock {
            val rows=records(conversationID).associateBy {it.id};val directory=conversationDirectory(conversationID,false)
            attachmentIDs.map {id->rows[id]?.let {it.estimatedTokens to payload(it,directory)} ?: throw HelperAttachmentFailure.NOT_FOUND}
        }}
        return attachmentIDs.zip(loaded) {id,(estimate,value)->when(value) {
            is HelperAttachmentPayload.Image->HelperAttachmentReference.annotated(obj("type" to "input_image","detail" to "high",
                "image_url" to "data:${value.mimeType};base64,${java.util.Base64.getEncoder().encodeToString(value.data)}"),id,estimate ?: 3_000)
            is HelperAttachmentPayload.Text->HelperAttachmentReference.annotated(
                obj("type" to "input_text","text" to "Doppel attachment: ${value.filename}\n${value.text}"),id)
            is HelperAttachmentPayload.FileInput->HelperAttachmentReference.annotated(obj("type" to "input_file","filename" to value.filename,
                "file_data" to "data:${value.mimeType};base64,${java.util.Base64.getEncoder().encodeToString(value.data)}").apply {
                    if(value.mimeType=="application/pdf") put("detail","high")
                },id,estimate ?: fileTokenEstimate(value.data,value.mimeType))
        }}
    }

    suspend fun remove(conversationID:String,attachmentID:String)=withContext(Dispatchers.IO) {lock.withLock {
        val rows=records(conversationID).toMutableList();val index=rows.indexOfFirst {it.id==attachmentID}
        if(index<0) throw HelperAttachmentFailure.NOT_FOUND
        val removed=rows.removeAt(index);val directory=conversationDirectory(conversationID,false)
        save(rows,conversationID);removeFiles(listOf(removed),directory)
    }}

    suspend fun deleteTurn(conversationID:String,turnID:String)=withContext(Dispatchers.IO) {lock.withLock {
        val all=records(conversationID);val removed=all.filter {it.turnID==turnID}
        if(removed.isNotEmpty()) {val directory=conversationDirectory(conversationID,false);save(all.filter {it.turnID!=turnID},conversationID);removeFiles(removed,directory)}
    }}

    suspend fun deleteConversation(conversationID:String)=withContext(Dispatchers.IO) {lock.withLock {
        val directory=conversationDirectory(conversationID,false)
        if(directory.exists() && !directory.deleteRecursively()) throw HelperAttachmentFailure.STORE
    }}

    suspend fun pruneOrphans(retaining:Map<String,Set<String>?>)=withContext(Dispatchers.IO) {lock.withLock {
        val retained=retaining.mapKeys {(conversationID,_)->conversationKey(conversationID)}
        val directories=root.listFiles()?.filter {it.isDirectory}.orEmpty()
        for(directory in directories) {
            val attachmentIDs=retained[directory.name]
            if(attachmentIDs==null && directory.name in retained) continue
            if(attachmentIDs.isNullOrEmpty()) {
                if(!directory.deleteRecursively()) throw HelperAttachmentFailure.STORE
                continue
            }
            val manifest=File(directory,"manifest.json")
            if(!manifest.exists()) {
                if(!directory.deleteRecursively()) throw HelperAttachmentFailure.STORE
                continue
            }
            val rows=runCatching {read(manifest)}.getOrNull() ?: continue
            val kept=rows.filter {it.id in attachmentIDs}
            if(kept.size!=rows.size) save(kept,directory)
            val referenced=(kept.flatMap {listOfNotNull(it.dataFilename,it.previewFilename)}+"manifest.json").toSet()
            directory.listFiles()?.filter {it.name !in referenced}?.forEach {if(!it.delete()) throw HelperAttachmentFailure.STORE}
        }
    }}

    private fun addLocked(data:ByteArray,rawName:String,mimeType:String?,conversationID:String,turnID:String,
                          redactor:HelperRedactor,forceImage:Boolean):HelperAttachmentAddition {
        if(data.isEmpty()) throw HelperAttachmentFailure.EMPTY
        val name=helperAttachmentName(rawName);val extension=name.substringAfterLast('.',"").lowercase()
        val kind=kind(data,extension,mimeType,forceImage);val id=makeID();val directory=conversationDirectory(conversationID,true)
        val payload:ByteArray;val preview:ByteArray?;val record:Record
        when(kind) {
            HelperAttachmentKind.IMAGE->{
                val image=imagePreparer.prepare(data);payload=image.data;preview=image.preview
                val stem=name.substringBeforeLast('.',name)
                record=Record(id,conversationID,turnID,name,kind,data.size,payload.size,image.sourceWidth,image.sourceHeight,
                    image.width,image.height,image.mimeType,helperAttachmentName("$stem.${image.filenameExtension}"),"$id.bin","$id.preview",null,HelperAttachmentRedaction.UNAVAILABLE_FOR_IMAGE,3_000)
            }
            HelperAttachmentKind.TEXT->{
                if(data.size>policy.maximumTextBytes) throw HelperAttachmentFailure.TEXT_TOO_LARGE
                var text=decodeUTF8(data) ?: throw HelperAttachmentFailure.INVALID_TEXT
                if('\u0000' in text) throw HelperAttachmentFailure.INVALID_TEXT
                text=text.removePrefix("\uFEFF");if(text.isEmpty()) throw HelperAttachmentFailure.EMPTY
                val masked=redactor.redact(text);payload=masked.toByteArray();preview=null
                record=Record(id,conversationID,turnID,name,kind,data.size,payload.size,null,null,null,null,"text/plain; charset=utf-8",name,"$id.bin",null,masked.take(600),HelperAttachmentRedaction.APPLIED_TO_TEXT,null)
            }
            HelperAttachmentKind.FILE->{
                if(data.size>policy.maximumFileBytes) throw HelperAttachmentFailure.FILE_TOO_LARGE
                payload=data;preview=null
                val binaryMIME=if(data.size>=5 && data.copyOfRange(0,5).contentEquals("%PDF-".toByteArray())) "application/pdf"
                    else HelperAttachmentPolicy.BINARY_MIME_TYPES[extension] ?: mimeType ?: "application/octet-stream"
                record=Record(id,conversationID,turnID,name,kind,data.size,data.size,null,null,null,null,binaryMIME,
                    name,"$id.bin",null,null,HelperAttachmentRedaction.UNAVAILABLE_FOR_BINARY_FILE,fileTokenEstimate(data,binaryMIME))
            }
        }
        val rows=records(conversationID).toMutableList();val turnRows=rows.filter {it.turnID==turnID}
        if(turnRows.sumOf {it.preparedBytes.toLong()}+payload.size>policy.maximumPreparedBytesPerTurn) throw HelperAttachmentFailure.TURN_TOO_LARGE
        try {
            File(directory,record.dataFilename).writeBytes(payload)
            if(preview!=null && record.previewFilename!=null) File(directory,record.previewFilename).writeBytes(preview)
            rows+=record;save(rows,conversationID)
        } catch(_:Exception) {File(directory,record.dataFilename).delete();record.previewFilename?.let {File(directory,it).delete()};throw HelperAttachmentFailure.STORE}
        return HelperAttachmentAddition(descriptor(record,directory),redactor)
    }

    private fun descriptor(record:Record,directory:File):HelperAttachmentDescriptor {
        val preview=record.previewFilename?.let {runCatching {File(directory,it).readBytes()}.getOrElse {throw HelperAttachmentFailure.STORE}}
        return HelperAttachmentDescriptor(record.id,record.conversationID,record.turnID,record.name,record.kind,record.sourceBytes,record.preparedBytes,
            record.pixelWidth,record.pixelHeight,HelperAttachmentPreview(preview,record.previewText),record.redaction)
    }

    private data class Record(
        val id:String,val conversationID:String,val turnID:String,val name:String,val kind:HelperAttachmentKind,
        val sourceBytes:Int,val preparedBytes:Int,val pixelWidth:Int?,val pixelHeight:Int?,val preparedWidth:Int?,val preparedHeight:Int?,
        val mimeType:String,val payloadFilename:String,val dataFilename:String,val previewFilename:String?,val previewText:String?,
        val redaction:HelperAttachmentRedaction,val estimatedTokens:Long?) {
        fun json()=JSONObject().put("id",id).put("conversationID",conversationID).put("turnID",turnID).put("name",name).put("kind",kind.name)
            .put("sourceBytes",sourceBytes).put("preparedBytes",preparedBytes).put("pixelWidth",pixelWidth ?: JSONObject.NULL)
            .put("pixelHeight",pixelHeight ?: JSONObject.NULL).put("preparedWidth",preparedWidth ?: JSONObject.NULL).put("preparedHeight",preparedHeight ?: JSONObject.NULL)
            .put("mimeType",mimeType).put("payloadFilename",payloadFilename).put("dataFilename",dataFilename)
            .put("previewFilename",previewFilename ?: JSONObject.NULL).put("previewText",previewText ?: JSONObject.NULL).put("redaction",redaction.name)
            .put("estimatedTokens",estimatedTokens ?: JSONObject.NULL)
        companion object {
            fun from(value:JSONObject)=Record(value.getString("id"),value.getString("conversationID"),value.getString("turnID"),value.getString("name"),
                HelperAttachmentKind.valueOf(value.getString("kind")),value.getInt("sourceBytes"),value.getInt("preparedBytes"),value.optIntOrNull("pixelWidth"),
                value.optIntOrNull("pixelHeight"),value.optIntOrNull("preparedWidth"),value.optIntOrNull("preparedHeight"),value.getString("mimeType"),
                value.getString("payloadFilename"),value.getString("dataFilename"),value.optStringOrNull("previewFilename"),value.optStringOrNull("previewText"),
                HelperAttachmentRedaction.valueOf(value.getString("redaction")),value.longOrNull("estimatedTokens"))
        }
    }

    private fun records(conversationID:String):List<Record> {
        val file=File(conversationDirectory(conversationID,false),"manifest.json");if(!file.exists()) return emptyList()
        return try {read(file)} catch(_:Exception) {throw HelperAttachmentFailure.STORE}
    }
    private fun read(manifest:File):List<Record> {
        val values=JSONArray(manifest.readText());return (0 until values.length()).map {Record.from(values.getJSONObject(it))}
    }
    private fun save(rows:List<Record>,conversationID:String)=save(rows,conversationDirectory(conversationID,true))
    private fun save(rows:List<Record>,directory:File) {
        val target=File(directory,"manifest.json");val temporary=File(directory,"manifest.tmp")
        try {
            java.io.FileOutputStream(temporary).use {it.write(JSONArray(rows.map {row->row.json()}).toString().toByteArray());it.fd.sync()}
            Files.move(temporary.toPath(),target.toPath(),StandardCopyOption.REPLACE_EXISTING,StandardCopyOption.ATOMIC_MOVE)
        }
        catch(_:Exception) {temporary.delete();throw HelperAttachmentFailure.STORE}
    }
    private fun removeFiles(rows:List<Record>,directory:File) {
        rows.flatMap {listOfNotNull(File(directory,it.dataFilename),it.previewFilename?.let {name->File(directory,name)})}
            .filter {it.exists()}.forEach {if(!it.delete()) throw HelperAttachmentFailure.STORE}
    }
    private fun conversationDirectory(conversationID:String,create:Boolean):File {
        val directory=File(root,conversationKey(conversationID));if(create && !directory.exists() && !directory.mkdirs()) throw HelperAttachmentFailure.STORE
        return directory
    }
    private fun kind(data:ByteArray,extension:String,mimeType:String?,forceImage:Boolean):HelperAttachmentKind {
        fun prefix(value:String,offset:Int=0)=data.size>=offset+value.length && data.copyOfRange(offset,offset+value.length).contentEquals(value.toByteArray())
        val imageMagic=(data.size>=4 && data[0]==0x89.toByte() && prefix("PNG",1)) || (data.size>=3 && data[0]==0xff.toByte() && data[1]==0xd8.toByte() && data[2]==0xff.toByte()) ||
            prefix("GIF87a") || prefix("GIF89a") || (prefix("RIFF") && prefix("WEBP",8)) || (prefix("ftyp",4) && data[0]==0.toByte())
        if(forceImage || imageMagic || extension in setOf("png","jpg","jpeg","heic","heif","webp","gif") || mimeType?.startsWith("image/")==true) return HelperAttachmentKind.IMAGE
        if(prefix("%PDF-")) return HelperAttachmentKind.FILE
        if(extension=="pdf" || mimeType=="application/pdf") throw HelperAttachmentFailure.UNSUPPORTED
        if(extension in HelperAttachmentPolicy.TEXT_EXTENSIONS || mimeType?.startsWith("text/")==true || mimeType=="application/json") return HelperAttachmentKind.TEXT
        if(extension in HelperAttachmentPolicy.BINARY_MIME_TYPES) return HelperAttachmentKind.FILE
        throw HelperAttachmentFailure.UNSUPPORTED
    }
    private fun conversationKey(id:String)=MessageDigest.getInstance("SHA-256").digest(id.toByteArray()).joinToString("") {"%02x".format(it)}
    private fun fileTokenEstimate(data:ByteArray,mimeType:String):Long {
        if(mimeType=="application/pdf") {
            val text=data.toString(Charsets.ISO_8859_1)
            val pages=Regex("/Type\\s*/Page(?!s)\\b").findAll(text).count()
            val counts=Regex("/Count\\s+([0-9]+)").findAll(text).mapNotNull {it.groupValues[1].toIntOrNull()}.maxOrNull() ?: 0
            return minOf(10_000,maxOf(1,pages,counts)).toLong()*3_000+
                minOf(131_072,maxOf(1_024,(data.size.toLong()+3)/4))
        }
        return minOf(131_072,maxOf(1_024,(data.size.toLong()+3)/4))
    }
    private fun decodeUTF8(data:ByteArray):String?=runCatching {
        val decoder=Charsets.UTF_8.newDecoder();decoder.onMalformedInput(java.nio.charset.CodingErrorAction.REPORT);decoder.onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
        decoder.decode(ByteBuffer.wrap(data)).toString()
    }.getOrNull()
}

private fun JSONObject.optIntOrNull(key:String)=if(isNull(key)) null else getInt(key)
private fun JSONObject.optStringOrNull(key:String)=if(isNull(key)) null else getString(key)

internal fun helperAttachmentName(raw:String):String {
    val name=raw.filterNot {it.isISOControl() || it=='\u202e'}.map {if(it in "/\\:") '_' else it}.joinToString("").trim().ifEmpty {"attachment"}
    val tail=name.substringAfterLast('.',"").takeIf {it.length in 1..12}?.let {".$it"}.orEmpty()
    var stem=name.removeSuffix(tail)
    while((stem+tail).toByteArray().size>180) stem=stem.substring(0,stem.offsetByCodePoints(stem.length,-1))
    return stem+tail
}
