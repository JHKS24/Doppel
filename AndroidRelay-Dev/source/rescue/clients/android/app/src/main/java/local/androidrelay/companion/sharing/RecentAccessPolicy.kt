package local.androidrelay.companion.sharing

enum class RecentFileAccess { ALL_FILES, SELECTED_FOLDER, PERMISSION_REQUIRED }
enum class RecentPermissionAction { REQUEST_PHOTOS, REQUEST_ALL_FILES, NONE }

object RecentAccessPolicy {
    fun fileAccess(allFilesGranted: Boolean, hasSelectedFolder: Boolean, selectedScope: String? = null,
        hasRememberedFolder: Boolean = hasSelectedFolder): RecentFileAccess = when {
        selectedScope == "folder" -> if (hasSelectedFolder) RecentFileAccess.SELECTED_FOLDER else RecentFileAccess.PERMISSION_REQUIRED
        selectedScope == "all" -> if (allFilesGranted) RecentFileAccess.ALL_FILES else RecentFileAccess.PERMISSION_REQUIRED
        hasRememberedFolder && !hasSelectedFolder -> RecentFileAccess.PERMISSION_REQUIRED
        hasSelectedFolder -> RecentFileAccess.SELECTED_FOLDER
        allFilesGranted -> RecentFileAccess.ALL_FILES
        else -> RecentFileAccess.PERMISSION_REQUIRED
    }

    fun permissionAction(
        feature: String,
        photoGranted: Boolean,
        allFilesGranted: Boolean,
        hasSelectedFolder: Boolean,
    ): RecentPermissionAction = when (feature) {
        "photos" -> if (photoGranted) RecentPermissionAction.NONE else RecentPermissionAction.REQUEST_PHOTOS
        "files" -> if (fileAccess(allFilesGranted, hasSelectedFolder) == RecentFileAccess.PERMISSION_REQUIRED) {
            RecentPermissionAction.REQUEST_ALL_FILES
        } else RecentPermissionAction.NONE
        else -> RecentPermissionAction.NONE
    }
}
