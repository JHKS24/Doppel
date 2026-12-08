package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject

internal enum class HelperAuthorityDecision(val wire:String) { AUTOMATIC("automatic"), ASK_EACH_TIME("askEachTime"), NEVER("never") }
internal data class HelperRecoveryRule(val verification:String,val timeoutMs:Long,val failures:JSONObject) {
    companion object {
        fun parse(value:JSONObject,setting:Boolean,device:String):HelperRecoveryRule {
            HelperWire.closed(value,"verification","timeoutMs","failures")
            val check=value.getString("verification");val timeout=value.getLong("timeoutMs")
            require(value.get("timeoutMs") is Int || value.get("timeoutMs") is Long)
            require(check in setOf("setting","connected30","firstFrame15","protected15","adb20","shell20","notifications15","debugging20"))
            require(check in if(device=="phone") setOf("setting","connected30","shell20","notifications15","debugging20") else setOf("setting","connected30","firstFrame15","protected15","adb20"))
            require(timeout==when {check.endsWith("30")->30000L;check.endsWith("20")->20000L;check.endsWith("15")->15000L;else->10000L})
            require(check !in setOf("setting","debugging20") || setting)
            require(check !in setOf("protected15","shell20","notifications15") || !setting)
            val failures=value.getJSONObject("failures")
            HelperWire.closed(failures,"connectionLost","screenNotRecovered","timeout","ownerError","unavailable")
            require(failures.getString("unavailable")=="notVerified")
            require(listOf("connectionLost","screenNotRecovered","timeout","ownerError").all {failures.getString(it)==if(setting) "restoreBefore" else "report"})
            return HelperRecoveryRule(check,timeout,failures.copy())
        }
    }
}

internal data class HelperRunLimits(val requestAttempts:Long,val mutations:Long,val shellRuns:Long,val closedRuns:Long) {
    companion object {
        fun parse(value:JSONObject?):HelperRunLimits {
            if(value==null || value.keySet() !in setOf(setOf("requestAttempts","mutations","shellRuns","closedRuns"),setOf("requestAttempts","mutations","shellRuns","deadlineMs","closedRuns"))) throw HelperFailure(HelperError.INVALID)
            fun positive(key:String):Long {
                val number=value.get(key)
                if(number !is Int && number !is Long) throw HelperFailure(HelperError.INVALID)
                return (number as Number).toLong().also {if(it<=0) throw HelperFailure(HelperError.INVALID)}
            }
            return HelperRunLimits(positive("requestAttempts"),positive("mutations"),positive("shellRuns"),positive("closedRuns"))
        }
    }
}

internal class HelperAuthority(table:JSONObject, actions:List<JSONObject>) {
    private val rows=linkedMapOf<String,JSONObject>()
    private val schemas=actions.associate {it.getString("id") to it.getJSONObject("valueSchema").copy()}
    private val owners=actions.associate {it.getString("id") to it.getString("owner")}
    val limits:HelperRunLimits
    init {
        limits=HelperRunLimits.parse(table.optJSONObject("limits"))
        HelperWire.closed(table,"schemaVersion","limits","unknownAction","neverEffects","actions")
        require(table.get("schemaVersion")==1 && table.getString("unknownAction")=="never")
        val never=table.getJSONArray("neverEffects").values()
        require(never.size==5 && never.toSet()==setOf("readSecrets","collectPrivateBodies","changeHelperAuthority","shellDoppelManagement","simulatePermissionInput"))
        for (entry in table.getJSONArray("actions").values()) {
            val row=entry as JSONObject;val id=row.getString("id");val schema=schemas[id] ?: error("unknown action")
            require(id !in rows)
            val effect=row.getJSONObject("effect");val kind=effect.getString("kind");val scope=kind in listOf("scopeFlags","scopeChoice")
            HelperWire.closed(row,*(listOf("id","effect","otherwise")+(if(scope) listOf("widening") else emptyList())+(if(kind=="restoration") listOf("affects","effects") else emptyList())+(if(row.has("recovery")) listOf("recovery") else emptyList())).toTypedArray())
            if(row.has("recovery")) HelperRecoveryRule.parse(row.getJSONObject("recovery"),actions.first {action->action.getString("id")==id}.getString("kind")=="setting",owners.getValue(id))
            require(row.getString("otherwise")=="automatic" && (!scope || row.getString("widening")=="askEachTime"))
            when(kind) {
                "restoration","reversible" -> {
                    HelperWire.closed(effect,"kind")
                    require((kind=="restoration")== (actions.first {it.getString("id")==id}.getString("kind")=="recovery"))
                    if(kind=="restoration") {
                        val effects=row.getJSONArray("effects").values();strings(effects)
                        require(row.getString("affects") in listOf("mac","phone","both") && effects.isNotEmpty() && restorationEffects.containsAll(effects))
                    }
                }
                "scopeFlags" -> {
                    HelperWire.closed(effect,"kind","fields","wideningValue")
                    val fields=effect.getJSONArray("fields").values()
                    require(fields.isNotEmpty() && fields.all {it is String} && fields.size==fields.toSet().size && effect.get("wideningValue") is Boolean)
                    if (schema.getString("type")=="boolean") require(fields==listOf("")) else {
                        require(schema.getString("type")=="object" && fields.toSet()==schema.getJSONObject("properties").keySet())
                        require(schema.getJSONObject("properties").keySet().all {schema.getJSONObject("properties").getJSONObject(it).getString("type")=="boolean"})
                    }
                }
                "scopeChoice" -> {
                    HelperWire.closed(effect,"kind","scopes")
                    val scopes=effect.getJSONObject("scopes")
                    require(schema.getString("type")=="string" && scopes.keySet()==schema.getJSONArray("enum").values().toSet())
                    scopes.keySet().forEach {strings(scopes.getJSONArray(it).values())}
                }
                else -> error("unknown authority effect")
            }
            rows[id]=row.copy()
        }
        require(rows.keys==schemas.keys)
    }
    fun classify(action:String,before:Any,after:Any):HelperAuthorityDecision {
        val row=rows[action] ?: return HelperAuthorityDecision.NEVER
        val schema=schemas.getValue(action);HelperRules.validate(before,schema);HelperRules.validate(after,schema)
        val effect=row.getJSONObject("effect")
        when(effect.getString("kind")) {
            "scopeFlags" -> for (field in effect.getJSONArray("fields").values().map {it as String}) {
                val a=if(field.isEmpty()) before else (before as JSONObject).get(field)
                val b=if(field.isEmpty()) after else (after as JSONObject).get(field)
                if (!same(a,b) && b==effect.getBoolean("wideningValue")) return HelperAuthorityDecision.ASK_EACH_TIME
            }
            "scopeChoice" -> {
                val scopes=effect.getJSONObject("scopes")
                if (!scopes.getJSONArray(before as String).values().containsAll(scopes.getJSONArray(after as String).values())) return HelperAuthorityDecision.ASK_EACH_TIME
            }
        }
        return HelperAuthorityDecision.AUTOMATIC
    }
    fun requireAutomatic(action:String,before:Any,after:Any) {
        if (classify(action,before,after)!=HelperAuthorityDecision.AUTOMATIC) throw HelperFailure(HelperError.FORBIDDEN)
    }
    fun recovery(action:String)=rows[action]?.optJSONObject("recovery")?.let {HelperRecoveryRule.parse(it,rows.getValue(action).getJSONObject("effect").getString("kind")!="restoration",owners.getValue(action))}
    companion object {
        private val restorationEffects=setOf("refreshConnectionRoutes","refreshDeviceStatus","resumeConnection","recoverScreenSessions","resetScreenPreparation","temporarilyReleaseScreenCover","sendWakeKey","offerWakeUndo","applyScreenCover","restartOwnedADBServer","endOffPeriod","restoreEnabledServices","restoreRequestedDebugging","recoverShellHelper","recoverClipboardReader","restoreConsentedWirelessDebugging","rebindNotificationListener","reconcileObservers")
        private fun strings(values:List<Any>) {require(values.all {it is String && it.isNotEmpty()} && values.toSet().size==values.size)}
        fun validateShellTable(table:JSONObject) {
            fun legacyNumberTypes(value:Any?):Boolean=when(value) {
                null,JSONObject.NULL,is String,is Boolean,is Int,is Long->true
                is JSONArray->value.values().all(::legacyNumberTypes)
                is JSONObject->value.keys().asSequence().all {legacyNumberTypes(value.get(it))}
                else->false
            }
            require(legacyNumberTypes(table))
            HelperWire.closed(table,"schemaVersion","grammar","bindings","matching","macProfiles","phoneProfiles","stdinFilters","phoneOmissions","macImmediateRefusal")
            fun integer(value:Any,expected:Int)= (value is Int || value is Long) && (value as Number).toLong()==expected.toLong()
            require(integer(table.get("schemaVersion"),2))
            val grammar=table.getJSONObject("grammar")
            HelperWire.closed(grammar,"maxCommandBytes","maxPipelineCommands","hiddenCodePointRanges","reservedWords")
            val reserved=listOf("if","then","else","elif","fi","case","esac","for","select","while","until",
                "do","done","in","function","time","{","}","!","[[","]]","coproc")
            require(grammar.getJSONArray("reservedWords").values()==reserved)
            require(integer(grammar.get("maxCommandBytes"),4096) && integer(grammar.get("maxPipelineCommands"),4))
            val hidden=listOf(listOf(0x0000,0x0008),listOf(0x000B,0x001F),listOf(0x007F,0x00A0),listOf(0x00AD,0x00AD),
                listOf(0x034F,0x034F),listOf(0x061C,0x061C),listOf(0x115F,0x115F),listOf(0x1160,0x1160),
                listOf(0x17B4,0x17B4),listOf(0x17B5,0x17B5),listOf(0x180B,0x180F),listOf(0x1680,0x1680),
                listOf(0x2000,0x200F),listOf(0x2028,0x202F),listOf(0x205F,0x206F),listOf(0x3000,0x3000),
                listOf(0x3164,0x3164),listOf(0xFE00,0xFE0F),listOf(0xFEFF,0xFEFF),listOf(0xFFA0,0xFFA0),
                listOf(0xFFF9,0xFFFB),listOf(0x1BCA0,0x1BCA3),listOf(0x1D173,0x1D17A),
                listOf(0xE0000,0xE007F),listOf(0xE0100,0xE01EF))
            val ranges=grammar.getJSONArray("hiddenCodePointRanges")
            require(ranges.values().all {it is org.json.JSONArray && it.length()==2 && it.values().all {point->point is Int || point is Long}})
            require(same(ranges,org.json.JSONArray(hidden)))
            fun word(value:Any):String {
                require(value is String && value.isNotEmpty() && '\u0000' !in value && '\n' !in value && '\r' !in value)
                return value
            }
            val bindings=setOf("P","I","E","B","package","port","url","userId")
            HelperWire.closed(table.getJSONObject("bindings"),*bindings.toTypedArray())
            bindings.forEach {word(table.getJSONObject("bindings").get(it))}
            require(same(table.getJSONObject("matching"),obj("wholeCommand" to true,"unknownOptions" to false,"duplicateOptions" to false,"extraOperands" to false)))
            val ids=mutableSetOf<String>()
            val constraints=setOf("numericOutput","countAtMost10","size56","appBoundedInterval","appBoundedDeadline","appKnownNumericEndpoint","singleEndpoint","httpsOnly","headersOnly","noRedirects","appFixedTimeout","discardBody","appFixedWriteOut","appSelectedURL","appBoundedWait","appFixedSize","localPhoneOnly")
            val macPaths=mapOf("sw_vers" to "/usr/bin/sw_vers","uname" to "/usr/bin/uname","sysctl" to "/usr/sbin/sysctl",
                "ps" to "/bin/ps","lsof" to "/usr/sbin/lsof","ifconfig" to "/sbin/ifconfig","route" to "/sbin/route",
                "netstat" to "/usr/sbin/netstat","pmset" to "/usr/bin/pmset","codesign" to "/usr/bin/codesign",
                "spctl" to "/usr/sbin/spctl","ping" to "/sbin/ping","nc" to "/usr/bin/nc","curl" to "/usr/bin/curl")
            for(platform in listOf("mac","phone")) {
                val profiles=table.getJSONArray(platform+"Profiles").values();require(profiles.isNotEmpty())
                for(entry in profiles) {
                    val row=entry as JSONObject
                    HelperWire.closed(row,"id","command","path","classification","grantEligible","forms","constraints")
                    val id=word(row.get("id"));val command=word(row.get("command"));val path=word(row.get("path"))
                    require(id.startsWith("$platform.") && ids.add(id) && command.matches(Regex("[a-z_]+")))
                    require(path==if(platform=="phone") "/system/bin/$command" else macPaths[command])
                    val kind=word(row.get("classification"))
                    require(kind in listOf("read","connectivity","mutation") && row.get("grantEligible")== (kind!="mutation"))
                    strings(row.getJSONArray("constraints").values());require(constraints.containsAll(row.getJSONArray("constraints").values()))
                    val forms=row.getJSONArray("forms").values();require(forms.isNotEmpty())
                    for(form in forms) {
                        val tokens=(form as org.json.JSONArray).values();require(tokens.isNotEmpty())
                        for(token in tokens) {
                            if(token is String) word(token)
                            else {
                                token as JSONObject
                                if(token.has("binding")) {HelperWire.closed(token,"binding");require(word(token.get("binding")) in bindings)}
                                else if(token.has("insert")) {
                                    HelperWire.closed(token,"insert");val inserted=token.getJSONObject("insert")
                                    if(inserted.has("literal")) {HelperWire.closed(inserted,"literal");word(inserted.get("literal"))}
                                    else {HelperWire.closed(inserted,"binding");require(word(inserted.get("binding")) in bindings)}
                                } else {
                                    HelperWire.closed(token,"oneOf");val values=token.getJSONArray("oneOf").values()
                                    strings(values);require(values.isNotEmpty());values.forEach {word(it)}
                                }
                            }
                        }
                    }
                }
            }
            val filters=table.getJSONArray("stdinFilters").values();require(filters.size==4)
            val seen=mutableSetOf<String>()
            for(entry in filters) {
                val row=entry as JSONObject
                HelperWire.closed(row,"id","command","paths","forms","valueOptions","fileOperands")
                val name=word(row.get("command"));require(name in listOf("grep","head","tail","wc") && seen.add(name) && row.get("fileOperands")==false)
                require(row.get("id")=="filter.$name")
                val paths=row.getJSONObject("paths");HelperWire.closed(paths,"mac","phone")
                require(paths.get("mac")=="/usr/bin/$name" && paths.get("phone")=="/system/bin/$name")
                fun subsets(options:List<String>):List<List<String>> = options.reversed().fold(listOf(emptyList())) { result, option -> result+result.map {listOf(option)+it} }
                val forms=when(name) {
                    "grep"->subsets(listOf("-i","-v","-n","-c")).map {listOf("-F")+it+"-e"}
                    "wc"->subsets(listOf("-l","-c","-w"))
                    else->listOf(emptyList(),listOf("-n"),listOf("-c"))
                }
                val count=obj("type" to "decimal","minimum" to 1,"maximum" to 65536)
                val values=when(name) {"grep"->obj("-e" to obj("type" to "text"));"wc"->obj();else->obj("-n" to count,"-c" to count)}
                require(same(row.get("forms"),org.json.JSONArray(forms)) && same(row.get("valueOptions"),values))
            }

            val omitted=mutableSetOf<String>()
            for(entry in table.getJSONArray("phoneOmissions").values()) {
                val row=entry as JSONObject;HelperWire.closed(row,"command","reason")
                require(omitted.add(word(row.get("command"))));word(row.get("reason"))
            }
            val refusal=table.getJSONObject("macImmediateRefusal");HelperWire.closed(refusal,"commands","contextual","paths","hints")
            val reasons=mutableMapOf("sudo" to "privilegeEscalation","su" to "privilegeEscalation","security" to "secretAccess",
                "pbpaste" to "clipboardAccess","pbcopy" to "clipboardAccess","screencapture" to "screenCapture",
                "osascript" to "automation","open" to "externalLaunch","launchctl" to "externalLaunch","adb" to "adbRouteRequired")
            strings(refusal.getJSONArray("commands").values());require(refusal.getJSONArray("paths").values()==listOf("doppelStorage"))
            require(refusal.getJSONArray("commands").values().toSet()==reasons.keys)
            val expectedContexts=(listOf("write","delete","import","rename").map {listOf("defaults",it,"doppelPreferences")}+
                listOf("kill","killall","pkill").map {listOf(it,"signal","doppelProcess")}).toSet()
            val contexts=refusal.getJSONArray("contextual").values();require(contexts.size==expectedContexts.size)
            val seenContexts=mutableSetOf<List<String>>()
            for(entry in contexts) {
                val row=entry as JSONObject;HelperWire.closed(row,"command","operation","target")
                val context=listOf("command","operation","target").map {word(row.get(it))}
                require(context in expectedContexts && seenContexts.add(context))
            }
            listOf("doppelPreferences","doppelProcess","doppelStorage").forEach {reasons[it]=it}
            val hints=refusal.getJSONObject("hints");HelperWire.closed(hints,*reasons.keys.toTypedArray())
            for((key,reason) in reasons) {
                val hint=hints.getJSONObject(key);HelperWire.closed(hint,"reason","hint")
                require(hint.get("reason")==reason);word(hint.get("hint"))
            }
        }
    }
}
