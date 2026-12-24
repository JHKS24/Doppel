package local.androidrelay.companion.product.send

internal interface SentPhotos {
    enum class State { NONE, SENDING, SENT }

    fun state(photo: PhotoItem): State

    fun sentAt(photo: PhotoItem): Long?

    fun watch(changed: () -> Unit)

    fun unwatch(changed: () -> Unit)

    companion object {
        @Volatile var now: SentPhotos = object : SentPhotos {
            override fun state(photo: PhotoItem) = State.NONE
            override fun sentAt(photo: PhotoItem): Long? = null
            override fun watch(changed: () -> Unit) = Unit
            override fun unwatch(changed: () -> Unit) = Unit
        }
    }
}
