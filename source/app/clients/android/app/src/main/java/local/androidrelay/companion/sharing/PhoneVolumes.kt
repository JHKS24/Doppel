package local.androidrelay.companion.sharing

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.MediaStore
import local.androidrelay.companion.UiText
import java.io.File

internal data class PhoneVolume(val name: String, val media: String?, val root: File, val previousNames: Set<String> = emptySet())

internal class MountedVolumes {
    private var volumes: PhoneVolumes? = null

    @Synchronized fun current(read: () -> PhoneVolumes) = volumes ?: read().also { volumes = it }

    @Synchronized fun refresh(read: () -> PhoneVolumes): Boolean {
        val previous = volumes
        volumes = read()
        return previous != volumes
    }
}

internal data class PhoneVolumes(private val primaryRoot: File, val others: List<PhoneVolume>) {
    class Place(private val volume: PhoneVolume, val path: String) {
        val root get() = volume.root
        val media get() = volume.media
        fun named(relative: String) = joined(volume.name, relative)
        fun directory() = RecentFileContainment.resolve(root, File(root, path), directory = true)
    }

    private val inner = PhoneVolume("", MediaStore.VOLUME_EXTERNAL_PRIMARY, primaryRoot)

    fun holding(file: File): File = if (file.startsWith(primaryRoot)) primaryRoot
        else others.firstOrNull { file.startsWith(it.root) }?.root ?: throw java.io.FileNotFoundException()

    fun place(folder: String): Place {
        val name = folder.substringBefore('/')
        val volume = others.firstOrNull { it.name == name }
            ?: others.singleOrNull { it.media.equals(name, true) || name in it.previousNames }
                ?.takeUnless { File(primaryRoot, folder).exists() }
            ?: return Place(inner, folder)
        return Place(volume, folder.substringAfter('/', ""))
    }

    fun forBrowsing(context: Context): PhoneVolumes {
        val names by lazy { context.getSharedPreferences("phone.volume.names", Context.MODE_PRIVATE) }
        return copy(others = named(primaryRoot, others).map { volume ->
            val id = volume.media?.lowercase() ?: return@map volume
            val previous = names.getStringSet(id, null).orEmpty()
            if (volume.name !in previous) names.edit().putStringSet(id, previous + volume.name).apply()
            volume.copy(previousNames = previous)
        })
    }

    fun root(media: String?): File? = (others + inner).firstOrNull { it.media == media }?.root

    private fun documentVolume(treeId: String): PhoneVolume? {
        val storage = treeId.substringBefore(':')
        return if (storage.equals("primary", true)) inner else others.firstOrNull { it.media.equals(storage, true) }
    }

    fun documentRoot(treeId: String): File? = documentVolume(treeId)?.root

    fun documentName(treeId: String): String? = documentVolume(treeId)?.let {
        joined(it.name, treeId.substringAfter(':', "").trim('/')).ifEmpty { UiText.text("내장 저장 공간") }
    }

    fun album(media: String?, path: String): String = joined(others.firstOrNull { it.media == media }?.name.orEmpty(), path)

    companion object {
        private val mounted = MountedVolumes()

        @Suppress("DEPRECATION")
        val primary: File get() = Environment.getExternalStorageDirectory()

        private fun joined(vararg parts: String) = parts.filter(String::isNotEmpty).joinToString("/")

        fun forPaths(context: Context) = mounted.current { read(context) }

        fun of(context: Context) = forPaths(context).forBrowsing(context)

        private fun read(context: Context) = PhoneVolumes(primary,
            context.getSystemService(StorageManager::class.java)?.storageVolumes.orEmpty().mapNotNull { volume ->
                if (volume.isPrimary || volume.state != Environment.MEDIA_MOUNTED && volume.state != Environment.MEDIA_MOUNTED_READ_ONLY) return@mapNotNull null
                val media = (if (Build.VERSION.SDK_INT >= 30) volume.mediaStoreVolumeName else null) ?: volume.uuid?.lowercase()
                val root = if (Build.VERSION.SDK_INT >= 30) volume.directory else volume.uuid?.let { File("/storage", it) }
                root?.let { PhoneVolume(volume.getDescription(context).orEmpty(), media, it) }
            })

        fun observe(app: Context, changed: () -> Unit) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    if (mounted.refresh { read(app) }) changed()
                }
            }
            app.registerReceiver(receiver, IntentFilter(Intent.ACTION_LOCALE_CHANGED))
            app.registerReceiver(receiver, IntentFilter().apply {
                addAction(Intent.ACTION_MEDIA_MOUNTED)
                addAction(Intent.ACTION_MEDIA_UNMOUNTED)
                addAction(Intent.ACTION_MEDIA_REMOVED)
                addAction(Intent.ACTION_MEDIA_BAD_REMOVAL)
                addDataScheme("file")
            })
        }

        fun named(primary: File, found: List<PhoneVolume>): List<PhoneVolume> {
            val plain = found.map { it.copy(name = it.name.replace('/', ' ').trim(' ', '.').ifEmpty { it.root.name }) }
            return plain.map { volume ->
                val taken = plain.count { it.name.equals(volume.name, true) } > 1 || File(primary, volume.name).exists()
                if (taken) volume.copy(name = "${volume.name} (${volume.root.name})") else volume
            }
        }

        fun holding(context: Context, file: File): File = forPaths(context).holding(file)
    }
}
