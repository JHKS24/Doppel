package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.sharing.RecentFileAccess

enum class FileAccessSummary { ALL_FILES, SELECTED_FOLDER, FOLDER_LOST, ALL_FILES_LOST, NOT_CHOSEN }

enum class FileRequestStep { FEATURE_PAGE, FOLDER, ALL_FILES }

object FileAccessPresentation {
    fun summary(access: RecentFileAccess, chosenScope: String?, rememberedFolder: Boolean): FileAccessSummary = when (access) {
        RecentFileAccess.ALL_FILES -> FileAccessSummary.ALL_FILES
        RecentFileAccess.SELECTED_FOLDER -> FileAccessSummary.SELECTED_FOLDER
        RecentFileAccess.PERMISSION_REQUIRED -> when {
            chosenScope == "folder" || (chosenScope == null && rememberedFolder) -> FileAccessSummary.FOLDER_LOST
            chosenScope == "all" -> FileAccessSummary.ALL_FILES_LOST
            else -> FileAccessSummary.NOT_CHOSEN
        }
    }

    fun line(summary: FileAccessSummary, folderName: String?): String = when (summary) {
        FileAccessSummary.ALL_FILES -> UiText.text("폰의 모든 파일을 Mac에서 볼 수 있어요.")
        FileAccessSummary.SELECTED_FOLDER -> folderName?.let { UiText.format("선택한 폴더만 공유해요: {0}", it) }
            ?: UiText.text("선택한 폴더만 공유해요.")
        FileAccessSummary.FOLDER_LOST -> UiText.text("폴더 접근을 다시 허용해 주세요. 공유할 폴더를 다시 선택하면 돼요.")
        FileAccessSummary.ALL_FILES_LOST -> UiText.text("모든 파일 접근을 다시 허용하거나 공유할 폴더를 선택해 주세요.")
        FileAccessSummary.NOT_CHOSEN -> ProductState.REQUIRED.label
    }

    fun folderNote(summary: FileAccessSummary): String? =
        if (summary == FileAccessSummary.SELECTED_FOLDER) UiText.text("허용한 폴더만 Mac에서 보여요.") else null

    fun reselectsFolder(summary: FileAccessSummary): Boolean = summary == FileAccessSummary.FOLDER_LOST

    fun requestStep(summary: FileAccessSummary, sdk: Int): FileRequestStep = when {
        sdk < 30 -> FileRequestStep.FEATURE_PAGE
        reselectsFolder(summary) -> FileRequestStep.FOLDER
        else -> FileRequestStep.ALL_FILES
    }

    fun isProblem(summary: FileAccessSummary): Boolean =
        summary != FileAccessSummary.ALL_FILES && summary != FileAccessSummary.SELECTED_FOLDER

    fun appliesAllFiles(explicitChoice: Boolean, granted: Boolean): Boolean = explicitChoice && granted
}
