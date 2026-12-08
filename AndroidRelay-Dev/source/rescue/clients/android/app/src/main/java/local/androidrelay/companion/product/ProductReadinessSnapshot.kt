package local.androidrelay.companion.product
internal class ProductReadinessSnapshot(private val approval: () -> Boolean, private val readiness: () -> Boolean) {
 val approved by lazy(approval)
 val ready by lazy { approved && readiness() }
}
