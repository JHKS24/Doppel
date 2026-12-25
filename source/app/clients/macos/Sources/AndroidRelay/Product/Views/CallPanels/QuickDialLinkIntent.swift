import AndroidRelayCore
import SwiftUI

enum QuickDialLinkIntent: Equatable {
    case ready(String)
    case invalidNumber
    case phoneChanged
    case blocked(String)

    static func state(intentDevice: String?, currentDevice: String?, query: String, blockedReason: String?) -> Self {
        guard let intentDevice, intentDevice == currentDevice else { return .phoneChanged }
        guard let number = PhoneRecipient.validated(query, forMessage: false) else { return .invalidNumber }
        if let blockedReason { return .blocked(blockedReason) }
        return .ready(number)
    }

    var number: String? { if case .ready(let number) = self { number } else { nil } }

    var title: String {
        switch self {
        case .ready(let number): L10n.render("\(number) 번호로 전화할까요?")
        case .invalidNumber: L10n.render("전화번호를 확인해 주세요.")
        case .phoneChanged: L10n.render("폰이 바뀌어 이 링크로는 걸 수 없어요.")
        case .blocked(let reason): reason
        }
    }

    var detail: String? {
        switch self {
        case .ready, .invalidNumber, .blocked: L10n.render("링크에서 받은 번호예요. 위에서 번호를 고칠 수 있어요.")
        case .phoneChanged: nil
        }
    }
}

struct QuickDialLinkConfirmation: View {
    let state: QuickDialLinkIntent
    let busy: Bool
    let cancel: () -> Void
    let call: (String) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
            Image(systemName: "link").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(state.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let detail = state.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button(L10n.render("취소"), action: cancel)
            Button(L10n.render("전화 걸기")) { if let number = state.number { call(number) } }
                .buttonStyle(RelayActionButtonStyle(prominent: true))
                .disabled(state.number == nil || busy)
                .accessibilityHint(L10n.render("폰으로 걸기"))
        }
        .padding(RelayMetrics.Spacing.l)
        .accessibilityElement(children: .contain)
    }
}
