import AndroidRelayCore
import AppKit
import SwiftUI

struct HomeCallRow: View {
    let call: CallHistoryPayload
    let canDial: Bool
    var country: String? = nil
    let dial: () -> Void
    var body: some View {
        let missed = call.direction == .missed
        let kind = RecentGroup.Kind.call(call.direction)
        let displayName = call.displayName.flatMap { $0.isEmpty || $0 == call.number ? nil : $0 }
        let showsNumber = displayName == nil && !call.number.isEmpty
        let name =
            displayName
            ?? (showsNumber ? RecentGroup.displayNumber(call.number, country: country) : L10n.render("알 수 없는 발신자"))
        HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: kind.symbol).frame(width: RelayMetrics.Size.iconMedium)
                .foregroundStyle(
                    missed
                        ? RelayStatusColor.danger
                        : call.direction == .outgoing ? RelayStatusColor.success : RelayStatusColor.supporting
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                    .minimumScaleFactor(showsNumber ? 0.8 : 1)
                    .truncationMode(showsNumber ? .middle : .tail)
                Text(kind.title).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: RelayMetrics.Spacing.xs)
            Text(CallPresentation.dateLabel(call.startedAtEpochMilliseconds)).font(.callout.monospacedDigit())
                .foregroundStyle(missed ? RelayStatusColor.danger : .secondary).fixedSize()
            if canDial && PhoneRecipient.validated(call.number, forMessage: false) != nil {
                Button(action: dial) { Image(systemName: "phone") }
                    .buttonStyle(RelayActionButtonStyle(iconOnly: true))
                    .help(L10n.render("전화 걸기")).accessibilityLabel(L10n.render("전화 걸기") + ", " + name)
            }
        }
        .frame(minHeight: 38)
        .help(CallPresentation.clockSummary(call))
        .accessibilityElement(children: .contain)
    }
}
