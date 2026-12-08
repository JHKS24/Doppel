package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.sharing.RecentFileAccess

enum class FileAccessSummary { ALL_FILES, SELECTED_FOLDER, FOLDER_LOST, ALL_FILES_LOST, NOT_CHOSEN }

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
        FileAccessSummary.ALL_FILES -> UiText.text("휴대폰의 모든 파일을 Mac에서 볼 수 있어요.")
        FileAccessSummary.SELECTED_FOLDER -> folderName?.let { UiText.format("선택한 폴더만 공유해요: {0}", it) }
            ?: UiText.text("선택한 폴더만 공유해요.")
        FileAccessSummary.FOLDER_LOST -> UiText.text("폴더 접근을 다시 허용해 주세요. 공유할 폴더를 다시 선택하면 돼요.")
        FileAccessSummary.ALL_FILES_LOST -> UiText.text("모든 파일 접근이 꺼져 있어요. 다시 허용하거나 공유할 폴더를 선택해 주세요.")
        FileAccessSummary.NOT_CHOSEN -> UiText.text("공유할 폴더를 선택하거나 모든 파일 접근을 허용해 주세요.")
    }

    fun action(summary: FileAccessSummary): String = when (summary) {
        FileAccessSummary.ALL_FILES, FileAccessSummary.SELECTED_FOLDER -> UiText.text("공유 범위 변경")
        FileAccessSummary.FOLDER_LOST -> UiText.text("폴더 다시 선택")
        FileAccessSummary.ALL_FILES_LOST, FileAccessSummary.NOT_CHOSEN -> UiText.text("파일 접근 허용")
    }

    fun reselectsFolder(summary: FileAccessSummary): Boolean = summary == FileAccessSummary.FOLDER_LOST

    fun isProblem(summary: FileAccessSummary): Boolean =
        summary != FileAccessSummary.ALL_FILES && summary != FileAccessSummary.SELECTED_FOLDER

    fun appliesAllFiles(explicitChoice: Boolean, granted: Boolean): Boolean = explicitChoice && granted
}
