package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import local.androidrelay.companion.notifications.RelayNotificationListenerService

class ProductPermissions(private val activity:Activity,private val changed:()->Unit){
    private data class Step(val title:String,val description:String,val feature:String?,val granted:()->Boolean,
        val optional:Boolean=false,val runtimePermissions:Array<String> = emptyArray(),val launch:()->Unit)
    private var steps=listOf<Step>();private var index=0;private var waiting=false
    private var permissionCallbackPending=false
    private var settingsRequired=false
    private var authorized:()->Boolean={true}
    private var flow=Any()
    private val settings=ProductSettings(activity)
    val currentFlow:Any get()=flow
    var flowEnded:((Any)->Unit)?=null
    private var endedFlow:Any?=null
    private var missingAtStart:List<String> = emptyList()
    private fun end(token:Any){if(endedFlow===token)return;endedFlow=token;flowEnded?.invoke(token)}
    fun begin(feature:String?=null,authorized:()->Boolean={true}){
        val action=actionFor(feature)
        if(action!=AccessAction.CHECK_ALL && action!=AccessAction.ORDINARY){
            ProductComponents(activity,ProductTheme(activity)).help(UiText.text("권한 확인"),UiText.text(
                if(action==AccessAction.UNSUPPORTED) "선택한 권한 항목을 찾을 수 없어요. 설정 > 기능과 권한에서 사용할 기능을 선택해 주세요."
                else "이 기능은 일반 앱 권한 요청으로 승인하지 않아요. 설정 > 기능과 권한에서 해당 기능의 설정 또는 승인 버튼을 선택해 주세요."
            ))
            return
        }
        if(requestInProgress())return
        if(!authorized())return
        this.authorized=authorized;flow=Any()
        settingsRequired=false
        steps=steps().filter{feature==null || (it.feature==feature && !it.optional)}
            .distinctBy{step->step.runtimePermissions.toList().ifEmpty{listOf(step.title)}};index=0
        missingAtStart=steps.filter{!it.granted()}.map{it.title}
        if(steps.all{it.granted()}){
            if(feature==null)settings.prefs.edit().putBoolean("onboarded",true).apply()
            ProductComponents(activity,ProductTheme(activity)).help(UiText.text("권한 확인"), UiText.text(
                if(feature==null) "일반 앱 권한을 확인했어요. 화면 공유 승인은 기능과 권한의 화면에서, ADB 설정은 기기와 연결의 ADB 페어링에서 별도로 진행해 주세요."
                else "이 기능의 일반 앱 권한은 이미 허용됐어요. 기능 켜기, 화면 공유 승인과 ADB 설정은 별도예요."
            ))
            end(flow)
            return
        }
        show()
    }
    fun beginContacts(authorized:()->Boolean={true}){
        if(requestInProgress())return
        if(!authorized())return
        this.authorized=authorized;flow=Any()
        settingsRequired=false
        steps=steps().filter{it.optional && it.feature=="calls"};index=0
        if(steps.all{it.granted()}){end(flow);return}
        show()
    }
    fun beginBluetooth(authorized:()->Boolean={true}){
        if(requestInProgress() || !authorized())return
        this.authorized=authorized;flow=Any();settingsRequired=false
        steps=steps().filter{Manifest.permission.BLUETOOTH_CONNECT in it.runtimePermissions};index=0
        if(steps.all{it.granted()}){changed();end(flow);return}
        show()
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
        if(requestCode==CODE)resume(fromPermissionResult=true)
    }
    fun resume(fromPermissionResult:Boolean=false){
        if(!authorized()){waiting=false;permissionCallbackPending=false;steps=emptyList();flow=Any();return}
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
                show(UiText.text(if(settingsRequired)
                    "아직 허용되지 않았고 Android가 요청 창을 다시 표시하지 않을 수 있어요. 앱 설정 열기에서 이 권한을 허용한 뒤 돌아와 주세요."
                    else "아직 이 권한이 허용되지 않았어요. 다시 시도를 누르거나 건너뛰기를 선택해 주세요."))
                return
            }
            settingsRequired=false;index++
        }
        ProductSignals.changed();show()
    }
    private fun show(failure:String?=null){
        if(!authorized())return
        if(index>=steps.size){settings.prefs.edit().putBoolean("onboarded",true).apply();changed();end(flow);return}
        val step=steps[index]
        if(step.granted()){settingsRequired=false;index++;show();return}
        val ticket=flow
        val actions=stepChoices(failure!=null,settingsRequired,step.runtimePermissions.isNotEmpty()).map{choice->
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
        ProductComponents(activity,ProductTheme(activity)).message(if(progress.isEmpty()||position==0)step.title else "${step.title} ($progress)",
            if(failure==null)step.description else "${step.description}\n\n$failure",actions){changed();end(ticket)}
    }
    private fun launch(step:Step,applicationSettings:Boolean){
        if(!authorized())return
        waiting=true
        permissionCallbackPending=!applicationSettings && step.runtimePermissions.isNotEmpty()
        runCatching{
            if(applicationSettings)activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${activity.packageName}")))
            else step.launch()
        }.onFailure{
            waiting=false;permissionCallbackPending=false
            show(UiText.format(UiText.permissionLaunchFailedKey, ProductName.app))
        }
    }
    private fun permission(title:String,description:String,feature:String?,name:String)=Step(title,description,feature,
        {ProductDevice.granted(activity,name)},runtimePermissions=arrayOf(name)){activity.requestPermissions(arrayOf(name),CODE)}
    private fun steps()=buildList {
        if(Build.VERSION.SDK_INT>=33)add(permission(UiText.text("연결 알림"),UiText.text("Mac 연결 상태를 알림에서 확인해요."),null,Manifest.permission.POST_NOTIFICATIONS))
        add(Step(UiText.text("알림 받기"),UiText.text("휴대폰 알림을 Mac에서 확인해요."),"notifications",{hasNotificationAccess(activity)}){
            val component=ComponentName(activity,RelayNotificationListenerService::class.java)
            val target=Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,component.flattenToString())
            if(target.resolveActivity(activity.packageManager)!=null)activity.startActivity(target)else activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        })
        add(permission(UiText.text("문자 읽기"),UiText.text("Mac에서 최근 대화를 확인해요."),"messages",Manifest.permission.READ_SMS))
        add(permission(UiText.text("문자 보내기"),UiText.text("Mac에서 쓴 문자를 휴대폰으로 보내요."),"messages",Manifest.permission.SEND_SMS))
        add(permission(UiText.text("연락처"),UiText.text("문자와 통화에 저장된 이름을 표시해요. 연락처 권한 없이도 통화를 사용할 수 있어요."),"calls",Manifest.permission.READ_CONTACTS).copy(optional=true))
        add(permission(UiText.text("최근 통화"),UiText.text("Mac에서 통화 기록을 확인해요."),"calls",Manifest.permission.READ_CALL_LOG))
        add(permission(UiText.text("전화 상태"),UiText.text("Mac에서 수신과 통화 상태를 확인해요."),"calls",Manifest.permission.READ_PHONE_STATE))
        add(permission(UiText.text("전화 걸기"),UiText.text("Mac에서 누른 번호로 휴대폰이 대신 전화를 걸어요."),"calls",Manifest.permission.CALL_PHONE))
        add(permission(UiText.text("전화 받기"),UiText.text("Mac에서 수신 전화를 받거나 거절해요."),"calls",Manifest.permission.ANSWER_PHONE_CALLS))
        add(permission(UiText.text("SIM 확인"),UiText.text("기존 대화에 같은 SIM으로 답장하고 보낼 SIM을 고를 수 있게 해요. Android에서는 전화 권한으로 표시돼요."),"messages",Manifest.permission.READ_PHONE_STATE))
        if(Build.VERSION.SDK_INT>=31)add(permission(UiText.text("주변 기기"),UiText.text("헤드폰이 Mac과 휴대폰에 함께 연결됐는지 확인해 통화 소리가 끊기지 않게 해요."),"calls",Manifest.permission.BLUETOOTH_CONNECT))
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
            {activity.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(activity.packageName)}){
            activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        })
    }
    companion object{
        const val CODE=910
        enum class StepChoiceKind { APP_SETTINGS, SKIP, LAUNCH }
        internal data class StepChoice(val kind:StepChoiceKind,val label:String,val role:ProductDialogAction.Role)
        internal fun stepChoices(failure:Boolean,settingsRequired:Boolean,runtime:Boolean):List<StepChoice> = buildList{
            if(failure && !settingsRequired && runtime)add(StepChoice(StepChoiceKind.APP_SETTINGS,"앱 설정 열기",ProductDialogAction.Role.SECONDARY))
            add(StepChoice(StepChoiceKind.SKIP,"건너뛰기",ProductDialogAction.Role.SECONDARY))
            add(StepChoice(StepChoiceKind.LAUNCH,when{
                settingsRequired->"앱 설정 열기"
                failure->"다시 시도"
                else->"켜기"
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
){
    var requestedForEnable=false
    var allFilesChoicePending=false

    fun chooseFileAccess(forEnable:Boolean){
        if(Build.VERSION.SDK_INT<30){
            chooseRecentFilesFolder(forEnable);return
        }
        ProductComponents(activity,ProductTheme(activity)).message(UiText.text("파일 액세스"),
            UiText.text("선택한 폴더와 하위 폴더를 Mac에서 볼 수 있어요. 쓰기를 허용하면 Mac에서 파일을 저장하고 폴더를 만들 수 있어요. ‘모든 파일’은 휴대폰 저장소 전체에 접근해요."),
            scopeChoices().map{choice->ProductDialogAction(UiText.text(choice.label),choice.role){
                when(choice.kind){
                    FileChoiceKind.ALL_FILES->chooseAllFilesScope(forEnable)
                    FileChoiceKind.CANCEL->cancelChoice(forEnable)
                    FileChoiceKind.FOLDER,FileChoiceKind.RETRY->chooseRecentFilesFolder(forEnable)
                }
            }}, onCancel={cancelChoice(forEnable)})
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
    private fun cancelChoice(forEnable:Boolean){
        if(forEnable && permissionRequired())settings.set("files",false)
    }
    private fun launch(forEnable:Boolean,allFiles:Boolean,retry:()->Unit,action:()->Unit){
        val previousForEnable=requestedForEnable
        val previousAllFiles=allFilesChoicePending
        requestedForEnable=forEnable
        if(allFiles)allFilesChoicePending=true
        try{action()}catch(_:Exception){
            requestedForEnable=previousForEnable
            allFilesChoicePending=previousAllFiles
            ProductComponents(activity,ProductTheme(activity)).message(UiText.text("파일 액세스"),
                UiText.text("선택한 기능의 설정 또는 승인 화면을 열지 못했어요. 같은 버튼으로 다시 시도해 주세요. 기능과 권한 또는 기기와 연결에서 직접 설정할 수도 있어요."),
                failureChoices().map{choice->ProductDialogAction(UiText.text(choice.label),choice.role){
                    if(choice.kind==FileChoiceKind.CANCEL)cancelChoice(forEnable)else retry()
                }}, onCancel={cancelChoice(forEnable)})
        }
    }
    companion object{
        enum class FileChoiceKind { CANCEL, ALL_FILES, FOLDER, RETRY }
        internal data class FileChoice(val kind:FileChoiceKind,val label:String,val role:ProductDialogAction.Role)
        internal fun scopeChoices()=listOf(
            FileChoice(FileChoiceKind.CANCEL,"취소",ProductDialogAction.Role.SECONDARY),
            FileChoice(FileChoiceKind.ALL_FILES,"모든 파일",ProductDialogAction.Role.SECONDARY),
            FileChoice(FileChoiceKind.FOLDER,"선택한 폴더만 공유",ProductDialogAction.Role.PRIMARY))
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
    fun openAdbSettings(activity:Activity)=launch(activity){
        activity.startActivity(Intent(activity,local.androidrelay.companion.adb.OnDeviceAdbActivity::class.java))
    }
    fun openDndSettings(activity:Activity)=launch(activity){
        activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
    }
    const val SETTINGS_FEATURE_EXTRA="local.androidrelay.extra.SETTINGS_FEATURE"
    private val settingsFeatures=setOf("screen","files","photos","clipboard")
    fun openScreenSettings(activity:Activity)=openFeatureSettings(activity,"screen")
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
                UiText.text("선택한 기능의 설정 또는 승인 화면을 열지 못했어요. 같은 버튼으로 다시 시도해 주세요. 기능과 권한 또는 기기와 연결에서 직접 설정할 수도 있어요."))
        }
    }
}
