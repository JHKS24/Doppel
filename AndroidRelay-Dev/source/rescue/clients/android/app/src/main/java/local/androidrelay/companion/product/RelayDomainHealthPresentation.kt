package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.protocolv2.V2Domain
import local.androidrelay.companion.relay.RelayObserverRegistration
import local.androidrelay.companion.relay.RelayObserverStatus

internal data class RelayDomainNotice(val domain: V2Domain, val title: String, val detail: String, val asksPermission: Boolean)

internal object RelayDomainHealthPresentation {
    private val optional = setOf(V2Domain.CONTACTS)

    fun notices(
        registrations: Collection<RelayObserverRegistration>,
        publicationFailures: Map<V2Domain, String>,
        enabled: (V2Domain) -> Boolean,
        covered: Set<V2Domain>,
        nowElapsedMs: Long,
    ): List<RelayDomainNotice> {
        val byDomain = registrations.groupBy { it.domain }
        return (byDomain.keys + publicationFailures.keys).filter(enabled).sortedBy { it.ordinal }.mapNotNull { domain ->
            val states = byDomain[domain].orEmpty()
            val unavailable = states.filter { it.status == RelayObserverStatus.UNAVAILABLE }
            val name = name(domain)
            when {
                states.any { it.status == RelayObserverStatus.PERMISSION } && domain !in covered && domain !in optional ->
                    RelayDomainNotice(domain, UiText.format("{0} 업데이트 감시를 쓸 수 없어요", name),
                        UiText.text("권한을 확인해 주세요. Mac에는 이전 내용이 보일 수 있어요."), asksPermission = true)
                unavailable.isNotEmpty() ->
                    RelayDomainNotice(domain, UiText.format("{0} 업데이트 감시를 쓸 수 없어요", name),
                        retry(unavailable.mapNotNull { it.retryAtElapsedMs }.minOrNull(), nowElapsedMs), asksPermission = false)
                publicationFailures[domain] == "size" ->
                    RelayDomainNotice(domain, UiText.format("{0} 목록이 너무 커요", name),
                        UiText.text("Mac에 보내지 못해 Mac에는 이전 목록이 보일 수 있어요."), asksPermission = false)
                publicationFailures[domain] != null ->
                    RelayDomainNotice(domain, UiText.format("{0} 업데이트를 보내지 못했어요", name),
                        UiText.text("Mac에는 이전 내용이 보일 수 있어요."), asksPermission = false)
                else -> null
            }
        }
    }

    fun name(domain: V2Domain): String = when (domain) {
        V2Domain.DEVICE -> UiText.text("기기 상태")
        V2Domain.CALLS -> UiText.text("전화")
        V2Domain.MESSAGES -> UiText.text("문자")
        V2Domain.CONTACTS -> UiText.text("연락처")
        V2Domain.NOTIFICATIONS -> UiText.text("알림")
        V2Domain.MEDIA -> UiText.text("미디어")
        V2Domain.APPS -> UiText.text("앱")
        V2Domain.FILES -> UiText.text("파일")
        V2Domain.PHOTOS -> UiText.text("사진")
        V2Domain.CLIPBOARD -> UiText.text("클립보드")
    }

    fun feature(domain: V2Domain): String? = when (domain) {
        V2Domain.CALLS -> "calls"
        V2Domain.MESSAGES -> "messages"
        V2Domain.NOTIFICATIONS, V2Domain.MEDIA -> "notifications"
        V2Domain.FILES -> "files"
        V2Domain.PHOTOS -> "photos"
        V2Domain.CLIPBOARD -> "clipboard"
        V2Domain.APPS -> "screen"
        V2Domain.DEVICE, V2Domain.CONTACTS -> null
    }

    private fun retry(retryAtElapsedMs: Long?, nowElapsedMs: Long): String {
        val minutes = retryAtElapsedMs?.let { ((it - nowElapsedMs + 59_999) / 60_000).coerceAtLeast(0) } ?: 0L
        return if (minutes == 0L) UiText.text("곧 자동으로 다시 시도해요. Mac에는 이전 내용이 보일 수 있어요.")
        else UiText.format("{0}분 뒤 자동으로 다시 시도해요. Mac에는 이전 내용이 보일 수 있어요.", minutes)
    }
}
