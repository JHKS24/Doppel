package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText

import android.content.Context
import org.json.JSONObject

data class RelayConfiguration private constructor(
    val serverURL: String,
    val channelID: String,
    val authorizationToken: String,
    val encryptionKey: String,
    val screenADBPort: Int,
    val pairingID: String,
    val minimumPeerProtocol: Int,
    val relayProtocolVersion: Int,
    val macID: String? = null,
    val localOnly: Boolean = false,
    val fallbackServerURL: String? = null,
) {
    internal val shellApprovalIdentity: String by lazy { approvalDigest(pairingID + "\u0000" + encryptionKey) }
    internal val legacyShellIdentity: String by lazy {
        approvalDigest(listOf(serverURL, channelID, authorizationToken, encryptionKey).joinToString("\u0000"))
    }
    internal val previousShellIdentity: String by lazy { approvalDigest(pairingID + "\u0000" + legacyShellIdentity) }
    private fun approvalDigest(value: String) = java.security.MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }

    fun requireRelayTransport() { require(!localOnly && !reservedLocalHost(serverURL)) { "local_only" } }
    fun androidWebSocketURL(serverURL: String = this.serverURL): String {
        requireRelayTransport()
        return "${serverURL.trimEnd('/')}/v$relayProtocolVersion/relay/$channelID/android"
    }

    fun toJSON(): JSONObject = JSONObject()
        .put("serverURL", serverURL)
        .put("fallbackServerURL", fallbackServerURL)
        .put("channelID", channelID)
        .put("authorizationToken", authorizationToken)
        .put("encryptionKey", encryptionKey)
        .put("screenADBPort", screenADBPort)
        .put("pairingID", pairingID)
        .put("minimumPeerProtocol", minimumPeerProtocol)
        .put("relayProtocolVersion", relayProtocolVersion)
        .put("macID", macID)
        .put("localOnly", localOnly)

    override fun toString(): String = "RelayConfiguration(serverURL=$serverURL, channelID=$channelID, secrets=redacted)"

    companion object {
        const val LOCAL_ONLY_URL = "wss://local-only.invalid"
        private fun reservedLocalHost(value: String): Boolean = runCatching {
            java.net.URI(value).host?.trimEnd('.')?.equals("local-only.invalid", ignoreCase = true) == true
        }.getOrDefault(false)
        fun parse(value: String): RelayConfiguration? = try {
            fromJSON(JSONObject(value))
        } catch (_: Exception) {
            null
        }

        fun fromJSON(value: JSONObject): RelayConfiguration? {
            val serverURL = value.optString("serverURL").trim().trimEnd('/')
            val channelID = value.optString("channelID").trim()
            val authorizationToken = value.optString("authorizationToken")
            val encryptionKey = value.optString("encryptionKey")
            val screenADBPort = value.optInt("screenADBPort", 5_555)
            if (value.has("localOnly") && value.get("localOnly") !is Boolean) return null
            val localOnly = value.optBoolean("localOnly", false)
            val fallbackServerURL = if (value.isNull("fallbackServerURL")) null
                else (value.opt("fallbackServerURL") as? String)?.trim()?.trimEnd('/') ?: return null
            if (fallbackServerURL != null && (localOnly || !validServerURL(fallbackServerURL) || reservedLocalHost(fallbackServerURL))) return null
            if (localOnly && value.optString("serverURL").trim() != LOCAL_ONLY_URL || !localOnly && reservedLocalHost(serverURL)) return null
            if (!validServerURL(serverURL) || !validChannel(channelID)) return null
            if (authorizationToken.length !in 32..512) return null
            if (screenADBPort !in 1..65_535) return null
            if (runCatching { RelayFrameCipher.fromBase64URL(encryptionKey) }.isFailure) return null
            val pairingID = value.optString("pairingID").ifEmpty {
                local.androidrelay.companion.protocolv2.V2PairingIdentity.fromLegacy(
                    java.util.Base64.getUrlDecoder().decode(encryptionKey), channelID)
            }
            if (runCatching { java.util.UUID.fromString(pairingID).toString() == pairingID }.getOrDefault(false) != true) return null
            val floor = value.optInt("minimumPeerProtocol", 1)
            val relayVersion = value.optInt("relayProtocolVersion", 1)
            if (floor !in 1..2 || relayVersion !in 1..2) return null
            val macID = value.optString("macID").takeIf { it.isNotEmpty() && it != "null" }
            if (macID != null && runCatching { java.util.UUID.fromString(macID).toString() == macID }.getOrDefault(false) != true) return null
            return RelayConfiguration(serverURL, channelID, authorizationToken, encryptionKey, screenADBPort, pairingID, floor, relayVersion, macID, localOnly, fallbackServerURL)
        }

        private fun validServerURL(value: String): Boolean {
            val uri = runCatching { java.net.URI(value) }.getOrNull() ?: return false
            if (uri.host.isNullOrBlank() || uri.userInfo != null || uri.query != null || uri.fragment != null) return false
            if (uri.scheme.equals("wss", ignoreCase = true)) return true
            val localHost = uri.host.lowercase() in setOf("127.0.0.1", "localhost", "::1", "[::1]")
            return uri.scheme.equals("ws", ignoreCase = true) && localHost
        }

        private fun validChannel(value: String): Boolean =
            value.length in 16..128 && value.all {
                it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_'
            }
    }
}

data class RelayPairingProfile(val configuration: RelayConfiguration, val name: String, val enabled: Boolean = true,
    val alias: String? = null, val wirelessAdbBootRestore: Boolean = false) {
    val pairingID: String get() = configuration.pairingID
    val displayName: String get() = alias ?: name
}

internal data class RelayPairingCollection(val profiles: List<RelayPairingProfile>, val primary: String?) {
    init {
        require(profiles.size <= 32 && profiles.map { it.pairingID }.distinct().size == profiles.size)
        require(primary == null || profiles.any { it.pairingID == primary && it.enabled })
    }
    fun selected(): RelayConfiguration? = profiles.firstOrNull { it.pairingID == primary && it.enabled }?.configuration
    fun upsert(configuration: RelayConfiguration, name: String?): RelayPairingCollection {
        val existing = profiles.firstOrNull { it.pairingID == configuration.pairingID }
        val preserved = if (existing != null) {
            require(java.security.MessageDigest.isEqual(java.util.Base64.getUrlDecoder().decode(existing.configuration.encryptionKey),
                java.util.Base64.getUrlDecoder().decode(configuration.encryptionKey)) && existing.configuration.authorizationToken == configuration.authorizationToken) { "authentication" }
            configuration.copy(minimumPeerProtocol = maxOf(existing.configuration.minimumPeerProtocol, configuration.minimumPeerProtocol))
        } else configuration
        require(profiles.none { it.pairingID != configuration.pairingID &&
            (it.configuration.encryptionKey == configuration.encryptionKey || it.configuration.authorizationToken == configuration.authorizationToken || it.configuration.channelID == configuration.channelID) }) { "authentication" }
        val sameMac = configuration.macID?.let { id -> profiles.firstOrNull { it.configuration.macID == id } }
        val profile = RelayPairingProfile(preserved, cleanName(name ?: existing?.name ?: "Mac ${configuration.pairingID.take(8)}"),
            enabled = existing?.enabled ?: true, alias = existing?.alias ?: sameMac?.alias, wirelessAdbBootRestore = existing?.wirelessAdbBootRestore ?: false)
        val next = profiles.filterNot { it.pairingID == profile.pairingID || (configuration.macID != null && it.configuration.macID == configuration.macID) } + profile
        val selected = if (existing == null) profile.pairingID
            else primary.takeIf { p -> next.any { it.pairingID == p } } ?: next.firstOrNull { it.enabled }?.pairingID
        return copy(profiles = next, primary = selected)
    }
    fun replacing(old: RelayPairingProfile): String? = profiles.firstOrNull {
        it.pairingID != old.pairingID && it.configuration.macID != null && it.configuration.macID == old.configuration.macID
    }?.pairingID
    fun enabled(id: String, enabled: Boolean): RelayPairingCollection {
        require(profiles.any { it.pairingID == id }) { "pairing_missing" }
        val next = profiles.map { if (it.pairingID == id) it.copy(enabled = enabled,
            wirelessAdbBootRestore = enabled && it.wirelessAdbBootRestore) else it }
        val selected = primary.takeIf { p -> next.any { it.pairingID == p && it.enabled } } ?: next.firstOrNull { it.enabled }?.pairingID
        return copy(profiles = next, primary = selected)
    }
    fun exclusive(id: String): RelayPairingCollection {
        require(profiles.any { it.pairingID == id }) { "pairing_missing" }
        return copy(profiles = profiles.map { it.copy(enabled = it.pairingID == id,
            wirelessAdbBootRestore = it.pairingID == id && it.wirelessAdbBootRestore) }, primary = id)
    }
    fun wirelessAdbBootRestore(id: String, allowed: Boolean): RelayPairingCollection {
        require(profiles.any { it.pairingID == id && (!allowed || it.enabled) }) { "pairing_missing" }
        return copy(profiles = profiles.map { if (it.pairingID == id) it.copy(wirelessAdbBootRestore = allowed) else it })
    }
    fun select(id: String): RelayPairingCollection {
        require(profiles.any { it.pairingID == id && it.enabled }) { "pairing_disabled" }
        return copy(primary = id)
    }
    fun rename(id: String, name: String): RelayPairingCollection {
        require(profiles.any { it.pairingID == id }) { "pairing_missing" }
        return copy(profiles = profiles.map { if (it.pairingID == id) it.copy(alias = cleanName(name)) else it })
    }
    fun clearAlias(id: String): RelayPairingCollection {
        require(profiles.any { it.pairingID == id }) { "pairing_missing" }
        return copy(profiles = profiles.map { if (it.pairingID == id) it.copy(alias = null) else it })
    }
    fun remove(id: String): RelayPairingCollection {
        require(profiles.any { it.pairingID == id }) { "pairing_missing" }
        val next = profiles.filterNot { it.pairingID == id }
        return RelayPairingCollection(next, primary.takeUnless { it == id } ?: next.firstOrNull { it.enabled }?.pairingID)
    }
    fun json(): JSONObject = JSONObject().put("version", 3).put("primary", primary).put("profiles", org.json.JSONArray().also { array ->
        profiles.forEach { array.put(JSONObject().put("configuration", it.configuration.toJSON()).put("name", it.name)
            .put("enabled", it.enabled).put("alias", it.alias).put("wirelessAdbBootRestore", it.wirelessAdbBootRestore)) }
    })
    companion object {
        fun cleanName(value: String): String = value.filterNot { it.isISOControl() }.trim().take(80).also { require(it.isNotEmpty()) { "name" } }
        fun parse(raw: String): RelayPairingCollection {
            val json = JSONObject(raw); require(json.getInt("version") == 3)
            val array = json.getJSONArray("profiles"); require(array.length() <= 32)
            return RelayPairingCollection((0 until array.length()).map { index ->
                val item = array.getJSONObject(index)
                RelayPairingProfile(checkNotNull(RelayConfiguration.fromJSON(item.getJSONObject("configuration"))),
                    cleanName(item.getString("name")), item.getBoolean("enabled"),
                    if (item.has("alias")) cleanName(item.getString("alias")) else null,
                    if (item.has("wirelessAdbBootRestore")) item.get("wirelessAdbBootRestore").let {
                        require(it is Boolean) { "invalid_consent" }; it
                    } else false)
            }, json.optString("primary").takeIf { it.isNotEmpty() && it != "null" })
        }
        fun migrate(configuration: RelayConfiguration?) = RelayPairingCollection(configuration?.let { listOf(RelayPairingProfile(it, "Mac ${it.pairingID.take(8)}")) }.orEmpty(), configuration?.pairingID)
    }
}

object RelayConfigurationStore {
    private const val PREFERENCES = "private_relay_configuration"
    private const val LEGACY = "configuration_v1"
    private const val ENCRYPTED = "configuration_encrypted_v2"
    private const val PROFILES = "configurations_encrypted_v3"
    private val removing = mutableSetOf<String>()
    private data class Cached(val preferences: android.content.SharedPreferences, val record: String,
        val value: RelayPairingCollection)
    private var cached: Cached? = null
    @Volatile var readFailure: String? = null
        private set

    private fun read(context: Context): RelayPairingCollection {
        val prefs = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        if (prefs.contains(PROFILES)) {
            val record = checkNotNull(prefs.getString(PROFILES, null))
            cached?.takeIf { it.preferences === prefs && it.record == record }?.let { return it.value }
            cached = null
            return RelayPairingCollection.parse(PairingStorageCipher.open(record)).also { cached = Cached(prefs, record, it) }
        }
        cached = null
        val raw = if (prefs.contains(ENCRYPTED)) PairingStorageCipher.open(checkNotNull(prefs.getString(ENCRYPTED, null))) else prefs.getString(LEGACY, null)
        val migrated = RelayPairingCollection.migrate(raw?.let { checkNotNull(RelayConfiguration.parse(it)) })
        if (raw != null) write(context, migrated)
        return migrated
    }
    private fun loadCollection(context: Context): RelayPairingCollection? = try {
        val recovering = readFailure != null
        val value = read(context); readFailure = null
        if (recovering) {
            RelayPhoneSessions.reconcileCommitted(value.profiles.filter { it.enabled }.map { it.configuration }, value.primary)
            RelayRuntimeState.selectPrimary(value.primary)
        }
        val primary = value.profiles.firstOrNull { it.pairingID == value.primary }
        local.androidrelay.companion.product.ProductRuntime.selectMacTarget(value.primary, primary?.name.orEmpty(), primary?.alias)
        local.androidrelay.companion.notifications.NotificationSensitiveAccess.observePairing(context, value.primary, paired = value.profiles.map { it.pairingID }.toSet())
        value
    } catch (_: Exception) {
        local.androidrelay.companion.adb.RetainedShellBrokerOwner.retire()
        local.androidrelay.companion.notifications.NotificationSensitiveAccess.observePairing(context, null, readable = false)
        readFailure = UiText.text("보안 저장소를 불러오지 못했어요. 기존 페어링 데이터는 그대로 있어요.")
        RelayPhoneSessions.reconcileCommitted(emptyList(), null)
        RelayRuntimeState.selectPrimary(null)
        local.androidrelay.companion.product.ProductRuntime.selectMacTarget(null, "")
        cached = null
        local.androidrelay.companion.adb.OnDeviceAdb.invalidateGatewayApprovals()
        null
    }
    @Synchronized fun loadProfiles(context: Context): List<RelayPairingProfile> = loadCollection(context)?.profiles.orEmpty()
    @Synchronized fun load(context: Context): RelayConfiguration? = loadCollection(context)?.selected()
    @Synchronized fun primaryPairingID(context: Context): String? = load(context)?.pairingID
    @Synchronized fun loadPairing(context: Context, pairingID: String, enabledOnly: Boolean = true): RelayConfiguration? =
        loadProfiles(context).firstOrNull { it.pairingID == pairingID && (!enabledOnly || it.enabled) }?.configuration
    @Synchronized fun isRemoved(context: Context, pairingID: String): Boolean =
        loadCollection(context)?.let { value -> value.profiles.none { it.pairingID == pairingID } } == true
    @Synchronized fun enabledConfigurations(context: Context): List<RelayConfiguration> = loadProfiles(context).filter { it.enabled }.map { it.configuration }

    @Synchronized internal fun helperProbeRelayEndpoint(pairingID: String): Pair<String, Int>? {
        val known = cached ?: return null
        if (known.preferences.getString(PROFILES, null) != known.record || known.value.primary != pairingID) return null
        val configuration = known.value.selected() ?: return null
        return relayProbeEndpoint(configuration.serverURL, configuration.localOnly)
    }

    private fun write(context: Context, value: RelayPairingCollection) {
        local.androidrelay.companion.adb.OnDeviceAdb.invalidateGatewayApprovals()
        val prefs = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val previous = listOf(LEGACY, ENCRYPTED, PROFILES).associateWith { prefs.getString(it, null) }
        val sealed = PairingStorageCipher.seal(value.json().toString())
        check(RelayPairingCollection.parse(PairingStorageCipher.open(sealed)) == value) { "pairing_storage_verification" }
        if (!prefs.edit().putString(PROFILES, sealed).remove(LEGACY).remove(ENCRYPTED).commit()) {
            prefs.edit().apply { previous.forEach { (key, raw) -> if (raw == null) remove(key) else putString(key, raw) } }.commit()
            readFailure = UiText.text("보안 저장소에 저장하지 못했어요. 기존 페어링 데이터는 그대로 있어요.")
            error("pairing_storage_write")
        }
        readFailure = null
        cached = Cached(prefs, sealed, value)
        local.androidrelay.companion.product.ProductSignals.pairingsChanged()
    }
    private fun change(context: Context, afterWrite: () -> Unit = {}, mutation: (RelayPairingCollection) -> RelayPairingCollection) {
        val afterCommit = synchronized(this) {
            val previous = read(context); val next = mutation(previous)
            if (next == previous) return
            var reconcile: () -> Unit = {}
            write(context, next)
            afterWrite()
            previous.profiles.filter { old -> next.profiles.none { it.pairingID == old.pairingID && it.enabled } }.forEach { old ->
                if (next.profiles.none { it.pairingID == old.pairingID })
                    local.androidrelay.companion.product.MacWallpaper.forget(context, old.pairingID)
                local.androidrelay.companion.notifications.NotificationRetention.suspendFromConfiguration(context, old.pairingID, next.replacing(old))
            }
            if (previous.primary != next.primary || previous.profiles.map { it.configuration to it.enabled } != next.profiles.map { it.configuration to it.enabled }) {
                val previousAuthorities = previous.profiles.map { listOf(it.pairingID, it.configuration.encryptionKey, it.enabled, it.configuration.localOnly) }
                val nextAuthorities = next.profiles.map { listOf(it.pairingID, it.configuration.encryptionKey, it.enabled, it.configuration.localOnly) }
                if (previous.primary != next.primary || previousAuthorities != nextAuthorities)
                    reconcile = RelayPhoneSessions.reconcileCommitted(next.profiles.filter { it.enabled }.map { it.configuration }, next.primary)
            }
            if (previous.primary != next.primary) RelayBulkRouter.primaryChanged()
            RelayRuntimeState.selectPrimary(next.primary)
            val primary = next.profiles.firstOrNull { it.pairingID == next.primary }
            local.androidrelay.companion.product.ProductRuntime.selectMacTarget(next.primary, primary?.name.orEmpty(), primary?.alias)
            runCatching { local.androidrelay.companion.notifications.NotificationSensitiveAccess.pairingChanged(context, next.primary) }
            try { local.androidrelay.companion.adb.OnDeviceAdb.reconcileGatewayApprovals(context, next.profiles, previous.profiles) }
            finally { local.androidrelay.companion.adb.RetainedShellBrokerOwner.pairingsChanged(context, previous.primary != next.primary) }
            local.androidrelay.companion.product.ProductSignals.localChanged()
            reconcile
        }
        afterCommit()
    }
    fun save(context: Context, configuration: RelayConfiguration, name: String? = null) {
        change(context) {
            check(configuration.pairingID !in removing) { "busy" }
            it.upsert(configuration, name)
        }
    }
    fun selectExclusive(context: Context, pairingID: String) = change(context) { it.exclusive(pairingID) }
    fun setEnabled(context: Context, pairingID: String, enabled: Boolean) = change(context) { it.enabled(pairingID, enabled) }
    fun selectPrimary(context: Context, pairingID: String) = change(context) { it.select(pairingID) }
    fun rename(context: Context, pairingID: String, name: String) = change(context) { it.rename(pairingID, name) }
    fun clearAlias(context: Context, pairingID: String) = change(context) { it.clearAlias(pairingID) }
    internal fun setWirelessAdbBootRestore(context: Context, pairingID: String, allowed: Boolean) =
        change(context) { it.wirelessAdbBootRestore(pairingID, allowed) }
    fun forgetPairing(context: Context, pairingID: String, cleanup: () -> Unit = {}) {
        var drain: () -> Unit = {}
        var ownsRemoval = false
        try {
            change(context, afterWrite = {
                removing.add(pairingID)
                ownsRemoval = true
                drain = RelayPhoneSessions.revokeReceiptWrites(pairingID)
            }) {
                check(pairingID !in removing) { "busy" }
                it.remove(pairingID)
            }
        } catch (error: Exception) {
            if (ownsRemoval) synchronized(this) { removing.remove(pairingID) }
            throw error
        }
        try { drain(); cleanup() }
        finally { synchronized(this) { removing.remove(pairingID) } }
    }
    @Synchronized internal fun <T> withCommittedPairings(context: Context, action: (List<RelayConfiguration>, String?) -> T): T {
        val profiles = loadProfiles(context)
        val primary = if (readFailure == null) read(context).primary else null
        return action(profiles.filter { it.enabled }.map { it.configuration }, primary)
    }
    @Synchronized internal fun withCurrentPairing(context: Context, pairingID: String, commit: () -> Unit): Boolean {
        if (load(context)?.pairingID != pairingID) return false
        commit(); return true
    }
    fun persistMinimumProtocol(context: Context, pairingID: String, minimum: Int, expected: RelayConfiguration? = null) {
        require(minimum == 2)
        change(context) { collection ->
            val existing = checkNotNull(collection.profiles.firstOrNull { it.pairingID == pairingID && it.enabled }) { "authentication" }
            check(expected == null || existing.configuration.encryptionKey == expected.encryptionKey &&
                existing.configuration.authorizationToken == expected.authorizationToken) { "authentication" }
            if (existing.configuration.minimumPeerProtocol >= minimum) return@change collection
            collection.copy(profiles = collection.profiles.map { if (it === existing) it.copy(configuration = it.configuration.copy(minimumPeerProtocol = maxOf(minimum, it.configuration.minimumPeerProtocol))) else it })
        }
    }
    fun forget(context: Context) { load(context)?.pairingID?.let { forgetPairing(context, it) } }
}

internal fun relayProbeEndpoint(serverURL: String, localOnly: Boolean): Pair<String, Int>? {
    if (localOnly) return null
    val uri = runCatching { java.net.URI(serverURL) }.getOrNull() ?: return null
    val host = uri.host?.takeIf { it.isNotBlank() } ?: return null
    if (uri.userInfo != null || uri.query != null || uri.fragment != null) return null
    val port = if (uri.port != -1) uri.port else when (uri.scheme) { "wss" -> 443; "ws" -> 80; else -> return null }
    if (port !in 1..65535 || uri.scheme !in setOf("wss", "ws")) return null
    if (uri.scheme == "ws" && host !in setOf("localhost", "127.0.0.1", "::1", "[::1]")) return null
    return host.removePrefix("[").removeSuffix("]") to port
}
