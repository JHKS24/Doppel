package local.androidrelay.companion.clipboard
internal class ClipboardPublicationState {
 var dispatched = false
 val mayDelete get() = !dispatched
}
