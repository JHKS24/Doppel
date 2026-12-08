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
  private var detail: String {
    CallPresentation.clockSummary(call) + ", " + CallPresentation.dateLabel(call.startedAtEpochMilliseconds)
  }
  var body: some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
      Image(systemName: CallPresentation.symbol(call.direction)).frame(width: RelayMetrics.Size.iconLarge)
        .foregroundStyle(call.direction == .missed ? RelayStatusColor.danger : .secondary).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
        Text(name).font(.callout.weight(.medium)).lineLimit(1)
          .foregroundStyle(call.direction == .missed ? RelayStatusColor.danger : .primary)
        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: RelayMetrics.Spacing.xs)
      Button(action: dial) { Image(systemName: "phone") }
        .buttonStyle(.borderless)
        .disabled(!canDial || PhoneRecipient.validated(call.number, forMessage: false) == nil)
        .help(L10n.render("전화 걸기")).accessibilityLabel(L10n.render("전화 걸기") + ", " + name)
    }
    .accessibilityElement(children: .contain)
  }
}
