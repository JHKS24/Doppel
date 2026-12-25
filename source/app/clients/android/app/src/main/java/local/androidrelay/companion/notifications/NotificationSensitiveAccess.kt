package local.androidrelay.companion.notifications

import android.Manifest
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothManager
import android.companion.AssociationInfo
import android.companion.AssociationRequest
import android.companion.BluetoothDeviceFilter
import android.companion.CompanionDeviceManager
import android.content.Context
import android.content.IntentSender
import android.content.pm.PackageManager
import android.os.Build
import local.androidrelay.companion.relay.RelayAuthenticatedPeerHistory
import local.androidrelay.companion.relay.RelayConfigurationStore
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

object NotificationSensitiveAccess {
    enum class State { UNSUPPORTED, UNPAIRED, NOT_GRANTED, REQUESTING, GRANTED, FAILED }
    data class Computer(val address: String, val name: String)
    data class Bonded(val address: String, val name: String?, val major: Int?)
    private const val STORE = "notification_sensitive_association"
    private const val RECEIPT = "approval_v2"
    private const val SELF_MANAGED_RECEIPT = "approval_v1"
    private val tickets = NotificationAssociationTickets()
    private var approval: NotificationApprovalState? = null
    private val initialized = AtomicBoolean(false)

    @Synchronized private fun approval(context: Context): NotificationApprovalState = approval ?: NotificationApprovalState(
        object : NotificationApprovalState.Store {
            private val prefs = context.applicationContext.getSharedPreferences(STORE, Context.MODE_PRIVATE)
            override fun read(): NotificationApprovalState.Receipt {
                val raw = prefs.getString(RECEIPT, null)
                if (raw != null) return parse(raw)
                val selfManaged = prefs.getString(SELF_MANAGED_RECEIPT, null)
                if (selfManaged != null) return migrated(runCatching { parse(selfManaged) }.getOrNull())
                val id = prefs.getInt("associationID", -1)
                val pair = prefs.getString("pairingID", null)
                check((id < 0) == (pair == null)) { "association_storage" }
                return NotificationApprovalState.Receipt(managed = pair != null, pair = pair, id = id.takeIf { it >= 0 })
            }
            private fun parse(raw: String): NotificationApprovalState.Receipt {
                require(raw.length <= 8192) { "association_storage" }
                val value = JSONObject(raw)
                val ids = value.getJSONArray("cleanup")
                require(ids.length() <= 32)
                val cleanup = (0 until ids.length()).map { ids.getInt(it).also { id -> require(id >= 0) } }.toSet()
                val pair = value.optString("pair").takeIf { it.isNotEmpty() }
                val id = if (value.has("id")) value.getInt("id").also { require(it >= 0) } else null
                val pending = value.optString("pending").takeIf { it.isNotEmpty() }
                val pendingPair = value.optString("pendingPair").takeIf { it.isNotEmpty() }
                require((pair == null) == (id == null) && (pending == null) == (pendingPair == null))
                val managed = value.getBoolean("managed")
                require(managed || pair == null)
                val stored = value.optJSONObject("approvals") ?: JSONObject()
                require(stored.length() <= 32)
                val approvals = stored.keys().asSequence().associateWith { stored.getInt(it).also { id -> require(id >= 0) } }
                require(managed || approvals.isEmpty())
                return NotificationApprovalState.Receipt(managed, pair, id, pending, pendingPair, cleanup, approvals,
                    if (value.has("pendingWasManaged")) value.getBoolean("pendingWasManaged") else null)
            }
            override fun write(receipt: NotificationApprovalState.Receipt) {
                require(receipt.cleanup.size <= 32 && receipt.approvals.size <= 32)
                val value = JSONObject().put("managed", receipt.managed).put("cleanup", JSONArray(receipt.cleanup.sorted()))
                    .put("pair", receipt.pair).put("id", receipt.id).put("pending", receipt.pending).put("pendingPair", receipt.pendingPair)
                    .put("approvals", JSONObject(receipt.approvals)).put("pendingWasManaged", receipt.pendingWasManaged)
                val previous = listOf(RECEIPT, SELF_MANAGED_RECEIPT, "pairingID").associateWith { prefs.getString(it, null) }
                val oldID = prefs.getInt("associationID", -1)
                val committed = runCatching { prefs.edit().putString(RECEIPT, value.toString()).remove(SELF_MANAGED_RECEIPT)
                    .remove("associationID").remove("pairingID").commit() }.getOrDefault(false)
                if (!committed) {
                    runCatching { prefs.edit().apply {
                        previous.forEach { (key, value) -> if (value == null) remove(key) else putString(key, value) }
                        if (oldID < 0) remove("associationID") else putInt("associationID", oldID)
                    }.commit() }
                    error("association_storage")
                }
            }
        }, NotificationPrivacySettings.readProof::require, NotificationPrivacySettings::updateAssociationGate).also { approval = it }

    internal fun migrated(old: NotificationApprovalState.Receipt?): NotificationApprovalState.Receipt =
        if (old == null || old.pair == null && old.approvals.isEmpty()) NotificationApprovalState.Receipt(cleanup = old?.cleanup.orEmpty())
        else old.copy(pending = null, pendingPair = null, pendingWasManaged = null)

    private fun paired(context: Context): String? {
        val configuration = RelayConfigurationStore.load(context) ?: return null
        return configuration.pairingID.takeIf { RelayAuthenticatedPeerHistory.latest(context, it) != null }
    }
    private fun manager(context: Context) = context.getSystemService(CompanionDeviceManager::class.java)

    internal fun observePairing(context: Context, pair: String?, readable: Boolean = true, paired: Set<String>? = null) {
        if (Build.VERSION.SDK_INT < 33) { NotificationPrivacySettings.updateAssociationGate(false); return }
        try {
            val state = approval(context)
            if (readable) state.observePairing(pair, paired) else state.failure()
        } catch (_: Exception) { runCatching { approval(context).failure() } }
    }
    internal fun initialize(context: Context) {
        if (Build.VERSION.SDK_INT < 33) { NotificationPrivacySettings.updateAssociationGate(false); return }
        if (!initialized.compareAndSet(false, true)) return
        if (state(context) == State.FAILED) initialized.set(false)
    }
    internal fun prepareRead(context: Context) {
        NotificationPrivacySettings(context)
        if (Build.VERSION.SDK_INT < 33) return
        val app = context.applicationContext
        val owner = try { approval(app) } catch (_: Exception) {
            NotificationPrivacySettings.updateAssociationGate(true); return
        }
        NotificationPrivacySettings.readProof.refresh {
            val target = owner.readTarget() ?: return@refresh false
            val owned = manager(app)?.myAssociations.orEmpty().any { it.id == target.id }
            (owned && owner.readTarget() == target).also { if (it) owner.validate(target.pair, setOf(target.id)) }
        }
    }
    private fun reconcile(context: Context, pair: String?): Boolean {
        if (Build.VERSION.SDK_INT < 33) return false
        val state = approval(context)
        val pending = state.cleanupIDs()
        if (pending.isEmpty() && !state.needsValidation()) return !state.storageFailed()
        val cdm = checkNotNull(manager(context)) { "association_unavailable" }
        val owned = cdm.myAssociations.map { it.id }.toSet()
        for (id in pending) {
            if (NotificationAssociationTickets.ownsStoredID(id, owned)) cdm.disassociate(id)
            state.cleaned(id)
        }
        state.recoverInterrupted(pair, owned - pending, pair != null && tickets.requesting(pair))
        state.validate(pair, owned - pending)
        return !state.storageFailed()
    }
    fun state(context: Context): State {
        if (Build.VERSION.SDK_INT < 33) return State.UNSUPPORTED
        return try {
            val configuration = RelayConfigurationStore.load(context)
            if (RelayConfigurationStore.readFailure != null) return State.FAILED
            val pair = configuration?.pairingID?.takeIf { RelayAuthenticatedPeerHistory.latest(context, it) != null }
            if (!reconcile(context, configuration?.pairingID)) return State.FAILED
            if (pair == null) State.UNPAIRED
            else if (approval(context).granted()) State.GRANTED
            else if (tickets.requesting(pair)) State.REQUESTING else State.NOT_GRANTED
        } catch (_: Exception) {
            runCatching { approval(context).failure() }; State.FAILED
        }
    }
    internal fun withholds(context: Context): Boolean = Build.VERSION.SDK_INT >= 33 &&
        runCatching { approval(context).let { it.needsValidation() && !it.granted() } }.getOrDefault(false)
    fun computers(context: Context): List<Computer>? {
        if (Build.VERSION.SDK_INT >= 31 &&
            context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) return null
        val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter ?: return emptyList()
        return try {
            computers(adapter.bondedDevices.orEmpty().map { Bonded(it.address, it.name, it.bluetoothClass?.majorDeviceClass) })
        } catch (_: SecurityException) { null }
    }
    internal fun computers(bonded: List<Bonded>): List<Computer> =
        bonded.filter { it.major == BluetoothClass.Device.Major.COMPUTER }
            .map { Computer(it.address, it.name?.trim()?.takeIf(String::isNotEmpty) ?: it.address) }
            .distinctBy { it.address.uppercase() }.sortedBy { it.name }

    fun request(context: Context, target: Computer, launch: (IntentSender) -> Unit, changed: (State) -> Unit = {}): () -> Unit {
        val app = context.applicationContext
        if (Build.VERSION.SDK_INT < 33) { changed(State.UNSUPPORTED); return {} }
        val pair = try { paired(app) } catch (_: Exception) { changed(State.FAILED); return {} }
            ?: run { changed(State.UNPAIRED); return {} }
        when (state(app)) {
            State.GRANTED -> { changed(State.GRANTED); return {} }
            State.FAILED -> { changed(State.FAILED); return {} }
            else -> Unit
        }
        val token = tickets.begin(pair) ?: run { changed(State.REQUESTING); return {} }
        val cancelled = AtomicBoolean(false)
        fun current() = !cancelled.get() && runCatching { tickets.matches(token, paired(app)) }.getOrDefault(false)
        fun finish(value: State) {
            val owned = tickets.finish(token)
            if (owned && !cancelled.get()) changed(value)
        }
        fun cleanup(info: AssociationInfo) {
            try {
                approval(app).created(token.id.toString(), pair, info.id, false)
                reconcile(app, RelayConfigurationStore.load(app)?.pairingID)
            } catch (_: Exception) { runCatching { approval(app).failure() } }
        }
        try {
            approval(app).begin(token.id.toString(), pair)
            changed(State.REQUESTING)
            val cdm = checkNotNull(manager(app))
            val association = AssociationRequest.Builder()
                .addDeviceFilter(BluetoothDeviceFilter.Builder().setAddress(target.address).build())
                .setSingleDevice(true).setDisplayName(target.name).build()
            cdm.associate(association, app.mainExecutor, object : CompanionDeviceManager.Callback() {
                override fun onAssociationPending(intentSender: IntentSender) {
                    if (!current()) return
                    try { launch(intentSender) } catch (_: Exception) {
                        runCatching { approval(app).unsuccessful(token.id.toString()); reconcile(app, pair) }
                        finish(State.FAILED); cancelled.set(true)
                    }
                }
                override fun onAssociationCreated(info: AssociationInfo) {
                    if (!current()) { cleanup(info); finish(State.NOT_GRANTED); return }
                    try {
                        var accepted = false
                        check(RelayConfigurationStore.withCurrentPairing(app, pair) {
                            synchronized(tickets) {
                                check(!cancelled.get()) { "changed_pairing" }
                                accepted = tickets.commit(token, pair) {
                                    approval(app).created(token.id.toString(), pair, info.id, true)
                                }
                            }
                        }) { "changed_pairing" }
                        check(accepted) { "changed_pairing" }
                    } catch (_: Exception) { cleanup(info); finish(State.FAILED); return }
                    try {
                        if (currentPairIs(app, pair) && reconcile(app, pair) && approval(app).granted()) {
                            RelayNotificationListenerService.rebindForTrust(app)
                            if (!cancelled.get()) changed(State.GRANTED)
                        } else if (!cancelled.get()) changed(State.FAILED)
                    } catch (_: Exception) {
                        runCatching { approval(app).failure() }
                        if (!cancelled.get()) changed(State.FAILED)
                    }
                }
                override fun onFailure(error: CharSequence?) {
                    runCatching { approval(app).unsuccessful(token.id.toString()) }
                    finish(State.NOT_GRANTED)
                }
            })
        } catch (_: Exception) {
            runCatching { approval(app).unsuccessful(token.id.toString()) }
            finish(State.FAILED)
        }
        return {
            synchronized(tickets) { cancelled.set(true); tickets.finish(token) }
            runCatching { approval(app).unsuccessful(token.id.toString()); reconcile(app, pair) }
                .onFailure { runCatching { approval(app).failure() } }
        }
    }
    private fun currentPairIs(context: Context, pair: String) = paired(context) == pair

    fun pairingChanged(context: Context, currentPairingID: String?) {
        tickets.retireFor(currentPairingID)
        observePairing(context, currentPairingID)
    }
}
