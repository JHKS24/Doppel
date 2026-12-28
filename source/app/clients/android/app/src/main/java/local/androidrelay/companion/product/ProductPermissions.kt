package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import local.androidrelay.companion.guard.RestrictedSettingsGuide
import local.androidrelay.companion.guard.RestrictedSettingsState
import local.androidrelay.companion.notifications.RelayNotificationListenerService

class ProductPermissions(private val activity:Activity,private val changed:()->Unit){
    internal data class Step(val title:String,val description:String,val feature:String?,val granted:()->Boolean,
        val optional:Boolean=false,val runtimePermissions:Array<String> = emptyArray(),
        val restrictedFrom:Int?=null,val target:String=title,val launch:()->Unit)
    private var steps=listOf<Step>();private var index=0;private var waiting=false
    private var permissionCallbackPending=false
    private var settingsRequired=false
    private var explained=false
    private enum class Failure { DENIED, RESTRICTED, LAUNCH }
    private var failure:Failure?=null
    private var authorized:()->Boolean={true}
    private var flow=Any()
    private val settings=ProductSettings(activity)
    val currentFlow:Any get()=flow
    val inProgress:Boolean get()=index<steps.size && endedFlow!==flow
    var flowEnded:((Any)->Unit)?=null
    var askFiles:()->Boolean={false}
    private var endedFlow:Any?=null
    private var missingAtStart:List<String> = emptyList()
    private var scope=ALL
    private var returning=false
    private fun end(token:Any){if(endedFlow===token)return;endedFlow=token;flowEnded?.invoke(token)}
    fun begin(feature:String?=null,authorized:()->Boolean={true},explained:Boolean=false){
        val action=actionFor(feature)
        if(action!=AccessAction.CHECK_ALL && action!=AccessAction.ORDINARY){
            ProductComponents(activity,ProductTheme(activity)).help(UiText.text("권한 확인"),UiText.text(
                if(action==AccessAction.UNSUPPORTED) "선택한 권한을 찾지 못했어요. 설정의 ‘Mac에서 쓰는 기능’에서 쓸 기능을 골라 주세요."
                else "설정의 ‘Mac에서 쓰는 기능’에서 그 기능을 열고 설정이나 승인 버튼을 눌러 주세요."
            ))
            return
        }
        if(requestInProgress())return
        if(!authorized())return
        this.authorized=authorized;flow=Any()
        settingsRequired=false;this.explained=explained
        take(if(feature=="calls" && explained) MAC_CALLS else feature?:ALL)
        missingAtStart=steps.filter{!it.granted()}.map{it.title}
        if(steps.all{it.granted()}){
            if(feature==null)settings.prefs.edit().putBoolean("onboarded",true).apply()
            if(feature!=null || !askFiles())sayGranted(if(feature==null) "앱 권한을 확인했어요. 화면 공유 승인과 ADB 페어링은 Mac에서 쓰는 기능 > 폰 화면에서 따로 해 주세요."
                else ALREADY_GRANTED)
            end(flow)
            return
        }
        if(feature==null || explained)show() else introduce(feature)
    }
    private fun sayGranted(words:String)=ProductComponents(activity,ProductTheme(activity)).help(UiText.text("권한 확인"),UiText.text(words))
    private fun introduce(feature:String){
        val ticket=flow
        ProductPermissionSheets(activity).ask(feature,steps.filter{!it.granted()}.map{
            ProductPermissionSheets.Item(it.title,it.description,ProductPermissionSheets.glyph(feature,it.runtimePermissions.firstOrNull()))
        },{changed();end(ticket)}){if(ticket===flow && authorized()){explained=true;show()}}
    }
    fun beginContacts(authorized:()->Boolean={true},announce:Boolean=false,explained:Boolean=false)=beginOnly(CONTACTS,authorized,announce,explained)
    fun beginConnectionNotice()=beginOnly(NOTICE,{true},announce=true)
    fun beginBluetooth(authorized:()->Boolean={true},explained:Boolean=false)=beginOnly(NEARBY,authorized,announce=false,explained)
    private fun beginOnly(name:String,authorized:()->Boolean,announce:Boolean,explained:Boolean=false){
        if(requestInProgress() || !authorized())return
        this.authorized=authorized;flow=Any();settingsRequired=false;this.explained=explained
        take(name)
        if(steps.all{it.granted()}){changed();if(announce)sayGranted(ALREADY_GRANTED);end(flow);return}
        show()
    }
    private fun take(name:String){
        scope=name;index=0;missingAtStart=emptyList();failure=null
        steps=when(name){
            "calls",MAC_CALLS->callSteps(steps(),name==MAC_CALLS)
            CONTACTS->steps().filter{it.optional && it.feature=="calls"}
            NEARBY->steps().filter{Manifest.permission.BLUETOOTH_CONNECT in it.runtimePermissions}
            NOTICE->steps().filter{Manifest.permission.POST_NOTIFICATIONS in it.runtimePermissions}
            else->steps().filter{name==ALL || (it.feature==name && !it.optional)}
                .distinctBy{step->step.runtimePermissions.toList().ifEmpty{listOf(step.title)}}
        }
    }
    fun save(out:Bundle){
        if(!inProgress)return
        out.putBundle(SAVED,Bundle().apply{
            putString("scope",scope);putInt("index",index);putBoolean("waiting",waiting);putBoolean("pending",permissionCallbackPending)
            putBoolean("settings",settingsRequired);putBoolean("explained",explained);putStringArrayList("missing",ArrayList(missingAtStart))
            putString("failure",failure?.name)
        })
    }
    fun restore(state:Bundle?){
        val saved=state?.getBundle(SAVED)?:return
        take(saved.getString("scope")?:return)
        index=saved.getInt("index");waiting=saved.getBoolean("waiting");permissionCallbackPending=saved.getBoolean("pending")
        settingsRequired=saved.getBoolean("settings");explained=saved.getBoolean("explained");missingAtStart=saved.getStringArrayList("missing").orEmpty()
        failure=saved.getString("failure")?.let(Failure::valueOf)
        returning=!waiting
    }
    private fun requestInProgress():Boolean{
        if(!authorized()){waiting=false;permissionCallbackPending=false;steps=emptyList();flow=Any()}
        if(!waiting)return false
        ProductComponents(activity,ProductTheme(activity)).help(UiText.text("권한 확인"),
            UiText.text("권한 요청이 진행 중이에요. Android 확인을 마친 뒤 다시 선택해 주세요."))
        return true
    }
    fun requiredMissing():Boolean=steps().any{!it.optional && !it.granted()}
    fun onRequestPermissionsResult(requestCode:Int){
        when(requestCode){
            CODE -> resume(fromPermissionResult=true)
            MORE_PHOTOS -> ProductSignals.photoLibraryChanged()
        }
    }
    fun resume(fromPermissionResult:Boolean=false){
        if(!authorized()){waiting=false;permissionCallbackPending=false;steps=emptyList();flow=Any();return}
        if(returning){
            returning=false
            if(explained || scope in setOf(ALL,CONTACTS,NEARBY,NOTICE))show(failure) else introduce(scope)
            return
        }
        if(!waiting)return
        if(permissionCallbackPending && !fromPermissionResult)return
        if(fromPermissionResult && !permissionCallbackPending)return
        waiting=false
        permissionCallbackPending=false
        if(index<steps.size){
            val step=steps[index]
            if(!step.granted()){
                if(fromPermissionResult)settingsRequired=step.runtimePermissions
                    .filterNot{ProductDevice.granted(activity,it)}
                    .any{!activity.shouldShowRequestPermissionRationale(it)}
                ProductSignals.changed()
                if(restricted(step.restrictedFrom,Build.VERSION.SDK_INT,step.runtimePermissions.isNotEmpty(),settingsRequired){RestrictedSettingsState.read(activity)}){
                    settingsRequired=false
                    show(Failure.RESTRICTED)
                    return
                }
                show(Failure.DENIED)
                return
            }
            settingsRequired=false;index++
        }
        ProductSignals.changed();show()
    }
    private fun show(failure:Failure?=null){
        if(!authorized())return
        this.failure=failure
        if(index>=steps.size){settings.prefs.edit().putBoolean("onboarded",true).apply();changed();if(scope==ALL)askFiles();end(flow);return}
        val step=steps[index]
        if(step.granted()){settingsRequired=false;index++;show();return}
        val choices=stepChoices(failure!=null,settingsRequired,step.runtimePermissions.isNotEmpty(),failure==Failure.RESTRICTED,explained)
        if(choices.isEmpty()){launch(step,false);return}
        val ticket=flow
        val actions=choices.map{choice->
            ProductDialogAction(UiText.text(choice.label),choice.role){
                if(ticket===flow && authorized())when(choice.kind){
                    StepChoiceKind.APP_SETTINGS->launch(step,true)
                    StepChoiceKind.SKIP->{settingsRequired=false;index++;show()}
                    StepChoiceKind.LAUNCH->launch(step,settingsRequired)
                }
            }
        }
        val position=missingAtStart.indexOf(step.title)+1
        val progress=ProductEnableAll.progress(position,missingAtStart.size)
        val reason=when(failure){
            Failure.RESTRICTED->RestrictedSettingsGuide.lines(UiText.text(RETRY),step.target).joinToString("\n")
            Failure.DENIED->UiText.text(if(settingsRequired)
                "아직 허용되지 않았고 Android가 요청 창을 다시 표시하지 않을 수 있어요. ‘앱 설정 열기’에서 이 권한을 허용한 뒤 돌아와 주세요."
                else "아직 이 권한이 허용되지 않았어요. 다시 시도를 누르거나 건너뛰기를 선택해 주세요.")
            Failure.LAUNCH->UiText.format(UiText.permissionLaunchFailedKey, ProductName.app)
            null->null
        }
        ProductPermissionSheets(activity).step(if(progress.isEmpty()||position==0)step.title else "${step.title} ($progress)",
            step.description,reason,actions){changed();end(ticket)}
    }
    private fun launch(step:Step,applicationSettings:Boolean){
        if(!authorized())return
        waiting=true
        permissionCallbackPending=!applicationSettings && step.runtimePermissions.isNotEmpty()
        runCatching{
            if(applicationSettings)activity.startActivity(RestrictedSettingsGuide.appInfo(activity))
            else step.launch()
        }.onFailure{
            waiting=false;permissionCallbackPending=false
            show(Failure.LAUNCH)
        }
    }
    private fun permission(title:String,description:String,feature:String?,name:String,restrictedFrom:Int?=null)=Step(title,description,feature,
        {ProductDevice.granted(activity,name)},runtimePermissions=arrayOf(name),restrictedFrom=restrictedFrom){activity.requestPermissions(arrayOf(name),CODE)}
    private fun steps()=buildList {
        if(Build.VERSION.SDK_INT>=33)add(permission(UiText.text("연결 알림"),UiText.text("Mac 연결 상태와 Dopp 미리 알림을 폰 알림으로 보여 줘요."),null,Manifest.permission.POST_NOTIFICATIONS))
        add(Step(UiText.text("알림 받기"),UiText.text("폰 알림을 Mac에서 확인해요."),"notifications",{hasNotificationAccess(activity)},
            restrictedFrom=NOTIFICATIONS_RESTRICTED,target=activity.getString(local.androidrelay.companion.R.string.notification_access_label)){
            activity.startActivity(ProductAccess.notificationAccess(activity))
        })
        add(permission(UiText.text("문자 읽기"),UiText.text("Mac에서 문자와 RCS 대화를 확인해요."),"messages",Manifest.permission.READ_SMS,SMS_RESTRICTED))
        add(permission(UiText.text("문자 보내기"),UiText.text("Mac에서 쓴 문자를 폰을 통해 보내요."),"messages",Manifest.permission.SEND_SMS,SMS_RESTRICTED))
        add(permission(UiText.text("연락처"),UiText.text("문자와 통화에 저장된 이름을 표시해요. 연락처 권한 없이도 통화를 사용할 수 있어요."),"calls",Manifest.permission.READ_CONTACTS).copy(optional=true))
        add(permission(UiText.text("최근 통화"),UiText.text("Mac에서 통화 기록을 확인해요."),"calls",Manifest.permission.READ_CALL_LOG))
        add(permission(UiText.text("통화 상태"),UiText.text("Mac에서 수신과 통화 상태를 확인해요."),"calls",Manifest.permission.READ_PHONE_STATE))
        add(permission(UiText.text("전화 걸기"),UiText.text("Mac에서 누른 번호로 폰이 대신 전화를 걸어요."),"calls",Manifest.permission.CALL_PHONE))
        add(permission(UiText.text("전화 받기"),UiText.text("Mac에서 수신 전화를 받거나 거절해요."),"calls",Manifest.permission.ANSWER_PHONE_CALLS))
        add(permission(UiText.text("SIM 확인"),UiText.text("보낼 SIM을 고를 수 있게 해요. Android에서는 전화 권한으로 표시돼요."),"messages",Manifest.permission.READ_PHONE_STATE))
        if(Build.VERSION.SDK_INT>=31)add(permission(UiText.text("주변 기기"),UiText.text("헤드폰이 Mac과 폰에 함께 연결됐는지 확인해 통화 소리가 끊기지 않게 해요."),null,Manifest.permission.BLUETOOTH_CONNECT).copy(optional=true))
        if(Build.VERSION.SDK_INT>=33){
            val requested=if(Build.VERSION.SDK_INT>=34)arrayOf(Manifest.permission.READ_MEDIA_IMAGES,Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
                else arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
            add(Step(UiText.text("최근 사진"),UiText.text("Mac에서 최근 사진을 시간순으로 고를 수 있게 해요."),"photos",
                {hasPhotoAccess(activity)},runtimePermissions=requested){
                activity.requestPermissions(requested,CODE)
            })
        }else{
            add(permission(UiText.text("최근 사진"),UiText.text("Mac에서 최근 사진을 시간순으로 고를 수 있게 해요."),"photos",Manifest.permission.READ_EXTERNAL_STORAGE))
        }
        add(Step(UiText.text("백그라운드 연결"),UiText.text("배터리 제한을 줄이면 쓰지 않을 때도 연결을 유지하는 데 도움이 돼요."),null,
            {ProductAccess.backgroundAllowed(activity)}){
            activity.startActivity(ProductAccess.backgroundConnection(activity))
        })
    }
    companion object{
        const val CODE=910
        private const val MORE_PHOTOS=915
        private const val SAVED="permissionSteps"
        private const val ALL="all"
        private const val CONTACTS="contacts"
        private const val NEARBY="nearby"
        private const val MAC_CALLS="macCalls"
        internal fun callSteps(items:List<Step>,fromMac:Boolean):List<Step> {
            val required=items.filter{it.feature=="calls" && !it.optional}
            return if(fromMac) items.filter{Manifest.permission.BLUETOOTH_CONNECT in it.runtimePermissions} + required else required
        }
        private const val NOTICE="notice"
        internal const val NOTIFICATIONS_RESTRICTED=33
        internal const val SMS_RESTRICTED=35
        private const val RETRY="다시 시도"
        private const val ALREADY_GRANTED="이 기능의 일반 앱 권한은 이미 허용됐어요. 기능 켜기, 화면 공유 승인과 ADB 설정은 별도예요."
        internal fun restricted(from:Int?,sdk:Int,runtime:Boolean,settingsRequired:Boolean,state:()->RestrictedSettingsState):Boolean =
            from!=null && sdk>=from && (!runtime || settingsRequired) && state()!=RestrictedSettingsState.ALLOWED
        enum class StepChoiceKind { APP_SETTINGS, SKIP, LAUNCH }
        internal data class StepChoice(val kind:StepChoiceKind,val label:String,val role:ProductDialogAction.Role)
        internal fun stepChoices(failure:Boolean,settingsRequired:Boolean,runtime:Boolean,restricted:Boolean=false,explained:Boolean=false):List<StepChoice> = buildList{
            if(explained && !failure)return@buildList
            if(restricted)add(StepChoice(StepChoiceKind.APP_SETTINGS,RestrictedSettingsGuide.APP_INFO,ProductDialogAction.Role.SECONDARY))
            else if(failure && !settingsRequired && runtime)add(StepChoice(StepChoiceKind.APP_SETTINGS,"앱 설정 열기",ProductDialogAction.Role.SECONDARY))
            add(StepChoice(StepChoiceKind.SKIP,"건너뛰기",ProductDialogAction.Role.SECONDARY))
            add(StepChoice(StepChoiceKind.LAUNCH,when{
                settingsRequired->"앱 설정 열기"
                failure->RETRY
                else->"허용"
            },ProductDialogAction.Role.PRIMARY))
        }
        enum class AccessAction { CHECK_ALL, ORDINARY, FILES, CLIPBOARD, SCREEN, UNSUPPORTED }
        fun actionFor(feature:String?):AccessAction=when(feature){
            null->AccessAction.CHECK_ALL
            "notifications","messages","calls","photos"->AccessAction.ORDINARY
            "files"->AccessAction.FILES
            "clipboard"->AccessAction.CLIPBOARD
            "screen"->AccessAction.SCREEN
            else->AccessAction.UNSUPPORTED
        }
        fun hasNotificationAccess(context:android.content.Context):Boolean{
            val expected=ComponentName(context,RelayNotificationListenerService::class.java)
            return Settings.Secure.getString(context.contentResolver,"enabled_notification_listeners")?.split(':')?.mapNotNull(ComponentName::unflattenFromString)?.contains(expected)==true
        }
        fun hasMessagesAccess(context:android.content.Context):Boolean=
            listOf(Manifest.permission.READ_SMS,Manifest.permission.SEND_SMS,Manifest.permission.READ_PHONE_STATE)
                .all{ProductDevice.granted(context,it)}
        fun hasPartialPhotoAccess(context:android.content.Context):Boolean = Build.VERSION.SDK_INT>=34 &&
            !ProductDevice.granted(context,Manifest.permission.READ_MEDIA_IMAGES) &&
            ProductDevice.granted(context,Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        fun askMorePhotos(activity:Activity){
            if(Build.VERSION.SDK_INT>=34)activity.requestPermissions(arrayOf(Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED),MORE_PHOTOS)
        }
        fun hasPhotoAccess(context:android.content.Context):Boolean = when {
            Build.VERSION.SDK_INT>=34 -> ProductDevice.granted(context,Manifest.permission.READ_MEDIA_IMAGES)
                || ProductDevice.granted(context,Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            Build.VERSION.SDK_INT>=33 -> ProductDevice.granted(context,Manifest.permission.READ_MEDIA_IMAGES)
            else -> ProductDevice.granted(context,Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }
}

class ProductFileAccess(
    private val activity:Activity,
    private val settings:ProductSettings,
    private val folderRequestCode:Int,
    private val allFilesRequestCode:Int,
    private val permissionRequired:()->Boolean,
    private val allFilesGranted:()->Boolean,
    private val applyAllFilesChoice:()->Unit,
    private val saveFailed:(String)->Unit,
){
    var requestedForEnable=false
    var allFilesChoicePending=false
    var choosingForEnable:Boolean?=null
        private set

    fun chooseFileAccess(forEnable:Boolean){
        if(Build.VERSION.SDK_INT<30){
            chooseRecentFilesFolder(forEnable);return
        }
        choosingForEnable=forEnable
        ProductPermissionSheets(activity).files({chooseRecentFilesFolder(forEnable)},{chooseAllFilesScope(forEnable)},{cancelChoice(forEnable)}){choosingForEnable=null}
    }
    fun chooseRecentFilesFolder(forEnable:Boolean=false){
        launch(forEnable,allFiles=false,retry={chooseRecentFilesFolder(forEnable)}){
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION),
                folderRequestCode)
        }
    }
    fun chooseAllFilesScope(forEnable:Boolean=false){
        if(allFilesGranted()){applyAllFilesChoice();return}
        launch(forEnable,allFiles=true,retry={chooseAllFilesScope(forEnable)}){
            val appSettings=Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:${activity.packageName}"))
            val intent=if(appSettings.resolveActivity(activity.packageManager)!=null)appSettings
                else Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
            activity.startActivityForResult(intent,allFilesRequestCode)
        }
    }
    fun cancelled()=cancelChoice(requestedForEnable)
    private fun cancelChoice(forEnable:Boolean){
        if(forEnable && permissionRequired())saveChoice(false,settings::set)?.let(saveFailed)
    }
    private fun launch(forEnable:Boolean,allFiles:Boolean,retry:()->Unit,action:()->Unit){
        val previousForEnable=requestedForEnable
        val previousAllFiles=allFilesChoicePending
        requestedForEnable=forEnable
        if(allFiles)allFilesChoicePending=true
        try{action()}catch(_:Exception){
            requestedForEnable=previousForEnable
            allFilesChoicePending=previousAllFiles
            ProductComponents(activity,ProductTheme(activity)).message(UiText.text("파일 접근"),
                UiText.text("설정이나 승인 화면을 열지 못했어요. 다시 시도하거나 설정의 ‘Mac에서 쓰는 기능’에서 직접 열어 주세요."),
                failureChoices().map{choice->ProductDialogAction(UiText.text(choice.label),choice.role){
                    if(choice.kind==FileChoiceKind.CANCEL)cancelChoice(forEnable)else retry()
                }}, onCancel={cancelChoice(forEnable)})
        }
    }
    companion object{
        internal fun saveChoice(enabled:Boolean,save:(String,Boolean)->Unit):String?=try{
            save("files",enabled);null
        }catch(error:IllegalStateException){
            if(error.message!="unavailable")throw error
            UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요.")
        }
        enum class FileChoiceKind { CANCEL, RETRY }
        internal data class FileChoice(val kind:FileChoiceKind,val label:String,val role:ProductDialogAction.Role)
        internal fun failureChoices()=listOf(
            FileChoice(FileChoiceKind.CANCEL,"취소",ProductDialogAction.Role.SECONDARY),
            FileChoice(FileChoiceKind.RETRY,"다시 시도",ProductDialogAction.Role.PRIMARY))
    }
}

object ProductAccess {
    const val SCREEN_SETTINGS_ACTION="local.androidrelay.action.OPEN_SCREEN_SETTINGS"
    fun dispatch(feature:String?,enabled:(String)->Boolean,ordinary:(String?)->Unit,
        files:()->Unit,adb:()->Unit,reveal:(String)->Unit){
        val action=ProductPermissions.actionFor(feature)
        if(feature!=null && action!=ProductPermissions.Companion.AccessAction.UNSUPPORTED && !enabled(feature)){
            reveal(feature);return
        }
        when(action){
            ProductPermissions.Companion.AccessAction.FILES->files()
            ProductPermissions.Companion.AccessAction.CLIPBOARD->adb()
            ProductPermissions.Companion.AccessAction.SCREEN->reveal("screen")
            else->ordinary(feature)
        }
    }
    fun request(activity:Activity,feature:String?,enabled:(String)->Boolean,ordinary:(String?)->Unit,
        files:()->Unit,reveal:(String)->Unit)=launch(activity){
        dispatch(feature,enabled,ordinary,files,{openAdbSettings(activity)},reveal)
    }
    fun apart(settings:Intent)=settings.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
    fun notificationAccess(activity:Activity):Intent{
        val component=ComponentName(activity,RelayNotificationListenerService::class.java)
        val target=Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,component.flattenToString())
        return ProductAccess.apart(if(target.resolveActivity(activity.packageManager)!=null)target else Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
    }
    fun openNotificationAccess(activity:Activity)=launch(activity){activity.startActivity(notificationAccess(activity))}
    fun openAdbSettings(activity:Activity)=launch(activity){
        activity.startActivity(Intent(activity,local.androidrelay.companion.adb.OnDeviceAdbActivity::class.java))
    }
    fun backgroundAllowed(context:android.content.Context)=
        context.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(context.packageName)
    @android.annotation.SuppressLint("BatteryLife")
    fun backgroundConnection(context:android.content.Context)=if(backgroundAllowed(context))Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
        else Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,Uri.parse("package:${context.packageName}"))
    fun openSystemSettingsChange(activity:Activity)=launch(activity){
        activity.startActivity(Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS,Uri.parse("package:${activity.packageName}")))
    }
    fun openDndSettings(activity:Activity)=launch(activity){
        activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
    }
    fun openGuardAccessibility(activity:Activity)=launch(activity){
        activity.startActivity(Intent(activity,local.androidrelay.companion.guard.GuardSettingsActivity::class.java)
            .putExtra(local.androidrelay.companion.guard.GuardAccessibilityRequest.EXTRA,true))
    }
    const val SETTINGS_FEATURE_EXTRA="local.androidrelay.extra.SETTINGS_FEATURE"
    private val settingsFeatures=setOf("screen","files","photos","clipboard","connection")
    fun openFeatureSettings(activity:Activity,feature:String)=launch(activity){
        activity.startActivity(Intent(activity,local.androidrelay.companion.MainActivity::class.java)
            .setAction(SCREEN_SETTINGS_ACTION).putExtra(SETTINGS_FEATURE_EXTRA,feature)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))
    }
    fun consumeScreenSettings(intent:Intent,reveal:(String)->Unit):Boolean{
        if(intent.action!=SCREEN_SETTINGS_ACTION)return false
        intent.action=null
        val feature=runCatching{intent.getStringExtra(SETTINGS_FEATURE_EXTRA)}.getOrNull()?.takeIf{it in settingsFeatures}?:"screen"
        runCatching{intent.removeExtra(SETTINGS_FEATURE_EXTRA)}
        reveal(feature)
        return true
    }
    fun startScreenConsent(activity:Activity)=launch(activity){
        activity.startActivity(Intent(activity,local.androidrelay.companion.relay.CompositedCaptureActivity::class.java))
    }
    private fun launch(activity:Activity,action:()->Unit){
        try{action()}catch(_:Exception){
            ProductComponents(activity,ProductTheme(activity)).help(UiText.text("권한 확인"),
                UiText.text("설정이나 승인 화면을 열지 못했어요. 다시 시도하거나 설정의 ‘Mac에서 쓰는 기능’에서 직접 열어 주세요."))
        }
    }
}
