package local.androidrelay.companion.adb

internal class RetainedShellRetirementFence<T : Any>(private val alive: (T) -> Boolean) {
    private val retiring = linkedSetOf<T>()
    @Synchronized fun retire(value: T) { retiring.add(value) }
    @Synchronized fun isBusy(): Boolean {
        retiring.removeAll { value -> runCatching { !alive(value) }.getOrDefault(false) }
        return retiring.isNotEmpty()
    }
}
