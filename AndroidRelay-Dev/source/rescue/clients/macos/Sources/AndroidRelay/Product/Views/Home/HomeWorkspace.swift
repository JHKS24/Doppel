import AndroidRelayCore
import AppKit
import SwiftUI

struct HomeCallRow: View {
    let call: CallHistoryPayload
    let canDial: Bool
    let dial: () -> Void
    private var name: String {
        if let displayName = call.displayName, !displayName.isEmpty { return displayName }
        return call.number.isEmpty ? L10n.render("알 수 없는 발신자") : call.number
    }
    var body: some View {
        let missed = call.direction == .missed
        let kind = RecentGroup.Kind.call(call.direction)
        HStack(spacing: 10) {
            Image(systemName: kind.symbol).frame(width: 20)
                .foregroundStyle(
                    missed
                        ? RelayStatusColor.danger
                        : call.direction == .outgoing ? RelayStatusColor.success : RelayStatusColor.supporting
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                Text(kind.title).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(CallPresentation.dateLabel(call.startedAtEpochMilliseconds)).font(.callout.monospacedDigit())
                .foregroundStyle(missed ? RelayStatusColor.danger : .secondary).fixedSize()
            if canDial && PhoneRecipient.validated(call.number, forMessage: false) != nil {
                Button(action: dial) {
                    Image(systemName: "phone").frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(L10n.render("전화 걸기")).accessibilityLabel(L10n.render("전화 걸기") + ", " + name)
            }
        }
        .frame(minHeight: 38)
        .help(CallPresentation.clockSummary(call))
        .accessibilityElement(children: .contain)
    }
}
