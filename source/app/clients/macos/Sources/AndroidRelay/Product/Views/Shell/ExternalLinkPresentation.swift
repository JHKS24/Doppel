import AndroidRelayCore
import SwiftUI

private struct ExternalPhoneLinksKey: EnvironmentKey {
    static let defaultValue: ExternalPhoneLinks? = nil
}

extension EnvironmentValues {
    var externalPhoneLinks: ExternalPhoneLinks? {
        get { self[ExternalPhoneLinksKey.self] }
        set { self[ExternalPhoneLinksKey.self] = newValue }
    }
}

struct MessagePrefillConflictNotice: View {
    @ObservedObject var links: ExternalPhoneLinks

    var body: some View {
        if let rejected = links.rejectedMessage {
            MessageInlineNotice(symbol: "exclamationmark.circle", text: rejected.text)
        }
        if let pending = links.pendingMessage {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Image(systemName: "link").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(L10n.render("기존 초안을 바꿀까요?")).font(.callout.weight(.semibold))
                    Text(
                        pending.number.isEmpty
                            ? L10n.render("링크로 받은 내용으로 바꾸고 받는 사람은 비워요. 바꾸지 않으면 지금 초안을 그대로 둬요.")
                            : L10n.render("받는 사람을 \(pending.number) 번호로 바꾸고 지금 쓰던 글과 첨부를 지워요.")
                    )
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RelayMetrics.Spacing.m)
                Button(L10n.render("그대로 두기")) { links.discardPendingMessage() }
                Button(L10n.render("바꾸기")) { links.applyMessagePrefill(replacingDraft: true) }
                    .buttonStyle(RelayActionButtonStyle(prominent: true))
            }
            .padding(RelayMetrics.Spacing.l)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
            .accessibilityElement(children: .contain)
        }
    }
}

extension ExternalPhoneLinks.RejectedMessage {
    var text: String {
        switch self {
        case .number: L10n.render("링크의 번호로는 문자를 보낼 수 없어요.")
        case .body: L10n.render("링크의 문자 내용이 너무 길거나 두 번 들어 있어 넣지 않았어요.")
        }
    }
}
