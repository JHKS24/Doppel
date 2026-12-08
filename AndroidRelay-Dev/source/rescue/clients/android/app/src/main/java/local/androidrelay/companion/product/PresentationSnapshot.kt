package local.androidrelay.companion.product

internal class PresentationSnapshot<T : Any> {
    private var value: T? = null
    private var revision = -1L
    @Synchronized fun update(transform: (T) -> T) { value = value?.let(transform) }
    @Synchronized fun read(presentationRevision: Long, refresh: Boolean, collect: () -> T): T {
        if (value == null || refresh || revision != presentationRevision) {
            value = collect()
            revision = presentationRevision
        }
        return checkNotNull(value)
    }
}
