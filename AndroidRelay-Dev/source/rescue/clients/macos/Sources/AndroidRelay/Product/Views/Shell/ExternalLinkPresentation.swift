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
        if links.pendingMessage != nil {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Image(systemName: "link").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(L10n.render("기존 초안을 바꿀까요?")).font(.callout.weight(.semibold))
                    Text(
                        links.pendingMessage?.number.isEmpty == true
                            ? L10n.render("링크로 받은 내용으로 바꾸고 받는 사람은 비워요. 바꾸지 않으면 지금 초안을 그대로 둬요.")
                            : L10n.render("링크로 받은 받는 사람과 내용으로 바꿔요. 바꾸지 않으면 지금 초안을 그대로 둬요.")
                    )
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RelayMetrics.Spacing.s)
                Button(L10n.render("그대로 두기")) { links.discardPendingMessage() }
                Button(L10n.render("바꾸기")) { links.applyMessagePrefill(replacingDraft: true) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(RelayMetrics.Spacing.l)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
            .accessibilityElement(children: .contain)
        }
    }
}
