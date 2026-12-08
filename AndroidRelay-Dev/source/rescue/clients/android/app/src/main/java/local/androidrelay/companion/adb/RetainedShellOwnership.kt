package local.androidrelay.companion.adb

internal data class RetainedShellBinding(val principal: String, val apk: String, val packageStamp: Long, val uid: Int,
    val apkSha256: String = "")
internal class RetainedShellStartProof(private val binding: RetainedShellBinding, private val nonce: String,
    private val generation: Long, private val expires: Long, private val stillAdmitted: () -> Boolean = { true }) {
    private var offered = false
    fun valid(next: RetainedShellBinding?, epoch: Long, now: Long) = binding == next && epoch == generation && now < expires && stillAdmitted()
    fun completionValid(next: RetainedShellBinding?, epoch: Long, exactAccepted: Boolean, alive: Boolean) =
        exactAccepted && alive && binding == next && epoch == generation && stillAdmitted()
    @Synchronized fun offer(uid: Int, token: String, apk: String, next: RetainedShellBinding?, epoch: Long, now: Long): Boolean {
        if (uid != 2000 || token != nonce || apk != binding.apk || offered || !valid(next, epoch, now)) return false
        offered = true; return true
    }
}
internal class RetainedShellChildEpoch {
    private var epoch = 0L
    @Synchronized fun snapshot() = epoch
    @Synchronized fun invalidate() { epoch++ }
    @Synchronized fun permits(captured: Long, admitted: Boolean) = captured == epoch && admitted
}

internal class RetainedShellCapabilityLifecycle {
    private val media=RetainedShellChildEpoch()
    private val clipboard=RetainedShellChildEpoch()
    fun isClipboard(operation:Int)=operation==RetainedShellProtocol.CLIPBOARD
    private fun epoch(operation:Int)=if(isClipboard(operation)) clipboard else media
    fun snapshot(operation:Int)=epoch(operation).snapshot()
    fun suspendMedia()=media.invalidate()
    fun suspendClipboard()=clipboard.invalidate()
    fun retireAll() { media.invalidate();clipboard.invalidate() }
    fun current(operation:Int,captured:Long)=epoch(operation).permits(captured,true)
    fun admitted(operation:Int, captured:Long, brokerApproved:Boolean, connected:Boolean,
        screenEnabled:Boolean, clipboardEnabled:Boolean, exactOwner:Boolean):Boolean {
        if(!brokerApproved || !exactOwner || !current(operation,captured)) return false
        return when(operation) {
            RetainedShellProtocol.CLIPBOARD -> connected && clipboardEnabled
            RetainedShellProtocol.GUARD_RELEASE -> true
            else -> connected && screenEnabled
        }
    }
}
