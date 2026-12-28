package local.androidrelay.companion.sharing

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayPhoneSessions

internal data class ShareFileOutcome(val staged: Int, val problem: ShareFileProblem?, val waiting: Int = 0) {
    constructor(sent: Int, failed: Int, error: Throwable?, waiting: Int = 0) : this(sent,
        if (failed == 0) null else error?.let { ShareFileProblems.classify(it, null) } ?: ShareFileProblem.UNREADABLE, waiting)

    fun line(connected: Boolean): String = when {
        waiting > 0 -> ShareFilePreparation.waiting(waiting, problem?.let(ShareFileProblems::message))
        problem == null && !connected -> UiText.text("보낼 준비를 마쳤어요. Mac이 연결되면 받아요")
        problem == null -> ShareClipboardPresentation.toast(connected)
        staged > 0 -> UiText.format("{0}개만 보낼 준비를 했어요.", staged) + " " + ShareFileProblems.message(problem)
        else -> ShareFileProblems.message(problem)
    }
}

internal data class ShareFileRequest(val uris: List<Uri>, val declaredType: String?, val mac: String, val feature: String) {
    fun into(intent: Intent, label: String): Intent = intent.apply {
        type = declaredType
        clipData = ClipData.newRawUri(label, uris.first()).also { clip -> uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) } }
        putExtra(MAC, mac)
        putExtra(FEATURE, feature)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    companion object {
        private const val MAC = "local.androidrelay.extra.SHARE_MAC"
        private const val FEATURE = "local.androidrelay.extra.SHARE_FEATURE"
        fun read(intent: Intent?): ShareFileRequest? {
            val clip = intent?.clipData ?: return null
            val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
            val mac = intent.getStringExtra(MAC) ?: return null
            return if (uris.isEmpty()) null else ShareFileRequest(uris, intent.type, mac, intent.getStringExtra(FEATURE) ?: SharingPreferences.FILES)
        }
    }
}

internal object ShareFilePreparation {
    const val STARTED = "보낼 파일을 준비하고 있어요"

    fun waiting(count: Int, problem: String?) = listOfNotNull(
        UiText.format("{0}개가 대기 중이에요. Mac이 받을 때까지 원본을 남겨 주세요.", count), problem).joinToString(" ")

    fun connected(mac: String?): Boolean = RelayPhoneSessions.current()?.let {
        (mac == null || it.pairingID == mac) && it.paths?.current != null
    } == true
}
