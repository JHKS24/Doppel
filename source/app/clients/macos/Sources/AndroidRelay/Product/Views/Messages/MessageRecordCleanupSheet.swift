import AndroidRelayCore
import SwiftUI

struct MessageRecordCleanupSheet: View {
    @ObservedObject var model: ProductPhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection = MessageRecordCleanupSelection.resolvedAndOldUnresolved
    @State private var days = 30
    @State private var confirming: MessageRecordCleanupPreview?
    @State private var outcome: (text: String, cleared: Bool)?

    var body: some View {
        let preview = model.previewMessageRecordCleanup(selection: selection, unresolvedOlderThanDays: days)
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            Text(L10n.render("전송 기록 정리")).font(.title2.weight(.semibold))
            Text(L10n.render("이 Mac에 남은 전송 기록은 \(preview.total)개예요. 지운 기록은 이 Mac에서만 사라지고 폰 전송은 취소되지 않아요."))
                .fixedSize(horizontal: false, vertical: true)
            Picker(L10n.render("지울 기록"), selection: $selection) {
                Text(L10n.render("확인된 기록만")).tag(MessageRecordCleanupSelection.resolvedOnly)
                Text(L10n.render("확인된 기록과 오래된 미확인 기록")).tag(MessageRecordCleanupSelection.resolvedAndOldUnresolved)
            }.pickerStyle(.radioGroup).disabled(model.messageRecordCleanupInProgress)
            if selection == .resolvedAndOldUnresolved {
                Picker(L10n.render("미확인 기록 기준"), selection: $days) {
                    ForEach(MessageRecordCleanupText.ageOptions, id: \.self) {
                        Text(L10n.render("\($0)일이 지난 기록")).tag($0)
                    }
                }.fixedSize().disabled(model.messageRecordCleanupInProgress)
            }
            Text(MessageRecordCleanupText.summary(preview)).font(.callout).foregroundStyle(.secondary)
            if let outcome {
                MessageInlineNotice(
                    symbol: outcome.cleared ? "checkmark.circle" : "exclamationmark.triangle", text: outcome.text,
                    tint: outcome.cleared ? RelayStatusColor.success : RelayStatusColor.warning)
            }
            HStack {
                Button(L10n.render("닫기")) { dismiss() }.relayCancelAction()
                Spacer()
                if model.messageRecordCleanupInProgress { ProgressView().controlSize(.small) }
                Button(L10n.render("전송 기록 지우기"), role: .destructive) { confirming = preview }
                    .disabled(preview.removable == 0 || model.messageRecordCleanupInProgress)
            }
        }
        .padding(RelayMetrics.Spacing.xxl)
        .frame(minWidth: RelayMetrics.Size.messageSheetMinimum, idealWidth: RelayMetrics.Size.messageSheetIdeal)
        .onChange(of: selection) { _, _ in outcome = nil }
        .onChange(of: days) { _, _ in outcome = nil }
        .confirmationDialog(
            confirming.map(MessageRecordCleanupText.question) ?? "",
            isPresented: Binding(
                get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible,
            presenting: confirming
        ) { preview in
            Button(L10n.render("전송 기록 지우기"), role: .destructive) { clear(preview) }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: { preview in
            Text(MessageRecordCleanupText.consequence(preview))
        }
    }

    private func clear(_ preview: MessageRecordCleanupPreview) {
        Task {
            let result = await model.clearMessageSendRecords(preview, confirmed: true)
            outcome = MessageRecordCleanupText.outcome(result)
        }
    }
}
